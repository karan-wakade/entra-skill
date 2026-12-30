# An older copy found first in PSModulePath, as on many admin machines. It must never be the one that loads.
function Connect-MgGraph { [CmdletBinding()] param([string[]]$Scopes, [string]$TenantId, [string]$ContextScope, [switch]$NoWelcome) }
function Get-MgContext { }
