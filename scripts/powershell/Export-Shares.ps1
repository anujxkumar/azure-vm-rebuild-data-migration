<#
.SYNOPSIS
  Export non-system SMB shares (path, description, ABE, caching, share permissions) to JSON
  so they can be recreated on the new server with Import-Shares.ps1.
  NTFS permissions travel with the data (Robocopy /COPYALL); this covers share-level settings.

.EXAMPLE
  .\Export-Shares.ps1 -OutFile .\shares-OLD-FS01.json
#>
param([string] $OutFile = ".\shares-$env:COMPUTERNAME.json")

$shares = Get-SmbShare | Where-Object { -not $_.Special -and $_.Name -notmatch '\$$' }
$export = foreach ($s in $shares) {
    [pscustomobject]@{
        Name                  = $s.Name
        Path                  = $s.Path
        Description           = $s.Description
        FolderEnumerationMode = [string]$s.FolderEnumerationMode
        CachingMode           = [string]$s.CachingMode
        Access                = @(Get-SmbShareAccess -Name $s.Name | Select-Object AccountName, @{n='AccessRight';e={[string]$_.AccessRight}}, @{n='AccessControlType';e={[string]$_.AccessControlType}})   # strings, not enum numbers
    }
}
$export | ConvertTo-Json -Depth 4 | Set-Content $OutFile
"Exported $($export.Count) shares to $OutFile"
