# PC Checkup — diagnostics engine.
# READ-ONLY: changes no files, registry or services. No admin rights needed.
# Logic follows the windows-pc-checkup skill (Phase 1 — look).

. (Join-Path $PSScriptRoot 'Lang.ps1')

# ---------- helpers ----------
function Add-Finding {
  param([string]$Category, [string]$Severity, [string]$Title, [string]$Detail = '', [string]$Advice = '',
        [string]$Action = '', [string]$ActionLabel = '', $ActionData = $null, [string]$Confirm = '')
  [void]$script:Findings.Add([pscustomobject]@{
    Category = $Category; Severity = $Severity; Title = $Title; Detail = $Detail; Advice = $Advice
    Action = $Action; ActionLabel = $ActionLabel; ActionData = $ActionData; Confirm = $Confirm; Done = $false })
}
function Add-Metric([string]$Name, $Value, [string]$Unit, [string]$Better, [string]$Key = '') {
  if (-not $Key) { $Key = $Name }
  [void]$script:Metrics.Add([pscustomobject]@{ Key = $Key; Name = $Name; Value = $Value; Unit = $Unit; Better = $Better })
}
function Get-FolderBytes([string]$Path) {
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return [double]0 }
  $s = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
  if ($s) { [double]$s } else { [double]0 }
}
function Format-Size([double]$Bytes) {
  if ($Bytes -ge 1GB) { return ('{0:N1} {1}' -f ($Bytes / 1GB), (L 'ГБ' 'GB')) }
  if ($Bytes -ge 1MB) { return ('{0:N0} {1}' -f ($Bytes / 1MB), (L 'МБ' 'MB')) }
  return ('{0:N0} {1}' -f ($Bytes / 1KB), (L 'КБ' 'KB'))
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
  # CPU load per process right now (2-second sample)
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
  if ($arr.Count -gt $Max) { $out += (L "...и ещё $($arr.Count - $Max)" "...and $($arr.Count - $Max) more") }
  ($out | ForEach-Object { "• $_" }) -join "`n"
}
$script:CatSystem = $null  # filled per run (category names depend on language)
function Set-Categories {
  $script:Cat = @{
    System = (L 'Система' 'System'); Disks = (L 'Диски' 'Disks'); Junk = (L 'Мусор' 'Junk files'); Autostart = (L 'Автозагрузка' 'Startup')
    Security = (L 'Безопасность' 'Security'); Browsers = (L 'Браузеры' 'Browsers'); Stability = (L 'Стабильность' 'Stability')
    Gaming = (L 'Игры и FPS' 'Gaming & FPS'); Updates = (L 'Обновления' 'Updates'); App = (L 'Программа' 'App')
  }
}

