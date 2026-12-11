# PC Checkup — button actions. Each change runs only after confirmation in the window.
# Deleting goes ONLY to the Recycle Bin. Old registry values are saved to backups before a change.

. (Join-Path $PSScriptRoot 'Lang.ps1')
Add-Type -AssemblyName Microsoft.VisualBasic

function Get-OldItems([string]$Path, [int]$Days, [string[]]$Extensions = @(), [double]$MinBytes = 0, [bool]$FilesOnly = $false) {
  # Top-level items of a folder where nothing changed in the last $Days days
  $cut = (Get-Date).AddDays(-$Days)
  foreach ($it in Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue) {
    if ($it.LastWriteTime -gt $cut) { continue }
    if ($FilesOnly -and $it.PSIsContainer) { continue }
    if ($Extensions.Count -and $it.Extension -notin $Extensions) { continue }
    if ($MinBytes -gt 0 -and $it.Length -lt $MinBytes) { continue }
    if ($it.PSIsContainer) {
      $files = @(Get-ChildItem -LiteralPath $it.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)
      if (@($files | Where-Object { $_.LastWriteTime -gt $cut }).Count) { continue }
      $size = ($files | Measure-Object Length -Sum).Sum
    } else { $size = $it.Length }
    [pscustomobject]@{ Item = $it; Size = [double]$size }
  }
}

