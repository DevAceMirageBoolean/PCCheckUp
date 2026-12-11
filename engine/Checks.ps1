# PC Checkup — движок проверки.
# ТОЛЬКО ЧИТАЕТ: не меняет ни файлов, ни реестра, ни служб. Права администратора не нужны.
# Логика взята из скилла windows-pc-checkup (Phase 1 — look).

# ---------- помощники ----------
function Add-Finding {
  param([string]$Category, [string]$Severity, [string]$Title, [string]$Detail = '', [string]$Advice = '',
        [string]$Action = '', [string]$ActionLabel = '', $ActionData = $null, [string]$Confirm = '')
  [void]$script:Findings.Add([pscustomobject]@{
    Category = $Category; Severity = $Severity; Title = $Title; Detail = $Detail; Advice = $Advice
    Action = $Action; ActionLabel = $ActionLabel; ActionData = $ActionData; Confirm = $Confirm; Done = $false })
}
function Add-Metric([string]$Name, $Value, [string]$Unit, [string]$Better) {
  [void]$script:Metrics.Add([pscustomobject]@{ Name = $Name; Value = $Value; Unit = $Unit; Better = $Better })
}
function Get-FolderBytes([string]$Path) {
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return [double]0 }
  $s = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
  if ($s) { [double]$s } else { [double]0 }
}
function Format-Size([double]$Bytes) {
  if ($Bytes -ge 1GB) { return ('{0:N1} ГБ' -f ($Bytes / 1GB)) }
  if ($Bytes -ge 1MB) { return ('{0:N0} МБ' -f ($Bytes / 1MB)) }
  return ('{0:N0} КБ' -f ($Bytes / 1KB))
}
function Get-Events([hashtable]$Filter, [int]$Max = 0) {
  try {
    if ($Max -gt 0) { @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction Stop) }
    else { @(Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop) }
  } catch { @() }
}
function Get-EventData($Event) {
  $h = @{}
  try { ([xml]$Event.ToXml()).Event.EventData.Data | ForEach-Object { if ($_.Name) { $h[$_.Name] = $_.'#text' } } } catch {}
  $h
}
function Get-CpuNow {
  # Нагрузка по процессам прямо сейчас (замер 2 секунды)
  $cores = [Environment]::ProcessorCount
  $a = @{}
  foreach ($p in Get-Process) { try { $a[$p.Id] = $p.TotalProcessorTime.TotalSeconds } catch {} }
  Start-Sleep -Seconds 2
  $rows = foreach ($p in Get-Process) {
    if ($p.Id -eq $PID -or -not $a.ContainsKey($p.Id)) { continue }
    try { $d = $p.TotalProcessorTime.TotalSeconds - $a[$p.Id] } catch { continue }
    $path = $null; try { $path = $p.Path } catch {}
    [pscustomobject]@{ Name = $p.Name; Pct = 100 * $d / 2 / $cores; Path = $path }
  }
  $rows | Group-Object Name | ForEach-Object {
    [pscustomobject]@{ Name = $_.Name; Pct = [math]::Round(($_.Group | Measure-Object Pct -Sum).Sum, 1)
                       Path = ($_.Group | Where-Object Path | Select-Object -First 1).Path }
  } | Sort-Object Pct -Descending
}
function Join-Lines($Items, [int]$Max = 12) {
  $arr = @($Items)
  $out = @($arr | Select-Object -First $Max)
  if ($arr.Count -gt $Max) { $out += "...и ещё $($arr.Count - $Max)" }
  ($out | ForEach-Object { "• $_" }) -join "`n"
}