# ---------- 1. System ----------
function Test-System {
  $KC = $script:Cat.System
  $os = Get-CimInstance Win32_OperatingSystem
  $cpu = @(Get-CimInstance Win32_Processor)[0]
  $cs = Get-CimInstance Win32_ComputerSystem
  $nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
  $gpus = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -and $_.Name -notmatch 'Virtual|Remote|Parsec|Meta|Mirage|DisplayLink|Basic Display' })

  $script:Info[(L 'Компьютер' 'Computer')] = ("$($cs.Manufacturer) $($cs.Model)").Trim()
  $script:Info['Windows'] = "$($os.Caption) $($nt.DisplayVersion) ($(L 'сборка' 'build') $($os.BuildNumber))"
  $script:Info[(L 'Процессор' 'CPU')] = "$($cpu.Name.Trim()) — $($cpu.NumberOfCores) $(L 'ядер' 'cores') / $($cpu.NumberOfLogicalProcessors) $(L 'потоков' 'threads')"
  $script:Info[(L 'Видеокарта' 'Graphics')] = (($gpus | ForEach-Object { $_.Name }) -join '; ')
  $ramTotal = [double]$os.TotalVisibleMemorySize * 1KB
  $script:Info[(L 'Оперативная память' 'RAM')] = Format-Size $ramTotal

  # Idle CPU load (this counter class is not localized)
  $vals = for ($i = 0; $i -lt 3; $i++) {
    (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
    Start-Sleep -Milliseconds 700
  }
  $cpuAvg = [math]::Round(($vals | Measure-Object -Average).Average)
  Add-Metric (L 'Загрузка процессора в простое' 'Idle CPU load') $cpuAvg '%' 'lower' 'cpu'
  try {
    $g = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop |
         Where-Object { $_.Name -match 'engtype_3D' } | Measure-Object UtilizationPercentage -Sum
    Add-Metric (L 'Загрузка видеокарты в простое' 'Idle GPU load') ([math]::Min(100, [math]::Round($g.Sum))) '%' 'lower' 'gpu'
  } catch {}

  $script:CpuNow = @(Get-CpuNow)

  $ramUsed = $ramTotal - [double]$os.FreePhysicalMemory * 1KB
  $ramPct = [math]::Round(100 * $ramUsed / $ramTotal)
  Add-Metric (L 'Память занята' 'RAM in use') $ramPct '%' 'lower' 'ram'
  $up = (Get-Date) - $os.LastBootUpTime
  Add-Metric (L 'Без перезагрузки' 'Since last restart') ([math]::Round($up.TotalDays, 1)) (L 'дн.' 'days') 'lower' 'uptime'
  if ($up.TotalMinutes -lt 10) { $script:Info['!'] = (L 'Компьютер включён меньше 10 минут — нагрузка «в простое» может быть завышена, программы ещё запускаются.' 'The PC was started less than 10 minutes ago — idle load may look higher than usual while programs are still starting.') }

  # Boot time
  $bootSec = $null
  $bp = Get-Events @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } 1
  if ($bp.Count) { $d = Get-EventData $bp[0]; if ($d.BootTime) { $bootSec = [math]::Round([int]$d.BootTime / 1000) } }
  if ($bootSec) { Add-Metric (L 'Время загрузки Windows' 'Windows boot time') $bootSec (L 'сек' 'sec') 'lower' 'boot' }
  else {
    $st = Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12 } 1
    $lg = Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Winlogon'; Id = 7001 } 1
    if ($st.Count -and $lg.Count -and $lg[0].TimeCreated -gt $st[0].TimeCreated) {
      Add-Metric (L 'От включения до входа (с вводом пароля)' 'Power-on to sign-in (incl. password)') ([math]::Round(($lg[0].TimeCreated - $st[0].TimeCreated).TotalSeconds)) (L 'сек' 'sec') 'lower' 'logon'
    }
  }

  $okList = @()
  if ($up.TotalDays -ge 7) {
    Add-Finding $KC 'info' (L ("Компьютер не перезагружался {0:N0} дн." -f $up.TotalDays) ("The PC hasn't been restarted for {0:N0} days" -f $up.TotalDays)) `
      (L 'За долгую работу без перезагрузки в памяти копится «мусор», а часть обновлений Windows ждёт перезагрузки.' 'Running for a long time without a restart leaves leftovers in memory, and some Windows updates wait for a restart.') `
      (L 'Сделай именно «Перезагрузку». Обычное «Завершение работы» при включённом быстром запуске Windows не обнуляет систему полностью.' 'Use "Restart" specifically. With Fast Startup on, a normal "Shut down" does not fully reset Windows.')
  } else { $okList += (L ("Перезагружался недавно ({0:N1} дн. назад)" -f $up.TotalDays) ("Restarted recently ({0:N1} days ago)" -f $up.TotalDays)) }

  if ($ramPct -ge 85) {
    $top = Get-Process | Group-Object Name | ForEach-Object { [pscustomobject]@{ N = $_.Name; B = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum } } |
           Sort-Object B -Descending | Select-Object -First 6 | ForEach-Object { "$($_.N) — $(Format-Size $_.B)" }
    Add-Finding $KC 'warn' (L "Память почти вся занята ($ramPct%)" "Memory is almost full ($ramPct%)") ((L "Больше всего памяти сейчас едят:`n" "Using the most memory right now:`n") + (Join-Lines $top)) `
      (L 'Закрой программы, которыми не пользуешься (особенно лишние вкладки браузера). Если так постоянно — компьютеру не хватает оперативной памяти.' 'Close programs you are not using (especially extra browser tabs). If it is always like this, the PC needs more RAM.') `
      'Run' (L 'Открыть диспетчер задач' 'Open Task Manager') @{ Exe = 'taskmgr.exe' }
  } else { $okList += (L "Памяти хватает (занято $ramPct%)" "Enough memory ($ramPct% in use)") }

  if ($cpuAvg -ge 25) {
    $top = $script:CpuNow | Where-Object { $_.Name -notin 'Idle', 'System' } | Select-Object -First 5 | ForEach-Object { "$($_.Name) — $($_.Pct)%" }
    Add-Finding $KC 'warn' (L "Процессор загружен даже без дела ($cpuAvg%)" "CPU is busy even when idle ($cpuAvg%)") ((L "Сейчас больше всего грузят:`n" "Top CPU users right now:`n") + (Join-Lines $top)) `
      (L 'Если в списке программа, которой ты сейчас пользуешься, — это нормально. Если незнакомое имя и нагрузка держится — смотри раздел «Безопасность».' 'If it is a program you are using right now, that is fine. If the name is unfamiliar and the load stays, check the Security section.') `
      'Run' (L 'Открыть диспетчер задач' 'Open Task Manager') @{ Exe = 'taskmgr.exe' }
  } else { $okList += (L "Процессор в простое отдыхает ($cpuAvg%)" "CPU is resting when idle ($cpuAvg%)") }

  if ($bootSec -and $bootSec -gt 60) {
    Add-Finding $KC 'warn' (L "Windows загружается долго: $bootSec сек" "Windows takes long to boot: $bootSec sec") (L 'Обычно виновата автозагрузка — много программ стартует вместе с Windows.' 'Usually caused by startup apps — too many programs start together with Windows.') `
      (L 'Посмотри раздел «Автозагрузка» и выключи лишнее.' 'Check the Startup section and turn off what you do not need.') 'OpenUri' (L 'Открыть автозагрузку' 'Open Startup apps') 'ms-settings:startupapps'
  } elseif ($bootSec) { $okList += (L "Windows загружается за $bootSec сек" "Windows boots in $bootSec sec") }

  if ($okList) { Add-Finding $KC 'ok' (L 'Процессор, память и загрузка в норме' 'CPU, memory and boot time are fine') (Join-Lines $okList) }
}

# ---------- 2. Disks ----------
function Test-Disks {
  $KC = $script:Cat.Disks
  $okList = @()
  foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') {
    if (-not $d.Size) { continue }
    $pct = [math]::Round(100 * $d.FreeSpace / $d.Size)
    $txt = L ('{0} свободно из {1} ({2}%)' -f (Format-Size $d.FreeSpace), (Format-Size $d.Size), $pct) ('{0} free of {1} ({2}%)' -f (Format-Size $d.FreeSpace), (Format-Size $d.Size), $pct)
    Add-Metric (L "Свободно на диске $($d.DeviceID)" "Free space on $($d.DeviceID)") ([math]::Round($d.FreeSpace / 1GB, 1)) (L 'ГБ' 'GB') 'higher' "free-$($d.DeviceID)"
    $sev = ''
    if ($pct -lt 10 -or $d.FreeSpace -lt 10GB) { $sev = 'bad' } elseif ($pct -lt 20) { $sev = 'warn' }
    if ($sev) {
      Add-Finding $KC $sev (L "Мало места на диске $($d.DeviceID) — $txt" "Low disk space on $($d.DeviceID) — $txt") `
        (L 'Когда свободно меньше 10–15%, Windows и игры начинают тормозить, а обновления могут не установиться.' 'With less than 10–15% free, Windows and games slow down and updates may fail to install.') `
        (L 'Посмотри раздел «Мусор» — там то, что можно убрать. Встроенное «Хранилище» Windows покажет, что занимает место.' 'See the Junk files section for things you can remove. Windows "Storage" settings show what takes up space.') `
        'OpenUri' (L 'Открыть «Хранилище»' 'Open Storage settings') 'ms-settings:storagesense'
    } else { $okList += "$($d.DeviceID) — $txt" }
  }
  if ($okList) { Add-Finding $KC 'ok' (L 'Места на дисках хватает' 'Enough free disk space') (Join-Lines $okList) }

  $pd = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
  foreach ($p in $pd) { $script:Info["$(L 'Диск' 'Disk'): $($p.FriendlyName)"] = "$($p.MediaType), $([math]::Round($p.Size / 1GB)) $(L 'ГБ' 'GB'), $(L 'состояние' 'health'): $($p.HealthStatus)" }
  $badPd = @($pd | Where-Object { $_.HealthStatus -and "$($_.HealthStatus)" -ne 'Healthy' })
  foreach ($p in $badPd) {
    Add-Finding $KC 'bad' (L "Диск «$($p.FriendlyName)» сообщает о проблемах (состояние: $($p.HealthStatus))" "Disk ""$($p.FriendlyName)"" reports problems (health: $($p.HealthStatus))") `
      (L 'Диск может скоро выйти из строя — вместе с файлами на нём.' 'The disk may fail soon — together with the files on it.') `
      (L 'Срочно скопируй важные файлы на другой диск или в облако. Подробно здоровье диска покажет бесплатная программа CrystalDiskInfo.' 'Back up important files to another disk or the cloud right away. The free CrystalDiskInfo tool shows disk health in detail.')
  }
  $de = @(Get-Events @{ LogName = 'System'; ProviderName = 'disk', 'stornvme', 'storahci'; Level = 1, 2, 3; StartTime = $script:Since } | Where-Object { $_.Id -ne 157 })
  if ($de.Count) {
    $by = $de | Group-Object Id | Sort-Object Count -Descending | ForEach-Object { L "событие $($_.Name) — $($_.Count) раз, последнее $($_.Group[0].TimeCreated.ToString('dd.MM HH:mm'))" "event $($_.Name) — $($_.Count) times, last $($_.Group[0].TimeCreated.ToString('dd.MM HH:mm'))" }
    Add-Finding $KC 'warn' (L "Диск $($de.Count) раз сообщал об ошибках чтения/записи за 30 дней" "Disk reported read/write errors $($de.Count) times in 30 days") (Join-Lines $by) `
      (L 'Сделай копию важных файлов. Проверь диск в CrystalDiskInfo; если это внешний диск или флешка — попробуй другой кабель/порт.' 'Back up important files. Check the disk in CrystalDiskInfo; if it is an external drive or USB stick, try another cable/port.')
  } elseif (-not $badPd.Count) { Add-Finding $KC 'ok' (L 'Диски исправны, ошибок в журнале за 30 дней нет' 'Disks are healthy, no errors logged in 30 days') }
}

# ---------- 3. Junk ----------
function Test-Junk {
  $KC = $script:Cat.Junk
  $pick = L 'Выбрать и убрать в Корзину' 'Choose & move to Recycle Bin'
  $okList = @()
  $temp = [IO.Path]::GetTempPath().TrimEnd('\')
  $tempB = Get-FolderBytes $temp
  Add-Metric (L 'Временные файлы (Temp)' 'Temporary files (Temp)') ([math]::Round($tempB / 1GB, 2)) (L 'ГБ' 'GB') 'lower' 'temp'
  if ($tempB -ge 500MB) {
    $sev = 'info'; if ($tempB -ge 2GB) { $sev = 'warn' }
    Add-Finding $KC $sev (L "Временные файлы занимают $(Format-Size $tempB)" "Temporary files take $(Format-Size $tempB)") `
      (L "Папка: $temp`nПрограммы оставляют их после установки и обновлений, обычно они больше не нужны." "Folder: $temp`nPrograms leave them behind after installs and updates; usually they are no longer needed.") `
      (L 'Можно перенести в Корзину файлы старше 3 дней — сам выберешь галочками, что именно. Если что-то понадобится — восстановишь из Корзины.' 'Files older than 3 days can be moved to the Recycle Bin — you pick exactly which ones. Anything you need can be restored from the Bin.') `
      'RecycleOld' $pick @{ Path = $temp; Days = 3 }
  } else { $okList += (L "Временных файлов мало ($(Format-Size $tempB))" "Few temporary files ($(Format-Size $tempB))") }

  $cd = Join-Path $env:LOCALAPPDATA 'CrashDumps'
  $cdB = Get-FolderBytes $cd
  if ($cdB -ge 100MB) {
    $names = Get-ChildItem $cd -File -ErrorAction SilentlyContinue | Group-Object { $_.Name -replace '\.\d+\.dmp$', '' } | ForEach-Object { "$($_.Name) ×$($_.Count)" }
    Add-Finding $KC 'info' (L "Отчёты о падениях программ занимают $(Format-Size $cdB)" "Program crash dumps take $(Format-Size $cdB)") `
      ((L "Это «снимки» программ в момент вылета — нужны только разработчикам:`n" "Snapshots of programs at the moment they crashed — only useful to developers:`n") + (Join-Lines $names)) `
      (L 'Можно убрать в Корзину.' 'Can be moved to the Recycle Bin.') 'RecycleOld' $pick @{ Path = $cd; Days = 0 }
  }

  $sysB = (Get-FolderBytes "$env:windir\SoftwareDistribution\Download") + (Get-FolderBytes "$env:windir\LiveKernelReports")
  if ($sysB -ge 1GB) {
    Add-Finding $KC 'info' (L "Системный мусор Windows: около $(Format-Size $sysB)" "Windows system junk: about $(Format-Size $sysB)") `
      (L 'Скачанные файлы обновлений и отчёты об ошибках системы.' 'Downloaded update files and system error reports.') `
      (L 'Открой «Очистку диска», нажми «Очистить системные файлы» и отметь «Очистка обновлений Windows» и «Файлы журнала». Удаляет сразу (не в Корзину), но это безопасно.' 'Open Disk Cleanup, click "Clean up system files" and tick "Windows Update Cleanup" and log files. It deletes right away (not to the Recycle Bin), but it is safe.') `
      'Run' (L 'Открыть «Очистку диска»' 'Open Disk Cleanup') @{ Exe = 'cleanmgr.exe'; Args = '/d C:' }
  }

  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $binB = 0
  foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') { $binB += Get-FolderBytes ("$($d.DeviceID)\`$Recycle.Bin\$sid") }
  Add-Metric (L 'В Корзине' 'In the Recycle Bin') ([math]::Round($binB / 1GB, 2)) (L 'ГБ' 'GB') 'lower' 'bin'
  if ($binB -ge 1GB) {
    Add-Finding $KC 'info' (L "В Корзине лежит $(Format-Size $binB)" "The Recycle Bin holds $(Format-Size $binB)") `
      (L 'Файлы в Корзине всё ещё занимают место на диске.' 'Files in the Recycle Bin still take up disk space.') `
      (L 'Загляни в Корзину: если там нет ничего нужного — очисти её сам (правый клик → «Очистить корзину»).' 'Have a look: if nothing there is needed, empty it yourself (right-click → "Empty Recycle Bin").') `
      'Run' (L 'Открыть Корзину' 'Open Recycle Bin') @{ Exe = 'explorer.exe'; Args = 'shell:RecycleBinFolder' }
  } else { $okList += (L "Корзина почти пустая ($(Format-Size $binB))" "Recycle Bin is almost empty ($(Format-Size $binB))") }

  $dl = $null
  try { $dl = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch {}
  if (-not $dl) { $dl = Join-Path $env:USERPROFILE 'Downloads' }
  $old = @(Get-ChildItem -LiteralPath $dl -File -ErrorAction SilentlyContinue | Where-Object {
      $_.Extension -in '.exe', '.msi', '.zip', '.rar', '.7z', '.iso' -and $_.Length -gt 50MB -and $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Sort-Object Length -Descending)
  $oldB = ($old | Measure-Object Length -Sum).Sum
  if ($oldB -ge 1GB) {
    Add-Finding $KC 'info' (L "Старые установщики и архивы в «Загрузках»: $(Format-Size $oldB)" "Old installers and archives in Downloads: $(Format-Size $oldB)") `
      ((L "Файлы больше 50 МБ, которым больше месяца:`n" "Files over 50 MB older than a month:`n") + (Join-Lines ($old | ForEach-Object { "$($_.Name) — $(Format-Size $_.Length)" }) 10)) `
      (L 'Программы уже установлены — установщики обычно не нужны. Выбери галочками, что убрать в Корзину.' 'The programs are already installed — installers are usually not needed. Tick what to move to the Recycle Bin.') `
      'RecycleOld' $pick @{ Path = $dl; Days = 30; Extensions = @('.exe', '.msi', '.zip', '.rar', '.7z', '.iso'); MinBytes = 50MB; FilesOnly = $true }
  }

  $hib = Get-Item -LiteralPath 'C:\hiberfil.sys' -Force -ErrorAction SilentlyContinue
  if ($hib -and $hib.Length -ge 6GB) {
    Add-Finding $KC 'info' (L "Файл гибернации занимает $(Format-Size $hib.Length)" "The hibernation file takes $(Format-Size $hib.Length)") `
      (L 'Windows держит его для «гибернации» и «быстрого запуска».' 'Windows keeps it for Hibernate and Fast Startup.') `
      (L 'Если гибернацией не пользуешься — её можно выключить командой «powercfg /h off» от администратора. Файл удалится сразу (это безопасно — твоих данных в нём нет), но пропадёт «быстрый запуск». Делай только если места реально не хватает.' 'If you do not use hibernation, you can turn it off with "powercfg /h off" as administrator. The file is deleted at once (safe — it holds none of your data), but Fast Startup goes away too. Only do it if you really need the space.')
  }

  $shader = (Get-FolderBytes "$env:LOCALAPPDATA\D3DSCache") + (Get-FolderBytes "$env:LOCALAPPDATA\NVIDIA\DXCache") + (Get-FolderBytes "$env:LOCALAPPDATA\AMD\DxCache")
  if ($shader -ge 500MB) { $okList += (L "Кэш шейдеров ($(Format-Size $shader)) — лучше не трогать, без него игры подтормаживают при запуске" "Shader cache ($(Format-Size $shader)) — better leave it, without it games stutter on launch") }
  if ($okList) { Add-Finding $KC 'ok' (L 'Остальное в порядке' 'Everything else is fine') (Join-Lines $okList) }
}

# ---------- 4. Startup ----------
function Test-Autostart {
  $KC = $script:Cat.Autostart
  $base = 'Software\Microsoft\Windows\CurrentVersion'
  # On/off state as in Task Manager: key = "Scope|Kind|Name"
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
      $entries += [pscustomobject]@{ Name = $_.Name; Scope = $sf[1]; Kind = 'StartupFolder'; File = (L 'ярлык в папке «Автозагрузка»' 'shortcut in the Startup folder') } }
  }
  foreach ($e in $entries) {
    $disp = $e.Name -replace '\.lnk$', '' -replace '_[0-9A-Fa-f]{32}$', ''
    if ($disp -eq 'GoogleChromeAutoLaunch') { $disp = 'Google Chrome' }
    $e | Add-Member -NotePropertyName Display -NotePropertyValue $disp -Force
  }
  $on = @($entries | Where-Object { $key = "$($_.Scope)|$($_.Kind)|$($_.Name)"; -not $state.ContainsKey($key) -or $state[$key] } | Sort-Object Display)
  Add-Metric (L 'Программ в автозагрузке' 'Startup apps') $on.Count (L 'шт' 'pcs') 'lower' 'startup'
  $names = $on | ForEach-Object { $_.Display + $(if ($_.File) { "  ($($_.File))" }) }
  $adv = L 'Оставь сразу после включения только нужное: антивирус, драйверы звука/мыши/клавиатуры. Мессенджеры, лаунчеры игр, музыку можно запускать вручную — компьютер будет включаться быстрее. Выключение в автозагрузке ничего не удаляет, включить обратно можно в «Параметры → Приложения → Автозагрузка».' `
           'Keep only what you need right after sign-in: antivirus, audio/mouse/keyboard drivers. Messengers, game launchers and music can be started by hand — the PC will start faster. Turning off a startup app deletes nothing; turn it back on in Settings → Apps → Startup.'
  $choose = L 'Выбрать, что выключить' 'Choose what to turn off'
  if ($on.Count -ge 8) {
    Add-Finding $KC 'warn' (L "Вместе с Windows запускается много программ: $($on.Count)" "Many programs start with Windows: $($on.Count)") (Join-Lines $names 20) $adv 'DisableStartup' $choose $on
  } elseif ($on.Count -ge 5) {
    Add-Finding $KC 'info' (L "В автозагрузке $($on.Count) программ" "$($on.Count) startup apps") (Join-Lines $names 20) $adv 'DisableStartup' $choose $on
  } else { Add-Finding $KC 'ok' (L "Автозагрузка не перегружена ($($on.Count) прогр.)" "Startup is not overloaded ($($on.Count) apps)") (Join-Lines $names 20) }

  # Shell replacement — a classic trojan trick
  $w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
  $bad = @()
  if ($w.Shell -and $w.Shell.Trim() -notmatch '^explorer(\.exe)?$') { $bad += "Shell = $($w.Shell)" }
  if ($w.Userinit -and $w.Userinit.Trim() -notmatch '^[A-Za-z]:\\Windows\\system32\\userinit\.exe,?$') { $bad += "Userinit = $($w.Userinit)" }
  $wmi = @()
  $wmi += Get-CimInstance -Namespace root\subscription -ClassName CommandLineEventConsumer -ErrorAction SilentlyContinue | ForEach-Object { "$(L 'команда' 'command'): $($_.Name)" }
  $wmi += Get-CimInstance -Namespace root\subscription -ClassName ActiveScriptEventConsumer -ErrorAction SilentlyContinue | ForEach-Object { "$(L 'скрипт' 'script'): $($_.Name)" }
  $openDef = L 'Открыть Защитник' 'Open Windows Security'
  if ($bad.Count) {
    Add-Finding $KC 'bad' (L 'Подменён запуск Windows (Winlogon)' 'Windows sign-in launch (Winlogon) is modified') (Join-Lines $bad) `
      (L 'Так часто прячутся трояны. Запусти полную проверку Защитником или Malwarebytes и не исправляй реестр вручную.' 'Trojans often hide like this. Run a full scan with Microsoft Defender or Malwarebytes, and do not edit the registry by hand.') 'OpenUri' $openDef 'windowsdefender://threat'
  }
  if ($wmi.Count) {
    Add-Finding $KC 'warn' (L 'Найдены скрытые WMI-задания автозапуска' 'Hidden WMI autostart jobs found') (Join-Lines $wmi) `
      (L 'Иногда их ставят программы мониторинга, но часто — майнеры. Запусти полную проверку Защитником.' 'Monitoring tools sometimes add these, but often it is a miner. Run a full Defender scan.') 'OpenUri' $openDef 'windowsdefender://threat'
  }

  $sus = @()
  foreach ($t in Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' }) {
    foreach ($a in $t.Actions) {
      $exe = [Environment]::ExpandEnvironmentVariables("$($a.Execute)".Trim('"'))
      if (-not $exe) { continue }
      $leaf = Split-Path $exe -Leaf
      if ($leaf -match '^(powershell|pwsh|wscript|cscript|mshta)(\.exe)?$') { $sus += (L "$($t.TaskName) → запускает скрипт через $leaf" "$($t.TaskName) → runs a script via $leaf") }
      elseif ($exe -match '\\AppData\\|\\Temp\\|\\Users\\Public\\' -and (Test-Path -LiteralPath $exe)) {
        $s = Get-AuthenticodeSignature -LiteralPath $exe -ErrorAction SilentlyContinue
        if ($s.Status -ne 'Valid') { $sus += (L "$($t.TaskName) → $leaf (без подписи, из папки пользователя)" "$($t.TaskName) → $leaf (unsigned, from a user folder)") }
      }
    }
  }
  if ($sus.Count) {
    Add-Finding $KC 'warn' (L "Подозрительные задачи в Планировщике: $($sus.Count)" "Suspicious Task Scheduler tasks: $($sus.Count)") (Join-Lines $sus) `
      (L 'Не обязательно вирус, но так любят прятаться майнеры. Если имя незнакомо — проверь файл Защитником или на virustotal.com.' 'Not necessarily malware, but miners like to hide this way. If the name is unfamiliar, scan the file with Defender or on virustotal.com.') `
      'Run' (L 'Открыть Планировщик заданий' 'Open Task Scheduler') @{ Exe = 'taskschd.msc' }
  }
  if (-not $bad.Count -and -not $wmi.Count -and -not $sus.Count) { Add-Finding $KC 'ok' (L 'Скрытого автозапуска (Winlogon, WMI, Планировщик) не найдено' 'No hidden autostart (Winlogon, WMI, Task Scheduler)') }
}

# ---------- 5. Security ----------
function Test-Security {
  $KC = $script:Cat.Security
  $openDef = L 'Открыть Защитник' 'Open Windows Security'
  $okList = @()
  $av = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue)
  $third = @($av | Where-Object { $_.displayName -notmatch 'Windows Defender|Microsoft Defender' })
  $script:Info[(L 'Антивирус' 'Antivirus')] = (($av | ForEach-Object { $_.displayName } | Sort-Object -Unique) -join ', ')
  if ($third.Count -ge 2) {
    Add-Finding $KC 'warn' (L "Установлено несколько антивирусов: $(($third.displayName | Sort-Object -Unique) -join ', ')" "Several antiviruses installed: $(($third.displayName | Sort-Object -Unique) -join ', ')") `
      (L 'Два антивируса мешают друг другу: тормоза, конфликты, иногда даже синие экраны.' 'Two antiviruses get in each other''s way: slowdowns, conflicts, sometimes even blue screens.') `
      (L 'Оставь один, второй удали через «Параметры → Приложения».' 'Keep one and uninstall the other in Settings → Apps.') 'OpenUri' (L 'Открыть «Приложения»' 'Open Apps') 'ms-settings:appsfeatures'
  }
  $mp = $null; try { $mp = Get-MpComputerStatus -ErrorAction Stop } catch {}
  if ($third.Count -eq 0) {
    if ($mp -and -not $mp.RealTimeProtectionEnabled) {
      Add-Finding $KC 'bad' (L 'Защита Windows в реальном времени выключена' 'Windows real-time protection is off') (L 'Других антивирусов нет — компьютер сейчас без защиты.' 'There is no other antivirus — the PC is unprotected right now.') `
        (L 'Включи «Защиту в реальном времени» в «Безопасности Windows». Если она сама выключается — это признак вируса.' 'Turn on Real-time protection in Windows Security. If it keeps turning itself off, that is a sign of malware.') 'OpenUri' $openDef 'windowsdefender://threatsettings'
    } elseif ($mp) {
      $age = [math]::Floor(((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalDays)
      if ($age -gt 7) {
        Add-Finding $KC 'warn' (L "Базы Защитника не обновлялись $age дн." "Defender definitions are $age days old") (L 'Старые базы не знают новых вирусов.' 'Old definitions do not know new threats.') `
          (L 'Открой «Безопасность Windows» → «Защита от вирусов» → «Обновления защиты» → «Проверить наличие обновлений».' 'Open Windows Security → Virus & threat protection → Protection updates → Check for updates.') 'OpenUri' $openDef 'windowsdefender://threat'
      } else { $okList += (L "Защитник Windows работает, базы свежие ($age дн.)" "Microsoft Defender is on, definitions are fresh ($age days)") }
    }
  } else { $okList += "$(L 'Антивирус' 'Antivirus'): $(($third.displayName | Sort-Object -Unique) -join ', ')" }

  # hosts
  $hosts = @(Get-Content "$env:windir\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^\s*#' -and $_.Trim() -and $_ -notmatch '\slocalhost\s*$' })
  if ($hosts.Count) {
    $danger = @($hosts | Where-Object { $_ -match 'google|microsoft|windowsupdate|kaspersky|eset|drweb|avast|avg\.|virustotal|malwarebytes|bitdefender|norton' })
    $sev = 'info'; if ($danger.Count) { $sev = 'bad' }
    Add-Finding $KC $sev (L "В файле hosts есть записи: $($hosts.Count)" "The hosts file has entries: $($hosts.Count)") (Join-Lines ($hosts | ForEach-Object { $_.Trim() }) 10) `
      (L 'Часто записи добавляют блокировщики рекламы или программы для работы. Если ты их не добавлял, а среди них есть сайты антивирусов или Microsoft — это работа вируса.' 'Ad blockers or work tools often add entries. If you did not add them and they include antivirus or Microsoft sites, that is malware at work.')
  } else { $okList += (L 'Файл hosts чистый' 'hosts file is clean') }

  # proxy
  $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
  if ($ie.ProxyEnable -eq 1 -or $ie.AutoConfigURL) {
    Add-Finding $KC 'warn' (L 'Включён прокси-сервер' 'A proxy server is on') "$(L 'Сервер' 'Server'): $($ie.ProxyServer) $($ie.AutoConfigURL)" `
      (L 'Если ты его не настраивал сам (VPN, работа) — так вредоносы перехватывают трафик. Выключи в настройках прокси.' 'If you did not set it up yourself (VPN, work), malware may be intercepting your traffic. Turn it off in proxy settings.') 'OpenUri' (L 'Открыть настройки прокси' 'Open proxy settings') 'ms-settings:network-proxy'
  } else { $okList += (L 'Прокси не включён' 'No proxy') }

  # load without reason — a miner sign
  $known = 'Idle|System|MsMpEng|Memory Compression|Registry|dwm|audiodg|SearchIndexer|TiWorker|TrustedInstaller|MsMpEngCP|NisSrv|explorer|chrome|msedge|firefox|Discord|Spotify|steam|Code|Claude|Rainmeter|obs64|WmiPrvSE'
  $hogs = @($script:CpuNow | Where-Object { $_.Pct -ge 15 -and $_.Name -notmatch "^($known)$" })
  if ($hogs.Count) {
    $hl = ($hogs | ForEach-Object { "$($_.Name) $($_.Pct)%" }) -join ', '
    Add-Finding $KC 'warn' (L "Процессы грузят процессор прямо сейчас: $hl" "Processes loading the CPU right now: $hl") `
      (Join-Lines ($hogs | ForEach-Object { "$($_.Name) — $($_.Pct)%  $($_.Path)" })) `
      (L 'Если это игра или программа, которую ты сейчас используешь, — всё нормально. Если имя незнакомое и нагрузка держится, когда ты ничего не делаешь, — это признак майнера: запусти полную проверку Защитником.' 'If it is a game or program you are using now, that is fine. If the name is unfamiliar and the load stays while you do nothing, that is a miner sign: run a full Defender scan.') `
      'OpenUri' $openDef 'windowsdefender://threat'
  } else { $okList += (L 'Никто тайком не грузит процессор (майнеров не видно)' 'Nothing is secretly loading the CPU (no miners seen)') }

  # unsigned programs running from user folders
  $conn = @{}; Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' } | ForEach-Object { $conn[[int]$_.OwningProcess] = $true }
  $uns = @()
  Get-Process | Where-Object { $_.Path -and $_.Path -match '\\AppData\\|\\Temp\\|\\ProgramData\\|\\Users\\Public\\' -and $_.Path -notmatch '\\WindowsApps\\' } |
    Group-Object Path | ForEach-Object {
      $s = Get-AuthenticodeSignature -LiteralPath $_.Name -ErrorAction SilentlyContinue
      if ($s.Status -ne 'Valid') {
        $net = @($_.Group | Where-Object { $conn.ContainsKey($_.Id) }).Count -gt 0
        $short = $_.Name -replace [regex]::Escape($env:USERPROFILE), '~'
        $uns += [pscustomobject]@{ Text = "$(Split-Path $_.Name -Leaf)$(if ($net) { "  [$(L 'в сети' 'online')]" })  —  $short"; Net = $net }
      }
    }
  if ($uns.Count) {
    $sev = 'info'; if (@($uns | Where-Object Net).Count) { $sev = 'warn' }
    Add-Finding $KC $sev (L "Запущены программы без цифровой подписи из папок пользователя: $($uns.Count)" "Unsigned programs running from user folders: $($uns.Count)") (Join-Lines ($uns | ForEach-Object Text) 15) `
      (L 'Это НЕ обязательно вирус: так работают многие мелкие утилиты, моды и программы для мышек/клавиатур. Если какое-то имя тебе незнакомо — проверь файл Защитником (правый клик → «Проверить») или на virustotal.com.' 'This is NOT necessarily malware: many small utilities, mods and mouse/keyboard apps work this way. If a name is unfamiliar, scan the file with Defender (right-click → Scan) or on virustotal.com.') `
      'OpenUri' $openDef 'windowsdefender://threat'
  } else { $okList += (L 'Неизвестных программ без подписи не запущено' 'No unknown unsigned programs running') }

  if ($okList) { Add-Finding $KC 'ok' (L 'Защита в порядке' 'Protection is fine') (Join-Lines $okList) }
}

# ---------- 6. Browsers ----------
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
    $order = if ($script:Lang -eq 'ru') { @('ru', 'en', $loc, 'en_US') } else { @('en', 'en_US', $loc, 'ru') }
    foreach ($l in $order | Where-Object { $_ }) {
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
  $KC = $script:Cat.Browsers
  $roots = [ordered]@{
    'Chrome' = @("$env:LOCALAPPDATA\Google\Chrome\User Data", 'chrome.exe', 'chrome://extensions')
    'Edge'   = @("$env:LOCALAPPDATA\Microsoft\Edge\User Data", 'msedge.exe', 'edge://extensions')
    'Brave'  = @("$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data", 'brave.exe', 'brave://extensions')
    (L 'Яндекс' 'Yandex') = @("$env:LOCALAPPDATA\Yandex\YandexBrowser\User Data", 'browser.exe', 'browser://tune')
    'Opera'  = @("$env:APPDATA\Opera Software\Opera Stable", 'opera.exe', 'opera://extensions')
  }
  $okSearch = 'google\.|bing\.com|yandex\.|ya\.ru|duckduckgo|ecosia|search\.brave|yahoo\.|startpage|qwant|{google:baseURL}'
  # Components Chrome/Edge install themselves (Docs Offline, Payments, Office Editing)
  $builtinIds = 'ghbmnnjooekpmoecnnnilnnbdlolhkhi', 'nmmhkkegccagdldgiimedpiccmgmieda', 'gbkeegbaiigmenfmjfclcdgdpimamgkj', 'pkedcjkdefgpdelpbcmbmeomcjbeemfm'
  $any = $false
  foreach ($b in $roots.Keys) {
    $root, $exe, $url = $roots[$b]
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $any = $true
    $openExt = L "Открыть расширения $b" "Open $b extensions"
    $profiles = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
    if ($b -eq 'Opera') { $profiles = @(Get-Item -LiteralPath $root) }
    $list = @(); $allCount = 0; $hijack = @()
    foreach ($pr in $profiles) {
      $plain = Get-Content -LiteralPath (Join-Path $pr.FullName 'Preferences') -Raw -ErrorAction SilentlyContinue
      $prefs = "$plain" + (Get-Content -LiteralPath (Join-Path $pr.FullName 'Secure Preferences') -Raw -ErrorAction SilentlyContinue)
      $se = [regex]::Match($prefs, '"default_search_provider_data":\{"template_url_data":\{.*?"url":"([^"]+)"').Groups[1].Value
      if ($se -and $se -notmatch $okSearch) { $hijack += (L "профиль $($pr.Name): поиск → $se" "profile $($pr.Name): search → $se") }
      Get-ChildItem -LiteralPath (Join-Path $pr.FullName 'Extensions') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $e = Get-ExtName $_.FullName
        if ($e -and $e.Name) {
          $builtin = $_.Name -in $builtinIds
          $tag = if ($builtin) { "  [$(L 'встроенное от Google' 'built-in by Google')]" } elseif ($e.All) { "  [$(L 'доступ ко всем сайтам' 'access to all sites')]" } else { '' }
          if ($e.All -and -not $builtin) { $allCount++ }
          $list += "$($e.Name)$tag$(if ($profiles.Count -gt 1) { "  ($($pr.Name))" })"
        }
      }
    }
    $list = @($list | Sort-Object -Unique)
    if ($hijack.Count) {
      Add-Finding $KC 'warn' (L "$($b): поиск по умолчанию — нестандартный сайт" "$($b): default search is an unusual site") (Join-Lines $hijack) `
        (L 'Если ты не выбирал этот поисковик — его подменила программа-угонщик. Верни поиск в настройках браузера и проверь расширения.' 'If you did not choose this search engine, a browser hijacker replaced it. Restore search in browser settings and check your extensions.') `
        'OpenBrowser' $openExt @{ Exe = $exe; Url = $url }
    }
    if ($list.Count) {
      $sev = 'info'; if ($allCount -ge 6) { $sev = 'warn' }
      Add-Finding $KC $sev (L "$($b): расширений $($list.Count), из них с доступом ко всем сайтам — $allCount" "$($b): $($list.Count) extensions, $allCount with access to all sites") (Join-Lines $list 25) `
        (L 'Каждое расширение замедляет браузер, а расширение с доступом ко всем сайтам видит всё, что ты открываешь (включая почту и банк). Удали те, которыми не пользуешься, и держи только известные.' 'Every extension slows the browser down, and one with access to all sites sees everything you open (mail and banking too). Remove the ones you do not use and keep only well-known ones.') `
        'OpenBrowser' $openExt @{ Exe = $exe; Url = $url }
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
    Add-Finding $KC $sev (L 'Браузером управляют «политики»' 'Browsers are controlled by "policies"') (Join-Lines $pol) `
      (L 'Политики обычно ставит работа/школа. Если компьютер личный, а там принудительные расширения, поиск или стартовая страница — так закрепляются угонщики браузера. Проверь компьютер Защитником или AdwCleaner.' 'Policies are usually set by work or school. On a personal PC, forced extensions, search or start page mean a browser hijacker. Scan with Defender or AdwCleaner.')
  }
  if ($any -and -not $pol.Count) { Add-Finding $KC 'ok' (L 'Браузерами никто не управляет «политиками», поиск не подменён' 'No browser "policies", search is not hijacked') }
}

# ---------- 7. Stability ----------
function Test-Stability {
  $KC = $script:Cat.Stability
  $openRel = L 'Открыть журнал стабильности' 'Open Reliability Monitor'
  $okList = @()
  $kp = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $script:Since })
  Add-Metric (L 'Аварийных выключений за 30 дней' 'Unexpected shutdowns in 30 days') $kp.Count (L 'шт' 'pcs') 'lower' 'kp41'
  if ($kp.Count) {
    $lines = $kp | Select-Object -First 10 | ForEach-Object { $d = Get-EventData $_; "$($_.TimeCreated.ToString('dd.MM.yyyy HH:mm'))$(if ($d.BugcheckCode -and $d.BugcheckCode -ne '0') { L ' — с синим экраном' ' — with a blue screen' } elseif ($d.SleepInProgress -and $d.SleepInProgress -ne '0') { L ' — во время сна' ' — during sleep' })" }
    $sev = 'info'; if ($kp.Count -ge 3) { $sev = 'warn' }
    Add-Finding $KC $sev (L "Компьютер выключался аварийно: $($kp.Count) раз за 30 дней" "The PC shut down unexpectedly $($kp.Count) times in 30 days") (Join-Lines $lines 10) `
      (L 'Без синего экрана это значит: пропадал свет, компьютер зависал намертво или его выключали кнопкой. Если свет не отключали — проверь температуры, блок питания и разгон. Если отключали — компьютер не виноват (поможет ИБП).' 'Without a blue screen this means: a power cut, a hard freeze, or holding the power button. If there were no power cuts, check temperatures, the power supply and overclocking. If there were, the PC is not at fault (a UPS helps).') `
      'Run' $openRel @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += (L 'Аварийных выключений не было' 'No unexpected shutdowns') }

  $bs = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $script:Since })
  Add-Metric (L 'Синих экранов за 30 дней' 'Blue screens in 30 days') $bs.Count (L 'шт' 'pcs') 'lower' 'bsod'
  if ($bs.Count) {
    $codes = $bs | ForEach-Object { "$($_.TimeCreated.ToString('dd.MM HH:mm')) — $(L 'код' 'code') $([regex]::Match($_.Message, '0x[0-9a-fA-F]{8}').Value)" }
    Add-Finding $KC 'bad' (L "Синие экраны: $($bs.Count) за 30 дней" "Blue screens: $($bs.Count) in 30 days") (Join-Lines $codes) `
      (L 'Чаще всего виноваты драйверы, разгон или оперативная память. Запиши код ошибки и поищи его в интернете; проверь память «Средством проверки памяти Windows» (mdsched).' 'Usually drivers, overclocking or RAM are to blame. Note the error code and search for it; test memory with Windows Memory Diagnostic (mdsched).') `
      'Run' $openRel @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += (L 'Синих экранов не было' 'No blue screens') }

  $wh = @(Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $script:Since })
  if ($wh.Count) {
    Add-Finding $KC 'warn' (L "Аппаратные ошибки (WHEA): $($wh.Count) за 30 дней" "Hardware errors (WHEA): $($wh.Count) in 30 days") "$(L 'Последняя' 'Last'): $($wh[0].TimeCreated.ToString('dd.MM.yyyy HH:mm'))" `
      (L 'Железо сообщает об ошибках — процессор, память или PCIe-устройства. Частая причина — разгон или XMP-профиль памяти. Если разгона нет и ошибок много — стоит показать компьютер мастеру.' 'Hardware is reporting errors — CPU, RAM or PCIe devices. A common cause is overclocking or the RAM XMP profile. If there is no overclock and many errors, have the PC checked by a technician.')
  }

  $gr = @(Get-Events @{ LogName = 'System'; Level = 1, 2, 3; StartTime = $script:Since } | Where-Object { $_.Id -eq 4101 -or $_.ProviderName -match 'nvlddmkm|amdkmdag' })
  if ($gr.Count) {
    Add-Finding $KC 'warn' (L "Драйвер видеокарты перезапускался/сбоил: $($gr.Count) раз" "Graphics driver reset/failed $($gr.Count) times") "$(L 'Последний раз' 'Last time'): $($gr[0].TimeCreated.ToString('dd.MM.yyyy HH:mm'))" `
      (L 'Экран мигал или игра вылетала. Обнови драйвер с сайта NVIDIA/AMD (чистая установка), убери разгон видеокарты, проверь температуры.' 'The screen flickered or a game crashed. Update the driver from NVIDIA/AMD (clean install), remove GPU overclock, check temperatures.')
  } else { $okList += (L 'Видеодрайвер не сбоил' 'Graphics driver did not fail') }

  $ac = @(Get-Events @{ LogName = 'Application'; Id = 1000; StartTime = $script:Since } | ForEach-Object { $d = ([xml]$_.ToXml()).Event.EventData.Data; "$($d[0].'#text')" } | Group-Object | Sort-Object Count -Descending)
  $total = ($ac | Measure-Object Count -Sum).Sum
  Add-Metric (L 'Вылетов программ за 30 дней' 'App crashes in 30 days') ([int]$total) (L 'шт' 'pcs') 'lower' 'crashes'
  $freq = @($ac | Where-Object Count -ge 5)
  if ($freq.Count) {
    Add-Finding $KC 'warn' (L "Часто вылетают программы: $(($freq | Select-Object -First 3 | ForEach-Object Name) -join ', ')" "Programs crash often: $(($freq | Select-Object -First 3 | ForEach-Object Name) -join ', ')") (Join-Lines ($ac | Select-Object -First 8 | ForEach-Object { L "$($_.Name) — $($_.Count) раз" "$($_.Name) — $($_.Count) times" })) `
      (L 'Переустанови или обнови эти программы. Если вылетают сразу многие — проверь память (mdsched) и разгон.' 'Reinstall or update these programs. If many crash at once, test RAM (mdsched) and check overclocking.') `
      'Run' $openRel @{ Exe = 'perfmon.exe'; Args = '/rel' }
  } else { $okList += (L "Программы вылетали редко ($([int]$total) раз за месяц)" "Programs rarely crashed ($([int]$total) times this month)") }

  if ($okList) { Add-Finding $KC 'ok' (L 'Со стабильностью в основном порядок' 'Stability is mostly fine') (Join-Lines $okList) }
}

