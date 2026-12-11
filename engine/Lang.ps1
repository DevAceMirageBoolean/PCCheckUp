# PC Checkup — languages. L 'русский' 'English' returns the text in the current language ($script:Lang).

function Get-DefaultLang {
  $c = ''
  try { $c = (Get-UICulture).TwoLetterISOLanguageName } catch {}
  if ($c -in 'ru', 'uk', 'be', 'kk', 'ky', 'uz', 'tg') { 'ru' } else { 'en' }
}
function L([string]$Ru, [string]$En) { if ($script:Lang -eq 'ru') { $Ru } else { $En } }
if (-not $script:Lang) { $script:Lang = Get-DefaultLang }
