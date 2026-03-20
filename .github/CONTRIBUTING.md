# Contributing

This repository contains production MSP operational scripts deployed to managed endpoints.

## Rules

1. **No client data.** Never commit client names, hostnames, IPs, credentials, tenant IDs, or any PII.
2. **No internal infrastructure details.** No server names, domain names, network topology, or internal URLs.
3. **Scripts must be generic.** Parameterize anything client-specific. Use `viyu.support` as the only hardcoded Viyu reference.
4. **Test on non-production first.** All script changes must be tested on a Viyu internal endpoint before pushing.
5. **PowerShell 2.0 compatibility.** All scripts must work on Windows Embedded Standard (PS 2.0). No `-notin`, no `Clear-RecycleBin`, no `ScheduledTasks` module without fallback.

## What belongs here

- PowerShell scripts deployed to CWA-managed endpoints via `cwa-run-command`
- Scheduled task installers
- Diagnostic/reporting scripts (read-only)
- Remediation scripts (cleanup, WU reset, etc.)

## What does NOT belong here

- Client-info.json or any client reference data
- Investigation notes, ticket documentation
- Internal process documentation
- Credentials, API keys, tokens
- CW Manage/Automate API scripts that contain org-specific logic
