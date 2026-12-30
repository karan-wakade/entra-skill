# Graph reference (read when the question is about current config/state)

Paths are relative to https://graph.microsoft.com; default v1.0, prefix `/beta/` only when needed.
Always `-Select` the fields you need.

## Tenant settings & policies
| Topic | Path |
|---|---|
| Conditional Access policies | `identity/conditionalAccess/policies` (`-Filter "state eq 'enabled'"`) |
| Named locations | `identity/conditionalAccess/namedLocations` |
| Auth strengths | `policies/authenticationStrengthPolicies` |
| Auth methods policy (per method) | `policies/authenticationMethodsPolicy` |
| User consent, guest, default user perms | `policies/authorizationPolicy` |
| Admin consent workflow | `policies/adminConsentRequestPolicy` |
| Cross-tenant access | `policies/crossTenantAccessPolicy/default`, `.../partners` |
| App credential rules | `policies/defaultAppManagementPolicy`, `policies/appManagementPolicies` |
| Security defaults | `policies/identitySecurityDefaultsEnforcementPolicy` |
| Org / domains | `organization`, `domains` |

## Objects
- Users: `users` - `-Filter "userPrincipalName eq 'x'"`.
- Deleted users/apps: `directory/deletedItems/microsoft.graph.user` (or `.application`, `.servicePrincipal`).
- Manager: `users/{id}/manager`. Groups: `groups`, members `groups/{id}/transitiveMembers`.
- Apps: `applications` (`-Filter "displayName eq 'x'"` or `appId eq`), owners `applications/{id}/owners`,
  info: `notes`, `info`, `web/homePageUrl`, `createdDateTime`, `publisherDomain`.
- Enterprise apps: `servicePrincipals` (`appId eq`), owners `servicePrincipals/{id}/owners`,
  `notes`, `notificationEmailAddresses`, `appRoleAssignedTo` (who is assigned), `oauth2PermissionGrants`.
- Roles: `roleManagement/directory/roleDefinitions`, active `roleManagement/directory/roleAssignments?$expand=principal`,
  PIM eligible `roleManagement/directory/roleEligibilitySchedules`, active schedules `.../roleAssignmentSchedules`.
- Risky users: `identityProtection/riskyUsers` (`riskState eq 'atRisk'`).

## Last used (best source for stale/unused - not limited to 30 or 90 days)
- **Users:** `users`, `-Select displayName,userPrincipalName,accountEnabled,createdDateTime,signInActivity`:
  - `lastSuccessfulSignInDateTime` - real use, interactive or background. Best field, but only since 2023-12-01.
  - `lastSignInDateTime` (interactive) and `lastNonInteractiveSignInDateTime` (background) go back to 2020,
    but count failed attempts too.
  - Find stale: `-Filter "signInActivity/lastSignInDateTime le 2026-01-01T00:00:00Z" -Advanced`, then check the
    other two fields. Accounts that never signed in have no `signInActivity` and don't match the filter.
- **Apps:** `/beta/reports/servicePrincipalSignInActivities`, `-Filter "appId eq '<appId>'"` or `-Top` to list.
  `lastSignInActivity` overall; `delegatedClientSignInActivity` = users signing in through the app;
  `applicationAuthenticationClientSignInActivity` = the app signing in as itself;
  the two `...ResourceSignInActivity` fields = others calling it as an API. Beta: may change.
- Neither says **who** used an app or from **where**. For that use the logs.

## Logs via Graph (when the workspace lacks the table; 30 days with P1/P2)
- `auditLogs/directoryAudits`: filter `activityDateTime ge <UTC>`, `category eq`, `loggedByService eq`,
  `activityDisplayName eq|startswith`, `targetResources/any(t:t/id eq '<id>')`, `correlationId eq`.
  initiatedBy filters are unreliable - if 400, filter by date+category and narrow in code.
- `auditLogs/signIns` (v1.0 = interactive only): `createdDateTime ge`, `userPrincipalName eq` (lowercase),
  `appId eq`, `correlationId eq`.
- Background sign-ins: `/beta/auditLogs/signIns`, `-Filter "createdDateTime ge <UTC> and userPrincipalName eq
  '<upn>' and signInEventTypes/any(t: t eq 'nonInteractiveUser')"`. **Always** filter to one user or app and
  start with 1 day: tenant-wide this is far too much data to pull through Graph.
- Nothing older than 30 days exists here. If the question needs more, say so.

## Gotchas
- Advanced queries (`ne`, `not`, `endsWith`, `$count`, `$search`, filters on signInActivity) need `-Advanced`.
- PIM activations are done by app "MS-PIM"; the user is in targetResources.
- CA policy JSON holds GUIDs -> `Resolve-EsName`. Audit modifiedProperties old/new -> `Compare-EsJson`.
- 403 = permission or role missing: `Setup.ps1 -Check` shows permissions. Role activated in PIM after sign-in -> `Setup.ps1 -SignIn`.
- PIM eligibility/assignment schedules need the optional `pim` permission, risky users the `risk` one (`Setup.ps1 -Consent -Add pim`).
