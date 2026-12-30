# KQL reference (read when querying Log Analytics / ADX)

`Run.ps1 -Info` lists which tables exist and their data range - don't guess, don't `getschema` unless a
column is truly unknown. Never query a table it marks as `GAP`; use the Graph alternative it names. Same KQL works on ADX if the tables were exported there (names may differ: check -Info).

## Tables and the columns that matter
| Table | Key columns |
|---|---|
| SigninLogs (interactive users) | TimeGenerated, UserPrincipalName, UserId, AppDisplayName, AppId, ResourceDisplayName, ResultType, ResultDescription, IPAddress, LocationDetails, NetworkLocationDetails, ConditionalAccessStatus, ConditionalAccessPolicies, DeviceDetail, AuthenticationRequirement, ClientAppUsed, CorrelationId, UserType |
| AADNonInteractiveUserSignInLogs | same idea; several dynamic columns are **strings** -> `todynamic()` first |
| AADServicePrincipalSignInLogs | ServicePrincipalId, ServicePrincipalName, AppId, ResourceDisplayName, IPAddress, ResultType |
| AADManagedIdentitySignInLogs | ServicePrincipalId, ServicePrincipalName, ResourceDisplayName |
| AuditLogs | OperationName, Category, Result, LoggedByService, InitiatedBy (dynamic: user.userPrincipalName, app.displayName), TargetResources (array: id, displayName, type, modifiedProperties[]), CorrelationId |
| MicrosoftGraphActivityLogs | AppId, UserId, ServicePrincipalId, RequestMethod, RequestUri, ResponseStatusCode, Scopes, Roles, IPAddress |
| AADUserRiskEvents / AADRiskyUsers | UserPrincipalName, RiskEventType, RiskLevel, RiskState |
| *_CL | custom pipeline tables - check columns with `T | take 1` |

## Rules of thumb
- Time filter first: `| where TimeGenerated > ago(30d)`. Then cheap equality filters, then the rest.
- `ResultType` is a **string**: success is `"0"`. Blocked by CA: `53003`; device not managed/compliant: `530033`/`53000`.
- Case-insensitive compare: `=~`, `in~`, `has` (term) beats `contains` (substring).
- Extract dynamic fields in the query and project scalars: `tostring(LocationDetails.city)`,
  `tostring(DeviceDetail.isCompliant)`, `mv-expand p=ConditionalAccessPolicies | where p.result == "failure"`.
- "Last used" / "never used" for users and apps: use the Graph activity properties (`references/graph.md`), not
  logs. For anything else, union the sign-in tables that exist: `union isfuzzy=true SigninLogs,
  AADNonInteractiveUserSignInLogs | where ...`. With only `SigninLogs` you see interactive sign-ins and miss
  background use (Outlook, Teams, token refresh, scripts).
- Audit by target object: `AuditLogs | mv-expand t=TargetResources | where tostring(t.id) == "<objectId>"`
  (faster pre-filter: `| where TargetResources has "<objectId>"` before mv-expand).
- Inject Graph results as a literal: `let ids = dynamic(["id1","id2"]);` then `where AppId in (ids)`
  (keep under ~1000 items; chunk otherwise). IP ranges: `ipv4_is_in_any_range(IPAddress, ranges)`.
- Always finish with `summarize`, `top N by`, or `take N` (N <= 50). Use `arg_max(TimeGenerated, *)` for latest row per key,
  then `project` only the needed columns.
- Results older than the table's range don't exist - say so instead of concluding "never".
