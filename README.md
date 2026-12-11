# Rebuild servers as new Azure VMs and migrate the data

> **Use this when:** lift-and-shift isn't the right move. The OS is old, the server is cluttered, or you want a clean build. You build **new** Azure VMs (new OS, hardened), then move the data and the role across: file shares, application data, SQL databases, printers.
> **Platforms:** Azure VMs, Azure Files / File Sync, Robocopy, AzCopy, Storage Migration Service (Windows Admin Center), SQL Server backup/restore  ·  **Effort:** 1–5 days per server role  ·  **Risk:** Medium

> [!NOTE]
> **In plain words:** Sometimes copying an old server to the cloud just moves the mess. This guide builds a clean new server in Azure instead, then carefully moves the useful parts across: shared folders, application data, SQL databases and printers. It's like moving into a new flat and only packing what you actually use.
>
> **Who it helps:** Anyone with old (2012 R2 or 2016) or cluttered servers heading to Azure.  
> **What you end up with:** Fresh, supported Azure servers (or Azure Files) holding the same data, and the old servers retired.  
> **Real-world size:** 1–5 days per server role.

**At a glance**

```mermaid
flowchart LR
  A["Old server<br/>cluttered OS"] --> B["Inventory roles,<br/>shares, apps"]
  B --> C["New Azure VM<br/>clean build"]
  A -- "Robocopy<br/>seed + delta" --> C
  C --> D["Repoint shares,<br/>DNS, GPOs"]
  D --> E["Retire old server"]
```

| What | Path |
|---|---|
| Build the target VM (PowerShell) | [`scripts/powershell/New-TargetVM.ps1`](scripts/powershell/New-TargetVM.ps1) |
| Build the target VM, data disk, domain join (Terraform) | [`terraform/`](terraform/) |
| File server data copy: seed, delta, final pass with logs | [`scripts/powershell/Invoke-RobocopyMigration.ps1`](scripts/powershell/Invoke-RobocopyMigration.ps1) |
| Export and recreate SMB shares + permissions | [`scripts/powershell/Export-Shares.ps1`](scripts/powershell/Export-Shares.ps1), [`Import-Shares.ps1`](scripts/powershell/Import-Shares.ps1) |
| VM build + AzCopy to Azure Files/Blob (Azure CLI) | [`scripts/cli/build-and-copy.sh`](scripts/cli/build-and-copy.sh) |
| SQL database move (backup to URL / restore) | [`docs/sql-migration.md`](docs/sql-migration.md) |

---

