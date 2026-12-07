# Move a SQL Server database to a new SQL VM

## Option 1: Backup to URL (no file copies over the VPN)
~~~sql
-- On the SOURCE: credential using a container SAS (without the leading '?')
CREATE CREDENTIAL [https://<account>.blob.core.windows.net/sqlbackups]
  WITH IDENTITY = 'SHARED ACCESS SIGNATURE', SECRET = '<SAS token>';

BACKUP DATABASE [AppDB] TO URL = 'https://<account>.blob.core.windows.net/sqlbackups/AppDB_full.bak'
  WITH COMPRESSION, CHECKSUM, COPY_ONLY, STATS = 10;

-- Final step in the cutover window: put the DB in single-user or read-only mode, then a tail-log backup
BACKUP LOG [AppDB] TO URL = 'https://<account>.blob.core.windows.net/sqlbackups/AppDB_tail.trn'
  WITH NORECOVERY, CHECKSUM;
~~~

~~~sql
-- On the TARGET: same credential, then restore
RESTORE DATABASE [AppDB] FROM URL = 'https://<account>.blob.core.windows.net/sqlbackups/AppDB_full.bak'
  WITH MOVE 'AppDB' TO 'F:\Data\AppDB.mdf', MOVE 'AppDB_log' TO 'G:\Logs\AppDB_log.ldf',
       NORECOVERY, STATS = 10;
RESTORE LOG [AppDB] FROM URL = 'https://<account>.blob.core.windows.net/sqlbackups/AppDB_tail.trn'
  WITH RECOVERY;
~~~

## Option 2: Log shipping for a short cutover
Restore the full backup `WITH NORECOVERY` days before, ship and restore log backups `WITH NORECOVERY` on a schedule, and in the window take the tail-log backup and restore `WITH RECOVERY`. Downtime is minutes.

## Don't forget (outside the database)
| Item | How |
|---|---|
| Logins with the same SIDs | Microsoft's `sp_help_revlogin` script on source → run output on target |
| SQL Agent jobs, operators, alerts | Script out from SSMS, or dbatools `Copy-DbaAgentJob` |
| Linked servers, credentials, DB mail | Script out |
| Compatibility level | Raise after testing, not during cutover |
| Connection strings | DNS alias (CNAME) or update the app config |
| TempDB / data / log disk layout | Separate disks; data disks with read caching, log disk caching None |
| Licensing | Azure Hybrid Benefit for SQL on the VM (SQL IaaS Agent extension) |

## Validation
- `DBCC CHECKDB` on the restored DB.
- Row counts on key tables, source vs target.
- App smoke test with the app owner.
