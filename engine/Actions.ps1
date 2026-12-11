# PC Checkup — действия по кнопкам. Каждое изменение вызывается только после подтверждения в окне.
# Удаление — ТОЛЬКО в Корзину. Перед изменением реестра старые значения сохраняются в backups.

Add-Type -AssemblyName Microsoft.VisualBasic

function Get-OldItems([string]$Path, [int]$Days, [string[]]$Extensions = @(), [double]$MinBytes = 0, [bool]$FilesOnly = $false) {
  # Элементы верхнего уровня папки, в которых ничего не менялось последние $Days дней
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
  # Если Корзина маленькая, Windows удаляет файлы НАВСЕГДА без вопроса — проверяем заранее
  $drive = $Path.Substring(0, 2).ToUpper()
  $vol = Get-CimInstance Win32_Volume -Filter ("DriveLetter='" + $drive + "'") -ErrorAction SilentlyContinue
  $guid = [regex]::Match("$($vol.DeviceID)", '\{[^}]+\}').Value
  $p = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\$guid" -ErrorAction SilentlyContinue
  if ($p -and $p.NukeOnDelete -eq 1) {
    return [pscustomobject]@{ Ok = $false; Message = "На диске $drive Корзина отключена (файлы удаляются сразу навсегда). Ничего не трогаю." }
  }
  $maxB = if ($p -and $p.MaxCapacity) { [double]$p.MaxCapacity * 1MB } elseif ($vol.Capacity) { [double]$vol.Capacity * 0.05 } else { 0 }
  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $used = (Get-ChildItem -LiteralPath "$drive\`$Recycle.Bin\$sid" -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
  if ($maxB -gt 0 -and ($Bytes + $used) -gt $maxB * 0.9) {
    return [pscustomobject]@{ Ok = $false; Message = ("В Корзине на диске {0} не хватит места ({1} в Корзине + {2} к переносу, а влезает около {3}). Windows тогда удалила бы файлы навсегда. Сначала очисти Корзину сам, потом повтори." -f $drive, (Format-Size $used), (Format-Size $Bytes), (Format-Size $maxB)) }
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
  "Перенесено в Корзину: $ok ($(Format-Size $freed)).$(if ($skip) { " Пропущено (заняты программами): $skip." })`n`nМесто на диске освободится, когда ты сам очистишь Корзину. Если что-то понадобится — восстанови оттуда."
}

function Disable-GameDvr([string]$BackupDir) {
  New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
  $k1 = 'HKCU:\System\GameConfigStore'
  $k2 = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'
  $a = Get-ItemProperty $k1 -ErrorAction SilentlyContinue
  $b = Get-ItemProperty $k2 -ErrorAction SilentlyContinue
  $file = Join-Path $BackupDir ('gamedvr-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
  $fmt = { param($v) if ($null -eq $v) { '(не было)' } else { "$v" } }
  @("Резервная копия перед выключением записи игр ($(Get-Date))",
    "$k1 GameDVR_Enabled = $(& $fmt $a.GameDVR_Enabled)",
    "$k2 AppCaptureEnabled = $(& $fmt $b.AppCaptureEnabled)",
    "$k2 HistoricalCaptureEnabled = $(& $fmt $b.HistoricalCaptureEnabled)") | Set-Content -LiteralPath $file -Encoding UTF8
  foreach ($k in $k1, $k2) { if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null } }
  Set-ItemProperty -Path $k1 -Name GameDVR_Enabled -Value 0 -Type DWord
  Set-ItemProperty -Path $k2 -Name AppCaptureEnabled -Value 0 -Type DWord
  Set-ItemProperty -Path $k2 -Name HistoricalCaptureEnabled -Value 0 -Type DWord
  "Готово: запись игр выключена.`nСтарые значения сохранены в:`n$file`n`nВернуть можно в «Параметры → Игры → Клипы»."
}

function Disable-StartupItems($Entries, [string]$BackupDir) {
  # Как в Диспетчере задач: StartupApproved = 03 00 00 00 + время. Только для текущего пользователя (HKCU).
  New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
  $file = Join-Path $BackupDir ('startup-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
  $bak = @("Резервная копия перед выключением автозагрузки ($(Get-Date)). Значения StartupApproved (hex):")
  $done = @(); $fail = @()
  $bytes = [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()))
  foreach ($e in $Entries) {
    $k = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$($e.Kind)"
    try {
      if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
      $old = (Get-ItemProperty -Path $k -Name $e.Name -ErrorAction SilentlyContinue).($e.Name)
      $bak += "$($e.Kind) | $($e.Name) = $(if ($old) { ($old | ForEach-Object { $_.ToString('X2') }) -join ' ' } else { '(не было — значит было включено)' })"
      New-ItemProperty -Path $k -Name $e.Name -PropertyType Binary -Value $bytes -Force -ErrorAction Stop | Out-Null
      $done += $e.Display
    } catch { $fail += "$($e.Name): $($_.Exception.Message)" }
  }
  $bak | Set-Content -LiteralPath $file -Encoding UTF8
  $msg = "Выключено в автозагрузке: $($done -join ', ')."
  if ($fail) { $msg += "`nНе получилось: $($fail -join '; ')" }
  $msg + "`nВключить обратно: «Параметры → Приложения → Автозагрузка». Копия старых значений: backups\$(Split-Path $file -Leaf)"
}

function Save-RegBackup([string]$BackupDir, [string]$Name, [string[]]$Lines) {
  New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
  $file = Join-Path $BackupDir ("$Name-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
  (@("Резервная копия ($(Get-Date))") + $Lines) | Set-Content -LiteralPath $file -Encoding UTF8
  Split-Path $file -Leaf
}

function Enable-GameMode([string]$BackupDir) {
  $k = 'HKCU:\Software\Microsoft\GameBar'
  $old = (Get-ItemProperty $k -ErrorAction SilentlyContinue).AutoGameModeEnabled
  $f = Save-RegBackup $BackupDir 'gamemode' @("$k AutoGameModeEnabled = $(if ($null -eq $old) { '(не было)' } else { $old })")
  if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
  Set-ItemProperty -Path $k -Name AutoGameModeEnabled -Value 1 -Type DWord
  "Игровой режим включён (копия: backups\$f)."
}

function Set-BalancedPower([string]$BackupDir) {
  $old = [regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
  $f = Save-RegBackup $BackupDir 'powerplan' @("Была схема: $old", "Вернуть: powercfg /setactive $old")
  powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e | Out-Null
  "Включена «Сбалансированная» схема питания (прошлая записана: backups\$f)."
}

function New-RestorePoint([string]$AppDir) {
  $res = Join-Path $env:TEMP 'pccheckup-restore.txt'
  Remove-Item -LiteralPath $res -ErrorAction SilentlyContinue
  $scr = Join-Path $AppDir 'engine\restore-point.ps1'
  try {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$scr`"", '-ResultFile', "`"$res`"") -ErrorAction Stop
  } catch { return 'Отменено: без прав администратора точку восстановления создать нельзя.' }
  if (-not (Test-Path -LiteralPath $res)) { return 'Не получилось узнать результат.' }
  $t = (Get-Content -LiteralPath $res -Raw -Encoding UTF8).Trim()
  if ($t -like 'OK|*') {
    $parts = $t.Split('|')
    $msg = "Последняя точка восстановления: $($parts[1])"
    if ($parts[2]) { $msg += "`n`nWindows не создаёт больше одной точки в сутки, поэтому используется уже существующая свежая точка." }
    return $msg
  }
  "Не удалось создать точку восстановления:`n$($t -replace '^ERR\|', '')`n`nВозможно, выключена «Защита системы» (Панель управления → Система → Защита системы)."
}
