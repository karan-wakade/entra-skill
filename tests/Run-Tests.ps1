<#
Offline tests: no network, no sign-in, no windows. Uses fake modules and a temporary profile,
so your real settings and sign-ins are not touched. Works in Windows PowerShell 5.1 and PowerShell 7.
  powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File tests\Run-Tests.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$exe = (Get-Process -Id $PID).Path
$tmp = Join-Path ([IO.Path]::GetTempPath()) "entra-skill-test-$PID"
$saved = @{}
foreach ($n in 'PSModulePath', 'LOCALAPPDATA', 'ENTRA_SKILL_TEST_MGDIR', 'ES_MOCK', 'ES_MOCK_403', 'ES_MOCK_KQLERR', 'ES_MOCK_HANG', 'ENTRA_SKILL_SIGNIN_TIMEOUT') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$script:pass = 0; $script:fail = 0
function Get-RealProfile {
    # Fingerprint of the user's real Graph sign-in files and skill settings (names, sizes, times - no contents).
    foreach ($d in (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.mg'), $(if ($saved['LOCALAPPDATA']) { Join-Path $saved['LOCALAPPDATA'] 'entra-skill' })) {
        if ($d -and (Test-Path $d)) { Get-ChildItem $d -Recurse -File | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" } } else { "$d absent" }
    }
}
$before = @(Get-RealProfile) -join "`n"

function Reset-World($OnConsent = 'user', [string[]]$Scopes = @()) {
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    foreach ($d in 'state', 'home', 'local') { [void](New-Item -ItemType Directory (Join-Path $tmp $d) -Force) }
    $env:ES_MOCK = Join-Path $tmp 'state'; $env:LOCALAPPDATA = Join-Path $tmp 'local'
    $env:ENTRA_SKILL_TEST_MGDIR = Join-Path $tmp 'home'
    foreach ($n in 'ES_MOCK_403', 'ES_MOCK_KQLERR', 'ES_MOCK_HANG', 'ENTRA_SKILL_SIGNIN_TIMEOUT') { [Environment]::SetEnvironmentVariable($n, $null) }
    @{ picker = 'alex@contoso.com'; scopes = $Scopes; tenantWide = @(); onConsent = $OnConsent } | ConvertTo-Json | Set-Content (Join-Path $env:ES_MOCK 'granted.json')
}
function Invoke-Tool([string]$Script, [string]$ToolArgs, [string]$InputText) {
    $f = Join-Path $tmp 'invoke.ps1'
    Set-Content $f "`$ProgressPreference='SilentlyContinue'; . '$root/tests/mocks/rest.ps1'; & '$root/scripts/$Script' $ToolArgs; exit `$LASTEXITCODE"
    # Start it the way a desktop app does: no visible console window.
    $si = New-Object Diagnostics.ProcessStartInfo $exe, "-NoProfile -ExecutionPolicy Bypass -File `"$f`""
    $si.UseShellExecute = $false; $si.CreateNoWindow = $true
    $si.RedirectStandardInput = $true; $si.RedirectStandardOutput = $true; $si.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($si)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if ($InputText) { $b = [Text.Encoding]::ASCII.GetBytes($InputText); $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.BaseStream.Flush() }
    $p.StandardInput.Close(); $p.WaitForExit()
    $script:code = $p.ExitCode
    $script:out = (($o.Result + $e.Result) -replace "`r", '').Trim()
}
function Get-Windows { $f = Join-Path $env:ES_MOCK 'windows.log'; if (Test-Path $f) { @(Get-Content $f) } else { @() } }
function Clear-Windows { $f = Join-Path $env:ES_MOCK 'windows.log'; if (Test-Path $f) { Remove-Item $f } }
function Assert([string]$Name, $Ok) {
    if ($Ok) { $script:pass++; "  ok    $Name" } else { $script:fail++; "  FAIL  $Name"; ($script:out -split "`n" | Select-Object -First 15 | ForEach-Object { "        | $_" }); "        windows: $(@(Get-Windows) -join ' ; ')" }
}
function Complete-Setup { Invoke-Tool Setup.ps1 '-SignIn -Go'; Invoke-Tool Setup.ps1 '-Consent -Go'; Invoke-Tool Setup.ps1 '-Azure -Go'; Invoke-Tool Setup.ps1 '-WorkspaceId 00000000-0000-0000-0000-000000000000'; Clear-Windows }

try {
    $env:PSModulePath = (Join-Path $PSScriptRoot 'mocks-old') + [IO.Path]::PathSeparator + (Join-Path $PSScriptRoot 'mocks') + [IO.Path]::PathSeparator + $(if ($PSVersionTable.PSEdition -eq 'Core') { Join-Path $PSHOME 'Modules' } else { "$env:SystemRoot\System32\WindowsPowerShell\v1.0\Modules" })
    "PowerShell $($PSVersionTable.PSVersion)"

    'Before setup'
    Reset-World
    Invoke-Tool Run.ps1 "-Graph 'users'"; Assert 'run stops with SETUP NEEDED, no window' ($out -match 'SETUP NEEDED' -and $code -eq 1 -and -not (Get-Windows))
    Invoke-Tool Setup.ps1 ''; Assert 'check needs no window and points to sign-in' ($out -match 'NEXT: Setup.ps1 -SignIn' -and -not (Get-Windows))

    'Sign-in and consent'
    Invoke-Tool Setup.ps1 '-SignIn'; Assert 'sign-in preview opens nothing' ($out -match 'WINDOW AHEAD' -and -not (Get-Windows))
    Invoke-Tool Setup.ps1 '-SignIn -Go'; Assert 'sign-in opens one window and asks for no permissions' ((@(Get-Windows) -join ';') -eq 'SIGNIN alex@contoso.com' -and $out -match 'NEXT: Setup.ps1 -Consent')
    Clear-Windows
    Invoke-Tool Setup.ps1 '-Consent'; Assert 'consent preview names each permission, opens nothing' ($out -match 'AuditLog\.Read\.All' -and $out -match 'Directory\.Read\.All' -and $out -match 'Policy\.Read\.All' -and $out -match 'UNTICKED' -and -not (Get-Windows))
    Assert 'optional permissions are not asked for by default' ($out -notmatch 'RoleManagement|IdentityRisky')
    Invoke-Tool Setup.ps1 '-Consent -Go'; Assert 'consent window lists exactly the announced permissions' ((@(Get-Windows) -join ';') -eq 'CONSENT AuditLog.Read.All,Directory.Read.All,Policy.Read.All')
    Assert 'reads back that approval is for this user only' ($out -match 'Policy\.Read\.All - applies to: only you' -and $out -notmatch 'WARNING')
    Clear-Windows
    Invoke-Tool Setup.ps1 '-Consent -Go'; Assert 'second consent run opens nothing' ($out -match 'No window needed' -and -not (Get-Windows))
    Invoke-Tool Setup.ps1 '-Consent -Add pim'; Assert 'adding pim asks only for the PIM permission' ($out -match 'asks for 1 read-only' -and $out -match 'RoleManagement\.Read\.Directory')
    Invoke-Tool Setup.ps1 '-Consent -Add User.ReadWrite.All'; Assert 'write permissions are refused' ($code -eq 1 -and $out -match 'only asks for read')

    'Consent edge cases'
    Reset-World tenant; Invoke-Tool Setup.ps1 '-SignIn -Go'; Invoke-Tool Setup.ps1 '-Consent -Go'; Assert 'warns if approved for the whole tenant' ($out -match 'WARNING: approved for the WHOLE TENANT')
    Reset-World deny; Invoke-Tool Setup.ps1 '-SignIn -Go'; Invoke-Tool Setup.ps1 '-Consent -Go'; Assert 'declined consent is reported' ($code -eq 1 -and $out -match 'not approved')
    Clear-Windows; Invoke-Tool Run.ps1 "-Graph 'users'"; Assert 'after declining, runs do NOT ask again' (-not (@(Get-Windows) -match 'CONSENT'))
    Reset-World user @('AuditLog.Read.All', 'Directory.Read.All', 'Policy.Read.All', 'Mail.ReadWrite'); Invoke-Tool Setup.ps1 '-SignIn -Go'; Assert 'existing approvals are detected, consent skipped' ($out -match 'NEXT: Setup.ps1 -Azure' -and $out -match '1 write permission')
    $c = Get-Content (Join-Path $env:LOCALAPPDATA 'entra-skill/config.json') -Raw | ConvertFrom-Json; Assert 'existing write permissions are never requested' (@($c.graphScopes) -notcontains 'Mail.ReadWrite')

    'Azure and workspace'
    Clear-Windows
    Invoke-Tool Setup.ps1 '-Azure'; Assert 'azure preview opens nothing' ($out -match 'WINDOW AHEAD' -and -not (Get-Windows))
    Invoke-Tool Setup.ps1 '-Azure -Go'; Assert 'azure sign-in uses the same account' ((@(Get-Windows) -join ';') -eq 'AZURE alex@contoso.com')
    Clear-Windows
    Invoke-Tool Setup.ps1 '-Workspaces'; Assert 'lists workspaces' ($out -match 'law-identity \| 0000')
    Invoke-Tool Setup.ps1 '-WorkspaceId 00000000-0000-0000-0000-000000000000'; Assert 'workspace saved with table inventory' ($out -match 'workspace: law-identity' -and $out -match 'SigninLogs \| 2026')
    $env:ES_MOCK_KQLERR = '1'; Invoke-Tool Setup.ps1 '-WorkspaceId 00000000-0000-0000-0000-000000000000'; $env:ES_MOCK_KQLERR = $null; Assert 'unreadable workspace is not saved' ($code -eq 1 -and (Get-Content (Join-Path $env:LOCALAPPDATA 'entra-skill/config.json') -Raw) -match 'law-identity')
    Invoke-Tool Setup.ps1 ''; Assert 'check reports ready' ($out -match 'NEXT: nothing - ready')

    'Runs after setup'
    Reset-World; Complete-Setup
    Invoke-Tool Run.ps1 '-Info'; Assert 'info' ($out -match 'law-identity' -and $out -match 'AuditLogs')
    Assert 'info flags missing tables with the Graph alternative' ($out -match 'GAP: AADNonInteractiveUserSignInLogs is not in this workspace -> Graph signInActivity' -and $out -notmatch 'GAP: AuditLogs')
    $cf = Join-Path $env:LOCALAPPDATA 'entra-skill/config.json'; $raw = Get-Content $cf -Raw
    $j = $raw | ConvertFrom-Json; $j.tables[0].to = '2026-10-02 00:00'; $j | ConvertTo-Json -Depth 6 | Set-Content $cf
    Invoke-Tool Run.ps1 '-Info'; Assert 'info flags a table that stopped receiving data' ($out -match 'GAP: AuditLogs has no data after 2026-10-02'); Set-Content $cf $raw
    Invoke-Tool Run.ps1 "-Graph 'users?`$select=displayName,when'"; Assert 'graph pages and renders a table' ($out -match 'displayName \| when' -and $out -match 'User 3')
    Invoke-Tool Run.ps1 "-Kql 'SigninLogs | summarize count() by ResultType'"; Assert 'kql table' ($out -match '53003 \| 3')
    Invoke-Tool Run.ps1 "-Kql 'one row'"; Assert 'kql single row' ($out -match 'user: pat@contoso.com' -and $out -match 'n: 7')
    Invoke-Tool Run.ps1 "-Kql 'no rows'"; Assert 'kql empty result' ($out -match 'no output|0 rows' -and $code -eq 0)
    $task = @'
$items = Invoke-EsGraph -Path 'identity/conditionalAccess/namedLocations' -Select id,displayName
$used = Invoke-EsKql -Query 'SigninLogs | summarize hits=count() by networkNames'
"Unused: " + (@($items | Where-Object { @($used.name) -notcontains $_.displayName } | ForEach-Object displayName) -join '; ')
Invoke-EsGraphBatch -Paths 'users/u1/manager','users/u2/manager' | Select-Object Path, Status
Resolve-EsName -Ids '00000000-0000-0000-0000-000000000000'
Compare-EsJson -Old '{"state":"enabled","g":["g1"]}' -New '{"state":"disabled","g":["g1","g2"]}'
'@
    Invoke-Tool Run.ps1 '-Stdin' $task; Assert 'multi-step task from stdin' ($out -match 'Unused: Old DC' -and $out -match 'u2/manager \| 200' -and $out -match 'Pat Lee' -and $out -match 'state: enabled -> disabled' -and $out -match 'g: \+g2')
    $f = Join-Path $tmp 'task.ps1'; Set-Content $f $task; Invoke-Tool Run.ps1 "-Script '$f'"; Assert 'multi-step task from file' ($out -match 'Unused: Old DC')
    Assert 'NO window in any run after setup' (-not (Get-Windows))
    Invoke-Tool Run.ps1 "-Stdin -MaxChars 200" "1..50 | ForEach-Object { [pscustomobject]@{ n = `$_; t = 'x' * 30 } }"; Assert 'output cap' ($out -match 'OUTPUT TRUNCATED')

    'Safety and errors'
    Invoke-Tool Run.ps1 '-Stdin' "Invoke-MgGraphRequest -Method DELETE -Uri 'x'"; Assert 'blocks direct Graph writes' ($code -eq 1 -and $out -match 'BLOCKED')
    Invoke-Tool Run.ps1 '-Stdin' "if (`$true) { & { Connect-MgGraph -Scopes User.ReadWrite.All } }"; Assert 'blocks Connect- (nested)' ($out -match 'BLOCKED' -and -not (Get-Windows))
    Invoke-Tool Run.ps1 "-Kql '.drop table X'"; Assert 'refuses KQL control commands' ($out -match 'read-only')
    $env:ES_MOCK_KQLERR = '1'; Invoke-Tool Run.ps1 "-Kql 'bad'"; Assert 'kql error is one useful line' ($out -match 'NoSuchCol' -and ($out -split "`n").Count -le 2); $env:ES_MOCK_KQLERR = $null
    $env:ES_MOCK_403 = '1'; Invoke-Tool Run.ps1 "-Graph 'users'"; Assert '403 points to -Check' ($out -match 'Setup.ps1 -Check'); $env:ES_MOCK_403 = $null
    $env:ES_MOCK_HANG = '1'; $env:ENTRA_SKILL_SIGNIN_TIMEOUT = '3'; $t = Get-Date; Invoke-Tool Run.ps1 "-Graph 'users'"; Assert 'unexpected window: stops and explains instead of hanging' ($out -match 'SIGN-IN NEEDED' -and $code -eq 3 -and ((Get-Date) - $t).TotalSeconds -lt 30); $env:ES_MOCK_HANG = $null
    if ($env:OS -eq 'Windows_NT') {
        Get-ChildItem $env:ENTRA_SKILL_TEST_MGDIR -File | Set-Content -Value '{"username":"alex@contoso.com"}'
        $st = Get-Content (Join-Path $env:ES_MOCK 'granted.json') -Raw | ConvertFrom-Json; $keep = $st.scopes; $st.scopes = @(); $st | ConvertTo-Json | Set-Content (Join-Path $env:ES_MOCK 'granted.json')
        Invoke-Tool Run.ps1 "-Graph 'users'"; Assert 'window needed but impossible: says SIGN-IN NEEDED' ($out -match 'SIGN-IN NEEDED' -and $out -notmatch 'window handle')
        $st.scopes = $keep; $st | ConvertTo-Json | Set-Content (Join-Path $env:ES_MOCK 'granted.json')
    }
    Invoke-Tool Setup.ps1 '-SignOut'; Invoke-Tool Run.ps1 "-Graph 'users'"; Assert 'sign-out removes everything' ($out -match 'SETUP NEEDED' -and -not (Get-ChildItem $env:ENTRA_SKILL_TEST_MGDIR -File))

    'Isolation'
    Assert 'your real sign-in and settings were not touched' ((@(Get-RealProfile) -join "`n") -eq $before)

    'Shareable'
    Invoke-Tool Test-Shareable.ps1 ''; Assert 'no tenant data in the folder' ($code -eq 0 -and $out -match 'Clean')
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
"$script:pass passed, $script:fail failed"
if ($script:fail) { exit 1 }
