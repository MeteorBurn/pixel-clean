#Requires -Version 5.1
# PG32UCDM OLED pixel cleaning, run hidden by Launch.vbs.
#   (no switch)  scheduled check: count active use, clean once enough has built up and the user is idle
#   -Clean       run one cleaning cycle now
#   -DryRun      print the scheduled decision without saving state or touching the monitor
param([switch]$Clean, [switch]$DryRun)
$ErrorActionPreference = 'Stop'

$RequiredActiveHours         = 4    # active use between cleanings
$IdleThresholdMinutes        = 20   # idle time required before a cycle starts
$MaxCountableIntervalMinutes = 20   # longer gaps between checks (sleep, shutdown) are not counted
$CleanTimeoutSeconds = 600          # temporary display timeout during a cycle
$CleanWaitSeconds    = 361          # cycle window before the original timeout is restored
$LogMaxBytes         = 512KB

$LogPath     = Join-Path $PSScriptRoot 'PixelClean.log'
$StatePath   = Join-Path $PSScriptRoot 'PixelCleanState.json'
$RestorePath = Join-Path $PSScriptRoot 'PixelCleanRestore.json'
$DdcPath     = Join-Path $PSScriptRoot 'winddcutil.exe'
$MonitorModel = 'PG32UCDM'

if (-not ('PixelCleanNative' -as [type])) {
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class PixelCleanNative {
    // Effective AC display timeout via the power API (includes inherited defaults).
    static Guid video = new Guid("7516b95f-f776-4464-8c53-06167f40cc99");
    static Guid timeout = new Guid("3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e");
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
    [DllImport("powrprof.dll")] static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, out uint value);
    [DllImport("powrprof.dll")] static extern uint PowerWriteACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, uint value);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveScheme(IntPtr root, ref Guid scheme);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
    static void Check(uint result) { if (result != 0) throw new Win32Exception((int)result); }
    public static Guid ActiveScheme() {
        IntPtr pointer;
        Check(PowerGetActiveScheme(IntPtr.Zero, out pointer));
        try { return (Guid)Marshal.PtrToStructure(pointer, typeof(Guid)); }
        finally { LocalFree(pointer); }
    }
    public static uint ReadTimeout(Guid scheme) {
        uint value;
        Check(PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref video, ref timeout, out value));
        return value;
    }
    public static void WriteTimeout(Guid scheme, uint value) {
        Check(PowerWriteACValueIndex(IntPtr.Zero, ref scheme, ref video, ref timeout, value));
        if (ActiveScheme() == scheme) Check(PowerSetActiveScheme(IntPtr.Zero, ref scheme));
    }

    // Time since the last keyboard or mouse input.
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    public static uint IdleMilliseconds() {
        var info = new LASTINPUTINFO { cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO)) };
        if (!GetLastInputInfo(ref info)) throw new Win32Exception();
        return unchecked((uint)Environment.TickCount - info.dwTime);
    }
}
'@
}

function Write-Log {
    param([string]$Message)
    if ((Test-Path -LiteralPath $LogPath) -and (Get-Item -LiteralPath $LogPath).Length -gt $LogMaxBytes) {
        Move-Item -LiteralPath $LogPath -Destination "$LogPath.1" -Force
    }
    Add-Content -LiteralPath $LogPath -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
}

# Runs $Action while holding the named mutex; returns 2 if another run holds it.
# 'PixelClean' guards the cleaning cycle and restore file; 'PixelClean.Check' guards the state file.
function Invoke-Locked {
    param([string]$Name, [scriptblock]$Action)
    $mutex = New-Object Threading.Mutex($false, "Local\$Name")
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { Write-Log "skip lock=$Name reason=already-running"; return 2 }
        return (& $Action)
    } finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Invoke-Ddc {
    param([string]$Arguments)
    $process = New-Object Diagnostics.Process
    $process.StartInfo = New-Object Diagnostics.ProcessStartInfo -Property @{
        FileName = $DdcPath; Arguments = $Arguments; UseShellExecute = $false
        CreateNoWindow = $true; RedirectStandardOutput = $true; RedirectStandardError = $true
    }
    try {
        $null = $process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            $process.Kill()
            throw "winddcutil $Arguments timed out"
        }
        $process.WaitForExit()   # flush redirected output
        if ($process.ExitCode -ne 0) { throw "winddcutil $Arguments failed ($($process.ExitCode)): $($stderr.Result.Trim())" }
        return $stdout.Result.Trim()
    } finally {
        $process.Dispose()
    }
}

function Find-Monitor {
    foreach ($line in ((Invoke-Ddc 'detect') -split '\r?\n')) {
        if ($line -notmatch '^\s*(\d+)\s') { continue }
        $index = $Matches[1]
        try {
            if ((Invoke-Ddc "capabilities $index") -match "model\($MonitorModel\)") { return $index }
        } catch {
            Write-Log "capabilities unavailable for display ${index}: $($_.Exception.Message)"
        }
    }
    throw "Monitor $MonitorModel not found."
}

function Set-DisplayTimeout {
    param([guid]$Scheme, [uint32]$Seconds)
    [PixelCleanNative]::WriteTimeout($Scheme, $Seconds)
    if ([PixelCleanNative]::ReadTimeout($Scheme) -ne $Seconds) { throw "Display timeout verification failed (expected ${Seconds}s)." }
}