## Contents
- [1. Overview & scope](#1-overview--scope)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning](#3-planning)
- [4. Deployment / configuration](#4-deployment--configuration)
- [5. Validation & testing](#5-validation--testing)
- [6. Rollback](#6-rollback)
- [7. Common pitfalls (from Microsoft documentation and common practice)](#7-common-pitfalls-from-microsoft-documentation-and-common-practice)
- [8. Lessons learned (apply on every build)](#8-lessons-learned-apply-on-every-build)
- [References](#references)

## 1. Overview & scope

### Rebuild or lift-and-shift?
| Signal | Rebuild (this guide) | Lift-and-shift ([azure-migrate-server-migration](https://github.com/anujxkumar/azure-migrate-server-migration)) |
|---|---|---|
| OS end of support (2012 R2/2016) | ✅ New OS in Azure | Needs an in-place upgrade or ESU |
| Server is mainly a **data** role (file, print, simple IIS) | ✅ Data copy is easy | Works, but carries old baggage |
| Complex app with unknown install steps | ❌ Risky to rebuild | ✅ |
| Many servers, short timeline | ❌ Slow | ✅ |
| Want Azure Files instead of a file server VM | ✅ | ❌ |

### Target patterns
| Source role | Target options |
|---|---|
| File server | (a) New Windows VM + Robocopy/SMS, (b) **Azure Files** (+ Azure File Sync for a local cache), (c) both |
| App server | New VM, reinstall the app from vendor media, copy the data folders and config |
| SQL Server | New SQL VM (or Azure SQL MI), backup/restore or log shipping |
| Print server | New VM, Printer Migration Wizard (`PrintBrm.exe`) export/import |

---

## 2. Review / discovery
Collect per server:

| Item | How |
|---|---|
| Shares, paths, sizes, file counts | `Get-SmbShare`, `Get-ChildItem -Recurse \| Measure-Object -Sum Length` |
| Share + NTFS permissions | [`Export-Shares.ps1`](scripts/powershell/Export-Shares.ps1), `icacls <path> /save` |
| Change rate (GB/day) | Robocopy `/L` dry run on consecutive days, or storage reports |
| Paths in use by apps, GPOs (drive maps, folder redirection), scripts | GPO report, login scripts |
| DFS Namespace in use? | `Get-DfsnRoot` — cutover becomes a DFS target swap |
| Long paths (> 260 chars), special characters | Robocopy log / PowerShell scan |
| WAN bandwidth to Azure | Decides seed method (online vs Data Box) |

### Bandwidth sanity check
Seed time (hours) ≈ data (GB) × 8 / (usable Mbps × 3.6). Example: 2 TB over 200 Mbps usable ≈ 2000 × 8 / 720 ≈ **22 hours**. Over ~10 TB or a thin link, use **Azure Data Box** for the seed and Robocopy for the delta.

---

## 3. Planning
| Decision | Recommendation |
|---|---|
| Connectivity | S2S VPN/ER in place first ([azure-s2s-vpn-gateway](https://github.com/anujxkumar/azure-s2s-vpn-gateway)) |
| Target VM | Windows Server 2022/2025, Trusted Launch, data disk(s) on Premium SSD v2 or Premium SSD sized to IOPS, domain-joined, Azure Backup |
| Copy method (file server) | **Storage Migration Service** if you also want to cut over the server identity (name/IP) automatically; **Robocopy** for full control |
| Cutover pattern | (1) DFS-N target swap (best), (2) CNAME alias + SPN and `DisableStrictNameChecking`, or (3) SMS identity cutover |
| Passes | Seed (days before) → delta passes (daily) → **final pass in the window with users locked out** |
| Permissions | `/COPYALL` (data, attributes, timestamps, NTFS ACLs, owner, auditing) with a domain account that has Backup Operators rights (`/B`) |

---

## 4. Deployment / configuration

### Phase 1: Build the target VM
1. Deploy the VM ([`New-TargetVM.ps1`](scripts/powershell/New-TargetVM.ps1) or [`terraform/`](terraform/)): no public IP, static private IP, data disk, accelerated networking, Trusted Launch.
   ```powershell
   Connect-AzAccount
   .\scripts\powershell\New-TargetVM.ps1 -ResourceGroup rg-fileserver -Location eastus -VMName FS01-AZ `
       -SubnetId '<subnet-resource-id>' -PrivateIp 10.1.2.10 -Size Standard_D4s_v5 `
       -ImageSku 2022-datacenter-azure-edition -DataDiskGB 1024 -DataDiskType Premium_LRS -Zone 1
   ```
   Terraform: `cd terraform && terraform init && terraform plan -out vm.tfplan && terraform apply vm.tfplan`.
2. Domain-join it (the Terraform uses the JsonADDomainExtension; or join manually) and place it in the right OU for GPOs.
3. Initialise and format the data disk (64 KB allocation unit for file servers is common), and match drive letters to the source if apps rely on them.
4. Install roles: File Server (+ DFS-N/DFS-R if used), Print Server, IIS, and so on.

### Phase 2: Seed the data
5. Recreate shares with the same names/permissions: export on the source ([`Export-Shares.ps1`](scripts/powershell/Export-Shares.ps1)), import on the target ([`Import-Shares.ps1`](scripts/powershell/Import-Shares.ps1)); `-PathMap` rewrites paths if the drive letters change:
   ```powershell
   # on the source
   .\Export-Shares.ps1                      # writes .\shares-<SERVER>.json
   # on the target
   .\Import-Shares.ps1 -InFile .\shares-OLDFS01.json -PathMap @{ 'D:\' = 'F:\' } -WhatIf
   .\Import-Shares.ps1 -InFile .\shares-OLDFS01.json -PathMap @{ 'D:\' = 'F:\' }
   ```
   `paths.csv` for the copy has two columns:
   ```text
   Source,Destination
   \\OLDFS01\D$\Shares\Finance,F:\Shares\Finance
   \\OLDFS01\D$\Shares\HR,F:\Shares\HR
   ```
6. Run the **seed** pass from the **target** pulling from the source (keeps the source CPU free):
   ```powershell
   .\Invoke-RobocopyMigration.ps1 -Mode DryRun -MapFile .\paths.csv     # /L listing only
   .\Invoke-RobocopyMigration.ps1 -Mode Seed   -MapFile .\paths.csv -Threads 32 -LogDir C:\MigrationLogs
   ```
7. Review the logs: failed files, long paths, access denied. Fix and rerun.

### Phase 3: Delta passes
8. Run `-Mode Delta` daily until the cutover. Each run should get shorter. If it doesn't, the change rate is higher than expected.

### Phase 4: Cutover (change window)
9. Block writes on the source: set shares to read-only (or stop the Server service after users are out).
10. Final pass: `.\Invoke-RobocopyMigration.ps1 -Mode Final -MapFile .\paths.csv -Confirm` (mirror with `/MIR`, so deletions are also synced).
11. Switch access:
    - **DFS-N:** add the new target, disable the old one (users reconnect transparently).
    - **Alias:** rename/retire the old server, create a DNS CNAME old→new, register SPNs (`setspn -S host/oldname newserver`), set `DisableStrictNameChecking` and `OptionalNames` on the new server.
    - **SMS:** run the Storage Migration Service cutover, which moves the name and IP.
12. Update GPO drive maps / folder redirection paths if the UNC changed.
13. Spot-check permissions with users from different departments.

### Phase 5: Azure Files option
14. For Azure Files: create the storage account (private endpoint, SMB Multichannel on premium), **join it to AD DS** for identity-based access (`AzFilesHybrid` module), set share-level RBAC and NTFS ACLs, then copy with Robocopy over SMB to `\\<account>.file.core.windows.net\<share>`, or use AzCopy/File Sync. See [`build-and-copy.sh`](scripts/cli/build-and-copy.sh).

### Phase 6: Other roles
15. **SQL:** [`docs/sql-migration.md`](docs/sql-migration.md).
16. **Print:** `PrintBrm.exe -B -F C:\print.printerExport` on the source, `PrintBrm.exe -R -F ...` on the target, then update the print GPOs.

---

## 5. Validation & testing
| # | Check | Expected |
|---|---|---|
| 1 | File count and size per share, source vs target | Equal after the final pass (Robocopy summary: 0 failed) |
| 2 | NTFS permissions on sample folders | Same as source (`icacls` comparison) |
| 3 | Users open, edit, save from each department | Works with the same paths |
| 4 | Apps that use the shares | Work (check the configured UNC paths) |
| 5 | Backup | First Azure Backup job succeeded |
| 6 | Old server | Shares read-only/offline; nothing still writing to it (check open files) |

---

## 6. Rollback
Until the source is decommissioned: re-enable the source shares as read-write, swap the DFS target or DNS alias back, and copy back any files changed on the target since cutover (Robocopy target→source with `/XO`).

---

## 7. Common pitfalls (from Microsoft documentation and common practice)
| # | Pitfall | Effect | Prevention |
|---|---|---|---|
| P1 | Robocopy without `/COPYALL` or `/B` | Permissions/owners lost, access denied on files | `/COPYALL /B` as a Backup Operator |
| P2 | `/MIR` in the wrong direction | Data deleted | Always target-pull; test with `/L`; double-check source/destination |
| P3 | Final pass while users still write | Lost changes | Read-only source before the final pass |
| P4 | CNAME alias without SPNs / strict name checking | Kerberos failures, "access denied" | `setspn` + `DisableStrictNameChecking` + `OptionalNames` |
| P5 | Paths over 260 characters | Copy failures | Robocopy handles long paths; fix tools that don't |
| P6 | Azure Files without AD DS join | Users can't use their domain identity | Join the storage account to AD DS before copying ACLs |
| P7 | Underestimating seed time | Missed window | Use the bandwidth formula; Data Box for large seeds |

## 8. Lessons learned (apply on every build)
1. Introduce a **DFS Namespace** first if there isn't one; every future file migration becomes a target swap.
2. Keep every Robocopy log; they are the evidence that nothing was missed.
3. Rebuild is the time to fix permissions, and the worst time to change them silently. Agree any permission clean-up separately.

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Rebuild an Azure VM on a new OS or generation and move the data**: Side-by-side rebuild instead of in-place upgrade.
- **Copy files and NTFS permissions between Windows servers**: Robocopy options that keep ACLs.
- **Move from Gen1 to Gen2 / Trusted Launch Azure VMs**: Why a rebuild is often simpler.
- **Minimise downtime when replacing a file or app server VM**: Pre-seed, delta copy and cutover.

## References
**Microsoft Learn**
- [robocopy command reference](https://learn.microsoft.com/windows-server/administration/windows-commands/robocopy)
- [Storage Migration Service overview](https://learn.microsoft.com/windows-server/storage/storage-migration-service/overview)
- [Create a Windows VM with PowerShell](https://learn.microsoft.com/azure/virtual-machines/windows/quick-create-powershell)
- [Azure Files overview](https://learn.microsoft.com/azure/storage/files/storage-files-introduction)
- [Azure Files identity-based authentication with AD DS](https://learn.microsoft.com/azure/storage/files/storage-files-identity-ad-ds-overview)
- [Azure File Sync](https://learn.microsoft.com/azure/storage/file-sync/file-sync-introduction)
- [Get started with AzCopy](https://learn.microsoft.com/azure/storage/common/storage-use-azcopy-v10)
- [Azure Data Box](https://learn.microsoft.com/azure/databox/data-box-overview)
- [SQL Server backup to URL](https://learn.microsoft.com/sql/relational-databases/backup-restore/sql-server-backup-to-url)
- [DFS Namespaces overview](https://learn.microsoft.com/windows-server/storage/dfs-namespaces/dfs-overview)
- [Back up Azure VMs to a Recovery Services vault](https://learn.microsoft.com/azure/backup/backup-azure-arm-vms-prepare)

**Terraform (azurerm)**
- [azurerm_network_interface](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/network_interface)
- [azurerm_storage_account](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/storage_account)
