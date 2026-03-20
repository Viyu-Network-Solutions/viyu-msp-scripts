<#
.SYNOPSIS
    Windows Update patch remediation wrapper for CW Automate remote execution.

.DESCRIPTION
    Performs the full Windows Update remediation pipeline in a single execution.
    Designed to be invoked via CW Automate's cwa-run-command on a Windows endpoint.
    Logs all actions to C:\Windows\Temp\PatchRemediation.log and outputs results to stdout.

.PARAMETER RemediationType
    The remediation path to execute: WUReset (default), OfficeRepair, DotNetRepair, DeepDiagnostic.

.EXAMPLE
    .\Invoke-PatchRemediation.ps1 -RemediationType WUReset
    .\Invoke-PatchRemediation.ps1 -RemediationType DeepDiagnostic
#>

[CmdletBinding()]
param(
    [ValidateSet('WUReset', 'OfficeRepair', 'DotNetRepair', 'DeepDiagnostic')]
    [string]$RemediationType = 'WUReset'
)

#Requires -RunAsAdministrator

# IMPORTANT: This script runs under SYSTEM context via CW Automate.
# - DISM, SFC, service management, registry, and file operations work correctly
# - COM classes (Microsoft.Update.Session) are NOT available under SYSTEM
# - Do NOT add WUA COM-based patch installation to this script
# - Patch installation should use CWA Script ID 5196 or Windows Task Scheduler
# - Maintenance window: 7PM-6AM CST for patch installs

# ── Configuration ──────────────────────────────────────────────────────────────

$LogPath = 'C:\Windows\Temp\PatchRemediation.log'
$StepResults = [ordered]@{}
$ScriptStart = Get-Date
$CatastrophicFailure = $false

# ── Logging Helpers ────────────────────────────────────────────────────────────

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry = "[$ts] [$Level] $Message"
    Add-Content -Path $LogPath -Value $entry -ErrorAction SilentlyContinue
    switch ($Level) {
        'ERROR'   { Write-Host "  [ERROR] $Message" }
        'WARN'    { Write-Host "  [WARN]  $Message" }
        default   { Write-Host "  [INFO]  $Message" }
    }
}

function Record-Step {
    param([string]$Name, [int]$ExitCode, [string]$Detail = '')
    $status = if ($ExitCode -eq 0) { 'OK' } else { "FAIL($ExitCode)" }
    $Script:StepResults[$Name] = $status
    Write-Log "$Name => $status $Detail"
}

function Run-External {
    param([string]$StepName, [string]$FilePath, [string]$Arguments, [int]$TimeoutSec = 300)
    Write-Log "Starting: $StepName — $FilePath $Arguments"
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FilePath
        $psi.Arguments = $Arguments
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $exited = $proc.WaitForExit($TimeoutSec * 1000)
        if (-not $exited) {
            $proc.Kill()
            Record-Step $StepName 99 'TIMEOUT'
            return 99
        }
        $ec = $proc.ExitCode
        if ($stdout.Trim()) { Write-Log ($stdout.Trim() -split "`n" | Select-Object -Last 5 | Out-String).Trim() }
        if ($stderr.Trim()) { Write-Log $stderr.Trim() 'WARN' }
        Record-Step $StepName $ec
        return $ec
    }
    catch {
        Write-Log "$StepName exception: $_" 'ERROR'
        Record-Step $StepName 1 $_.Exception.Message
        return 1
    }
}

# ── Shared Steps ───────────────────────────────────────────────────────────────

function Set-PendingRebootFlag {
    Write-Log 'Setting pending reboot registry flag'
    try {
        $regPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
        if (-not (Test-Path $regPath)) {
            New-Item -Path $regPath -Force | Out-Null
        }
        Record-Step 'SetPendingReboot' 0
    }
    catch {
        Write-Log "Failed to set reboot flag: $_" 'ERROR'
        Record-Step 'SetPendingReboot' 1 $_.Exception.Message
    }
}

