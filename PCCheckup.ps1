# PC Checkup — main window.
# The check only reads. Changes happen only by button, after picking with checkboxes and confirming.
$ErrorActionPreference = 'Continue'
$AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SelfPath = $MyInvocation.MyCommand.Path
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
try {
  Add-Type -Namespace PcCheckUi -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
'@
  [void][PcCheckUi.Native]::SetProcessDPIAware()
} catch {}
[System.Windows.Forms.Application]::EnableVisualStyles()

# Language: saved choice, otherwise the Windows language
$SettingsFile = Join-Path $AppDir 'settings.json'
. (Join-Path $AppDir 'engine\Lang.ps1')
try { $saved = (Get-Content -LiteralPath $SettingsFile -Raw -ErrorAction Stop | ConvertFrom-Json).Lang; if ($saved -in 'ru', 'en') { $script:Lang = $saved } } catch {}

. (Join-Path $AppDir 'engine\Checks.ps1')
. (Join-Path $AppDir 'engine\Report.ps1')
. (Join-Path $AppDir 'engine\Actions.ps1')

$ReportsDir = Join-Path $AppDir 'reports'
$BackupDir = Join-Path $AppDir 'backups'
$MetricsFile = Join-Path $ReportsDir 'last-metrics.json'
New-Item -ItemType Directory -Force -Path $ReportsDir | Out-Null

# Actions the app can do by itself (these rows get checkboxes)
$Fixable = @('RecycleOld', 'DisableStartup', 'DisableGameDVR', 'EnableGameMode', 'SetPowerPlan')
function Test-Fixable($f) { $f -and ($f.Action -in $Fixable) -and -not $f.Done }

# ---------- colours and fonts ----------
function Col([string]$hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }
$C = @{
  Bg = (Col '#2E3440'); Panel = (Col '#3B4252'); PanelAlt = (Col '#394050'); Panel2 = (Col '#434C5E'); Line = (Col '#4C566A')
  Fg = (Col '#ECEFF4'); Dim = (Col '#D8DEE9'); Muted = (Col '#9AA5B8'); Accent = (Col '#88C0D0'); Blue = (Col '#5E81AC')
  Frost = (Col '#81A1C1'); Red = (Col '#BF616A'); Yellow = (Col '#EBCB8B'); Green = (Col '#A3BE8C')
}
$SevName = @{ bad = (L 'Проблема' 'Problem'); warn = (L 'Стоит глянуть' 'Worth a look'); info = (L 'К сведению' 'FYI'); ok = (L 'В порядке' 'OK') }
$SevText = @{ bad = "●  $($SevName.bad)"; warn = "●  $($SevName.warn)"; info = "●  $($SevName.info)"; ok = "✓  $($SevName.ok)" }
$SevColor = @{ bad = $C.Red; warn = $C.Yellow; info = $C.Frost; ok = $C.Green }
$SevOrder = @{ bad = 0; warn = 1; info = 2; ok = 3 }
$Font = New-Object System.Drawing.Font('Segoe UI', 10)
$FontBold = New-Object System.Drawing.Font('Segoe UI Semibold', 10)
$FontTitle = New-Object System.Drawing.Font('Segoe UI Semibold', 13)
$FontSmall = New-Object System.Drawing.Font('Segoe UI', 9)
$TF = [System.Windows.Forms.TextFormatFlags]'Left,VerticalCenter,EndEllipsis,SingleLine,NoPrefix'

function New-Btn([string]$Text, [string]$Kind = '') {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $Text; $b.AutoSize = $true; $b.AutoSizeMode = 'GrowAndShrink'
  $b.Padding = New-Object System.Windows.Forms.Padding(14, 5, 14, 5); $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
  $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 1; $b.Cursor = 'Hand'; $b.UseVisualStyleBackColor = $false
  switch ($Kind) {
    'primary' { $b.BackColor = $C.Accent; $b.ForeColor = $C.Bg; $b.FlatAppearance.BorderColor = $C.Accent; $b.Font = $FontBold }
    'go' { $b.BackColor = $C.Green; $b.ForeColor = $C.Bg; $b.FlatAppearance.BorderColor = $C.Green; $b.Font = $FontBold }
    default { $b.BackColor = $C.Panel2; $b.ForeColor = $C.Fg; $b.FlatAppearance.BorderColor = $C.Line }
  }
  if ($Kind) {
    # A disabled coloured button turns grey so it is not mistaken for an active one
    $b.Tag = $b.BackColor
    $b.add_EnabledChanged({ if ($this.Enabled) { $this.BackColor = $this.Tag; $this.FlatAppearance.BorderColor = $this.Tag } else { $this.BackColor = $C.Panel2; $this.FlatAppearance.BorderColor = $C.Line } })
  }
  $b
}
function Show-Msg([string]$Text, [string]$Icon = 'Information') { [void][System.Windows.Forms.MessageBox]::Show($form, $Text, 'PC Checkup', 'OK', $Icon) }
function Ask-Yes([string]$Text) { [System.Windows.Forms.MessageBox]::Show($form, $Text, (L 'PC Checkup — подтверждение' 'PC Checkup — confirm'), 'YesNo', 'Question', 'Button2') -eq 'Yes' }
function Set-DarkTitle($w) { try { $v = 1; [void][PcCheckUi.Native]::DwmSetWindowAttribute($w.Handle, 20, [ref]$v, 4) } catch {} }
function New-Dialog([string]$Title, [int]$W, [int]$H) {
  $d = New-Object System.Windows.Forms.Form
  $d.Text = $Title; $d.AutoScaleMode = 'Dpi'; $d.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
  $d.Size = New-Object System.Drawing.Size($W, $H); $d.MinimumSize = New-Object System.Drawing.Size(520, 360)
  $d.StartPosition = 'CenterParent'; $d.BackColor = $C.Bg; $d.ForeColor = $C.Fg; $d.Font = $Font
  $d.MinimizeBox = $false; $d.ShowIcon = $false; $d.ShowInTaskbar = $false
  $d.add_Shown({ Set-DarkTitle $this })
  $d
}
function Set-DarkHeader($list) {
  # Dark column headers; rows and checkboxes are drawn by Windows
  $list.OwnerDraw = $true
  $list.add_DrawColumnHeader({
    param($s, $e)
    $e.Graphics.FillRectangle((New-Object System.Drawing.SolidBrush($C.Panel2)), $e.Bounds)
    $r = New-Object System.Drawing.Rectangle(($e.Bounds.X + 8), $e.Bounds.Y, ($e.Bounds.Width - 10), $e.Bounds.Height)
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.Header.Text, $FontBold, $r, $C.Dim, $TF)
  })
  $list.add_DrawItem({ param($s, $e) $e.DrawDefault = $true })
  $list.add_DrawSubItem({ param($s, $e) $e.DrawDefault = $true })
}

