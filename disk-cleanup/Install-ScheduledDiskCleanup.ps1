<#
.SYNOPSIS
    Installs a recurring disk cleanup scheduled task with Application Event Log reporting.
.DESCRIPTION
    Creates a Windows Scheduled Task that runs a non-intrusive disk cleanup weekly,
    logging results to the Application Event Log under the "viyu.support" source.
    Designed for endpoints with chronic disk space issues that need regular maintenance.

    The task runs as SYSTEM, triggers weekly (default Saturday 2AM), and logs:
    - Event ID 1000: Cleanup completed successfully (before/after/freed)
    - Event ID 1001: Cleanup completed with warnings (still below threshold)
    - Event ID 2000: Cleanup failed

    Safe to deploy via CW Automate cwa-run-command. Idempotent — re-running
    updates the existing task rather than creating duplicates.
.PARAMETER TaskName
    Name of the scheduled task (default: "Viyu - Disk Cleanup")
.PARAMETER DayOfWeek
    Day to run (default: Saturday)
.PARAMETER TimeOfDay
    Time to run in HH:mm format (default: "02:00")
.PARAMETER FrequencyWeeks
    Run every N weeks (default: 1)
.PARAMETER WarningThresholdGB
    Free space threshold for warning event (default: 10)
.PARAMETER SkipBrowserCache
    Skip browser cache cleanup (for kiosk/shared machines where users are always active)
.PARAMETER Uninstall
    Remove the scheduled task and event source
.NOTES
    Author: Suleman Manji / Viyu Network Solutions
    Created: 2026-03-20
    Event Source: viyu.support
    Event Log: Application
    Requires: Administrator privileges (runs as SYSTEM)
    CWA Usage: cwa-run-command with this script content
#>