function Test-RecycleRoom([string]$Path, [double]$Bytes) {
  # If the Recycle Bin is too small, Windows deletes files PERMANENTLY without asking — check first
  $drive = $Path.Substring(0, 2).ToUpper()
  $vol = Get-CimInstance Win32_Volume -Filter ("DriveLetter='" + $drive + "'") -ErrorAction SilentlyContinue
  $guid = [regex]::Match("$($vol.DeviceID)", '\{[^}]+\}').Value
  $p = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\$guid" -ErrorAction SilentlyContinue
  if ($p -and $p.NukeOnDelete -eq 1) {
    return [pscustomobject]@{ Ok = $false; Message = (L "На диске $drive Корзина отключена (файлы удаляются сразу навсегда). Ничего не трогаю." "The Recycle Bin is turned off on $drive (files are deleted permanently). Nothing was touched.") }
  }
  $maxB = if ($p -and $p.MaxCapacity) { [double]$p.MaxCapacity * 1MB } elseif ($vol.Capacity) { [double]$vol.Capacity * 0.05 } else { 0 }
  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $used = (Get-ChildItem -LiteralPath "$drive\`$Recycle.Bin\$sid" -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
  if ($maxB -gt 0 -and ($Bytes + $used) -gt $maxB * 0.9) {
    $a = $drive, (Format-Size $used), (Format-Size $Bytes), (Format-Size $maxB)
    return [pscustomobject]@{ Ok = $false; Message = (L ("В Корзине на диске {0} не хватит места ({1} в Корзине + {2} к переносу, а влезает около {3}). Windows тогда удалила бы файлы навсегда. Сначала очисти Корзину сам, потом повтори." -f $a) `
                                                         ("The Recycle Bin on {0} is too small ({1} already in it + {2} to move, but it holds about {3}). Windows would then delete the files permanently. Empty the Recycle Bin yourself first, then try again." -f $a)) }
  }
  [pscustomobject]@{ Ok = $true; Message = '' }
}

function Move-ToRecycleBin($Items) {
  $fs = [Microsoft.VisualBasic.FileIO.FileSystem]
  $ok = 0; $skip = 0; $freed = 0
  foreach ($x in $Items) {
    try {
      if ($x.Item.PSIsContainer) { $fs::DeleteDirectory($x.Item.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin', 'DoNothing') }
      else { $fs::DeleteFile($x.Item.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin', 'DoNothing') }
      $ok++; $freed += $x.Size
    } catch { $skip++ }
  }
  (L "Перенесено в Корзину: $ok ($(Format-Size $freed))." "Moved to the Recycle Bin: $ok ($(Format-Size $freed)).") +
  $(if ($skip) { L " Пропущено (заняты программами): $skip." " Skipped (in use by programs): $skip." } else { '' }) +
  (L "`n`nМесто на диске освободится, когда ты сам очистишь Корзину. Если что-то понадобится — восстанови оттуда." "`n`nDisk space is freed when you empty the Recycle Bin yourself. If you need something back, restore it from there.")
}

function Save-RegBackup([string]$BackupDir, [string]$Name, [string[]]$Lines) {
  New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
  $file = Join-Path $BackupDir ("$Name-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
  (@("PC Checkup backup ($(Get-Date))") + $Lines) | Set-Content -LiteralPath $file -Encoding UTF8
  Split-Path $file -Leaf
}
function Format-Old($v) { if ($null -eq $v) { '(not set)' } else { "$v" } }

function Disable-GameDvr([string]$BackupDir) {
  $k1 = 'HKCU:\System\GameConfigStore'
  $k2 = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'
  $a = Get-ItemProperty $k1 -ErrorAction SilentlyContinue
  $b = Get-ItemProperty $k2 -ErrorAction SilentlyContinue
  $f = Save-RegBackup $BackupDir 'gamedvr' @(
    "$k1 GameDVR_Enabled = $(Format-Old $a.GameDVR_Enabled)",
    "$k2 AppCaptureEnabled = $(Format-Old $b.AppCaptureEnabled)",
    "$k2 HistoricalCaptureEnabled = $(Format-Old $b.HistoricalCaptureEnabled)")
  foreach ($k in $k1, $k2) { if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null } }
  Set-ItemProperty -Path $k1 -Name GameDVR_Enabled -Value 0 -Type DWord
  Set-ItemProperty -Path $k2 -Name AppCaptureEnabled -Value 0 -Type DWord
  Set-ItemProperty -Path $k2 -Name HistoricalCaptureEnabled -Value 0 -Type DWord
  L "Запись игр Xbox Game Bar выключена (копия старых значений: backups\$f). Вернуть: «Параметры → Игры → Клипы»." `
    "Xbox Game Bar recording is off (old values saved: backups\$f). To undo: Settings → Gaming → Captures."
}

function Disable-StartupItems($Entries, [string]$BackupDir) {
  # Same as Task Manager: StartupApproved = 03 00 00 00 + time. Current user only (HKCU).
  $bak = @('StartupApproved values before the change (hex):')
  $done = @(); $fail = @()
  $bytes = [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()))
  foreach ($e in $Entries) {
    $k = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$($e.Kind)"
    try {
      if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
      $old = (Get-ItemProperty -Path $k -Name $e.Name -ErrorAction SilentlyContinue).($e.Name)
      $bak += "$($e.Kind) | $($e.Name) = $(if ($old) { ($old | ForEach-Object { $_.ToString('X2') }) -join ' ' } else { '(not set = was on)' })"
      New-ItemProperty -Path $k -Name $e.Name -PropertyType Binary -Value $bytes -Force -ErrorAction Stop | Out-Null
      $done += $e.Display
    } catch { $fail += "$($e.Display): $($_.Exception.Message)" }
  }
  $f = Save-RegBackup $BackupDir 'startup' $bak
  $msg = L "Выключено в автозагрузке: $($done -join ', ')." "Turned off at startup: $($done -join ', ')."
  if ($fail) { $msg += (L "`nНе получилось: " "`nFailed: ") + ($fail -join '; ') }
  $msg + (L "`nВключить обратно: «Параметры → Приложения → Автозагрузка». Копия старых значений: backups\$f" "`nTo turn back on: Settings → Apps → Startup. Old values saved: backups\$f")
}

function Enable-GameMode([string]$BackupDir) {
  $k = 'HKCU:\Software\Microsoft\GameBar'
  $old = (Get-ItemProperty $k -ErrorAction SilentlyContinue).AutoGameModeEnabled
  $f = Save-RegBackup $BackupDir 'gamemode' @("$k AutoGameModeEnabled = $(Format-Old $old)")
  if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
  Set-ItemProperty -Path $k -Name AutoGameModeEnabled -Value 1 -Type DWord
  L "Игровой режим включён (копия: backups\$f)." "Game Mode is on (backup: backups\$f)."
}

function Set-BalancedPower([string]$BackupDir) {
  $old = [regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
  $f = Save-RegBackup $BackupDir 'powerplan' @("Previous plan: $old", "Undo: powercfg /setactive $old")
  powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e | Out-Null
  L "Включена «Сбалансированная» схема питания (прошлая записана: backups\$f)." "Balanced power plan is on (previous one saved: backups\$f)."
}

function New-RestorePoint([string]$AppDir) {
  # Returns { Ok; Message }
  $res = Join-Path $env:TEMP 'pccheckup-restore.txt'
  Remove-Item -LiteralPath $res -ErrorAction SilentlyContinue
  $scr = Join-Path $AppDir 'engine\restore-point.ps1'
  try {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$scr`"", '-ResultFile', "`"$res`"") -ErrorAction Stop
  } catch { return [pscustomobject]@{ Ok = $false; Message = (L 'Отменено: без прав администратора точку восстановления создать нельзя.' 'Cancelled: a restore point cannot be created without administrator rights.') } }
  if (-not (Test-Path -LiteralPath $res)) { return [pscustomobject]@{ Ok = $false; Message = (L 'Не получилось узнать результат.' 'Could not read the result.') } }
  $t = (Get-Content -LiteralPath $res -Raw -Encoding UTF8).Trim()
  if ($t -like 'OK|*') {
    $parts = $t.Split('|')
    $msg = (L 'Последняя точка восстановления: ' 'Latest restore point: ') + $parts[1]
    if ($parts[2]) { $msg += (L "`n`nWindows не создаёт больше одной точки в сутки, поэтому используется уже существующая свежая точка." "`n`nWindows creates at most one restore point per day, so the existing recent one is used.") }
    return [pscustomobject]@{ Ok = $true; Message = $msg }
  }
  [pscustomobject]@{ Ok = $false; Message = ((L "Не удалось создать точку восстановления:`n" "Could not create a restore point:`n") + ($t -replace '^ERR\|', '') +
    (L "`n`nВозможно, выключена «Защита системы» (Панель управления → Система → Защита системы)." "`n`nSystem Protection may be off (Control Panel → System → System Protection).")) }
}
