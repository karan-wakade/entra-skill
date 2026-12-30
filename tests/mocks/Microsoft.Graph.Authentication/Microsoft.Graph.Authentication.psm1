# Offline stand-in. Models how the real SDK decides whether a window opens:
#   no auth record for the account  -> sign-in window
#   a requested scope isn't granted -> consent window
#   on Windows, a window without a visible parent console -> "A window handle must be configured"
# State lives in $env:ES_MOCK (granted.json, windows.log). Every "window" is logged with its exact scopes.
$script:Ctx = $null
$S = $env:ES_MOCK
function Get-State { Get-Content "$S/granted.json" -Raw | ConvertFrom-Json }
if ($env:OS -eq 'Windows_NT') { Add-Type -Namespace EsMock -Name Win -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();' }
function Write-Window($t) {
    if ($env:OS -eq 'Windows_NT' -and [EsMock.Win]::GetConsoleWindow() -eq [IntPtr]::Zero) { throw 'InteractiveBrowserCredential authentication failed: A window handle must be configured. See https://aka.ms/msal-net-wam#parent-window-handles' }
    Add-Content "$S/windows.log" $t
}
function Get-RecordPath($hint) {
    $d = $env:ENTRA_SKILL_TEST_MGDIR; if (-not $d) { throw 'test folder not set - refusing to touch the real profile' }
    if (-not (Test-Path $d)) { [void](New-Item -ItemType Directory $d) }
    if (-not $hint) { return "$d/mg.authrecord.json" }
    $h = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($hint.Trim().ToLowerInvariant()))
    "$d/mg.authrecord.$(-join ($h | ForEach-Object { $_.ToString('x2') })).json"
}
function Connect-MgGraph {
    [CmdletBinding()] param([string[]]$Scopes, [string]$ClientId, [string]$TenantId, [string]$LoginHint, [ValidateSet('Process', 'CurrentUser')][string]$ContextScope, [switch]$UseDeviceCode, [switch]$NoWelcome)
    if ($env:ES_MOCK_HANG) { Start-Sleep 60 }
    $st = Get-State
    $rec = Get-RecordPath $LoginHint; $shared = Get-RecordPath ''
    $user = $(if ($LoginHint) { $LoginHint } else { $st.picker })
    $have = (Test-Path $rec) -or ($LoginHint -and (Test-Path $shared) -and ((Get-Content $shared -Raw | ConvertFrom-Json).username -eq $LoginHint))
    if (-not $have) { Write-Window "SIGNIN $user" }
    elseif (-not $LoginHint) { $user = (Get-Content $rec -Raw | ConvertFrom-Json).username }
    $new = @($Scopes | Where-Object { $st.scopes -notcontains $_ -and $_ -ne 'User.Read' })
    if ($new) {
        Write-Window "CONSENT $($new -join ',')"
        if ($st.onConsent -eq 'deny') { throw 'AADSTS65004: User declined to consent to access the app.' }
        $st.scopes = @($st.scopes) + $new
        if ($st.onConsent -eq 'tenant') { $st.tenantWide = @($st.tenantWide) + $new }
        $st | ConvertTo-Json | Set-Content "$S/granted.json"
    }
    @{ username = $user } | ConvertTo-Json | Set-Content $rec
    $script:Ctx = [pscustomobject]@{ Account = $user; TenantId = '00000000-0000-0000-0000-000000000000'; Scopes = @('openid', 'profile', 'User.Read') + @($st.scopes) }
}
function Get-MgContext { $script:Ctx }
function Disconnect-MgGraph { [CmdletBinding()] param([switch]$SignOutFromBroker) if (-not $script:Ctx) { Write-Error 'No application to sign out from.' } }
function Invoke-MgGraphRequest {
    [CmdletBinding()] param([string]$Method, [uri]$Uri, $Body, [System.Collections.IDictionary]$Headers, [string]$ContentType, [ValidateSet('HashTable', 'PSObject', 'Json', 'HttpResponseMessage')][string]$OutputType)
    if (-not $script:Ctx) { throw 'Authentication needed. Please call Connect-MgGraph.' }
    $u = [uri]::UnescapeDataString($Uri.OriginalString); Add-Content "$S/calls.log" "$Method $u"
    $st = Get-State
    if ($env:ES_MOCK_403) { throw 'Response status code does not indicate success: Forbidden. {"error":{"code":"Authorization_RequestDenied","message":"Insufficient privileges to complete the operation."}}' }
    $json = switch -Regex ($u) {
        'servicePrincipals.*00000003-0000' { '{"value":[{"id":"sp-graph"}]}'; break }
        'servicePrincipals' { '{"value":[{"id":"sp-cli"}]}'; break }
        '/v1\.0/me' { '{"id":"user-1"}'; break }
        'oauth2PermissionGrants.*AllPrincipals' { @{ value = @(@{ consentType = 'AllPrincipals'; resourceId = 'sp-graph'; scope = ' ' + (@($st.tenantWide) -join ' ') }) } | ConvertTo-Json -Depth 5; break }
        'oauth2PermissionGrants' { @{ value = @(@{ consentType = 'Principal'; resourceId = 'sp-graph'; scope = (@($st.scopes | Where-Object { $st.tenantWide -notcontains $_ }) -join ' ') }) } | ConvertTo-Json -Depth 5; break }
        'namedLocations' { '{"value":[{"id":"a","displayName":"HQ Office"},{"id":"b","displayName":"Old DC"},{"id":"c","displayName":"VPN"}]}'; break }
        'getByIds' { '{"value":[{"id":"00000000-0000-0000-0000-000000000000","displayName":"Pat Lee","userPrincipalName":"pat@contoso.com"}]}'; break }
        '\$batch' { @{ responses = @(($Body | ConvertFrom-Json).requests | ForEach-Object { @{ id = $_.id; status = 200; body = @{ displayName = "mgr of $($_.url)" } } }) } | ConvertTo-Json -Depth 5; break }
        'users\?.*skip' { '{"value":[{"displayName":"User 3","when":"2026-12-01T05:00:00Z"}]}'; break }
        'users\?' { '{"value":[{"displayName":"User 1","when":"2026-12-01T05:00:00Z"},{"displayName":"User 2","when":"2026-12-01T05:00:00Z"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/users?skip=2"}'; break }
        default { '{"value":[]}' }
    }
    $json | ConvertFrom-Json
}