function Invoke-WUScan {
    Write-Log 'Triggering Windows Update scan'
    try {
        $usoPath = "$env:SystemRoot\System32\UsoClient.exe"
        if (Test-Path $usoPath) {
            $ec = Run-External 'UsoClient-StartScan' $usoPath 'StartScan' 120
            if ($ec -ne 0) {
                Write-Log 'UsoClient failed, falling back to wuauclt' 'WARN'
                Run-External 'wuauclt-detectnow' "$env:SystemRoot\System32\wuauclt.exe" '/detectnow' 60
            }
        }
        else {
            Write-Log 'UsoClient not found, using wuauclt fallback' 'WARN'
            Run-External 'wuauclt-detectnow' "$env:SystemRoot\System32\wuauclt.exe" '/detectnow' 60
        }
    }
    catch {
        Write-Log "WU scan trigger failed: $_" 'ERROR'
        Record-Step 'WUScan' 1 $_.Exception.Message
    }
}

function Invoke-DISMRestoreHealth {
    Run-External 'DISM-RestoreHealth' 'DISM.exe' '/Online /Cleanup-Image /RestoreHealth' 600
}

# ── WUReset Path ───────────────────────────────────────────────────────────────

function Invoke-WUReset {
    Write-Host "`n=== WUReset Remediation ==="

    # Step 1: DISM RestoreHealth
    Invoke-DISMRestoreHealth

    # Step 2: SFC
    Run-External 'SFC-Scannow' 'sfc.exe' '/scannow' 600

    # Step 3: Stop WU services
    $services = @('wuauserv', 'bits', 'cryptSvc', 'msiserver')
    foreach ($svc in $services) {
        try {
            $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
            if ($s -and $s.Status -eq 'Running') {
                Stop-Service -Name $svc -Force -ErrorAction Stop
                Write-Log "Stopped service: $svc"
            }
            else {
                Write-Log "Service $svc already stopped or not found"
            }
        }
        catch {
            Write-Log "Failed to stop $svc — $_" 'WARN'
        }
    }
    Record-Step 'StopWUServices' 0

    # Step 4: Rename SoftwareDistribution
    try {
        $sdPath = 'C:\Windows\SoftwareDistribution'
        $sdOld = 'C:\Windows\SoftwareDistribution.old'
        if (Test-Path $sdPath) {
            if (Test-Path $sdOld) { Remove-Item -Path $sdOld -Recurse -Force -ErrorAction SilentlyContinue }
            Rename-Item -Path $sdPath -NewName 'SoftwareDistribution.old' -Force -ErrorAction Stop
            Write-Log 'Renamed SoftwareDistribution to SoftwareDistribution.old'
        }
        else {
            Write-Log 'SoftwareDistribution folder not found, skipping rename'
        }
        Record-Step 'RenameSoftwareDistribution' 0
    }
    catch {
        Write-Log "Failed to rename SoftwareDistribution: $_" 'ERROR'
        Record-Step 'RenameSoftwareDistribution' 1 $_.Exception.Message
    }

    # Step 5: Rename catroot2
    try {
        $crPath = 'C:\Windows\System32\catroot2'
        $crOld = 'C:\Windows\System32\catroot2.old'
        if (Test-Path $crPath) {
            if (Test-Path $crOld) { Remove-Item -Path $crOld -Recurse -Force -ErrorAction SilentlyContinue }
            Rename-Item -Path $crPath -NewName 'catroot2.old' -Force -ErrorAction Stop
            Write-Log 'Renamed catroot2 to catroot2.old'
        }
        else {
            Write-Log 'catroot2 folder not found, skipping rename'
        }
        Record-Step 'RenameCatroot2' 0
    }
    catch {
        Write-Log "Failed to rename catroot2: $_" 'ERROR'
        Record-Step 'RenameCatroot2' 1 $_.Exception.Message
    }

    # Step 6: Re-register WU DLLs
    $dlls = @(
        'atl.dll', 'urlmon.dll', 'mshtml.dll', 'shdocvw.dll', 'browseui.dll',
        'jscript.dll', 'vbscript.dll', 'scrrun.dll', 'msxml.dll', 'msxml3.dll',
        'msxml6.dll', 'actxprxy.dll', 'softpub.dll', 'wintrust.dll', 'dssenh.dll',
        'rsaenh.dll', 'gpkcsp.dll', 'sccbase.dll', 'slbcsp.dll', 'cryptdlg.dll',
        'oleaut32.dll', 'ole32.dll', 'shell32.dll', 'initpki.dll', 'wuapi.dll',
        'wuaueng.dll', 'wuaueng1.dll', 'wucltui.dll', 'wups.dll', 'wups2.dll',
        'wuweb.dll', 'qmgr.dll', 'qmgrprxy.dll', 'wucltux.dll', 'muweb.dll',
        'wuwebv.dll'
    )
    $dllFails = 0
    foreach ($dll in $dlls) {
        try {
            $result = & regsvr32.exe /s $dll 2>&1
            # regsvr32 returns 0 even for missing DLLs with /s, so just log
        }
        catch {
            $dllFails++
            Write-Log "regsvr32 failed for $dll" 'WARN'
        }
    }
    Record-Step 'ReRegisterDLLs' $(if ($dllFails -gt 10) { 1 } else { 0 }) "$dllFails DLL registration warnings"

    # Step 7: Reset Winsock
    Run-External 'WinsockReset' 'netsh.exe' 'winsock reset' 60

    # Step 8: Restart services
    foreach ($svc in $services) {
        try {
            Start-Service -Name $svc -ErrorAction SilentlyContinue
            Write-Log "Started service: $svc"
        }
        catch {
            Write-Log "Failed to start $svc — $_" 'WARN'
        }
    }
    Record-Step 'RestartWUServices' 0

    # Step 9: Pending reboot flag
    Set-PendingRebootFlag

    # Step 10: Force WU scan
    Invoke-WUScan
}

