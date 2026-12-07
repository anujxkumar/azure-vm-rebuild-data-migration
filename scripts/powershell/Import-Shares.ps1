<#
.SYNOPSIS
  Recreate SMB shares from Export-Shares.ps1 output on the new server.
  -PathMap rewrites drive letters/paths if the layout differs (e.g. E:\ -> D:\).

.EXAMPLE
  .\Import-Shares.ps1 -InFile .\shares-OLD-FS01.json -PathMap @{ 'E:\' = 'D:\' } -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $InFile,
    [hashtable] $PathMap = @{}
)

foreach ($s in (Get-Content $InFile -Raw | ConvertFrom-Json)) {
    $path = $s.Path
    foreach ($k in $PathMap.Keys) { if ($path.StartsWith($k)) { $path = $PathMap[$k] + $path.Substring($k.Length) } }

    if (-not $PSCmdlet.ShouldProcess($s.Name, "Create share at $path")) { continue }
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    if (Get-SmbShare -Name $s.Name -ErrorAction SilentlyContinue) { Write-Warning "$($s.Name) exists, skipping"; continue }

    $shareParams = @{
        Name                  = $s.Name
        Path                  = $path
        Description           = $s.Description
        FolderEnumerationMode = $s.FolderEnumerationMode
        CachingMode           = $s.CachingMode
    }
    New-SmbShare @shareParams | Out-Null

    # Default share ACL is Everyone:Read. Replace it with the exported entries.
    Revoke-SmbShareAccess -Name $s.Name -AccountName 'Everyone' -Force | Out-Null
    foreach ($a in $s.Access) {
        if ($a.AccessControlType -ne 'Allow') { Block-SmbShareAccess -Name $s.Name -AccountName $a.AccountName -Force | Out-Null; continue }
        Grant-SmbShareAccess -Name $s.Name -AccountName $a.AccountName -AccessRight $a.AccessRight -Force | Out-Null
    }
    Write-Host "Created $($s.Name) -> $path" -ForegroundColor Green
}