# ---------- "pick with checkboxes" dialog ----------
function Show-PickList([string]$Title, [string]$Intro, $Rows, [bool]$Checked) {
  # Rows: { Text; Info; Bytes; Data }. Returns $null (skip) or { Picked = @(Data...) }
  $script:PickRows = @($Rows)
  $dlg = New-Dialog $Title 820 600
  $t = New-Object System.Windows.Forms.TableLayoutPanel
  $t.Dock = 'Fill'; $t.ColumnCount = 1; $t.RowCount = 3; $t.Padding = New-Object System.Windows.Forms.Padding(16, 12, 16, 12)
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $lbl = New-Object System.Windows.Forms.Label -Property @{ Text = $Intro; AutoSize = $true; ForeColor = $C.Dim; MaximumSize = (New-Object System.Drawing.Size(770, 0)); Margin = (New-Object System.Windows.Forms.Padding(0, 0, 0, 10)) }
  $l = New-Object System.Windows.Forms.ListView
  $l.View = 'Details'; $l.CheckBoxes = $true; $l.FullRowSelect = $true; $l.BorderStyle = 'None'; $l.Dock = 'Fill'
  $l.BackColor = $C.Panel; $l.ForeColor = $C.Fg; $l.HeaderStyle = 'Nonclickable'
  [void]$l.Columns.Add((L 'Что' 'Item'), 480); [void]$l.Columns.Add((L 'Подробности' 'Details'), 250)
  Set-DarkHeader $l
  $script:PickLv = $l
  $bottom = New-Object System.Windows.Forms.TableLayoutPanel
  $bottom.Dock = 'Fill'; $bottom.AutoSize = $true; $bottom.ColumnCount = 2; $bottom.Margin = New-Object System.Windows.Forms.Padding(0, 10, 0, 0)
  [void]$bottom.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
  [void]$bottom.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $left = New-Object System.Windows.Forms.FlowLayoutPanel -Property @{ AutoSize = $true; Dock = 'Fill'; WrapContents = $false }
  $bAll = New-Btn (L 'Отметить всё' 'Select all'); $bNone = New-Btn (L 'Снять всё' 'Select none')
  $script:PickTotal = New-Object System.Windows.Forms.Label -Property @{ AutoSize = $true; ForeColor = $C.Accent; Font = $FontBold; Margin = (New-Object System.Windows.Forms.Padding(6, 9, 0, 0)) }
  $left.Controls.AddRange(@($bAll, $bNone, $script:PickTotal))
  $right = New-Object System.Windows.Forms.FlowLayoutPanel -Property @{ AutoSize = $true; WrapContents = $false }
  $bOk = New-Btn (L 'Готово' 'Done') 'go'; $bOk.DialogResult = 'OK'
  $bSkip = New-Btn (L 'Пропустить' 'Skip'); $bSkip.DialogResult = 'Cancel'; $bSkip.Margin = New-Object System.Windows.Forms.Padding(0)
  $right.Controls.AddRange(@($bOk, $bSkip))
  $bottom.Controls.Add($left, 0, 0); $bottom.Controls.Add($right, 1, 0)
  $t.Controls.Add($lbl, 0, 0); $t.Controls.Add($l, 0, 1); $t.Controls.Add($bottom, 0, 2)
  $dlg.Controls.Add($t); $dlg.AcceptButton = $bOk; $dlg.CancelButton = $bSkip

  $script:UpdatePickTotal = {
    $sel = @($script:PickLv.CheckedItems | ForEach-Object { $script:PickRows[[int]$_.Tag] })
    $b = ($sel | Where-Object { $_.Bytes } | Measure-Object Bytes -Sum).Sum
    $script:PickTotal.Text = (L "Выбрано: $($sel.Count) из $($script:PickRows.Count)" "Selected: $($sel.Count) of $($script:PickRows.Count)") + $(if ($b) { "  ·  $(Format-Size $b)" } else { '' })
  }
  $l.add_ItemChecked({ & $script:UpdatePickTotal })
  $l.add_ItemActivate({ foreach ($it in $script:PickLv.SelectedItems) { $it.Checked = -not $it.Checked } })
  $bAll.add_Click({ foreach ($it in $script:PickLv.Items) { $it.Checked = $true } })
  $bNone.add_Click({ foreach ($it in $script:PickLv.Items) { $it.Checked = $false } })
  $fitCols = { $w = $script:PickLv.ClientSize.Width - $script:PickLv.Columns[1].Width - 4; if ($w -gt 150) { $script:PickLv.Columns[0].Width = $w } }
  $l.add_Resize($fitCols); $dlg.add_Shown($fitCols)

  $l.BeginUpdate()
  for ($i = 0; $i -lt $script:PickRows.Count; $i++) {
    $r = $script:PickRows[$i]
    $it = New-Object System.Windows.Forms.ListViewItem("$($r.Text)")
    [void]$it.SubItems.Add("$($r.Info)"); $it.Tag = $i; $it.Checked = $Checked
    [void]$l.Items.Add($it)
  }
  $l.EndUpdate()
  & $script:UpdatePickTotal

  $res = $dlg.ShowDialog($form)
  $picked = @($l.CheckedItems | ForEach-Object { $script:PickRows[[int]$_.Tag].Data })
  $dlg.Dispose()
  if ($res -ne 'OK') { return $null }
  [pscustomobject]@{ Picked = $picked }
}

