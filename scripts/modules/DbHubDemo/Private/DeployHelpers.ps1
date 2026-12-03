function Get-DemoResourceGroupName {
    # rg-<prefix>-<environment>, the demo resource group (ADR 0002). Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    return ('rg-{0}-{1}' -f $Config['prefix'], $Config['environment'])
}

function Get-DemoMainDeploymentName {
    # The template's subscription-scope deployment record: <prefix>-<environment>-main, which is dbhub-demo-main with the
    # defaults, as before. With the prefix in it (Phase 28), an environment with its own prefix, such as a throwaway proof,
    # never replaces, reads, or deletes another environment's record. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $prefix = if ([string]$Config['prefix']) { [string]$Config['prefix'] } else { 'dbhub' }
    return ('{0}-{1}-main' -f $prefix, $Config['environment'])
}

function Get-DemoHostVmName {
    # The T2 VM: archost01 (nested, the default) or arcsql01 (evaluation-only mode, ADR 0006). Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    if ([string]$Config['t2Mode'] -eq 'EvaluationOnlyAzureVm') {
        return 'arcsql01'
    }
    return 'archost01'
}

function Get-DemoVmTarget {
    # The result target for a demo VM (ADR 0012): T1 for sqlvm01, T2 for the T2 VM. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $VmName
    )

    if ($VmName -eq 'sqlvm01') {
        return 'T1'
    }
    return 'T2'
}

function Get-DemoDeploymentStateTagName {
    # The resource group tags that hold deploy.ps1's state, so -Resume works from any machine and from
    # GitHub Actions (plan section 9.2). Internal.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    return [ordered]@{
        Stage             = 'DbHubDeployStage'
        StageUtc          = 'DbHubDeployStageUtc'
        BundleSha256      = 'DbHubBundleSha256'
        BundleChunkCount  = 'DbHubBundleChunks'
        RunnerSha256      = 'DbHubRunnerSha256'
        RunnerChunkCount  = 'DbHubRunnerChunks'
        BundleSentTo      = 'DbHubBundleSentTo'
        RunnerSentTo      = 'DbHubRunnerSentTo'
        NetworkMode       = 'DbHubNetworkMode'
        T3UseFreeLimit    = 'DbHubT3FreeOffer'
        T3AdminGroupName  = 'DbHubT3AdminGroup'
        BastionExpiresUtc = 'DbHubBastionExpiresUtc'
        HostPasswordSet   = 'DbHubHostPasswordUtc'
        TrackT1           = 'DbHubTrackT1'
        TrackT2           = 'DbHubTrackT2'
        TrackT4           = 'DbHubTrackT4'
        TrackFabric       = 'DbHubTrackFabric'
        # 2026-11-16: the Fabric content (Get-DemoFabricContentSha256) that the Fabric step last published in full, the
        # notebooks, the history model and report, the dashboard, and the Insights app, so a resume publishes them again
        # when this copy of the scripts has other ones (Get-DemoFabricContentReopen). Empty before 2026-11-16.
        FabricSha256      = 'DbHubFabricSha256'
        # 2026-11-19 (ADR 0029): the NB_DatabaseHub_Control item ID that the Insights app's Manage was last deployed with,
        # empty when the app was deployed before the notebook was in Fabric, so a resume deploys the app once more after the
        # control's Fabric part (Get-DemoInsightsAppManageGap). Empty before 2026-11-19.
        AppControlNotebookId = 'DbHubAppControlNotebook'
        # 2026-12-03: the fingerprint (SHA-256) of the operators the Insights app's Manage was last deployed with, which
        # configure-fabric-app.ps1 writes after each deploy with Manage's settings and clears after one that failed, so a run
        # that can't read the operators from Microsoft Graph keeps this machine's record of them only while it's still the
        # list the app has (Get-DemoFabricAppKeptOperator). Empty before 2026-12-03.
        AppOperators         = 'DbHubAppOperators'
        T2Source          = 'DbHubT2Source'
        # fabric.manageCapacity (Phase 26b): the capacity start-demo.ps1 resumed, "<resource group>/<name>", and when.
        FabricCapacityResumed    = 'DbHubFabricCapacityResumed'
        FabricCapacityResumedUtc = 'DbHubFabricCapacityResumedUtc'
        # Phase 28: until when the PaygWizard guided stop's request on the T2 host is valid (empty when there's none), and the
        # size T4's fallback settled on for later runs (since T4's 4-vCore default, 2026-11-04, under a new name, so Phase 28's
        # DbHubT4Sku isn't read): Standard_D4ads_v5, Standard_D2ds_v5 (after its cost check), the size an existing server kept
        # when Azure refused to scale it to the default, None (left out; the 2-vCore step is checked again), or Refused.
        GuidedStopUtc            = 'DbHubGuidedStopUtc'
        T4Sku                    = 'DbHubT4Size'
        # 2026-11-09: the sizes Azure refused for T4, the one the configuration asks for first, with the zones tried and when
        # (ConvertTo-DemoT4RefusedRecord), so DbHubT4Size holds only while the configuration asks for that size, and the
        # size change's notice can say what was tried.
        T4Refused                = 'DbHubT4Refused'
        # Phase 28 review follow-up: when the T2 host's loader started a bootstrap generation that nobody has seen finish (empty
        # when none runs), so deploy.ps1's watchdog never restarts the host during its guest build (Get-DemoHostRestartBlocker).
        T2BuildUtc               = 'DbHubT2BuildUtc'
        # 2026-11-09: the T2 guest's own install mode as its host reports it (JumpstartImage, PaygWizard, ProductKey, or
        # Developer) once nothing is left to set up in it, so a golden capture tags its snapshot with the guest's real mode
        # (Get-DemoT2GuestInstallMode).
        T2InstallMode            = 'DbHubT2InstallMode'
        # 2026-11-13 (ADR 0025): T4's read replica. T4Replica is Session once deploy.ps1 has set the replica up for this
        # environment (start-demo.ps1 creates it for each session, stop-demo.ps1 deletes it); an environment without it was
        # deployed before the replica, and the lifecycle scripts point to ./scripts/deploy.ps1. T4ReplicaSize is the size and
        # zone the last replica was created with ("Standard_D4ds_v5@any"), where the next one starts while it still fits T4.
        T4Replica                = 'DbHubT4Replica'
        T4ReplicaSize            = 'DbHubT4ReplicaSize'
        # 2026-11-19 (ADR 0027): T5's container lifecycle. Session once deploy.ps1 (or grant-safety-stop.ps1, start-demo.ps1,
        # stop-demo.ps1) found that the session control's role can create the container, so the stop paths delete it and the
        # start paths create it again; AlwaysOn while it can't, so nothing deletes it (a session never runs without it); empty
        # in an environment deployed before then, where nothing deletes it either. The runbooks read it (Get-DbHubT5Lifecycle).
        T5Container              = 'DbHubT5Container'
        # 2026-11-14: the busy marker (BusyMarkerHelpers.ps1). Until when a deploy.ps1 run, or a session, that's still going
        # keeps the nightly stop waiting (ISO 8601 UTC; empty when none), and who set it: deploy, deploy-grace (a run the
        # nightly stop waited for, which ended), or session. The safety stop's runbook reads them (Get-DbHubBusyMarker).
        BusyUntilUtc             = 'DbHubBusyUntilUtc'
        BusyBy                   = 'DbHubBusyBy'
        # 2026-11-21 (F25): the times (HHmm, comma-separated) the VMs' auto-shutdown is at when the busy marker's steps left
        # it away from autoShutdownTime (Sync-DemoAutoShutdownForBusy), empty once it's back. The control's runbook reads it
        # (Get-DbHubMovedShutdownUtc): its role has no DevTest Labs action, so a session ends before the earliest. It outlives
        # the marker, which a session overwrites, so start-demo.ps1, stop-demo.ps1, and status.ps1 still see it.
        AutoShutdownMoved        = 'DbHubAutoShutdownMoved'
        # 2026-11-17: the Fabric workspaces this environment uses, by ID: the demo's, and the one with the control notebook
        # (its own workspace, or the demo's when the notebook is in its folder). destroy.ps1 in another environment keeps a
        # workspace that one of these names, or that an environment without them might use (Get-DemoFabricWorkspaceGuard).
        FabricWorkspaceId        = 'DbHubFabricWorkspaceId'
        ControlWorkspaceId       = 'DbHubControlWorkspaceId'
        # 2026-11-19 (review of T5): when Azure didn't create T5's account and deploy.ps1 deployed the rest without it (UTC),
        # so a resume leaves T5 out instead of starting from preflight (Resolve-DemoT5LeftOut); a template run that creates
        # T5 clears it.
        T5Refused                = 'DbHubT5Refused'
        # 2026-11-19 (review of the stop at the end of an update): when the last start-demo.ps1 began (UTC), written before it
        # starts anything, so deploy.ps1's stop at the end of an update leaves a session that began during the run alone,
        # also one with no auto-stop (Get-DemoUpdateStopSession).
        StartDemoUtc             = 'DbHubStartDemoUtc'
        # 2026-11-19 (dbhubfn): when an Arc onboarding of T2's guest began whose sign-in data sweep hasn't passed yet (UTC;
        # empty when none is owed), written before the onboarding's Run Command, so a later run sweeps and verifies again
        # by itself, whatever the host's state, until it passes (Invoke-DemoArcOnboarding).
        ArcSweepUtc              = 'DbHubArcSweepUtc'
    }
}

