#Requires -Version 7.4
<#
.SYNOPSIS
Deploys the read-only Fabric App APP_DatabaseHub_Insights (Phase 19b) over the SM_DatabaseHub_History semantic model,
unattended and idempotent, and checks it end to end.

.DESCRIPTION
Fabric Apps is a preview. The app's source is fabric/app (React and the Rayfin SDK); the Rayfin CLI pinned in
fabric/app/package-lock.json deploys it as a Fabric item (type AppBackend) with protected static hosting and one
read-only semantic model connector. Every step is a DbHubDemo module function that returns ADR 0012 records; the
script prints them, writes them as JSON lines to -OutputPath, and turns them into the exit code: 0 without a Fail,
1 with a Fail, 2 with -TreatManualAsError and a Manual action required. Re-runs converge: the item is found by name
(or by the stage's deployment record) and updated in place, and nothing is ever deleted.

Before any Fabric REST request, the subscription guard (Assert-DemoAzContext with the configuration's subscription,
tenant, and azureAccount) must pass; the Fabric token then comes from the Azure CLI (Get-DemoFabricToken). Since
2026-11-09 (user-directed: "They should sign into Az login and then have everything deployed"), the Rayfin CLI uses the
Azure CLI's sign-in too: each of its commands gets a token for its own audience, as RAYFIN_TOKEN in its own process only
(Invoke-DemoRayfinCli, Get-DemoRayfinTokenAudience): the Fabric API for 'rayfin up' and 'rayfin up status', the Power BI
API for the app's queries. When the connector's direct route refuses the Power BI token, the queries run through Power
BI's Execute Queries with the same token (2026-11-09 live finding), never with the Rayfin CLI's own sign-in. When Fabric
refuses the Fabric token for 'rayfin up', FABRIC.APP.TOKEN is a Warning with the reason, and the Rayfin CLI's own cached
sign-in deploys instead; with -SignIn, its browser sign-in runs in this console when it's missing (the CLI's service
principal sign-in isn't supported yet). out/fabric-app-auth.json records which way 'rayfin up' worked, for deploy.ps1.
-RayfinSignIn skips the Azure CLI's tokens. The script never signs in to Azure, never changes the Azure CLI
context, and never pauses, resumes, or scales the capacity.

1. Source: rayfin/rayfin.yml holds only ${...} placeholders for IDs, protected asset access, and the pinned CLI
   (FABRIC.APP.SOURCE).
2. Workspace: Test-DemoFabricWorkspace confirms the role and an Active Fabric capacity (FABRIC.P5.*). 'rayfin up'
   can start a trial or assign a capacity when a workspace has none, so it runs only on an Active capacity.
3. Items: Find-DemoFabricItem resolves the semantic model (required), the Real-Time Dashboard, and the report by
   name (FABRIC.APP.ITEMS). Their IDs build the app's new-tab links.
4. Stage: Sync-DemoFabricAppStage mirrors fabric/app into the Git-ignored out/fabric-app, writes the connector's IDs
   to rayfin/.env and the links and the resource group name (for the Database Agent prompts) to
   public/dbhub-app.json, drops rayfin up's records of other workspaces (a destroyed environment's, which rayfin up
   would otherwise reuse for a new workspace with the same name), and runs npm ci when the lock file changed
   (FABRIC.APP.STAGE, FABRIC.APP.DEPENDENCIES).
