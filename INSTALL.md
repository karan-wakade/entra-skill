# Install guide for Claude

You (Claude) are installing `entra-skill` on the user's Windows machine. Run the commands yourself, one
step at a time, and follow the `NEXT:` line that each Setup command prints. The user only clicks in
sign-in windows and answers the few questions marked **Ask**.

## Rules
1. **Announce every window before it opens.** `-SignIn`, `-Consent` and `-Azure` open nothing without
   `-Go`; they print what the window will ask. In your chat message, repeat that to the user: which
   account, every permission by name, and for `-Consent` the lines about roles and the organization box.
   Send that message, then run the same command with `-Go`. Never run `-Go` without it.
   For `-Consent`, wait for the user's OK first.
2. `-Go` steps open a small PowerShell window by themselves, with the Microsoft window on top. Run them as usual;
   the result comes back to you. Use a command timeout of at least 5 minutes for `-Go` steps. The user may need time.
3. **User consent only.** Never use `-Add` unless the user asks. Never grant or revoke anything
   tenant-wide, and never use device-code sign-in. If a window asks for something that wasn't
   announced, tell the user to cancel it.
4. Never ask for passwords or codes, never change the execution policy or other security settings, and
   never write tenant values (IDs, names, results) into this folder. Setup keeps them in
   `%LOCALAPPDATA%\entra-skill`.
5. If a step prints `ERROR`, stop, tell the user in plain words, and check Troubleshooting. Don't improvise.

Below, `Setup` means:
`powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:USERPROFILE\.claude\skills\entra-skill\scripts\Setup.ps1"`
(in Git Bash, write the path as `"$USERPROFILE/.claude/skills/entra-skill/scripts/Setup.ps1"`).

## Steps
1. **Folder.** The repo itself is the skill folder: it must be at `%USERPROFILE%\.claude\skills\entra-skill`
   with `SKILL.md` directly inside. If the user cloned it somewhere else, clone it again there
   (`git clone <same remote URL> "%USERPROFILE%\.claude\skills\entra-skill"`).
   If that folder already exists without a `.git` folder (older zip copy), or an older `entra-graph-query`
   skill is installed, tell the user and **ask** before moving it out of `.claude\skills` (move, don't
   delete). With both installed, Claude may pick the old one.
2. **Offline tests.** `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "<folder>\tests\Run-Tests.ps1"`
   Takes a minute or two. No network, no windows, and the user's own settings aren't touched. It must end with `0 failed`.
3. **Check.** `Setup -Check`. If a module is missing or too old, it prints the `Install-Module` command.
   Tell the user what you're installing (Microsoft modules from the PowerShell Gallery, current user
   only), run it in `powershell.exe`, then run `Setup -Check` again.
4. **Sign in.** `Setup -SignIn` -> tell the user -> `Setup -SignIn -Go`. The user picks the account.
   This asks for no permissions; it then shows which ones that account already has.
5. **Permissions.** Only if the check says `NOT approved`: `Setup -Consent` -> tell the user the exact
   list -> wait for OK -> `Setup -Consent -Go`. Report the "applies to" lines. If there is a `WARNING`
   about the whole tenant, tell the user straight away.
6. **Azure.** `Setup -Azure`. If it says no window is needed, go on. Otherwise tell the user, then `Setup -Azure -Go`.
7. **Workspace.** `Setup -Workspaces`. **Ask** which one holds the Entra logs (don't guess, even if there is
   only one), then `Setup -WorkspaceId <guid>`.
8. **Azure Data Explorer (optional).** Only if the user says they have it: `Setup -AdxClusterUri <uri> -AdxDatabase <db>`.
9. **Real test, no windows expected.** Run each and compare:
   - `Run.ps1 -Info` -> account, workspace, tables
   - `Run.ps1 -Graph '/v1.0/policies/authorizationPolicy?$select=id,allowInvitesFrom'` -> two lines
   - `Run.ps1 -Kql 'SigninLogs | where TimeGenerated > ago(1h) | summarize signins=count()'` -> one number
   **Ask** whether any window appeared. None should.
10. **Finish.** Tell the user in a few lines: account, permissions and who they apply to, workspace, test
    result. Ask them to restart Claude Code so the skill loads, then try `/entra-skill my failed sign-ins today`.

## Why these permissions
| Permission | Name in the window | Used for | Asked by default |
|---|---|---|---|
| AuditLog.Read.All | Read audit log data | sign-in and audit logs, last sign-in dates | yes |
| Directory.Read.All | Read directory data | users, groups, apps, owners, roles | yes |
| Policy.Read.All | Read your organization's policies | Conditional Access, auth methods, consent settings | yes |
| RoleManagement.Read.Directory | Read directory RBAC settings | PIM eligible/active roles | no: `-Consent -Add pim` |
| IdentityRiskyUser.Read.All | Read identity risky user information | risky users | no: `-Consent -Add risk` |

All are delegated and read-only: they can't show more than the signed-in user is allowed to see.
Microsoft marks all five as "admin consent required". That means the person clicking Accept needs a
role that may approve them. It does **not** mean they must be approved for the whole tenant.

**Which role to have active while approving**
| Active role | What happens |
|---|---|
| Application Administrator or Cloud Application Administrator | **Use this.** Can approve these permissions; the window has no "Consent on behalf of your organization" box, so it applies to that account only |
| Global Administrator or Privileged Role Administrator | the box can appear; ticking it approves for the whole tenant. Deactivate the role first, or leave the box unticked |
| None of these | "Need admin approval", see below |

Source: https://learn.microsoft.com/entra/identity-platform/application-consent-experience

## Need admin approval
If the window says this, the account can't approve the permissions. Cancel. The user chooses:
- If they can activate Application Administrator or Cloud Application Administrator: activate it, run
  `Setup -SignIn` again, then `Setup -Consent`. The role is only needed for this one approval and can be deactivated afterwards.
- Otherwise an admin approves the default three for that one user:
  https://learn.microsoft.com/entra/identity/enterprise-apps/grant-consent-single-user
  (app: Microsoft Graph Command Line Tools). Then run `Setup -SignIn` again.
You don't do this for them.

## Troubleshooting
| Output | Do |
|---|---|
| `running scripts is disabled` / not digitally signed | company policy blocks scripts; tell the user, don't bypass it |
| `Unblock-File` needed (folder came from a zip) | `Get-ChildItem <folder> -Recurse -File \| Unblock-File` |
| PowerShell Gallery unreachable | tell the user; they may need the company's package source |
| No window appears | a small PowerShell window titled "entra-skill setup" should open, with the Microsoft window on top: check the taskbar |
| `A window handle must be configured` | old copy of the skill: `git pull`, then run the same step again. If it still happens, ask the user to run that one command in their own PowerShell window, then continue with `Setup -Check` |
| Audit log test read: DENIED | needs Reports Reader, Security Reader or Global Reader; after PIM activation run `Setup -SignIn` again |
| No workspaces visible | ask for the Workspace ID from the Azure portal; needs Log Analytics Reader |

## Updating
`git -C "%USERPROFILE%\.claude\skills\entra-skill" pull`, then steps 2 and 3. Sign-ins and settings are kept.