# ---------- 8. Gaming & FPS ----------
function Test-Gaming {
  $KC = $script:Cat.Gaming
  $okList = @()
  $scheme = (powercfg /getactivescheme) -join ' '
  $planName = [regex]::Match($scheme, '\(([^)]+)\)').Groups[1].Value
  $script:Info[(L 'Схема питания' 'Power plan')] = $planName
  $laptop = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count -gt 0
  if ($scheme -match 'a1841308-3803' -or $planName -match 'saver|эконом') {
    $sev = 'warn'; if ($laptop) { $sev = 'info' }
    Add-Finding $KC $sev (L "Включена схема питания «$planName»" "Power plan is ""$planName""") (L 'Процессор специально притормаживается ради экономии энергии.' 'The CPU is deliberately slowed down to save energy.') `
      (L 'Для игр и работы включи «Сбалансированную» схему (вернуть можно в «Панель управления → Электропитание»).' 'For games and work, switch to the Balanced plan (you can change it back in Control Panel → Power Options).') 'SetPowerPlan' (L 'Включить «Сбалансированную»' 'Switch to Balanced') $null
  } else { $okList += "$(L 'Схема питания' 'Power plan'): $planName" }

  $gcs = Get-ItemProperty 'HKCU:\System\GameConfigStore' -ErrorAction SilentlyContinue
  $dvr = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -ErrorAction SilentlyContinue
  if ($dvr.HistoricalCaptureEnabled -eq 1) {
    Add-Finding $KC 'warn' (L 'Включена фоновая запись игр (Xbox Game Bar)' 'Background game recording is on (Xbox Game Bar)') (L 'Windows постоянно записывает последние минуты игры в фоне — это отнимает FPS.' 'Windows keeps recording the last minutes of gameplay in the background — this costs FPS.') `
      (L 'Если не сохраняешь клипы «задним числом» — выключи.' 'If you do not save clips after the fact, turn it off.') 'DisableGameDVR' (L 'Выключить фоновую запись' 'Turn off background recording') $null
  } elseif ($gcs.GameDVR_Enabled -ne 0) {
    Add-Finding $KC 'info' (L 'Запись игр Xbox Game Bar включена' 'Xbox Game Bar recording is on') (L 'Фоновая запись выключена, так что влияние небольшое.' 'Background recording is off, so the impact is small.') `
      (L 'Если клипами через Win+Alt+R не пользуешься — можно выключить совсем.' 'If you do not record clips with Win+Alt+R, you can turn it off completely.') 'DisableGameDVR' (L 'Выключить запись игр' 'Turn off game recording') $null
  } else { $okList += (L 'Запись игр Xbox Game Bar выключена' 'Xbox Game Bar recording is off') }

  $gb = Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -ErrorAction SilentlyContinue
  if ($gb.AutoGameModeEnabled -eq 0) {
    Add-Finding $KC 'info' (L 'Игровой режим Windows выключен' 'Windows Game Mode is off') (L 'Игровой режим даёт игре приоритет над фоновыми задачами.' 'Game Mode gives the game priority over background tasks.') `
      (L 'Включи «Игровой режим».' 'Turn on Game Mode.') 'EnableGameMode' (L 'Включить игровой режим' 'Turn on Game Mode') $null
  } else { $okList += (L 'Игровой режим включён' 'Game Mode is on') }

  # Monitor refresh rate: current vs max at the same resolution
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
    $hz = L 'Гц' 'Hz'
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
      $n++
      $r = [PcCheck.Disp]::Info($s.DeviceName)
      if (-not $r) { continue }
      $label = (L "Монитор $n" "Monitor $n") + $(if ($s.Primary) { L ' (основной)' ' (main)' })
      $script:Info[$label] = "$($r[0])×$($r[1]), $($r[2]) $hz ($(L 'максимум' 'max') $($r[3]) $hz)"
      if ($r[3] -gt $r[2] + 1) {
        Add-Finding $KC 'warn' (L "$label работает на $($r[2]) Гц, а умеет $($r[3]) Гц" "$label runs at $($r[2]) Hz but supports $($r[3]) Hz") `
          (L 'Монитор показывает меньше кадров, чем может, — картинка менее плавная (в играх тоже).' 'The monitor shows fewer frames than it can — motion is less smooth (in games too).') `
          (L "Открой «Параметры → Дисплей → Расширенные параметры дисплея», выбери этот монитор и поставь $($r[3]) Гц." "Open Settings → Display → Advanced display, pick this monitor and choose $($r[3]) Hz.") `
          'OpenUri' (L 'Открыть параметры дисплея' 'Open display settings') 'ms-settings:display-advanced'
      } else { $okList += (L "$label на максимальной частоте ($($r[2]) Гц)" "$label at its max refresh rate ($($r[2]) Hz)") }
    }
  } catch {}

  $ov = @(Get-Process | Where-Object { $_.Name -match 'overlay|GameBar$|Medal|Overwolf|RTSS|MSIAfterburner|NVIDIA Share|RadeonSoftware|Discord$|steamwebhelper' } | Group-Object Name | ForEach-Object Name)
  if ($ov.Count -ge 3) {
    Add-Finding $KC 'info' (L "Запущено несколько программ с оверлеями: $($ov.Count)" "Several programs with overlays are running: $($ov.Count)") (Join-Lines $ov) `
      (L 'Оверлеи рисуют поверх игры и могут отнимать FPS. Оставь один, в остальных отключи оверлей в их настройках (в Discord — два переключателя: «Оверлей» и «Устаревший оверлей»).' 'Overlays draw on top of the game and can cost FPS. Keep one and turn the overlay off in the others'' settings (Discord has two toggles: "Overlay" and "Legacy Overlay").')
  }
  if ($okList) { Add-Finding $KC 'ok' (L 'Для игр настроено нормально' 'Gaming settings are fine') (Join-Lines $okList) }
}