5. Prerequisites: Test-DemoFabricAppPrerequisite checks Node.js, the sign-in the Rayfin CLI uses (the Azure CLI's
   tokens, or with -RayfinSignIn its own sign-in to the demo's tenant), and the Fabric Apps (preview) and Execute
   Queries tenant settings (FABRIC.APP.NODE, .SIGNIN, .TENANTSETTING, .EXECUTEQUERIES). With -SignIn, a missing sign-in
   is done interactively first (Connect-DemoRayfinCli).
5b. Manage (ADR 0029): Resolve-DemoFabricAppOperator reads the operators, the deployer and the users of the demo's admin
   group (FABRIC.APP.OPERATORS), and Set-DemoFabricAppManageSetting writes them, NB_DatabaseHub_Control's IDs, and the
   app's API into the stage for the app's Manage function (FABRIC.APP.ACTIONS). When Microsoft Graph can't say who they
   are, such as when it refuses each of the Azure CLI's tokens with a Continuous Access Evaluation claims challenge, the
   app keeps exactly the operators it has (2026-12-03): the list the stage's record (<stage>-operators.json) and the
   demo resource group's DbHubAppOperators tag both name, which step 6 writes after each deploy
   (Update-DemoFabricAppOperatorRecord). A first deploy records the app's API only in step 6, so it writes them again
   and deploys once more, when that completes them. NB_DatabaseHub_Control's IDs come from step 3: when the notebook
   isn't in Fabric yet (deploy.ps1 puts it there after its tracks), deploy.ps1 runs this script once more after it has
   (Complete-DemoInsightsAppManage, 2026-11-19). Beside them, Set-DemoFabricAppIncidentLogSetting writes the incident
   log's settings (ADR 0032, 2026-12-09): the demo's lakehouse, which step 3 finds by name, for the log's files.
6. Deploy: Invoke-DemoFabricAppDeployment runs 'rayfin up --yes --json' and 'rayfin up status'
   (FABRIC.APP.DEPLOY, FABRIC.APP.STATUS); when Fabric refuses the Azure CLI's token, FABRIC.APP.TOKEN says why and the
   Rayfin CLI's own sign-in deploys instead. Once the app is deployed, FABRIC.APP.INCIDENTLOG says whether its incident
   log works, after a probe of OneLake's side of the log's path with your own token: a create-only write of a probe
   file beside the log's folder, a second one that OneLake must refuse, a read, and the probe deleted.
7. Checks: Test-DemoFabricApp runs every DAX query the app uses under the operator's identity, through the
   connector's direct route or, when that route refuses the Azure CLI's token, Power BI's Execute Queries, confirms
   that the hosted assets refuse anonymous requests, and adds the browser check (FABRIC.APP.CONNECTOR, .QUERIES,
   .HOSTING, .BROWSER): a note when the app is deployed and its queries ran (2026-11-09), Manual action required
   otherwise. The supported way to open the app is its item in the Fabric workspace (embedded); opening the hosted URL
   directly is a known preview limitation. Without -FabricAdmin, a passing deploy proves the Fabric Apps setting and a
   passing connector check proves the Execute Queries setting, so both become a Pass.

-WhatIf validates the source and lists the plan without a token, a network call, or a write. -DryRun runs steps 1
to 5 and 'rayfin up --dry-run'. -CheckOnly runs step 7 against the deployed app, without deploying.

Sources:
- Fabric Apps overview: https://learn.microsoft.com/fabric/apps/overview
- Rayfin CLI reference: https://learn.microsoft.com/fabric/apps/cli-reference
- Deploy an app: https://learn.microsoft.com/fabric/apps/deploy-app
- Connectors: https://learn.microsoft.com/fabric/apps/connectors
- Hosting: https://learn.microsoft.com/fabric/apps/hosting
- Fabric authentication: https://learn.microsoft.com/fabric/apps/fabric-authentication
- Items - List Items: https://learn.microsoft.com/rest/api/fabric/core/items/list-items

.PARAMETER ConfigPath
Demo configuration (default: config/demo.config.json): the subscription, tenant, azureAccount, and fabric.workspaceId.

.PARAMETER WorkspaceId
Deploy into this workspace instead of fabric.workspaceId. It's an override: the workspace isn't looked up by name.

.PARAMETER FabricToken
A Fabric REST API token you already have, as a SecureString. Without it, the script uses the Azure CLI after the
subscription guard.

.PARAMETER StagePath
The Git-ignored deploy stage (default: out/fabric-app). The Rayfin CLI keeps its deployment record there.

.PARAMETER DryRun
Run the checks and 'rayfin up --dry-run'; nothing is deployed.

.PARAMETER CheckOnly
Check the deployed app (connector, hosting, browser steps) without deploying.

.PARAMETER SkipInstall
Don't run npm ci in the stage.

.PARAMETER Queries
All runs every query the app uses (14: connector calls, or Execute Queries requests); Probe runs only the connector
check.

.PARAMETER FabricAdmin
The caller is a Fabric administrator, so read the Fabric Apps (preview) tenant setting through the admin API.

.PARAMETER SignIn
When the Rayfin CLI needs its own sign-in (with -RayfinSignIn, or when Fabric refuses the Azure CLI's token for
'rayfin up') and it isn't signed in to the demo's tenant (FABRIC.APP.SIGNIN), sign it in now, interactively: the
stage's pinned CLI runs 'rayfin login --tenant <tenantId>' in this console and opens a browser, then the sign-in is
checked again (Connect-DemoRayfinCli; prerequisite P14). Only in an interactive session: in CI it's Not supported, and
nothing is deployed until a person signs in. The script never sees or keeps the sign-in.

.PARAMETER RayfinSignIn
Use only the Rayfin CLI's own cached sign-in, as before 2026-11-09, not the Azure CLI's tokens: for 'rayfin up' and
for the app's queries, which then run only through the connector.

.PARAMETER TimeoutSeconds
How long 'rayfin up' and npm ci may each run.

.PARAMETER OutputPath
Where to write the results as JSON lines.

.PARAMETER TreatManualAsError
Exit with code 2 when a check is Manual action required and none failed.

.EXAMPLE
./scripts/configure-fabric-app.ps1 -WhatIf

.EXAMPLE
./scripts/configure-fabric-app.ps1

.EXAMPLE
./scripts/configure-fabric-app.ps1 -SignIn

.EXAMPLE
./scripts/configure-fabric-app.ps1 -CheckOnly -Queries Probe
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath '../config/demo.config.json'),

    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string] $WorkspaceId,

    [securestring] $FabricToken,

    [string] $StagePath = (Join-Path -Path $PSScriptRoot -ChildPath '../out/fabric-app'),

    [switch] $DryRun,

    [switch] $CheckOnly,

    [switch] $SkipInstall,

    [ValidateSet('All', 'Probe')]
    [string] $Queries = 'All',

    [switch] $FabricAdmin,

    [switch] $SignIn,

    [switch] $RayfinSignIn,

    [ValidateRange(60, 7200)]
    [int] $TimeoutSeconds = 1200,

    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../out/configure-fabric-app.jsonl'),

    [switch] $TreatManualAsError
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# This checkout's DbHubDemo, loaded again on every run, so a session that ran an earlier checkout's script doesn't keep
# that code (live finding, 2026-11-06). Not when the repository's own code runs this script (a DbHubDemo function,
# another script, or a test): it loaded the module already, and the module's state stays, such as the subscription
# guard's validated context, the redaction's registered values, or a test's mocks.
$entryRepoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..')).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
$entryNested = $false
foreach ($entryFrame in @(Get-PSCallStack | Select-Object -Skip 1)) {
    $entryNested = $entryNested -or [bool]($entryFrame.ScriptName -and $entryFrame.ScriptName.StartsWith($entryRepoRoot, [System.StringComparison]::OrdinalIgnoreCase))
}
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'modules/DbHubDemo/DbHubDemo.psd1') -Force:(-not $entryNested)
# Paths relative to PowerShell's current location, which .NET file calls don't follow (Resolve-DemoUserPath).
$ConfigPath = Resolve-DemoUserPath -Path $ConfigPath
$StagePath = Resolve-DemoUserPath -Path $StagePath
$OutputPath = Resolve-DemoUserPath -Path $OutputPath

$guidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$sourcePath = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../fabric/app'))
$stage = [System.IO.Path]::GetFullPath($StagePath)
$versions = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../config/versions.json') -Raw | ConvertFrom-Json -AsHashtable
$app = $versions['fabricApp']
$itemName = [string]$app['itemName']
$resultsPath = $OutputPath
$manualIsError = [bool]$TreatManualAsError
$started = [System.Diagnostics.Stopwatch]::StartNew()
$results = [System.Collections.Generic.List[object]]::new()
$skip = {
    param([string] $CheckId, [string] $Message)
    $results.Add((New-DemoResult -CheckId $CheckId -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message $Message))
}
$finish = {
    Write-DemoLog -Message ('configure-fabric-app.ps1 finished in {0} s.' -f [int]$started.Elapsed.TotalSeconds)
    $results | Format-Table -Property checkId, status, message -AutoSize -Wrap | Out-String -Width 220 | Write-Output
    foreach ($item in $results | Where-Object { $_.status -in 'Fail', 'Manual action required' -and $_.remediation }) {
        Write-DemoLog -Level Warning -Message ('{0}: {1}' -f $item.checkId, $item.remediation)
    }
    $warnings = @($results | Where-Object { $_.status -eq 'Warning' })
    if ($warnings.Count -gt 0) {
        Write-DemoLog -Level Warning -Message ('{0} check(s) are Warnings; see {1}.' -f $warnings.Count, $resultsPath)
    }
    Export-DemoResult -Result $results.ToArray() -Path $resultsPath
    exit (Get-DemoExitCode -Result $results.ToArray() -TreatManualAsError:$manualIsError)
}