function Get-DemoDeploymentStageName {
    # deploy.ps1's stages, in order (plan section 9.2). Internal.
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    return @('Preflight', 'Infrastructure', 'Artifacts', 'Bootstraps', 'T3', 'T4', 'Activity', 'Monitoring', 'T2', 'Fabric', 'Validation')
}

function Test-DemoDeploymentStageReached {
    # True when the recorded stage is this stage or a later one. The recorded stage never moves past an open
    # stage (Manual action required), so a stage that's reached is finished. Internal.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()]
        [string] $Recorded,

        [Parameter(Mandatory)]
        [string] $Stage
    )

    $stages = @(Get-DemoDeploymentStageName)
    if ($Recorded -notin $stages -or $Stage -notin $stages) {
        return $false
    }
    return ([array]::IndexOf($stages, $Recorded) -ge [array]::IndexOf($stages, $Stage))
}

function Get-DemoPinnedApiVersion {
    # The API version config/versions.json pins for a resource type that scripts call through az rest. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $ResourceType
    )

    $versions = Get-Content -LiteralPath (Join-Path -Path $script:RepoRoot -ChildPath 'config/versions.json') -Raw | ConvertFrom-Json -AsHashtable
    $apiVersion = [string]$versions.apiVersions[$ResourceType]
    if (-not $apiVersion) {
        throw ('config/versions.json has no API version for {0}.' -f $ResourceType)
    }
    return $apiVersion
}

function Get-DemoExistingVmName {
    # Names of the demo VMs that exist in the resource group; empty when the group doesn't exist. Internal.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $result = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('vm', 'list', '--resource-group', (Get-DemoResourceGroupName -Config $Config), '--query', '[].name', '--output', 'json') -AllowFailure
    if ($result.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace([string]$result.StdOut)) {
        return @()
    }
    return @(([string]$result.StdOut | ConvertFrom-Json) | Where-Object { $_ } | ForEach-Object { [string]$_ })
}

function Test-DemoResourceGroupExist {
    # True when the demo resource group exists. Internal.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $result = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('group', 'exists', '--name', (Get-DemoResourceGroupName -Config $Config)) -AllowFailure
    return ($result.ExitCode -eq 0 -and ([string]$result.StdOut).Trim() -eq 'true')
}

function Get-DemoBudgetStartDate {
    <#
    .SYNOPSIS
    The existing budget's start date (yyyy-MM-dd, UTC), or empty when there's no budget yet. A redeployment must keep
    it: the template's default is the first day of the current month, and Azure refuses to change a budget's start
    date. Internal.

    .DESCRIPTION
    Reads timePeriod.startDate as the text the API returns (az rest with --query and --output tsv) and converts it to
    a UTC date with the invariant culture, whatever the machine's time zone or culture. Phase 28 live finding
    (2026-11-02): the whole budget went through ConvertFrom-Json, which in PowerShell 7 turns an ISO 8601 string into a
    DateTime whose text is "10/01/2026 00:00:00", so the date was never found, the template sent the first day of the
    current month, and every redeploy in a later month than the budget's own failed at the budget ("Start date of
    budgets cannot be updated"). Not found (HTTP 404: no budget yet, or no resource group) returns '' quietly; any
    other failure, or a date that isn't the first of a month, logs one redacted Warning and returns '', as before.
    The budget is read at its resource group's scope even when the group doesn't exist, because a budget there
    outlives the group (live, 2026-10-22).
    Sources: https://learn.microsoft.com/rest/api/consumption/budgets/get,
    https://learn.microsoft.com/rest/api/consumption/budgets/create-or-update (the start date must be the first of a
    month), https://learn.microsoft.com/cli/azure/reference-index#az-rest
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $subscriptionId = [string]$Config['subscriptionId']
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $budgetName = 'budget-{0}-{1}' -f $Config['prefix'], $Config['environment']
    $url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Consumption/budgets/{2}?api-version={3}' -f $subscriptionId, $resourceGroupName, $budgetName, (Get-DemoPinnedApiVersion -ResourceType 'Microsoft.Consumption/budgets')
    $read = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('rest', '--method', 'get', '--url', $url, '--query', 'properties.timePeriod.startDate', '--output', 'tsv') -AllowFailure
    if ($read.ExitCode -ne 0) {
        if (Test-DemoAzNotFound -Text ([string]$read.StdErr)) {
            return ''
        }
        $why = Get-DemoDeploymentErrorText -Text ([string]$read.StdErr) -MaxLength 400
    }
    else {
        $raw = ([string]$read.StdOut).Trim()
        $start = ConvertTo-DemoUtcDateTime -Value $raw
        if ($null -ne $start -and $start.Day -eq 1) {
            return $start.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        $why = if ($raw) { 'Azure returned "{0}", not the first day of a month' -f (Get-DemoDeploymentErrorText -Text $raw -MaxLength 100) } else { 'Azure returned no start date' }
    }
    Write-DemoLog -Level Warning -Message ('The start date of the budget {0} couldn''t be read ({1}), so the template sends the first day of this month. In a later month than the budget''s own, Azure refuses that change and the template fails at the budget; DEPLOY.TEMPLATE then says how to recreate it.' -f $budgetName, ($why -replace '\s+', ' ').Trim())
    return ''
}

function Get-DemoDeploymentErrorText {
    # The error text of a failed 'az deployment' call, redacted and shortened for a result message. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text,

        [ValidateRange(100, 4000)]
        [int] $MaxLength = 1200
    )

    $clean = (Protect-DemoText -Text ([string]$Text)).Trim()
    if ($clean.Length -gt $MaxLength) {
        $clean = $clean.Substring(0, $MaxLength) + '...'
    }
    return $clean
}

function Get-DemoOperationError {
    <#
    .SYNOPSIS
    The innermost error (Code and Message) in a failed deployment operation's statusMessage, or $null. Internal.

    .DESCRIPTION
    A statusMessage holds an error ({ error: { code, message, details } }, with or without status), and a resource
    provider's own error body can arrive as JSON text in a message. Each level's first detail is followed, and a
    message that is a JSON error is read too, at most 8 levels. A level without a code keeps the code above it; with
    no code at all, the operation's statusCode (BadRequest, for example) is used.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]
        [object] $StatusMessage,

        [AllowEmptyString()]
        [string] $StatusCode = ''
    )

    $code = ''
    $message = ''
    $node = $StatusMessage
    for ($level = 0; $level -lt 8 -and $null -ne $node; $level++) {
        if ($node -is [string]) {
            $text = $node.Trim()
            $parsed = $null
            if ($text.StartsWith('{', [System.StringComparison]::Ordinal)) {
                try {
                    $parsed = $text | ConvertFrom-Json -Depth 32 -ErrorAction Stop
                }
                catch {
                    $parsed = $null
                }
            }
            if ($null -eq $parsed) {
                if ($text) {
                    $message = $text
                }
                break
            }
            $node = $parsed
            continue
        }
        $wrapped = Get-DemoMemberValue -InputObject $node -Name 'error'
        if ($null -ne $wrapped) {
            $node = $wrapped
            continue
        }
        $levelCode = [string](Get-DemoMemberValue -InputObject $node -Name 'code')
        if ($levelCode) {
            $code = $levelCode
        }
        $levelMessage = [string](Get-DemoMemberValue -InputObject $node -Name 'message')
        if ($levelMessage) {
            $message = $levelMessage
        }
        # Assigned first: Get-DemoMemberValue returns an array as one object.
        $detailValue = Get-DemoMemberValue -InputObject $node -Name 'details'
        $details = @(@($detailValue) | Where-Object { $null -ne $_ })
        if ($details.Count -gt 0) {
            $node = $details[0]
            continue
        }
        if ($levelMessage.Trim().StartsWith('{', [System.StringComparison]::Ordinal)) {
            $node = $levelMessage
            continue
        }
        break
    }
    if (-not $code) {
        $code = $StatusCode
    }
    if (-not $code -and -not $message) {
        return $null
    }
    return [pscustomobject]@{ Code = $code; Message = $message }
}

