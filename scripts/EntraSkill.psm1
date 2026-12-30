# EntraSkill - read-only Microsoft Graph + Log Analytics (+ optional Azure Data Explorer) helpers
# for an AI agent. Nothing tenant-specific lives in this file: tenant, account, workspace and
# permissions come from the per-user config that Setup.ps1 writes to %LOCALAPPDATA%\entra-skill.
#
# Sign-in and consent model:
#   - Only Setup.ps1 -SignIn / -Consent / -Azure (each with -Go) may open a window, after the agent
#     has told the user what it is for.
#   - Runs ask Graph only for permissions that are ALREADY granted (config.graphScopes). Asking for
#     anything else is what makes Connect-MgGraph open a consent window.
#   - -LoginHint keeps this skill on its own account even if other tools use Graph PowerShell.
#   - If a run still needs a window (sign-in expired), it stops after a timeout and says so.
#   - Az.Accounts runs in a child PowerShell so its identity libraries never clash with Graph's.

$ErrorActionPreference = 'Stop'
$script:CfgDir   = Join-Path $env:LOCALAPPDATA 'entra-skill'
$script:CfgFile  = Join-Path $script:CfgDir 'config.json'
$script:Cfg      = $null
$script:GraphOk  = $false
$script:AzTokens = @{}
$script:GraphAppId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'   # Microsoft Graph Command Line Tools (Microsoft first-party)

# Oldest usable versions (2.39.0 added -LoginHint, Az.Accounts 3.0.0 signs in through WAM). Always import
# with these: a plain Import-Module takes the first copy in PSModulePath, which can be an old one.
$script:MinGraph = '2.39.0'
$script:MinAz    = '3.0.0'
function Get-EsMinVersion { [pscustomobject]@{ Graph = [version]$script:MinGraph; Az = [version]$script:MinAz } }

# Every permission the skill knows about. Text = the name shown in Microsoft's consent window.
$script:Permissions = @(
    [pscustomobject]@{ Scope = 'AuditLog.Read.All'; Set = 'core'; Text = 'Read audit log data'; Why = 'sign-in and audit logs, last sign-in dates' }
    [pscustomobject]@{ Scope = 'Directory.Read.All'; Set = 'core'; Text = 'Read directory data'; Why = 'users, groups, apps, owners, roles' }
    [pscustomobject]@{ Scope = 'Policy.Read.All'; Set = 'core'; Text = "Read your organization's policies"; Why = 'Conditional Access, auth methods, consent settings' }
    [pscustomobject]@{ Scope = 'RoleManagement.Read.Directory'; Set = 'pim'; Text = 'Read directory RBAC settings'; Why = 'PIM eligible/active role assignments' }
    [pscustomobject]@{ Scope = 'IdentityRiskyUser.Read.All'; Set = 'risk'; Text = 'Read identity risky user information'; Why = 'Identity Protection risky users' }
)
function Get-EsPermission { $script:Permissions }

# ---------------------------------------------------------------- config / auth
function Get-EsConfig {
    if (-not $script:Cfg) {
        if (-not (Test-Path $script:CfgFile)) { throw 'SETUP NEEDED: not set up on this machine. Follow INSTALL.md from the sign-in step.' }
        $script:Cfg = Get-Content $script:CfgFile -Raw | ConvertFrom-Json
    }
    $script:Cfg
}

function Save-EsConfig($Config) {
    if (-not (Test-Path $script:CfgDir)) { New-Item -ItemType Directory -Path $script:CfgDir -Force | Out-Null }
    $Config | ConvertTo-Json -Depth 6 | Set-Content -Path $script:CfgFile -Encoding UTF8
    $script:Cfg = $Config
}

function Get-EsAuthRecordPath([string]$Account) {
    # Same file names Graph PowerShell uses: shared record, or one per login hint (SHA-256 of the UPN).
    $dir = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.mg'
    if ($env:ENTRA_SKILL_TEST_MGDIR) { $dir = $env:ENTRA_SKILL_TEST_MGDIR }   # offline tests only: keep away from the real profile
    if (-not $Account) { return (Join-Path $dir 'mg.authrecord.json') }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hex = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Account.Trim().ToLowerInvariant())) | ForEach-Object { $_.ToString('x2') }) }
    finally { $sha.Dispose() }
    Join-Path $dir "mg.authrecord.$hex.json"
}

