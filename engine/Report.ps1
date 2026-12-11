# PC Checkup — HTML report (dark Nord theme).

. (Join-Path $PSScriptRoot 'Lang.ps1')

function ConvertTo-HtmlText([string]$s) {
  if (-not $s) { return '' }
  ([System.Net.WebUtility]::HtmlEncode($s)) -replace "`r?`n", '<br>'
}

function New-PcReport {
  param($Result, [string]$OutFile, $Previous)
  $sevName = @{ bad = (L 'Проблема' 'Problem'); warn = (L 'Стоит глянуть' 'Worth a look'); info = (L 'К сведению' 'FYI'); ok = (L 'В порядке' 'OK') }
  $order = @{ bad = 0; warn = 1; info = 2; ok = 3 }
  $fs = @($Result.Findings | Sort-Object @{ e = { $order[$_.Severity] } }, Category)
  $issues = @($fs | Where-Object { $_.Severity -ne 'ok' })
  $oks = @($fs | Where-Object { $_.Severity -eq 'ok' })
  $cnt = @{}; foreach ($k in 'bad', 'warn', 'info', 'ok') { $cnt[$k] = @($fs | Where-Object { $_.Severity -eq $k }).Count }
  $h = { param($s) ConvertTo-HtmlText $s }
  $lang = if ($script:Lang -eq 'ru') { 'ru' } else { 'en' }
  $dateLong = if ($lang -eq 'ru') { $Result.Date.ToString('dd.MM.yyyy в HH:mm') } else { $Result.Date.ToString('yyyy-MM-dd HH:mm') }

  $sb = New-Object System.Text.StringBuilder
  $null = $sb.Append(@"
<!DOCTYPE html>
<html lang="$lang"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>PC Checkup — $($Result.Computer) — $($Result.Date.ToString('yyyy-MM-dd HH:mm'))</title>
<style>
:root{--bg:#2E3440;--card:#3B4252;--card2:#434C5E;--line:#4C566A;--fg:#ECEFF4;--dim:#D8DEE9;--muted:#9aa5b8;--accent:#88C0D0;--blue:#5E81AC;--frost:#81A1C1;--red:#BF616A;--orange:#D08770;--yellow:#EBCB8B;--green:#A3BE8C}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.55 "Segoe UI",system-ui,sans-serif}
.wrap{max-width:1120px;margin:0 auto;padding:36px 24px 60px}
h1{margin:0;font-size:30px;color:var(--accent);font-weight:600}
h2{margin:36px 0 14px;font-size:20px;font-weight:600;color:var(--dim)}
.sub{color:var(--muted);margin-top:4px}
.chips{display:flex;gap:10px;flex-wrap:wrap;margin-top:22px}
.chip{background:var(--card);border-radius:10px;padding:10px 16px;border-left:4px solid var(--line)}
.chip b{font-size:22px;margin-right:6px}
.chip.bad{border-color:var(--red)} .chip.bad b{color:var(--red)}
.chip.warn{border-color:var(--yellow)} .chip.warn b{color:var(--yellow)}
.chip.info{border-color:var(--frost)} .chip.info b{color:var(--frost)}
.chip.ok{border-color:var(--green)} .chip.ok b{color:var(--green)}
.card{background:var(--card);border-radius:12px;padding:6px 0;overflow:hidden}
table{width:100%;border-collapse:collapse}
th,td{padding:10px 16px;text-align:left;vertical-align:top}
th{color:var(--muted);font-weight:600;font-size:13px;text-transform:uppercase;letter-spacing:.04em;border-bottom:1px solid var(--line)}
tr+tr td{border-top:1px solid #444c5c}
td.num{white-space:nowrap;font-variant-numeric:tabular-nums}
.better{color:var(--green)} .worse{color:var(--orange)} .same{color:var(--muted)}
.item{background:var(--card);border-radius:12px;padding:16px 20px;margin-bottom:12px;border-left:4px solid var(--line)}
.item.bad{border-color:var(--red)} .item.warn{border-color:var(--yellow)} .item.info{border-color:var(--frost)} .item.ok{border-color:var(--green)}
.item .top{display:flex;gap:12px;align-items:baseline;flex-wrap:wrap}
.item .n{color:var(--muted);font-weight:600}
.item .t{font-size:16.5px;font-weight:600}
.badge{font-size:12px;padding:2px 9px;border-radius:20px;background:var(--card2);white-space:nowrap}
.badge.bad{color:var(--red)} .badge.warn{color:var(--yellow)} .badge.info{color:var(--frost)} .badge.ok{color:var(--green)}
.cat{color:var(--muted);font-size:13px}
.detail{color:var(--dim);margin-top:8px;font-size:14px}
.advice{margin-top:10px;padding:10px 14px;background:#2E3440;border-radius:8px}
.advice b{color:var(--accent)}
.act{margin-top:8px;font-size:13px;color:var(--muted)}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(320px,1fr));gap:12px}
.kv{background:var(--card);border-radius:10px;padding:12px 16px}
.kv .k{color:var(--muted);font-size:13px} .kv .v{margin-top:2px}
.note{background:var(--card);border-left:4px solid var(--accent);border-radius:10px;padding:12px 16px;color:var(--dim)}
footer{margin-top:40px;color:var(--muted);font-size:13px}
</style></head><body><div class="wrap">
<h1>❄ PC Checkup</h1>
<div class="sub">$(L 'Компьютер' 'Computer') <b>$(& $h $Result.Computer)</b> · $(L 'проверен' 'checked') $dateLong · $(L 'проверка ничего не меняла на компьютере' 'the check changed nothing on the computer')</div>
<div class="chips">
<div class="chip bad"><b>$($cnt.bad)</b>$(L 'проблем' 'problems')</div>
<div class="chip warn"><b>$($cnt.warn)</b>$(L 'стоит глянуть' 'worth a look')</div>
<div class="chip info"><b>$($cnt.info)</b>$(L 'к сведению' 'FYI')</div>
<div class="chip ok"><b>$($cnt.ok)</b>$(L 'в порядке' 'OK')</div>
</div>
"@)

  if ($Result.Info.Contains('!')) { $null = $sb.Append("<p class=`"note`">$(& $h $Result.Info['!'])</p>") }

  # Numbers (before / now). Old metric files have no Key — fall back to Name.
  $prevMap = @{}
  $prevDate = ''
  if ($Previous) { $prevDate = "$($Previous.Date)"; foreach ($m in @($Previous.Metrics)) { $k = if ($m.Key) { "$($m.Key)" } else { "$($m.Name)" }; $prevMap[$k] = $m } }
  $null = $sb.Append("<h2>$(L 'Цифры' 'Numbers')</h2><div class=`"card`"><table><tr><th>$(L 'Показатель' 'Metric')</th>")
  if ($prevDate) { $null = $sb.Append("<th>$(L 'Было' 'Before') ($(& $h $prevDate))</th>") }
  $null = $sb.Append("<th>$(L 'Сейчас' 'Now')</th></tr>")
  foreach ($m in $Result.Metrics) {
    $cur = "$($m.Value) $($m.Unit)"
    $null = $sb.Append("<tr><td>$(& $h $m.Name)</td>")
    if ($prevDate) {
      $p = $prevMap["$($m.Key)"]; if (-not $p) { $p = $prevMap["$($m.Name)"] }
      $cls = 'same'; $arrow = ''
      if ($p) {
        $a = [double]$p.Value; $b = [double]$m.Value
        if ($b -ne $a) {
          $good = ($m.Better -eq 'lower' -and $b -lt $a) -or ($m.Better -eq 'higher' -and $b -gt $a)
          $cls = if ($good) { 'better' } else { 'worse' }
          $arrow = if ($b -gt $a) { ' ▲' } else { ' ▼' }
        }
        $null = $sb.Append("<td class=`"num same`">$($p.Value) $($m.Unit)</td>")
      } else { $null = $sb.Append('<td class="num same">—</td>') }
      $null = $sb.Append("<td class=`"num $cls`">$cur$arrow</td></tr>")
    } else { $null = $sb.Append("<td class=`"num`">$cur</td></tr>") }
  }
  $null = $sb.Append('</table></div>')

  # Findings and advice
  $null = $sb.Append("<h2>$(L 'Что нашёл и что советую' 'What I found and what I suggest')</h2>")
  if (-not $issues.Count) { $null = $sb.Append("<p class=`"note`">$(L 'Ничего плохого не нашёл — компьютер в хорошем состоянии.' 'Nothing bad found — the computer is in good shape.') 🎉</p>") }
  $n = 0
  foreach ($f in $issues) {
    $n++
    $null = $sb.Append("<div class=`"item $($f.Severity)`"><div class=`"top`"><span class=`"n`">$n.</span><span class=`"t`">$(& $h $f.Title)</span><span class=`"badge $($f.Severity)`">$($sevName[$f.Severity])</span><span class=`"cat`">$(& $h $f.Category)</span></div>")
    if ($f.Detail) { $null = $sb.Append("<div class=`"detail`">$(& $h $f.Detail)</div>") }
    if ($f.Advice) { $null = $sb.Append("<div class=`"advice`"><b>$(L 'Что делать:' 'What to do:')</b> $(& $h $f.Advice)</div>") }
    if ($f.ActionLabel) { $null = $sb.Append("<div class=`"act`">$(L 'В окне PC Checkup есть кнопка' 'The PC Checkup window has a button'): «$(& $h $f.ActionLabel)»</div>") }
    $null = $sb.Append('</div>')
  }

  if ($oks.Count) {
    $null = $sb.Append("<h2>$(L 'Что в порядке' 'What is fine')</h2>")
    foreach ($f in $oks) {
      $null = $sb.Append("<div class=`"item ok`"><div class=`"top`"><span class=`"t`">✓ $(& $h $f.Title)</span><span class=`"cat`">$(& $h $f.Category)</span></div>")
      if ($f.Detail) { $null = $sb.Append("<div class=`"detail`">$(& $h $f.Detail)</div>") }
      $null = $sb.Append('</div>')
    }
  }

  $null = $sb.Append("<h2>$(L 'О компьютере' 'About this computer')</h2><div class=`"grid`">")
  foreach ($k in $Result.Info.Keys) { if ($k -ne '!') { $null = $sb.Append("<div class=`"kv`"><div class=`"k`">$(& $h $k)</div><div class=`"v`">$(& $h $Result.Info[$k])</div></div>") } }
  $null = $sb.Append('</div>')

  $null = $sb.Append("<footer>$(L 'Отчёт создан программой PC Checkup. Проверка только читала данные. Пароли, cookies, история браузера и личные файлы не открывались.' 'Report made by PC Checkup. The check only read data. Passwords, cookies, browser history and personal files were not opened.')</footer></div></body></html>")
  [IO.File]::WriteAllText($OutFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
}
