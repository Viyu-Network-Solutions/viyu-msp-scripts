<#
.SYNOPSIS
    Non-intrusive disk cleanup for Windows endpoints. Safe to run during business hours.
.DESCRIPTION
    Cleans temp files, Windows Update cache, browser caches, Teams cache, CBS logs,
    Dell bloat, Recycle Bin, and runs DISM component cleanup. Reports before/after
    free space with per-category breakdown. Does NOT delete user documents,
    reboot, or disrupt running applications.
.PARAMETER DriveLetter
    Target drive letter (default: C)
.PARAMETER SkipDISM
    Skip DISM /StartComponentCleanup (use on servers where uptime is critical)
.PARAMETER SkipBrowserCache
    Skip browser cache cleanup (use if users are actively browsing)
.PARAMETER ReportOnly
    Only report what would be cleaned, don't delete anything
.PARAMETER IsServer
    Server-safe mode: skips browser/Teams cache, more conservative
.NOTES
    Author: Suleman Manji / Viyu Network Solutions
    Created: 2026-03-20
    Usage via CWA: cwa-run-command with PowerShell
    Safe: No reboot, no user data deletion, no app removal
#>

param(
    [string]$DriveLetter = "C",
    [switch]$SkipDISM,
    [switch]$SkipBrowserCache,
    [switch]$ReportOnly,
    [switch]$IsServer
)

$ErrorActionPreference = "SilentlyContinue"
$drive = "${DriveLetter}:"
$results = @()
$totalFreed = 0

function Get-FreeSpaceGB {
    param([string]$Drive)
    $vol = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='$Drive'"
    return [math]::Round($vol.FreeSpace / 1GB, 2)
}

function Get-FolderSizeMB {
    param([string]$Path)
    if (Test-Path $Path) {
        $size = (Get-ChildItem $Path -Recurse -Force -ErrorAction SilentlyContinue |
                 Measure-Object -Property Length -Sum -ErrorAction SilentlyContinue).Sum
        return [math]::Round($size / 1MB, 2)
    }
    return 0
}

function Remove-SafeFolder {
    param(
        [string]$Path,
        [string]$Category,
        [string]$Description,
        [int]$MinAgeDays = 0
    )

    if (-not (Test-Path $Path)) {
        return
    }

    $sizeBefore = Get-FolderSizeMB $Path

    if ($sizeBefore -lt 1) {
        return
    }

    if (-not $ReportOnly) {
        if ($MinAgeDays -gt 0) {
            $cutoff = (Get-Date).AddDays(-$MinAgeDays)
            Get-ChildItem $Path -Recurse -Force -ErrorAction SilentlyContinue |
                Where-Object { -not $_.PSIsContainer -and $_.LastWriteTime -lt $cutoff } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        } else {
            Get-ChildItem $Path -Recurse -Force -ErrorAction SilentlyContinue |
                Where-Object { -not $_.PSIsContainer } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
        # Clean empty subdirectories
        Get-ChildItem $Path -Directory -Recurse -Force -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Length } -Descending |
            Where-Object { (Get-ChildItem $_.FullName -Force -ErrorAction SilentlyContinue | Measure-Object).Count -eq 0 } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }

    $sizeAfter = Get-FolderSizeMB $Path
    $freed = [math]::Round($sizeBefore - $sizeAfter, 2)

    $script:results += [PSCustomObject]@{
        Category    = $Category
        Description = $Description
        Path        = $Path
        SizeMB      = $sizeBefore
        FreedMB     = if ($ReportOnly) { "($sizeBefore est.)" } else { $freed }
    }

    if (-not $ReportOnly) {
        $script:totalFreed += $freed
    }
}

# ============================================================
# START
# ============================================================

$hostname = $env:COMPUTERNAME
$freeSpaceBefore = Get-FreeSpaceGB $drive
$vol = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='$drive'"
$totalGB = [math]::Round($vol.Size / 1GB, 2)

Write-Output "============================================================"
Write-Output "VIYU DISK CLEANUP$(if ($ReportOnly) {' (REPORT ONLY)'})"
Write-Output "============================================================"
Write-Output "Host:       $hostname"
Write-Output "Drive:      $drive"
Write-Output "Total:      ${totalGB} GB"
Write-Output "Free Before:${freeSpaceBefore} GB"
Write-Output "Mode:       $(if ($IsServer) {'Server (conservative)'} else {'Workstation'})"
Write-Output "Date:       $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Write-Output "============================================================"
Write-Output ""

# --- 1. Windows Temp ---
Remove-SafeFolder -Path "$drive\Windows\Temp" -Category "Windows Temp" -Description "System temp files" -MinAgeDays 1

# --- 2. User Temp (all profiles) ---
# Use -notcontains instead of -notin for PowerShell v3 compatibility (Windows Embedded)
$excludeProfiles = @('Public','Default','Default User','All Users')
$userProfiles = Get-ChildItem "$drive\Users" -Directory -Force -ErrorAction SilentlyContinue |
    Where-Object { $excludeProfiles -notcontains $_.Name }