function Test-EsGraphSignIn([string]$Account) {
    # $true if Graph PowerShell remembers this account (no window needed unless the sign-in expired).
    if (Test-Path (Get-EsAuthRecordPath $Account)) { return $true }
    $shared = Get-EsAuthRecordPath ''
    if (Test-Path $shared) { try { return ((Get-Content $shared -Raw | ConvertFrom-Json).username -eq $Account) } catch { return $false } }
    $false
}

function Connect-EsGraph {
    if ($script:GraphOk) { return }
    $cfg = Get-EsConfig
    if (-not (Test-EsGraphSignIn $cfg.account)) { throw 'SIGN-IN NEEDED: no saved Graph sign-in. Tell the user, then run Setup.ps1 -SignIn.' }
    Import-Module Microsoft.Graph.Authentication -MinimumVersion $script:MinGraph -ErrorAction Stop -WarningAction SilentlyContinue

    # Watchdog: a silent sign-in takes seconds. If it hangs, Windows is showing a window nobody was
    # told about - stop with a clear message instead of leaving the user guessing.
    $limit = 40; if ($env:ENTRA_SKILL_SIGNIN_TIMEOUT) { $limit = [int]$env:ENTRA_SKILL_SIGNIN_TIMEOUT }
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $dog = [powershell]::Create(); $dog.Runspace = $rs
    [void]$dog.AddScript({ param($s)
            Start-Sleep -Seconds $s
            [Console]::Out.WriteLine('SIGN-IN NEEDED: the saved sign-in has expired and Windows wants you to sign in again. No new permissions are involved. Close any open sign-in window, tell the user, then run Setup.ps1 -SignIn.')
            [Console]::Out.Flush(); [Environment]::Exit(3) }).AddArgument($limit)
    [void]$dog.BeginInvoke()
    try {
        $scopes = @($cfg.graphScopes | Where-Object { $_ }); if (-not $scopes) { $scopes = @('User.Read') }
        Connect-MgGraph -Scopes $scopes -TenantId $cfg.tenantId -LoginHint $cfg.account -ContextScope CurrentUser -NoWelcome -WarningAction SilentlyContinue | Out-Null
    }
    catch {
        # No visible window here, so Windows refuses to show one: the silent sign-in was not enough.
        if ("$($_.Exception.Message)" -match 'window handle') { throw 'SIGN-IN NEEDED: the saved sign-in has expired. No new permissions are involved. Tell the user, then run Setup.ps1 -SignIn.' }
        throw
    }
    finally { $dog.Stop(); $dog.Dispose(); $rs.Dispose() }
    $ctx = Get-MgContext
    if (-not $ctx) { throw 'SIGN-IN NEEDED: Graph sign-in not available. Tell the user, then run Setup.ps1 -SignIn.' }
    if ($cfg.account -and $ctx.Account -and ($ctx.Account -ne $cfg.account)) {
        throw "ACCOUNT MISMATCH: Graph is signed in as $($ctx.Account) but setup used $($cfg.account). Tell the user, then run Setup.ps1 -SignIn."
    }
    $script:GraphOk = $true
}

function Get-EsConsentGrant {
    <# Who each granted Graph permission applies to: 'only you', 'whole tenant' or both. Needs Directory.Read.All. #>
    $sp = Invoke-EsGraph -Path 'servicePrincipals' -Filter "appId eq '$script:GraphAppId'" -Select id -Max 1
    if (-not $sp) { return }
    $graph = Invoke-EsGraph -Path 'servicePrincipals' -Filter "appId eq '00000003-0000-0000-c000-000000000000'" -Select id -Max 1
    $me = Invoke-EsGraph -Path 'me' -Select id -Top 0
    $grants = @(Invoke-EsGraph -Path 'oauth2PermissionGrants' -Filter "clientId eq '$($sp.id)' and consentType eq 'AllPrincipals'" -Max 50) +
              @(Invoke-EsGraph -Path 'oauth2PermissionGrants' -Filter "clientId eq '$($sp.id)' and principalId eq '$($me.id)'" -Max 50)
    foreach ($g in $grants) {
        if ($g.resourceId -ne $graph.id) { continue }
        foreach ($s in @("$($g.scope)".Trim() -split '\s+')) {
            if ($s) { [pscustomobject]@{ Scope = $s; AppliesTo = $(if ($g.consentType -eq 'AllPrincipals') { 'whole tenant' } else { 'only you' }) } }
        }
    }
}

