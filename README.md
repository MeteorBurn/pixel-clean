# pixel-clean

Automated OLED pixel cleaning for an ASUS PG32UCDM monitor on Windows, run hidden from Task Scheduler.

The script accumulates active computer use and, once enough has built up and the user has been idle long enough, starts the monitor's pixel-cleaning routine over DDC/CI.

## How It Works

1. Task Scheduler runs `wscript.exe //B Launch.vbs` every 15 minutes; the launcher starts `PixelClean.ps1` with no visible window.
2. The script measures idle time (`GetLastInputInfo`) and adds the time since the previous check, minus the current idle stretch, to the active-use total. Gaps longer than 20 minutes (sleep, shutdown) are not counted.
3. When the total reaches 4 hours and the user has been idle for 20 minutes, a cleaning cycle starts.
4. The cycle finds the PG32UCDM with `winddcutil.exe`, records the current AC display timeout in `PixelCleanRestore.json`, sets the timeout to 10 minutes, sends VCP `0xFD` (current value + 16), waits 361 s, then restores and verifies the original timeout.
5. If a cycle is interrupted (sleep, shutdown, kill), the next check finds `PixelCleanRestore.json` and restores the original display timeout.

Named mutexes prevent overlapping cycles and checks; active time keeps being counted while a manual cycle is running. State is written atomically. A successful command does not confirm that the panel finished cleaning; the log records `completion=unverified`.

The thresholds are constants at the top of `PixelClean.ps1`.

## Files

- `Launch.vbs` - hidden launcher. No argument runs the scheduled check; `clean` starts a real cleaning cycle immediately.
- `PixelClean.ps1` - the whole logic. No switch: scheduled check. `-Clean`: one cycle now. `-DryRun`: print the decision without saving state or touching the monitor.
- `winddcutil.exe` - DDC/CI command-line tool from [scottaxcell/winddcutil](https://github.com/scottaxcell/winddcutil); keep it next to the script.

Runtime files (not committed): `PixelCleanState.json`, `PixelCleanRestore.json` (only while a cycle is in progress or was interrupted), `PixelClean.log` (rotated to `PixelClean.log.1` at 512 KB). Skips are logged only when the skip reason changes.

## Task Scheduler

```text
Execute: wscript.exe
Arguments: //B "<path-to-repository>\Launch.vbs"
Working directory: <path-to-repository>
Trigger: repeat every 15 minutes
```

Update the action if the repository is moved.

## Safety Notes

- `Launch.vbs clean` and `PixelClean.ps1 -Clean` start a real cleaning cycle. Do not touch the mouse or keyboard until the power LED stops flashing, or the monitor may abort the cycle.
- Do not run the scheduled task manually when cleaning is due and the computer is idle.
- Keep launches windowless; a visible `powershell.exe` action defeats the VBS wrapper.

## Verification

Read-only checks:

```powershell
.\PixelClean.ps1 -DryRun
.\winddcutil.exe detect
.\winddcutil.exe getvcp <monitor-index> 0xfd
```

Do not use `winddcutil.exe setvcp` for verification unless a real cleaning cycle is intended.