param(
    [string]$TaskName = "Viyu - Disk Cleanup",
    [string]$DayOfWeek = "Saturday",
    [string]$TimeOfDay = "02:00",
    [int]$FrequencyWeeks = 1,
    [int]$WarningThresholdGB = 10,
    [switch]$SkipBrowserCache,
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$EventSource = "viyu.support"
$EventLog = "Application"

# ============================================================
# REGISTER EVENT SOURCE
# ============================================================

try {
    if (-not [System.Diagnostics.EventLog]::SourceExists($EventSource)) {
        [System.Diagnostics.EventLog]::CreateEventSource($EventSource, $EventLog)
        Write-Output "Created event source '$EventSource' in $EventLog log."
    }
} catch {
    Write-Warning "Could not create event source (may need elevation): $_"
}

# ============================================================
# UNINSTALL
# ============================================================

if ($Uninstall) {
    # Use schtasks.exe for cross-version compatibility (PS 2.0+)
    $null = schtasks.exe /Query /TN $TaskName 2>&1
    if ($LASTEXITCODE -eq 0) {
        schtasks.exe /Delete /TN $TaskName /F | Out-Null
        Write-Output "Removed scheduled task '$TaskName'."
    } else {
        Write-Output "Task '$TaskName' not found - nothing to remove."
    }
    # Also clean up the script files
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    if (-not $scriptDir) { $scriptDir = "C:\LTSvc\Scripts" }
    $cleanupFile = Join-Path $scriptDir "Viyu-DiskCleanup.ps1"
    if (Test-Path $cleanupFile) { Remove-Item $cleanupFile -Force -ErrorAction SilentlyContinue }
    Write-EventLog -LogName $EventLog -Source $EventSource -EventId 1000 -EntryType Information `
        -Message "Viyu Disk Cleanup scheduled task removed from $env:COMPUTERNAME by administrator."
    return
}

# ============================================================
# BUILD THE CLEANUP SCRIPT BLOCK (embedded in the task)
# ============================================================

$browserCacheFlag = if ($SkipBrowserCache) { '$true' } else { '$false' }

$cleanupScript = @"
`$ErrorActionPreference = 'SilentlyContinue'
`$EventSource = 'viyu.support'
`$EventLog = 'Application'
`$drive = 'C:'
`$warningGB = $WarningThresholdGB
`$skipBrowser = $browserCacheFlag
`$hostname = `$env:COMPUTERNAME

try {
    # Ensure event source exists
    if (-not [System.Diagnostics.EventLog]::SourceExists(`$EventSource)) {
        [System.Diagnostics.EventLog]::CreateEventSource(`$EventSource, `$EventLog)
    }

    `$vol = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='`$drive'"
    `$totalGB = [math]::Round(`$vol.Size / 1GB, 2)
    `$before = [math]::Round(`$vol.FreeSpace / 1GB, 2)
    `$cleaned = @()

    # Stop WU service for cache cleanup
    Stop-Service wuauserv -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # Windows system temp and caches
    `$systemPaths = @(
        "`$drive\Windows\Temp",
        "`$drive\Windows\SoftwareDistribution\Download",
        "`$drive\Windows\Logs\CBS",
        "`$drive\Windows\Prefetch",
        "`$drive\ProgramData\Microsoft\Windows\WER",
        "`$drive\ProgramData\Dell\UpdateService\Downloads",
        "`$drive\ProgramData\Dell\drivers",
        "`$drive\ProgramData\Dell\Dell SupportAssist\Logs",
        "`$drive\ProgramData\Dell\SARemediation",
        "`$drive\ProgramData\HP\HP Support Framework\Telemetry",
        "`$drive\ProgramData\HP\HP Support Framework\Repository"
    )

    foreach (`$p in `$systemPaths) {
        if (Test-Path `$p) {
            `$sizeBefore = (Get-ChildItem `$p -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            Get-ChildItem `$p -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not `$_.PSIsContainer } | Remove-Item -Force -ErrorAction SilentlyContinue
            `$sizeAfter = (Get-ChildItem `$p -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            `$freedMB = [math]::Round((`$sizeBefore - `$sizeAfter) / 1MB, 2)
            if (`$freedMB -gt 0) { `$cleaned += "`$p : `${freedMB}MB" }
        }
    }

    # User profile cleanup
    `$excludeProfiles = @('Public','Default','Default User','All Users')
    `$profiles = Get-ChildItem "`$drive\Users" -Directory -Force -ErrorAction SilentlyContinue | Where-Object { `$excludeProfiles -notcontains `$_.Name }

    foreach (`$prof in `$profiles) {
        `$pp = `$prof.FullName
        `$userPaths = @(
            "`$pp\AppData\Local\Temp",
            "`$pp\AppData\Local\Microsoft\Windows\INetCache",
            "`$pp\AppData\Local\CrashDumps",
            "`$pp\AppData\Local\Microsoft\Windows\WER"
        )

        if (-not `$skipBrowser) {
            `$userPaths += @(
                "`$pp\AppData\Local\Google\Chrome\User Data\Default\Cache",
                "`$pp\AppData\Local\Google\Chrome\User Data\Default\Code Cache",
                "`$pp\AppData\Local\Microsoft\Edge\User Data\Default\Cache",
                "`$pp\AppData\Local\Microsoft\Edge\User Data\Default\Code Cache",
                "`$pp\AppData\Roaming\Microsoft\Teams\Cache",
                "`$pp\AppData\Roaming\Microsoft\Teams\blob_storage",
                "`$pp\AppData\Roaming\Microsoft\Teams\databases",
                "`$pp\AppData\Roaming\Microsoft\Teams\GPUCache",
                "`$pp\AppData\Roaming\Microsoft\Teams\IndexedDB",
                "`$pp\AppData\Roaming\Microsoft\Teams\Local Storage",
                "`$pp\AppData\Roaming\Microsoft\Teams\tmp",
                "`$pp\AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache"
            )
        }

        foreach (`$up in `$userPaths) {
            if (Test-Path `$up) {
                Get-ChildItem `$up -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not `$_.PSIsContainer } | Remove-Item -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # Restart WU
    Start-Service wuauserv -ErrorAction SilentlyContinue

    # Recycle Bin
    if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
        Clear-RecycleBin -DriveLetter C -Force -ErrorAction SilentlyContinue
    } else {
        `$shell = New-Object -ComObject Shell.Application
        `$shell.NameSpace(0xA).Items() | ForEach-Object { Remove-Item `$_.Path -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # Calculate results
    `$vol2 = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='`$drive'"
    `$after = [math]::Round(`$vol2.FreeSpace / 1GB, 2)
    `$freed = [math]::Round(`$after - `$before, 2)

    `$msg = "Viyu Disk Cleanup completed on `$hostname`r`n"
    `$msg += "Drive: `$drive (`${totalGB}GB total)`r`n"
    `$msg += "Free Before: `${before}GB`r`n"
    `$msg += "Free After:  `${after}GB`r`n"
    `$msg += "Freed:       `${freed}GB`r`n"
    if (`$cleaned.Count -gt 0) {
        `$msg += "`r`nCategories cleaned:`r`n"
        `$msg += (`$cleaned -join "`r`n")
    }

    if (`$after -lt `$warningGB) {
        `$msg += "`r`n`r`nWARNING: Free space is still below `${warningGB}GB after cleanup. This machine may need a drive upgrade or user data review."
        Write-EventLog -LogName `$EventLog -Source `$EventSource -EventId 1001 -EntryType Warning -Message `$msg
    } else {
        Write-EventLog -LogName `$EventLog -Source `$EventSource -EventId 1000 -EntryType Information -Message `$msg
    }

} catch {
    `$errMsg = "Viyu Disk Cleanup FAILED on `$hostname`r`nError: `$(`$_.Exception.Message)`r`nStack: `$(`$_.ScriptStackTrace)"
    Write-EventLog -LogName `$EventLog -Source `$EventSource -EventId 2000 -EntryType Error -Message `$errMsg
}
"@

# ============================================================
# WRITE CLEANUP SCRIPT TO DISK
# ============================================================

# Save the cleanup script alongside the installer for the task to execute
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $scriptDir) { $scriptDir = "C:\LTSvc\Scripts" }
$cleanupScriptPath = Join-Path $scriptDir "Viyu-DiskCleanup.ps1"
Set-Content -Path $cleanupScriptPath -Value $cleanupScript -Force
Write-Output "Cleanup script written to: $cleanupScriptPath"

# ============================================================
# CREATE/UPDATE SCHEDULED TASK
# ============================================================

# Detect PowerShell version — PS 2.0/3.0 (Windows Embedded, Server 2008R2)
# lacks the ScheduledTasks module. Fall back to schtasks.exe.
$useModernCmdlets = $null -ne (Get-Command New-ScheduledTaskAction -ErrorAction SilentlyContinue)

# Remove existing task if present (idempotent) — schtasks.exe works on all versions
$null = schtasks.exe /Query /TN $TaskName 2>&1
if ($LASTEXITCODE -eq 0) {
    schtasks.exe /Delete /TN $TaskName /F | Out-Null
    Write-Output "Removed existing task '$TaskName' (will recreate)."
}

if ($useModernCmdlets) {
    # --- PS 5+ path: use ScheduledTasks module ---
    $taskArgument = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$cleanupScriptPath`""

    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $taskArgument
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $DayOfWeek -At $TimeOfDay -WeeksInterval $FrequencyWeeks

    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -RunOnlyIfNetworkAvailable:$false `
        -ExecutionTimeLimit (New-TimeSpan -Hours 1) `
        -RestartCount 2 `
        -RestartInterval (New-TimeSpan -Minutes 5)

    $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Principal $principal `
        -Description "Viyu Network Solutions automated disk cleanup. Runs weekly, logs to Application event log under viyu.support source. Event 1000=success, 1001=warning (low space), 2000=error." |
        Out-Null
} else {
    # --- PS 2.0/3.0 path: use schtasks.exe (Windows Embedded, legacy OS) ---
    # Map day name to schtasks abbreviation
    $dayMap = @{ 'Sunday'='SUN'; 'Monday'='MON'; 'Tuesday'='TUE'; 'Wednesday'='WED'; 'Thursday'='THU'; 'Friday'='FRI'; 'Saturday'='SAT' }
    $schtaskDay = $dayMap[$DayOfWeek]
    if (-not $schtaskDay) { $schtaskDay = $DayOfWeek.Substring(0,3).ToUpper() }

    $taskCommand = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$cleanupScriptPath`""

    schtasks.exe /Create /TN $TaskName /TR $taskCommand /SC WEEKLY /D $schtaskDay /ST $TimeOfDay /RU SYSTEM /RL HIGHEST /F | Out-Null

    if ($LASTEXITCODE -ne 0) {
        Write-Error "Failed to create scheduled task via schtasks.exe (exit code $LASTEXITCODE)"
        return
    }
}

Write-Output ""
Write-Output "============================================================"
Write-Output "VIYU SCHEDULED DISK CLEANUP INSTALLED"
Write-Output "============================================================"
Write-Output "Host:        $env:COMPUTERNAME"
Write-Output "Task:        $TaskName"
Write-Output "Schedule:    Every $FrequencyWeeks week(s) on $DayOfWeek at $TimeOfDay"
Write-Output "Runs As:     SYSTEM"
Write-Output "Event Source:$EventSource"
Write-Output "Event Log:   $EventLog"
Write-Output "Event IDs:   1000 (success), 1001 (warning), 2000 (error)"
Write-Output "Threshold:   ${WarningThresholdGB}GB (warns if still below after cleanup)"
Write-Output "Browser:     $(if ($SkipBrowserCache) {'Skipped'} else {'Included'})"
Write-Output "============================================================"
Write-Output ""
Write-Output "Script Path: $cleanupScriptPath"
Write-Output "PS Version:  $($PSVersionTable.PSVersion.Major) ($(if ($useModernCmdlets) {'ScheduledTasks module'} else {'schtasks.exe fallback'}))"
Write-Output "To uninstall: Install-ScheduledDiskCleanup.ps1 -Uninstall"
Write-Output "To verify:    schtasks.exe /Query /TN '$TaskName'"
Write-Output "To check logs: Get-EventLog -LogName Application -Source viyu.support -Newest 5"

# Log installation event
Write-EventLog -LogName $EventLog -Source $EventSource -EventId 1000 -EntryType Information `
    -Message "Viyu Disk Cleanup scheduled task installed on $env:COMPUTERNAME. Schedule: $DayOfWeek at $TimeOfDay (every $FrequencyWeeks week(s)). Warning threshold: ${WarningThresholdGB}GB."