function Get-EsAzToken([string]$Resource) {
    if ($script:AzTokens.ContainsKey($Resource)) { return $script:AzTokens[$Resource] }
    $cfg = Get-EsConfig
    $res = $Resource -replace "'", "''"
    $tid = "$($cfg.tenantId)" -replace "'", "''"
    $code = @"
`$ErrorActionPreference='Stop'; `$WarningPreference='SilentlyContinue'; `$ProgressPreference='SilentlyContinue'
`$env:SuppressAzurePowerShellBreakingChangeWarnings='true'
try {
  Import-Module Az.Accounts -MinimumVersion $script:MinAz -WarningAction SilentlyContinue
  if (-not (Get-AzContext)) { [Console]::Out.Write('ESERR:no saved Azure sign-in'); exit 2 }
  `$t = Get-AzAccessToken -ResourceUrl '$res' -TenantId '$tid' -WarningAction SilentlyContinue
  `$s = `$t.Token
  if (`$s -is [securestring]) { `$b=[Runtime.InteropServices.Marshal]::SecureStringToBSTR(`$s); `$s=[Runtime.InteropServices.Marshal]::PtrToStringBSTR(`$b); [Runtime.InteropServices.Marshal]::ZeroFreeBSTR(`$b) }
  [Console]::Out.Write('ESTOK:' + `$s)
} catch { [Console]::Out.Write('ESERR:' + (`$_.Exception.Message -replace '\s+',' ')); exit 1 }
"@
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
    $exe = (Get-Process -Id $PID).Path
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # native stderr is not an error (Windows PowerShell 5.1)
    try { $out = (& $exe -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $enc 2>$null) -join '' } finally { $ErrorActionPreference = $eap }
    if ($out -match 'ESTOK:(\S+)') { $script:AzTokens[$Resource] = $Matches[1]; return $Matches[1] }
    $why = 'no output'; if ($out -match 'ESERR:(.*)') { $why = $Matches[1] }
    throw "SIGN-IN NEEDED: Azure token for $Resource failed ($why). Tell the user, then run Setup.ps1 -Azure."
}

# ---------------------------------------------------------------- errors
function Get-EsErrorText($Err) {
    $msg = "$($Err.Exception.Message)"
    $detail = "$($Err.ErrorDetails.Message)"
    $code = ''
    foreach ($raw in @($detail, $msg)) {
        if ($raw -match '\{') {
            try {
                $j = ($raw.Substring($raw.IndexOf('{'))) | ConvertFrom-Json
                $e = $j.error
                if ($e) {
                    $code = "$($e.code)"; $msg = "$($e.message)"
                    $inner = $e.innererror
                    while ($inner) { if ($inner.message) { $msg = "$msg | $($inner.message)" }; $inner = $inner.innererror }
                    break
                }
            } catch {}
        }
    }
    $hint = ''
    if ($msg -match 'SETUP NEEDED|SIGN-IN NEEDED|ACCOUNT MISMATCH') { $hint = '' }
    elseif ($code -match 'Authorization_RequestDenied|Forbidden' -or $msg -match '\b403\b|Forbidden|UnsupportedUserRole') {
        $hint = ' HINT: a permission or an Entra role is missing. Run Setup.ps1 -Check (no window) to see which. Log Analytics needs Log Analytics Reader on the workspace. A role activated in PIM after sign-in needs Setup.ps1 -SignIn.'
    }
    elseif ($code -match 'InvalidAuthenticationToken' -or $msg -match '\b401\b') { $hint = ' HINT: sign-in expired - tell the user, then run Setup.ps1 -SignIn.' }
    elseif ($msg -match 'consent|AADSTS65001') { $hint = ' HINT: a permission is not approved. Run Setup.ps1 -Consent (prints what would be asked, no window).' }
    $text = ("$code $msg" -replace '\s+', ' ').Trim()
    if ($text.Length -gt 400) { $text = $text.Substring(0, 397) + '...' }
    "$text$hint"
}

# ---------------------------------------------------------------- Graph (read-only)
function Invoke-EsGraphRaw([string]$Method, [string]$Uri, $Body, [hashtable]$Headers) {
    Connect-EsGraph
    for ($i = 1; $i -le 4; $i++) {
        try {
            $p = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject' }
            if ($Headers) { $p.Headers = $Headers }
            if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 8 -Compress); $p.ContentType = 'application/json' }
            return Invoke-MgGraphRequest @p
        }
        catch {
            if ("$($_.Exception.Message) $($_.ErrorDetails.Message)" -match '429|TooManyRequests|throttl' -and $i -lt 4) { Start-Sleep -Seconds (5 * $i); continue }
            throw
        }
    }
}

function ConvertTo-EsGraphUri([string]$Path) {
    if ($Path -match '^https://graph\.microsoft\.com/') { return $Path }
    $p = $Path.TrimStart('/')
    if ($p -notmatch '^(v1\.0|beta)/') { $p = "v1.0/$p" }
    "https://graph.microsoft.com/$p"
}

function Invoke-EsGraph {
    <# GET a Graph collection or object. Filtering happens server-side; paging stops at -Max. #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,  # 'users', '/beta/auditLogs/signIns', or a full Graph URL
        [string]$Filter,
        [string[]]$Select,
        [string]$Expand,
        [string]$OrderBy,
        [string]$Search,
        [int]$Top = 100,
        [int]$Max = 500,
        [switch]$Advanced      # ConsistencyLevel: eventual + $count (needed for advanced filters/$search)
    )
    $uri = ConvertTo-EsGraphUri $Path
    $q = @()
    if ($Filter)  { $q += '$filter='  + [uri]::EscapeDataString($Filter) }
    if ($Select)  { $q += '$select='  + [uri]::EscapeDataString(($Select -join ',')) }
    if ($Expand)  { $q += '$expand='  + [uri]::EscapeDataString($Expand) }
    if ($OrderBy) { $q += '$orderby=' + [uri]::EscapeDataString($OrderBy) }
    if ($Search)  { $q += '$search='  + [uri]::EscapeDataString($Search) }
    if ($Top -gt 0 -and $uri -notmatch '[?&]\$top=') { $q += '$top=' + [Math]::Min($Top, $Max) }
    if ($Advanced) { $q += '$count=true' }
    if ($q.Count) { $uri += $(if ($uri.Contains('?')) { '&' } else { '?' }) + ($q -join '&') }
    $h = $null; if ($Advanced -or $Search) { $h = @{ ConsistencyLevel = 'eventual' } }

    $n = 0
    while ($uri) {
        $r = Invoke-EsGraphRaw 'GET' $uri $null $h
        if ($null -eq $r) { return }
        if (-not ($r.PSObject.Properties.Name -contains 'value')) { return $r }   # single object
        foreach ($item in @($r.value)) {
            if ($n -ge $Max) { break }
            $item; $n++
        }
        $uri = $r.'@odata.nextLink'
        if ($n -ge $Max) {
            if ($uri) { Write-Warning "Graph result capped at $Max rows - narrow the filter or raise -Max." }
            break
        }
    }
}

function Invoke-EsGraphBatch {
    <# Many small GETs in Graph JSON batches of 20. Input: relative paths ('users/{id}/manager').
       Output per request: Id (index), Path, Status, Body. #>
    param([Parameter(Mandatory = $true)][string[]]$Paths, [switch]$Beta)
    $ver = $(if ($Beta) { 'beta' } else { 'v1.0' })
    for ($s = 0; $s -lt $Paths.Count; $s += 20) {
        $chunk = @($Paths[$s..([Math]::Min($s + 19, $Paths.Count - 1))])
        $reqs = @(); for ($i = 0; $i -lt $chunk.Count; $i++) { $reqs += @{ id = "$($s + $i)"; method = 'GET'; url = '/' + $chunk[$i].TrimStart('/') } }
        $resp = Invoke-EsGraphRaw 'POST' "https://graph.microsoft.com/$ver/`$batch" @{ requests = $reqs } $null
        foreach ($x in @($resp.responses | Sort-Object { [int]$_.id })) {
            [pscustomobject]@{ Id = [int]$x.id; Path = $Paths[[int]$x.id]; Status = $x.status; Body = $x.body }
        }
    }
}

function Resolve-EsName {
    <# GUIDs -> display names (users/groups/SPs/roles/apps) in one call per 1000 ids. Returns a hashtable. #>
    param([Parameter(Mandatory = $true)][string[]]$Ids)
    $map = @{}
    $ids = @($Ids | Where-Object { $_ -match '^[0-9a-fA-F-]{36}$' } | Sort-Object -Unique)
    for ($s = 0; $s -lt $ids.Count; $s += 1000) {
        $chunk = @($ids[$s..([Math]::Min($s + 999, $ids.Count - 1))])
        $r = Invoke-EsGraphRaw 'POST' 'https://graph.microsoft.com/v1.0/directoryObjects/getByIds' @{ ids = $chunk } $null
        foreach ($o in @($r.value)) {
            $name = $o.displayName; if ($o.userPrincipalName) { $name = "$name <$($o.userPrincipalName)>" }
            $map[$o.id] = $name
        }
    }
    $map
}

# ---------------------------------------------------------------- KQL (Log Analytics / ADX, read-only)
function Invoke-EsKql {
    <# Runs one KQL query. Put the time filter and summarize/take IN the query. Rows -> objects. #>
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [ValidateSet('LA', 'ADX')][string]$Target = 'LA',
        [string]$Timespan,          # optional ISO-8601 duration for LA, e.g. P30D (query filter still recommended)
        [int]$MaxRows = 500
    )
    if ($Query.TrimStart().StartsWith('.')) { throw 'Control commands are not allowed - this skill is read-only.' }
    $cfg = Get-EsConfig
    try {
        if ($Target -eq 'LA') {
            if (-not $cfg.workspaceId) { throw 'SETUP NEEDED: no Log Analytics workspace configured. Run Setup.ps1 -Workspaces, then Setup.ps1 -WorkspaceId <id>.' }
            $tok = Get-EsAzToken 'https://api.loganalytics.io'
            $body = @{ query = $Query }; if ($Timespan) { $body.timespan = $Timespan }
            $r = Invoke-RestMethod -Method Post -Uri "https://api.loganalytics.io/v1/workspaces/$($cfg.workspaceId)/query" `
                -Headers @{ Authorization = "Bearer $tok"; Prefer = 'wait=180' } -ContentType 'application/json' -Body ($body | ConvertTo-Json -Compress)
            $t = @($r.tables)[0]; $cols = @($t.columns | ForEach-Object { $_.name }); $rows = @($t.rows)
        }
        else {
            if (-not $cfg.adx -or -not $cfg.adx.clusterUri) { throw 'SETUP NEEDED: no ADX cluster configured. Run Setup.ps1 -AdxClusterUri <uri> -AdxDatabase <db>.' }
            $cluster = "$($cfg.adx.clusterUri)".TrimEnd('/')
            $tok = Get-EsAzToken $cluster
            $r = Invoke-RestMethod -Method Post -Uri "$cluster/v1/rest/query" -Headers @{ Authorization = "Bearer $tok" } `
                -ContentType 'application/json; charset=utf-8' -Body (@{ db = $cfg.adx.database; csl = $Query } | ConvertTo-Json -Compress)
            $t = @($r.Tables)[0]; $cols = @($t.Columns | ForEach-Object { $_.ColumnName }); $rows = @($t.Rows)
        }
    }
    catch {
        if ("$($_.Exception.Message)" -match '^(SETUP|SIGN-IN) NEEDED') { throw }
        throw ('KQL ' + (Get-EsErrorText $_))
    }
    if ($rows.Count -gt $MaxRows) { Write-Warning "KQL returned $($rows.Count) rows; keeping $MaxRows. Aggregate in the query (summarize/take)." }
    foreach ($row in @($rows | Select-Object -First $MaxRows)) {
        $o = [ordered]@{}
        $vals = @($row)
        for ($i = 0; $i -lt $cols.Count; $i++) { $o[$cols[$i]] = $vals[$i] }
        [pscustomobject]$o
    }
}