function Read-DemoFailedOperation {
    <#
    .SYNOPSIS
    Adds the innermost errors of one deployment's failed operations to -State's Errors, following each failed nested
    deployment. Returns whether the operations could be read. Internal; Get-DemoDeploymentFailure calls it.

    .DESCRIPTION
    'az deployment operation group list' for a deployment in a resource group, 'az deployment operation sub list' for one
    at subscription scope, through Invoke-DemoAz. A failed nested deployment (Microsoft.Resources/deployments) is read
    in turn while -Depth is below the state's MaxDepth; when it names no error of its own, its operation's error is used.
    The state bounds the reads (MaxReads), the errors (MaxErrors), and each message's length (MaxMessage); each code,
    name, and message is redacted (Protect-DemoText) and kept on one line.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string] $SubscriptionId,

        [AllowEmptyString()]
        [string] $ResourceGroup = '',

        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [int] $Depth,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $State
    )

    if ($State['Reads'] -ge $State['MaxReads']) {
        return $false
    }
    $State['Reads'] = 1 + [int]$State['Reads']
    $arguments = if ($ResourceGroup) { @('deployment', 'operation', 'group', 'list', '--resource-group', $ResourceGroup, '--name', $Name, '--output', 'json') } else { @('deployment', 'operation', 'sub', 'list', '--name', $Name, '--output', 'json') }
    $read = Invoke-DemoAz -SubscriptionId $SubscriptionId -ArgumentList $arguments -AllowFailure
    if ($read.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace([string]$read.StdOut)) {
        return $false
    }
    try {
        $operations = @([string]$read.StdOut | ConvertFrom-Json -Depth 64 -ErrorAction Stop)
    }
    catch {
        return $false
    }
    $clean = {
        param([string] $Text, [int] $MaxLength)
        $value = ((Protect-DemoText -Text $Text) -replace '\s+', ' ').Trim()
        if ($value.Length -gt $MaxLength) {
            $value = $value.Substring(0, $MaxLength - 3) + '...'
        }
        $value
    }
    foreach ($operation in $operations) {
        if ($State['Errors'].Count -ge $State['MaxErrors']) {
            break
        }
        $properties = Get-DemoMemberValue -InputObject $operation -Name 'properties'
        if ([string](Get-DemoMemberValue -InputObject $properties -Name 'provisioningState') -ne 'Failed') {
            continue
        }
        $target = Get-DemoMemberValue -InputObject $properties -Name 'targetResource'
        $type = [string](Get-DemoMemberValue -InputObject $target -Name 'resourceType')
        $resourceName = [string](Get-DemoMemberValue -InputObject $target -Name 'resourceName')
        $id = [string](Get-DemoMemberValue -InputObject $target -Name 'id')
        if ($type -eq 'Microsoft.Resources/deployments' -and $Depth -lt $State['MaxDepth']) {
            $before = $State['Errors'].Count
            $nestedGroup = $null
            $nestedName = ''
            if ($id -match '(?i)/resourceGroups/([^/]+)/providers/Microsoft\.Resources/deployments/([^/]+)$') {
                $nestedGroup = $Matches[1]
                $nestedName = $Matches[2]
            }
            elseif ($id -match '(?i)^/subscriptions/[^/]+/providers/Microsoft\.Resources/deployments/([^/]+)$') {
                $nestedGroup = ''
                $nestedName = $Matches[1]
            }
            if ($null -ne $nestedGroup) {
                $null = Read-DemoFailedOperation -SubscriptionId $SubscriptionId -ResourceGroup $nestedGroup -Name $nestedName -Depth ($Depth + 1) -State $State
            }
            if ($State['Errors'].Count -gt $before) {
                continue
            }
        }
        $innermost = Get-DemoOperationError -StatusMessage (Get-DemoMemberValue -InputObject $properties -Name 'statusMessage') -StatusCode ([string](Get-DemoMemberValue -InputObject $properties -Name 'statusCode'))
        if ($null -eq $innermost) {
            continue
        }
        $item = [pscustomobject]@{
            ResourceType = & $clean $type 120
            ResourceName = & $clean $resourceName 120
            Code         = & $clean ([string]$innermost.Code) 80
            Message      = & $clean ([string]$innermost.Message) ([int]$State['MaxMessage'])
        }
        if ($State['Seen'].Add(('{0}|{1}|{2}|{3}' -f $item.ResourceType, $item.ResourceName, $item.Code, $item.Message))) {
            $State['Errors'].Add($item)
        }
    }
    return $true
}

function Get-DemoDeploymentFailure {
    <#
    .SYNOPSIS
    Why a template deployment failed while it ran: the innermost errors of its failed operations, as Errors
    (ResourceType, ResourceName, Code, and Message, each redacted and shortened) and Text (them on one line, for
    example "Microsoft.Consumption/budgets budget-dbhub-demo: 400: Start date of budgets cannot be updated. Please
    delete and create a new budget."). $null when the error isn't DeploymentFailed, or the operations can't be read or
    name no error. Internal.

    .DESCRIPTION
    Azure Resource Manager answers a deployment that failed while it ran with DeploymentFailed ("At least one resource
    deployment operation failed. Please list deployment operations for details."), so the cause is in the deployment
    operations: 'az deployment operation sub list' for the subscription-scope deployment, then, for each failed nested
    deployment, 'az deployment operation group list' in its resource group, recursively (Read-DemoFailedOperation): at
    most -MaxDepth levels, -MaxErrors errors, and 12 reads. Any other error (a validation or preflight error) already
    names its cause, and the deployment record with this name can then still be an earlier run's, so its operations
    aren't read. Phase 28 live finding (2026-11-02): NOT DONE's reason said only that a resource deployment operation
    had failed, while Azure had refused the budget's start date.
    Sources: https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/find-error-code,
    https://learn.microsoft.com/cli/azure/deployment/operation/sub#az-deployment-operation-sub-list,
    https://learn.microsoft.com/cli/azure/deployment/operation/group#az-deployment-operation-group-list
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [string] $DeploymentName,

        [AllowEmptyString()]
        [AllowNull()]
        [string] $ErrorText,

        [ValidateRange(1, 8)]
        [int] $MaxDepth = 4,

        [ValidateRange(1, 20)]
        [int] $MaxErrors = 5
    )

    if ([string]$ErrorText -notmatch '(?i)\bDeploymentFailed\b|\bDeployment failed\. Correlation ID') {
        return $null
    }
    $state = @{
        Errors     = [System.Collections.Generic.List[object]]::new()
        Seen       = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        Reads      = 0
        MaxReads   = 12
        MaxDepth   = $MaxDepth
        MaxErrors  = $MaxErrors
        MaxMessage = 300
    }
    $readable = Read-DemoFailedOperation -SubscriptionId ([string]$Config['subscriptionId']) -Name $DeploymentName -Depth 1 -State $state
    if (-not $readable -or $state['Errors'].Count -eq 0) {
        return $null
    }
    $parts = foreach ($item in $state['Errors']) {
        $what = (@($item.ResourceType, $item.ResourceName) | Where-Object { $_ }) -join ' '
        (@($what, $item.Code, $item.Message) | Where-Object { $_ }) -join ': '
    }
    $text = @($parts) -join '; '
    if ($text.Length -gt 1200) {
        $text = $text.Substring(0, 1197) + '...'
    }
    return [pscustomobject]@{ Errors = $state['Errors'].ToArray(); Text = $text }
}

function New-DemoTemplateFailureResult {
    <#
    .SYNOPSIS
    DEPLOY.TEMPLATE's Fail for a template deployment that failed. Internal.

    .DESCRIPTION
    With the cause Get-DemoDeploymentFailure read, the message names the innermost errors, and the evidence lists them
    (failedOperations) with the Azure CLI's own error (deploymentError); without it, the message is the Azure CLI's
    error, redacted and shortened, as before. When Azure refused a budget's start date (Phase 28 live finding,
    2026-11-02), the remediation says how to recreate the budget: delete it at its resource group's scope, then run
    deploy.ps1 again, which creates it anew from the first day of the current month
    (https://learn.microsoft.com/rest/api/consumption/budgets/delete,
    https://learn.microsoft.com/rest/api/consumption/budgets/create-or-update). Identifiers stay in the text as Azure
    wrote them; in GitHub Actions, what leaves the process shows them as *** (Protect-DemoLogText, ADR 0022).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory record only; it changes no system state.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [string] $Verb,

        [Parameter(Mandatory)]
        [string] $DeploymentName,

        [AllowEmptyString()]
        [AllowNull()]
        [string] $ErrorText,

        [AllowNull()]
        [object] $Cause,

        [string] $DocUrl = 'https://learn.microsoft.com/cli/azure/deployment/sub#az-deployment-sub-create'
    )

    $evidence = [ordered]@{ deploymentName = $DeploymentName }
    # Assigned first: Get-DemoMemberValue returns an array as one object.
    $causeErrors = Get-DemoMemberValue -InputObject $Cause -Name 'Errors'
    $errors = @(@($causeErrors) | Where-Object { $null -ne $_ })
    if ($errors.Count -gt 0) {
        $message = 'The template {0} failed: {1}' -f $Verb, [string](Get-DemoMemberValue -InputObject $Cause -Name 'Text')
        $evidence['failedOperations'] = @(foreach ($item in $errors) { [ordered]@{ resourceType = $item.ResourceType; resourceName = $item.ResourceName; code = $item.Code; message = $item.Message } })
        $evidence['deploymentError'] = Get-DemoDeploymentErrorText -Text $ErrorText -MaxLength 600
    }
    else {
        $message = 'The template {0} failed: {1}' -f $Verb, (Get-DemoDeploymentErrorText -Text $ErrorText)
    }
    $budgetRefused = @($errors | Where-Object { [string]$_.ResourceType -eq 'Microsoft.Consumption/budgets' -and [string]$_.Message -match '(?i)\bstart date\b' }).Count -gt 0 -or [string]$ErrorText -match '(?i)start date of budgets? cannot be updated'
    if ($budgetRefused) {
        $remediation = 'Azure doesn''t change a budget''s start date, and this deployment asked for another one. Delete the budget budget-{0}-{1} at the scope of the resource group {2} (Azure portal: Cost Management > Budgets, with {2} as the scope; or the REST API''s Budgets - Delete), then run ./scripts/deploy.ps1 again: it creates the budget anew, starting the first day of this month.' -f $Config['prefix'], $Config['environment'], (Get-DemoResourceGroupName -Config $Config)
        $doc = 'https://learn.microsoft.com/rest/api/consumption/budgets/delete'
    }
    else {
        $remediation = 'Fix the cause in the message, then run deploy.ps1 -Resume. A 409 Conflict while a policy installs an extension clears within minutes.'
        $doc = if ($errors.Count -gt 0) { 'https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/find-error-code' } else { $DocUrl }
    }
    return (New-DemoResult -CheckId 'DEPLOY.TEMPLATE' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message $message -Evidence $evidence -Remediation $remediation -DocUrl $doc)
}