#region Step 1: source
$sourceProblems = [System.Collections.Generic.List[string]]::new()
$yamlPath = Join-Path -Path $sourcePath -ChildPath 'rayfin/rayfin.yml'
$packagePath = Join-Path -Path $sourcePath -ChildPath 'package.json'
if (-not (Test-Path -LiteralPath $yamlPath -PathType Leaf) -or -not (Test-Path -LiteralPath $packagePath -PathType Leaf)) {
    $sourceProblems.Add('fabric/app/rayfin/rayfin.yml or fabric/app/package.json is missing')
}
else {
    $yaml = Get-Content -LiteralPath $yamlPath -Raw
    if ($yaml -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}') {
        $sourceProblems.Add('rayfin.yml holds a literal ID; use the ${DBHUB_...} placeholders')
    }
    if ($yaml -notmatch '(?m)^\s+assetAccess:\s*protected\s*$') {
        $sourceProblems.Add('rayfin.yml doesn''t set staticHosting.assetAccess to protected')
    }
    if ($yaml -notmatch ('(?m)^\s+-\s*name:\s*{0}\s*$' -f [regex]::Escape([string]$app['connectorName']))) {
        $sourceProblems.Add(('rayfin.yml has no connector named {0}' -f $app['connectorName']))
    }
    $package = Get-Content -LiteralPath $packagePath -Raw | ConvertFrom-Json -AsHashtable
    $pinned = [string]$package['devDependencies'][[string]$app['cliPackage']]
    if ($pinned -ne [string]$app['cliVersion']) {
        $sourceProblems.Add(('package.json pins {0} {1}, but config/versions.json records {2}' -f $app['cliPackage'], $pinned, $app['cliVersion']))
    }
}
if ($sourceProblems.Count -gt 0) {
    $results.Add((New-DemoResult -CheckId 'FABRIC.APP.SOURCE' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message ('The app source isn''t ready: {0}.' -f ($sourceProblems -join '; ')) -Remediation 'Fix fabric/app and run the script again.' -DocUrl 'https://learn.microsoft.com/fabric/apps/project-structure'))
    & $finish
}
$results.Add((New-DemoResult -CheckId 'FABRIC.APP.SOURCE' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message ('fabric/app is ready: placeholders only, protected assets, connector {0}, and the Rayfin CLI {1} pinned.' -f $app['connectorName'], $app['cliVersion']) -DocUrl 'https://learn.microsoft.com/fabric/apps/project-structure'))
#endregion Step 1: source

$config = $null
if (Test-Path -LiteralPath $ConfigPath) {
    $config = Get-DemoConfig -Path $ConfigPath
}
elseif (-not ($WorkspaceId -and $FabricToken)) {
    throw "Configuration file not found: $ConfigPath. Create it from config/demo.config.example.json, or pass -WorkspaceId and -FabricToken."
}
$tenantId = if ($config) { [string]$config['tenantId'] } else { '' }
# The workspace by name (Phase 26a, ADR 0021): resolved here, and created when it's missing and fabric.createIfMissing
# is true, or taken from the fabric.workspaceId override. The app needs no lakehouse of its own. -WorkspaceId is an
# override too, so a workspace the caller already has isn't looked up by name again: deploy.ps1's Fabric track passes
# the one it just resolved or created (Phase 28 live finding: a second lookup right after the creation failed).
if ($config -and $WorkspaceId) {
    if (-not ($config['fabric'] -is [System.Collections.IDictionary])) {
        $config['fabric'] = @{}
    }
    $config['fabric']['workspaceId'] = $WorkspaceId
}
$resolveWorkspace = {
    param([securestring] $Token)
    $resolve = @{ Config = $config; Create = $true; SkipLakehouse = $true; TimeoutSeconds = $TimeoutSeconds; WhatIf = [bool]$WhatIfPreference; Confirm = $false }
    if ($null -ne $Token) {
        $resolve['Token'] = $Token
    }
    $resolution = Resolve-DemoFabricConfig @resolve
    $results.AddRange([object[]]@($resolution.Results))
    return $resolution.Config
}
$workspaceTarget = {
    $fabric = if ($config -and $config['fabric']) { $config['fabric'] } else { @{} }
    if ($WorkspaceId) { $WorkspaceId } else { [string]$fabric['workspaceId'] }
}
if ($tenantId -and $tenantId -notmatch $guidPattern) {
    & $skip 'FABRIC.APP.DEPLOY' 'No tenant (tenantId) is configured, so nothing was deployed.'
    & $finish
}

if ($WhatIfPreference) {
    # Dry run: no guard, no token, no network call, and no write. The plan only; without the fabric.workspaceId
    # override, it shows the all-zero placeholder for the workspace.
    if ($config) {
        $config = & $resolveWorkspace $null
    }
    $targetWorkspaceId = & $workspaceTarget
    if ($targetWorkspaceId -notmatch $guidPattern) {
        $targetWorkspaceId = '00000000-0000-0000-0000-000000000000'
    }
    if ($tenantId -notmatch $guidPattern) {
        $tenantId = '00000000-0000-0000-0000-000000000000'
    }
    $results.AddRange([object[]]@(Sync-DemoFabricAppStage -SourcePath $sourcePath -StagePath $stage -WhatIf))
    if ($SignIn) {
        & $skip 'FABRIC.APP.SIGNIN' $(if ($RayfinSignIn) { 'Dry run: -SignIn would sign the Rayfin CLI in to the demo''s tenant (rayfin login --tenant; a browser opens) if rayfin login status says it isn''t.' } else { 'Dry run: the Rayfin CLI would use your Azure CLI sign-in; -SignIn would open its own browser sign-in only if Fabric refused that token and the CLI isn''t signed in to the demo''s tenant.' })
    }
    if (-not $CheckOnly) {
        $results.AddRange([object[]]@(Invoke-DemoFabricAppDeployment -StagePath $stage -WorkspaceId $targetWorkspaceId -TenantId $tenantId -ItemName $itemName -WhatIf))
    }
    & $skip 'FABRIC.APP.CONNECTOR' ('Planned: run the app''s DAX queries ({0}) through the {1} connector, check that the hosted assets refuse anonymous requests, and list the browser check.' -f $Queries, $app['connectorName'])
    & $finish
}

