<#
Setup for entra-skill, in small steps an agent can run one by one. No step waits for keyboard input.

NO WINDOW
  Setup.ps1 [-Check]              what is installed, signed in and approved + the next step
  Setup.ps1 -Workspaces           list Log Analytics workspaces you can see
  Setup.ps1 -WorkspaceId <guid>   use this workspace and list which identity tables have data
  Setup.ps1 -AdxClusterUri https://<cluster>.<region>.kusto.windows.net -AdxDatabase <db>
  Setup.ps1 -SignOut              forget this skill's sign-in and settings on this machine

CAN OPEN A WINDOW - without -Go these only print what the window will ask. Tell the user, then add -Go.
  Setup.ps1 -SignIn  [-Account <upn>] [-Go]    sign in to Graph (account picker unless -Account). Basic profile only.
  Setup.ps1 -Consent [-Add pim,risk] [-Go]     approve missing read-only permissions, for this user only
  Setup.ps1 -Azure   [-Go]                     sign in to Azure for Log Analytics / ADX

Settings go to %LOCALAPPDATA%\entra-skill\config.json, never into the skill folder.
#>
[CmdletBinding()]
param(
    [switch]$Check, [switch]$SignIn, [switch]$Consent, [switch]$Azure, [switch]$Workspaces, [switch]$SignOut,
    [switch]$Go,
    [string]$Account,
    [string]$Add,               # comma-separated: pim, risk, all, or read-only Graph permission names
    [string]$WorkspaceId,
    [string]$AdxClusterUri,
    [string]$AdxDatabase,
    [string]$InWindow            # internal: set when Setup reopens itself in its own window (result file)
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'EntraSkill.psm1') -Force -DisableNameChecking -WarningAction SilentlyContinue
$cfgFile = Join-Path (Join-Path $env:LOCALAPPDATA 'entra-skill') 'config.json'
$minGraph = (Get-EsMinVersion).Graph; $minAz = (Get-EsMinVersion).Az
$appName = 'Microsoft Graph Command Line Tools'