function ConvertTo-DemoDeploymentOutput {
    # The template outputs as name -> value; empty for a deployment without outputs. Internal.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [AllowNull()]
        [object] $Deployment
    )

    $outputs = @{}
    $source = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $Deployment -Name 'properties') -Name 'outputs'
    if ($null -eq $source) {
        return $outputs
    }
    # Each name on its own: under strict mode, .Name on an empty property collection (outputs: {}) throws.
    $properties = if ($source -is [System.Collections.IDictionary]) { @($source.Keys) } else { @($source.PSObject.Properties | ForEach-Object { $_.Name }) }
    foreach ($name in $properties) {
        $outputs[[string]$name] = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $source -Name $name) -Name 'value'
    }
    return $outputs
}

function Get-DemoT1PrincipalId {
    # T1's system-assigned identity, which joins the P6 group (ADR 0008). Empty when T1 doesn't exist. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $result = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('vm', 'show', '--resource-group', (Get-DemoResourceGroupName -Config $Config), '--name', 'sqlvm01', '--query', 'identity.principalId', '--output', 'tsv') -AllowFailure
    if ($result.ExitCode -ne 0) {
        return ''
    }
    return ([string]$result.StdOut).Trim()
}

function Get-DemoT3State {
    <#
    .SYNOPSIS
    Whether T3's database exists, its status (Online, Paused, ...), and its maximum vCores (MaxVcores, its SKU's capacity;
    $null when not read), read with az sql db show. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $DeploymentId = ''
    )

    $id = $DeploymentId
    if (-not $id) {
        $id = [string](Get-DemoResourceGroupTag -SubscriptionId ([string]$Config['subscriptionId']) -ResourceGroupName (Get-DemoResourceGroupName -Config $Config))['deploymentId']
    }
    $server = 'azuresql01-{0}' -f $id
    $database = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('sql', 'db', 'show', '--resource-group', (Get-DemoResourceGroupName -Config $Config), '--server', $server, '--name', 'ContosoCare') -AsJson -AllowFailure
    $status = [string](Get-DemoMemberValue -InputObject $database -Name 'status')
    $sku = Get-DemoMemberValue -InputObject $database -Name 'currentSku'
    if ($null -eq $sku) {
        $sku = Get-DemoMemberValue -InputObject $database -Name 'sku'
    }
    return [pscustomobject]@{
        Exists       = ($null -ne $database)
        Status       = $status
        MaxVcores    = (Get-DemoMemberValue -InputObject $sku -Name 'capacity')
        ServerName   = $server
        DeploymentId = $id
    }
}

function Get-DemoT3ScaleResult {
    <#
    .SYNOPSIS
    DEPLOY.T3.SCALE (2026-11-18): a resumed run starts from preflight instead when T3's database has other maximum vCores
    than the configuration's profile sets, as an existing lowest-cost T3 has after its maximum went from 1 to 2 vCores
    (the owner's decision: Database Agents doesn't support one-vCore serverless databases). A resume past the template
    would skip the deployment that scales it, online. Returns that Pass, or $null when the resume can go on: no
    deploymentId to name the server by, a database that has the profile's maximum or doesn't exist, or one that couldn't
    be read (fail safe). A read. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [AllowNull()]
        [object] $State
    )

    $tags = Get-DemoMemberValue -InputObject $State -Name 'Tags'
    $deploymentId = ''
    if ($tags -is [System.Collections.IDictionary] -and $tags.Contains('deploymentId')) {
        $deploymentId = [string]$tags['deploymentId']
    }
    $sizing = (Get-DemoProfile).profiles[[string]$Config['profile']]
    if (-not $deploymentId -or $null -eq $sizing) {
        return $null
    }
    $wanted = [double]$sizing['t3']['maxVcores']
    $current = Get-DemoT3State -Config $Config -DeploymentId $deploymentId
    $deployed = Get-DemoMemberValue -InputObject $current -Name 'MaxVcores'
    if (-not [bool](Get-DemoMemberValue -InputObject $current -Name 'Exists') -or $null -eq $deployed -or [double]$deployed -eq $wanted) {
        return $null
    }
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $message = [string]::Format($culture, 'T3''s database ContosoCare on {0} has {1} maximum vCores, and the profile {2} sets {3} (lowest-cost went from 1 to 2 on 2026-11-18, because Database Agents doesn''t support one-vCore serverless databases). Resuming would skip the template that scales it, so this run starts from preflight instead: the template scales T3 online, with a brief reconnect, and what earlier runs finished is checked again and kept.', [string]$current.ServerName, [double]$deployed, [string]$Config['profile'], $wanted)
    return (New-DemoResult -CheckId 'DEPLOY.T3.SCALE' -Area 't3' -Target 'T3' -Status 'Pass' -Message $message -Evidence ([ordered]@{ serverName = [string]$current.ServerName; maxVcores = [double]$deployed; profile = [string]$Config['profile']; profileMaxVcores = $wanted; recordedStage = [string](Get-DemoMemberValue -InputObject $State -Name 'Stage') }) -DocUrl 'https://learn.microsoft.com/azure/azure-sql/database/single-database-scale')
}

function Get-DemoNextShutdownUtc {
    <#
    .SYNOPSIS
    The next auto-shutdown in UTC from autoShutdownTime (HHmm) and autoShutdownTimeZone (a Windows time zone
    ID), the same schedule as the DevTest Labs auto-shutdown. Internal.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [datetime] $NowUtc = [DateTime]::UtcNow
    )

    $time = if ($Config['autoShutdownTime']) { [string]$Config['autoShutdownTime'] } else { '1900' }
    $zoneId = if ($Config['autoShutdownTimeZone']) { [string]$Config['autoShutdownTimeZone'] } else { 'UTC' }
    if ($time -notmatch '^([01]\d|2[0-3])([0-5]\d)$') {
        throw "autoShutdownTime '$time' isn't HHmm."
    }
    $zone = [System.TimeZoneInfo]::FindSystemTimeZoneById($zoneId)
    $now = [DateTime]::SpecifyKind($NowUtc, [System.DateTimeKind]::Utc)
    $local = [System.TimeZoneInfo]::ConvertTimeFromUtc($now, $zone)
    $candidate = [datetime]::new($local.Year, $local.Month, $local.Day, [int]$Matches[1], [int]$Matches[2], 0, [System.DateTimeKind]::Unspecified)
    if ($candidate -le $local) {
        $candidate = $candidate.AddDays(1)
    }
    return [System.TimeZoneInfo]::ConvertTimeToUtc($candidate, $zone)
}

function Invoke-DemoRepositoryScript {
    <#
    .SYNOPSIS
    Runs one of the repository's scripts (for example scripts/configure-fabric.ps1) from module code as an operator
    would run it, outside DbHubDemo's session state, and returns its output. Internal.

    .DESCRIPTION
    A script that a module function runs with the call operator runs in the module's session state, so the script's
    own scope becomes the script scope of every DbHubDemo function it calls, and those functions no longer find the
    module's $script: variables (live, 2026-10-22: deploy.ps1's Fabric track stopped at once, because Get-DemoConfig's
    default schema path reads $script:RepoRoot). A script block bound to a separate dynamic module runs the script in
    that module's session state instead, so DbHubDemo's functions keep their own script scope, including the
    subscription guard's validated context.
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_scopes
    https://learn.microsoft.com/dotnet/api/system.management.automation.psmoduleinfo.newboundscriptblock
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [System.Collections.IDictionary] $Argument = @{}
    )

    $hostModule = New-Module -Name 'DbHubDemoScriptHost' -ScriptBlock { Export-ModuleMember -Function @() }
    $invoke = $hostModule.NewBoundScriptBlock({
            param([string] $ScriptPath, [System.Collections.IDictionary] $Arguments)
            & $ScriptPath @Arguments
        })
    return (& $invoke $Path $Argument)
}

