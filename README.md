# viyu-msp-scripts

Viyu Network Solutions — MSP operational scripts for CW Automate endpoint deployment.

## Usage

### Programmatic (Claude Code / viyu-agents)
Scripts are pulled via raw GitHub URLs by Claude Code sessions and CW Automate agents:

```powershell
# From any CWA-managed endpoint
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest "https://raw.githubusercontent.com/Viyu-Network-Solutions/viyu-msp-scripts/main/disk-cleanup/Install-ScheduledDiskCleanup.ps1" -OutFile "C:\LTSvc\Scripts\Install-ScheduledDiskCleanup.ps1" -UseBasicParsing
```

### LTShare Sync
To sync all scripts to the CW Automate LTShare for fleet deployment:

```powershell
$baseUrl = "https://raw.githubusercontent.com/Viyu-Network-Solutions/viyu-msp-scripts/main"
$dest = "C:\LTShare\Scripts\Viyu"
New-Item -Path $dest -ItemType Directory -Force | Out-Null
@(
    "disk-cleanup/Invoke-DiskCleanup.ps1",
    "disk-cleanup/Install-ScheduledDiskCleanup.ps1"
) | ForEach-Object {
    $file = Split-Path $_ -Leaf
    Invoke-WebRequest "$baseUrl/$_" -OutFile "$dest\$file" -UseBasicParsing
    Write-Output "Synced: $file ($((Get-Item "$dest\$file").Length) bytes)"
}
```

## Scripts

### disk-cleanup/
| Script | Purpose |
|--------|---------|
| `Invoke-DiskCleanup.ps1` | One-time non-intrusive disk cleanup. Clears temp files, WU cache, browser caches, Teams cache, Dell/HP bloat, Recycle Bin. Safe during business hours. PS 2.0+ compatible. |
| `Install-ScheduledDiskCleanup.ps1` | Installs weekly scheduled cleanup task. Logs to Application Event Log under `viyu.support` source. Auto-detects PS version (PS 5+ module or schtasks.exe fallback). Idempotent. |

### patch-remediation/
| Script | Purpose |
|--------|---------|
| `Invoke-PatchRemediation.ps1` | Windows Update component reset and repair. |

## Event Log Integration

Scripts log to the **Application** event log under source **viyu.support**:

| Event ID | Level | Meaning |
|----------|-------|---------|
| 1000 | Information | Cleanup completed successfully |
| 1001 | Warning | Cleanup completed but free space still below threshold |
| 2000 | Error | Cleanup failed |

Query: `Get-EventLog -LogName Application -Source viyu.support -Newest 10`

## Compatibility

- Windows 11 / 10 / Server 2022 / 2019 / 2016 (PowerShell 5+)
- Windows Embedded Standard (PowerShell 2.0) — auto-fallback to schtasks.exe and -notcontains
- CW Automate agent (SYSTEM context)
- Safe during business hours — no reboots, no user data deletion

## Access

For API access (PAT tokens), contact:
- Andrew Thompson — athompson@viyu.net
- Suleman Manji — smanji@viyu.net
- Support — support@viyu.net

## License

Internal use — Viyu Network Solutions and authorized partners.
