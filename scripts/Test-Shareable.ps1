<#
Checks the skill folder for tenant-specific data before you share it, and optionally zips it.
Flags: GUIDs that are not well-known Microsoft IDs, e-mail addresses outside example domains,
and anything from your own config (tenant ID, account, domain, workspace).

  .\Test-Shareable.ps1                 # report only
  .\Test-Shareable.ps1 -Zip            # zip to %TEMP%\entra-skill.zip if clean
#>
param([switch]$Zip)
$root = Split-Path $PSScriptRoot -Parent
$allowGuids = @(
    '14d82eec-204b-4c2f-b7e8-296a70dab67e',  # Microsoft Graph Command Line Tools
    '00000003-0000-0000-c000-000000000000',  # Microsoft Graph
    '1950a258-227b-4e31-a9cf-717495945fc2',  # Microsoft Azure PowerShell
    '04b07795-8ddb-461a-bbee-02f9e1bf7b46',  # Microsoft Azure CLI
    '00000000-0000-0000-0000-000000000000'
)
$allowMail = '@(contoso\.com|example\.com|fabrikam\.com)$'
$own = @()
$cfgFile = Join-Path (Join-Path $env:LOCALAPPDATA 'entra-skill') 'config.json'
if (Test-Path $cfgFile) {
    $c = Get-Content $cfgFile -Raw | ConvertFrom-Json
    $own = @($c.tenantId, $c.account, $c.workspaceId, $c.workspaceName) + @(if ($c.account -match '@(.+)$') { $Matches[1] }) | Where-Object { $_ }
}
$hits = @()
foreach ($f in Get-ChildItem $root -Recurse -File) {
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($f.FullName)) {
        $n++
        foreach ($m in [regex]::Matches($line, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) {
            if ($allowGuids -notcontains $m.Value.ToLower()) { $hits += "$($f.Name):$n GUID $($m.Value)" }
        }
        foreach ($m in [regex]::Matches($line, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')) {
            if ($m.Value -notmatch $allowMail) { $hits += "$($f.Name):$n e-mail $($m.Value)" }
        }
        foreach ($o in $own) { if ($line -like "*$o*") { $hits += "$($f.Name):$n contains your '$o'" } }
    }
}
if ($hits) { 'NOT SHAREABLE:'; $hits | Sort-Object -Unique; exit 1 }
'Clean: no tenant-specific data found.'
if ($Zip) {
    # .NET zip with forward-slash entry names (Compress-Archive on Windows PowerShell 5.1 writes
    # backslashes, which some skill importers reject).
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $leaf = Split-Path $root -Leaf
    $dest = Join-Path $env:TEMP "$leaf.zip"
    if (Test-Path $dest) { Remove-Item $dest -Force }
    $z = [IO.Compression.ZipFile]::Open($dest, 'Create')
    try {
        foreach ($f in Get-ChildItem $root -Recurse -File) {
            $rel = $leaf + '/' + ($f.FullName.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $f.FullName, $rel)
        }
    } finally { $z.Dispose() }
    "Zipped: $dest"
}