function Invoke-DemoFabricStage {
    <#
    .SYNOPSIS
    deploy.ps1's Fabric stage: runs scripts/configure-fabric.ps1 (the Database Hub checklist with the T3
    readiness gate, and the notebook import when asked) and returns its results. Internal.

    .DESCRIPTION
    The script stays the one implementation of the import loop (Phases 9 and 12). Telemetry is left to the
    validation stage (-SkipTelemetry). Without -ConfigPath, the configuration goes to a file in a private
    temporary directory that's deleted afterward; it holds no secrets.

    deploy.ps1's parallel Fabric track (ADR 0018) passes -SkipHubChecks and -ImportDashboard: it imports the
    notebooks and the Real-Time Dashboard while the targets deploy, and leaves the Hub checklist, the T3
    gate, and the dashboard's tile check to the validation, which passes -CheckDashboardData once telemetry
    flows, and -T3PerformanceMonitoringCheck with the T3.PROPERTY result, so the gate's extended-property part
    isn't left as a manual step. While fabric.importNotebooks is false, deploy passes -KeepEditedNotebooks: notebooks
    that aren't in the workspace yet are imported without asking, one that's an earlier version of the demo's, which
    nobody edited, is brought up to date, and an edited one stays as it is (Phase 26a; follow-ups decision 2a,
    2026-11-23). The track also passes -HistoryRunWaitMinutes and -ProgressPath (#68): a first deployment's first
    history run waits that long while the capacity keeps it queued, and the status page's Fabric row shows the wait.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [switch] $ImportNotebooks,

        [switch] $KeepEditedNotebooks,

        [switch] $ImportDashboard,

        [switch] $SkipHubChecks,

        [switch] $CheckDashboardData,

        [scriptblock] $T3PerformanceMonitoringCheck,

        # The first history run's wait (configure-fabric.ps1 -HistoryRunWaitMinutes; #68), and the status page it shows on.
        [ValidateRange(0, 120)]
        [int] $HistoryRunWaitMinutes = 0,

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    $directory = Initialize-DemoPrivateDirectory -Prefix 'dbhub-fabric'
    try {
        $path = $ConfigPath
        if (-not $path -or -not (Test-Path -LiteralPath $path)) {
            $path = Write-DemoPrivateFile -Directory $directory -Name 'demo.config.json' -Content (ConvertTo-DemoConfigFileText -Config $Config)
        }
        $output = Join-Path -Path $directory -ChildPath 'configure-fabric.jsonl'
        $arguments = @{
            ConfigPath    = $path
            OutputPath    = $output
            SkipTelemetry = $true
            Confirm       = $false
        }
        if ($SkipHubChecks) {
            $arguments['SkipHubChecks'] = $true
        }
        else {
            $arguments['T3ReadinessGate'] = $true
            if ($null -ne $T3PerformanceMonitoringCheck) {
                $arguments['T3PerformanceMonitoringCheck'] = $T3PerformanceMonitoringCheck
            }
        }
        if ($KeepEditedNotebooks -and -not $ImportNotebooks) {
            $arguments['KeepEditedNotebooks'] = $true
        }
        elseif (-not $ImportNotebooks) {
            $arguments['SkipNotebookImport'] = $true
        }
        if ($ImportDashboard) {
            $arguments['ImportDashboard'] = $true
            if (-not $CheckDashboardData) {
                $arguments['SkipDashboardDataCheck'] = $true
            }
        }
        if ($CheckDashboardData) {
            $arguments['CheckDashboardData'] = $true
        }
        if ($HistoryRunWaitMinutes -ge 5) {
            $arguments['HistoryRunWaitMinutes'] = $HistoryRunWaitMinutes
        }
        if ($ProgressPath) {
            $arguments['ProgressPath'] = $ProgressPath
        }
        $null = Invoke-DemoRepositoryScript -Path (Join-Path -Path $script:RepoRoot -ChildPath 'scripts/configure-fabric.ps1') -Argument $arguments
        if (-not (Test-Path -LiteralPath $output)) {
            return @(New-DemoResult -CheckId 'DEPLOY.FABRIC' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'configure-fabric.ps1 wrote no results.' -Remediation 'Run ./scripts/configure-fabric.ps1 yourself to see its output.')
        }
        return @(Get-Content -LiteralPath $output | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    }
    finally {
        Remove-DemoPrivateDirectory -Path $directory -Confirm:$false | Out-Null
    }
}

function Invoke-DemoFabricScriptStep {
    <#
    .SYNOPSIS
    Runs one of the repository's Fabric scripts in this process with the configuration and an output file, and
    returns the ADR 0012 records it wrote. Internal; Invoke-DemoPowerBIStage and Invoke-DemoFabricAppStage use it.

    .DESCRIPTION
    Only the parameters the script declares are passed (ConfigPath, OutputPath, and Confirm), plus -Argument. A
    script that throws, or writes no records, is reported as -CheckId Fail, with the innermost cause of an exception; one
    that a network error stopped (Invoke-DemoTransientRetry) has evidence networkError and says to run deploy.ps1 again,
    which resumes the step (Phase 28 live finding, 2026-10-30). Without -ConfigPath, the configuration
    goes to a file in a private temporary directory that's deleted afterward; it holds no secrets.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [Parameter(Mandatory)]
        [string] $ScriptPath,

        [Parameter(Mandatory)]
        [string] $CheckId,

        [System.Collections.IDictionary] $Argument = @{}
    )

    $name = Split-Path -Path $ScriptPath -Leaf
    $directory = Initialize-DemoPrivateDirectory -Prefix 'dbhub-fabric'
    try {
        $path = $ConfigPath
        if (-not $path -or -not (Test-Path -LiteralPath $path)) {
            $path = Write-DemoPrivateFile -Directory $directory -Name 'demo.config.json' -Content (ConvertTo-DemoConfigFileText -Config $Config)
        }
        $output = Join-Path -Path $directory -ChildPath 'results.jsonl'
        $declared = (Get-Command -Name $ScriptPath -ErrorAction Stop).Parameters
        $arguments = @{}
        foreach ($pair in @(@('ConfigPath', $path), @('OutputPath', $output), @('Confirm', $false))) {
            if ($declared.ContainsKey($pair[0])) {
                $arguments[$pair[0]] = $pair[1]
            }
        }
        foreach ($key in $Argument.Keys) {
            $arguments[[string]$key] = $Argument[$key]
        }
        try {
            $null = Invoke-DemoRepositoryScript -Path $ScriptPath -Argument $arguments
        }
        catch {
            # A step that a network error stopped (Invoke-DemoTransientRetry) needs only a rerun, which resumes this step
            # (Phase 28 live finding, 2026-10-30); anything else, the script's own output.
            if (Test-DemoNetworkFailure -Exception $_.Exception) {
                return @(New-DemoResult -CheckId $CheckId -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message ('{0} stopped: {1}' -f $name, (Get-DemoExceptionText -Exception $_.Exception)) -Evidence ([ordered]@{ networkError = $true }) -Remediation ('Run ./scripts/deploy.ps1 again: it resumes where it stopped. {0}' -f (Get-DemoNetworkErrorNote)))
            }
            return @(New-DemoResult -CheckId $CheckId -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message ('{0} stopped: {1}' -f $name, (Get-DemoExceptionText -Exception $_.Exception)) -Remediation ('Run ./scripts/{0} yourself to see its output.' -f $name))
        }
        if (-not (Test-Path -LiteralPath $output)) {
            return @(New-DemoResult -CheckId $CheckId -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message ('{0} wrote no results.' -f $name) -Remediation ('Run ./scripts/{0} yourself to see its output.' -f $name))
        }
        return @(Get-Content -LiteralPath $output | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    }
    finally {
        Remove-DemoPrivateDirectory -Path $directory -Confirm:$false | Out-Null
    }
}

function Invoke-DemoPowerBIStage {
    <#
    .SYNOPSIS
    The Fabric track's Power BI step (Phase 19, ADR 0018): runs scripts/configure-powerbi.ps1 (the history semantic
    model, its refresh and data check, and the report) and returns its records. Internal.

    .DESCRIPTION
    -CheckModelData runs only the data check against the deployed model (configure-powerbi.ps1 -CheckModelData).
    Without a Fabric workspace and lakehouse in the configuration, the script reports Not selected itself.
    -SnapshotValueForm Kept (F35, 2026-11-23) goes to the script only when the step before it found the history's kept
    values' columns (Get-DemoKeptValueForm) and this checkout's script takes the parameter (Test-DemoKeptFormDeployable);
    otherwise the script deploys its default, the release's form. deploy.ps1's end uses it too, to deploy the kept form when
    the Fabric track couldn't (Invoke-DemoKeptValueModelSwitch).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [switch] $CheckModelData,

        [ValidateSet('', 'Kept')]
        [string] $SnapshotValueForm = ''
    )

    $scriptPath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/configure-powerbi.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        return @(New-DemoResult -CheckId 'DEPLOY.POWERBI' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'scripts/configure-powerbi.ps1 (Phase 19) isn''t in this checkout, so the history report wasn''t deployed.')
    }
    $argument = @{}
    if ($CheckModelData) {
        $argument['CheckModelData'] = $true
    }
    elseif ($SnapshotValueForm -eq 'Kept' -and (Test-DemoKeptFormDeployable)) {
        $argument['SnapshotValueForm'] = 'Kept'
    }
    $records = @(Invoke-DemoFabricScriptStep -Config $Config -ConfigPath $ConfigPath -ScriptPath $scriptPath -CheckId 'DEPLOY.POWERBI' -Argument $argument)
    return @(Merge-DemoBlankMeasureResult -Result $records)
}

