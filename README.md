# pixel-clean

Automatic pixel cleaning for the ASUS PG32UCDM OLED monitor on Windows.

The script counts how long you actually use the computer. After 4 hours it waits until you step away and starts the monitor's pixel cleaning. It runs hidden from Task Scheduler, no windows pop up.

## How it works

1. Task Scheduler runs `Launch.vbs` every 15 minutes. It only hides the PowerShell window and starts `PixelClean.ps1`.
2. The script adds the time since the last check, minus the time with no mouse or keyboard input, to the active-use counter. Gaps over 20 minutes (sleep, shutdown) are not counted.
3. Once the counter reaches 4 hours and you have been idle for 20 minutes, a cycle starts.
4. The script finds the PG32UCDM, sets the Windows display timeout to 10 minutes and sends the monitor the cleaning command.
5. After 6 minutes it restores the original display timeout and resets the counter.

The timeout is changed so that Windows turns off the video signal while the monitor cleans. The original value is saved to `PixelCleanRestore.json` first. If the PC sleeps or shuts down mid-cycle, the next run restores it from that file.

## What the monitor does

The monitor blanks the screen and the power LED flashes yellow for about 6 minutes, sometimes longer. When the LED stops flashing, cleaning is done.

Don't touch the mouse or keyboard while it flashes. If the monitor wakes up, it aborts the cycle, reports that cleaning was not completed and asks to retry in 60 minutes. Nothing breaks, the script will run it again after the next 4 hours.

The monitor does not report completion back to the PC, so the script only knows the command was sent without errors.

## Settings

All thresholds are at the top of `PixelClean.ps1`:

```powershell
$RequiredActiveHours         = 4    # hours of use between cleanings
$IdleThresholdMinutes        = 20   # idle minutes required before a cycle
$MaxCountableIntervalMinutes = 20   # longer gaps between checks are not counted
$CleanTimeoutSeconds = 600          # display timeout during a cycle
$CleanWaitSeconds    = 361          # wait before restoring the display timeout
```

Usually only the first two need changing. Keep `$MaxCountableIntervalMinutes` above 15, otherwise the intervals between scheduled runs stop counting.

## Setup

1. Put the folder anywhere, for example `C:\Utils\scripts\pixel-clean`. Keep `winddcutil.exe` next to the script.
2. Create a Task Scheduler task:

```text
Program:            wscript.exe
Arguments:          //B "C:\Utils\scripts\pixel-clean\Launch.vbs"
Working directory:  C:\Utils\scripts\pixel-clean
Trigger:            repeat every 15 minutes
```

3. Check that the monitor is visible, without changing anything:

```powershell
.\PixelClean.ps1 -DryRun
.\winddcutil.exe detect
```

If `winddcutil.exe` does not see the monitor, check that DDC/CI is enabled in the monitor menu. If you move the folder, update the path in the task.

## Manual run

Start a cycle right now:

```powershell
wscript.exe //B .\Launch.vbs clean
```

Only do this when you can leave the PC alone for about 10 minutes, otherwise the monitor aborts the cycle.

`.\PixelClean.ps1 -DryRun` shows what the script would decide now, without changing anything.

## Log

Everything goes to `PixelClean.log`. A successful cycle looks like this:

```text
2026-12-09 18:18:05 clean-start monitor=1 vcpFd=30761->30777 timeout=0s scheme=...
2026-12-09 18:24:06 clean-done timeout restored=0s completion=unverified
2026-12-09 18:24:06 run exitCode=0 active=14523/14400s idle=1260/1200s added=0s
```

Other entries:

- `skip reason=need-more-active-time`: 4 hours not reached yet.
- `skip reason=waiting-for-idle`: 4 hours reached, waiting for you to step away.
- `skip lock=... reason=already-running`: a check overlapped a running cycle and left it alone.
- `restored interrupted display timeout`: the last cycle was interrupted, the timeout was restored.
- `clean-error` or `error`: something failed, the reason is on the same line.

`skip` lines are written only when the reason changes. The current active time is in `PixelCleanState.json`, field `accumulatedActiveSeconds` (14400 = 4 hours). At 512 KB the log is renamed to `PixelClean.log.1` and a new one starts.

## Files

- `Launch.vbs`: hidden launcher. No argument runs the scheduled check, `clean` starts a cycle now.
- `PixelClean.ps1`: all logic and settings.
- `winddcutil.exe`: DDC/CI tool from [scottaxcell/winddcutil](https://github.com/scottaxcell/winddcutil).

Created at runtime and not committed: `PixelClean.log`, `PixelCleanState.json`, `PixelCleanRestore.json` (only during a cycle).

## Limitations

- Works only with the ASUS PG32UCDM, the monitor is found by model name.
- No confirmation from the monitor, the log always says `completion=unverified`.
- Written for Windows PowerShell 5.1, which ships with Windows 10 and 11.
- For checks use only `detect`, `capabilities` and `getvcp`. `winddcutil.exe setvcp` starts a real cleaning cycle.