# Restores the display timeout left behind by a cycle that was interrupted (sleep, shutdown, kill).
function Restore-PendingTimeout {
    if (-not (Test-Path -LiteralPath $RestorePath)) { return }
    $pending = Get-Content -LiteralPath $RestorePath -Raw | ConvertFrom-Json
    Set-DisplayTimeout ([guid]$pending.scheme) ([uint32]$pending.timeoutSeconds)
    Remove-Item -LiteralPath $RestorePath
    Write-Log "restored interrupted display timeout=$($pending.timeoutSeconds)s scheme=$($pending.scheme)"
}

function Invoke-PixelClean {
    try {
        Restore-PendingTimeout
        $scheme = [PixelCleanNative]::ActiveScheme()
        $originalTimeout = [PixelCleanNative]::ReadTimeout($scheme)
        $monitor = Find-Monitor

        $vcp = Invoke-Ddc "getvcp $monitor 0xfd"
        if ($vcp -notmatch '^VCP 0xfd (\d+)\s*$') { throw "Invalid VCP response: $vcp" }
        $current = [uint16]$Matches[1]
        $proposed = [uint16]($current + 16)
        Write-Log "clean-start monitor=$monitor vcpFd=$current->$proposed timeout=${originalTimeout}s scheme=$scheme"

        # Record the original timeout before touching it, so an interrupted cycle can be repaired.
        @{ scheme = "$scheme"; timeoutSeconds = $originalTimeout } | ConvertTo-Json | Set-Content -LiteralPath $RestorePath -Encoding ASCII
        try {
            Set-DisplayTimeout $scheme $CleanTimeoutSeconds
            $null = Invoke-Ddc "setvcp $monitor 0xfd $proposed"
            Start-Sleep -Seconds $CleanWaitSeconds
        } finally {
            Set-DisplayTimeout $scheme $originalTimeout
            Remove-Item -LiteralPath $RestorePath -ErrorAction SilentlyContinue
        }
        Write-Log "clean-done timeout restored=${originalTimeout}s completion=unverified"
        return 0
    } catch {
        Write-Log "clean-error $($_.Exception.Message)"
        return 1
    }
}

function Save-State {
    param([hashtable]$State)
    $temporary = "$StatePath.tmp"
    [IO.File]::WriteAllText($temporary, ($State | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $StatePath) { [IO.File]::Replace($temporary, $StatePath, [NullString]::Value) }
    else { [IO.File]::Move($temporary, $StatePath) }
}

function Invoke-Check {
    $state = @{ lastCheckTime = $null; accumulatedActiveSeconds = 0; lastCleanTime = $null; lastSkipReason = $null }
    if (Test-Path -LiteralPath $StatePath) {
        (Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value }
    }

    $now = Get-Date
    $idle = [int]([PixelCleanNative]::IdleMilliseconds() / 1000)
    $idleThreshold = $IdleThresholdMinutes * 60
    $required = [int]($RequiredActiveHours * 3600)

    # Count the interval since the last check as active, minus the current idle stretch,
    # unless the gap is too long to trust (sleep, shutdown, missed runs).
    $added = 0
    if ($state.lastCheckTime) {
        $elapsed = [int]($now - [datetime]$state.lastCheckTime).TotalSeconds
        if ($elapsed -gt 0 -and $elapsed -le $MaxCountableIntervalMinutes * 60 -and $idle -lt $elapsed) {
            $added = $elapsed - $idle
        }
    }
    $state.accumulatedActiveSeconds = [int]$state.accumulatedActiveSeconds + $added
    $state.lastCheckTime = $now.ToString('o')

    $status = 'active={0}/{1}s idle={2}/{3}s added={4}s' -f $state.accumulatedActiveSeconds, $required, $idle, $idleThreshold, $added
    $reason = if ($state.accumulatedActiveSeconds -lt $required) { 'need-more-active-time' }
              elseif ($idle -lt $idleThreshold) { 'waiting-for-idle' }
              else { $null }

    if ($DryRun) {
        Write-Host ("dry-run decision={0} {1}" -f $(if ($reason) { "skip:$reason" } else { 'clean' }), $status)
        return 0
    }

    $result = 0
    if ($reason) {
        if ($reason -ne $state.lastSkipReason) { Write-Log "skip reason=$reason $status" }
        $state.lastSkipReason = $reason
    } else {
        $result = Invoke-Locked 'PixelClean' { Invoke-PixelClean }
        if ($result -eq 0) {
            $state.accumulatedActiveSeconds = 0
            $state.lastCleanTime = $now.ToString('o')
        }
        Write-Log "run exitCode=$result $status"
        $state.lastSkipReason = $null
    }
    Save-State $state
    return $result
}

try {
    if ($DryRun) { exit (Invoke-Check) }
    if ($Clean)  { exit (Invoke-Locked 'PixelClean' { Invoke-PixelClean }) }
    exit (Invoke-Locked 'PixelClean.Check' {
        # Repair an interrupted cycle unless one is running right now; time is counted either way.
        $null = Invoke-Locked 'PixelClean' { Restore-PendingTimeout }
        Invoke-Check
    })
} catch {
    Write-Log "error $($_.Exception.Message)"
    exit 1
}