function Merge-DemoBlankMeasureResult {
    <#
    .SYNOPSIS
    deploy.ps1's view of the history model's data check (Phase 28 live finding, 2026-10-30): before
    NB_DatabaseHub_LiveActivity has saved any snapshot (FABRIC.SEMANTICMODEL.ROWS is the Warning that no history is
    written yet), every measure is blank, and the about 40 FABRIC.SEMANTICMODEL.MEASURE.* Warnings become one,
    FABRIC.SEMANTICMODEL.MEASURES, which says that's expected right after a first deployment and keeps their check IDs
    in its evidence. A measure that fails, or returns a value, stays as it is; with history written, nothing changes.
    configure-powerbi.ps1 itself still reports every measure. Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @()
    )

    $all = @($Result | Where-Object { $null -ne $_ })
    $rows = @($all | Where-Object { [string]$_.checkId -eq 'FABRIC.SEMANTICMODEL.ROWS' }) | Select-Object -Last 1
    if ($null -eq $rows -or [string]$rows.status -ne 'Warning') {
        return $all
    }
    $blank = @($all | Where-Object { [string]$_.checkId -like 'FABRIC.SEMANTICMODEL.MEASURE.*' -and [string]$_.status -eq 'Warning' })
    if ($blank.Count -lt 2) {
        return $all
    }
    $ids = @($blank | ForEach-Object { [string]$_.checkId })
    $merged = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.MEASURES' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('The history report is empty until NB_DatabaseHub_LiveActivity saves its first snapshots; that''s expected right after a first deployment ({0} measures are blank for now).' -f $blank.Count) -Evidence ([ordered]@{ blankMeasures = $ids }) -Remediation 'Nothing to do now: ./scripts/stop-demo.ps1 -SaveHistory (or ./scripts/configure-fabric.ps1 -SkipHubChecks -SkipNotebookImport -RunLiveActivity) runs NB_DatabaseHub_LiveActivity, which saves the snapshots the report shows; ./scripts/configure-powerbi.ps1 -CheckModelData then checks every measure again.' -DocUrl 'https://learn.microsoft.com/rest/api/power-bi/datasets/execute-queries-in-group'
    $kept = [System.Collections.Generic.List[object]]::new()
    $placed = $false
    foreach ($item in $all) {
        if ([string]$item.checkId -in $ids -and [string]$item.status -eq 'Warning') {
            if (-not $placed) {
                $kept.Add($merged)
                $placed = $true
            }
            continue
        }
        $kept.Add($item)
    }
    return $kept.ToArray()
}

function Invoke-DemoFabricAppStage {
    <#
    .SYNOPSIS
    The Fabric track's app step: runs scripts/configure-fabric-app.ps1 (Phase 19b, the Fabric app over the history
    model) when this checkout has it, and returns its records; DEPLOY.FABRIC.APP is Not selected otherwise. Phase
    19b verifies the app itself. Internal.

    .DESCRIPTION
    The Insights app is part of every deployment (2026-11-05), and it never blocks: when it isn't created, the run goes
    on, the Fabric track still passes, and DONE still comes. So its records never stop anything
    (ConvertTo-DemoInsightsAppRecord): a Fail becomes Manual action required (evidence reportedStatus Fail), as does a
    FABRIC.APP.DEPLOY that's Not selected because something wasn't ready; every record is marked non-blocking (evidence
    nonBlocking insightsApp, which Test-DemoNonBlockingResult reads); and the records that aren't the app's own (the
    script's own workspace and capacity checks, for example) say they're the app's. The status page shows the step as
    Failed with the actual reason (Get-DemoInsightsAppSummary), and DONE or NOT DONE names it. -WorkspaceId is the
    workspace the Fabric step resolved or created, so the script doesn't look it up by name again (Phase 28 live
    finding). Since 2026-11-09 the script gives the Rayfin CLI the Azure CLI's tokens, so it needs no sign-in of its
    own; only after Fabric refused them does the Rayfin CLI's own sign-in, which only a person can do, start at the
    beginning of the run (Start-DemoFabricAppSignIn). This step runs in the Fabric track's own process, which can't
    open a browser, and waits for such a sign-in only until its deadline (Wait-DemoFabricAppSignIn, in the track).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [AllowEmptyString()]
        [string] $WorkspaceId = ''
    )

    $scriptPath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/configure-fabric-app.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        return @(New-DemoResult -CheckId 'DEPLOY.FABRIC.APP' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'scripts/configure-fabric-app.ps1 (Phase 19b) isn''t in this checkout, so the Insights app wasn''t deployed.')
    }
    $argument = @{}
    if ($WorkspaceId -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        $argument['WorkspaceId'] = $WorkspaceId
    }
    $records = @(Invoke-DemoFabricScriptStep -Config $Config -ConfigPath $ConfigPath -ScriptPath $scriptPath -CheckId 'DEPLOY.FABRIC.APP' -Argument $argument)
    return @(foreach ($record in $records) {
            ConvertTo-DemoInsightsAppRecord -Record $record
        })
}

function ConvertTo-DemoInsightsAppRecord {
    <#
    .SYNOPSIS
    One record of the Insights app's step as deploy.ps1 reports it (2026-11-05): non-blocking, so it never stops the
    run, the Fabric track, or DONE, with the script's own status and the actual reason kept. Internal.

    .DESCRIPTION
    - Every record is marked non-blocking (evidence nonBlocking insightsApp, which Test-DemoNonBlockingResult reads), and
      a status that changes is kept in evidence reportedStatus.
    - A Fail becomes Manual action required, so nothing that reads a Fail counts it: the DONE gate, DEPLOY.SUMMARY, and
      the exit code in GitHub Actions (Phase 28 live finding).
    - FABRIC.APP.DEPLOY Not selected becomes Manual action required too: deploy.ps1 always selects the app, so "Not
      deployed: ..." means it wasn't created, never that someone chose to skip it.
    - A network error (evidence networkError) asks for configure-fabric-app.ps1, never for a rerun of the whole
      deployment: the rest of the run doesn't need the app.
    - A record that isn't one of the app's own checks (the script's workspace and capacity checks, for example) says
      it's the app's.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [object] $Record
    )

    $id = [string]$Record.checkId
    $own = $id -like 'FABRIC.APP.*' -or $id -eq 'DEPLOY.FABRIC.APP'
    $marks = [ordered]@{ nonBlocking = 'insightsApp' }
    $reported = [string]$Record.status
    if ($reported -eq 'Fail' -or ($id -eq 'FABRIC.APP.DEPLOY' -and $reported -eq 'Not selected')) {
        $marks['reportedStatus'] = $reported
        $Record.status = 'Manual action required'
    }
    $evidence = Get-DemoMemberValue -InputObject $Record -Name 'evidence'
    $network = [string](Get-DemoMemberValue -InputObject $evidence -Name 'networkError') -eq 'True'
    if ($evidence -is [System.Collections.IDictionary]) {
        foreach ($key in $marks.Keys) {
            $evidence[$key] = $marks[$key]
        }
    }
    elseif ($null -ne $evidence -and $evidence -isnot [string] -and $evidence -isnot [System.ValueType]) {
        foreach ($key in $marks.Keys) {
            $evidence | Add-Member -NotePropertyName $key -NotePropertyValue $marks[$key] -Force
        }
    }
    else {
        $Record | Add-Member -NotePropertyName 'evidence' -NotePropertyValue ([pscustomobject]$marks) -Force
    }
    $fix = ([string](Get-DemoMemberValue -InputObject $Record -Name 'remediation')).Trim()
    if ($network) {
        $Record | Add-Member -NotePropertyName 'remediation' -NotePropertyValue 'A network error stopped it (requests that are safe to repeat were retried). Run ./scripts/configure-fabric-app.ps1 -SignIn: it adds the Insights app without running the deployment again.' -Force
    }
    elseif ($marks.Contains('reportedStatus') -and -not $fix) {
        $Record | Add-Member -NotePropertyName 'remediation' -NotePropertyValue 'To add the Insights app, run ./scripts/configure-fabric-app.ps1 -SignIn.' -Force
    }
    if (-not $own -and [string]$Record.checkId -notlike 'ASK.*' -and [string]$Record.message -notlike 'Insights app:*') {
        $Record.message = 'Insights app: {0}' -f [string]$Record.message
    }
    return $Record
}

function ConvertTo-DemoInsightsAppErrorRecord {
    # The Insights app step's own record when its code stopped with an exception (2026-11-05): DEPLOY.FABRIC.APP with the
    # innermost cause (a network error said as one), non-blocking as ConvertTo-DemoInsightsAppRecord makes it, so the
    # Fabric track and the run go on. Internal.
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [System.Exception] $Exception
    )

    $evidence = [ordered]@{}
    if (Test-DemoNetworkFailure -Exception $Exception) {
        $evidence['networkError'] = $true
    }
    $record = New-DemoResult -CheckId 'DEPLOY.FABRIC.APP' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message ('The Insights app step stopped: {0}' -f (Get-DemoExceptionText -Exception $Exception)) -Evidence $evidence -Remediation 'Run ./scripts/configure-fabric-app.ps1 -SignIn to see its output; it adds the Insights app, which nothing else in the deployment needs.'
    return (ConvertTo-DemoInsightsAppRecord -Record $record)
}