function Say([string]$Text) {
    Write-Host $Text
    if ($InWindow) { [IO.File]::AppendAllText($InWindow, "$Text`r`n") }
}
function Stop-Setup([string]$Text) { Say "ERROR: $Text"; exit 1 }
function Open-OwnWindow([string]$Step) {
    # Windows' sign-in needs a visible parent window. PowerShell started by the Claude app has none
    # ("A window handle must be configured"), so redo this step in a new console and relay its output.
    if ($env:OS -ne 'Windows_NT') { return }
    if ($InWindow) {
        try { $Host.UI.RawUI.WindowTitle = 'entra-skill setup' } catch { $null = $_ }
        Write-Host "entra-skill: keep this window open. The Microsoft window opens on top of it.`n"
        return
    }
    $file = [IO.Path]::GetTempFileName()
    $a = @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-File', "`"$PSCommandPath`"", "-$Step", '-Go', '-InWindow', "`"$file`"")
    if ($Account) { $a += @('-Account', "`"$Account`"") }
    if ($Add) { $a += @('-Add', "`"$Add`"") }
    try {
        $p = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $a -WindowStyle Normal -PassThru
        $null = $p.Handle   # keeps ExitCode readable
        $p.WaitForExit()
        Get-Content $file | ForEach-Object { Write-Host $_ }
    }
    finally { Remove-Item $file -Force -ErrorAction SilentlyContinue }
    if ($p.ExitCode -notin 0, 1) { Say 'ERROR: the setup window was closed before it finished. Run Setup.ps1 -Check to see where things stand.'; exit 1 }
    exit $p.ExitCode
}
function Get-Cfg { if (Test-Path $cfgFile) { Get-EsConfig } else { $null } }
function Get-ModuleVersion([string]$Name) {
    (Get-Module -ListAvailable -Name $Name | Sort-Object Version -Descending | Select-Object -First 1).Version
}
function Assert-GraphModule {
    $v = Get-ModuleVersion 'Microsoft.Graph.Authentication'
    if (-not $v -or $v -lt $minGraph) { Stop-Setup "Microsoft.Graph.Authentication $minGraph or newer is needed. Run Setup.ps1 -Check." }
    Import-Module Microsoft.Graph.Authentication -MinimumVersion $minGraph -WarningAction SilentlyContinue
}
function Assert-SignedIn {
    $c = Get-Cfg
    if (-not $c -or -not $c.account) { Stop-Setup 'not signed in to Graph yet. Run Setup.ps1 -SignIn first.' }
    $c
}
function Format-Permission([string]$Scope) {
    $p = Get-EsPermission | Where-Object { $_.Scope -eq $Scope }
    if ($p) { '  - {0} ("{1}") - {2}' -f $p.Scope, $p.Text, $p.Why } else { "  - $Scope (added by name)" }
}
function Invoke-AzChild([string]$Code) {
    # Own process: Az.Accounts and Microsoft.Graph.Authentication must not share one.
    $full = "`$ErrorActionPreference='Stop'; `$WarningPreference='SilentlyContinue'; `$ProgressPreference='SilentlyContinue'; `$env:SuppressAzurePowerShellBreakingChangeWarnings='true'; " +
            "try { Import-Module Az.Accounts -MinimumVersion $minAz -WarningAction SilentlyContinue; Update-AzConfig -LoginExperienceV2 Off -Scope Process | Out-Null; $Code } catch { [Console]::Out.Write('ESERR:' + (`$_.Exception.Message -replace '\s+',' ')) }"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($full))
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # native stderr is not an error (Windows PowerShell 5.1)
    try { ((& (Get-Process -Id $PID).Path -NoProfile -OutputFormat Text -EncodedCommand $enc 2>$null) -join '') } finally { $ErrorActionPreference = $eap }
}
function Get-Workspace {
    $q = "resources | where type =~ 'microsoft.operationalinsights/workspaces' | project name, id, customerId=tostring(properties.customerId) | order by name asc"
    $payload = (@{ query = $q; options = @{ '$top' = 1000 } } | ConvertTo-Json -Compress) -replace "'", "''"
    # ConvertTo-Json in 5.1 writes ' as \u0027, which is fine inside the quoted payload.
    $r = Invoke-AzChild "`$x = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Payload '$payload'; [Console]::Out.Write('ESWS:' + `$x.Content)"
    if ($r -match 'ESWS:(.*)$') { $j = $Matches[1] | ConvertFrom-Json; if ($j.error) { throw "$($j.error.message)" }; foreach ($w in @($j.data)) { if ($w) { $w } } }
    else { throw ($r -replace '^.*ESERR:', '') }
}
function Test-AzureSignIn($Cfg) {
    $r = Invoke-AzChild "`$c = Get-AzContext; if (`$c -and `$c.Account.Id -eq '$($Cfg.account)' -and `$c.Tenant.Id -eq '$($Cfg.tenantId)') { `$null = Get-AzAccessToken -ResourceUrl 'https://api.loganalytics.io' -TenantId '$($Cfg.tenantId)'; [Console]::Out.Write('ESOK') }"
    $r -match 'ESOK'
}
function Set-Field($Cfg, [string]$Name, $Value) { $Cfg | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }

function Show-Check {
    $c = Get-Cfg; $next = $null
    Say "PowerShell $($PSVersionTable.PSVersion) | execution policy: $(try { Get-ExecutionPolicy } catch { 'n/a' })"
    $install = @()
    foreach ($m in @(@('Microsoft.Graph.Authentication', $minGraph), @('Az.Accounts', $minAz))) {
        $v = Get-ModuleVersion $m[0]
        if ($v -and $v -ge $m[1]) { Say "Module $($m[0]): $v OK" }
        else { Say "Module $($m[0]): $(if ($v) { "$v is too old" } else { 'missing' }) (need $($m[1])+)"; $install += $m[0] }
    }
    if ($install) { $next = "Install-Module $($install -join ', ') -Scope CurrentUser -Force -AllowClobber" }
    if ($c -and $c.account) {
        $saved = Test-EsGraphSignIn $c.account
        Say "Graph account: $($c.account) | saved sign-in: $(if ($saved) { 'yes' } else { 'NO' })"
        if (-not $saved -and -not $next) { $next = 'Setup.ps1 -SignIn' }
        $have = @($c.graphScopes); $coreMissing = @()
        foreach ($p in Get-EsPermission) {
            $ok = $have -contains $p.Scope
            if (-not $ok -and $p.Set -eq 'core') { $coreMissing += $p.Scope }
            Say ("Permission {0}: {1}" -f $p.Scope, $(if ($ok) { 'approved' } elseif ($p.Set -eq 'core') { 'NOT approved' } else { "not approved (optional: -Consent -Add $($p.Set))" }))
        }
        if ($coreMissing -and -not $next) { $next = 'Setup.ps1 -Consent' }
        if ($c.workspaceId) { Say "Log Analytics: $($c.workspaceName)" }
        else { Say 'Log Analytics: not configured'; if (-not $next) { $next = 'Setup.ps1 -Azure' } }
        Say "ADX: $(if ($c.adx -and $c.adx.clusterUri) { "$($c.adx.clusterUri) / $($c.adx.database)" } else { 'not configured (optional)' })"
    }
    else { Say 'Graph account: not signed in'; if (-not $next) { $next = 'Setup.ps1 -SignIn' } }
    Say "NEXT: $(if ($next) { $next } else { 'nothing - ready. Try Run.ps1 -Info' })"
}

function Invoke-SignIn {
    Assert-GraphModule
    if ($Account -and $Account -notmatch '^[^\s@''"]+@[^\s@''"]+$') { Stop-Setup '-Account must be a sign-in name like name@contoso.com.' }
    if (-not $Go) {
        Say 'WINDOW AHEAD - tell the user this before continuing:'
        Say "A Windows sign-in window for `"$appName`" (a Microsoft app) will open. $(if ($Account) { "It is for $Account." } else { 'Pick the account to use for Entra questions.' })"
        Say 'It only signs you in. If it asks for approval, that is for your own basic profile ("Sign you in and read your profile"), nothing else.'
        Say 'If it asks for anything more, cancel and tell me what it says.'
        Say 'A small PowerShell window opens first; the Microsoft window sits on top of it. Keep both open until it finishes. If you see neither, check the taskbar.'
        Say "NEXT: Setup.ps1 -SignIn$(if ($Account) { " -Account $Account" }) -Go"
        return
    }
    Open-OwnWindow 'SignIn'
    # Graph PowerShell silently reuses its remembered account. Forget the pointer (not a password or
    # token) so the picker really appears and roles activated since then are picked up.
    foreach ($f in @((Get-EsAuthRecordPath ''), $(if ($Account) { Get-EsAuthRecordPath $Account }))) { if ($f -and (Test-Path $f)) { Remove-Item $f -Force } }
    $p = @{ Scopes = @('User.Read'); ContextScope = 'CurrentUser'; NoWelcome = $true; WarningAction = 'SilentlyContinue' }
    if ($Account) { $p.LoginHint = $Account }
    try { Connect-MgGraph @p | Out-Null } catch { Stop-Setup "sign-in did not complete: $(Get-EsErrorText $_)" }
    $ctx = Get-MgContext
    if (-not $ctx) { Stop-Setup 'sign-in did not complete.' }

    $upn = "$($ctx.Account)".ToLower(); $old = Get-Cfg
    $same = $old -and $old.account -eq $upn -and $old.tenantId -eq $ctx.TenantId
    $known = @(Get-EsPermission | ForEach-Object { $_.Scope }) + @(if ($same) { $old.graphScopes })
    $granted = @($ctx.Scopes | Where-Object { $known -contains $_ -and $_ -ne 'User.Read' } | Sort-Object -Unique)
    $new = [pscustomobject]@{
        tenantId = "$($ctx.TenantId)"; account = $upn; graphScopes = $granted; setupDate = (Get-Date).ToString('yyyy-MM-dd')
        workspaceId = $null; workspaceName = $null; workspaceResourceId = $null; tables = $null; adx = $null
    }
    if ($same) { foreach ($k in 'workspaceId', 'workspaceName', 'workspaceResourceId', 'tables', 'adx') { $new.$k = $old.$k } }
    Save-EsConfig $new
    Say "Signed in as $upn"
    $write = @($ctx.Scopes | Where-Object { $_ -match 'ReadWrite|AccessAsUser|\.Send|\.Manage' })
    if ($write) { Say "NOTE: this Microsoft app already has $($write.Count) write permission(s) for this account from earlier approvals ($(@($write | Select-Object -First 4) -join ', ')$(if ($write.Count -gt 4) { ', ...' })). The skill did not ask for them and does not use them." }
    Say ''
    Show-Check
}

function Resolve-Wanted {
    $want = @(Get-EsPermission | Where-Object { $_.Set -eq 'core' } | ForEach-Object { $_.Scope })
    foreach ($a in @("$Add" -split '[,\s]+' | Where-Object { $_ })) {
        $set = @(Get-EsPermission | Where-Object { $a -eq 'all' -or $_.Set -eq $a -or $_.Scope -eq $a } | ForEach-Object { $_.Scope })
        if ($set) { $want += $set }
        elseif ($a -match '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$' -and $a -match '\.Read(Basic)?(\.|$)') { $want += $a }
        else { Stop-Setup "'$a' is not pim, risk, all or a read-only Graph permission. This skill only asks for read permissions." }
    }
    @($want | Select-Object -Unique)
}

function Invoke-Consent {
    Assert-GraphModule
    $c = Assert-SignedIn
    $have = @($c.graphScopes | Where-Object { $_ })
    $missing = @(Resolve-Wanted | Where-Object { $have -notcontains $_ })
    if (-not $missing) { Say 'All requested permissions are already approved. No window needed.'; Show-Check; return }
    if (-not $Go) {
        Say 'WINDOW AHEAD - tell the user this before continuing:'
        Say "A consent window for `"$appName`" will open for $($c.account). It asks for $($missing.Count) read-only permission(s):"
        $missing | ForEach-Object { Say (Format-Permission $_) }
        Say 'It may also list the basics: sign you in, read your profile, maintain access.'
        Say 'Approve with Application Administrator or Cloud Application Administrator active, and NOT Global Administrator or Privileged Role Administrator. Then it can only be approved for your account.'
        Say 'If you see a "Consent on behalf of your organization" box, a higher role is active: leave it UNTICKED, or cancel.'
        Say 'If it lists any other permission, cancel and tell me. If it says "Need admin approval", cancel: your account cannot approve these (see INSTALL.md).'
        Say 'A small PowerShell window opens first; the Microsoft window sits on top of it. Keep both open until it finishes. If you see neither, check the taskbar.'
        Say "NEXT: Setup.ps1 -Consent$(if ($Add) { " -Add $Add" }) -Go"
        return
    }
    Open-OwnWindow 'Consent'
    try { Connect-MgGraph -Scopes $missing -TenantId $c.tenantId -LoginHint $c.account -ContextScope CurrentUser -NoWelcome -WarningAction SilentlyContinue | Out-Null }
    catch {
        $t = Get-EsErrorText $_
        if ($t -match 'AADSTS(90094|65001|900971|65004)|admin approval|canceled|cancelled|declined') { Stop-Setup "not approved ($t). Nothing changed. If the window said 'Need admin approval', see INSTALL.md, 'Need admin approval'." }
        Stop-Setup "consent did not complete: $t"
    }
    $ctx = Get-MgContext
    if ("$($ctx.Account)" -ne $c.account) { Stop-Setup "a different account signed in ($($ctx.Account)). Expected $($c.account). Run Setup.ps1 -SignIn." }
    $now = @(($have + $missing) | Where-Object { $ctx.Scopes -contains $_ } | Sort-Object -Unique)
    Set-Field $c 'graphScopes' $now
    Save-EsConfig $c
    $still = @($missing | Where-Object { $now -notcontains $_ })
    if ($still) { Say "NOT approved: $($still -join ', ')" }

    # Was it approved for this user only? Read it back from Entra.
    if ($now -contains 'Directory.Read.All') {
        try {
            $g = @(Get-EsConsentGrant); $tenantWide = @()
            foreach ($s in @($missing | Where-Object { $now -contains $_ })) {
                $to = @($g | Where-Object { $_.Scope -eq $s } | ForEach-Object { $_.AppliesTo } | Select-Object -Unique)
                Say "Approved: $s - applies to: $(if ($to) { $to -join ' + ' } else { 'not visible yet' })"
                if ($to -contains 'whole tenant') { $tenantWide += $s }
            }
            if ($tenantWide) { Say "WARNING: approved for the WHOLE TENANT, not just this account: $($tenantWide -join ', '). Tell the user. To undo: Entra admin center > Enterprise apps > $appName > Permissions > Admin consent > revoke. Do not revoke without asking - others may rely on it." }
        }
        catch { Say "Approved: $(@($missing | Where-Object { $now -contains $_ }) -join ', ') (could not read back who it applies to: $(Get-EsErrorText $_))" }
    }
    if ($now -contains 'AuditLog.Read.All') {
        try { [void](Invoke-EsGraph -Path 'auditLogs/directoryAudits' -Select id -Top 1 -Max 1 -WarningAction SilentlyContinue); Say 'Audit log test read: OK' }
        catch { Say 'Audit log test read: DENIED - the account also needs Reports Reader, Security Reader or Global Reader. If it was just activated in PIM, run Setup.ps1 -SignIn again.' }
    }
    Say ''
    Show-Check
}

function Invoke-Azure {
    $v = Get-ModuleVersion 'Az.Accounts'
    if (-not $v -or $v -lt $minAz) { Stop-Setup "Az.Accounts $minAz or newer is needed. Run Setup.ps1 -Check." }
    $c = Assert-SignedIn
    if (Test-AzureSignIn $c) { Say "Azure: already signed in as $($c.account). No window needed."; Say 'NEXT: Setup.ps1 -Workspaces'; return }
    if (-not $Go) {
        Say 'WINDOW AHEAD - tell the user this before continuing:'
        Say "A sign-in window for `"Microsoft Azure PowerShell`" (a Microsoft app) may open for $($c.account)."
        Say 'It is only a sign-in for reading Log Analytics. It should not ask to approve any permission; if it does, cancel and tell me what it lists.'
        Say 'A small PowerShell window opens first; the Microsoft window sits on top of it. Keep both open until it finishes. If you see neither, check the taskbar.'
        Say 'NEXT: Setup.ps1 -Azure -Go'
        return
    }
    Open-OwnWindow 'Azure'
    $r = Invoke-AzChild "Connect-AzAccount -Tenant '$($c.tenantId)' -AccountId '$($c.account)' | Out-Null; [Console]::Out.Write('ESOK:' + (Get-AzContext).Account.Id)"
    if ($r -notmatch 'ESOK:(.*)$') { Stop-Setup "Azure sign-in did not complete: $($r -replace '^.*ESERR:', '')" }
    if ($Matches[1] -ne $c.account) { Stop-Setup "Azure signed in as $($Matches[1]), expected $($c.account). Run Setup.ps1 -Azure -Go again and pick the right account." }
    Say "Azure: signed in as $($c.account)"
    Say 'NEXT: Setup.ps1 -Workspaces'
}

function Show-Workspace {
    [void](Assert-SignedIn)
    try { $ws = @(Get-Workspace) } catch { Stop-Setup "could not list workspaces: $($_.Exception.Message)" }
    if (-not $ws) { Say 'No workspaces visible (needs Reader on the workspace or subscription).'; Say 'NEXT: ask the user for the Workspace ID (Azure portal > the workspace > Overview), then Setup.ps1 -WorkspaceId <guid>'; return }
    Say 'Workspaces (name | workspace ID):'
    foreach ($w in $ws) { Say "  $($w.name) | $($w.customerId)" }
    Say 'NEXT: ask the user which one holds the Entra logs, then Setup.ps1 -WorkspaceId <guid>'
}

function Set-Workspace {
    $c = Assert-SignedIn
    $id = [guid]::Empty
    if (-not [guid]::TryParse($WorkspaceId, [ref]$id)) { Stop-Setup '-WorkspaceId must be the GUID from the workspace Overview page.' }
    $before = @{}; foreach ($k in 'workspaceId', 'workspaceName', 'workspaceResourceId', 'tables') { $before[$k] = $c.$k }
    $w = $null; try { $w = Get-Workspace | Where-Object { $_.customerId -eq "$id" } | Select-Object -First 1 } catch { $w = $null }
    Set-Field $c 'workspaceId' "$id"
    Set-Field $c 'workspaceName' $(if ($w) { $w.name } else { "$id" })
    Set-Field $c 'workspaceResourceId' $(if ($w) { $w.id } else { $null })
    $kql = @'
Usage
| where TimeGenerated > ago(90d)
| where DataType in ('SigninLogs','AADNonInteractiveUserSignInLogs','AADServicePrincipalSignInLogs','AADManagedIdentitySignInLogs','AuditLogs','MicrosoftGraphActivityLogs','AADProvisioningLogs','AADRiskyUsers','AADUserRiskEvents','AADRiskyServicePrincipals','AADServicePrincipalRiskEvents','IdentityInfo') or DataType endswith '_CL'
| summarize from=min(TimeGenerated), to=max(TimeGenerated), gb=round(sum(Quantity)/1024, 1) by name=DataType
| order by name asc
'@
    Save-EsConfig $c
    try { $tables = @(Invoke-EsKql -Query $kql | ForEach-Object { [pscustomobject]@{ name = $_.name; from = (Format-EsValue $_.from); to = (Format-EsValue $_.to); gb = $_.gb } }) }
    catch {
        $why = Get-EsErrorText $_
        foreach ($k in $before.Keys) { Set-Field $c $k $before[$k] }
        Save-EsConfig $c
        Stop-Setup "this workspace can't be read, so it was not saved: $why"
    }
    Set-Field $c 'tables' $tables
    Save-EsConfig $c
    Say "Log Analytics workspace: $($c.workspaceName)"
    if ($tables) { $tables | Out-EsTable | ForEach-Object { Say "  $_" } } else { Say '  WARNING: no Entra tables with data in the last 90 days - is this the right workspace?' }
    Say 'NEXT: Run.ps1 -Info'
}

function Set-Adx {
    $c = Assert-SignedIn
    if ($AdxClusterUri -notmatch '^https://[a-z0-9.-]+\.kusto\.(windows\.net|fabric\.microsoft\.com)/?$' -or -not $AdxDatabase) { Stop-Setup 'use -AdxClusterUri https://<cluster>.<region>.kusto.windows.net together with -AdxDatabase <db>.' }
    Set-Field $c 'adx' ([pscustomobject]@{ clusterUri = $AdxClusterUri.TrimEnd('/'); database = $AdxDatabase })
    Save-EsConfig $c
    try { [void](Invoke-EsKql -Target ADX -Query 'print ok=1'); Say 'ADX: OK' } catch { Stop-Setup "ADX saved, but the test query failed: $(Get-EsErrorText $_)" }
}

function Invoke-SignOut {
    $c = Get-Cfg
    if ($c -and $c.account) {
        $f = Get-EsAuthRecordPath $c.account; if (Test-Path $f) { Remove-Item $f -Force }
        $shared = Get-EsAuthRecordPath ''
        if ((Test-Path $shared) -and (Test-EsGraphSignIn $c.account)) { Remove-Item $shared -Force }
        if (Get-ModuleVersion 'Az.Accounts') { [void](Invoke-AzChild "Disconnect-AzAccount -Username '$($c.account)' | Out-Null") }
    }
    if (Test-Path (Split-Path $cfgFile)) { Remove-Item (Split-Path $cfgFile) -Recurse -Force }
    Say 'Signed out: saved account, Azure sign-in and settings removed from this machine. Approved permissions stay in Entra until revoked (myapps.microsoft.com or an admin).'
}

try {
    if ($SignOut) { Invoke-SignOut }
    elseif ($SignIn) { Invoke-SignIn }
    elseif ($Consent) { Invoke-Consent }
    elseif ($Azure) { Invoke-Azure }
    elseif ($Workspaces) { Show-Workspace }
    elseif ($WorkspaceId) { Set-Workspace }
    elseif ($AdxClusterUri -or $AdxDatabase) { Set-Adx }
    else { Show-Check }
}
catch { Stop-Setup (Get-EsErrorText $_) }