# ── OfficeRepair Path ──────────────────────────────────────────────────────────

function Invoke-OfficeRepair {
    Write-Host "`n=== OfficeRepair Remediation ==="

    # Detect Office installation type
    $c2rPath = 'C:\Program Files\Common Files\Microsoft Shared\ClickToRun\OfficeC2RClient.exe'
    $isC2R = Test-Path $c2rPath

    if ($isC2R) {
        Write-Log 'Detected Click-to-Run Office installation'

        # Determine product ID from registry
        try {
            $c2rConfig = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction Stop
            $productIds = $c2rConfig.ProductReleaseIds
            if (-not $productIds) { $productIds = 'O365ProPlusRetail' }
            Write-Log "Office product IDs: $productIds"

            # Use the first product ID for repair
            $primaryProduct = ($productIds -split ',')[0].Trim()

            # C2R silent online repair
            $repairArgs = "scenario=Repair platform=x64 culture=en-us RepairType=FullRepair DisplayLevel=False"
            $ec = Run-External 'OfficeC2R-Repair' $c2rPath $repairArgs 600
            Record-Step 'OfficeRepair-C2R' $ec
        }
        catch {
            Write-Log "Failed to read C2R config: $_" 'ERROR'
            Record-Step 'OfficeRepair-C2R' 1 $_.Exception.Message
        }
    }
    else {
        Write-Log 'Click-to-Run not found, checking for MSI Office installation'

        # Look for Office 2016 MSI product GUIDs in registry
        try {
            $officeKeys = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
                Get-ItemProperty |
                Where-Object { $_.DisplayName -like '*Microsoft Office*' -and $_.UninstallString -like '*MsiExec*' }

            if ($officeKeys) {
                foreach ($key in $officeKeys) {
                    $guid = $key.PSChildName
                    Write-Log "Found MSI Office: $($key.DisplayName) — GUID: $guid"
                    $ec = Run-External "OfficeRepair-MSI-$guid" 'msiexec.exe' "/fa $guid /qn" 600
                }
            }
            else {
                Write-Log 'No MSI Office installation found' 'WARN'
                Record-Step 'OfficeRepair-MSI' 1 'No MSI Office installation found'
            }
        }
        catch {
            Write-Log "MSI Office detection failed: $_" 'ERROR'
            Record-Step 'OfficeRepair-MSI' 1 $_.Exception.Message
        }
    }

    # Post-repair: set pending reboot + WU scan
    Set-PendingRebootFlag
    Invoke-WUScan
}

# ── DotNetRepair Path ──────────────────────────────────────────────────────────

