# Runs elevated. Creates a System Restore point and writes the result to -ResultFile. ASCII only.
param([Parameter(Mandatory)][string]$ResultFile)
try {
  $w = $null
  Checkpoint-Computer -Description 'PC Checkup' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable w -WarningAction SilentlyContinue
  $last = Get-ComputerRestorePoint | Sort-Object SequenceNumber | Select-Object -Last 1
  $when = ''
  if ($last) { $when = "$($last.Description), " + ([Management.ManagementDateTimeConverter]::ToDateTime($last.CreationTime)).ToString('dd.MM.yyyy HH:mm') }
  $skipped = ''
  if ($w) { $skipped = 'skipped' }
  "OK|$when|$skipped" | Set-Content -LiteralPath $ResultFile -Encoding UTF8
} catch {
  "ERR|$($_.Exception.Message)" | Set-Content -LiteralPath $ResultFile -Encoding UTF8
}
