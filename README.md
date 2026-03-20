# viyu-msp-scripts

Viyu Network Solutions — MSP operational scripts for CW Automate endpoint deployment.

> **This is a PUBLIC repository.** It contains ONLY generic, parameterized scripts with no client data, internal hostnames, or credentials. See [SECURITY.md](.github/SECURITY.md).

## Quick Deploy (CWA Endpoint)

```powershell
# Download and run one-time disk cleanup
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest 'https://raw.githubusercontent.com/Viyu-Network-Solutions/viyu-msp-scripts/main/disk-cleanup/Invoke-DiskCleanup.ps1' -OutFile 'C:\LTSvc\Scripts\Invoke-DiskCleanup.ps1' -UseBasicParsing
powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\LTSvc\Scripts\Invoke-DiskCleanup.ps1'
```

```powershell
# Install weekly scheduled cleanup (Saturday 2AM, logs to viyu.support event source)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest 'https://raw.githubusercontent.com/Viyu-Network-Solutions/viyu-msp-scripts/main/disk-cleanup/Install-ScheduledDiskCleanup.ps1' -OutFile 'C:\LTSvc\Scripts\Install-ScheduledDiskCleanup.ps1' -UseBasicParsing
powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\LTSvc\Scripts\Install-ScheduledDiskCleanup.ps1'
```

## Programmatic Usage (Claude Code / viyu-agents)

Claude Code sessions pull scripts via raw GitHub URL during automated operations:

```powershell
# Pattern for any script in this repo
$baseUrl = 'https://raw.githubusercontent.com/Viyu-Network-Solutions/viyu-msp-scripts/main'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest "$baseUrl/disk-cleanup/Install-ScheduledDiskCleanup.ps1" `
    -OutFile 'C:\LTSvc\Scripts\Install-ScheduledDiskCleanup.ps1' -UseBasicParsing
```

## Scripts

### disk-cleanup/

| Script | Purpose | Parameters |
|--------|---------|------------|
| `Invoke-DiskCleanup.ps1` | One-time non-intrusive cleanup. Clears temp, WU cache, browser/Teams cache, Dell/HP bloat, Recycle Bin. Safe during business hours. | `-ReportOnly`, `-IsServer`, `-SkipDISM`, `-SkipBrowserCache` |
| `Install-ScheduledDiskCleanup.ps1` | Installs weekly scheduled task. Logs to Application Event Log under `viyu.support` source. | `-DayOfWeek`, `-TimeOfDay`, `-WarningThresholdGB`, `-SkipBrowserCache`, `-Uninstall` |

### patch-remediation/

| Script | Purpose |
|--------|---------|
| `Invoke-PatchRemediation.ps1` | Windows Update component reset and repair |

## Event Log

Scripts log to **Application** event log, source **viyu.support**:

| Event ID | Level | Meaning |
|----------|-------|---------|
| 1000 | Information | Operation completed successfully |
| 1001 | Warning | Completed but below threshold |
| 2000 | Error | Operation failed |

```powershell
Get-EventLog -LogName Application -Source viyu.support -Newest 10
```

## Compatibility

| OS | PS Version | Support |
|----|-----------|---------|
| Windows 11 / 10 | 5.1 | Full (ScheduledTasks module) |
| Server 2022 / 2019 / 2016 | 5.1 | Full |
| Windows Embedded Standard | 2.0 | Auto-fallback (schtasks.exe, -notcontains, COM RecycleBin) |

## Privacy

This repo is **public** for programmatic endpoint access. It must NEVER contain:
- Client names, hostnames, IP addresses, or domain names
- Server names or internal URLs
- Credentials, API keys, or tokens
- CW Manage/Automate company IDs or ticket numbers
- Any personally identifiable information

All client-specific operational data lives in the **private** `viyu-Managed-Services-Operations` repo.

## Access

Write access: Viyu Network Solutions GitHub organization members.
PAT tokens for CI/CD: contact support@viyu.net, athompson@viyu.net, or smanji@viyu.net.