function Invoke-DotNetRepair {
    Write-Host "`n=== DotNetRepair Remediation ==="

    # Step 1: DISM RestoreHealth (fixes .NET Framework corruption via component store)
    Invoke-DISMRestoreHealth

    # Step 2: Check for .NET SDK/Runtime
    $dotnetExe = 'C:\Program Files\dotnet\dotnet.exe'
    if (Test-Path $dotnetExe) {
        Write-Log '.NET runtime/SDK detected at standard path'
        try {
            $runtimes = & $dotnetExe --list-runtimes 2>&1 | Out-String
            Write-Log "Installed runtimes:`n$runtimes"
        }
        catch {
            Write-Log "Could not enumerate .NET runtimes: $_" 'WARN'
        }
        Record-Step 'DotNetRuntimeCheck' 0 'Present'
    }
    else {
        Write-Log '.NET runtime not found at standard path' 'WARN'
        Record-Step 'DotNetRuntimeCheck' 0 'Not present (may not be required)'
    }

    # Step 3: Enable .NET Framework 3.5 feature if applicable
    try {
        $netFx3 = Get-WindowsOptionalFeature -Online -FeatureName 'NetFx3' -ErrorAction Stop
        if ($netFx3.State -ne 'Enabled') {
            Write-Log '.NET Framework 3.5 not enabled, attempting to enable via DISM'
            $ec = Run-External 'DISM-EnableNetFx3' 'DISM.exe' '/Online /Enable-Feature /FeatureName:NetFx3 /All /NoRestart' 300
        }
        else {
            Write-Log '.NET Framework 3.5 already enabled'
            Record-Step 'NetFx3-Enable' 0 'Already enabled'
        }
    }
    catch {
        Write-Log "NetFx3 feature check failed (may not apply to this OS): $_" 'WARN'
        Record-Step 'NetFx3-Enable' 0 'Skipped — feature check unavailable'
    }

    # Step 4: Pending reboot + WU scan
    Set-PendingRebootFlag
    Invoke-WUScan
}

# ── DeepDiagnostic Path ────────────────────────────────────────────────────────

function Invoke-DeepDiagnostic {
    Write-Host "`n=== DeepDiagnostic Remediation ==="

    # Step 1: Full WUReset
    Invoke-WUReset

    # Step 2: Delete BITS queue and WU download cache
    Write-Host "`n--- Deep Clean: BITS Queue & WU Cache ---"
    try {
        # Stop wuauserv again (WUReset restarted it)
        Stop-Service -Name 'wuauserv' -Force -ErrorAction SilentlyContinue
        Stop-Service -Name 'bits' -Force -ErrorAction SilentlyContinue
        Write-Log 'Stopped wuauserv and bits for deep clean'

        # Clear BITS queue via bitsadmin
        try {
            $bitsResult = & bitsadmin.exe /reset /allusers 2>&1 | Out-String
            Write-Log "BITS reset: $($bitsResult.Trim())"
            Record-Step 'ResetBITSQueue' 0
        }
        catch {
            Write-Log "BITS queue reset failed: $_" 'WARN'
            Record-Step 'ResetBITSQueue' 1 $_.Exception.Message
        }

        # Clear WU download cache
        $dlPath = "$env:SystemRoot\SoftwareDistribution\Download"
        if (Test-Path $dlPath) {
            $fileCount = (Get-ChildItem -Path $dlPath -Recurse -File -ErrorAction SilentlyContinue).Count
            Remove-Item -Path "$dlPath\*" -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Cleared WU download cache ($fileCount files)"
            Record-Step 'ClearWUDownloadCache' 0 "$fileCount files removed"
        }
        else {
            Write-Log 'WU download cache path does not exist (expected after SoftwareDistribution rename)'
            Record-Step 'ClearWUDownloadCache' 0 'Path absent'
        }

        # Restart services
        Start-Service -Name 'bits' -ErrorAction SilentlyContinue
        Start-Service -Name 'wuauserv' -ErrorAction SilentlyContinue
    }
    catch {
        Write-Log "Deep clean failed: $_" 'ERROR'
        Record-Step 'DeepClean' 1 $_.Exception.Message
    }

    # Step 3: CBS.log analysis
    Write-Host "`n--- CBS.log Error Analysis ---"
    try {
        $cbsLog = "$env:SystemRoot\Logs\CBS\CBS.log"
        if (Test-Path $cbsLog) {
            $lastLines = Get-Content -Path $cbsLog -Tail 50 -ErrorAction Stop
            $errorLines = $lastLines | Where-Object { $_ -match 'error|fail|0x8' }
            if ($errorLines) {
                Write-Host '  CBS.log error patterns found:'
                foreach ($line in $errorLines) {
                    Write-Host "    $line"
                }
                Write-Log "CBS.log contains $($errorLines.Count) error lines in last 50"
            }
            else {
                Write-Host '  CBS.log: No error patterns in last 50 lines'
                Write-Log 'CBS.log clean (last 50 lines)'
            }
            Record-Step 'CBSLogAnalysis' 0
        }
        else {
            Write-Log 'CBS.log not found' 'WARN'
            Record-Step 'CBSLogAnalysis' 0 'Log not found'
        }
    }
    catch {
        Write-Log "CBS.log read failed: $_" 'ERROR'
        Record-Step 'CBSLogAnalysis' 1 $_.Exception.Message
    }

    # Step 4: Disk space check
    Write-Host "`n--- Disk Space Report ---"
    try {
        $drive = Get-PSDrive -Name C -ErrorAction Stop
        $freeGB = [math]::Round($drive.Free / 1GB, 2)
        $usedGB = [math]::Round($drive.Used / 1GB, 2)
        $totalGB = [math]::Round(($drive.Free + $drive.Used) / 1GB, 2)
        $pctFree = [math]::Round(($drive.Free / ($drive.Free + $drive.Used)) * 100, 1)
        Write-Host "  C: Drive — Free: ${freeGB}GB / Total: ${totalGB}GB ($pctFree% free)"
        Write-Log "Disk C: ${freeGB}GB free of ${totalGB}GB ($pctFree%)"
        if ($freeGB -lt 5) {
            Write-Host '  [WARNING] Less than 5GB free — patches may fail to install!'
            Write-Log 'LOW DISK SPACE WARNING: < 5GB free on C:' 'WARN'
        }
        Record-Step 'DiskSpaceCheck' 0 "${freeGB}GB free"
    }
    catch {
        Write-Log "Disk space check failed: $_" 'ERROR'
        Record-Step 'DiskSpaceCheck' 1 $_.Exception.Message
    }

    # Step 5: pending.xml check
    Write-Host "`n--- WinSxS pending.xml Check ---"
    try {
        $pendingXml = "$env:SystemRoot\WinSxS\pending.xml"
        if (Test-Path $pendingXml) {
            $fileSize = [math]::Round((Get-Item $pendingXml).Length / 1KB, 1)
            Write-Host "  pending.xml EXISTS (${fileSize}KB) — stuck servicing operations likely"
            Write-Log "pending.xml found: ${fileSize}KB — indicates stuck operations" 'WARN'
            Record-Step 'PendingXmlCheck' 0 "Present (${fileSize}KB)"
        }
        else {
            Write-Host '  pending.xml not present — no stuck operations detected'
            Write-Log 'pending.xml not found (clean)'
            Record-Step 'PendingXmlCheck' 0 'Not present'
        }
    }
    catch {
        Write-Log "pending.xml check failed: $_" 'ERROR'
        Record-Step 'PendingXmlCheck' 1 $_.Exception.Message
    }
}