foreach ($profile in $userProfiles) {
    $userName = $profile.Name

    # User temp
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Temp" `
        -Category "User Temp" -Description "$userName temp files" -MinAgeDays 1

    # Temporary Internet Files
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Windows\INetCache" `
        -Category "IE Cache" -Description "$userName IE/Edge legacy cache" -MinAgeDays 0

    # Windows temp (user-side)
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Windows\Temporary Internet Files" `
        -Category "IE Temp" -Description "$userName temporary internet files" -MinAgeDays 0

    if (-not $IsServer -and -not $SkipBrowserCache) {
        # Chrome cache
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Google\Chrome\User Data\Default\Cache" `
            -Category "Chrome Cache" -Description "$userName Chrome cache" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Google\Chrome\User Data\Default\Code Cache" `
            -Category "Chrome Cache" -Description "$userName Chrome code cache" -MinAgeDays 0

        # Edge cache
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Edge\User Data\Default\Cache" `
            -Category "Edge Cache" -Description "$userName Edge cache" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Edge\User Data\Default\Code Cache" `
            -Category "Edge Cache" -Description "$userName Edge code cache" -MinAgeDays 0

        # Teams cache (classic)
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\Cache" `
            -Category "Teams Cache" -Description "$userName Teams classic cache" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\blob_storage" `
            -Category "Teams Cache" -Description "$userName Teams blob storage" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\databases" `
            -Category "Teams Cache" -Description "$userName Teams databases" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\GPUCache" `
            -Category "Teams Cache" -Description "$userName Teams GPU cache" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\IndexedDB" `
            -Category "Teams Cache" -Description "$userName Teams IndexedDB" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\Local Storage" `
            -Category "Teams Cache" -Description "$userName Teams local storage" -MinAgeDays 0
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Roaming\Microsoft\Teams\tmp" `
            -Category "Teams Cache" -Description "$userName Teams tmp" -MinAgeDays 0

        # Teams new (PWA/Webview2)
        Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache" `
            -Category "Teams Cache" -Description "$userName Teams new cache" -MinAgeDays 0
    }

    # Crash dumps (always safe)
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\CrashDumps" `
        -Category "Crash Dumps" -Description "$userName crash dumps" -MinAgeDays 0

    # Windows Error Reporting
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Windows\WER" `
        -Category "Error Reports" -Description "$userName error reports" -MinAgeDays 7

    # Thumbnail cache
    Remove-SafeFolder -Path "$($profile.FullName)\AppData\Local\Microsoft\Windows\Explorer" `
        -Category "Thumbnails" -Description "$userName thumbnail cache" -MinAgeDays 0
}

# --- 3. Windows Update Cache ---
# Stop WU service temporarily to clear download cache
if (-not $ReportOnly) {
    Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
Remove-SafeFolder -Path "$drive\Windows\SoftwareDistribution\Download" `
    -Category "WU Cache" -Description "Windows Update download cache" -MinAgeDays 0
if (-not $ReportOnly) {
    Start-Service -Name wuauserv -ErrorAction SilentlyContinue
}

# --- 4. CBS Logs ---
Remove-SafeFolder -Path "$drive\Windows\Logs\CBS" `
    -Category "CBS Logs" -Description "Component Based Servicing logs" -MinAgeDays 7

# --- 5. Windows Error Reporting (system) ---
Remove-SafeFolder -Path "$drive\ProgramData\Microsoft\Windows\WER" `
    -Category "Error Reports" -Description "System error reports" -MinAgeDays 7

# --- 6. Windows Prefetch ---
Remove-SafeFolder -Path "$drive\Windows\Prefetch" `
    -Category "Prefetch" -Description "Prefetch cache (rebuilds automatically)" -MinAgeDays 0

# --- 7. Delivery Optimization Cache ---
Remove-SafeFolder -Path "$drive\Windows\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache" `
    -Category "DO Cache" -Description "Delivery Optimization cache" -MinAgeDays 0

# --- 8. Dell bloat (ProgramData\Dell) ---
$dellPaths = @(
    "$drive\ProgramData\Dell\UpdateService\Downloads",
    "$drive\ProgramData\Dell\drivers",
    "$drive\ProgramData\Dell\Dell SupportAssist\Logs",
    "$drive\ProgramData\Dell\SARemediation"
)
foreach ($dellPath in $dellPaths) {
    if (Test-Path $dellPath) {
        Remove-SafeFolder -Path $dellPath `
            -Category "Dell Bloat" -Description "Dell cached drivers/logs" -MinAgeDays 0
    }
}

# --- 9. HP bloat ---
$hpPaths = @(
    "$drive\ProgramData\HP\HP Support Framework\Telemetry",
    "$drive\ProgramData\HP\HP Support Framework\Repository"
)
foreach ($hpPath in $hpPaths) {
    if (Test-Path $hpPath) {
        Remove-SafeFolder -Path $hpPath `
            -Category "HP Bloat" -Description "HP cached data" -MinAgeDays 0
    }
}

# --- 10. Recycle Bin ---
if (-not $ReportOnly) {
    $rbSizeBefore = Get-FolderSizeMB "$drive\`$Recycle.Bin"
    if ($rbSizeBefore -gt 1) {
        # Clear-RecycleBin requires PS v5+; fall back to COM for PS v3 (Windows Embedded)
        if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
            Clear-RecycleBin -DriveLetter $DriveLetter -Force -ErrorAction SilentlyContinue
        } else {
            $shell = New-Object -ComObject Shell.Application
            $shell.NameSpace(0xA).Items() | ForEach-Object { Remove-Item $_.Path -Recurse -Force -ErrorAction SilentlyContinue }
        }
        $rbSizeAfter = Get-FolderSizeMB "$drive\`$Recycle.Bin"
        $rbFreed = [math]::Round($rbSizeBefore - $rbSizeAfter, 2)
        $results += [PSCustomObject]@{
            Category    = "Recycle Bin"
            Description = "Emptied recycle bin"
            Path        = "$drive\`$Recycle.Bin"
            SizeMB      = $rbSizeBefore
            FreedMB     = $rbFreed
        }
        $totalFreed += $rbFreed
    }
} else {
    $rbSize = Get-FolderSizeMB "$drive\`$Recycle.Bin"
    if ($rbSize -gt 1) {
        $results += [PSCustomObject]@{
            Category    = "Recycle Bin"
            Description = "Recycle bin contents"
            Path        = "$drive\`$Recycle.Bin"
            SizeMB      = $rbSize
            FreedMB     = "($rbSize est.)"
        }
    }
}