# ---------- 1. Система ----------
function Test-System {
  $os = Get-CimInstance Win32_OperatingSystem
  $cpu = @(Get-CimInstance Win32_Processor)[0]
  $cs = Get-CimInstance Win32_ComputerSystem
  $nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
  $gpus = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -and $_.Name -notmatch 'Virtual|Remote|Parsec|Meta|Mirage|DisplayLink|Basic Display' })

  $script:Info['Компьютер'] = ("$($cs.Manufacturer) $($cs.Model)").Trim()
  $script:Info['Windows'] = "$($os.Caption) $($nt.DisplayVersion) (сборка $($os.BuildNumber))"
  $script:Info['Процессор'] = "$($cpu.Name.Trim()) — $($cpu.NumberOfCores) ядер / $($cpu.NumberOfLogicalProcessors) потоков"
  $script:Info['Видеокарта'] = (($gpus | ForEach-Object { $_.Name }) -join '; ')
  $ramTotal = [double]$os.TotalVisibleMemorySize * 1KB
  $script:Info['Оперативная память'] = Format-Size $ramTotal

  # Загрузка процессора в простое (класс счётчика не зависит от языка Windows)
  $vals = for ($i = 0; $i -lt 3; $i++) {
    (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
    Start-Sleep -Milliseconds 700
  }
  $cpuAvg = [math]::Round(($vals | Measure-Object -Average).Average)
  Add-Metric 'Загрузка процессора в простое' $cpuAvg '%' 'lower'
  try {
    $g = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop |
         Where-Object { $_.Name -match 'engtype_3D' } | Measure-Object UtilizationPercentage -Sum
    Add-Metric 'Загрузка видеокарты в простое' ([math]::Min(100, [math]::Round($g.Sum))) '%' 'lower'
  } catch {}

  $script:CpuNow = @(Get-CpuNow)

  $ramUsed = $ramTotal - [double]$os.FreePhysicalMemory * 1KB
  $ramPct = [math]::Round(100 * $ramUsed / $ramTotal)
  Add-Metric 'Память занята' $ramPct '%' 'lower'
  $up = (Get-Date) - $os.LastBootUpTime
  Add-Metric 'Без перезагрузки' ([math]::Round($up.TotalDays, 1)) 'дн.' 'lower'
  if ($up.TotalMinutes -lt 10) { $script:Info['Внимание'] = 'Компьютер включён меньше 10 минут — нагрузка «в простое» может быть завышена, программы ещё запускаются.' }

  # Время загрузки
  $bootSec = $null
  $bp = Get-Events @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } 1
  if ($bp.Count) { $d = Get-EventData $bp[0]; if ($d.BootTime) { $bootSec = [math]::Round([int]$d.BootTime / 1000) } }
  if ($bootSec) { Add-Metric 'Время загрузки Windows' $bootSec 'сек' 'lower' }
  else {
    $st = Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12 } 1
    $lg = Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Winlogon'; Id = 7001 } 1
    if ($st.Count -and $lg.Count -and $lg[0].TimeCreated -gt $st[0].TimeCreated) {
      Add-Metric 'От включения до входа (с вводом пароля)' ([math]::Round(($lg[0].TimeCreated - $st[0].TimeCreated).TotalSeconds)) 'сек' 'lower'
    }
  }

  $okList = @()
  if ($up.TotalDays -ge 7) {
    Add-Finding 'Система' 'info' ("Компьютер не перезагружался {0:N0} дн." -f $up.TotalDays) `
      'За долгую работу без перезагрузки в памяти копится «мусор», а часть обновлений Windows ждёт перезагрузки.' `
      'Сделай именно «Перезагрузку». Обычное «Завершение работы» при включённом быстром запуске Windows не обнуляет систему полностью.'
  } else { $okList += ("Перезагружался недавно ({0:N1} дн. назад)" -f $up.TotalDays) }

  if ($ramPct -ge 85) {
    $top = Get-Process | Group-Object Name | ForEach-Object { [pscustomobject]@{ N = $_.Name; B = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum } } |
           Sort-Object B -Descending | Select-Object -First 6 | ForEach-Object { "$($_.N) — $(Format-Size $_.B)" }
    Add-Finding 'Система' 'warn' "Память почти вся занята ($ramPct%)" ("Больше всего памяти сейчас едят:`n" + (Join-Lines $top)) `
      'Закрой программы, которыми не пользуешься (особенно лишние вкладки браузера). Если так постоянно — компьютеру не хватает оперативной памяти.' `
      'Run' 'Открыть диспетчер задач' @{ Exe = 'taskmgr.exe' }
  } else { $okList += "Памяти хватает (занято $ramPct%)" }

  if ($cpuAvg -ge 25) {
    $top = $script:CpuNow | Where-Object { $_.Name -notin 'Idle', 'System' } | Select-Object -First 5 | ForEach-Object { "$($_.Name) — $($_.Pct)%" }
    Add-Finding 'Система' 'warn' "Процессор загружен даже без дела ($cpuAvg%)" ("Сейчас больше всего грузят:`n" + (Join-Lines $top)) `
      'Если в списке программа, которой ты сейчас пользуешься, — это нормально. Если незнакомое имя и нагрузка держится — смотри раздел «Безопасность».' `
      'Run' 'Открыть диспетчер задач' @{ Exe = 'taskmgr.exe' }
  } else { $okList += "Процессор в простое отдыхает ($cpuAvg%)" }

  if ($bootSec -and $bootSec -gt 60) {
    Add-Finding 'Система' 'warn' "Windows загружается долго: $bootSec сек" 'Обычно виновата автозагрузка — много программ стартует вместе с Windows.' `
      'Посмотри раздел «Автозагрузка» и выключи лишнее.' 'OpenUri' 'Открыть автозагрузку' 'ms-settings:startupapps'
  } elseif ($bootSec) { $okList += "Windows загружается за $bootSec сек" }

  if ($okList) { Add-Finding 'Система' 'ok' 'Процессор, память и загрузка в норме' (Join-Lines $okList) }
}

# ---------- 2. Диски ----------
function Test-Disks {
  $okList = @()
  foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') {
    if (-not $d.Size) { continue }
    $pct = [math]::Round(100 * $d.FreeSpace / $d.Size)
    $txt = '{0} свободно из {1} ({2}%)' -f (Format-Size $d.FreeSpace), (Format-Size $d.Size), $pct
    Add-Metric "Свободно на диске $($d.DeviceID)" ([math]::Round($d.FreeSpace / 1GB, 1)) 'ГБ' 'higher'
    $sev = ''
    if ($pct -lt 10 -or $d.FreeSpace -lt 10GB) { $sev = 'bad' } elseif ($pct -lt 20) { $sev = 'warn' }
    if ($sev) {
      Add-Finding 'Диски' $sev "Мало места на диске $($d.DeviceID) — $txt" `
        'Когда свободно меньше 10–15%, Windows и игры начинают тормозить, а обновления могут не установиться.' `
        'Посмотри раздел «Мусор» — там то, что можно убрать. Встроенное «Хранилище» Windows покажет, что занимает место.' `
        'OpenUri' 'Открыть «Хранилище»' 'ms-settings:storagesense'
    } else { $okList += "$($d.DeviceID) — $txt" }
  }
  if ($okList) { Add-Finding 'Диски' 'ok' 'Места на дисках хватает' (Join-Lines $okList) }

  $pd = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
  foreach ($p in $pd) { $script:Info["Диск: $($p.FriendlyName)"] = "$($p.MediaType), $([math]::Round($p.Size / 1GB)) ГБ, состояние: $($p.HealthStatus)" }
  $badPd = @($pd | Where-Object { $_.HealthStatus -and "$($_.HealthStatus)" -ne 'Healthy' })
  foreach ($p in $badPd) {
    Add-Finding 'Диски' 'bad' "Диск «$($p.FriendlyName)» сообщает о проблемах (состояние: $($p.HealthStatus))" `
      'Диск может скоро выйти из строя — вместе с файлами на нём.' `
      'Срочно скопируй важные файлы на другой диск или в облако. Подробно здоровье диска покажет бесплатная программа CrystalDiskInfo.'
  }
  $de = @(Get-Events @{ LogName = 'System'; ProviderName = 'disk', 'stornvme', 'storahci'; Level = 1, 2, 3; StartTime = $script:Since } | Where-Object { $_.Id -ne 157 })
  if ($de.Count) {
    $by = $de | Group-Object Id | Sort-Object Count -Descending | ForEach-Object { "событие $($_.Name) — $($_.Count) раз, последнее $($_.Group[0].TimeCreated.ToString('dd.MM HH:mm'))" }
    Add-Finding 'Диски' 'warn' "Диск $($de.Count) раз сообщал об ошибках чтения/записи за 30 дней" (Join-Lines $by) `
      'Сделай копию важных файлов. Проверь диск в CrystalDiskInfo; если это внешний диск или флешка — попробуй другой кабель/порт.'
  } elseif (-not $badPd.Count) { Add-Finding 'Диски' 'ok' 'Диски исправны, ошибок в журнале за 30 дней нет' }
}

# ---------- 3. Мусор ----------
function Test-Junk {
  $okList = @()
  $temp = [IO.Path]::GetTempPath().TrimEnd('\')
  $tempB = Get-FolderBytes $temp
  Add-Metric 'Временные файлы (Temp)' ([math]::Round($tempB / 1GB, 2)) 'ГБ' 'lower'
  if ($tempB -ge 500MB) {
    $sev = 'info'; if ($tempB -ge 2GB) { $sev = 'warn' }
    Add-Finding 'Мусор' $sev "Временные файлы занимают $(Format-Size $tempB)" `
      "Папка: $temp`nПрограммы оставляют их после установки и обновлений, обычно они больше не нужны." `
      'Можно перенести в Корзину файлы старше 3 дней — сам выберешь галочками, что именно. Если что-то понадобится — восстановишь из Корзины.' `
      'RecycleOld' 'Выбрать и убрать в Корзину' @{ Path = $temp; Days = 3 }
  } else { $okList += "Временных файлов мало ($(Format-Size $tempB))" }

  $cd = Join-Path $env:LOCALAPPDATA 'CrashDumps'
  $cdB = Get-FolderBytes $cd
  if ($cdB -ge 100MB) {
    $names = Get-ChildItem $cd -File -ErrorAction SilentlyContinue | Group-Object { $_.Name -replace '\.\d+\.dmp$', '' } | ForEach-Object { "$($_.Name) ×$($_.Count)" }
    Add-Finding 'Мусор' 'info' "Отчёты о падениях программ занимают $(Format-Size $cdB)" `
      ("Это «снимки» программ в момент вылета — нужны только разработчикам:`n" + (Join-Lines $names)) `
      'Можно убрать в Корзину.' 'RecycleOld' 'Выбрать и убрать в Корзину' @{ Path = $cd; Days = 0 }
  }

  $sysB = (Get-FolderBytes "$env:windir\SoftwareDistribution\Download") + (Get-FolderBytes "$env:windir\LiveKernelReports")
  if ($sysB -ge 1GB) {
    Add-Finding 'Мусор' 'info' "Системный мусор Windows: около $(Format-Size $sysB)" `
      'Скачанные файлы обновлений и отчёты об ошибках системы.' `
      'Открой «Очистку диска», нажми «Очистить системные файлы» и отметь «Очистка обновлений Windows» и «Файлы журнала». Удаляет сразу (не в Корзину), но это безопасно.' `
      'Run' 'Открыть «Очистку диска»' @{ Exe = 'cleanmgr.exe'; Args = '/d C:' }
  }

  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $binB = 0
  foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') { $binB += Get-FolderBytes ("$($d.DeviceID)\`$Recycle.Bin\$sid") }
  Add-Metric 'В Корзине' ([math]::Round($binB / 1GB, 2)) 'ГБ' 'lower'
  if ($binB -ge 1GB) {
    Add-Finding 'Мусор' 'info' "В Корзине лежит $(Format-Size $binB)" `
      'Файлы в Корзине всё ещё занимают место на диске.' `
      'Загляни в Корзину: если там нет ничего нужного — очисти её сам (правый клик → «Очистить корзину»).' `
      'Run' 'Открыть Корзину' @{ Exe = 'explorer.exe'; Args = 'shell:RecycleBinFolder' }
  } else { $okList += "Корзина почти пустая ($(Format-Size $binB))" }

  $dl = $null
  try { $dl = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch {}
  if (-not $dl) { $dl = Join-Path $env:USERPROFILE 'Downloads' }
  $old = @(Get-ChildItem -LiteralPath $dl -File -ErrorAction SilentlyContinue | Where-Object {
      $_.Extension -in '.exe', '.msi', '.zip', '.rar', '.7z', '.iso' -and $_.Length -gt 50MB -and $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Sort-Object Length -Descending)
  $oldB = ($old | Measure-Object Length -Sum).Sum
  if ($oldB -ge 1GB) {
    Add-Finding 'Мусор' 'info' "Старые установщики и архивы в «Загрузках»: $(Format-Size $oldB)" `
      ("Файлы больше 50 МБ, которым больше месяца:`n" + (Join-Lines ($old | ForEach-Object { "$($_.Name) — $(Format-Size $_.Length)" }) 10)) `
      'Программы уже установлены — установщики обычно не нужны. Выбери галочками, что убрать в Корзину.' `
      'RecycleOld' 'Выбрать и убрать в Корзину' @{ Path = $dl; Days = 30; Extensions = @('.exe', '.msi', '.zip', '.rar', '.7z', '.iso'); MinBytes = 50MB; FilesOnly = $true }
  }

  $hib = Get-Item -LiteralPath 'C:\hiberfil.sys' -Force -ErrorAction SilentlyContinue
  if ($hib -and $hib.Length -ge 6GB) {
    Add-Finding 'Мусор' 'info' "Файл гибернации занимает $(Format-Size $hib.Length)" `
      'Windows держит его для «гибернации» и «быстрого запуска».' `
      'Если гибернацией не пользуешься — её можно выключить командой «powercfg /h off» от администратора. Файл удалится сразу (это безопасно — твоих данных в нём нет), но пропадёт «быстрый запуск». Делай только если места реально не хватает.'
  }

  $shader = (Get-FolderBytes "$env:LOCALAPPDATA\D3DSCache") + (Get-FolderBytes "$env:LOCALAPPDATA\NVIDIA\DXCache") + (Get-FolderBytes "$env:LOCALAPPDATA\AMD\DxCache")
  if ($shader -ge 500MB) { $okList += "Кэш шейдеров ($(Format-Size $shader)) — лучше не трогать, без него игры подтормаживают при запуске" }
  if ($okList) { Add-Finding 'Мусор' 'ok' 'Остальное в порядке' (Join-Lines $okList) }
}

# ---------- 4. Автозагрузка ----------
function Test-Autostart {
  $base = 'Software\Microsoft\Windows\CurrentVersion'
  # Состояние «вкл/выкл» как в Диспетчере задач: ключ = "Где|Тип|Имя"
  $state = @{}
  foreach ($a in @(@('HKCU', 'Run'), @('HKLM', 'Run'), @('HKLM', 'Run32'), @('HKCU', 'StartupFolder'), @('HKLM', 'StartupFolder'))) {
    $k = "$($a[0]):\$base\Explorer\StartupApproved\$($a[1])"
    if (Test-Path $k) {
      (Get-ItemProperty $k).PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object {
        if ($_.Value -is [byte[]] -and $_.Value.Length) { $state["$($a[0])|$($a[1])|$($_.Name)"] = (($_.Value[0] % 2) -eq 0) } }
    }
  }
  $entries = @()
  foreach ($rk in @(@("HKCU:\$base\Run", 'HKCU', 'Run'), @("HKLM:\$base\Run", 'HKLM', 'Run'), @('HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKLM', 'Run32'))) {
    if (Test-Path $rk[0]) {
      (Get-ItemProperty $rk[0]).PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object {
        $leaf = [regex]::Match("$($_.Value)", '([^\\/"]+\.exe)', 'IgnoreCase').Groups[1].Value
        $entries += [pscustomobject]@{ Name = $_.Name; Scope = $rk[1]; Kind = $rk[2]; File = $leaf } }
    }
  }
  foreach ($sf in @(@("$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup", 'HKCU'), @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup", 'HKLM'))) {
    Get-ChildItem -LiteralPath $sf[0] -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
      $entries += [pscustomobject]@{ Name = $_.Name; Scope = $sf[1]; Kind = 'StartupFolder'; File = 'ярлык в папке «Автозагрузка»' } }
  }
  foreach ($e in $entries) {
    $disp = $e.Name -replace '\.lnk$', '' -replace '_[0-9A-Fa-f]{32}$', ''
    if ($disp -eq 'GoogleChromeAutoLaunch') { $disp = 'Google Chrome' }
    $e | Add-Member -NotePropertyName Display -NotePropertyValue $disp -Force
  }
  $on = @($entries | Where-Object { $key = "$($_.Scope)|$($_.Kind)|$($_.Name)"; -not $state.ContainsKey($key) -or $state[$key] } | Sort-Object Display)
  Add-Metric 'Программ в автозагрузке' $on.Count 'шт' 'lower'
  $names = $on | ForEach-Object { $_.Display + $(if ($_.File) { "  ($($_.File))" }) }
  $adv = 'Оставь сразу после включения только нужное: антивирус, драйверы звука/мыши/клавиатуры. Мессенджеры, лаунчеры игр, музыку можно запускать вручную — компьютер будет включаться быстрее. Выключение в автозагрузке ничего не удаляет, включить обратно можно в «Параметры → Приложения → Автозагрузка».'
  if ($on.Count -ge 8) {
    Add-Finding 'Автозагрузка' 'warn' "Вместе с Windows запускается много программ: $($on.Count)" (Join-Lines $names 20) $adv 'DisableStartup' 'Выбрать, что выключить' $on
  } elseif ($on.Count -ge 5) {
    Add-Finding 'Автозагрузка' 'info' "В автозагрузке $($on.Count) программ" (Join-Lines $names 20) $adv 'DisableStartup' 'Выбрать, что выключить' $on
  } else { Add-Finding 'Автозагрузка' 'ok' "Автозагрузка не перегружена ($($on.Count) прогр.)" (Join-Lines $names 20) }

  # Подмена оболочки Windows — классика троянов
  $w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
  $bad = @()
  if ($w.Shell -and $w.Shell.Trim() -notmatch '^explorer(\.exe)?$') { $bad += "Shell = $($w.Shell)" }
  if ($w.Userinit -and $w.Userinit.Trim() -notmatch '^[A-Za-z]:\\Windows\\system32\\userinit\.exe,?$') { $bad += "Userinit = $($w.Userinit)" }
  $wmi = @()
  $wmi += Get-CimInstance -Namespace root\subscription -ClassName CommandLineEventConsumer -ErrorAction SilentlyContinue | ForEach-Object { "команда: $($_.Name)" }
  $wmi += Get-CimInstance -Namespace root\subscription -ClassName ActiveScriptEventConsumer -ErrorAction SilentlyContinue | ForEach-Object { "скрипт: $($_.Name)" }
  if ($bad.Count) {
    Add-Finding 'Автозагрузка' 'bad' 'Подменён запуск Windows (Winlogon)' (Join-Lines $bad) `
      'Так часто прячутся трояны. Запусти полную проверку Защитником или Malwarebytes и не исправляй реестр вручную.' 'OpenUri' 'Открыть Защитник' 'windowsdefender://threat'
  }
  if ($wmi.Count) {
    Add-Finding 'Автозагрузка' 'warn' 'Найдены скрытые WMI-задания автозапуска' (Join-Lines $wmi) `
      'Иногда их ставят программы мониторинга, но часто — майнеры. Запусти полную проверку Защитником.' 'OpenUri' 'Открыть Защитник' 'windowsdefender://threat'
  }

  $sus = @()
  foreach ($t in Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' }) {
    foreach ($a in $t.Actions) {
      $exe = [Environment]::ExpandEnvironmentVariables("$($a.Execute)".Trim('"'))
      if (-not $exe) { continue }
      $leaf = Split-Path $exe -Leaf
      if ($leaf -match '^(powershell|pwsh|wscript|cscript|mshta)(\.exe)?$') { $sus += "$($t.TaskName) → запускает скрипт через $leaf" }
      elseif ($exe -match '\\AppData\\|\\Temp\\|\\Users\\Public\\' -and (Test-Path -LiteralPath $exe)) {
        $s = Get-AuthenticodeSignature -LiteralPath $exe -ErrorAction SilentlyContinue
        if ($s.Status -ne 'Valid') { $sus += "$($t.TaskName) → $leaf (без подписи, из папки пользователя)" }
      }
    }
  }
  if ($sus.Count) {
    Add-Finding 'Автозагрузка' 'warn' "Подозрительные задачи в Планировщике: $($sus.Count)" (Join-Lines $sus) `
      'Не обязательно вирус, но так любят прятаться майнеры. Если имя незнакомо — проверь файл Защитником или на virustotal.com.' `
      'Run' 'Открыть Планировщик заданий' @{ Exe = 'taskschd.msc' }
  }
  if (-not $bad.Count -and -not $wmi.Count -and -not $sus.Count) { Add-Finding 'Автозагрузка' 'ok' 'Скрытого автозапуска (Winlogon, WMI, Планировщик) не найдено' }
}

# ---------- 5. Безопасность ----------
function Test-Security {
  $okList = @()
  $av = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue)
  $third = @($av | Where-Object { $_.displayName -notmatch 'Windows Defender|Microsoft Defender' })
  $script:Info['Антивирус'] = (($av | ForEach-Object { $_.displayName } | Sort-Object -Unique) -join ', ')
  if ($third.Count -ge 2) {
    Add-Finding 'Безопасность' 'warn' "Установлено несколько антивирусов: $(($third.displayName | Sort-Object -Unique) -join ', ')" `
      'Два антивируса мешают друг другу: тормоза, конфликты, иногда даже синие экраны.' `
      'Оставь один, второй удали через «Параметры → Приложения».' 'OpenUri' 'Открыть «Приложения»' 'ms-settings:appsfeatures'
  }
  $mp = $null; try { $mp = Get-MpComputerStatus -ErrorAction Stop } catch {}
  if ($third.Count -eq 0) {
    if ($mp -and -not $mp.RealTimeProtectionEnabled) {
      Add-Finding 'Безопасность' 'bad' 'Защита Windows в реальном времени выключена' 'Других антивирусов нет — компьютер сейчас без защиты.' `
        'Включи «Защиту в реальном времени» в «Безопасности Windows». Если она сама выключается — это признак вируса.' 'OpenUri' 'Открыть Защитник' 'windowsdefender://threatsettings'
    } elseif ($mp) {
      $age = [math]::Floor(((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalDays)
      if ($age -gt 7) {
        Add-Finding 'Безопасность' 'warn' "Базы Защитника не обновлялись $age дн." 'Старые базы не знают новых вирусов.' `
          'Открой «Безопасность Windows» → «Защита от вирусов» → «Обновления защиты» → «Проверить наличие обновлений».' 'OpenUri' 'Открыть Защитник' 'windowsdefender://threat'
      } else { $okList += "Защитник Windows работает, базы свежие ($age дн.)" }
    }
  } else { $okList += "Антивирус: $(($third.displayName | Sort-Object -Unique) -join ', ')" }

  # hosts
  $hosts = @(Get-Content "$env:windir\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^\s*#' -and $_.Trim() -and $_ -notmatch '\slocalhost\s*$' })
  if ($hosts.Count) {
    $danger = @($hosts | Where-Object { $_ -match 'google|microsoft|windowsupdate|kaspersky|eset|drweb|avast|avg\.|virustotal|malwarebytes|bitdefender|norton' })
    $sev = 'info'; if ($danger.Count) { $sev = 'bad' }
    $adv = 'Часто записи добавляют блокировщики рекламы или программы для работы. Если ты их не добавлял, а среди них есть сайты антивирусов или Microsoft — это работа вируса.'
    Add-Finding 'Безопасность' $sev "В файле hosts есть записи: $($hosts.Count)" (Join-Lines ($hosts | ForEach-Object { $_.Trim() }) 10) $adv
  } else { $okList += 'Файл hosts чистый' }

  # прокси
  $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
  if ($ie.ProxyEnable -eq 1 -or $ie.AutoConfigURL) {
    Add-Finding 'Безопасность' 'warn' 'Включён прокси-сервер' "Сервер: $($ie.ProxyServer) $($ie.AutoConfigURL)" `
      'Если ты его не настраивал сам (VPN, работа) — так вредоносы перехватывают трафик. Выключи в настройках прокси.' 'OpenUri' 'Открыть настройки прокси' 'ms-settings:network-proxy'
  } else { $okList += 'Прокси не включён' }

  # нагрузка «без дела» — признак майнера
  $known = 'Idle|System|MsMpEng|Memory Compression|Registry|dwm|audiodg|SearchIndexer|TiWorker|TrustedInstaller|MsMpEngCP|NisSrv|explorer|chrome|msedge|firefox|Discord|Spotify|steam|Code|Claude|Rainmeter|obs64|WmiPrvSE'
  $hogs = @($script:CpuNow | Where-Object { $_.Pct -ge 15 -and $_.Name -notmatch "^($known)$" })
  if ($hogs.Count) {
    Add-Finding 'Безопасность' 'warn' "Процессы грузят процессор прямо сейчас: $(($hogs | ForEach-Object { "$($_.Name) $($_.Pct)%" }) -join ', ')" `
      (Join-Lines ($hogs | ForEach-Object { "$($_.Name) — $($_.Pct)%  $($_.Path)" })) `
      'Если это игра или программа, которую ты сейчас используешь, — всё нормально. Если имя незнакомое и нагрузка держится, когда ты ничего не делаешь, — это признак майнера: запусти полную проверку Защитником.' `
      'OpenUri' 'Открыть Защитник' 'windowsdefender://threat'
  } else { $okList += 'Никто тайком не грузит процессор (майнеров не видно)' }

  # неподписанные программы, запущенные из папок пользователя
  $conn = @{}; Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' } | ForEach-Object { $conn[[int]$_.OwningProcess] = $true }
  $uns = @()
  Get-Process | Where-Object { $_.Path -and $_.Path -match '\\AppData\\|\\Temp\\|\\ProgramData\\|\\Users\\Public\\' -and $_.Path -notmatch '\\WindowsApps\\' } |
    Group-Object Path | ForEach-Object {
      $s = Get-AuthenticodeSignature -LiteralPath $_.Name -ErrorAction SilentlyContinue
      if ($s.Status -ne 'Valid') {
        $net = @($_.Group | Where-Object { $conn.ContainsKey($_.Id) }).Count -gt 0
        $short = $_.Name -replace [regex]::Escape($env:USERPROFILE), '~'
        $uns += [pscustomobject]@{ Text = "$(Split-Path $_.Name -Leaf)$(if ($net) { '  [в сети]' })  —  $short"; Net = $net }
      }
    }
  if ($uns.Count) {
    $sev = 'info'; if (@($uns | Where-Object Net).Count) { $sev = 'warn' }
    Add-Finding 'Безопасность' $sev "Запущены программы без цифровой подписи из папок пользователя: $($uns.Count)" (Join-Lines ($uns | ForEach-Object Text) 15) `
      'Это НЕ обязательно вирус: так работают многие мелкие утилиты, моды и программы для мышек/клавиатур. Если какое-то имя тебе незнакомо — проверь файл Защитником (правый клик → «Проверить») или на virustotal.com.' `
      'OpenUri' 'Открыть Защитник' 'windowsdefender://threat'
  } else { $okList += 'Неизвестных программ без подписи не запущено' }

  if ($okList) { Add-Finding 'Безопасность' 'ok' 'Защита в порядке' (Join-Lines $okList) }
}

# ---------- 6. Браузеры ----------
function Get-ExtName($dir) {
  $v = Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
  if (-not $v) { return $null }
  $mf = Join-Path $v.FullName 'manifest.json'
  if (-not (Test-Path -LiteralPath $mf)) { return $null }
  $raw = Get-Content -LiteralPath $mf -Raw -Encoding UTF8
  $name = ''
  try { $name = ($raw | ConvertFrom-Json -ErrorAction Stop).name } catch {}
  if (-not $name) { $c = @([regex]::Matches($raw, '"name"\s*:\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value }); $name = @($c | Where-Object { $_ -like '__MSG_*' }) + $c | Select-Object -First 1 }
  if ($name -match '^__MSG_(\w+)__$') {
    $key = $Matches[1]; $loc = [regex]::Match($raw, '"default_locale"\s*:\s*"([^"]+)"').Groups[1].Value; $res = ''
    foreach ($l in @('ru', 'en', $loc, 'en_US') | Where-Object { $_ }) {
      $lf = Join-Path $v.FullName "_locales\$l\messages.json"
      if (Test-Path -LiteralPath $lf) {
        $m = [regex]::Match((Get-Content -LiteralPath $lf -Raw -Encoding UTF8), '"(?i:' + [regex]::Escape($key) + ')"\s*:\s*\{[^}]*?"message"\s*:\s*"([^"]+)"')
        if ($m.Success) { $res = $m.Groups[1].Value; break }
      }
    }
    $name = if ($res) { $res } else { Split-Path $dir -Leaf }
  }
  $all = $raw -match '<all_urls>|\\u003Call_urls>|"\*://\*/\*"|"https?://\*/\*"'
  [pscustomobject]@{ Name = $name; All = $all }
}
function Test-Browsers {
  $roots = [ordered]@{
    'Chrome' = @("$env:LOCALAPPDATA\Google\Chrome\User Data", 'chrome.exe', 'chrome://extensions')
    'Edge'   = @("$env:LOCALAPPDATA\Microsoft\Edge\User Data", 'msedge.exe', 'edge://extensions')
    'Brave'  = @("$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data", 'brave.exe', 'brave://extensions')
    'Яндекс' = @("$env:LOCALAPPDATA\Yandex\YandexBrowser\User Data", 'browser.exe', 'browser://tune')
    'Opera'  = @("$env:APPDATA\Opera Software\Opera Stable", 'opera.exe', 'opera://extensions')
  }
  $okSearch = 'google\.|bing\.com|yandex\.|ya\.ru|duckduckgo|ecosia|search\.brave|yahoo\.|startpage|qwant|{google:baseURL}'
  # Компоненты, которые Chrome/Edge ставят сами (Документы офлайн, Платежи, Редактирование Office)
  $builtinIds = 'ghbmnnjooekpmoecnnnilnnbdlolhkhi', 'nmmhkkegccagdldgiimedpiccmgmieda', 'gbkeegbaiigmenfmjfclcdgdpimamgkj', 'pkedcjkdefgpdelpbcmbmeomcjbeemfm'
  $any = $false
  foreach ($b in $roots.Keys) {
    $root, $exe, $url = $roots[$b]
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $any = $true
    $profiles = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
    if ($b -eq 'Opera') { $profiles = @(Get-Item -LiteralPath $root) }
    $list = @(); $allCount = 0; $hijack = @()
    foreach ($pr in $profiles) {
      $plain = Get-Content -LiteralPath (Join-Path $pr.FullName 'Preferences') -Raw -ErrorAction SilentlyContinue
      $prefs = "$plain" + (Get-Content -LiteralPath (Join-Path $pr.FullName 'Secure Preferences') -Raw -ErrorAction SilentlyContinue)
      $se = [regex]::Match($prefs, '"default_search_provider_data":\{"template_url_data":\{.*?"url":"([^"]+)"').Groups[1].Value
      if ($se -and $se -notmatch $okSearch) { $hijack += "профиль $($pr.Name): поиск → $se" }
      Get-ChildItem -LiteralPath (Join-Path $pr.FullName 'Extensions') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $e = Get-ExtName $_.FullName
        if ($e -and $e.Name) {
          $builtin = $_.Name -in $builtinIds
          $tag = if ($builtin) { '  [встроенное от Google]' } elseif ($e.All) { '  [доступ ко всем сайтам]' } else { '' }
          if ($e.All -and -not $builtin) { $allCount++ }
          $list += "$($e.Name)$tag$(if ($profiles.Count -gt 1) { "  ($($pr.Name))" })"
        }
      }
    }
    $list = @($list | Sort-Object -Unique)
    if ($hijack.Count) {
      Add-Finding 'Браузеры' 'warn' "$($b): поиск по умолчанию — нестандартный сайт" (Join-Lines $hijack) `
        'Если ты не выбирал этот поисковик — его подменила программа-угонщик. Верни поиск в настройках браузера и проверь расширения.' `
        'OpenBrowser' "Открыть расширения $b" @{ Exe = $exe; Url = $url }
    }
    if ($list.Count) {
      $sev = 'info'; if ($allCount -ge 6) { $sev = 'warn' }
      Add-Finding 'Браузеры' $sev "$($b): расширений $($list.Count), из них с доступом ко всем сайтам — $allCount" (Join-Lines $list 25) `
        'Каждое расширение замедляет браузер, а расширение с доступом ко всем сайтам видит всё, что ты открываешь (включая почту и банк). Удали те, которыми не пользуешься, и держи только известные.' `
        'OpenBrowser' "Открыть расширения $b" @{ Exe = $exe; Url = $url }
    }
  }
  $pol = @()
  foreach ($k in 'HKLM:\SOFTWARE\Policies\Google\Chrome', 'HKCU:\SOFTWARE\Policies\Google\Chrome', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'HKCU:\SOFTWARE\Policies\Microsoft\Edge',
                 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave', 'HKLM:\SOFTWARE\Policies\YandexBrowser') {
    if (Test-Path $k) {
      $vals = @((Get-ItemProperty $k).PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object Name) + @(Get-ChildItem $k -ErrorAction SilentlyContinue | ForEach-Object PSChildName)
      if ($vals.Count) { $pol += "$($k -replace '^HK(LM|CU):\\SOFTWARE\\Policies\\', ''): $($vals -join ', ')" }
    }
  }
  if ($pol.Count) {
    $sev = 'info'; if ($pol -match 'ExtensionInstallForcelist|DefaultSearchProvider|HomepageLocation|RestoreOnStartupURLs') { $sev = 'warn' }
    Add-Finding 'Браузеры' $sev 'Браузером управляют «политики»' (Join-Lines $pol) `
      'Политики обычно ставит работа/школа. Если компьютер личный, а там принудительные расширения, поиск или стартовая страница — так закрепляются угонщики браузера. Проверь компьютер Защитником или AdwCleaner.'
  }
  if ($any -and -not $pol.Count) { Add-Finding 'Браузеры' 'ok' 'Браузерами никто не управляет «политиками», поиск не подменён' }
}

# ---------- 7. Стабильность ----------
function Test-Stability {
  $okList = @()
  $kp = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $script:Since })
  Add-Metric 'Аварийных выключений за 30 дней' $kp.Count 'шт' 'lower'
  if ($kp.Count) {
    $lines = $kp | Select-Object -First 10 | ForEach-Object { $d = Get-EventData $_; "$($_.TimeCreated.ToString('dd.MM.yyyy HH:mm'))$(if ($d.BugcheckCode -and $d.BugcheckCode -ne '0') { ' — с синим экраном' } elseif ($d.SleepInProgress -and $d.SleepInProgress -ne '0') { ' — во время сна' })" }
    $sev = 'info'; if ($kp.Count -ge 3) { $sev = 'warn' }
    Add-Finding 'Стабильность' $sev "Компьютер выключался аварийно: $($kp.Count) раз за 30 дней" (Join-Lines $lines 10) `
      'Без синего экрана это значит: пропадал свет, компьютер зависал намертво или его выключали кнопкой. Если свет не отключали — проверь температуры, блок питания и разгон. Если отключали — компьютер не виноват (поможет ИБП).' `
      'Run' 'Открыть журнал стабильности' @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += 'Аварийных выключений не было' }

  $bs = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $script:Since })
  Add-Metric 'Синих экранов за 30 дней' $bs.Count 'шт' 'lower'
  if ($bs.Count) {
    $codes = $bs | ForEach-Object { "$($_.TimeCreated.ToString('dd.MM HH:mm')) — код $([regex]::Match($_.Message, '0x[0-9a-fA-F]{8}').Value)" }
    Add-Finding 'Стабильность' 'bad' "Синие экраны: $($bs.Count) за 30 дней" (Join-Lines $codes) `
      'Чаще всего виноваты драйверы, разгон или оперативная память. Запиши код ошибки и поищи его в интернете; проверь память «Средством проверки памяти Windows» (mdsched).' `
      'Run' 'Открыть журнал стабильности' @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += 'Синих экранов не было' }

  $wh = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $script:Since })
  if ($wh.Count) {
    Add-Finding 'Стабильность' 'warn' "Аппаратные ошибки (WHEA): $($wh.Count) за 30 дней" "Последняя: $($wh[0].TimeCreated.ToString('dd.MM.yyyy HH:mm'))" `
      'Железо сообщает об ошибках — процессор, память или PCIe-устройства. Частая причина — разгон или XMP-профиль памяти. Если разгона нет и ошибок много — стоит показать компьютер мастеру.'
  }

  $gr = @(Get-Events @{ LogName = 'System'; Level = 1, 2, 3; StartTime = $script:Since } | Where-Object { $_.Id -eq 4101 -or $_.ProviderName -match 'nvlddmkm|amdkmdag' })
  if ($gr.Count) {
    Add-Finding 'Стабильность' 'warn' "Драйвер видеокарты перезапускался/сбоил: $($gr.Count) раз" "Последний раз: $($gr[0].TimeCreated.ToString('dd.MM.yyyy HH:mm'))" `
      'Экран мигал или игра вылетала. Обнови драйвер с сайта NVIDIA/AMD (чистая установка), убери разгон видеокарты, проверь температуры.'
  } else { $okList += 'Видеодрайвер не сбоил' }

  $ac = @(Get-Events @{ LogName = 'Application'; Id = 1000; StartTime = $script:Since } | ForEach-Object { $d = ([xml]$_.ToXml()).Event.EventData.Data; "$($d[0].'#text')" } | Group-Object | Sort-Object Count -Descending)
  $total = ($ac | Measure-Object Count -Sum).Sum
  Add-Metric 'Вылетов программ за 30 дней' ([int]$total) 'шт' 'lower'
  $freq = @($ac | Where-Object Count -ge 5)
  if ($freq.Count) {
    Add-Finding 'Стабильность' 'warn' "Часто вылетают программы: $(($freq | Select-Object -First 3 | ForEach-Object Name) -join ', ')" (Join-Lines ($ac | Select-Object -First 8 | ForEach-Object { "$($_.Name) — $($_.Count) раз" })) `
      'Переустанови или обнови эти программы. Если вылетают сразу многие — проверь память (mdsched) и разгон.' `
      'Run' 'Открыть журнал стабильности' @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += "Программы вылетали редко ($([int]$total) раз за месяц)" }

  if ($okList) { Add-Finding 'Стабильность' 'ok' 'Со стабильностью в основном порядок' (Join-Lines $okList) }
}