# ---------------------------------------------------------------- compact output
function ConvertTo-EsLocal($v) {
    if ($v -is [DateTimeOffset]) { return $v.LocalDateTime }
    if ($v -is [datetime]) {
        if ($v.Kind -eq [DateTimeKind]::Unspecified) { $v = [datetime]::SpecifyKind($v, [DateTimeKind]::Utc) }
        return $v.ToLocalTime()
    }
    if ($v -is [string] -and $v -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$') { return ([DateTimeOffset]::Parse($v, [Globalization.CultureInfo]::InvariantCulture)).LocalDateTime }
    $v
}

function Get-EsValue($Obj, [string]$Path) {
    $v = $Obj
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $v) { return $null }
        if ($v -is [System.Collections.IDictionary]) { $v = $v[$part] } else { $v = $v.$part }
    }
    $v
}

function Format-EsValue($v, [int]$Width = 60) {
    if ($null -eq $v) { return '' }
    $v = ConvertTo-EsLocal $v
    if ($v -is [datetime]) { $s = $v.ToString('yyyy-MM-dd HH:mm') }
    elseif ($v -is [string]) { $s = $v }
    elseif ($v -is [System.Collections.IDictionary] -or $v -is [System.Management.Automation.PSCustomObject]) { $s = ($v | ConvertTo-Json -Depth 4 -Compress) }
    elseif ($v -is [System.Collections.IEnumerable]) { $s = (@($v | ForEach-Object { Format-EsValue $_ $Width }) -join ',') }
    else { $s = "$v" }
    $s = ($s -replace '\s+', ' ') -replace '\|', '/'
    if ($s.Length -gt $Width) { $s = $s.Substring(0, $Width - 3) + '...' }
    $s
}

