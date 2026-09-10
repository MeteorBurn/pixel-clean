# pixel-clean

Automated OLED pixel cleaning controller for an ASUS PG32UCDM monitor on Windows.

The project is designed to run from Task Scheduler without opening visible console windows. The controller tracks recent active computer use, waits until enough active time has accumulated, and starts the real monitor pixel cleaning routine only after the user has been idle long enough.

## How It Works

1. Task Scheduler starts `PixelCleanControllerLauncher.vbs` with `wscript.exe`.
2. The launcher runs `PixelCleanController.ps1` hidden from the desktop.
3. The PowerShell controller reads `PixelCleanConfig.json` and `PixelCleanState.json`.
4. The controller measures Windows user idle time with `GetLastInputInfo`.
5. Active time is accumulated only when the previous check interval is recent enough and the machine was not idle for the whole interval.
6. When the configured active-time threshold is reached and the user is idle, the controller calls the cleaner in `PixelClean.ps1`.
7. The cleaner locates the PG32UCDM through `winddcutil.exe`, sends the DDC/CI pixel-cleaning command, waits for the cycle window, and restores and verifies the original Windows AC display timeout.

`PixelCleanController.ps1` decides whether a cycle is safe to start; `PixelClean.ps1` performs the monitor operation. `PixelCleanv2.vbs` remains a hidden compatibility launcher for intentional manual runs.

The cleaner reads effective power settings through the Windows power API, including inherited defaults. It restores the captured power scheme in `finally`, checks the restored value, and reports failures through the launcher to Task Scheduler. Native commands have a 30-second timeout; named mutexes prevent overlapping controllers and cleaners. Controller state is replaced atomically. A successful command and elapsed wait do not confirm physical completion by the panel; the cleaner log records `completion=unverified`.

## Files

- `PixelCleanController.ps1` - main controller. Reads config/state, tracks active time, checks idle time, logs decisions, and starts the cleaner when due.
- `PixelCleanConfig.json` - user-editable thresholds for idle time, required active use, and maximum countable interval length.
- `PixelCleanControllerLauncher.vbs` - hidden Task Scheduler launcher; waits for the controller and returns its exit code.
- `PixelClean.ps1` - pixel-clean executor with bounded commands and verified display-timeout restoration.
- `PixelCleanv2.vbs` - hidden compatibility launcher for the executor; returns its exit code.
- `winddcutil.exe` - bundled DDC/CI command-line dependency used to detect and control the monitor.

## Dependencies

This project uses `winddcutil.exe` to communicate with the monitor over DDC/CI. Download the official standalone executable from the upstream `winddcutil` repository:

- [scottaxcell/winddcutil](https://github.com/scottaxcell/winddcutil)

Place `winddcutil.exe` in the same directory as the scripts.

## Configuration

Edit `PixelCleanConfig.json`:

```json
{
  "idleThresholdMinutes": 20,
  "requiredActiveHours": 4,
  "maxCountableIntervalMinutes": 20
}
```

- `idleThresholdMinutes` - minimum idle time before a due cleaning cycle may start.
- `requiredActiveHours` - active-use time required before the next cleaning cycle is considered due.
- `maxCountableIntervalMinutes` - maximum controller check gap that can still contribute active time. Longer gaps are ignored so stale scheduler runs do not over-count use.

## Runtime State and Logs

The controller and cleaner create local runtime files next to the scripts:

- `PixelCleanState.json` - accumulated active time, last check time, and last successful clean time.
- `PixelCleanController.log` - controller decisions such as skipped checks, due cycles, and cleaner exit codes.
- `PixelCleanv2.log` - cleaner actions, monitor detection, DDC/CI command result, and display-timeout restore result.

These files are intentionally excluded from git.

## Task Scheduler

The scheduled task should launch the VBS wrapper, not the PowerShell script directly, so that runs remain hidden:

```text
wscript.exe //B "<path-to-repository>\PixelCleanControllerLauncher.vbs"
```

Recommended Task Scheduler action:

```text
Execute: wscript.exe
Arguments: //B "<path-to-repository>\PixelCleanControllerLauncher.vbs"
Working directory: <path-to-repository>
```

If the project is copied to another directory, update the scheduled task action and working directory to match the deployed copy.

## Safety Notes

- Do not run `PixelCleanv2.vbs` manually unless you intentionally want to start a real pixel cleaning cycle.
- Do not trigger the scheduled task manually when `PixelCleanState.json` indicates that cleaning is due and the computer may be idle.
- Keep launcher paths windowless; direct visible `powershell.exe` Task Scheduler actions defeat the purpose of the VBS wrapper.
- The cleaner restores the original Windows AC display timeout after the monitor operation.

## Verification

Cheap read-only checks:

```powershell
.\winddcutil.exe detect
.\winddcutil.exe capabilities <monitor-index>
.\winddcutil.exe getvcp <monitor-index> 0xfd
```

Script parse check after controller edits:

```powershell
$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile(
  ".\PixelCleanController.ps1",
  [ref]$tokens,
  [ref]$errors
)
$errors
```

Do not use `winddcutil.exe setvcp` for verification unless starting a real pixel cleaning cycle is explicitly intended.
