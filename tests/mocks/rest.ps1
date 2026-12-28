# Offline stand-in for the Log Analytics / ADX query APIs (real JSON shapes).
function global:Invoke-RestMethod {
    [CmdletBinding()] param($Method, $Uri, $Headers, $ContentType, $Body)
    Add-Content "$env:ES_MOCK/calls.log" "REST $Uri $($Headers.Authorization)"
    if ($env:ES_MOCK_KQLERR) {
        $er = New-Object System.Management.Automation.ErrorRecord (New-Object Exception 'The remote server returned an error: (400) Bad Request.'), 'x', 'InvalidOperation', $null
        $er.ErrorDetails = New-Object System.Management.Automation.ErrorDetails '{"error":{"message":"The request had some invalid properties","code":"BadArgumentError","innererror":{"code":"SemanticError","message":"A semantic error occurred.","innererror":{"code":"SEM0100","message":"Failed to resolve column named NoSuchCol"}}}}'
        throw $er
    }
    $json = if ($Uri -match 'kusto') { '{"Tables":[{"Columns":[{"ColumnName":"ok"}],"Rows":[[1]]}]}' }
    elseif ($Body -match 'Usage') { '{"tables":[{"columns":[{"name":"name"},{"name":"from"},{"name":"to"},{"name":"gb"}],"rows":[["AuditLogs","2026-09-24T00:00:00Z","2026-12-23T00:00:00Z",3.2],["SigninLogs","2026-09-24T00:00:00Z","2026-12-23T00:00:00Z",41.5]]}]}' }
    elseif ($Body -match 'networkNames') { '{"tables":[{"columns":[{"name":"name"},{"name":"hits"}],"rows":[["HQ Office",5000],["VPN",20]]}]}' }
    elseif ($Body -match 'one row') { '{"tables":[{"columns":[{"name":"user"},{"name":"n"}],"rows":[["pat@contoso.com",7]]}]}' }
    elseif ($Body -match 'no rows') { '{"tables":[{"columns":[{"name":"user"}],"rows":[]}]}' }
    else { '{"tables":[{"columns":[{"name":"ResultType"},{"name":"count_"}],"rows":[["0",1200],["50126",14],["53003",3]]}]}' }
    $json | ConvertFrom-Json
}
