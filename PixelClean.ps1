$ErrorActionPreference = 'Stop'
$CleanLogPath = Join-Path $PSScriptRoot 'PixelCleanv2.log'
$DdcPath = Join-Path $PSScriptRoot 'winddcutil.exe'
$CleanerMutexName = 'Local\PixelClean.Cleaner'

# Read effective settings, including defaults absent from the per-scheme registry.
if (-not ('PixelCleanPower' -as [type])) {
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class PixelCleanPower {
    static Guid video = new Guid("7516b95f-f776-4464-8c53-06167f40cc99");
    static Guid timeout = new Guid("3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e");
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
    [DllImport("powrprof.dll")] static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, out uint value);
    [DllImport("powrprof.dll")] static extern uint PowerWriteACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, uint value);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveScheme(IntPtr root, ref Guid scheme);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
    static void Check(uint result) { if (result != 0) throw new Win32Exception((int)result); }
    public static Guid Active() {
        IntPtr pointer;
        Check(PowerGetActiveScheme(IntPtr.Zero, out pointer));
        try { return (Guid)Marshal.PtrToStructure(pointer, typeof(Guid)); }
        finally { LocalFree(pointer); }
    }
    public static uint Read(Guid scheme) {
        uint value;
        Check(PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref video, ref timeout, out value));
        return value;
    }
    public static void Write(Guid scheme, uint value) {
        Check(PowerWriteACValueIndex(IntPtr.Zero, ref scheme, ref video, ref timeout, value));
        // Reapply only while this scheme is still active.
        if (Active() == scheme) Check(PowerSetActiveScheme(IntPtr.Zero, ref scheme));
    }
}
'@
}

function Get-ActivePowerScheme { return [PixelCleanPower]::Active() }
function Get-DisplayTimeout {
    param([guid]$Scheme)
    return [PixelCleanPower]::Read($Scheme)
}
function Set-DisplayTimeout {
    param([guid]$Scheme, [uint32]$Seconds)
    [PixelCleanPower]::Write($Scheme, $Seconds)
}
function Write-CleanLog {
    param([string]$Message)
    Add-Content -LiteralPath $CleanLogPath -Value ('{0} - {1}' -f (Get-Date -Format 'dd.MM.yyyy HH:mm:ss'), $Message)
}

function Invoke-NativeCommand {
    param([string]$FilePath, [string]$Arguments, [int]$TimeoutSeconds = 30)
    $process = New-Object Diagnostics.Process
    $process.StartInfo.FileName = $FilePath
    $process.StartInfo.Arguments = $Arguments
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    try {
        $null = $process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $killer = Start-Process -FilePath "$env:SystemRoot\System32\taskkill.exe" -ArgumentList @('/PID', $process.Id, '/T', '/F') -WindowStyle Hidden -PassThru
            try { $null = $killer.WaitForExit(5000) } finally { $killer.Dispose() }
            if (-not $process.HasExited) { $process.Kill() }
            $null = $process.WaitForExit(5000)
            throw "Command timed out after ${TimeoutSeconds}s: $FilePath $Arguments"
        }
        if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout, $stderr), 1000)) {
            throw "Command output timed out: $FilePath $Arguments"
        }
        if ($process.ExitCode -ne 0) {
            throw "Command failed (exitCode=$($process.ExitCode)): $FilePath $Arguments; $($stderr.Result.Trim())"
        }
        return $stdout.Result.Trim()
    } finally {
        $process.Dispose()
    }
}

function Invoke-PixelClean {
    $mutex = $null
    $ownsMutex = $false
    try {
        $mutex = New-Object Threading.Mutex($false, $CleanerMutexName)
        try { $ownsMutex = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) {
            Write-CleanLog 'skip reason=already-running'
            return 2
        }

        $scheme = Get-ActivePowerScheme
        $originalTimeout = Get-DisplayTimeout $scheme
        $monitor = $null
        $detected = Invoke-NativeCommand $DdcPath 'detect'
        foreach ($line in ($detected -split '\r?\n')) {
            if ($line -notmatch '^\s*(\d+)\s') { continue }
            $candidate = $Matches[1]
            try {
                $capabilities = Invoke-NativeCommand $DdcPath "capabilities $candidate"
                if ($capabilities -match 'model\(PG32UCDM\)') { $monitor = $candidate; break }
            } catch { Write-CleanLog "capabilities unavailable: $($_.Exception.Message)" }
            # Preserve the original fallback for displays that omit their model.
            try {
                $vcp = Invoke-NativeCommand $DdcPath "getvcp $candidate 0xfd"
                if ($vcp -match '^VCP 0xfd \d+') { $monitor = $candidate; break }
            } catch { Write-CleanLog "VCP unavailable: $($_.Exception.Message)" }
        }
        if ($null -eq $monitor) { throw 'Monitor PG32UCDM not found.' }
        $vcp = Invoke-NativeCommand $DdcPath "getvcp $monitor 0xfd"
        if ($vcp -notmatch '^VCP 0xfd (\d+)\s*$') { throw "Invalid VCP response: $vcp" }
        $currentValue = [uint16]$Matches[1]
        $proposedValue = [uint16]($currentValue + 16)
        Write-CleanLog "start originalTimeout=${originalTimeout}s scheme=$scheme monitor=$monitor vcpFd=$currentValue proposed=$proposedValue"

        try {
            Set-DisplayTimeout $scheme 600
            if ((Get-DisplayTimeout $scheme) -ne 600) { throw 'Temporary timeout verification failed.' }
            $null = Invoke-NativeCommand $DdcPath "setvcp $monitor 0xfd $proposedValue"
            Write-CleanLog 'cleanCommand exitCode=0 waiting=360s completion=unverified'
            Start-Sleep -Seconds 361
        } finally {
            Set-DisplayTimeout $scheme $originalTimeout
            if ((Get-DisplayTimeout $scheme) -ne $originalTimeout) { throw 'Restored timeout verification failed.' }
            Write-CleanLog "Original Windows display timeout restored to $originalTimeout seconds. scheme=$scheme verified=true"
        }
        return 0
    } catch {
        Write-CleanLog "error $($_.Exception.Message)"
        return 1
    } finally {
        if ($ownsMutex) { $mutex.ReleaseMutex() }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-PixelClean) }