function Invoke-DemoInsightsAppStep {
    <#
    .SYNOPSIS
    The Insights app's part of deploy.ps1's Fabric step (2026-11-05), in the parallel Fabric track and the sequential
    Fabric stage: waits for the run's sign-in until its deadline (Wait-DemoFabricAppSignIn), creates or updates the app
    (Invoke-DemoFabricAppStage), and shows the outcome on the status page's Fabric.App row and, when the app wasn't
    created or doesn't work, on the console at once. Returns the app's records, every one non-blocking. Internal.

    .DESCRIPTION
    Nothing here stops the step it's part of: an exception becomes the app's own DEPLOY.FABRIC.APP record
    (ConvertTo-DemoInsightsAppErrorRecord), so the Fabric track's outcome still comes only from the notebooks, the
    dashboard, and the history model and report, the other tracks go on, and the run can still end DONE. Only a stop of
    the run itself (Ctrl+C) goes through. The row is Done when the app is deployed and checked, and Failed, in red, with
    the actual reason and how to add it, when it isn't (Get-DemoInsightsAppSummary).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        # The Fabric step's records, whose FABRIC.RESOLVE.WORKSPACE names the workspace (Get-DemoResolvedWorkspaceId).
        [AllowEmptyCollection()]
        [object[]] $FabricResult = @(),

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    $records = @()
    try {
        Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.App' -State 'Running' -Message 'Creating or updating the Insights app (it doesn''t block DONE).'
        Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.Ask' -State 'Running' -Message 'Setting up the app''s Copilot chat relay with the app (it doesn''t block DONE).'
        $null = Wait-DemoFabricAppSignIn -ProgressPath $ProgressPath
        $records = @(Invoke-DemoFabricAppStage -Config $Config -ConfigPath $ConfigPath -WorkspaceId (Get-DemoResolvedWorkspaceId -Result $FabricResult))
    }
    catch {
        # A stop of the run goes through; anything else is the app's own failure.
        if ($_.Exception -is [System.Management.Automation.PipelineStoppedException] -or ($_.Exception -is [System.OperationCanceledException] -and (Test-DemoRunCancelled))) {
            throw
        }
        $records = @(ConvertTo-DemoInsightsAppErrorRecord -Exception $_.Exception)
    }
    try {
        $app = Get-DemoInsightsAppSummary -Result $records
        if ($null -eq $app) {
            $records = @($records) + @(ConvertTo-DemoInsightsAppRecord -Record (New-DemoResult -CheckId 'DEPLOY.FABRIC.APP' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'The Insights app step reported nothing.' -Remediation 'Run ./scripts/configure-fabric-app.ps1 -SignIn to see why; it adds the Insights app, which nothing else in the deployment needs.'))
            $app = Get-DemoInsightsAppSummary -Result $records
        }
        Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.App' -State $app.State -Status $app.Status -Message $app.StepMessage -MaxLength 1200
        if ($app.State -eq 'Failed') {
            # The console says so at once, as for any other step (Phase 28 live finding), and that the run goes on.
            Write-DemoLog -Level Warning -Message ('The Insights app step failed; it doesn''t block DONE, and the deployment goes on. {0} {1}' -f $app.Reason, $app.HowTo)
        }
        # Ask (ADR 0028): the app's step sets up its chat relay; without any ASK.* record, it stopped before that.
        $ask = Get-DemoAskSummary -Result $records
        if ($null -eq $ask) {
            Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.Ask' -State 'Skipped' -Status 'Not selected' -Message 'Not set up: the Insights app''s step stopped before it (the Insights app row says why). The next run sets it up.' -MaxLength 1200
        }
        else {
            Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.Ask' -State $ask.State -Status $ask.Status -Message $ask.StepMessage -MaxLength 1200
            if ([bool]$ask.Warning) {
                Write-DemoLog -Level Warning -Message ('The Copilot chat in the Insights app (Ask) needs attention; it doesn''t block DONE, and the deployment goes on. {0} {1}' -f $ask.Reason, $ask.HowTo)
            }
        }
    }
    catch {
        if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) {
            throw
        }
        Write-DemoLog -Level Warning -Message ('The Insights app''s outcome couldn''t be shown on the status page: {0}' -f (Get-DemoExceptionText -Exception $_.Exception))
    }
    return $records
}