#region Step 2-3: guard, workspace, and items
$guarded = $false
if ($null -eq $FabricToken) {
    if (-not $config) {
        throw 'Pass -FabricToken, or create the configuration so the script can use the signed-in Azure CLI.'
    }
    try {
        $results.Add((Assert-DemoAzContext -SubscriptionId $config['subscriptionId'] -TenantId $config['tenantId'] -Account ([string]$config['azureAccount'])))
    }
    catch {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Fail' -Message $_.Exception.Message `
                    -Remediation "Sign in once with 'az login --tenant <tenantId>' as the configured azureAccount, then run the script again. Nothing was changed."))
        & $skip 'FABRIC.APP.DEPLOY' 'The subscription guard failed, so no token was requested and nothing was deployed.'
        & $finish
    }
    $FabricToken = Get-DemoFabricToken -SubscriptionId $config['subscriptionId']
    $guarded = $true
}
if ($config) {
    $config = & $resolveWorkspace $FabricToken
}
$targetWorkspaceId = & $workspaceTarget
if ($targetWorkspaceId -notmatch $guidPattern -or $tenantId -notmatch $guidPattern) {
    & $skip 'FABRIC.APP.DEPLOY' 'The Fabric workspace isn''t resolved (FABRIC.RESOLVE.WORKSPACE says why) or no tenant (tenantId) is configured, so nothing was deployed.'
    & $finish
}

$capacityId = ''
$capacityReady = $false
$workspaceConfig = @{ subscriptionId = $(if ($config) { $config['subscriptionId'] } else { '' }); fabric = @{ workspaceId = $targetWorkspaceId } }
$workspaceResults = @(Test-DemoFabricWorkspace -Config $workspaceConfig -Token $FabricToken)
$results.AddRange([object[]]$workspaceResults)
$capacity = $workspaceResults | Where-Object { $_.checkId -eq 'FABRIC.P5.CAPACITY' } | Select-Object -First 1
if ($capacity) {
    # Warning means the SKU couldn't be read (deploy with the assigned capacity) or the assignment is still running (wait).
    $capacityId = [string]$capacity.evidence['capacityId']
    $progress = [string]$capacity.evidence['capacityAssignmentProgress']
    $capacityReady = $capacity.status -eq 'Pass' -or ($capacity.status -eq 'Warning' -and $capacityId -match $guidPattern -and $progress -ne 'InProgress')
}

# With the configuration, the items include the control notebook, which the app's Manage page opens (2026-11-18).
$itemArguments = @{ WorkspaceId = $targetWorkspaceId; TenantId = $tenantId; Token = $FabricToken }
if ($config) {
    $itemArguments['Config'] = $config
}
$itemsResult = Resolve-DemoFabricAppItem @itemArguments
$results.Add($itemsResult)
$modelId = [string]$itemsResult.evidence['semanticModelId']
$links = $itemsResult.evidence['links']
if ($modelId -notmatch $guidPattern) {
    & $skip 'FABRIC.APP.DEPLOY' 'The semantic model the app reads isn''t deployed, so the app wasn''t deployed.'
    & $finish
}
#endregion Step 2-3: guard, workspace, and items