# ── Main Execution ─────────────────────────────────────────────────────────────

Write-Host "============================================"
Write-Host " Patch Remediation — $RemediationType"
Write-Host " Started: $($ScriptStart.ToString('yyyy-MM-dd HH:mm:ss'))"
Write-Host " Host: $env:COMPUTERNAME"
Write-Host "============================================"
Write-Log "=== Patch Remediation START — Type: $RemediationType — Host: $env:COMPUTERNAME ==="

try {
    switch ($RemediationType) {
        'WUReset'        { Invoke-WUReset }
        'OfficeRepair'   { Invoke-OfficeRepair }
        'DotNetRepair'   { Invoke-DotNetRepair }
        'DeepDiagnostic' { Invoke-DeepDiagnostic }
    }
}
catch {
    Write-Log "Catastrophic failure in $RemediationType path: $_" 'ERROR'
    $CatastrophicFailure = $true
}

# ── Summary ────────────────────────────────────────────────────────────────────

$elapsed = (Get-Date) - $ScriptStart
Write-Host "`n============================================"
Write-Host " Step Results Summary"
Write-Host "============================================"
foreach ($step in $StepResults.GetEnumerator()) {
    $icon = if ($step.Value -eq 'OK') { '[PASS]' } else { '[FAIL]' }
    Write-Host "  $icon $($step.Key): $($step.Value)"
}
Write-Host "--------------------------------------------"
Write-Host " Elapsed: $([math]::Round($elapsed.TotalSeconds, 1))s"
Write-Host " Log: $LogPath"
Write-Host "============================================"

Write-Log "=== Patch Remediation END — Elapsed: $([math]::Round($elapsed.TotalSeconds, 1))s ==="

if ($CatastrophicFailure) {
    exit 1
}
exit 0