function Out-EsTable {
    <# Pipe-separated rows, local times, truncated cells, row cap. Dotted paths allowed: -Property 'initiatedBy.user.userPrincipalName'. #>
    param([Parameter(ValueFromPipeline = $true)]$InputObject, [string[]]$Property, [int]$Max = 50, [int]$Width = 60)
    begin { $rows = New-Object System.Collections.Generic.List[object] }
    process { if ($null -ne $InputObject) { $rows.Add($InputObject) } }
    end {
        if ($rows.Count -eq 0) { return '(0 rows)' }
        if (-not $Property) {
            $first = $rows[0]
            if ($first -is [System.Collections.IDictionary]) { $Property = @($first.Keys) }
            else { $Property = @($first.PSObject.Properties | Where-Object { $_.Name -notmatch '^@odata' } | ForEach-Object { $_.Name }) }
        }
        ($Property -join ' | ')
        foreach ($r in @($rows | Select-Object -First $Max)) {
            (@($Property | ForEach-Object { Format-EsValue (Get-EsValue $r $_) $Width }) -join ' | ')
        }
        if ($rows.Count -gt $Max) { "(+$($rows.Count - $Max) more rows - aggregate or narrow)" }
    }
}

function Get-EsCounts {
    <# 'a 12; b 3; +4 more' #>
    param([Parameter(ValueFromPipeline = $true)]$InputObject, [int]$Max = 8)
    begin { $vals = New-Object System.Collections.Generic.List[string] }
    process { if ("$InputObject" -ne '') { $vals.Add("$InputObject") } }
    end {
        $g = @($vals | Group-Object | Sort-Object Count -Descending)
        if ($g.Count -eq 0) { return '-' }
        $s = (@($g | Select-Object -First $Max | ForEach-Object { "$($_.Name) $($_.Count)" })) -join '; '
        if ($g.Count -gt $Max) { $s += "; +$($g.Count - $Max) more" }
        $s
    }
}