# ---------- final confirmation ----------
function Show-PlanConfirm($Lines, $Notes) {
  $dlg = New-Dialog (L 'PC Checkup — что будет сделано' 'PC Checkup — what will be done') 720 480
  $t = New-Object System.Windows.Forms.TableLayoutPanel
  $t.Dock = 'Fill'; $t.ColumnCount = 1; $t.RowCount = 3; $t.Padding = New-Object System.Windows.Forms.Padding(18, 14, 18, 14)
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $box = New-Object System.Windows.Forms.RichTextBox -Property @{ Dock = 'Fill'; ReadOnly = $true; BorderStyle = 'None'; BackColor = $C.Panel; ForeColor = $C.Fg; DetectUrls = $false }
  $script:Rt2 = $box
  $add = { param($txt, $fnt, $col) $script:Rt2.SelectionStart = $script:Rt2.TextLength; $script:Rt2.SelectionFont = $fnt; $script:Rt2.SelectionColor = $col; $script:Rt2.AppendText($txt) }
  & $add ((L 'Сейчас будет сделано:' 'About to do:') + "`n`n") $FontTitle $C.Accent
  $n = 0; foreach ($ln in $Lines) { $n++; & $add "$n.  " $FontBold $C.Accent; & $add "$ln`n" $Font $C.Fg }
  if ($Notes) { & $add ("`n" + (L 'Пропущено:' 'Skipped:') + "`n") $FontBold $C.Muted; foreach ($ln in $Notes) { & $add "•  $ln`n" $Font $C.Muted } }
  & $add ("`n" + (L 'Файлы уходят только в Корзину. Старые значения настроек сохраняются в папку backups.' 'Files only go to the Recycle Bin. Old setting values are saved to the backups folder.')) $FontSmall $C.Muted
  $chk = New-Object System.Windows.Forms.CheckBox -Property @{ Text = (L 'Сначала создать точку восстановления (Windows спросит права администратора)' 'Create a restore point first (Windows will ask for administrator rights)'); Checked = $true; AutoSize = $true; ForeColor = $C.Dim; Margin = (New-Object System.Windows.Forms.Padding(0, 12, 0, 6)) }
  $row = New-Object System.Windows.Forms.FlowLayoutPanel -Property @{ AutoSize = $true; Dock = 'Fill'; FlowDirection = 'RightToLeft' }
  $bCancel = New-Btn (L 'Отмена' 'Cancel'); $bCancel.DialogResult = 'Cancel'; $bCancel.Margin = New-Object System.Windows.Forms.Padding(0)
  $bGo = New-Btn (L 'Сделать' 'Do it') 'go'; $bGo.DialogResult = 'OK'
  $row.Controls.AddRange(@($bCancel, $bGo))
  $t.Controls.Add($box, 0, 0); $t.Controls.Add($chk, 0, 1); $t.Controls.Add($row, 0, 2)
  $dlg.Controls.Add($t); $dlg.AcceptButton = $bGo; $dlg.CancelButton = $bCancel
  $res = $dlg.ShowDialog($form); $restore = $chk.Checked; $dlg.Dispose()
  if ($res -ne 'OK') { return $null }
  [pscustomobject]@{ Restore = $restore }
}

