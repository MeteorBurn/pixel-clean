$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $ScriptDir 'PixelCleanConfig.json'
$StatePath = Join-Path $ScriptDir 'PixelCleanState.json'
$LogPath = Join-Path $ScriptDir 'PixelCleanController.log'
$ControllerMutexName = 'Local\PixelClean.Controller'

function Write-ControllerLog {
    param([string]$Message)
    Add-Content -LiteralPath $LogPath -Value ("{0} - {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
}

function Get-IdleSeconds {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

public static class UserIdleTime {
    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    [DllImport("kernel32.dll")]
    public static extern uint GetTickCount();
}
'@

    $lastInput = New-Object UserIdleTime+LASTINPUTINFO
    $lastInput.cbSize = [Runtime.InteropServices.Marshal]::SizeOf($lastInput)

    if (-not [UserIdleTime]::GetLastInputInfo([ref]$lastInput)) {
        throw 'GetLastInputInfo failed.'
    }

    $idleMilliseconds = [UserIdleTime]::GetTickCount() - $lastInput.dwTime
    return [int][Math]::Max(0, [Math]::Floor($idleMilliseconds / 1000))
}

function Read-State {
    if (Test-Path -LiteralPath $StatePath) {
        return Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
    }

    return [pscustomobject]@{
        lastCheckTime = $null
        accumulatedActiveSeconds = 0
        lastCleanTime = $null
    }
}

function Save-State {
    param([pscustomobject]$State)
    $temporaryPath = $StatePath + '.tmp'
    try {
        [IO.File]::WriteAllText($temporaryPath, ($State | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $StatePath) {
            [IO.File]::Replace($temporaryPath, $StatePath, [NullString]::Value)
        } else {
            [IO.File]::Move($temporaryPath, $StatePath)
        }
    } finally {
        if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath }
    }
}

function Read-Config {
    $defaultConfig = [pscustomobject]@{
        idleThresholdMinutes = 20
        requiredActiveHours = 4
        maxCountableIntervalMinutes = 20
    }

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        $defaultConfig | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
        return $defaultConfig
    }

    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    foreach ($property in $defaultConfig.PSObject.Properties.Name) {
        if (-not ($config.PSObject.Properties.Name -contains $property)) {
            $config | Add-Member -NotePropertyName $property -NotePropertyValue $defaultConfig.$property
        }
    }

    return $config
}

function Invoke-Controller {
    $mutex = $null
    $ownsMutex = $false
    try {
        $mutex = New-Object Threading.Mutex($false, $ControllerMutexName)
        try { $ownsMutex = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) {
            Write-ControllerLog 'skip reason=already-running'
            return 0
        }
        $result = 0
        $config = Read-Config
        $now = Get-Date
        $state = Read-State
        $idleSeconds = Get-IdleSeconds
        $idleThresholdMinutes = [int]$config.idleThresholdMinutes
        $requiredActiveHours = [double]$config.requiredActiveHours
        $maxCountableIntervalMinutes = [int]$config.maxCountableIntervalMinutes
        $idleThresholdSeconds = $idleThresholdMinutes * 60
        $requiredActiveSeconds = [int][Math]::Round($requiredActiveHours * 3600)
        $maxCountableIntervalSeconds = $maxCountableIntervalMinutes * 60

        $elapsedSeconds = 0
        if ($state.lastCheckTime) {
            $lastCheck = [datetime]$state.lastCheckTime
            $elapsedSeconds = [int][Math]::Max(0, ($now - $lastCheck).TotalSeconds)
        }

        $activeAddedSeconds = 0
        if ($elapsedSeconds -gt 0 -and $elapsedSeconds -le $maxCountableIntervalSeconds -and $idleSeconds -lt $elapsedSeconds) {
            $activeAddedSeconds = $elapsedSeconds - $idleSeconds
            $state.accumulatedActiveSeconds = [int]$state.accumulatedActiveSeconds + [int]$activeAddedSeconds
        }

        $state.lastCheckTime = $now.ToString('o')
        $cleanDue = [int]$state.accumulatedActiveSeconds -ge $requiredActiveSeconds
        $canRun = $cleanDue -and $idleSeconds -ge $idleThresholdSeconds

        if ($canRun) {
            $exitCode = Invoke-PixelClean
            $result = $exitCode
            if ($exitCode -eq 0) {
                $state.accumulatedActiveSeconds = 0
                $state.lastCleanTime = $now.ToString('o')
                Write-ControllerLog ("run activeReached={0}s idle={1}m exitCode={2}" -f $requiredActiveSeconds, ([Math]::Round($idleSeconds / 60, 1)), $exitCode)
            } else {
                Write-ControllerLog ("run-failed active={0}/{1}s idle={2}m exitCode={3}" -f ([int]$state.accumulatedActiveSeconds), $requiredActiveSeconds, ([Math]::Round($idleSeconds / 60, 1)), $exitCode)
            }
        } else {
            $reason = if (-not $cleanDue) { 'need-more-active-time' } else { 'waiting-for-idle' }
            Write-ControllerLog ("skip reason={0} active={1}/{2}s idle={3}/{4}m added={5}s" -f $reason, ([int]$state.accumulatedActiveSeconds), $requiredActiveSeconds, ([Math]::Round($idleSeconds / 60, 1)), $idleThresholdMinutes, $activeAddedSeconds)
        }

        Save-State $state
        return $result
    } catch {
        Write-ControllerLog "error $($_.Exception.Message)"
        return 1
    } finally {
        if ($ownsMutex) { $mutex.ReleaseMutex() }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        . (Join-Path $ScriptDir 'PixelClean.ps1')
        exit (Invoke-Controller)
    } catch {
        Write-ControllerLog "error $($_.Exception.Message)"
        exit 1
    }
}
