$S = $env:ES_MOCK
function Get-AzContext { if (Test-Path "$S/az.txt") { [pscustomobject]@{ Account = [pscustomobject]@{ Id = (Get-Content "$S/az.txt" -Raw).Trim() }; Tenant = [pscustomobject]@{ Id = '00000000-0000-0000-0000-000000000000' } } } }
function Connect-AzAccount { [CmdletBinding()] param([string]$Tenant, [string]$AccountId) if ($env:OS -eq 'Windows_NT') { Add-Type -Namespace EsMock -Name AzWin -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();'; if ([EsMock.AzWin]::GetConsoleWindow() -eq [IntPtr]::Zero) { throw 'A window handle must be configured.' } }; Add-Content "$S/windows.log" "AZURE $AccountId"; Set-Content "$S/az.txt" $AccountId }
function Disconnect-AzAccount { [CmdletBinding()] param([string]$Username) if (Test-Path "$S/az.txt") { Remove-Item "$S/az.txt" } }
function Get-AzAccessToken { [CmdletBinding()] param([string]$ResourceUrl, [string]$TenantId) [pscustomobject]@{ Token = (ConvertTo-SecureString "tok:$ResourceUrl" -AsPlainText -Force) } }
function Update-AzConfig { [CmdletBinding()] param([ValidateSet('On', 'Off')][string]$LoginExperienceV2, [string]$Scope) if ($PSBoundParameters.Count) { 'x' } }
function Invoke-AzRestMethod { [CmdletBinding()] param([string]$Method, [string]$Path, [string]$Payload)
    if (-not ($Payload | ConvertFrom-Json).query) { throw 'bad payload' }
    [pscustomobject]@{ Content = '{"data":[{"name":"law-identity","id":"/subscriptions/s1/x/law-identity","customerId":"00000000-0000-0000-0000-000000000000"}]}' } }