function Add-EsFlat($obj, [string]$path, [hashtable]$map) {
    if ($null -eq $obj) { $map[$path] = ''; return }
    if ($obj -is [string]) {
        $t = $obj.Trim()
        if ($t.StartsWith('{') -or $t.StartsWith('[') -or $t.StartsWith('"')) {
            try { $parsed = ConvertFrom-Json $t } catch { $parsed = $null }
            if ($null -ne $parsed -and -not ($parsed -is [string] -and $parsed -eq $obj)) { Add-EsFlat $parsed $path $map; return }
        }
        $map[$path] = $obj; return
    }
    if ($obj -is [System.Management.Automation.PSCustomObject] -or $obj -is [System.Collections.IDictionary]) {
        $props = $(if ($obj -is [System.Collections.IDictionary]) { @($obj.Keys | ForEach-Object { @{ Name = $_; Value = $obj[$_] } }) } else { @($obj.PSObject.Properties | ForEach-Object { @{ Name = $_.Name; Value = $_.Value } }) })
        foreach ($p in $props) { Add-EsFlat $p.Value $(if ($path) { "$path.$($p.Name)" } else { $p.Name }) $map }
        return
    }
    if ($obj -is [System.Collections.IEnumerable]) {
        $items = @($obj)
        if (@($items | Where-Object { $_ -is [System.Management.Automation.PSCustomObject] -or $_ -is [System.Collections.IDictionary] }).Count -eq 0) {
            $map[$path] = [string[]]@($items | ForEach-Object { "$_" } | Where-Object { $_ -ne '' } | Sort-Object); return
        }
        for ($i = 0; $i -lt $items.Count; $i++) { Add-EsFlat $items[$i] "$path[$i]" $map }
        return
    }
    $map[$path] = "$obj"
}