# ---------- run what was chosen ----------
function Invoke-Batch($Findings) {
  $plan = @(); $notes = @()
  foreach ($f in @($Findings)) {
    $d = $f.ActionData
    if ($f.Action -eq 'RecycleOld') {
      $ext = [string[]]@(); if ($d.Extensions) { $ext = [string[]]$d.Extensions }
      $form.Cursor = 'WaitCursor'
      try { $items = @(Get-OldItems -Path $d.Path -Days $d.Days -Extensions $ext -MinBytes ([double]$d.MinBytes) -FilesOnly ([bool]$d.FilesOnly) | Sort-Object Size -Descending) }
      finally { $form.Cursor = 'Default' }
      if (-not $items.Count) { $notes += "$($f.Title) — $(L 'переносить нечего (всё свежее или уже убрано)' 'nothing to move (all recent or already removed)')"; continue }
      $rows = foreach ($x in $items) {
        [pscustomobject]@{ Text = $x.Item.Name + $(if ($x.Item.PSIsContainer) { "  ($(L 'папка' 'folder'))" } else { '' })
                           Info = "$(Format-Size $x.Size)  ·  $($x.Item.LastWriteTime.ToString('yyyy-MM-dd'))"; Bytes = $x.Size; Data = $x }
      }
      $intro = L "Папка: $($d.Path)`nСними галочки с того, что нужно оставить. Всё отмеченное уйдёт в Корзину — оттуда можно восстановить." "Folder: $($d.Path)`nUntick anything you want to keep. Everything ticked goes to the Recycle Bin — it can be restored from there."
      if ($d.Days -gt 0) { $intro += (L " Файлы, которые менялись за последние $($d.Days) дн., сюда не попали." " Files changed in the last $($d.Days) days are not listed.") }
      $p = Show-PickList ((L 'Что убрать в Корзину — ' 'Move to Recycle Bin — ') + $f.Title) $intro $rows $true
      if ($null -eq $p -or -not $p.Picked.Count) { $notes += "$($f.Title) — $(L 'пропущено' 'skipped')"; continue }
      $bytes = ($p.Picked | Measure-Object Size -Sum).Sum
      $room = Test-RecycleRoom -Path $d.Path -Bytes $bytes
      if (-not $room.Ok) { Show-Msg $room.Message 'Warning'; $notes += "$($f.Title) — $(L 'не хватает места в Корзине' 'not enough room in the Recycle Bin')"; continue }
      $plan += [pscustomobject]@{ F = $f; Kind = 'Recycle'; Items = $p.Picked
        Line = (L "Убрать в Корзину из «$(Split-Path $d.Path -Leaf)»: $($p.Picked.Count) шт. ($(Format-Size $bytes))" "Move to Recycle Bin from ""$(Split-Path $d.Path -Leaf)"": $($p.Picked.Count) items ($(Format-Size $bytes))") }
    }
    elseif ($f.Action -eq 'DisableStartup') {
      $user = @($d | Where-Object { $_.Scope -eq 'HKCU' }); $sys = @($d | Where-Object { $_.Scope -ne 'HKCU' })
      $intro = L 'Отметь программы, которые НЕ нужно запускать вместе с Windows. Ничего не удаляется — программа просто не будет стартовать сама.' 'Tick the programs that should NOT start with Windows. Nothing is deleted — the program just will not start by itself.'
      if ($sys.Count) { $sn = ($sys | ForEach-Object { $_.Display }) -join ', '; $intro += (L "`n`nОбщие для всех пользователей здесь не выключаю (нужны права администратора) — их можно выключить в «Параметры → Приложения → Автозагрузка»: $sn." "`n`nApps shared by all users are not listed here (they need admin rights) — turn them off in Settings → Apps → Startup: $sn.") }
      if (-not $user.Count) { Show-Msg $intro; $notes += "$($f.Title) — $(L 'только общие программы, выключаются в Параметрах' 'only shared apps, turn them off in Settings')"; continue }
      $rows = foreach ($e in $user) { [pscustomobject]@{ Text = $e.Display; Info = $e.File; Data = $e } }
      $p = Show-PickList (L 'Что выключить в автозагрузке' 'Turn off at startup') $intro $rows $false
      if ($null -eq $p -or -not $p.Picked.Count) { $notes += "$($f.Title) — $(L 'ничего не выбрано' 'nothing selected')"; continue }
      $plan += [pscustomobject]@{ F = $f; Kind = 'Startup'; Items = $p.Picked
        Line = (L 'Выключить в автозагрузке: ' 'Turn off at startup: ') + (($p.Picked | ForEach-Object { $_.Display }) -join ', ') }
    }
    else {
      $line = switch ($f.Action) {
        'DisableGameDVR' { L 'Выключить запись игр Xbox Game Bar' 'Turn off Xbox Game Bar recording' }
        'EnableGameMode' { L 'Включить игровой режим Windows' 'Turn on Windows Game Mode' }
        'SetPowerPlan' { L 'Включить «Сбалансированную» схему питания' 'Switch to the Balanced power plan' }
      }
      if ($line) { $plan += [pscustomobject]@{ F = $f; Kind = 'Simple'; Items = $null; Line = $line } }
    }
  }

  if (-not $plan.Count) {
    $m = L 'Ничего не выбрано — ничего не меняю.' 'Nothing selected — nothing changed.'
    if ($notes) { $m += "`n`n" + ($notes -join "`n") }
    Show-Msg $m; return
  }
  $c = Show-PlanConfirm ($plan | ForEach-Object { $_.Line }) $notes
  if (-not $c) { $lblStatus.Text = L 'Отменено — ничего не изменено.' 'Cancelled — nothing changed.'; return }

  if ($c.Restore) {
    $form.Cursor = 'WaitCursor'; $lblStatus.Text = L 'Создаю точку восстановления (до минуты)...' 'Creating a restore point (up to a minute)...'; $form.Refresh()
    try { $rp = New-RestorePoint $AppDir } finally { $form.Cursor = 'Default' }
    if (-not $rp.Ok) {
      if (-not (Ask-Yes ($rp.Message + "`n`n" + (L 'Продолжить без точки восстановления?' 'Continue without a restore point?')))) { $lblStatus.Text = L 'Отменено — ничего не изменено.' 'Cancelled — nothing changed.'; return }
    }
  }

  $form.Cursor = 'WaitCursor'; $lblStatus.Text = L 'Выполняю...' 'Working...'; $form.Refresh()
  $results = @()
  try {
    foreach ($p in $plan) {
      try {
        switch ($p.Kind) {
          'Recycle' { $results += Move-ToRecycleBin $p.Items }
          'Startup' { $results += Disable-StartupItems $p.Items $BackupDir }
          'Simple' {
            switch ($p.F.Action) {
              'DisableGameDVR' { $results += Disable-GameDvr $BackupDir }
              'EnableGameMode' { $results += Enable-GameMode $BackupDir }
              'SetPowerPlan' { $results += Set-BalancedPower $BackupDir }
            }
          }
        }
        $p.F.Done = $true; $p.F.Checked = $false
      } catch { $results += (L 'Не получилось — ' 'Failed — ') + "$($p.Line): $($_.Exception.Message)" }
    }
  } finally { $form.Cursor = 'Default' }
  Refresh-List
  $doneN = @($plan | Where-Object { $_.F.Done }).Count
  $lblStatus.Text = L "Сделано пунктов: $doneN из $($plan.Count)." "Done: $doneN of $($plan.Count)."
  Show-Msg (($results | ForEach-Object { "• $_" }) -join "`n`n")
  if ($script:Current) { Show-Details $script:Current }
}

# ---------- main window ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = L 'PC Checkup — проверка компьютера' 'PC Checkup — computer health check'
$form.AutoScaleMode = 'Dpi'
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
$form.Size = New-Object System.Drawing.Size(1240, 820)
$form.MinimumSize = New-Object System.Drawing.Size(960, 620)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $C.Bg; $form.ForeColor = $C.Fg; $form.Font = $Font
try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon("$env:windir\System32\perfmon.exe") } catch {}

