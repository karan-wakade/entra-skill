# entra-skill

A Claude skill for read-only Microsoft Entra ID investigations: Microsoft Graph for settings, policies and
objects; Log Analytics (and optionally Azure Data Explorer) for sign-in and audit history.

## Install (Windows, Claude Code)
```
git clone https://github.com/<owner>/entra-skill "%USERPROFILE%\.claude\skills\entra-skill"
```
Then tell Claude: **"Read INSTALL.md in the entra-skill folder and install it."**
Claude runs every step and tells you what each sign-in window asks before it opens.

## Use
- `/entra-skill who changed Conditional Access policies this month, and what changed?`
- `/entra-skill which named locations had no sign-ins in the last 90 days?`
- `/entra-skill find an owner or contact for app <name>`

## Sign-in and permissions
- One sign-in during setup. Later runs are silent and never ask for new permissions.
- Default: three read-only permissions, approved for **your account only**. INSTALL.md lists them.
- If a sign-in expires, the run stops and Claude tells you before opening a window.
- Microsoft's Graph PowerShell app is shared by all Graph scripts in a tenant. If someone approved write
  permissions for it earlier, your sign-in carries them too. The skill never asks for them and blocks
  write commands in its own runner. That is a guard rail against mistakes, not a sandbox: your Entra
  roles are the real limit, so prefer Global Reader or Security Reader for daily use.

## Sharing
Nothing about your tenant is stored here; settings live in `%LOCALAPPDATA%\entra-skill\config.json`.
`scripts\Test-Shareable.ps1 -Zip` checks the folder for IDs, e-mails and your own values, then zips it.

## Files
| File | For |
|---|---|
| `SKILL.md`, `references/` | instructions Claude loads when answering |
| `INSTALL.md` | setup steps for Claude |
| `scripts/Run.ps1` | runs queries, compact output |
| `scripts/Setup.ps1` | sign-in, consent, workspace; every step can be run on its own |
| `tests/Run-Tests.ps1` | offline tests, also run by GitHub Actions on Windows |
