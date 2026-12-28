<#
Installs the real modules (current user) and checks that the parameters this skill uses exist and that
Setup.ps1 / Run.ps1 work with them up to the point where a sign-in would be needed. Never signs in.
Meant for GitHub Actions; harmless on a normal machine.
#>
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$root = Split-Path $PSScriptRoot -Parent; $bad = 0
function Assert([string]$Name, $Ok) { if ($Ok) { "  ok    $Name" } else { "  FAIL  $Name"; $script:bad++ } }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
if (-not (Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue)) { [void](Install-PackageProvider NuGet -Scope CurrentUser -Force) }
foreach ($m in 'Microsoft.Graph.Authentication', 'Az.Accounts') { Install-Module $m -Scope CurrentUser -Force -AllowClobber; "$m $((Get-Module -ListAvailable $m | Sort-Object Version -Descending | Select-Object -First 1).Version)" }
$want = @{
    'Microsoft.Graph.Authentication' = @{ 'Connect-MgGraph' = 'Scopes,TenantId,LoginHint,ContextScope,NoWelcome'; 'Invoke-MgGraphRequest' = 'Method,Uri,Body,Headers,ContentType,OutputType'; 'Get-MgContext' = '' }
    'Az.Accounts' = @{ 'Connect-AzAccount' = 'Tenant,AccountId'; 'Get-AzAccessToken' = 'ResourceUrl,TenantId'; 'Update-AzConfig' = 'LoginExperienceV2,Scope'; 'Invoke-AzRestMethod' = 'Method,Path,Payload'; 'Get-AzContext' = ''; 'Disconnect-AzAccount' = 'Username' }
}
foreach ($m in $want.Keys) {
    foreach ($c in $want[$m].Keys) {
        # Separate process per module: the two must never share one.
        $r = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -OutputFormat Text -Command "Import-Module $m; (Get-Command $c).Parameters.Keys -join ','"
        $missing = @($want[$m][$c] -split ',' | Where-Object { $_ -and ("$r" -split ',') -notcontains $_ })
        Assert "$c$(if ($missing) { " is missing: $($missing -join ', ')" })" ($r -and -not $missing)
    }
}
$env:LOCALAPPDATA = Join-Path ([IO.Path]::GetTempPath()) "entra-skill-real-$PID"; [void](New-Item -ItemType Directory $env:LOCALAPPDATA -Force)
function Invoke-Tool([string[]]$ToolArgs) { $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; try { (& (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy RemoteSigned -File @ToolArgs 2>&1 | ForEach-Object { "$_" }) -join "`n" } finally { $ErrorActionPreference = $eap } }
$o = Invoke-Tool "$root\scripts\Setup.ps1", '-Check'; $o
Assert 'Setup -Check finds the real modules' ($o -match 'Authentication: [\d.]+ OK' -and $o -match 'Az\.Accounts: [\d.]+ OK' -and $o -match 'NEXT: Setup.ps1 -SignIn')
$o = Invoke-Tool "$root\scripts\Setup.ps1", '-SignIn'; Assert 'Setup -SignIn previews with the real module' ($o -match 'WINDOW AHEAD')
$cfg = @{ tenantId = '00000000-0000-0000-0000-000000000000'; account = 'alex@contoso.com'; graphScopes = @('Policy.Read.All'); workspaceId = '00000000-0000-0000-0000-000000000000' }
[void](New-Item -ItemType Directory "$env:LOCALAPPDATA\entra-skill" -Force); $cfg | ConvertTo-Json | Set-Content "$env:LOCALAPPDATA\entra-skill\config.json"
$o = Invoke-Tool "$root\scripts\Setup.ps1", '-Consent'; Assert 'Setup -Consent previews only what is missing' ($o -match 'asks for 2 read-only')
$o = Invoke-Tool "$root\scripts\Setup.ps1", '-Azure'; Assert 'real Az: no saved sign-in is detected, no window' ($o -match 'WINDOW AHEAD')
$o = Invoke-Tool "$root\scripts\Run.ps1", '-Graph', 'users'; Assert 'Run without saved Graph sign-in stops, no window' ($o -match 'SIGN-IN NEEDED')
$o = Invoke-Tool "$root\scripts\Run.ps1", '-Kql', 'print 1'; $o; Assert 'Run without saved Azure sign-in stops, no window' ($o -match 'SIGN-IN NEEDED')
Remove-Item $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue
if ($bad) { "$bad failed"; exit 1 } else { 'all ok' }