# The Azure CLI's tokens for the Rayfin CLI (2026-11-09, user-directed: "They should sign into Az login and then have
# everything deployed"): the Fabric API for 'rayfin up' and 'rayfin up status', the Power BI API for the app's queries,
# each as RAYFIN_TOKEN in that command's process only (Get-DemoRayfinTokenAudience), and the Power BI one for Execute
# Queries too when the connector's direct route refuses it (2026-11-09 live finding). -RayfinSignIn uses the CLI's own
# sign-in instead. The Power BI token is taken right before the app's checks (Step 7).
$rayfinToken = @{ Fabric = $null; PowerBI = $null }
if (-not $RayfinSignIn) {
    $rayfinToken.Fabric = $FabricToken
}
# Each token is taken right before the Rayfin CLI command that uses it (F16, live 2026-11-20): the Azure CLI hands out a
# cached token until about 5 minutes before it expires, and one taken at the start of a run ran out during rayfin up.
# True when it got a new one; with a -FabricToken the caller passed (no guard here), there's none to take, and that one
# is used.
$newFabricToken = {
    if (-not $guarded -or $null -eq $rayfinToken.Fabric) {
        return $false
    }
    try {
        $rayfinToken.Fabric = Get-DemoFabricToken -SubscriptionId $config['subscriptionId']
        return $true
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The Azure CLI gave no new Fabric token, so rayfin up keeps the one it has, or, after that one expired, doesn''t run again: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        return $false
    }
}
# rayfin up with a token taken right before it, and once more with a new one when the token expired during the command:
# an expiry isn't a refusal (F16). A second expiry, or a refusal, keeps its record, which the caller handles as before.
$upWithToken = {
    param([switch] $Dry)
    $null = & $newFabricToken
    $records = @(Invoke-DemoFabricAppDeployment -StagePath $stage -WorkspaceId $targetWorkspaceId -TenantId $tenantId -ItemName $itemName -DryRun:$Dry -TimeoutSeconds $TimeoutSeconds -Token $rayfinToken.Fabric -Confirm:$false)
    $expired = @($records | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' -and $_.evidence -is [System.Collections.IDictionary] -and $_.evidence['tokenExpired'] }).Count -gt 0
    if ($expired -and (& $newFabricToken)) {
        Write-DemoLog -Level Warning -Message 'The Azure CLI''s token expired during rayfin up, so rayfin up runs once more with a new one.'
        # A second expiry is recorded as a refusal, so the next deploy.ps1 starts the Rayfin CLI's own sign-in at its start.
        $records = @(Invoke-DemoFabricAppDeployment -StagePath $stage -WorkspaceId $targetWorkspaceId -TenantId $tenantId -ItemName $itemName -DryRun:$Dry -TimeoutSeconds $TimeoutSeconds -Token $rayfinToken.Fabric -RecordExpiry -Confirm:$false)
        foreach ($record in @($records | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' -and $_.evidence -is [System.Collections.IDictionary] })) {
            $record.evidence['retriedAfterExpiry'] = $true
        }
    }
    $records
}

#region Step 4-5: stage and prerequisites
$resourceGroupName = $(if ($config -and $config['prefix'] -and $config['environment']) { 'rg-{0}-{1}' -f $config['prefix'], $config['environment'] } else { '' })
$deployFile = [ordered]@{
    expectedAccount  = $(if ($config) { [string]$config['azureAccount'] } else { '' })
    expectedTenantId = $tenantId
    # Names only, for the app's Database Agent prompts: never an ID or a secret.
    resourceGroup    = $resourceGroupName
    links            = $links
}
# T2's migration assessment as Azure has it now (R924): words, numbers, and times only. The app's migration card shows it,
# with this time, while Database Hub's live view isn't available to the app; every deploy reads it again. The record's
# evidence went through JSON (New-DemoResult), which makes its times DateTime values, so they're ISO 8601 in UTC again.
$isoUtc = {
    param([object] $Value)
    if ($Value -is [datetime]) {
        $utc = if ($Value.Kind -eq [System.DateTimeKind]::Unspecified) { [datetime]::SpecifyKind($Value, [System.DateTimeKind]::Utc) } else { $Value.ToUniversalTime() }
        return $utc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return [string]$Value
}
$savedMigration = $itemsResult.evidence['t2Migration']
if ($null -ne $savedMigration) {
    $deployFile['t2Migration'] = [ordered]@{
        resource    = [string]$savedMigration['resource']
        readAt      = & $isoUtc $savedMigration['readAt']
        enabled     = [bool]$savedMigration['enabled']
        uploadedAt  = & $isoUtc $savedMigration['uploadedAt']
        targets     = $savedMigration['targets']
        recommended = $savedMigration['recommended']
    }
}
# The Copilot dock (Ask, ADR 0028): its chat relay, set up here before the app is staged, so the app's dbhub-app.json
# gets the relay's address, and the live estate function's scope. -DryRun and -CheckOnly only look for the relay.
$functionScope = $null
$ask = $null
if ($config -and $guarded -and $resourceGroupName) {
    $functionScope = @{ subscriptionId = [string]$config['subscriptionId']; resourceGroups = @($resourceGroupName) }
    $askRelay = ''
    if ($DryRun -or $CheckOnly) {
        $askRelay = Get-DemoAskRelayEndpoint -SubscriptionId ([string]$config['subscriptionId']) -ResourceGroupName $resourceGroupName
    }
    else {
        $ask = Invoke-DemoAskRelaySetup -Config $config -StagePath $stage -Confirm:$false
        $results.AddRange([object[]]@($ask.Results))
        $askRelay = [string]$ask.Endpoint
    }
    $deployFile['ask'] = [ordered]@{ relayUrl = $askRelay; estate = $true }
}
$envValues = [ordered]@{ DBHUB_FABRIC_WORKSPACE_ID = $targetWorkspaceId; DBHUB_SEMANTIC_MODEL_ID = $modelId }
$stageResults = @(Sync-DemoFabricAppStage -SourcePath $sourcePath -StagePath $stage -EnvValues $envValues -DeployFile $deployFile -FunctionScope $functionScope -WorkspaceId $targetWorkspaceId -SkipInstall:$SkipInstall -TimeoutSeconds $TimeoutSeconds -Confirm:$false)
$results.AddRange([object[]]$stageResults)
if (@($stageResults | Where-Object { $_.status -eq 'Fail' }).Count -gt 0) {
    & $skip 'FABRIC.APP.DEPLOY' 'The deploy stage isn''t ready, so nothing was deployed.'
    & $finish
}
$prerequisites = @(Test-DemoFabricAppPrerequisite -Config $config -StagePath $stage -FabricAdmin:$FabricAdmin -Token $FabricToken -UseAzureCliToken:($null -ne $rayfinToken.Fabric))
$signInResult = $prerequisites | Where-Object { $_.checkId -eq 'FABRIC.APP.SIGNIN' } | Select-Object -First 1
if ($SignIn -and $config -and $signInResult -and $signInResult.status -ne 'Pass') {
    # The one-time interactive sign-in (P14, Phase 26b): only where a person can answer it, never in CI.
    $signedIn = Connect-DemoRayfinCli -Config $config -StagePath $stage -Confirm:$false
    $prerequisites = @($prerequisites | ForEach-Object { if ($_.checkId -eq 'FABRIC.APP.SIGNIN') { $signedIn } else { $_ } })
}
$settingIds = @(@($app['tenantSettings']) | ForEach-Object { [string]$_['checkId'] })
$tenantSettings = @($prerequisites | Where-Object { $_.checkId -in $settingIds })
$results.AddRange([object[]]@($prerequisites | Where-Object { $_.checkId -notin $settingIds }))
$blocking = @($prerequisites | Where-Object { ($_.checkId -eq 'FABRIC.APP.NODE' -and $_.status -in 'Fail', 'Manual action required') -or ($_.checkId -eq 'FABRIC.APP.SIGNIN' -and $_.status -ne 'Pass') })
#endregion Step 4-5: stage and prerequisites

#region Step 5b: Manage's settings
# The app's Manage function (ADR 0029) checks each caller with the app's own keys, at the app's API, and runs
# NB_DatabaseHub_Control for the operators: the deployer and the users of the demo's admin group, read again on every
# deploy (FABRIC.APP.OPERATORS). When they can't be read, the app keeps exactly the list it has, from this stage's record
# and the resource group's tag (2026-12-03). They go into the stage before rayfin up builds the function;
# FABRIC.APP.ACTIONS says how Manage sends its actions once the app is deployed.
$manage = $null
$manageResult = $null
$operatorResult = $null
$manageWritten = $false
if ($config -and $guarded -and -not $CheckOnly -and -not $DryRun -and $blocking.Count -eq 0 -and $capacityReady) {
    $operatorResult = Resolve-DemoFabricAppOperator -Config $config -StagePath $stage
    $results.Add($operatorResult)
    $manage = @{ StagePath = $stage; ControlWorkspaceId = [string]$itemsResult.evidence['controlWorkspaceId']; ControlNotebookId = [string]$itemsResult.evidence['controlNotebookId']; Operator = @($operatorResult.evidence['operators']); Config = $config }
    $manageResult = Set-DemoFabricAppManageSetting @manage -Confirm:$false
    $manageWritten = $manageResult.evidence -is [System.Collections.IDictionary] -and [bool]$manageResult.evidence['written']
}
# The incident log's settings (ADR 0032): the demo's lakehouse, beside Manage's, before rayfin up builds the functions. The
# log checks its callers with Manage's settings, so FABRIC.APP.INCIDENTLOG is decided after the deploy, with OneLake's side
# of the log's path checked by a probe (Test-DemoIncidentLogStorage).
$incidentLog = $null
# How many operators Manage's settings have; -1 when that's unknown, never 0 for a count that isn't there.
$operatorCountOf = { if ($null -ne $manageResult -and $manageResult.evidence -is [System.Collections.IDictionary] -and $manageResult.evidence.Contains('operators')) { [int]$manageResult.evidence['operators'] } else { -1 } }
if ($null -ne $manage) {
    $incidentLog = @{ StagePath = $stage; WorkspaceId = $targetWorkspaceId; LakehouseId = [string]$itemsResult.evidence['lakehouseId']; LakehouseName = [string]$itemsResult.evidence['lakehouseName']; OperatorCount = (& $operatorCountOf) }
    $null = Set-DemoFabricAppIncidentLogSetting @incidentLog -Confirm:$false
}
#endregion Step 5b: Manage's settings

#region Step 6: deploy
$hostingUrl = ''
$itemUrl = ''
$deployed = $false
$deployResult = $null
if ($CheckOnly) {
    Write-DemoLog -Message 'Checking the deployed app only (-CheckOnly).'
}
elseif ($blocking.Count -gt 0) {
    & $skip 'FABRIC.APP.DEPLOY' ('Not deployed: {0} needs attention first.' -f (($blocking | ForEach-Object { $_.checkId }) -join ', '))
}
elseif (-not $capacityReady) {
    & $skip 'FABRIC.APP.DEPLOY' 'Not deployed: the workspace isn''t on an Active Fabric capacity (FABRIC.P5.CAPACITY), and rayfin up would try to start a trial or assign one.'
}
elseif ($PSCmdlet.ShouldProcess("Fabric app '$itemName' in Fabric workspace $targetWorkspaceId", $(if ($DryRun) { 'Validate with rayfin up --dry-run' } else { 'Deploy with rayfin up' }))) {
    $deploy = @(& $upWithToken -Dry:$DryRun)
    $refused = @($deploy | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' -and $_.evidence -is [System.Collections.IDictionary] -and $_.evidence['tokenRefused'] }) | Select-Object -First 1
    if ($refused) {
        # Fabric refused the Azure CLI's token: the Rayfin CLI's own sign-in deploys instead (2026-11-09). Without one,
        # -SignIn opens its browser sign-in here; deploy.ps1 starts it at the start of its next run (out/fabric-app-auth.json).
        # A token that expired, and expired again with a new one, comes here too (F16); one that expired with no new one to
        # take (a -FabricToken the caller passed, or the Azure CLI gave none) didn't run again, and says so.
        $refusal = [string]$refused.evidence['refusal']
        $expiredKind = if (-not $refused.evidence['tokenExpired']) { '' } elseif ($refused.evidence['retriedAfterExpiry']) { 'again' } else { 'once' }
        $lead = switch ($expiredKind) {
            'again' { 'The Azure CLI''s token expired during rayfin up, and again with a new one' }
            'once' { 'The Azure CLI''s token expired during rayfin up, and no new one was available' }
            default { 'Fabric refused the Azure CLI''s token for rayfin up' }
        }
        $short = switch ($expiredKind) {
            'again' { 'The Azure CLI''s token expired twice' }
            'once' { 'The Azure CLI''s token expired' }
            default { 'Fabric refused the Azure CLI''s token' }
        }
        $rayfinToken.Fabric = $null
        $own = @(Test-DemoFabricAppPrerequisite -Config $config -StagePath $stage -Token $FabricToken | Where-Object { $_.checkId -eq 'FABRIC.APP.SIGNIN' }) | Select-Object -First 1
        if ($SignIn -and $config -and ($null -eq $own -or $own.status -ne 'Pass')) {
            $own = Connect-DemoRayfinCli -Config $config -StagePath $stage -Confirm:$false
        }
        for ($index = 0; $index -lt $results.Count; $index++) {
            if ($null -ne $own -and $results[$index].checkId -eq 'FABRIC.APP.SIGNIN') {
                $results[$index] = $own
            }
        }
        $signedIn = $null -ne $own -and $own.status -eq 'Pass'
        if (-not $signedIn -and $null -ne $own -and [string]$own.message) {
            # The app's summary on the status page leads with this record, so it names the refusal first.
            $own.message = '{0} (FABRIC.APP.TOKEN), and {1}{2}' -f $short, $own.message.Substring(0, 1).ToLowerInvariant(), $own.message.Substring(1)
        }
        $tokenMessage = if ($signedIn) { '{0}, so the Rayfin CLI''s own sign-in deploys the app: {1}' -f $lead, $refusal } else { '{0}, and the Rayfin CLI isn''t signed in to the demo''s tenant, so the app wasn''t deployed: {1}' -f $lead, $refusal }
        # An expiry with no new token to take (F16) isn't a refusal, and nothing recorded one, so the next run takes a fresh
        # token instead of starting a sign-in.
        $tokenFix = if ($signedIn) {
            ''
        }
        elseif ($expiredKind -eq 'once') {
            'Run ./scripts/deploy.ps1 again: it tries again with a fresh token from the Azure CLI. Or run ./scripts/configure-fabric-app.ps1 -SignIn: it opens a browser for your sign-in as the demo''s Fabric user, then deploys the app.'
        }
        else {
            'Run ./scripts/configure-fabric-app.ps1 -SignIn: it opens a browser for your sign-in as the demo''s Fabric user, then deploys the app. The next ./scripts/deploy.ps1 starts that sign-in at its start too.'
        }
        $results.Add((New-DemoResult -CheckId 'FABRIC.APP.TOKEN' -Area 'fabric' -Target 'tenant' -Status 'Warning' -Message $tokenMessage -Evidence ([ordered]@{ refusal = $refusal; fallback = $(if ($signedIn) { 'rayfinSignIn' } else { 'none' }); signInNeeded = (-not $signedIn) }) -Remediation $tokenFix -DocUrl 'https://learn.microsoft.com/fabric/apps/cli-reference'))
        $deploy = if ($signedIn) {
            @(Invoke-DemoFabricAppDeployment -StagePath $stage -WorkspaceId $targetWorkspaceId -TenantId $tenantId -ItemName $itemName -DryRun:$DryRun -TimeoutSeconds $TimeoutSeconds -Confirm:$false)
        }
        else {
            @(New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message ('Not deployed: {0} (FABRIC.APP.TOKEN), and the Rayfin CLI isn''t signed in to the demo''s tenant (FABRIC.APP.SIGNIN).' -f $short) -Evidence ([ordered]@{ tokenRefused = $true; signInNeeded = $true }) -Remediation 'Run ./scripts/configure-fabric-app.ps1 -SignIn: it opens a browser for your sign-in, then deploys the app.' -DocUrl 'https://learn.microsoft.com/fabric/apps/deploy-app')
        }
    }
    $results.AddRange([object[]]$deploy)
    $deployResult = $deploy | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' } | Select-Object -First 1
    if ($deployResult -and $deployResult.status -eq 'Pass') {
        $deployed = $true
        $hostingUrl = [string]$deployResult.evidence['hostingUrl']
        $itemUrl = [string]$deployResult.evidence['itemUrl']
    }
    if ($deployed -and -not $DryRun -and $null -ne $manage) {
        # A first deploy: rayfin up recorded the app's API only now, so Manage's settings get it, and the app deploys once
        # more, so that its function checks callers there (about a minute, once). Later deploys find it in the record. Only
        # when that lets Manage send (2026-11-19): while something else is missing, such as NB_DatabaseHub_Control before
        # deploy.ps1 puts it in Fabric, Manage copies each request either way, and the next deploy, which deploy.ps1 runs
        # once the notebook is there (Complete-DemoInsightsAppManage), reads the API from the record.
        $after = Set-DemoFabricAppManageSetting @manage -Confirm:$false
        $api = [string]$after.evidence['apiUrl']
        if ($api -and $api -ne [string]$manageResult.evidence['apiUrl'] -and $after.evidence['functionsEnabled'] -and $after.evidence['written'] -and [string]$after.status -eq 'Pass') {
            $again = @(& $upWithToken)
            $againResult = $again | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' } | Select-Object -First 1
            if ($null -eq $againResult -or $againResult.status -ne 'Pass') {
                $after = New-DemoResult -CheckId 'FABRIC.APP.ACTIONS' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('The app''s second deploy, with Manage''s settings, didn''t pass ({0}), so the app copies each request for Run all in NB_DatabaseHub_Control until its next deploy.' -f $(if ($againResult) { $againResult.message } else { 'no result' })) -Evidence $after.evidence -Remediation 'Run ./scripts/configure-fabric-app.ps1 again.' -DocUrl 'https://learn.microsoft.com/fabric/apps/functions'
            }
            else {
                $after.evidence['redeployed'] = $true
            }
        }
        $manageResult = $after
    }
}
else {
    & $skip 'FABRIC.APP.DEPLOY' 'Skipped at the confirmation prompt.'
}
if ($deployed -and $null -ne $manageResult) {
    $results.Add($manageResult)
}
# FABRIC.APP.INCIDENTLOG (ADR 0032), once the app is deployed: its settings again, now that the record has the app's API,
# and a probe of OneLake's side of the log's path with your own token, which the app's owner, its functions' identity,
# usually is. A function's own call needs an app session, which only a person in a browser opens.
if ($deployed -and -not $DryRun -and $null -ne $incidentLog) {
    # Manage's result after the deploy, which may have written its settings again.
    $incidentLog['OperatorCount'] = & $operatorCountOf
    $results.Add((Set-DemoFabricAppIncidentLogSetting @incidentLog -CheckStorage -SubscriptionId ([string]$config['subscriptionId']) -Confirm:$false))
}
# Which operators the app has now (2026-12-03): recorded after a deploy, so a later run that can't read them from
# Microsoft Graph keeps exactly these; forgotten after a rayfin up that didn't pass with another list, since the app may
# have either (Update-DemoFabricAppOperatorRecord). A deploy without Manage's settings went out with none.
if (-not $DryRun -and $null -ne $deployResult) {
    # New-DemoResult's evidence reads an ISO 8601 time back as a DateTime: the record keeps it as text.
    $resolved = if ($null -ne $operatorResult -and $operatorResult.evidence -is [System.Collections.IDictionary]) { $operatorResult.evidence['resolvedUtc'] } else { '' }
    $record = @{
        Config      = $config
        StagePath   = $stage
        Outcome     = $(if ($deployed) { 'Deployed' } else { 'Uncertain' })
        Operator    = @(if ($manageWritten) { $manage.Operator })
        ResolvedUtc = $(if ($resolved -is [datetime]) { $resolved.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) } else { [string]$resolved })
        Guarded     = $guarded
    }
    $recorded = Update-DemoFabricAppOperatorRecord @record -Confirm:$false
    if ($null -ne $operatorResult -and $operatorResult.evidence -is [System.Collections.IDictionary]) {
        $operatorResult.evidence['record'] = $recorded
    }
}
# The live estate (R924, found live 2026-11-19): Database Hub answers HTTP 401 "Authentication failed for all
# authenticators" to the token Fabric gives the app's functions, so the estate function reads nothing, and the app's
# pages and Ask say so in one sentence. No setting or role fixes that, and a script can't call the function to check it
# (Fabric runs it only for a person signed in to the app), so this says what still works: Not supported, never a Fail.
if ($deployed -and -not $DryRun) {
    $estateDoc = 'https://learn.microsoft.com/fabric/apps/functions-connect-external-resources'
    $saved = $deployFile['t2Migration']
    $readiness = if ($null -ne $saved) {
        'T2''s migration readiness as Azure had it at this deploy ({0})' -f $saved['readAt']
    }
    else {
        'T2''s Azure portal path to its migration assessment (Azure had no assessment result for T2 at this deploy; the next ./scripts/deploy.ps1 reads it again)'
    }
    $estateEvidence = [ordered]@{ functionDeployed = ($null -ne $functionScope); invoked = $false; finding = 'R924'; t2MigrationReadAt = $(if ($null -ne $saved) { [string]$saved['readAt'] } else { '' }) }
    if ($null -eq $functionScope) {
        $estateMessage = 'The live estate function has no scope in this run (no configuration, or no subscription guard), so it reads nothing. The app shows the saved history and {0}; Database Hub shows the live estate.' -f $readiness
        $results.Add((New-DemoResult -CheckId 'FABRIC.APP.ESTATE' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message $estateMessage -Evidence $estateEvidence -Remediation 'Run ./scripts/configure-fabric-app.ps1 with the configuration, which writes the function''s scope.' -DocUrl $estateDoc))
    }
    else {
        $estateMessage = 'The app''s live views aren''t supported yet: Database Hub refuses the sign-in that Fabric gives the app''s functions (HTTP 401, found live 2026-11-19, R924), so the app''s pages and Ask say in one sentence that its live view isn''t available. What works: the app shows the saved history and {0}, and Database Hub''s own pages show the live estate. Nothing to fix here: the function asks Database Hub on every read, so Overview''s Live now shows tiles once Database Hub accepts that sign-in. A script can''t call the function to check it, because Fabric runs it only for a person signed in to the app.' -f $readiness
        $results.Add((New-DemoResult -CheckId 'FABRIC.APP.ESTATE' -Area 'fabric' -Target 'fabric' -Status 'Not supported' -Message $estateMessage -Evidence $estateEvidence -DocUrl $estateDoc))
    }
}
#endregion Step 6: deploy

#region Step 7: checks
if ($DryRun) {
    & $skip 'FABRIC.APP.CONNECTOR' 'Dry run: the deployed app wasn''t checked.'
}
elseif ($deployed -or $CheckOnly) {
    if ($CheckOnly -and @($prerequisites | Where-Object { $_.checkId -eq 'FABRIC.APP.SIGNIN' -and $_.status -ne 'Pass' }).Count -gt 0) {
        & $skip 'FABRIC.APP.CONNECTOR' 'The Rayfin CLI isn''t signed in to the demo''s tenant, so the connector wasn''t checked.'
    }
    else {
        # The workspace and model for Execute Queries, and whether this run deployed the app, for the browser check's note.
        # The Azure CLI's Power BI token for the app's queries, taken right before them (F16). It needs the subscription guard
        # this script ran; with a -FabricToken the caller passed, there's none, and the app's queries are checked only with
        # -RayfinSignIn (Test-DemoFabricApp warns).
        if (-not $RayfinSignIn -and $config -and $guarded) {
            try {
                $rayfinToken.PowerBI = Get-DemoPowerBIToken -SubscriptionId ([string]$config['subscriptionId'])
            }
            catch {
                Write-DemoLog -Level Warning -Message ('The Azure CLI gave no Power BI token, so the Insights app''s queries can''t be checked (FABRIC.APP.CONNECTOR says so; -RayfinSignIn checks them with the Rayfin CLI''s own sign-in): {0}' -f (Protect-DemoText -Text $_.Exception.Message))
            }
        }
        $check = @{ StagePath = $stage; HostingUrl = $hostingUrl; ItemUrl = $itemUrl; Queries = $Queries; Token = $rayfinToken.PowerBI; WorkspaceId = $targetWorkspaceId; SemanticModelId = $modelId; Deployed = $deployed; RayfinSignIn = [bool]$RayfinSignIn }
        $results.AddRange([object[]]@(Test-DemoFabricApp @check))
    }
}
else {
    & $skip 'FABRIC.APP.CONNECTOR' 'The app wasn''t deployed in this run, so it wasn''t checked. Run with -CheckOnly to check the deployed app.'
}
#endregion Step 7: checks

#region Step 8: Ask's relay and its origin
# The relay serves the app's hosting origin only; rayfin up names it, so the relay is set again when it differs. Then the
# relay is woken and checked as the app reaches it, and the tenant setting that would block it is read. Never a Fail.
# -CheckOnly changes nothing: it checks the relay it found, with the origin of the app's last deployment.
if ($null -ne $ask -and [string]$ask.Endpoint -and -not $DryRun) {
    $origin = Get-DemoFabricAppOrigin -HostingUrl $hostingUrl -StagePath $stage
    if ($origin -and $origin -ne [string]$ask.AllowedOrigins) {
        $again = Invoke-DemoAskRelaySetup -Config $config -AllowedOrigin $origin -Confirm:$false
        $kept = @($results | Where-Object { $_.checkId -ne 'ASK.RELAY' })
        $results.Clear()
        $results.AddRange([object[]]$kept)
        $results.AddRange([object[]]@($again.Results))
        $ask = $again
    }
    if ([string]$ask.Endpoint) {
        $results.AddRange([object[]]@(Test-DemoAskRelay -Endpoint ([string]$ask.Endpoint) -Origin $origin -ClientIdSource ([string]$ask.ClientIdSource)))
    }
    $results.Add((Test-DemoAskCspSetting -Config $config -Token $FabricToken))
}
elseif ($CheckOnly -and $config -and $guarded -and $resourceGroupName) {
    if ($askRelay) {
        $origin = Get-DemoFabricAppOrigin -HostingUrl $hostingUrl -StagePath $stage
        $ownClientId = $config['ask'] -is [System.Collections.IDictionary] -and ([string]$config['ask']['githubClientId']).Trim()
        $results.AddRange([object[]]@(Test-DemoAskRelay -Endpoint $askRelay -Origin $origin -ClientIdSource $(if ($ownClientId) { 'config' } else { 'pinned' })))
    }
    else {
        $results.Add((New-DemoResult -CheckId 'ASK.RELAY.HEALTH' -Area 'fabric' -Target 'subscription' -Status 'Not selected' -Message 'Ask''s chat relay isn''t deployed in this environment, so it wasn''t checked; the Copilot dock says Ask isn''t deployed.' -Remediation 'Run ./scripts/configure-fabric-app.ps1 (or ./scripts/deploy.ps1): it deploys the relay, and ASK.RELAY says why when it can''t.' -DocUrl 'https://learn.microsoft.com/azure/container-apps/overview'))
    }
    $results.Add((Test-DemoAskCspSetting -Config $config -Token $FabricToken))
}
#endregion Step 8: Ask's relay and its origin

# Without -FabricAdmin, tenant settings can't be read, but the check each one gates proves it's on for the operator:
# creating or updating the item (Fabric Apps), and a DAX query through the connector (Execute Queries).
foreach ($setting in @($app['tenantSettings'])) {
    $current = $tenantSettings | Where-Object { $_.checkId -eq [string]$setting['checkId'] } | Select-Object -First 1
    $proof = $results | Where-Object { $_.checkId -eq [string]$setting['verifiedBy'] -and $_.status -eq 'Pass' } | Select-Object -First 1
    if ($current -and $current.status -eq 'Manual action required' -and -not $FabricAdmin -and $proof) {
        $current = New-DemoResult -CheckId ([string]$setting['checkId']) -Area 'fabric' -Target 'tenant' -Status 'Pass' -Message ('The Fabric tenant setting "{0}" is enabled for the operator: {1} passed, and the setting gates it (verified functionally; reading the setting itself needs -FabricAdmin).' -f $setting['title'], $setting['verifiedBy']) -Evidence @{ checkedThroughApi = $false; verifiedBy = [string]$setting['verifiedBy'] } -DocUrl ([string]$setting['docUrl'])
    }
    if ($current) {
        $results.Add($current)
    }
}

& $finish
