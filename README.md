# ❄ PC Checkup

**English** · [Русский](README.ru.md)

A Windows app that checks your computer, explains what it found in plain words, and suggests what to do. If you allow it, it can fix some of the problems by itself.

Nothing to install: it is plain PowerShell, which already comes with Windows 10 and 11. The interface is available in **English and Russian**. The language follows your Windows language, and you can switch it with the button in the window.

## How to run

1. Download the archive: **Code → Download ZIP** (or get it from Releases).
2. Unpack it to any folder.
3. Double-click `PC Checkup.vbs`. If Windows asks, click "Open".
4. Click **Check computer**. The check takes about a minute.

If the `.vbs` file does not start, right-click `PCCheckup.ps1` → "Run with PowerShell".

## What it checks

| Section | What it looks at |
|---|---|
| System | idle CPU and memory load, Windows boot time, days since last restart |
| Disks | free space, disk health, read/write errors |
| Junk files | temp files, crash dumps, Recycle Bin, old installers in Downloads, hibernation file |
| Startup | what starts with Windows, modified Winlogon, hidden WMI jobs, suspicious Task Scheduler tasks |
| Security | antivirus and its definitions, two antiviruses at once, miners (load with nothing running), proxy, hosts file, unsigned programs in user folders |
| Browsers | extensions with access to all sites, hijacked search, browser "policies" (Chrome, Edge, Brave, Yandex, Opera) |
| Stability | unexpected shutdowns, blue screens, WHEA hardware errors, graphics driver failures, app crashes in the last 30 days |
| Gaming & FPS | power plan, Xbox Game Bar recording, Game Mode, monitor refresh rate (for example 60 Hz on a 144 Hz monitor), overlays |
| Updates | when Windows was last updated, whether updates are waiting for a restart |

After each check the app saves an HTML report to the `reports` folder. The next report shows before and after for each number.

## Fixing with checkboxes

- Findings the app can fix by itself have a ☐ box. Tick the ones you want and click **Fix selected**, or click **Fix all**.
- For junk files and startup apps you get a list where you tick specific files and programs.
- Before changing anything, the app shows the final list and asks you to confirm. You can also create a restore point first.
- Other findings are suggestions. Their button only opens the right Windows window.

## Safety

- The check itself **changes nothing** on the computer.
- Files are only moved **to the Recycle Bin**. The app first checks that the Bin has enough room, because when it is full Windows deletes files permanently.
- Before changing a setting, the app saves the old value to the `backups` folder.
- Passwords, cookies, browser history and personal files are not opened.
- Nothing is sent to the internet.
- Administrator rights are needed only for a restore point.
- The app does not touch Microsoft Defender, BIOS, graphics drivers, overclocking or anti-cheats.

## Files

```
PC Checkup.vbs            start without a console window
PCCheckup.ps1             the main window
engine/Lang.ps1           English / Russian texts
engine/Checks.ps1         checks (read-only)
engine/Actions.ps1        fixes (Recycle Bin, startup, settings)
engine/Report.ps1         HTML report
engine/restore-point.ps1  restore point (runs as administrator)
```

## License

MIT — see [LICENSE](LICENSE).