# ---------- 9. Updates ----------
function Test-Updates {
  $KC = $script:Cat.Updates
  $last = Get-HotFix -ErrorAction SilentlyContinue | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1
  if ($last) {
    $days = [math]::Floor(((Get-Date) - $last.InstalledOn).TotalDays)
    Add-Metric (L 'Дней с последнего обновления Windows' 'Days since last Windows update') $days (L 'дн.' 'days') 'lower' 'update'
    if ($days -gt 60) {
      Add-Finding $KC 'warn' (L "Windows не обновлялась $days дн." "Windows has not been updated for $days days") (L 'Без обновлений остаются открытыми дыры, через которые заходят вирусы.' 'Without updates, security holes stay open for malware.') `
        (L 'Открой «Центр обновления Windows» и нажми «Проверить наличие обновлений».' 'Open Windows Update and click "Check for updates".') 'OpenUri' (L 'Открыть Центр обновления' 'Open Windows Update') 'ms-settings:windowsupdate'
    } else { Add-Finding $KC 'ok' (L "Windows обновлялась $days дн. назад" "Windows was updated $days days ago") }
  }
  if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
    Add-Finding $KC 'info' (L 'Обновления ждут перезагрузки' 'Updates are waiting for a restart') (L 'Часть обновлений установится только после перезагрузки.' 'Some updates will only finish installing after a restart.') (L 'Перезагрузи компьютер, когда будет удобно.' 'Restart the PC when convenient.')
  }
}

# ---------- main ----------
function Invoke-PcChecks {
  param($Sync, [string]$Lang = '')
  $ErrorActionPreference = 'SilentlyContinue'
  if ($Lang) { $script:Lang = $Lang }
  Set-Categories
  $script:Findings = New-Object System.Collections.ArrayList
  $script:Metrics = New-Object System.Collections.ArrayList
  $script:Info = [ordered]@{}
  $script:CpuNow = @()
  $script:Since = (Get-Date).AddDays(-30)
  $steps = [ordered]@{
    'Test-System'    = (L 'Смотрю процессор, память и загрузку' 'Checking CPU, memory and boot')
    'Test-Disks'     = (L 'Проверяю диски' 'Checking disks')
    'Test-Junk'      = (L 'Ищу мусор' 'Looking for junk files')
    'Test-Autostart' = (L 'Смотрю автозагрузку' 'Checking startup')
    'Test-Security'  = (L 'Ищу майнеров и вирусы' 'Looking for miners and malware')
    'Test-Browsers'  = (L 'Проверяю браузеры' 'Checking browsers')
    'Test-Stability' = (L 'Читаю журнал сбоев за 30 дней' 'Reading 30 days of crash logs')
    'Test-Gaming'    = (L 'Проверяю настройки для игр' 'Checking gaming settings')
    'Test-Updates'   = (L 'Проверяю обновления' 'Checking updates')
  }
  $i = 0
  foreach ($k in $steps.Keys) {
    if ($Sync) { $Sync.Status = $steps[$k] + '...'; $Sync.Progress = [int](100 * $i / $steps.Count) }
    try { & $k } catch { Add-Finding $script:Cat.App 'info' ((L 'Часть проверки не получилась: ' 'Part of the check failed: ') + $steps[$k]) $_.Exception.Message }
    $i++
  }
  if ($Sync) { $Sync.Progress = 100; $Sync.Status = (L 'Готово' 'Done') }
  [pscustomobject]@{ Computer = $env:COMPUTERNAME; Date = Get-Date; Lang = $script:Lang; Info = $script:Info; Metrics = @($script:Metrics); Findings = @($script:Findings) }
}
