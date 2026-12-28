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
- Users: `users` - `-Filter "userPrincipalName eq 'x'"`; last sign-in: `-Select signInActivity` (all-time,
  cheap; filter `signInActivity/lastSignInDateTime le 2026-01-01T00:00:00Z` needs `-Advanced`).
- Deleted users/apps: `directory/deletedItems/microsoft.graph.user` (or `.application`, `.servicePrincipal`).
- Manager: `users/{id}/manager`. Groups: `groups`, members `groups/{id}/transitiveMembers`.
- Apps: `applications` (`-Filter "displayName eq 'x'"` or `appId eq`), owners `applications/{id}/owners`,
  info: `notes`, `info`, `web/homePageUrl`, `createdDateTime`, `publisherDomain`.
- Enterprise apps: `servicePrincipals` (`appId eq`), owners `servicePrincipals/{id}/owners`,
  `notes`, `notificationEmailAddresses`, `appRoleAssignedTo` (who is assigned), `oauth2PermissionGrants`.
- Roles: `roleManagement/directory/roleDefinitions`, active `roleManagement/directory/roleAssignments?$expand=principal`,
  PIM eligible `roleManagement/directory/roleEligibilitySchedules`, active schedules `.../roleAssignmentSchedules`.
- Risky users: `identityProtection/riskyUsers` (`riskState eq 'atRisk'`).

## Logs via Graph (fallback when no workspace; ~30-day retention)
- `auditLogs/directoryAudits`: filter `activityDateTime ge <UTC>`, `category eq`, `loggedByService eq`,
  `activityDisplayName eq|startswith`, `targetResources/any(t:t/id eq '<id>')`, `correlationId eq`.
  initiatedBy filters are unreliable - if 400, filter by date+category and narrow in code.
- `auditLogs/signIns` (v1.0 = interactive only): `createdDateTime ge`, `userPrincipalName eq` (lowercase),
  `appId eq`, `correlationId eq`. Non-interactive: `/beta/` with `signInEventTypes/any(t: t eq 'nonInteractiveUser')`.

## Gotchas
- Advanced queries (`ne`, `not`, `endsWith`, `$count`, `$search`, filters on signInActivity) need `-Advanced`.
- PIM activations are done by app "MS-PIM"; the user is in targetResources.
- CA policy JSON holds GUIDs -> `Resolve-EsName`. Audit modifiedProperties old/new -> `Compare-EsJson`.
- 403 = permission or role missing: `Setup.ps1 -Check` shows permissions. Role activated in PIM after sign-in -> `Setup.ps1 -SignIn`.
- PIM eligibility/assignment schedules need the optional `pim` permission, risky users the `risk` one (`Setup.ps1 -Consent -Add pim`).