# --- 11. Windows.old ---
if (Test-Path "$drive\Windows.old") {
    $oldSize = Get-FolderSizeMB "$drive\Windows.old"
    if ($oldSize -gt 100) {
        if (-not $ReportOnly) {
            # Use Disk Cleanup utility for Windows.old (safest method)
            $null = cleanmgr /d $DriveLetter /VERYLOWDISK 2>&1
        }
        $results += [PSCustomObject]@{
            Category    = "Windows.old"
            Description = "Previous Windows installation"
            Path        = "$drive\Windows.old"
            SizeMB      = $oldSize
            FreedMB     = if ($ReportOnly) { "($oldSize est.)" } else { "cleanmgr triggered" }
        }
    }
}

# --- 12. DISM Component Cleanup ---
if (-not $SkipDISM -and -not $ReportOnly) {
    Write-Output "Running DISM component cleanup (this may take several minutes)..."
    $dismResult = & DISM /Online /Cleanup-Image /StartComponentCleanup 2>&1
    $dismSuccess = $LASTEXITCODE -eq 0
    $results += [PSCustomObject]@{
        Category    = "DISM Cleanup"
        Description = "WinSxS component store cleanup"
        Path        = "$drive\Windows\WinSxS"
        SizeMB      = "N/A"
        FreedMB     = if ($dismSuccess) { "Success" } else { "Failed (exit $LASTEXITCODE)" }
    }
}

# ============================================================
# RESULTS
# ============================================================

$freeSpaceAfter = Get-FreeSpaceGB $drive
$totalFreedGB = [math]::Round($totalFreed / 1024, 2)
$netGained = [math]::Round($freeSpaceAfter - $freeSpaceBefore, 2)

Write-Output ""
Write-Output "============================================================"
Write-Output "CLEANUP RESULTS"
Write-Output "============================================================"
Write-Output ""

# Category summary
$categorySummary = $results | Group-Object Category | ForEach-Object {
    $catFreed = ($_.Group | Where-Object { $_.FreedMB -match '^\d' } |
                 Measure-Object -Property FreedMB -Sum).Sum
    [PSCustomObject]@{
        Category = $_.Name
        Items    = $_.Count
        FreedMB  = [math]::Round($catFreed, 2)
    }
} | Sort-Object FreedMB -Descending

$categorySummary | Format-Table -AutoSize

Write-Output ""
Write-Output "------------------------------------------------------------"
Write-Output "SUMMARY"
Write-Output "------------------------------------------------------------"
Write-Output "Free Before: ${freeSpaceBefore} GB"
Write-Output "Free After:  ${freeSpaceAfter} GB"
Write-Output "Net Gained:  ${netGained} GB"
Write-Output "Items Cleaned: $($results.Count)"
Write-Output "------------------------------------------------------------"

if ($freeSpaceAfter -lt 10) {
    Write-Output ""
    Write-Output "WARNING: Free space is still below 10 GB after cleanup."
    Write-Output "This machine likely needs a drive upgrade or user data review."
}

if ($freeSpaceAfter -lt 5) {
    Write-Output "CRITICAL: Free space is still below 5 GB. OS instability risk."
}

Write-Output ""
Write-Output "Cleanup completed at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
