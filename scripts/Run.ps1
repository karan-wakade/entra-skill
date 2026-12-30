<#
Single entry point for the agent. One process per task = one silent sign-in check.
Everything the code emits is rendered compactly (objects -> pipe tables, one object -> key: value,
local times, truncated cells) and the whole output is capped at -MaxChars.

  Run.ps1 -Info                                    # account, workspace, available tables + data range
  Run.ps1 -Graph '/v1.0/identity/conditionalAccess/policies?$select=displayName,state'
  Run.ps1 -Kql 'SigninLogs | where TimeGenerated > ago(1d) | summarize count() by ResultType'  [-Adx]
  Run.ps1 -Stdin   < code.ps1                      # multi-step: PowerShell code using the Es* functions
  Run.ps1 -Script C:\path\code.ps1
#>
param(
    [string]$Script,
    [switch]$Stdin,
    [string]$Kql,
    [switch]$Adx,
    [string]$Graph,
    [switch]$Info,
    [int]$MaxChars = 6000
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'EntraSkill.psm1') -Force -DisableNameChecking -WarningAction SilentlyContinue

function Assert-ReadOnlyCode([string]$Code) {
    # Guard rail against mistakes (not a sandbox): task code reads through the Es* functions only.
    $err = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$err)
    if ($err) { throw "syntax error, line $($err[0].Extent.StartLineNumber): $($err[0].Message)" }
    $deny = '^(Invoke-(MgGraphRequest|MgRestMethod|AzRestMethod|AzRest|RestMethod|WebRequest|Expression)|irm|iwr|iex|curl|wget|Start-Process|Save-EsConfig|' +
            '(Connect|Disconnect|New|Set|Update|Remove|Add|Grant|Revoke|Reset|Restore|Confirm|Enable|Disable|Invoke)-(Mg|Az|Entra|AzureAD)\w*)$'
    foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $c.GetCommandName()
        if ($name -and ($name -split '\\')[-1] -match $deny) { throw "BLOCKED: '$name' (line $($c.Extent.StartLineNumber)). This skill is read-only - use Invoke-EsGraph, Invoke-EsGraphBatch or Invoke-EsKql." }
    }
}

$items = New-Object System.Collections.Generic.List[object]
$failed = $false
try {
    if ($Info) { Show-EsInfo | ForEach-Object { $items.Add($_) } }
    elseif ($Kql) { Invoke-EsKql -Query $Kql -Target $(if ($Adx) { 'ADX' } else { 'LA' }) *>&1 | ForEach-Object { $items.Add($_) } }
    elseif ($Graph) { Invoke-EsGraph -Path $Graph *>&1 | ForEach-Object { $items.Add($_) } }
    elseif ($Script -or $Stdin) {
        $code = $(if ($Stdin) { [Console]::In.ReadToEnd() } else { Get-Content -Path $Script -Raw })
        $code = "$code" -replace '^[^\x00-\x7F]{1,3}', ''   # byte-order mark some Windows programs put before piped text
        Assert-ReadOnlyCode $code
        & ([scriptblock]::Create($code)) *>&1 | ForEach-Object { $items.Add($_) }
    }
    else { $items.Add('Usage: Run.ps1 -Info | -Graph <path> | -Kql <query> [-Adx] | -Stdin | -Script <file>') }
}
catch { $items.Add('ERROR: ' + (Get-EsErrorText $_)); $failed = $true }

# ---- render
$lines = New-Object System.Collections.Generic.List[string]
$script:buf = New-Object System.Collections.Generic.List[object]
$script:sig = $null
function Close-Buffer {
    if ($script:buf.Count -eq 1) {
        $o = $script:buf[0]
        $props = $(if ($o -is [System.Collections.IDictionary]) { @($o.Keys) } else { @($o.PSObject.Properties | Where-Object { $_.Name -notmatch '^@odata' } | ForEach-Object { $_.Name }) })
        foreach ($p in $props) { $v = Format-EsValue (Get-EsValue $o $p) 300; if ($v -ne '') { $lines.Add("${p}: $v") } }
    }
    elseif ($script:buf.Count -gt 1) { $script:buf | Out-EsTable | ForEach-Object { $lines.Add($_) } }
    $script:buf.Clear(); $script:sig = $null
}
foreach ($it in $items) {
    if ($it -is [System.Management.Automation.ErrorRecord]) { Close-Buffer; $lines.Add('ERROR: ' + (Get-EsErrorText $it)); $failed = $true }
    elseif ($it -is [System.Management.Automation.WarningRecord]) { Close-Buffer; $lines.Add('WARNING: ' + $it.Message) }
    elseif ($it -is [System.Management.Automation.InformationRecord]) { Close-Buffer; $lines.Add("$($it.MessageData)") }
    elseif ($it -is [System.Management.Automation.VerboseRecord] -or $it -is [System.Management.Automation.DebugRecord]) { }
    elseif ($it -is [string] -or $it -is [ValueType]) { Close-Buffer; $lines.Add("$it") }
    elseif ($it -is [System.Collections.IDictionary] -and -not ($it -is [System.Collections.Specialized.OrderedDictionary])) {
        Close-Buffer   # e.g. Resolve-EsName map -> "key: value"
        foreach ($k in $it.Keys) { $lines.Add("${k}: $(Format-EsValue $it[$k] 120)") }
    }
    else {
        $s = $(if ($it -is [System.Collections.IDictionary]) { (@($it.Keys) -join ',') } else { (@($it.PSObject.Properties | ForEach-Object { $_.Name }) -join ',') })
        if ($null -ne $script:sig -and $s -ne $script:sig) { Close-Buffer }
        $script:sig = $s; $script:buf.Add($it)
    }
}
Close-Buffer

$text = ($lines -join "`n")
if ($text.Length -gt $MaxChars) { $text = $text.Substring(0, $MaxChars) + "`n(OUTPUT TRUNCATED at $MaxChars chars - aggregate more, select fewer columns, or lower -Max)" }
if ($text -eq '') { $text = '(no output)' }
[Console]::Out.WriteLine($text)
if ($failed) { exit 1 }