# ---------- 8. Игры и FPS ----------
function Test-Gaming {
  $okList = @()
  $scheme = (powercfg /getactivescheme) -join ' '
  $planName = [regex]::Match($scheme, '\(([^)]+)\)').Groups[1].Value
  $script:Info['Схема питания'] = $planName
  $laptop = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count -gt 0
  if ($scheme -match 'a1841308-3803' -or $planName -match 'saver|эконом') {
    $sev = 'warn'; if ($laptop) { $sev = 'info' }
    Add-Finding 'Игры и FPS' $sev "Включена схема питания «$planName»" 'Процессор специально притормаживается ради экономии энергии.' `
      'Для игр и работы включи «Сбалансированную» схему (вернуть можно в «Панель управления → Электропитание»).' 'SetPowerPlan' 'Включить «Сбалансированную»' $null
  } else { $okList += "Схема питания: $planName" }

  $gcs = Get-ItemProperty 'HKCU:\System\GameConfigStore' -ErrorAction SilentlyContinue
  $dvr = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -ErrorAction SilentlyContinue
  $confirm = ''
  if ($dvr.HistoricalCaptureEnabled -eq 1) {
    Add-Finding 'Игры и FPS' 'warn' 'Включена фоновая запись игр (Xbox Game Bar)' 'Windows постоянно записывает последние минуты игры в фоне — это отнимает FPS.' `
      'Если не сохраняешь клипы «задним числом» — выключи.' 'DisableGameDVR' 'Выключить фоновую запись' $null $confirm
  } elseif ($gcs.GameDVR_Enabled -ne 0) {
    Add-Finding 'Игры и FPS' 'info' 'Запись игр Xbox Game Bar включена' 'Фоновая запись выключена, так что влияние небольшое.' `
      'Если клипами через Win+Alt+R не пользуешься — можно выключить совсем.' 'DisableGameDVR' 'Выключить запись игр' $null $confirm
  } else { $okList += 'Запись игр Xbox Game Bar выключена' }

  $gb = Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -ErrorAction SilentlyContinue
  if ($gb.AutoGameModeEnabled -eq 0) {
    Add-Finding 'Игры и FPS' 'info' 'Игровой режим Windows выключен' 'Игровой режим даёт игре приоритет над фоновыми задачами.' `
      'Включи «Игровой режим».' 'EnableGameMode' 'Включить игровой режим' $null
  } else { $okList += 'Игровой режим включён' }

  # Частота мониторов: текущая vs максимальная при том же разрешении
  try {
    if (-not ('PcCheck.Disp' -as [type])) {
      Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
namespace PcCheck {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  public static class Disp {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
    public static int[] Info(string dev) {
      DEVMODE dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
      if (!EnumDisplaySettings(dev, -1, ref dm)) return null;
      int w = dm.dmPelsWidth, h = dm.dmPelsHeight, cur = dm.dmDisplayFrequency, max = cur;
      for (int i = 0; i < 2000; i++) {
        DEVMODE m = new DEVMODE(); m.dmSize = dm.dmSize;
        if (!EnumDisplaySettings(dev, i, ref m)) break;
        if (((m.dmPelsWidth == w && m.dmPelsHeight == h) || (m.dmPelsWidth == h && m.dmPelsHeight == w)) && m.dmDisplayFrequency > max) max = m.dmDisplayFrequency;
      }
      return new int[] { w, h, cur, max };
    }
  }
}
'@
    }
    Add-Type -AssemblyName System.Windows.Forms
    $n = 0
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
      $n++
      $r = [PcCheck.Disp]::Info($s.DeviceName)
      if (-not $r) { continue }
      $label = "Монитор $n$(if ($s.Primary) { ' (основной)' })"
      $script:Info[$label] = "$($r[0])×$($r[1]), $($r[2]) Гц (максимум $($r[3]) Гц)"
      if ($r[3] -gt $r[2] + 1) {
        Add-Finding 'Игры и FPS' 'warn' "$label работает на $($r[2]) Гц, а умеет $($r[3]) Гц" `
          'Монитор показывает меньше кадров, чем может, — картинка менее плавная (в играх тоже).' `
          "Открой «Параметры → Дисплей → Расширенные параметры дисплея», выбери этот монитор и поставь $($r[3]) Гц." `
          'OpenUri' 'Открыть параметры дисплея' 'ms-settings:display-advanced'
      } else { $okList += "$label на максимальной частоте ($($r[2]) Гц)" }
    }
  } catch {}

  $ov = @(Get-Process | Where-Object { $_.Name -match 'overlay|GameBar$|Medal|Overwolf|RTSS|MSIAfterburner|NVIDIA Share|RadeonSoftware|Discord$|steamwebhelper' } | Group-Object Name | ForEach-Object Name)
  if ($ov.Count -ge 3) {
    Add-Finding 'Игры и FPS' 'info' "Запущено несколько программ с оверлеями: $($ov.Count)" (Join-Lines $ov) `
      'Оверлеи рисуют поверх игры и могут отнимать FPS. Оставь один, в остальных отключи оверлей в их настройках (в Discord — два переключателя: «Оверлей» и «Устаревший оверлей»).'
  }
  if ($okList) { Add-Finding 'Игры и FPS' 'ok' 'Для игр настроено нормально' (Join-Lines $okList) }
}

# ---------- 9. Обновления ----------
function Test-Updates {
  $last = Get-HotFix -ErrorAction SilentlyContinue | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1
  if ($last) {
    $days = [math]::Floor(((Get-Date) - $last.InstalledOn).TotalDays)
    Add-Metric 'Дней с последнего обновления Windows' $days 'дн.' 'lower'
    if ($days -gt 60) {
      Add-Finding 'Обновления' 'warn' "Windows не обновлялась $days дн." 'Без обновлений остаются открытыми дыры, через которые заходят вирусы.' `
        'Открой «Центр обновления Windows» и нажми «Проверить наличие обновлений».' 'OpenUri' 'Открыть Центр обновления' 'ms-settings:windowsupdate'
    } else { Add-Finding 'Обновления' 'ok' "Windows обновлялась $days дн. назад" }
  }
  if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
    Add-Finding 'Обновления' 'info' 'Обновления ждут перезагрузки' 'Часть обновлений установится только после перезагрузки.' 'Перезагрузи компьютер, когда будет удобно.'
  }
}

# ---------- главный запуск ----------
function Invoke-PcChecks {
  param($Sync)
  $ErrorActionPreference = 'SilentlyContinue'
  $script:Findings = New-Object System.Collections.ArrayList
  $script:Metrics = New-Object System.Collections.ArrayList
  $script:Info = [ordered]@{}
  $script:CpuNow = @()
  $script:Since = (Get-Date).AddDays(-30)
  $steps = [ordered]@{
    'Test-System'    = 'Смотрю процессор, память и загрузку'
    'Test-Disks'     = 'Проверяю диски'
    'Test-Junk'      = 'Ищу мусор'
    'Test-Autostart' = 'Смотрю автозагрузку'
    'Test-Security'  = 'Ищу майнеров и вирусы'
    'Test-Browsers'  = 'Проверяю браузеры'
    'Test-Stability' = 'Читаю журнал сбоев за 30 дней'
    'Test-Gaming'    = 'Проверяю настройки для игр'
    'Test-Updates'   = 'Проверяю обновления'
  }
  $i = 0
  foreach ($k in $steps.Keys) {
    if ($Sync) { $Sync.Status = $steps[$k] + '...'; $Sync.Progress = [int](100 * $i / $steps.Count) }
    try { & $k } catch { Add-Finding 'Программа' 'info' ("Часть проверки не получилась: " + $steps[$k]) $_.Exception.Message }
    $i++
  }
  if ($Sync) { $Sync.Progress = 100; $Sync.Status = 'Готово' }
  [pscustomobject]@{ Computer = $env:COMPUTERNAME; Date = Get-Date; Info = $script:Info; Metrics = @($script:Metrics); Findings = @($script:Findings) }
}