function Compare-EsJson {
    <# Old vs new (JSON strings or objects) -> only changed leaf paths; arrays as +added -removed. #>
    param($Old, $New, [string]$Name = 'value', [int]$Max = 15)
    $o = @{}; $n = @{}; Add-EsFlat $Old '' $o; Add-EsFlat $New '' $n
    $hasOld = @($o.Values | Where-Object { "$_" -ne '' }).Count -gt 0
    $hasNew = @($n.Values | Where-Object { "$_" -ne '' }).Count -gt 0
    if (-not $hasOld -and $hasNew -and $n.Count -gt 3) { return "${Name}: (created)" }
    if ($hasOld -and -not $hasNew -and $o.Count -gt 3) { return "${Name}: (deleted)" }
    $lines = @()
    foreach ($k in @(@($o.Keys) + @($n.Keys) | Sort-Object -Unique | Where-Object { $_ -notmatch 'DateTime$' })) {
        $a = $o[$k]; $b = $n[$k]
        if ("$a" -eq "$b") { continue }
        $label = $(if ($k) { $k } else { $Name })
        if ($a -is [array] -or $b -is [array]) {
            $aa = @($a | Where-Object { $_ }); $bb = @($b | Where-Object { $_ })
            $add = @($bb | Where-Object { $aa -notcontains $_ }); $rem = @($aa | Where-Object { $bb -notcontains $_ })
            $parts = @(); if ($add.Count) { $parts += '+' + ($add -join ',') }; if ($rem.Count) { $parts += '-' + ($rem -join ',') }
            $lines += "${label}: $(Format-EsValue ($parts -join ' ') 120)"
        }
        else { $lines += "${label}: $(Format-EsValue "$a" 60) -> $(Format-EsValue "$b" 60)" }
    }
    if ($lines.Count -gt $Max) { $lines = @($lines | Select-Object -First $Max) + "(+$($lines.Count - $Max) more changes)" }
    $lines
}

function Show-EsInfo {
    $c = Get-EsConfig
    "Account: $($c.account) | tenant: $($c.tenantId) | setup: $($c.setupDate)"
    "Graph permissions in use: $(@($c.graphScopes) -join ', ')"
    if ($c.workspaceId) {
        "Log Analytics: $($c.workspaceName) ($($c.workspaceId))"
        if ($c.tables) { 'Tables (data from -> to, GB in window):'; @($c.tables) | Out-EsTable -Property name, from, to, gb -Max 40 }
        # Gaps lead to wrong "never used" answers, so spell them out with the way around them.
        $instead = [ordered]@{
            SigninLogs                      = 'Graph auditLogs/signIns (30 days)'
            AADNonInteractiveUserSignInLogs = 'Graph signInActivity for last use; beta auditLogs/signIns for one user or app (30 days)'
            AADServicePrincipalSignInLogs   = 'Graph beta reports/servicePrincipalSignInActivities for last use'
            AuditLogs                       = 'Graph auditLogs/directoryAudits (30 days)'
        }
        $newest = (@($c.tables) | ForEach-Object { $_.to } | Sort-Object | Select-Object -Last 1)
        foreach ($n in $instead.Keys) {
            $t = @($c.tables | Where-Object { $_.name -eq $n }) | Select-Object -First 1
            if (-not $t) { "GAP: $n is not in this workspace -> $($instead[$n])" }
            elseif ($newest -and $t.to -and ([datetime]$newest - [datetime]$t.to).TotalDays -gt 2) { "GAP: $n has no data after $($t.to) -> $($instead[$n])" }
        }
    } else { 'Log Analytics: not configured' }
    if ($c.adx -and $c.adx.clusterUri) { "ADX: $($c.adx.clusterUri) / $($c.adx.database)" } else { 'ADX: not configured' }
}

Export-ModuleMember -Function Get-EsMinVersion, Get-EsConfig, Save-EsConfig, Get-EsPermission, Test-EsGraphSignIn, Get-EsAuthRecordPath,
    Get-EsConsentGrant, Get-EsErrorText, Invoke-EsGraph, Invoke-EsGraphBatch, Resolve-EsName, Invoke-EsKql,
    ConvertTo-EsLocal, Get-EsValue, Format-EsValue, Out-EsTable, Get-EsCounts, Compare-EsJson, Show-EsInfo