function Get-DemoInsightsAppManageRecord {
    <#
    .SYNOPSIS
    What the deployment state records about the Insights app's Manage after one of deploy.ps1's app steps (2026-11-19,
    ADR 0029): @{ AppControlNotebookId = <NB_DatabaseHub_Control's item ID in Manage's settings, or ''> } when the step
    deployed the app (FABRIC.APP.DEPLOY Pass) and wrote Manage's settings (FABRIC.APP.ACTIONS), and an empty hashtable,
    which records nothing, otherwise. Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @()
    )

    $all = @($Result | Where-Object { $null -ne $_ })
    $deploy = @($all | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.DEPLOY' }) | Select-Object -Last 1
    $actions = @($all | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.ACTIONS' }) | Select-Object -Last 1
    if ($null -eq $deploy -or [string]$deploy.status -ne 'Pass' -or $null -eq $actions) {
        return @{}
    }
    $notebook = ([string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $actions -Name 'evidence') -Name 'controlNotebookId')).ToLowerInvariant()
    return @{ AppControlNotebookId = $(if ($notebook -match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') { $notebook } else { '' }) }
}

function Get-DemoInsightsAppManageGap {
    <#
    .SYNOPSIS
    Why the Insights app's step runs once more after the session control's Fabric part, or '' when it doesn't
    (2026-11-19): the control's notebook is in Fabric now, and the app's Manage was deployed without it. Pure. Internal.

    .DESCRIPTION
    The app's step reads NB_DatabaseHub_Control's IDs when it stages the app (Resolve-DemoFabricAppItem), and the parallel
    path puts the notebook in Fabric only after its tracks, so a first deployment's Manage had none and copied each request
    for Run all (FABRIC.APP.ACTIONS: "missing NB_DatabaseHub_Control"; the final tests' net-new run, 2026-11-19). The step
    runs once more when the control's Fabric part put the notebook in Fabric in this run (CONTROL.FABRIC.NOTEBOOK Pass),
    and:
    - this run deployed the app without the notebook in Manage's settings (Get-DemoInsightsAppManageRecord); or
    - this run didn't run the app's step (a resume after its Fabric step), an earlier run published the app in full (the
      state's FabricSha256), and the state records no notebook for its Manage (AppControlNotebookId, which an environment
      deployed before 2026-11-19 doesn't have).
    A run whose app wasn't deployed, or whose control notebook isn't in Fabric, says why in those records instead.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @(),

        [AllowEmptyCollection()]
        [object[]] $ControlResult = @(),

        [AllowNull()]
        [object] $State = $null
    )

    $placed = @($ControlResult | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'CONTROL.FABRIC.NOTEBOOK' }) | Select-Object -Last 1
    if ($null -eq $placed -or [string]$placed.status -ne 'Pass') {
        return ''
    }
    $app = @($Result | Where-Object { $null -ne $_ -and (Test-DemoInsightsAppRecord -Result $_) })
    if (@($app | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.DEPLOY' }).Count -gt 0) {
        $record = Get-DemoInsightsAppManageRecord -Result $app
        if (-not $record.Contains('AppControlNotebookId') -or $record['AppControlNotebookId']) {
            return ''
        }
        return 'This run deployed the Insights app before NB_DatabaseHub_Control was in Fabric, so its Manage copies each request for Run all; the notebook is there now, so the app is deployed once more with its IDs.'
    }
    if (-not [string](Get-DemoMemberValue -InputObject $State -Name 'FabricSha256') -or [string](Get-DemoMemberValue -InputObject $State -Name 'AppControlNotebookId')) {
        return ''
    }
    return 'No record says the Insights app''s Manage has NB_DatabaseHub_Control (an earlier run deployed the app before the notebook was in Fabric, or before 2026-11-19), so the app is deployed once more with its IDs.'
}

function Complete-DemoInsightsAppManage {
    <#
    .SYNOPSIS
    The Insights app's step once more, after the session control's Fabric part, when the app's Manage was deployed without
    NB_DatabaseHub_Control (Get-DemoInsightsAppManageGap, 2026-11-19), so a first deployment's Manage sends its actions
    from the app. Internal.

    .DESCRIPTION
    Its records replace the earlier step's records with the same check IDs in -Results (so DONE and the status page show
    FABRIC.APP.ACTIONS as it is now), and the state records the notebook the app's Manage now has (AppControlNotebookId).
    Returns its records, or nothing when the step isn't needed. Never a Fail and never in DONE's way: the app's records
    are non-blocking (ConvertTo-DemoInsightsAppRecord), and a state that can't be recorded is a log Warning only.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]] $Results,

        [AllowEmptyCollection()]
        [object[]] $ControlResult = @(),

        [AllowNull()]
        [object] $State = $null,

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    $reason = Get-DemoInsightsAppManageGap -Result $Results.ToArray() -ControlResult $ControlResult -State $State
    if (-not $reason) {
        return @()
    }
    Write-DemoLog -Message $reason
    $records = @(Invoke-DemoInsightsAppStep -Config $Config -ConfigPath $ConfigPath -FabricResult $Results.ToArray() -ProgressPath $ProgressPath | Where-Object { $null -ne $_ })
    $ids = @($records | ForEach-Object { [string]$_.checkId } | Select-Object -Unique)
    foreach ($item in @($Results | Where-Object { $null -ne $_ -and [string]$_.checkId -in $ids -and (Test-DemoInsightsAppRecord -Result $_) })) {
        $null = $Results.Remove($item)
    }
    $Results.AddRange([object[]]$records)
    $record = Get-DemoInsightsAppManageRecord -Result $records
    if ($record.Count -gt 0) {
        try {
            Set-DemoDeploymentState -Config $Config -Value $record -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The Insights app was deployed once more, but what its Manage has wasn''t recorded: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        }
    }
    return $records
}

function Get-DemoEndStopUploadText {
    # When T2's first migration assessment uploaded as the stop at the end of an update waited for it (DEPLOY.ENDSTOP's
    # evidence t2AssessmentUploadedAt, F18), as text, or ''. The evidence went through JSON (New-DemoResult), which turns an
    # ISO 8601 time into a DateTime: that's "yyyy-MM-dd HH:mm UTC" again. Pure. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [object] $EndStop = $null
    )

    $value = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $EndStop -Name 'evidence') -Name 't2AssessmentUploadedAt'
    if ($value -is [datetime] -or $value -is [System.DateTimeOffset]) {
        return (ConvertTo-DemoUtcDate -Value $value).ToString("yyyy-MM-dd HH:mm 'UTC'", [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return [string]$value
}

function Get-DemoInsightsAppMigrationGap {
    <#
    .SYNOPSIS
    Why the Insights app's step runs once more at the end of an update, or '' when it doesn't (F18, 2026-11-20): the stop
    at the end waited for T2's first migration assessment and saw it upload, after this run had deployed the app with no
    readiness saved. Pure. Internal.

    .DESCRIPTION
    The app shows T2's readiness as Azure had it when configure-fabric-app.ps1 last deployed it (dbhub-app.json's
    t2Migration, R924). On the first update that turns T2's assessment on, the app deploys a few minutes before that
    assessment's first upload, so its Migration card showed only the Azure portal's path until the next deploy.ps1
    (dbhubfu, 2026-11-20). The stop at the end of an update already waits for that upload (Wait-DemoUpdateStopWork), and
    DEPLOY.ENDSTOP's evidence t2AssessmentUploadedAt says when it came. The step runs once more when that time is set, this
    run deployed the app (FABRIC.APP.DEPLOY Pass), and its FABRIC.APP.ESTATE has no t2MigrationReadAt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @(),

        [AllowNull()]
        [object] $EndStop = $null
    )

    $uploadedAt = Get-DemoEndStopUploadText -EndStop $EndStop
    if (-not $uploadedAt) {
        return ''
    }
    $app = @($Result | Where-Object { $null -ne $_ -and (Test-DemoInsightsAppRecord -Result $_) })
    $deploy = @($app | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.DEPLOY' }) | Select-Object -Last 1
    $estate = @($app | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.ESTATE' }) | Select-Object -Last 1
    if ($null -eq $deploy -or [string]$deploy.status -ne 'Pass' -or $null -eq $estate) {
        return ''
    }
    if ([string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $estate -Name 'evidence') -Name 't2MigrationReadAt')) {
        return ''
    }
    return ('T2''s first migration assessment uploaded at {0}, after this run deployed the Insights app, so the app is deployed once more and its Migration card shows T2''s readiness now, not at the next ./scripts/deploy.ps1.' -f $uploadedAt)
}

function Complete-DemoInsightsAppMigration {
    <#
    .SYNOPSIS
    The Insights app's step once more at the end of an update, once T2's first migration assessment uploaded
    (Get-DemoInsightsAppMigrationGap, F18, 2026-11-20), so the app's Migration card shows T2's readiness from this run on.
    Returns the records the run's results get, or nothing when the step isn't needed. Internal.

    .DESCRIPTION
    Complete-DemoDeploymentRun calls it after the stop at the end, so the VMs are deallocated already: the app's step needs
    only Fabric, and the readiness comes from T2's SQL Server instance resource in Azure, which keeps it.
    - The app deployed again (FABRIC.APP.DEPLOY Pass): its records, which replace the earlier ones with the same check IDs
      in the run's results (Merge-DemoRunResult), so FABRIC.APP.ESTATE has t2MigrationReadAt; their FABRIC.APP.DEPLOY's
      evidence says why (redeployedFor t2Migration).
    - It didn't: the earlier records stay, since the app deployed earlier in this run still works, and FABRIC.APP.MIGRATION
      (a Warning) says that its Migration card shows the Azure portal's path until the next deploy, with the fix. The
      status page's Insights app and Ask rows show the earlier records again, with that Warning.
    Never a Fail and never in DONE's way: the app's records are non-blocking (ConvertTo-DemoInsightsAppRecord).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [AllowEmptyCollection()]
        [object[]] $Result = @(),

        [AllowNull()]
        [object] $EndStop = $null,

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    $reason = Get-DemoInsightsAppMigrationGap -Result $Result -EndStop $EndStop
    if (-not $reason) {
        return @()
    }
    Write-DemoLog -Message $reason
    $earlier = @($Result | Where-Object { $null -ne $_ -and (Test-DemoInsightsAppRecord -Result $_) })
    $records = $null
    try {
        $records = @(Invoke-DemoInsightsAppStep -Config $Config -ConfigPath $ConfigPath -FabricResult $Result -ProgressPath $ProgressPath | Where-Object { $null -ne $_ })
    }
    finally {
        if ($null -eq $records) {
            # Stopped (Ctrl+C) during the deploy once more (the review of 2026-11-20): the step set both rows to Running and
            # let the stop through, so they show the app as this run deployed it earlier, whose records the results keep.
            Restore-DemoInsightsAppRow -Record $earlier -ProgressPath $ProgressPath
        }
    }
    $deploy = @($records | Where-Object { [string]$_.checkId -eq 'FABRIC.APP.DEPLOY' }) | Select-Object -Last 1
    if ($null -ne $deploy -and [string]$deploy.status -eq 'Pass') {
        # The script's records come back through JSON, so their evidence is an object; a test's may be a dictionary.
        $evidence = Get-DemoMemberValue -InputObject $deploy -Name 'evidence'
        if ($evidence -is [System.Collections.IDictionary]) {
            $evidence['redeployedFor'] = 't2Migration'
        }
        elseif ($null -ne $evidence -and $evidence -isnot [string] -and $evidence -isnot [System.ValueType]) {
            $evidence | Add-Member -NotePropertyName 'redeployedFor' -NotePropertyValue 't2Migration' -Force
        }
        return $records
    }
    $why = if ($null -ne $deploy) { '{0}: {1}' -f [string]$deploy.checkId, [string]$deploy.message } else { (Get-DemoInsightsAppSummary -Result $records).Reason }
    $warning = ConvertTo-DemoInsightsAppRecord -Record (New-DemoResult -CheckId 'FABRIC.APP.MIGRATION' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('{0} But the app''s deploy once more didn''t pass ({1}), so its Migration card shows the Azure portal''s path to T2''s assessment until the next deploy. The app deployed earlier in this run works as before.' -f $reason, $why.TrimEnd('.')) -Evidence ([ordered]@{ t2AssessmentUploadedAt = (Get-DemoEndStopUploadText -EndStop $EndStop) }) -Remediation 'Run ./scripts/configure-fabric-app.ps1: it deploys the app with T2''s readiness as Azure has it now, without the rest of the deployment.' -DocUrl 'https://learn.microsoft.com/sql/sql-server/azure-arc/migration-assessment')
    # The status page shows the app as this run deployed it, with the Warning, not the deploy once more that didn't pass.
    Restore-DemoInsightsAppRow -Record (@($earlier) + @($warning)) -ProgressPath $ProgressPath
    Write-DemoLog -Level Warning -Message ('{0} {1}' -f $warning.message, $warning.remediation)
    return @($warning)
}

function Restore-DemoInsightsAppRow {
    <#
    .SYNOPSIS
    The status page's Insights app and Ask rows from Record, the app's records as this run deployed it earlier, after the
    app's step once more at the end of an update didn't pass or was stopped (Complete-DemoInsightsAppMigration, F18,
    2026-11-20): that step sets both rows to Running first. Never throws. Internal.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [object[]] $Record = @(),

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    try {
        $app = Get-DemoInsightsAppSummary -Result $Record
        if ($null -ne $app) {
            Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.App' -State $app.State -Status $app.Status -Message $app.StepMessage -MaxLength 1200
        }
        $ask = Get-DemoAskSummary -Result $Record
        if ($null -ne $ask) {
            Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.Ask' -State $ask.State -Status $ask.Status -Message $ask.StepMessage -MaxLength 1200
        }
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The Insights app''s rows couldn''t be shown again on the status page: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
    }
}

function Get-DemoResolvedWorkspaceId {
    # The Fabric workspace's ID that configure-fabric.ps1's records name (FABRIC.RESOLVE.WORKSPACE: found, created, or the
    # fabric.workspaceId override), or '' when none did. Pure. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @()
    )

    $pattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    $named = @($Result | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'FABRIC.RESOLVE.WORKSPACE' -and [string]$_.status -ne 'Fail' })
    for ($index = $named.Count - 1; $index -ge 0; $index--) {
        $id = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $named[$index] -Name 'evidence') -Name 'workspaceId')
        if ($id -match $pattern -and $id -ne '00000000-0000-0000-0000-000000000000') {
            return $id.ToLowerInvariant()
        }
    }
    return ''
}