$grid = New-Object System.Windows.Forms.TableLayoutPanel
$grid.Dock = 'Fill'; $grid.ColumnCount = 1; $grid.RowCount = 5
$grid.Padding = New-Object System.Windows.Forms.Padding(20, 14, 20, 16)
foreach ($i in 1..4) { [void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize'))) }
[void]$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
$form.Controls.Add($grid)

$head = New-Object System.Windows.Forms.FlowLayoutPanel
$head.FlowDirection = 'TopDown'; $head.AutoSize = $true; $head.WrapContents = $false; $head.Dock = 'Fill'
$lblTitle = New-Object System.Windows.Forms.Label -Property @{ Text = '❄ PC Checkup'; AutoSize = $true; ForeColor = $C.Accent; Font = (New-Object System.Drawing.Font('Segoe UI Semibold', 20)) }
$lblSub = New-Object System.Windows.Forms.Label -Property @{ Text = (L 'Проверка только смотрит и ничего не меняет. Исправления — только то, что ты отметишь галочками, и после твоего «Да».' 'The check only looks and changes nothing. Fixes happen only for what you tick, and only after you say "Yes".'); AutoSize = $true; ForeColor = $C.Muted; Margin = (New-Object System.Windows.Forms.Padding(4, 0, 0, 12)) }
$head.Controls.AddRange(@($lblTitle, $lblSub))
$grid.Controls.Add($head, 0, 0)

$bar = New-Object System.Windows.Forms.FlowLayoutPanel
$bar.AutoSize = $true; $bar.Dock = 'Fill'; $bar.WrapContents = $true; $bar.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 10)
$btnScan = New-Btn (L 'Проверить компьютер' 'Check computer') 'primary'
$btnDoChecked = New-Btn (L 'Сделать отмеченное (0)' 'Fix selected (0)') 'go'; $btnDoChecked.Enabled = $false
$btnDoAll = New-Btn (L 'Сделать всё' 'Fix all'); $btnDoAll.Enabled = $false
$btnReport = New-Btn (L 'Открыть отчёт' 'Open report'); $btnReport.Enabled = $false
$btnRestore = New-Btn (L 'Точка восстановления' 'Restore point')
$btnFolder = New-Btn (L 'Папка с отчётами' 'Reports folder')
$btnLang = New-Btn (L 'English' 'Русский')
$bar.Controls.AddRange(@($btnScan, $btnDoChecked, $btnDoAll, $btnReport, $btnRestore, $btnFolder, $btnLang))
$grid.Controls.Add($bar, 0, 1)

$progRow = New-Object System.Windows.Forms.TableLayoutPanel
$progRow.ColumnCount = 2; $progRow.RowCount = 1; $progRow.AutoSize = $true; $progRow.Dock = 'Fill'
[void]$progRow.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Absolute', 320)))
[void]$progRow.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
$prog = New-Object System.Windows.Forms.ProgressBar -Property @{ Dock = 'Fill'; Height = 10; Style = 'Continuous'; Margin = (New-Object System.Windows.Forms.Padding(0, 8, 14, 8)) }
$lblStatus = New-Object System.Windows.Forms.Label -Property @{ Text = (L 'Нажми «Проверить компьютер». Это займёт около минуты.' 'Click "Check computer". It takes about a minute.'); AutoSize = $true; ForeColor = $C.Dim; Anchor = 'Left'; Margin = (New-Object System.Windows.Forms.Padding(0, 4, 0, 4)) }
$progRow.Controls.Add($prog, 0, 0); $progRow.Controls.Add($lblStatus, 1, 0)
$grid.Controls.Add($progRow, 0, 2)

$sum = New-Object System.Windows.Forms.FlowLayoutPanel
$sum.AutoSize = $true; $sum.Dock = 'Fill'; $sum.Margin = New-Object System.Windows.Forms.Padding(0, 6, 0, 8)
$SumLabels = @{}
foreach ($k in 'bad', 'warn', 'info', 'ok') {
  $l = New-Object System.Windows.Forms.Label -Property @{ AutoSize = $true; ForeColor = $SevColor[$k]; Font = $FontBold; Margin = (New-Object System.Windows.Forms.Padding(0, 0, 22, 0)); Text = '' }
  $SumLabels[$k] = $l; $sum.Controls.Add($l)
}
$lblHint = New-Object System.Windows.Forms.Label -Property @{ AutoSize = $true; ForeColor = $C.Muted; Font = $FontSmall; Margin = (New-Object System.Windows.Forms.Padding(10, 2, 0, 0)); Text = '' }
$sum.Controls.Add($lblHint)
$grid.Controls.Add($sum, 0, 3)

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.BackColor = $C.Bg; $split.SplitterWidth = 8
$split.Panel1.BackColor = $C.Panel; $split.Panel2.BackColor = $C.Panel
$grid.Controls.Add($split, 0, 4)

$lv = New-Object System.Windows.Forms.ListView
$lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.MultiSelect = $false; $lv.HideSelection = $false
$lv.OwnerDraw = $true; $lv.HeaderStyle = 'Nonclickable'; $lv.BorderStyle = 'None'
$lv.BackColor = $C.Panel; $lv.ForeColor = $C.Fg; $lv.Dock = 'Fill'
$il = New-Object System.Windows.Forms.ImageList; $il.ImageSize = New-Object System.Drawing.Size(1, 32); $lv.SmallImageList = $il
[void]$lv.Columns.Add('     ' + (L 'Статус' 'Status'), 190); [void]$lv.Columns.Add((L 'Раздел' 'Section'), 130); [void]$lv.Columns.Add((L 'Что нашёл' 'Finding'), 520); [void]$lv.Columns.Add((L 'Можно сделать' 'Action'), 250)
try { $lv.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($lv, $true, $null) } catch {}
$split.Panel1.Controls.Add($lv)

$lv.add_DrawColumnHeader({
  param($s, $e)
  $e.Graphics.FillRectangle((New-Object System.Drawing.SolidBrush($C.Panel2)), $e.Bounds)
  $r = New-Object System.Drawing.Rectangle(($e.Bounds.X + 10), $e.Bounds.Y, ($e.Bounds.Width - 12), $e.Bounds.Height)
  [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.Header.Text, $FontBold, $r, $C.Dim, $TF)
})
$lv.add_DrawItem({ param($s, $e) })
$lv.add_DrawSubItem({
  param($s, $e)
  $f = $script:Shown[[int]$e.Item.Tag]
  $g = $e.Graphics
  $bg = if ($e.Item.Selected) { $C.Blue } elseif ($e.ItemIndex % 2) { $C.PanelAlt } else { $C.Panel }
  $g.FillRectangle((New-Object System.Drawing.SolidBrush($bg)), $e.Bounds)
  $color = $C.Fg; $fnt = $Font; $x = $e.Bounds.X + 10
  switch ($e.ColumnIndex) {
    0 {
      $color = if ($e.Item.Selected) { $C.Fg } else { $SevColor[$f.Severity] }; $fnt = $FontBold
      $box = New-Object System.Drawing.Rectangle(($e.Bounds.X + 10), ($e.Bounds.Y + [int](($e.Bounds.Height - 16) / 2)), 16, 16)
      if ($f.Done) {
        [System.Windows.Forms.TextRenderer]::DrawText($g, '✓', $FontBold, $box, $C.Green, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter,VerticalCenter')
      } elseif (Test-Fixable $f) {
        $g.SmoothingMode = 'AntiAlias'
        if ($f.Checked) {
          $g.FillRectangle((New-Object System.Drawing.SolidBrush($C.Green)), $box)
          [System.Windows.Forms.TextRenderer]::DrawText($g, '✓', $FontBold, $box, $C.Bg, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter,VerticalCenter')
        } else {
          $g.DrawRectangle((New-Object System.Drawing.Pen($C.Dim, 1.5)), $box)
        }
      }
      $x = $e.Bounds.X + 36
    }
    1 { $color = if ($e.Item.Selected) { $C.Fg } else { $C.Muted } }
    3 { $color = if ($e.Item.Selected) { $C.Fg } elseif ($f.Done) { $C.Green } elseif (Test-Fixable $f) { $C.Green } else { $C.Accent } }
  }
  $r = New-Object System.Drawing.Rectangle($x, $e.Bounds.Y, ($e.Bounds.Right - $x - 2), $e.Bounds.Height)
  [System.Windows.Forms.TextRenderer]::DrawText($g, $e.SubItem.Text, $fnt, $r, $color, $TF)
})
$lv.add_Resize({
  $w = $lv.ClientSize.Width - $lv.Columns[0].Width - $lv.Columns[1].Width - $lv.Columns[3].Width
  if ($w -gt 200) { $lv.Columns[2].Width = $w }
})

function Toggle-Finding([int]$Index) {
  $f = $script:Shown[$Index]
  if (-not (Test-Fixable $f)) { return }
  $f.Checked = -not $f.Checked
  $lv.Invalidate(); Update-Counts
}
$lv.add_MouseClick({
  param($s, $e)
  $hit = $lv.HitTest($e.Location)
  if ($hit.Item -and $e.X -lt ($hit.Item.Bounds.X + 34)) { Toggle-Finding ([int]$hit.Item.Tag) }
})
$lv.add_DoubleClick({ if ($lv.SelectedItems.Count) { Toggle-Finding ([int]$lv.SelectedItems[0].Tag) } })
$lv.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Space' -and $lv.SelectedItems.Count) { Toggle-Finding ([int]$lv.SelectedItems[0].Tag); $e.Handled = $true } })

# details
$detailBox = New-Object System.Windows.Forms.TableLayoutPanel
$detailBox.Dock = 'Fill'; $detailBox.ColumnCount = 1; $detailBox.RowCount = 2; $detailBox.Padding = New-Object System.Windows.Forms.Padding(16, 12, 16, 12)
[void]$detailBox.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
[void]$detailBox.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
$rt = New-Object System.Windows.Forms.RichTextBox
$rt.Dock = 'Fill'; $rt.ReadOnly = $true; $rt.BorderStyle = 'None'; $rt.BackColor = $C.Panel; $rt.ForeColor = $C.Fg; $rt.Font = $Font; $rt.DetectUrls = $false
$actRow = New-Object System.Windows.Forms.FlowLayoutPanel
$actRow.AutoSize = $true; $actRow.Dock = 'Fill'; $actRow.Margin = New-Object System.Windows.Forms.Padding(0, 8, 0, 0)
$btnAct = New-Btn 'Action' 'primary'; $btnAct.Visible = $false
$lblActHint = New-Object System.Windows.Forms.Label -Property @{ AutoSize = $true; ForeColor = $C.Muted; Font = $FontSmall; Margin = (New-Object System.Windows.Forms.Padding(4, 8, 0, 0)) }
$actRow.Controls.AddRange(@($btnAct, $lblActHint))
$detailBox.Controls.Add($rt, 0, 0); $detailBox.Controls.Add($actRow, 0, 1)
$split.Panel2.Controls.Add($detailBox)

function Add-Rt([string]$Text, $Fnt, $Color) {
  $rt.SelectionStart = $rt.TextLength; $rt.SelectionLength = 0
  $rt.SelectionFont = $Fnt; $rt.SelectionColor = $Color
  $rt.AppendText($Text)
}
function Show-Welcome {
  $rt.Clear()
  Add-Rt ((L 'Что проверяется' 'What gets checked') + "`n") $FontTitle $C.Accent
  Add-Rt (L ("• Система — процессор, память, время загрузки, как давно не перезагружался`n" +
             "• Диски — свободное место, здоровье, ошибки`n" +
             "• Мусор — временные файлы, дампы, Корзина, старые установщики`n" +
             "• Автозагрузка — что стартует с Windows, скрытый автозапуск`n" +
             "• Безопасность — антивирус, майнеры, прокси, hosts, неподписанные программы`n" +
             "• Браузеры — расширения, подмена поиска, «политики»`n" +
             "• Стабильность — аварийные выключения, синие экраны, вылеты за 30 дней`n" +
             "• Игры и FPS — схема питания, запись Game Bar, частота мониторов`n" +
             "• Обновления Windows`n`n") `
            ("• System — CPU, memory, boot time, days since last restart`n" +
             "• Disks — free space, health, errors`n" +
             "• Junk files — temp files, crash dumps, Recycle Bin, old installers`n" +
             "• Startup — what starts with Windows, hidden autostart`n" +
             "• Security — antivirus, miners, proxy, hosts, unsigned programs`n" +
             "• Browsers — extensions, hijacked search, policies`n" +
             "• Stability — unexpected shutdowns, blue screens, crashes in 30 days`n" +
             "• Gaming & FPS — power plan, Game Bar recording, monitor refresh rate`n" +
             "• Windows Update`n`n")) $Font $C.Dim
  Add-Rt (L 'Проверка ничего не меняет. Пароли, cookies, история браузера и личные файлы не открываются.' 'The check changes nothing. Passwords, cookies, browser history and personal files are not opened.') $FontSmall $C.Muted
  $btnAct.Visible = $false; $lblActHint.Text = ''
}
function Show-Details($f) {
  $script:Current = $f
  $rt.Clear()
  Add-Rt "$($f.Title)`n" $FontTitle $SevColor[$f.Severity]
  Add-Rt "$($SevName[$f.Severity])  ·  $($f.Category)`n`n" $FontSmall $C.Muted
  if ($f.Detail) { Add-Rt "$($f.Detail)`n`n" $Font $C.Dim }
  if ($f.Advice) { Add-Rt (L 'Что советую: ' 'Suggestion: ') $FontBold $C.Accent; Add-Rt "$($f.Advice)`n" $Font $C.Fg }
  $rt.SelectionStart = 0; $rt.ScrollToCaret()
  if ($f.Done) { $btnAct.Visible = $false; $lblActHint.Text = L '✓ Сделано' '✓ Done'; $lblActHint.ForeColor = $C.Green }
  elseif (Test-Fixable $f) {
    $btnAct.Text = "$($f.ActionLabel) — $(L 'сделать сейчас' 'do it now')"; $btnAct.Visible = $true; $lblActHint.ForeColor = $C.Muted
    $lblActHint.Text = if ($f.Action -in 'RecycleOld', 'DisableStartup') { L 'Сначала покажу список — выберешь галочками. Потом спрошу подтверждение.' 'First you get a list to tick. Then I ask for confirmation.' } else { L 'Перед изменением спрошу подтверждение, старые значения сохраню.' 'I will ask before changing anything and save the old values.' }
  }
  elseif ($f.Action) { $btnAct.Text = $f.ActionLabel; $btnAct.Visible = $true; $lblActHint.ForeColor = $C.Muted; $lblActHint.Text = L 'Просто откроет нужное окно — сам ничего не меняет.' 'Just opens the right window — changes nothing by itself.' }
  else { $btnAct.Visible = $false; $lblActHint.Text = '' }
}

function Update-Counts {
  $fix = @($script:Shown | Where-Object { Test-Fixable $_ })
  $n = @($fix | Where-Object { $_.Checked }).Count
  $btnDoChecked.Text = (L 'Сделать отмеченное' 'Fix selected') + " ($n)"; $btnDoChecked.Enabled = ($n -gt 0)
  $btnDoAll.Text = (L 'Сделать всё' 'Fix all') + " ($($fix.Count))"; $btnDoAll.Enabled = ($fix.Count -gt 0)
  $lblHint.Text = if ($fix.Count) { L '☐ — можно исправить автоматически: кликни по квадратику (или пробел), чтобы отметить' '☐ — can be fixed automatically: click the box (or press Space) to tick it' } else { '' }
}
function Refresh-List {
  for ($i = 0; $i -lt $script:Shown.Count; $i++) {
    $f = $script:Shown[$i]
    $lv.Items[$i].SubItems[3].Text = if ($f.Done) { L '✓ Сделано' '✓ Done' } else { "$($f.ActionLabel)" }
  }
  $lv.Invalidate(); Update-Counts
}
function Fill-List($Result) {
  $script:Shown = @($Result.Findings | Sort-Object @{ e = { $SevOrder[$_.Severity] } }, Category)
  foreach ($f in $script:Shown) { $f | Add-Member -NotePropertyName Checked -NotePropertyValue $false -Force }
  $lv.BeginUpdate(); $lv.Items.Clear()
  for ($i = 0; $i -lt $script:Shown.Count; $i++) {
    $f = $script:Shown[$i]
    $it = New-Object System.Windows.Forms.ListViewItem($SevText[$f.Severity])
    [void]$it.SubItems.Add($f.Category); [void]$it.SubItems.Add($f.Title); [void]$it.SubItems.Add("$($f.ActionLabel)")
    $it.Tag = $i
    [void]$lv.Items.Add($it)
  }
  $lv.EndUpdate()
  $names = @{ bad = (L 'Проблем' 'Problems'); warn = (L 'Стоит глянуть' 'Worth a look'); info = (L 'К сведению' 'FYI'); ok = (L 'В порядке' 'OK') }
  foreach ($k in $SumLabels.Keys) { $SumLabels[$k].Text = "$($names[$k]): $(@($script:Shown | Where-Object { $_.Severity -eq $k }).Count)" }
  Update-Counts
  if ($lv.Items.Count) { $lv.Items[0].Selected = $true; $lv.Items[0].Focused = $true }
}

$lv.add_SelectedIndexChanged({ if ($lv.SelectedItems.Count) { Show-Details $script:Shown[[int]$lv.SelectedItems[0].Tag] } })

# ---------- background scan ----------
$sync = [hashtable]::Synchronized(@{})
$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 250
$checksFile = Join-Path $AppDir 'engine\Checks.ps1'
$script:Shown = @()

function Start-Scan {
  $sync.Progress = 0; $sync.Status = (L 'Запускаю...' 'Starting...'); $sync.Result = $null; $sync.Error = $null; $sync.Done = $false
  $btnScan.Enabled = $false; $btnReport.Enabled = $false; $btnDoChecked.Enabled = $false; $btnDoAll.Enabled = $false; $btnAct.Visible = $false
  $script:Shown = @(); $lv.Items.Clear(); foreach ($l in $SumLabels.Values) { $l.Text = '' }; $lblHint.Text = ''
  $rt.Clear(); Add-Rt (L 'Идёт проверка... Можно пока заниматься своими делами, только не запускай тяжёлые игры — замер нагрузки будет неточным.' 'Checking... You can keep working, just avoid heavy games — they would skew the load measurement.') $Font $C.Dim
  $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
  $iss.ExecutionPolicy = 'Bypass'
  $rs = [runspacefactory]::CreateRunspace($iss); $rs.ApartmentState = 'STA'; $rs.Open()
  $ps = [powershell]::Create(); $ps.Runspace = $rs
  [void]$ps.AddScript({
    param($sync, $file, $lang)
    try { $script:Lang = $lang; . $file; $sync.Result = Invoke-PcChecks -Sync $sync -Lang $lang }
    catch { $sync.Error = $_.Exception.Message }
    finally { $sync.Done = $true }
  }).AddArgument($sync).AddArgument($checksFile).AddArgument($script:Lang)
  $script:ScanPs = $ps; $script:ScanHandle = $ps.BeginInvoke()
  $timer.Start()
}

function Complete-Scan {
  $btnScan.Enabled = $true; $btnScan.Text = L 'Проверить ещё раз' 'Check again'
  if ($sync.Error -or -not $sync.Result) { $lblStatus.Text = L 'Проверка не удалась.' 'The check failed.'; Show-Msg ((L "Проверка не удалась:`n" "The check failed:`n") + $sync.Error) 'Error'; return }
  $r = $sync.Result
  Fill-List $r
  $prev = $null
  if (Test-Path -LiteralPath $MetricsFile) { try { $prev = Get-Content -LiteralPath $MetricsFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  $file = Join-Path $ReportsDir ('report-' + $r.Date.ToString('yyyy-MM-dd_HH-mm') + '.html')
  try {
    New-PcReport -Result $r -OutFile $file -Previous $prev
    $script:LastReport = $file; $btnReport.Enabled = $true
    @{ Date = $r.Date.ToString('yyyy-MM-dd HH:mm'); Metrics = $r.Metrics } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $MetricsFile -Encoding UTF8
    $lblStatus.Text = (L 'Готово. Отчёт сохранён: ' 'Done. Report saved: ') + "reports\$(Split-Path $file -Leaf)"
  } catch { $lblStatus.Text = (L 'Готово, но отчёт не сохранился: ' 'Done, but the report was not saved: ') + $_.Exception.Message }
}

$timer.add_Tick({
  $prog.Value = [math]::Max(0, [math]::Min(100, [int]$sync.Progress))
  if ($sync.Status) { $lblStatus.Text = $sync.Status }
  if ($sync.Done) {
    $timer.Stop()
    try { $script:ScanPs.EndInvoke($script:ScanHandle) | Out-Null } catch {}
    try { $script:ScanPs.Runspace.Close(); $script:ScanPs.Dispose() } catch {}
    Complete-Scan
  }
})

# ---------- buttons ----------
$btnScan.add_Click({ Start-Scan })
$btnDoChecked.add_Click({ Invoke-Batch @($script:Shown | Where-Object { (Test-Fixable $_) -and $_.Checked }) })
$btnDoAll.add_Click({
  $all = @($script:Shown | Where-Object { Test-Fixable $_ })
  foreach ($f in $all) { $f.Checked = $true }; $lv.Invalidate(); Update-Counts
  Invoke-Batch $all
})
$btnReport.add_Click({ if ($script:LastReport) { Start-Process $script:LastReport } })
$btnFolder.add_Click({ Start-Process explorer.exe -ArgumentList "`"$ReportsDir`"" })
$btnRestore.add_Click({
  if (-not (Ask-Yes (L "Создать точку восстановления системы?`n`nЭто «снимок» настроек Windows, к которому можно откатиться, если что-то пойдёт не так. Нужны права администратора — Windows спросит разрешение. Займёт до минуты." "Create a system restore point?`n`nIt is a snapshot of Windows settings you can roll back to if something goes wrong. Administrator rights are needed — Windows will ask. Takes up to a minute."))) { return }
  $form.Cursor = 'WaitCursor'; $lblStatus.Text = L 'Создаю точку восстановления (до минуты)...' 'Creating a restore point (up to a minute)...'; $form.Refresh()
  try { $rp = New-RestorePoint $AppDir } finally { $form.Cursor = 'Default' }
  $lblStatus.Text = $(if ($rp.Ok) { L 'Точка восстановления: готово.' 'Restore point: done.' } else { L 'Точка восстановления не создана.' 'Restore point was not created.' })
  Show-Msg $rp.Message
})
$btnLang.add_Click({
  if ($timer.Enabled -and -not (Ask-Yes (L 'Идёт проверка. Прервать и сменить язык?' 'A check is running. Stop it and switch language?'))) { return }
  $new = if ($script:Lang -eq 'ru') { 'en' } else { 'ru' }
  try { @{ Lang = $new } | ConvertTo-Json | Set-Content -LiteralPath $SettingsFile -Encoding UTF8 } catch {}
  # Restart the window in the new language
  Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$script:SelfPath`"") -ErrorAction SilentlyContinue
  $form.Close()
})

$btnAct.add_Click({
  $f = $script:Current
  if (-not $f -or -not $f.Action) { return }
  if (Test-Fixable $f) { Invoke-Batch @($f); return }
  $d = $f.ActionData
  try {
    switch ($f.Action) {
      'OpenUri' { Start-Process $d }
      'Run' { if ($d.Args) { Start-Process $d.Exe -ArgumentList $d.Args } else { Start-Process $d.Exe } }
      'OpenFolder' { Start-Process explorer.exe -ArgumentList "`"$d`"" }
      'OpenBrowser' {
        try { Start-Process $d.Exe -ArgumentList $d.Url -ErrorAction Stop }
        catch { Show-Msg ((L "Не получилось открыть браузер. Открой его сам и введи в адресной строке:`n" "Could not open the browser. Open it yourself and type in the address bar:`n") + $d.Url) }
      }
    }
  } catch { Show-Msg ((L 'Не получилось: ' 'Failed: ') + $_.Exception.Message) 'Warning' }
})

$form.add_Shown({
  Set-DarkTitle $form
  $split.SplitterDistance = [int]($split.Height * 0.55)
  $lv.Columns[2].Width = [math]::Max(300, $lv.ClientSize.Width - 190 - 130 - 250)
  Show-Welcome
})
$form.add_FormClosing({ $timer.Stop(); if ($script:ScanPs) { try { $script:ScanPs.Stop() } catch {} } })

[void]$form.ShowDialog()
