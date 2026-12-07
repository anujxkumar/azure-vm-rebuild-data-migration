<#
.SYNOPSIS
  Multi-pass file server migration with Robocopy: Seed -> Delta (repeat) -> Final (mirror).
  Run on the TARGET server (pull model) as an account with Backup Operators rights on both sides.

.DESCRIPTION
  -MapFile CSV columns: Source,Destination
    \\OLD-FS01\D$\Shares\Finance,D:\Shares\Finance
  Seed/Delta use /E (no deletions on the target). Final uses /MIR so deletions made by users
  since the seed are also applied. Run Final only after the source shares are read-only.

.EXAMPLE
  .\Invoke-RobocopyMigration.ps1 -Mode Seed  -MapFile .\paths.csv
  .\Invoke-RobocopyMigration.ps1 -Mode Delta -MapFile .\paths.csv
  .\Invoke-RobocopyMigration.ps1 -Mode Final -MapFile .\paths.csv -Confirm
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)] [ValidateSet('Seed','Delta','Final','DryRun')] [string] $Mode,
    [Parameter(Mandatory)] [string] $MapFile,
    [string] $LogDir  = 'C:\MigrationLogs',
    [int]    $Threads = 32
)

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$common = @('/COPYALL', '/DCOPY:DAT', '/B', '/R:1', '/W:1', "/MT:$Threads", '/XJ', '/NP', '/NDL',
            '/XD', 'System Volume Information', '$RECYCLE.BIN', 'DfsrPrivate',
            '/XF', 'thumbs.db', '~$*', '*.tmp')

$modeArgs = switch ($Mode) {
    'Seed'   { @('/E') }
    'Delta'  { @('/E') }
    'Final'  { @('/MIR') }
    'DryRun' { @('/MIR', '/L') }   # lists what Final would do, changes nothing
}

$results = foreach ($row in (Import-Csv $MapFile)) {
    $name = ($row.Destination -replace '[:\\]', '_').Trim('_')
    $log  = Join-Path $LogDir ("{0}-{1}-{2}.log" -f $Mode, $name, $stamp)
    $rcArgs = @($row.Source, $row.Destination) + $modeArgs + $common + @("/LOG:$log", '/TEE')

    if ($Mode -eq 'Final' -and -not $PSCmdlet.ShouldProcess($row.Destination, 'MIRROR (deletes files on target that are not on source)')) { continue }

    $start = Get-Date
    & robocopy.exe @rcArgs | Out-Null
    $code = $LASTEXITCODE

    # Robocopy exit codes: 0-7 = success (bit flags), 8+ = failures
    $summary = Select-String -Path $log -Pattern '^\s+(Dirs|Files|Bytes)\s*:' | ForEach-Object { $_.Line.Trim() }
    [pscustomobject]@{
        Source      = $row.Source
        Destination = $row.Destination
        Mode        = $Mode
        ExitCode    = $code
        Result      = if ($code -ge 8) { 'FAILED - check log' } else { 'OK' }
        Minutes     = [math]::Round(((Get-Date) - $start).TotalMinutes, 1)
        Summary     = ($summary -join ' | ')
        Log         = $log
    }
}

$results | Format-Table Source, Mode, ExitCode, Result, Minutes -AutoSize
$results | Export-Csv (Join-Path $LogDir "summary-$Mode-$stamp.csv") -NoTypeInformation
if ($results.ExitCode -ge 8) { Write-Warning 'One or more copies failed. Review the logs before cutover.' }
