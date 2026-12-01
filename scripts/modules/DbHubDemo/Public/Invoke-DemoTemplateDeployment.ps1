function Invoke-DemoTemplateDeployment {
    <#
    .SYNOPSIS
    Deploys azuredeploy.json at subscription scope (or runs its what-if) with the parameters the earlier
    stages resolved, and falls back to regular serverless when Azure rejects the T3 free offer.

    .DESCRIPTION
    The one place the template is deployed (deploy.ps1, start-demo.ps1 when it recreates T3):
    1. Reads the resource group's tags (kept on every redeployment, ADR 0002), the VMs that already exist,
       T1's security type (Resolve-DemoT1SecurityType), and the existing budget's start date, which a
       redeployment must keep (Get-DemoBudgetStartDate: read as text, so a redeploy in a later month than the
       budget's own sends the budget's date, not the template's default; Phase 28 live finding, 2026-11-02).
    2. Builds the parameters with Get-DemoDeploymentParameter, including the bootstrap bundle and the
       workload runner when they were sent, and writes them to a file in a private temporary directory that's
       deleted afterward. When a VM doesn't exist yet, a generated administrator password goes into that file,
       never onto a command line; it's registered for redaction and not stored (ADR 0009).
    3. Runs 'az deployment sub create' (or 'what-if --no-pretty-print') through Invoke-DemoAz, deployment name
       <prefix>-<environment>-main (dbhub-demo-main with the defaults). A what-if that failed only because T4 is stopped
       is DEPLOY.TEMPLATE.WHATIF's Warning, not DEPLOY.TEMPLATE's Fail: a real run starts T4 first
       (Get-DemoT4StoppedWhatIfResult; 2026-11-30).
    4. If the deployment fails because Azure rejected the free offer (Resolve-DemoT3FreeOfferError), it
       deploys again with t3UseFreeLimit false and returns the T3.FREEOFFER Warning (ADR 0016, C7). T5's free tier
       (2026-11-18, ADR 0027) is decided first (Resolve-DemoT5FreeTier, DEPLOY.T5.FREETIER: an existing account keeps what
       it has; a new one gets it when no other account in the subscription has it), and a refusal deploys again without it,
       once (a DEPLOY.T5.FREETIER Warning).
    5. Phase 24: an existing VM's disks whose type drifted from the profile (Get-DemoVmDiskDrift; the
       subscription's automation can switch a deallocated VM's disks to Standard HDD) keep their current type
       through diskSkuOverrides, with the DEPLOY.DISKS.DRIFT Warning; T4's availability zone goes only to a
       server that doesn't exist yet.
    6. T4's fallback (ADR 0019; since T4's 4-vCore default, 2026-11-04), only when T4 doesn't exist yet, and only for
       Azure's SkuNotAvailable or, since 2026-11-22 (F37), Learn's refusal over the subscription's vCore quota
       (Get-DemoT4QuotaRefusal), which skips the retry in another zone; another quota, a policy denial, or a transient
       error fails the template as before. For a size
       t4SkuName sets (2026-11-09, user-directed: "fall back automatically, cheapest first, with a Warning"): the size
       once more in another zone the region lists for it, then the next size Azure accepts, cheapest first
       (Get-DemoT4FallbackOrder: the sizes that cost as much or more, then the cheaper ones, nearest first), each after
       its cost check, which only reports (DEPLOY.T4.SKU Warning), and, when Azure refused them all, the rest without T4
       and the DEPLOY.T4.SKU Fail; up to 8 attempts. Without t4SkuName: a refused Standard_D4ds_v5 deploys again in
       another zone the region's capabilities
       list for it (Get-DemoT4SkuZone), once; then with Standard_D4ads_v5, General Purpose with 4 vCores too, so
       autonomous tuning stays on; a refused Standard_D4ads_v5 moves to Standard_D2ds_v5 (2 vCores, autonomous tuning
       off), but only after its cost check (Get-DemoT4GeneralPurposeCost: its price from the Azure Retail Prices API now,
       and the demo's worst-case month, with T4's 7-day automatic restart, its storage, and its Defender plans, against
       monthlyCeilingUsd, and a session against sessionCeilingUsd), which runs right before every creation at that size
       on the fallback's behalf, and again after Azure refuses the T3 free offer, because it counted the offer's
       allowance (review of 20e855c), unless that attempt had already created the server (below); over either ceiling,
       or without a price, it's a Warning, and T4 is created anyway (2026-11-09: T4 is part of every deployment); and a
       refused Standard_D2ds_v5 deploys again without T4, the DEPLOY.T4.SKU Fail (every run tries the sizes again,
       because Azure's regional capacity changes; an older run's None or Refused record gets DEPLOY.T4.RETRY). Each step
       is a DEPLOY.T4.SKU Warning, and T4 created at another size than the one the configuration asks for gets
       DEPLOY.T4.FALLBACK (2026-11-09, user-directed: "make sure to add a notification of it though to say what you tried
       to deploy and what was deployed included cost difference"): a Warning, a console line, and T4Note, with the sizes
       Azure refused and the zones tried, the size deployed, and T4's monthly estimate at both, light use and worst case,
       with the difference (New-DemoT4SizeChangeResult). -T4StartSku starts further down when preflight already ruled
       sizes out. What was chosen goes into the resource group's DbHubT4Size tag at once, with what Azure refused in
       DbHubT4Refused, and into the tags the template carries, for later runs (Resolve-DemoEffectiveConfig, which this
       function applies to a configuration that isn't resolved yet; a record holds while the configuration asks for the
       size Azure refused, so a server the fallback created keeps its size); Phase 28's DbHubT4Sku tag is dropped. An
       existing server whose size the configuration doesn't set keeps its size when a record says so; otherwise, with
       -ScaleT4 (deploy.ps1) and T4 Ready, it scales to the default, Standard_D4ds_v5, which restarts it (DEPLOY.T4.SIZE
       Warning; a refused scale keeps its size and records it), and without -ScaleT4 (start-demo.ps1) or while T4 isn't
       Ready, it keeps its size (DEPLOY.T4.SKU Pass when that differs from the configured size). A move to a larger size,
       the default or a t4SkuName the configuration changed on an existing server (with -ScaleT4), is priced first with
       the 2-vCore fallback's estimate at that size (Get-DemoT4GeneralPurposeCost, with the safety stops' restart
       coverage), because deploy.ps1 -FromStage Infrastructure skips preflight's cost checks (review of PR 20): over
       either ceiling, or without a price, the server keeps its size this time (DEPLOY.T4.SIZE Ceiling, naming the ceiling
       to raise; nothing recorded, so the next run checks again). T4 that doesn't exist yet is priced the same way at the
       size the first attempt creates when -PriceT4Creation says preflight didn't run (#26, 2026-11-17), unless a fallback
       step's own check prices that size: over either ceiling, or without a price, it's DEPLOY.T4.SIZE's Create Warning,
       which names the ceiling to raise and a cheaper t4SkuName, on the console, in T4Note, and at DONE, and T4 is created
       anyway; priced again after Azure rejects the T3 free offer, and, when Azure refuses that size, the next size the
       fallback tries is priced instead, unless the fallback's own check prices it. A record that doesn't
       match the server that exists is cleared, never set to its size, unless it's the size a refused scale kept. A
       record no longer holds once the configuration sets t4SkuName (review finding 5). The VMs that exist are read again
       before each attempt, so a VM a failed attempt created never gets an osProfile again, and so are the group's tags
       (2026-11-19), so a tag another command wrote meanwhile isn't lost. While the fallback is
       choosing, T4 is read again after each failed attempt that sent it (review of 64c28b2): its server depends only on
       the network, so an attempt that failed for another resource (the T3 free offer, a budget) can still have created
       it, and a server that exists is treated as existing from then on: it keeps its own size and record, isn't priced
       again, even after the T3 free offer's rejection (it exists and bills), is never recorded None or Refused, and is
       never moved to another size, which would resize it. A server Azure refused isn't one of those (live, 2026-11-09):
       Azure keeps it as a shell for a few minutes, first without a usable state, then Dropping, so after a failed attempt
       a server whose state isn't one of a deployed server's (Ready, Stopped, Starting, Stopping, Updating, Restarting,
       Disabled, Inaccessible) is checked against the T4 deployment's own operations first (Get-DemoT4CreateFailure): a
       SkuNotAvailable for the size the attempt sent is a refusal, whatever the shell's state, and the fallback goes on.
       The next attempt creates a server with the same name, so it waits until the shell is gone (DEPLOY.T4.REMOVING), at
       most -T4RemovalWaitMinutes, read every -T4RemovalPollSeconds, said on the console and on the status page's
       Infrastructure and T4 rows (-ProgressPath); a run that starts while the shell is still there waits the same way.
       When it outlasts the bound, the run records the next size of the fallback with what Azure refused, so the plain
       rerun goes on from there, and ends NOT DONE (DEPLOY.T4.REMOVING Fail).
    7. Phase 28 live finding (2026-11-02): a deployment that failed while it ran (DeploymentFailed) and isn't retried
       above gets DEPLOY.TEMPLATE's Fail with the innermost errors of its failed operations, nested deployments
       included (Get-DemoDeploymentFailure, New-DemoTemplateFailureResult), for example "Microsoft.Consumption/budgets
       budget-dbhub-demo: 400: Start date of budgets cannot be updated. ..."; when they can't be read, the Azure
       CLI's error, as before. A refused budget start date gets a remediation that says how to recreate the budget.
    8. Review of T5 (2026-11-19): when this run creates T5's account and the deployment failed in T5's resources alone
       (Get-DemoT5OnlyFailure: a region that refuses new Azure Cosmos DB accounts, or a policy that denies them), the
       template is deployed again once without T5 (Copy-DemoT5OffConfig), with DEPLOY.T5's Warning (Azure's reason, and
       t5Enabled false as the fix when it lasts), and the group records it (DbHubT5Refused), so a resume leaves T5 out
       instead of starting from preflight; a run whose template creates T5 clears it.

    Deployment success alone is never Pass (ADR 0012): the result is DEPLOY.TEMPLATE Pass only with the
    provisioning state Succeeded, and later stages check what was deployed.

    Returns Succeeded, Results (DEPLOY.TEMPLATE plus any fallback Warning), Outputs (the template outputs as
    name -> value), Changes (what-if only), T3UseFreeLimit (what was deployed), T4Enabled and T4SkuName (what
    T4 got), T4Note (the fallback's line for the console and the status page, or ''), and T5Enabled and T5LeftOut
    (whether T5 was deployed, and Azure's reason when this run left it out, or '').

    Sources (checked 2026-10-20; the last three 2026-11-02):
    - az deployment sub create: https://learn.microsoft.com/cli/azure/deployment/sub#az-deployment-sub-create
    - What-if: https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-what-if
    - Find error codes: https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/find-error-code
    - az deployment operation sub list: https://learn.microsoft.com/cli/azure/deployment/operation/sub#az-deployment-operation-sub-list
    - az deployment operation group list: https://learn.microsoft.com/cli/azure/deployment/operation/group#az-deployment-operation-group-list
    - T4's compute tiers and capacity errors (2026-11-02): https://learn.microsoft.com/azure/postgresql/configure-maintain/concepts-compute,
      https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors
    - A stopped server starts again after 7 days (2026-11-02): https://learn.microsoft.com/azure/postgresql/overview
    - T4's server, read again after a failed attempt (Get-DemoT4State, through 'az rest'; as the review of 20e855c cites
      it): https://learn.microsoft.com/rest/api/postgresql/servers/get

    .PARAMETER Config
    Configuration from Get-DemoConfig.

    .PARAMETER Action
    Create (default) or WhatIf.

    .PARAMETER NetworkMode
    public or private, as preflight resolved networkMode.

    .PARAMETER T3UseFreeLimit
    The free-offer decision (preflight's PREFLIGHT.T3.FREEOFFER).

    .PARAMETER T3AdminGroupDisplayName
    The P6 group's display name (preflight's PREFLIGHT.P6.GROUP).

    .PARAMETER BootstrapBundleSha256
    The bundle sent to both VMs; empty deploys the infrastructure only.

    .PARAMETER BootstrapChunkCount
    The bundle's chunk count.

    .PARAMETER WorkloadRunnerSha256
    The workload runner sent to the VMs; empty leaves the runner steps Not selected.

    .PARAMETER WorkloadRunnerChunkCount
    The runner's chunk count.

    .PARAMETER T2OsDiskSourceId
    A golden snapshot for a new archost01 (Resolve-DemoT2Source); ignored when archost01 exists. An existing
    archost01 without an osProfile (restored from a golden disk) always gets its OS disk attached, so no path
    asks Azure to rebuild it from the image (ADR 0018).

    .PARAMETER T4StartSku
    Where T4's fallback starts when preflight already ruled sizes out (ADR 0019): without t4SkuName, Standard_D4ads_v5 or
    Standard_D2ds_v5 (its cost check still runs right before the attempt, and only reports); for a size t4SkuName sets
    (2026-11-09), a size in its fallback order (Get-DemoT4FallbackOrder). Ignored when T4 exists.

    .PARAMETER ScaleT4
    deploy.ps1's: an existing T4 whose size the configuration doesn't set, and no record keeps, scales to the default,
    Standard_D4ds_v5, when it's Ready and its cost check passes (2026-11-04); a t4SkuName the configuration changed to a
    larger size is priced the same way first. Without it (start-demo.ps1's T3 recreation, which checks the cost before it
    starts), T4 keeps its size, and a size the configuration sets goes to the template as before.

    .PARAMETER TemplatePath
    The compiled template; defaults to the repository's azuredeploy.json.

    .PARAMETER PriceT4Creation
    deploy.ps1's, when this run skipped preflight (-FromStage, or a resume past it; #26, 2026-11-17): T4 that doesn't exist
    yet is priced at the size the first attempt creates before it's created, as a scale-up is (Get-DemoT4GeneralPurposeCost,
    with the safety stops' restart coverage, against monthlyCeilingUsd and sessionCeilingUsd). It only reports: over either
    ceiling, or without a price, DEPLOY.T4.SIZE's Create Warning, and T4 is created anyway.

    .PARAMETER ProgressPath
    deploy.ps1's progress model, for the wait for a refused T4 server's removal on the status page's Infrastructure and
    T4 rows (2026-11-09); '' writes nothing there.

    .PARAMETER T4RemovalWaitMinutes
    How long the fallback waits for Azure to remove a T4 server it refused before it creates T4 again with the same name
    (2026-11-09; 15 by default, live: about 3 minutes). 0 reads once.

    .PARAMETER T4RemovalPollSeconds
    How often that wait reads T4's server (15 by default).

    .PARAMETER T5Policy
    PREFLIGHT.POLICY.COSMOSPUBLIC's evidence (2026-11-21, ADR 0027): whether a policy needs T5's private endpoint, for a T5
    this run creates (Resolve-DemoT5NetworkAccess). Without it, a new T5 gets the endpoint, which works under any policy;
    an existing T5 keeps what it has either way. DEPLOY.T5.NETWORK says which and why.

    .EXAMPLE
    Invoke-DemoTemplateDeployment -Config $config -NetworkMode private -T3UseFreeLimit $false
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidateSet('Create', 'WhatIf')]
        [string] $Action = 'Create',

        [Parameter(Mandatory)]
        [ValidateSet('public', 'private')]
        [string] $NetworkMode,

        [Parameter(Mandatory)]
        [bool] $T3UseFreeLimit,

        [string] $T3AdminGroupDisplayName = '',

        [ValidatePattern('^([0-9a-fA-F]{64})?$')]
        [string] $BootstrapBundleSha256 = '',

        [ValidateRange(0, 999)]
        [int] $BootstrapChunkCount = 0,

        [ValidatePattern('^([0-9a-fA-F]{64})?$')]
        [string] $WorkloadRunnerSha256 = '',

        [ValidateRange(0, 999)]
        [int] $WorkloadRunnerChunkCount = 0,

        [string] $T2OsDiskSourceId = '',

        [ValidateSet('', 'Standard_D4ds_v5', 'Standard_D4ads_v5', 'Standard_D2ds_v5', 'Standard_B1ms', 'Standard_B2s', 'None', 'Refused')]
        [string] $T4StartSku = '',

        [switch] $ScaleT4,

        [string] $TemplatePath = (Join-Path -Path $script:RepoRoot -ChildPath 'azuredeploy.json'),

        [switch] $PriceT4Creation,

        [AllowEmptyString()]
        [string] $ProgressPath = '',

        [ValidateRange(0, 120)]
        [int] $T4RemovalWaitMinutes = 15,

        [ValidateRange(1, 300)]
        [int] $T4RemovalPollSeconds = 15,

        [AllowNull()]
        [object] $T5Policy = $null
    )

    $subscriptionId = [string]$Config['subscriptionId']
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $deploymentName = Get-DemoMainDeploymentName -Config $Config
    $docUrl = 'https://learn.microsoft.com/cli/azure/deployment/sub#az-deployment-sub-create'
    $results = [System.Collections.Generic.List[object]]::new()

    $tags = @{}
    $existing = @()
    if (Test-DemoResourceGroupExist -Config $Config) {
        $tags = Get-DemoResourceGroupTag -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName
    }
    # Phase 28's record of T4's Burstable fallback is no longer read (T4's 4-vCore default, 2026-11-04), so the template
    # drops it from the group's tags.
    if ($Action -eq 'Create' -and $tags.Contains('DbHubT4Sku')) {
        $tags.Remove('DbHubT4Sku')
    }
    # Azure never changes a budget's start date, so a redeployment sends the budget's own (Phase 28 live finding,
    # 2026-11-02). Read even without the group: a budget at its scope outlives it.
    $budgetStart = Get-DemoBudgetStartDate -Config $Config
    $securityType = Resolve-DemoT1SecurityType -Config $Config
    $hostVm = Get-DemoHostVmName -Config $Config
    $hostDiskSource = $T2OsDiskSourceId
    # The VMs that exist, and how archost01's OS disk is given, are read again before every attempt: an attempt that
    # failed (a T4 size Azure refused, the T3 free offer) can still have created the VMs, and a VM that exists must
    # never get an osProfile or a new OS disk source again (ADR 0001, ADR 0018).
    $readVms = {
        $vmState = [ordered]@{ Existing = @(); Missing = @(); AttachHostDisk = $false; HostSnapshotId = '' }
        if ($tags.Count -gt 0 -or (Test-DemoResourceGroupExist -Config $Config)) {
            $vmState.Existing = @(Get-DemoExistingVmName -Config $Config)
        }
        $vmState.Missing = @(@('sqlvm01', $hostVm) | Where-Object { $_ -notin $vmState.Existing })
        # An existing host restored from a golden disk has no osProfile and keeps its attached disk (ADR 0018).
        if ($hostVm -eq 'archost01' -and 'archost01' -in $vmState.Existing) {
            $computerName = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('vm', 'show', '--resource-group', $resourceGroupName, '--name', 'archost01', '--query', 'osProfile.computerName', '--output', 'tsv') -AllowFailure
            $vmState.AttachHostDisk = $computerName.ExitCode -eq 0 -and [string]::IsNullOrWhiteSpace([string]$computerName.StdOut)
        }
        $vmState.HostSnapshotId = if ($hostVm -eq 'archost01' -and 'archost01' -in $vmState.Missing) { $hostDiskSource } else { '' }
        [pscustomobject]$vmState
    }
    $vms = & $readVms
    $existing = @($vms.Existing)
    $missing = @($vms.Missing)
    $attachHostDisk = $vms.AttachHostDisk
    $hostSnapshotId = $vms.HostSnapshotId

    # Existing disks whose type drifted from the profile keep their current type (Phase 24): the subscription's
    # automation can switch a deallocated VM's disks to Standard HDD, and Azure refuses to change an OS disk's
    # type through its VM (OperationNotAllowed), which failed the whole template on 2026-10-26.
    $diskOverrides = @{}
    if ($existing.Count -gt 0) {
        $drift = @(Get-DemoVmDiskDrift -Config $Config -VmName $existing)
        foreach ($item in $drift) {
            $diskOverrides[[string]$item.DiskName] = [string]$item.Current
        }
        if ($drift.Count -gt 0) {
            $results.Add((New-DemoDiskDriftResult -CheckId 'DEPLOY.DISKS.DRIFT' -Drift $drift -VmName $existing))
        }
    }
    # T4's size (ADR 0019). A configuration that isn't resolved yet (start-demo.ps1's T3 recreation, a caller that reads no
    # record) gets what the fallback recorded in the group's tags; a size the file sets always wins. T4 keeps the zone it
    # was created in, so the configured zone goes only to a new server (Phase 24).
    $t4TagName = (Get-DemoDeploymentStateTagName)['T4Sku']
    $t4RefusedTagName = (Get-DemoDeploymentStateTagName)['T4Refused']
    $t4Explicit = Test-DemoT4SkuExplicit -Config $Config
    $effective = Resolve-DemoEffectiveConfig -Config $Config -State ([pscustomobject]@{ T4Sku = [string]$tags[$t4TagName]; T4Refused = [string]$tags[$t4RefusedTagName] })
    $t4On = Test-DemoT4Enabled -Config $effective
    $t4Exists = $false
    $t4ServerSku = ''
    $t4ServerState = ''
    # A server Azure is deleting (Dropping, 2026-11-09): not T4, but its name is taken until it's gone, so the fallback
    # waits for it before the first attempt that creates T4 (below).
    $t4RemovalPending = $false
    if ($t4On -and $tags.Count -gt 0) {
        $t4Current = Get-DemoT4State -Config $effective -DeploymentId ([string]$tags['deploymentId'])
        $t4Exists = [bool]$t4Current.Exists
        $t4ServerSku = Get-DemoT4ServerSku -Server (Get-DemoMemberValue -InputObject $t4Current -Name 'Server')
        $t4ServerState = [string](Get-DemoMemberValue -InputObject $t4Current -Name 'State')
        $t4RemovalPending = [bool](Get-DemoMemberValue -InputObject $t4Current -Name 'Removing')
        if ($t4RemovalPending) {
            $t4ServerSku = ''
        }
    }
    # T5's network (2026-11-21, ADR 0027): a private endpoint only when something needs it, as T3; an existing account keeps
    # what it has, so an update changes nothing in its network (Resolve-DemoT5NetworkAccess, DEPLOY.T5.NETWORK). Decided
    # before T4's cost checks below, which price T5's network as this run deploys it; the free tier reuses the read.
    $t5PrivateAccess = $true
    $t5State = $null
    $t5NetworkResult = $null
    if (Test-DemoT5Enabled -Config $effective) {
        try {
            $t5State = Get-DemoT5State -Config $effective -DeploymentId $(if ([string]$tags['deploymentId'] -match '^[a-z0-9]{6}$') { [string]$tags['deploymentId'] } else { '' })
            $t5Network = Resolve-DemoT5NetworkAccess -Config $effective -NetworkMode $NetworkMode -Policy $T5Policy -AccountState $t5State
            $t5PrivateAccess = [bool]$t5Network.PrivateAccess
            $t5NetworkResult = $t5Network.Result
            $results.Add($t5NetworkResult)
        }
        catch {
            $t5State = $null
            $t5NetworkResult = New-DemoResult -CheckId 'DEPLOY.T5.NETWORK' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('T5''s network couldn''t be decided ({0}), so it keeps, or gets, a private endpoint, which works in every case.' -f (Protect-DemoText -Text $_.Exception.Message)) -Remediation 'Nothing to do: the next ./scripts/deploy.ps1 decides again.' -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['privateEndpoint'])
            $results.Add($t5NetworkResult)
        }
    }
    $t5EndpointCost = if (Test-DemoT5Enabled -Config $effective) { $t5PrivateAccess } else { $null }
    # Whether T5's account is public now (the review of 31ccf40, 2026-11-22): snet-sqlvm then keeps its Azure Cosmos DB service
    # endpoint in every attempt, also one that moves the account to its private endpoint, because a move that Azure refuses
    # (a policy the endpoint doesn't satisfy, say) leaves the account public, with its rule for that subnet. The next
    # deploy.ps1 drops it once the account reads public network access off.
    $t5WasPublic = Test-DemoT5WasPublic -Config $effective -AccountState $t5State
    # DEPLOY.T5.NETWORK says so when this run moves such an account to its endpoint, on the console and the status page.
    $noteKept = {
        param([object] $Result)
        if ($null -ne $Result -and $t5WasPublic -and $t5PrivateAccess) {
            $Result.evidence['subnetServiceEndpointKept'] = $true
            $Result.message = '{0} snet-sqlvm keeps its Azure Cosmos DB service endpoint until the next ./scripts/deploy.ps1, which drops it once T5 reads public network access off, so T1 reaches T5 whether or not Azure lets it move now.' -f $Result.message
        }
    }
    & $noteKept $t5NetworkResult
    # An existing server keeps its own size unless the configuration sets one, or it moves to the default (below): the
    # fallback never resizes a server, so a redeploy never sends another size to a server the fallback created, whatever
    # the record says (Phase 28 follow-up). A record that doesn't match the server that exists no longer holds, and is
    # cleared rather than set to the server's size: only the fallback writes a size, so a record always means the
    # fallback chose it (review of 20e855c). The same goes for a server that a failed attempt of this run created (below).
    $keepServer = {
        param([System.Collections.IDictionary] $Wanted, [string] $ServerSku)
        if ($ServerSku -cne (Get-DemoT4SkuName -Config $Wanted)) {
            $results.Add((New-DemoResult -CheckId 'DEPLOY.T4.SKU' -Area 't4' -Target 'T4' -Status 'Pass' -Message ('T4 exists as {0} ({1}), so this deployment keeps that size.' -f $ServerSku, (Get-DemoT4SkuSpec -SkuName $ServerSku).Tier) -Evidence ([ordered]@{ serverSku = $ServerSku; configuredSku = (Get-DemoT4SkuName -Config $Wanted) }) -DocUrl 'https://learn.microsoft.com/azure/postgresql/compute-storage/concepts-compute'))
            $Wanted = Copy-DemoT4Config -Config $Wanted -Source server -SkuName $ServerSku
        }
        if ($Action -eq 'Create' -and [string]$tags[$t4TagName] -and [string]$tags[$t4TagName] -cne $ServerSku) {
            $tags[$t4TagName] = ''
            $tags[$t4RefusedTagName] = ''
        }
        return $Wanted
    }
    # T4's 4-vCore default (2026-11-04, user-directed): an existing server whose size the configuration doesn't set and no
    # record keeps (a server from before, whose Phase 28 record isn't read) moves to the default at deploy.ps1's run
    # (-ScaleT4) while it's Ready, which restarts it (DEPLOY.T4.SIZE); otherwise it keeps its size this time. A move to a
    # larger size, the default or a t4SkuName the configuration changed, is priced first, as the 2-vCore fallback is,
    # because deploy.ps1 -FromStage Infrastructure skips preflight's cost checks (review of PR 20): over either ceiling, or
    # without a price, T4 keeps its size this time (DEPLOY.T4.SIZE Ceiling), and the next run checks again. So is a move
    # between the two 4-vCore sizes, whose list prices can differ in a region (Test-DemoT4SizeIncrease, 2026-11-22).
    $t4Default = Get-DemoT4DefaultSkuName -Config $Config
    $t4Scaling = $false
    # T4's read replica (ADR 0025) has to be at least T4's size, so a T4 about to move to another size loses it first (below).
    $t4ScaleTo = ''
    $priceMove = {
        param([string] $Target)
        if (-not (Test-DemoT4SizeIncrease -From $t4ServerSku -To $Target)) {
            return $null
        }
        return (Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $T3UseFreeLimit -SkuName $Target -T5PrivateEndpoint $t5EndpointCost)
    }
    if ($t4Exists -and -not $t4Explicit -and $t4ServerSku) {
        $toDefault = $t4ServerSku -cne $t4Default -and (Get-DemoT4SkuName -Config $effective) -ceq $t4Default
        $moveCost = $null
        if ($toDefault -and $ScaleT4 -and $Action -eq 'Create' -and $t4ServerState -eq 'Ready') {
            $moveCost = & $priceMove $t4Default
        }
        if ($toDefault -and $ScaleT4 -and $Action -eq 'Create' -and $t4ServerState -eq 'Ready' -and ($null -eq $moveCost -or $moveCost.Allowed)) {
            $t4Scaling = $true
            $t4ScaleTo = $t4Default
            $results.Add((New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $t4Default -Outcome Scale -Cost $moveCost))
            Write-DemoLog -Level Warning -Message ('T4 exists as {0}; this deployment scales it to the default, {1}, which restarts it.' -f $t4ServerSku, $t4Default)
        }
        else {
            if ($null -ne $moveCost) {
                $ceiling = New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $t4Default -Outcome Ceiling -Cost $moveCost
                $results.Add($ceiling)
                Write-DemoLog -Level Warning -Message $ceiling.message
            }
            elseif ($toDefault -and $ScaleT4 -and $Action -eq 'Create') {
                $results.Add((New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $t4Default -Outcome Waiting -State $t4ServerState))
            }
            $effective = & $keepServer $effective $t4ServerSku
        }
    }
    elseif ($t4Exists -and $t4Explicit -and $t4ServerSku -and $ScaleT4 -and $Action -eq 'Create' -and (Get-DemoT4SkuName -Config $effective) -cne $t4ServerSku) {
        $wanted = Get-DemoT4SkuName -Config $effective
        $moveCost = & $priceMove $wanted
        if ($null -ne $moveCost -and -not $moveCost.Allowed) {
            $ceiling = New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $wanted -Outcome Ceiling -Cost $moveCost -Explicit
            $results.Add($ceiling)
            Write-DemoLog -Level Warning -Message $ceiling.message
            $effective = Copy-DemoT4Config -Config $effective -Source server -SkuName $t4ServerSku
        }
        elseif ($null -ne $moveCost) {
            $t4ScaleTo = $wanted
            $results.Add((New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $wanted -Outcome Scale -Cost $moveCost -Explicit))
            Write-DemoLog -Level Warning -Message ('T4 exists as {0}; this deployment scales it to {1}, the size your configuration sets, which restarts it.' -f $t4ServerSku, $wanted)
        }
    }
    if ($t4ScaleTo -and $t4Exists) {
        # Azure scales a primary only within its replicas' compute ("Scaling up: First scale up a replica's compute, then
        # scale up the primary"; "Compute on the primary must always be equal to or smaller than the compute on the smallest
        # replica"; Learn, read replicas, checked 2026-11-13). T4's read replica is created for each session anyway (ADR
        # 0025), so one that's there now is deleted before T4 moves; the T4 track creates it again at T4's new size.
        $replicaNow = Get-DemoT4ReplicaState -Config $effective -DeploymentId ([string]$tags['deploymentId'])
        if ($replicaNow.Present) {
            Write-DemoLog -Message ('T4 moves to {0}, so its read replica ({1}) is deleted first; this run creates it again at T4''s new size.' -f $t4ScaleTo, $replicaNow.Names.ServerName)
            $removed = Remove-DemoT4Replica -Config $effective -CheckPrefix DEPLOY -CheckId 'DEPLOY.T4.REPLICA.REMOVE' -DeploymentId ([string]$tags['deploymentId'])
            if ($null -ne $removed) {
                $results.Add($removed)
            }
        }
    }

    $useFreeLimit = $T3UseFreeLimit
    $freeOfferTried = $false
    # T5's free tier (2026-11-18, ADR 0027): an existing account keeps what it has (Azure sets it only at creation); a new one
    # gets it when no other account in the subscription has it (Resolve-DemoT5FreeTier, DEPLOY.T5.FREETIER). A refusal
    # (another account took it meanwhile) deploys again without it, once.
    $t5FreeTier = $false
    $t5FreeTried = $false
    $t5FreeResult = $null
    # Whether this run creates T5's account (review, 2026-11-19): only then does a failure in T5's resources alone deploy
    # the template again without T5 (below), so the rest of the run finishes, instead of ending NOT DONE.
    $t5Creating = $false
    $t5OffTried = $false
    $t5LeftOut = ''
    # A public T5 that Azure Policy denies, or whose public network access it turns off, under a policy preflight didn't find
    # (one assigned to the resource group, say): the template is deployed again once with T5's private endpoint, which works
    # under it (the review of fae05b4, 2026-11-22), before T5 is left out.
    $t5PrivateTried = $false
    if (Test-DemoT5Enabled -Config $effective) {
        try {
            $t5Free = Resolve-DemoT5FreeTier -Config $effective -DeploymentId $(if ([string]$tags['deploymentId'] -match '^[a-z0-9]{6}$') { [string]$tags['deploymentId'] } else { '' }) -AccountState $t5State
            $t5FreeTier = [bool]$t5Free.UseFreeTier
            $t5FreeResult = $t5Free.Result
            $t5Creating = -not [bool]$t5Free.Exists
            $results.Add($t5FreeResult)
        }
        catch {
            $results.Add((New-DemoResult -CheckId 'DEPLOY.T5.FREETIER' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('Whether T5 can use the subscription''s free tier couldn''t be read ({0}), so it''s created without it: its throughput is billed every hour.' -f (Protect-DemoText -Text $_.Exception.Message)) -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['freeTier'])))
        }
    }
    # The fallback works on $effective, only for a server that doesn't exist yet: without t4SkuName (2026-11-04), and for a
    # size t4SkuName sets (2026-11-09, user-directed: "fall back automatically, cheapest first, with a Warning").
    $ladder = $t4On -and -not $t4Exists -and $Action -eq 'Create'
    $t4New = $ladder
    $t4Asked = Get-DemoT4AskedSku -Config $effective
    $t4Pinned = Get-DemoT4PinnedSku -Config $effective
    if ($ladder -and [string]$effective['t4SkuSource'] -ceq 'retry') {
        # 2026-11-09 (user-directed: T4 is part of every deployment): an earlier run's fallback left T4 out (DbHubT4Size
        # None, its cost check, or Refused, every size refused). No record leaves T4 out any more, so this run, which
        # deploys the template, tries the sizes again from the default, because Azure's regional capacity changes; the
        # record goes now.
        $recordedOff = [string]$tags[$t4TagName]
        $tags[$t4TagName] = ''
        $tags[$t4RefusedTagName] = ''
        $retryText = 'An earlier run left T4 out (DbHubT4Size {0}). T4 is part of every deployment, so this run tries its sizes again: {1}, once more in another zone the region lists, then Standard_D4ads_v5, then Standard_D2ds_v5. Only if Azure refuses them all does the run end NOT DONE, with the fix.' -f $(if ($recordedOff) { $recordedOff } else { 'Refused' }), (Get-DemoT4SkuName -Config $effective)
        $results.Add((New-DemoResult -CheckId 'DEPLOY.T4.RETRY' -Area 't4' -Target 'T4' -Status 'Warning' -Message $retryText -Evidence ([ordered]@{ recorded = $recordedOff; startSku = (Get-DemoT4SkuName -Config $effective) }) -Remediation 'Nothing to do. To choose T4''s size yourself, set t4SkuName.' -DocUrl 'https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors'))
        Write-DemoLog -Message $retryText
    }
    $t4Refused = [System.Collections.Generic.List[string]]::new()
    $zoneTried = $false
    $gpChecked = $false
    $gpRefusal = $null
    $gpResult = $null
    # T4's creation priced for a run without preflight (#26): checked once, the size it priced, and its Warning.
    $createChecked = $false
    $createSku = ''
    $createResult = $null
    $t4Note = ''
    # What Azure refused, with the zones tried (DbHubT4Refused, the asked size first), and the cost checks this run made,
    # for the size change's notice (2026-11-09). A record this run starts from brings the refusals it recorded.
    $t4Refusals = [ordered]@{}
    $t4RefusalUtc = ''
    $lastRefusal = $null
    $t4Costs = @{}
    $costCache = @{}
    $stepResult = $null
    if ($ladder -and [string]$effective['t4SkuSource'] -ceq 'record') {
        $recordedRefusal = ConvertFrom-DemoT4RefusedRecord -Value ([string]$tags[$t4RefusedTagName])
        foreach ($item in @($recordedRefusal.Refusals)) {
            $t4Refusals[[string]$item.Sku] = [System.Collections.Generic.List[string]]::new([string[]]@($item.Zones))
        }
        $t4RefusalUtc = [string]$recordedRefusal.TimeUtc
    }
    $refusalList = {
        $list = [System.Collections.Generic.List[object]]::new()
        if (-not $t4Refusals.Contains($t4Asked)) {
            $list.Add([pscustomobject]@{ Sku = $t4Asked; Zones = [string[]]@() })
        }
        foreach ($key in $t4Refusals.Keys) {
            $list.Add([pscustomobject]@{ Sku = [string]$key; Zones = [string[]]@($t4Refusals[$key]) })
        }
        $list.ToArray()
    }
    # The fallback's choice goes into the tags the template carries, which would otherwise put the old value back, and,
    # once the group exists, into the group's tags at once, so a later run (even after a stop) starts from it (Phase 28).
    # A value the group already has isn't written again. With it goes what Azure refused (DbHubT4Refused, 2026-11-09), the
    # asked size first, so the record holds while the configuration asks for that size; without a refusal and without
    # t4SkuName (a start preflight or an older record gave), DbHubT4Refused stays as it is.
    $groupSeen = $tags.Count -gt 0
    $record = {
        # -KeptFrom (#25, 2026-11-17): a refused scale's record, which says the server kept its size (ConvertTo-DemoT4RefusedRecord
        # -Kept), with the size Azure refused first, so DONE and status.ps1 never call the server the fallback's creation; a
        # refusal over the subscription's vCore quota is marked "quota" among its zones (F37, 2026-11-22).
        param([string] $Value, [AllowNull()] [object] $KeptFrom = $null)
        $keptZones = if ($null -ne $KeptFrom) { [string[]]@(@($(if ([string]$KeptFrom.Zone) { [string]$KeptFrom.Zone } else { 'any' })) + @($(if ($null -ne (Get-DemoMemberValue -InputObject $KeptFrom -Name 'Quota')) { 'quota' }))) } else { [string[]]@() }
        $refusedValue = if (-not $Value) { '' } elseif ($null -ne $KeptFrom) { ConvertTo-DemoT4RefusedRecord -Refusal @([pscustomobject]@{ Sku = [string]$KeptFrom.Sku; Zones = $keptZones }) -TimeUtc ([string]$KeptFrom.TimeUtc) -Kept } elseif ($t4Pinned -or $t4Refusals.Count -gt 0) { ConvertTo-DemoT4RefusedRecord -Refusal @(& $refusalList) -TimeUtc $t4RefusalUtc } else { [string]$tags[$t4RefusedTagName] }
        if ([string]$tags[$t4TagName] -ceq $Value -and [string]$tags[$t4RefusedTagName] -ceq $refusedValue) {
            return
        }
        $tags[$t4TagName] = $Value
        $tags[$t4RefusedTagName] = $refusedValue
        if (-not $groupSeen) {
            return
        }
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ T4Sku = $Value; T4Refused = $refusedValue } -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Warning -Message ('T4''s fallback size wasn''t recorded on the resource group, so the next run may try it again: {0}' -f $_.Exception.Message)
        }
    }
    # An older caller's None counts as Standard_D2ds_v5, and Refused as no start (2026-11-09: no step leaves T4 out).
    $startSku = switch ($T4StartSku) { 'None' { 'Standard_D2ds_v5' } 'Refused' { '' } default { $T4StartSku } }
    # T5 left out because Azure didn't create its account (review, 2026-11-19): when, in DbHubT5Refused, so a resume leaves T5
    # out too (Resolve-DemoT5LeftOut) rather than start from preflight; cleared by a run whose template creates T5. Into the
    # tags the template carries and, once the group exists, the group's own, as T4's record does.
    $t5RefusedTagName = (Get-DemoDeploymentStateTagName)['T5Refused']
    $recordT5 = {
        param([string] $Value)
        if ([string]$tags[$t5RefusedTagName] -ceq $Value) {
            return
        }
        $tags[$t5RefusedTagName] = $Value
        if (-not $groupSeen) {
            return
        }
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ T5Refused = $Value } -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Warning -Message ('T5''s record (DbHubT5Refused) wasn''t set on the resource group, so a resume may start from preflight for T5: {0}' -f $_.Exception.Message)
        }
    }
    # T5 moved to its private endpoint for the next attempt (the review of fae05b4, 2026-11-22): DEPLOY.T5.NETWORK says what
    # Azure Policy did, in place of this run's earlier decision, with the account as it is now and whether it existed
    # before this run. The caller sets $t5PrivateAccess and the rest.
    $t5ToPrivate = {
        param([string] $Found, [string] $Text, [object] $State, [object] $Replaces)
        $switched = (Resolve-DemoT5NetworkAccess -Config $effective -NetworkMode $NetworkMode -Policy $T5Policy -AccountState $State -PolicyFound $Found -PolicyFoundText $Text).Result
        $switched.evidence['existed'] = [bool](Get-DemoMemberValue -InputObject $t5State -Name 'Exists')
        & $noteKept $switched
        if ($null -ne $Replaces) {
            [void]$results.Remove($Replaces)
        }
        $results.Add($switched)
        return $switched
    }
    # A refused scale's record (#25) whose server is gone: this run creates T4 at the recorded size, so the record becomes
    # the fallback's, without "kept".
    if ($ladder -and [string]$effective['t4SkuSource'] -ceq 'record' -and (ConvertFrom-DemoT4RefusedRecord -Value ([string]$tags[$t4RefusedTagName])).Kept) {
        & $record ([string]$tags[$t4TagName])
    }
    if ($ladder -and $startSku -and $t4Pinned) {
        # Preflight found the size t4SkuName sets, and maybe the next ones, unavailable here (2026-11-09): the fallback starts
        # at the first size it found, whose cost check and result come right before the first attempt (below).
        $startOrder = [string[]]@(@($t4Asked) + @(Get-DemoT4FallbackOrder -Config $effective))
        $startIndex = [array]::IndexOf($startOrder, [string]$startSku)
        if ($startIndex -gt 0) {
            foreach ($skipped in @($startOrder | Select-Object -First $startIndex)) {
                $t4Refused.Add($skipped)
            }
            $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName $startSku
        }
    }
    elseif ($ladder -and $startSku) {
        # Preflight already ruled sizes out (the region's capability list, a refusal on record, or the cost check); the
        # template carries the choice into the group's tags, as before (Phase 28).
        $refusalDoc = 'https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors'
        switch ($startSku) {
            'Standard_D4ads_v5' {
                $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName 'Standard_D4ads_v5'
                $t4Refused.Add('Standard_D4ds_v5')
                $tags[$t4TagName] = 'Standard_D4ads_v5'
                $tags[$t4RefusedTagName] = ''
                $results.Add((New-DemoResult -CheckId 'DEPLOY.T4.SKU' -Area 't4' -Target 'T4' -Status 'Warning' -Message 'Preflight found that the region doesn''t offer, or refused, T4''s default Standard_D4ds_v5, so this deployment uses Standard_D4ads_v5, General Purpose with 4 vCores too (autonomous tuning stays on), and later runs keep it.' -Evidence ([ordered]@{ startSku = $T4StartSku }) -Remediation 'Nothing to do. To choose T4''s size yourself, set t4SkuName.' -DocUrl $refusalDoc))
            }
            'Standard_D2ds_v5' {
                # The 2-vCore fallback: its cost check runs right before the attempt, below, and only reports (2026-11-09:
                # T4 is part of every deployment, so neither cost nor autonomous tuning leaves it out).
                $t4Refused.AddRange([string[]]@('Standard_D4ds_v5', 'Standard_D4ads_v5'))
                $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName 'Standard_D2ds_v5'
            }
        }
    }
    # Review finding 5, and 2026-11-09: a record no longer holds once the configuration asks for another size than the one
    # Azure refused (Test-DemoT4RecordInEffect), such as a t4SkuName that names another size; the template carries the
    # group's tags, so it's cleared in them. An older None or Refused goes the same way once t4SkuName is set.
    $recordedNow = [string]$tags[$t4TagName]
    if ($recordedNow -and $Action -eq 'Create' -and (Test-DemoT4Enabled -Config $effective) -and ($t4Explicit -or $recordedNow -cin $script:T4Sizes) -and -not (Test-DemoT4RecordInEffect -Config $Config -Recorded $recordedNow -Refused ([string]$tags[$t4RefusedTagName]))) {
        $tags[$t4TagName] = ''
        $tags[$t4RefusedTagName] = ''
    }
    # The wait for a T4 server Azure refused (live, 2026-11-09): Azure keeps it as a shell that it deletes, Dropping for
    # about 3 minutes, and the next attempt creates a server with the same name, so that attempt waits until the shell is
    # gone: at most -T4RemovalWaitMinutes, read every -T4RemovalPollSeconds, on the console and on the status page's
    # Infrastructure and T4 rows (Azure-side, no action needed). Returns $true once it's gone, or when the reads can't
    # tell (the attempt then answers), and $false while Azure is still removing it.
    $awaitRemoval = {
        param([int] $RemovalMinutes, [int] $RemovalPollSeconds)
        $zone = Get-DemoT4AvailabilityZone -Config $effective
        $what = '{0}{1}' -f (Get-DemoT4SkuName -Config $effective), $(if ($zone) { ' in zone ' + $zone } else { '' })
        $show = {
            param([string] $Text)
            Write-DemoLog -Message $Text
            if ($ProgressPath) {
                # Explicit states: a message alone would set the step Pending. T4's own row hasn't started yet.
                Set-DemoProgressStep -Path $ProgressPath -Id 'Infrastructure' -State 'Running' -Message $Text -AzureSide | Out-Null
                Set-DemoProgressStep -Path $ProgressPath -Id 'T4.Server' -State 'Pending' -Message $Text -AzureSide | Out-Null
            }
        }
        & $show ('Azure is removing the T4 server it refused, which it does within minutes, so the next attempt waits for it to go, up to {0} minutes, before it tries {1}.' -f $RemovalMinutes, $what)
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $polls = [int][System.Math]::Ceiling(($RemovalMinutes * 60) / $RemovalPollSeconds)
        $shell = $true
        $readState = ''
        for ($poll = 0; $poll -le $polls; $poll++) {
            if ($poll -gt 0) {
                Start-Sleep -Seconds $RemovalPollSeconds
            }
            $read = $null
            try {
                $read = Get-DemoT4State -Config $effective -DeploymentId ([string]$tags['deploymentId'])
            }
            catch {
                Write-DemoLog -Level Warning -Message ('T4''s server couldn''t be read while waiting for its removal: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
            }
            $readState = [string](Get-DemoMemberValue -InputObject $read -Name 'State')
            $shell = [bool](Get-DemoMemberValue -InputObject $read -Name 'Removing') -or ([bool](Get-DemoMemberValue -InputObject $read -Name 'Present') -and $readState -notin $script:T4DeployedStates)
            if (-not $shell -and $readState -and $readState -ne 'Unknown') {
                & $show ('Azure removed the T4 server it refused after {0} s, so this run tries {1} now.' -f [int]$clock.Elapsed.TotalSeconds, $what)
                return $true
            }
            if ($poll -gt 0 -and (($poll * $RemovalPollSeconds) % 60) -lt $RemovalPollSeconds) {
                & $show ('Azure is still removing the T4 server it refused ({0}, {1} s so far); {2} waits for it.' -f $(if ($readState) { $readState } else { 'Unknown' }), [int]$clock.Elapsed.TotalSeconds, $what)
            }
        }
        # Reads that couldn't tell aren't a shell: the attempt answers.
        return (-not $shell)
    }
    # One attempt for each size the fallback can try, the asked size's retry in another zone, one without T4 after Azure
    # refused them all, one after the T3 free offer's rejection, one after T5's free tier's refusal, one with T5 behind its
    # private endpoint after a policy refused or changed its public network access (the review of fae05b4, 2026-11-22), and
    # one without T5 after Azure didn't create its account (review, 2026-11-19): 9 without t4SkuName, and up to 11 for a
    # size it sets.
    $attemptLimit = 7 + @(Get-DemoT4FallbackOrder -Config $effective).Count
    for ($attempt = 1; $attempt -le $attemptLimit; $attempt++) {
        # A size t4SkuName sets (2026-11-09): right before the fallback creates T4 at another size, that size's cost check
        # runs, as the 2-vCore one does, and only reports; its result says what this run tries, and why.
        if ($ladder -and $t4Pinned -and (Test-DemoT4Enabled -Config $effective)) {
            $stepSku = Get-DemoT4SkuName -Config $effective
            if ($stepSku -cne $t4Asked -and -not $t4Costs.Contains($stepSku)) {
                $stepCost = Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $useFreeLimit -SkuName $stepSku -Cache $costCache -T5PrivateEndpoint $t5EndpointCost
                $t4Costs[$stepSku] = $stepCost
                & $record $stepSku
                $stepResult = New-DemoT4FallbackResult -Refused $lastRefusal -Next $stepSku -Cost $stepCost -Pinned $t4Pinned
                $results.Add($stepResult)
                Write-DemoLog -Level Warning -Message $stepResult.message
            }
        }
        # Right before the fallback creates T4 at its 2-vCore size, its cost check runs (ADR 0019): the price from the Azure
        # Retail Prices API now, and the worst case with T4's 7-day automatic restart, against both ceilings. Over either,
        # or without a price, it's a Warning, and T4 is created anyway (2026-11-09, user-directed: T4 is part of every
        # deployment). Never for a size the configuration sets.
        if ($ladder -and -not $t4Pinned -and -not $gpChecked -and (Test-DemoT4Enabled -Config $effective) -and (Get-DemoT4SkuName -Config $effective) -ceq 'Standard_D2ds_v5') {
            $gpChecked = $true
            $cost = Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $useFreeLimit -Cache $costCache -T5PrivateEndpoint $t5EndpointCost
            $t4Costs['Standard_D2ds_v5'] = $cost
            if ($cost.Allowed) {
                & $record 'Standard_D2ds_v5'
                $gpResult = New-DemoT4FallbackResult -Refused $gpRefusal -Next 'Standard_D2ds_v5' -Cost $cost
                $results.Add($gpResult)
                Write-DemoLog -Level Warning -Message ('Azure refused T4''s 4-vCore sizes here, so this run creates T4 as General Purpose Standard_D2ds_v5, with autonomous tuning off: {0}.' -f (Format-DemoT4FallbackCostText -Cost $cost))
            }
            else {
                & $record 'Standard_D2ds_v5'
                $gpResult = New-DemoT4FallbackResult -Refused $gpRefusal -Next 'None' -Cost $cost
                $results.Add($gpResult)
                Write-DemoLog -Level Warning -Message $gpResult.message
            }
        }
        # #26 (2026-11-17): a run that skipped preflight (-PriceT4Creation) prices T4's creation at the size this attempt
        # creates, as a scale-up is priced, unless a fallback step's check above priced that size already. Over either ceiling,
        # or without a price, it's DEPLOY.T4.SIZE's Create Warning, which names the ceiling to raise and a cheaper t4SkuName,
        # and T4 is created anyway (T4 is part of every deployment).
        if ($ladder -and $PriceT4Creation -and -not $createChecked -and (Test-DemoT4Enabled -Config $effective)) {
            $createChecked = $true
            $creating = Get-DemoT4SkuName -Config $effective
            if (-not $t4Costs.Contains($creating)) {
                $createSku = $creating
                $createCost = Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $useFreeLimit -SkuName $createSku -Cache $costCache -T5PrivateEndpoint $t5EndpointCost
                $t4Costs[$createSku] = $createCost
                if (-not $createCost.Allowed) {
                    $createResult = New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku '' -SkuName $createSku -Outcome Create -Cost $createCost -Explicit:($createSku -ceq $t4Pinned)
                    $results.Add($createResult)
                    Write-DemoLog -Level Warning -Message $createResult.message
                }
            }
        }
        # A T4 server Azure refused is still a shell that Azure removes (2026-11-09): this attempt creates a server with its
        # name, so it waits for it first. When it outlasts the bound, the plain rerun goes on from the next size of the
        # fallback, recorded now with what Azure refused; a retry in another zone has no record of its own, so the rerun goes
        # on to the next size. Nothing is recorded for a shell this run didn't see refused (a server deleted by hand, say).
        if ($t4RemovalPending -and $Action -eq 'Create' -and $ladder -and (Test-DemoT4Enabled -Config $effective)) {
            $t4RemovalPending = $false
            if (-not (& $awaitRemoval $T4RemovalWaitMinutes $T4RemovalPollSeconds)) {
                $pendingSku = Get-DemoT4SkuName -Config $effective
                $resumeSku = ''
                if ($t4Refusals.Count -gt 0) {
                    $resumeSku = if ($pendingSku -ceq $t4Asked) { Get-DemoT4NextSku -Config $effective -Current $pendingSku } else { $pendingSku }
                    if ($resumeSku) {
                        & $record $resumeSku
                    }
                }
                $refusedText = if ($null -ne $lastRefusal) { 'Azure refused T4''s {0}, and its server' -f [string]$lastRefusal.Sku } else { 'T4''s server' }
                $removingText = '{0} was still being removed after {1}, so this run stopped before it created T4 again; the rest of the demo is as the last attempt left it.' -f $refusedText, $(if ($T4RemovalWaitMinutes -eq 1) { '1 minute' } else { '{0} minutes' -f $T4RemovalWaitMinutes })
                $rerunText = if ($resumeSku) { 'Run ./scripts/deploy.ps1 again in a few minutes: Azure finishes the removal on its own, and the run goes on with {0}, the next size of the fallback (recorded in DbHubT4Size).' -f $resumeSku } else { 'Run ./scripts/deploy.ps1 again in a few minutes: Azure finishes the removal on its own, and the run goes on from there.' }
                $results.Add((New-DemoResult -CheckId 'DEPLOY.T4.REMOVING' -Area 't4' -Target 'T4' -Status 'Fail' -Message ('{0} {1}' -f $removingText, $rerunText) -Evidence ([ordered]@{ refusedSku = $(if ($null -ne $lastRefusal) { [string]$lastRefusal.Sku } else { '' }); pendingSku = $pendingSku; resumeSku = $resumeSku; waitedMinutes = $T4RemovalWaitMinutes }) -Remediation $rerunText -DocUrl 'https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors'))
                Write-DemoLog -Level Warning -Message $removingText
                if ($ProgressPath) {
                    Set-DemoProgressStep -Path $ProgressPath -Id 'T4.Server' -State 'Pending' -Message $removingText | Out-Null
                }
                return [pscustomobject]@{ Succeeded = $false; Results = $results.ToArray(); Outputs = @{}; Changes = @(); T3UseFreeLimit = $useFreeLimit; T4Enabled = (Test-DemoT4Enabled -Config $effective); T4SkuName = (Get-DemoT4SkuName -Config $effective); T4Note = $t4Note; T5Enabled = (Test-DemoT5Enabled -Config $effective); T5LeftOut = $t5LeftOut }
            }
        }
        if ($attempt -gt 1) {
            $vms = & $readVms
            $existing = @($vms.Existing)
            $missing = @($vms.Missing)
            $attachHostDisk = $vms.AttachHostDisk
            $hostSnapshotId = $vms.HostSnapshotId
        }
        # The group's tags again, right before each attempt (2026-11-19, the re-review of the stop at the end of an update):
        # each attempt deploys the group with them, and a group's PUT replaces all its tags, so one that another command wrote
        # since the last read, such as start-demo.ps1's DbHubStartDemoUtc or the busy marker's refresh, would be lost. What
        # this function records itself stays as it set it: T4's size and refusals, T5's record, and Phase 28's DbHubT4Sku,
        # which it drops. A read that fails changes nothing (Get-DemoResourceGroupTag is empty then).
        if ($groupSeen -or (Test-DemoResourceGroupExist -Config $Config)) {
            $ownTags = @($t4TagName, $t4RefusedTagName, $t5RefusedTagName) + @(if ($Action -eq 'Create') { 'DbHubT4Sku' })
            $freshTags = Get-DemoResourceGroupTag -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName
            foreach ($key in @($freshTags.Keys)) {
                if ([string]$key -notin $ownTags) {
                    $tags[[string]$key] = $freshTags[$key]
                }
            }
        }
        $parameterArguments = @{
            Config                    = $effective
            ExistingResourceGroupTags = $tags
            NetworkMode               = $NetworkMode
            ExistingVmName            = $existing
            T1SecurityType            = $securityType.SecurityType
            T3UseFreeLimit            = $useFreeLimit
            T5FreeTier                = $t5FreeTier
            T5PrivateAccess           = $t5PrivateAccess
            T5WasPublic               = $t5WasPublic
        }
        if ($budgetStart) {
            $parameterArguments['BudgetStartDate'] = $budgetStart
        }
        if ($T3AdminGroupDisplayName) {
            $parameterArguments['T3AdminGroupDisplayName'] = $T3AdminGroupDisplayName
        }
        if ($hostSnapshotId) {
            $parameterArguments['T2OsDiskSourceId'] = $hostSnapshotId
        }
        elseif ($attachHostDisk) {
            $parameterArguments['T2AttachExistingOsDisk'] = $true
        }
        if ($BootstrapBundleSha256) {
            $parameterArguments['BootstrapBundleSha256'] = $BootstrapBundleSha256
            $parameterArguments['BootstrapChunkCount'] = $BootstrapChunkCount
            if ($WorkloadRunnerSha256) {
                $parameterArguments['WorkloadRunnerSha256'] = $WorkloadRunnerSha256
                $parameterArguments['WorkloadRunnerChunkCount'] = $WorkloadRunnerChunkCount
            }
        }
        if ($diskOverrides.Count -gt 0) {
            $parameterArguments['DiskSkuOverride'] = $diskOverrides
        }
        if ($t4Exists) {
            $parameterArguments['T4Exists'] = $true
        }
        $document = Get-DemoDeploymentParameter @parameterArguments

        $directory = Initialize-DemoPrivateDirectory -Prefix 'dbhub-deploy'
        try {
            if ($missing.Count -gt 0) {
                # New VMs need an administrator password: generated, registered for redaction, written only to
                # the private parameters file, and discarded afterward (ADR 0009).
                $secure = New-DemoAdminPassword
                $document['parameters']['adminPassword'] = @{ value = [System.Net.NetworkCredential]::new('', $secure).Password }
                $secure.Dispose()
            }
            $path = Write-DemoPrivateFile -Directory $directory -Name 'parameters.json' -Content ($document | ConvertTo-Json -Depth 30)
            $document = $null
            $verb = if ($Action -eq 'WhatIf') { 'what-if' } else { 'create' }
            $arguments = [System.Collections.Generic.List[string]]::new([string[]]@('deployment', 'sub', $verb, '--location', [string]$Config['location'], '--name', $deploymentName, '--template-file', $TemplatePath, '--parameters', "@$path"))
            if ($Action -eq 'WhatIf') {
                $arguments.Add('--no-pretty-print')
            }
            Write-DemoLog -Message ('Template {0}: {1} (VMs that exist: {2}; bundle {3}; runner {4}).' -f $verb, $deploymentName, $(if ($existing) { $existing -join ', ' } else { 'none' }), $(if ($BootstrapBundleSha256) { $BootstrapBundleSha256.Substring(0, 12) } else { 'none' }), $(if ($WorkloadRunnerSha256) { $WorkloadRunnerSha256.Substring(0, 12) } else { 'none' }))
            $started = [System.Diagnostics.Stopwatch]::StartNew()
            $run = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList $arguments.ToArray() -AllowFailure
            $started.Stop()
        }
        finally {
            # Deleted under deploy.ps1 -WhatIf too (2026-11-30): its inherited -WhatIf kept the file, with a new VM's password.
            Remove-DemoPrivateDirectory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
        }

        if ($run.ExitCode -eq 0) {
            $parsed = $null
            if (-not [string]::IsNullOrWhiteSpace([string]$run.StdOut)) {
                $parsed = [string]$run.StdOut | ConvertFrom-Json -Depth 64
            }
            if ($Action -eq 'WhatIf') {
                # Get-DemoMemberValue keeps an array intact, so it's unrolled from a variable.
                $changeValue = Get-DemoMemberValue -InputObject $parsed -Name 'changes'
                $changes = @($changeValue | Where-Object { $null -ne $_ })
                $counts = [ordered]@{}
                foreach ($change in $changes) {
                    $type = [string](Get-DemoMemberValue -InputObject $change -Name 'changeType')
                    $counts[$type] = 1 + [int]$counts[$type]
                }
                $summary = ($counts.Keys | ForEach-Object { '{0} {1}' -f $counts[$_], $_ }) -join ', '
                $results.Add((New-DemoResult -CheckId 'DEPLOY.TEMPLATE.WHATIF' -Area 'infra' -Target 'subscription' -Status 'Pass' -Message ('What-if ran in {0:N0} seconds: {1}.' -f $started.Elapsed.TotalSeconds, $summary) -Evidence ([ordered]@{ changes = $counts; deploymentName = $deploymentName }) -DocUrl 'https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-what-if'))
                return [pscustomobject]@{ Succeeded = $true; Results = $results.ToArray(); Outputs = @{}; Changes = $changes; T3UseFreeLimit = $useFreeLimit }
            }
            $state = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $parsed -Name 'properties') -Name 'provisioningState')
            $duration = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $parsed -Name 'properties') -Name 'duration')
            # A policy that turns a public T5's public network access off (Modify) where preflight can't see it, one assigned
            # to the resource group, say: Azure creates, or updates, the account with it off and no private endpoint, which T1
            # can't reach, so T5.NETWORK would fail and the run end NOT DONE. Read once after the deployment, and the template
            # is deployed again with T5's endpoint, which works under it (the review of fae05b4, 2026-11-22).
            if ($Action -eq 'Create' -and $state -eq 'Succeeded' -and -not $t5PrivateAccess -and -not $t5PrivateTried -and (Test-DemoT5Enabled -Config $effective)) {
                $t5After = $null
                try {
                    $t5After = Get-DemoT5State -Config $effective -DeploymentId $(if ([string]$tags['deploymentId'] -match '^[a-z0-9]{6}$') { [string]$tags['deploymentId'] } else { '' })
                }
                catch {
                    Write-DemoLog -Level Warning -Message ('T5''s network couldn''t be read after the deployment, so T5.NETWORK checks it: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
                }
                $afterPublic = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $t5After -Name 'Account') -Name 'properties') -Name 'publicNetworkAccess')
                if ([bool](Get-DemoMemberValue -InputObject $t5After -Name 'Exists') -and $afterPublic -and $afterPublic -ine 'Enabled') {
                    $t5PrivateTried = $true
                    $t5PrivateAccess = $true
                    $t5EndpointCost = $true
                    $t5NetworkResult = & $t5ToPrivate 'Modified' '' $t5After $t5NetworkResult
                    Write-DemoLog -Level Warning -Message ('Azure Policy turned T5''s public network access off ({0}) when the template deployed it; deploying again with its private endpoint, which works under it.' -f $afterPublic)
                    continue
                }
            }
            $status = if ($state -eq 'Succeeded') { 'Pass' } else { 'Fail' }
            $t4Deployed = Test-DemoT4Enabled -Config $effective
            $t4SkuName = if ($t4Deployed) { Get-DemoT4SkuName -Config $effective } else { '' }
            # Said loudly (ADR 0019): T4 created by the fallback at another size, with whether autonomous tuning is on and its
            # price from the API; an existing T4 scaled to the default; or T4 left out by the fallback. The status page's
            # Infrastructure step and DONE say it too.
            $location = [string]$Config['location']
            if ($state -eq 'Succeeded' -and $t4Deployed -and $t4New -and $t4SkuName -and $t4SkuName -cne $t4Asked) {
                # 2026-11-09 (user-directed: "make sure to add a notification of it though to say what you tried to deploy and
                # what was deployed included cost difference"): every automatic size change says what was tried and refused,
                # with the zones, what was deployed, and T4's monthly estimate at both with the difference, priced as the
                # fallback's cost check is: on the console now, and through T4Note on the status page's Infrastructure and T4
                # rows and at DONE or NOT DONE.
                $askedCost = Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $useFreeLimit -SkuName $t4Asked -Cache $costCache -T5PrivateEndpoint $t5EndpointCost
                $deployedCost = if ($t4Costs.Contains($t4SkuName)) { $t4Costs[$t4SkuName] } else { Get-DemoT4GeneralPurposeCost -Config $effective -NetworkMode $NetworkMode -T3UseFreeLimit $useFreeLimit -SkuName $t4SkuName -Cache $costCache -T5PrivateEndpoint $t5EndpointCost }
                $change = New-DemoT4SizeChangeResult -Config $effective -Deployed $t4SkuName -Refusal @(& $refusalList) -AskedCost $askedCost -DeployedCost $deployedCost
                $results.Add($change)
                $t4Note = [string]$change.message
                Write-DemoLog -Level Warning -Message $t4Note
            }
            elseif ($state -eq 'Succeeded' -and $t4Deployed -and $t4Scaling) {
                $t4Note = 'T4 scaled from {0} to the default, General Purpose {1}, {2}; {3}.' -f $t4ServerSku, $t4SkuName, $(if ((Get-DemoT4Tuning -Config $effective).Enabled) { 'with autonomous tuning on' } else { 'with autonomous tuning off (t4AutonomousTuning is false)' }), (Format-DemoT4HourlyText -HourlyUsd (Get-DemoT4HourlyPrice -Config $effective) -Location $location)
                Write-DemoLog -Level Warning -Message $t4Note
            }
            elseif ($state -eq 'Succeeded' -and $t4On -and -not $t4Deployed -and $t4Refused.Count -gt 0) {
                $t4Note = 'T4 isn''t deployed: Azure refused its 4-vCore sizes here, and the 2-vCore fallback wasn''t created (DEPLOY.T4.SKU says why).'
            }
            # T4 created over a cost ceiling, or without a price, by a run that skipped preflight (#26): the status page's
            # Infrastructure step says it with its fix, as DONE does (Get-DemoT4CreateCostNote).
            if ($state -eq 'Succeeded' -and $t4Deployed -and $null -ne $createResult -and [string]$createResult.evidence['skuName'] -ceq $t4SkuName) {
                $t4Note = (@($t4Note, ('{0} {1}' -f $createResult.message, $createResult.remediation)) | Where-Object { $_ }) -join ' '
            }
            # T5 created by this run's template: an earlier run's record that left it out no longer holds (review, 2026-11-19).
            if ($state -eq 'Succeeded' -and (Test-DemoT5Enabled -Config $effective) -and [string]$tags[$t5RefusedTagName]) {
                & $recordT5 ''
            }
            $results.Add((New-DemoResult -CheckId 'DEPLOY.TEMPLATE' -Area 'infra' -Target 'subscription' -Status $status -Message ('Deployment {0}: {1} in {2}.' -f $deploymentName, $state, $duration) -Evidence ([ordered]@{ provisioningState = $state; duration = $duration; newVms = $missing; t3UseFreeLimit = $useFreeLimit; bundle = $BootstrapBundleSha256; runner = $WorkloadRunnerSha256; t2Disk = $(if ($hostSnapshotId) { 'golden: ' + ($hostSnapshotId -replace '^.*/', '') } elseif ($attachHostDisk) { 'attached' } else { 'image' }); t4Enabled = $t4Deployed; t4SkuName = (Get-DemoT4SkuName -Config $effective); t4Fallback = $(if ($t4Deployed -and $t4Refused.Count -gt 0) { $t4SkuName } elseif ($t4Refused.Count -gt 0) { [string]$tags[$t4TagName] } else { '' }); t4Scaled = $(if ($t4Deployed -and $t4Scaling) { $t4ServerSku } else { '' }); t4AutonomousTuning = $($t4Deployed -and (Get-DemoT4Tuning -Config $effective).Enabled) }) -DocUrl $docUrl))
            return [pscustomobject]@{ Succeeded = ($state -eq 'Succeeded'); Results = $results.ToArray(); Outputs = (ConvertTo-DemoDeploymentOutput -Deployment $parsed); Changes = @(); T3UseFreeLimit = $useFreeLimit; T4Enabled = $t4Deployed; T4SkuName = (Get-DemoT4SkuName -Config $effective); T4Note = $t4Note; T5Enabled = (Test-DemoT5Enabled -Config $effective); T5LeftOut = $t5LeftOut }
        }

        if ($Action -eq 'Create') {
            # The template creates the resource group before anything else, so a later record goes into its tags too.
            $groupSeen = $true
        }
        # T4's server depends only on the network (infra/modules/demo.bicep), so an attempt that failed for another resource
        # (the T3 free offer, a budget) can still have created it, as it can the VMs. While the fallback is choosing, T4 is
        # read again after every failed attempt that sent it, and a server that exists is treated as existing from then on:
        # it keeps its own size and the record that goes with it, isn't priced again (it exists and bills), is never recorded
        # as left out (None) or refused (Refused), and is never moved to another size, which would resize it (review of
        # 64c28b2). A server that can't be read is taken as missing, as before.
        # A server Azure refused isn't one of those (live, 2026-11-09): Azure keeps it as a shell for a few minutes, first
        # without a deployed server's state, then Dropping, so the server's own refusal wins over its state. A server that
        # Azure is deleting, or one in another state than a deployed server's whose T4 deployment failed with SkuNotAvailable
        # for the size this attempt sent (Get-DemoT4CreateFailure, read from the deployment's own operations), doesn't
        # count as T4: the fallback goes on, and the next attempt waits until the shell is gone (above).
        $t4Failure = $null
        $t4FailureRead = $false
        if ($ladder -and (Test-DemoT4Enabled -Config $effective)) {
            $t4Now = $null
            try {
                $t4Now = Get-DemoT4State -Config $effective -DeploymentId ([string]$tags['deploymentId'])
            }
            catch {
                Write-DemoLog -Level Warning -Message ('T4''s server couldn''t be read after the failed attempt, so the fallback goes on as if it doesn''t exist: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
            }
            $nowState = [string](Get-DemoMemberValue -InputObject $t4Now -Name 'State')
            $nowExists = [bool](Get-DemoMemberValue -InputObject $t4Now -Name 'Exists')
            $nowRemoving = [bool](Get-DemoMemberValue -InputObject $t4Now -Name 'Removing')
            $nowShell = $nowRemoving
            if (-not $nowRemoving -and ($nowExists -or [bool](Get-DemoMemberValue -InputObject $t4Now -Name 'Present')) -and $nowState -notin $script:T4DeployedStates) {
                $t4Failure = Get-DemoT4CreateFailure -Config $effective
                $t4FailureRead = $true
                $nowShell = $null -ne $t4Failure -and [string]$t4Failure.Sku -ceq (Get-DemoT4SkuName -Config $effective)
            }
            if ($nowShell) {
                $t4RemovalPending = $true
                Write-DemoLog -Level Warning -Message ('The server Azure began for T4''s {0} after this failed attempt is a shell that Azure removes ({1}), not T4, so the fallback goes on once it''s gone.' -f (Get-DemoT4SkuName -Config $effective), $(if ($nowState) { $nowState } else { 'Unknown' }))
            }
            elseif ($nowExists) {
                $t4Exists = $true
                $ladder = $false
                $t4ServerSku = Get-DemoT4ServerSku -Server (Get-DemoMemberValue -InputObject $t4Now -Name 'Server')
                if ($t4ServerSku) {
                    $effective = & $keepServer $effective $t4ServerSku
                }
                Write-DemoLog -Level Warning -Message ('T4''s server exists after this failed attempt (it depends only on the network, so another resource''s failure doesn''t stop it): it''s kept at {0}, and the fallback stops here, so it isn''t priced again, left out, or moved to another size.' -f $(if ($t4ServerSku) { $t4ServerSku } else { 'its own size' }))
            }
            elseif ($null -ne $t4Now -and [string](Get-DemoMemberValue -InputObject $t4Now -Name 'State') -ne 'NotFound') {
                Write-DemoLog -Level Warning -Message ('T4''s server couldn''t be read after the failed attempt, so the fallback goes on as if it doesn''t exist: {0}' -f (Protect-DemoText -Text ([string](Get-DemoMemberValue -InputObject $t4Now -Name 'Error'))))
            }
        }
        # T5's free tier refused (ADR 0027): the subscription's offer doesn't include it ("Free tier is not supported for
        # Internal subscriptions", live 2026-11-18), another account took it after Resolve-DemoT5FreeTier read the
        # subscription, or Resource Graph didn't list that account. Learn lists no error code, so the match needs an error that
        # names the free tier (Test-DemoT5FreeTierRefusal); the template is deployed again once, without it, and the warning
        # replaces the Pass that Resolve-DemoT5FreeTier gave. Before T3's free offer (review, 2026-11-19): Cosmos DB's refusal
        # must never read as T3's, which would move T3 off its free offer.
        if (-not $t5FreeTried -and $t5FreeTier -and (Test-DemoT5FreeTierRefusal -Text ([string]$run.StdErr))) {
            $t5FreeTried = $true
            $t5FreeTier = $false
            if ($null -ne $t5FreeResult) {
                [void]$results.Remove($t5FreeResult)
                $t5FreeResult = $null
            }
            $reason = Get-DemoT5FreeTierRefusalReason -Text ([string]$run.StdErr)
            $results.Add((New-DemoResult -CheckId 'DEPLOY.T5.FREETIER' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('Azure refused T5''s free tier ({0}), so the template was deployed again without it: T5''s throughput is billed every hour (estimate-cost.ps1 prices it).' -f $reason) -Evidence ([ordered]@{ useFreeTier = $false; refused = $true; reason = $reason }) -Remediation 'Nothing to do. Azure sets the free tier only when an account is created, so T5 keeps list price.' -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['freeTier'])))
            Write-DemoLog -Level Warning -Message ('Azure refused T5''s free tier ({0}); deploying again without it.' -f $reason)
            continue
        }
        $verdict = Resolve-DemoT3FreeOfferError -ErrorText ([string]$run.StdErr)
        if (-not $freeOfferTried -and $useFreeLimit -and $verdict.IsFreeOfferError) {
            Write-DemoLog -Level Warning -Message 'Azure rejected the T3 free offer; deploying again with regular General Purpose serverless.'
            $results.Add($verdict.Result)
            $useFreeLimit = $false
            $freeOfferTried = $true
            # The 2-vCore fallback's cost check counted the free offer's allowance, so it runs again without it before
            # the next attempt, and its new result replaces the old one (review of 20e855c); unless the rejected attempt had
            # already created the server, which then exists and bills, so it isn't priced again (review of 64c28b2).
            if ($ladder -and $gpChecked -and (Test-DemoT4Enabled -Config $effective) -and (Get-DemoT4SkuName -Config $effective) -ceq 'Standard_D2ds_v5') {
                $gpChecked = $false
                if ($null -ne $gpResult) {
                    [void]$results.Remove($gpResult)
                    $gpResult = $null
                }
            }
            elseif ($t4Exists -and $null -ne $gpResult) {
                $gpResult.message += ' Azure then rejected the T3 free offer, whose allowance this check counted, but that attempt had already created T4''s server, so it isn''t priced again: it exists and bills.'
                $gpResult.evidence['freeOfferCounted'] = $true
            }
            # The same for a size t4SkuName sets (2026-11-09): the current size's cost check runs again before the next
            # attempt, and its new result replaces the old one.
            if ($ladder -and $t4Pinned -and $t4Costs.Count -gt 0) {
                $t4Costs.Clear()
                if ($null -ne $stepResult) {
                    [void]$results.Remove($stepResult)
                    $stepResult = $null
                }
            }
            # And for T4's creation priced for a run without preflight (#26).
            if ($ladder -and $createChecked) {
                $createChecked = $false
                if ($createSku) {
                    [void]$t4Costs.Remove($createSku)
                    $createSku = ''
                }
                if ($null -ne $createResult) {
                    [void]$results.Remove($createResult)
                    $createResult = $null
                }
            }
            continue
        }
        if (-not $t4FailureRead -and (Test-DemoT4Enabled -Config $effective) -and ($Action -eq 'Create') -and (-not $t4Exists -or $t4Scaling)) {
            $t4Failure = Get-DemoT4CreateFailure -Config $effective
        }
        $current = Get-DemoT4SkuName -Config $effective
        # Azure's refusal over the subscription's vCore quota (F37, 2026-11-22) moves the fallback on as SkuNotAvailable
        # does, but never to the same size in another zone: a quota is the subscription's in the region, not a zone's.
        $t4QuotaRefusal = $null -ne (Get-DemoMemberValue -InputObject $t4Failure -Name 'Quota')
        # A scale to the default that Azure refused with SkuNotAvailable (2026-11-04), or over the quota: T4 keeps its size,
        # which the group records, so later runs keep it too, and this run deploys again without the scale.
        if ($t4Scaling -and $null -ne $t4Failure -and [string]$t4Failure.Sku -ceq $current) {
            $t4Scaling = $false
            $effective = Copy-DemoT4Config -Config $effective -Source server -SkuName $t4ServerSku
            & $record $t4ServerSku -KeptFrom ([pscustomobject]@{ Sku = $current; Zone = [string]$t4Failure.Zone; TimeUtc = [string]$t4Failure.TimeUtc; Quota = (Get-DemoMemberValue -InputObject $t4Failure -Name 'Quota') })
            $results.Add((New-DemoT4SizeResult -CheckPrefix DEPLOY -ServerSku $t4ServerSku -SkuName $current -Outcome Refused -Failure $t4Failure))
            Write-DemoLog -Level Warning -Message ('Azure refused to scale T4 to {0}; deploying again with T4 at {1}.' -f $current, $t4ServerSku)
            continue
        }
        # The fallback (ADR 0019, since T4's 4-vCore default, 2026-11-04): only Azure's SkuNotAvailable for the size this
        # attempt sent, or its refusal over the subscription's vCore quota (F37), moves it on, and only while T4's server
        # doesn't exist (read above): the asked size once more in another zone the region lists for it (not after a quota
        # refusal), then, without t4SkuName, Standard_D4ads_v5, then Standard_D2ds_v5 (after its cost check, at the top of
        # the next attempt), and Standard_D2ds_v5 to no T4; for a size t4SkuName sets (2026-11-09), the next size Azure
        # accepts, cheapest first (Get-DemoT4NextSku), each after its cost check, and the last one to no T4. Another quota,
        # a policy denial, or a transient error fails the template as before. What it chose is recorded for later runs, with
        # what Azure refused ("quota" among a size's zones for a quota refusal).
        if ($ladder -and $null -ne $t4Failure -and [string]$t4Failure.Sku -ceq $current -and $current -notin $t4Refused) {
            if (-not $t4Refusals.Contains($current)) {
                $t4Refusals[$current] = [System.Collections.Generic.List[string]]::new()
            }
            $t4Refusals[$current].Add($(if ([string]$t4Failure.Zone) { [string]$t4Failure.Zone } else { 'any' }))
            if ($t4QuotaRefusal -and -not $t4Refusals[$current].Contains('quota')) {
                $t4Refusals[$current].Add('quota')
            }
            $t4RefusalUtc = [string]$t4Failure.TimeUtc
            $lastRefusal = $t4Failure
            $retryZone = ''
            if ($current -ceq $t4Asked -and -not $zoneTried -and -not $t4QuotaRefusal) {
                $zoneTried = $true
                $retryZone = [string](@(Get-DemoT4SkuZone -Config $effective -SkuName $current) | Where-Object { $_ -ne [string]$t4Failure.Zone } | Select-Object -First 1)
            }
            if ($retryZone) {
                $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName $current -Zone $retryZone
                $results.Add((New-DemoT4FallbackResult -Refused $t4Failure -Next 'Zone' -Zone $retryZone -Pinned $t4Pinned))
                Write-DemoLog -Level Warning -Message ('Azure refused T4''s {0}; deploying again in zone {1}, which the region lists for it.' -f $current, $retryZone)
                continue
            }
            $t4Refused.Add($current)
            # The creation's check was for a size Azure refused (#26): its Warning goes, and the next attempt's size is priced
            # instead, unless a fallback step's own check prices it (Standard_D4ads_v5 has none).
            if ($createSku -and $createSku -ceq $current) {
                $createChecked = $false
                [void]$t4Costs.Remove($createSku)
                $createSku = ''
                if ($null -ne $createResult) {
                    [void]$results.Remove($createResult)
                    $createResult = $null
                }
            }
            if ($t4Pinned) {
                $next = Get-DemoT4NextSku -Config $effective -Current $current
                if ($next) {
                    # Its cost check and its result come right before the next attempt (above).
                    $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName $next -Zone (Get-DemoT4AvailabilityZone -Config $Config)
                    Write-DemoLog -Level Warning -Message ('Azure refused T4''s {0}; pricing {1}, the next size of the fallback for {2}, before deploying again.' -f $current, $next, $t4Pinned)
                }
                else {
                    # Every size refused: the rest is deployed without T4, and the run ends NOT DONE (DEPLOY.T4.SKU, a Fail with
                    # the fix); nothing is recorded, so every run tries the sizes again.
                    $effective = Copy-DemoT4Config -Config $effective -Source fallback -Off
                    & $record ''
                    $results.Add((New-DemoT4FallbackResult -Refused $t4Failure -Next 'Refused' -Pinned $t4Pinned -Tried @(& $refusalList) -Location ([string]$Config['location'])))
                    Write-DemoLog -Level Warning -Message ('Azure refused every size T4''s fallback tries for {0}; deploying the rest again without T4, and the run ends NOT DONE.' -f $t4Pinned)
                }
                continue
            }
            switch ($current) {
                'Standard_D4ds_v5' {
                    $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName 'Standard_D4ads_v5' -Zone (Get-DemoT4AvailabilityZone -Config $Config)
                    & $record 'Standard_D4ads_v5'
                    $results.Add((New-DemoT4FallbackResult -Refused $t4Failure -Next 'Standard_D4ads_v5'))
                    Write-DemoLog -Level Warning -Message 'Azure refused T4''s Standard_D4ds_v5; deploying again with Standard_D4ads_v5, General Purpose with 4 vCores too.'
                }
                'Standard_D4ads_v5' {
                    $effective = Copy-DemoT4Config -Config $effective -Source fallback -SkuName 'Standard_D2ds_v5'
                    $gpRefusal = $t4Failure
                    Write-DemoLog -Level Warning -Message 'Azure refused T4''s Standard_D4ads_v5 too; pricing the 2-vCore fallback, Standard_D2ds_v5, before deploying again.'
                }
                default {
                    # Standard_D2ds_v5, the last size the fallback tries. The rest of the environment is deployed without
                    # T4, and the run ends NOT DONE (DEPLOY.T4.SKU, a Fail with the fix); nothing is recorded, so every run
                    # tries the sizes again (2026-11-09).
                    $effective = Copy-DemoT4Config -Config $effective -Source fallback -Off
                    & $record ''
                    $results.Add((New-DemoT4FallbackResult -Refused $t4Failure -Next 'Refused' -Tried @(& $refusalList) -Location ([string]$Config['location'])))
                    Write-DemoLog -Level Warning -Message 'Azure refused T4''s 2-vCore fallback, Standard_D2ds_v5, too; deploying the rest again without T4, and the run ends NOT DONE.'
                }
            }
            continue
        }
        # Phase 28 live finding (2026-11-02): a deployment that failed while it ran names its cause in its operations, read
        # only now, after the free offer's and T4's own handling above, which reads the error as before.
        $cause = if ($Action -eq 'Create') { Get-DemoDeploymentFailure -Config $Config -DeploymentName $deploymentName -ErrorText ([string]$run.StdErr) } else { $null }
        # A public T5 that Azure Policy denied (RequestDisallowedByPolicy), and nothing else, under a policy preflight didn't
        # find, one assigned to the resource group, say: deployed again once behind its private endpoint, which works under
        # a policy that denies public network access (the review of fae05b4, 2026-11-22), before T5 is left out (below). An
        # existing public account moves to its endpoint too, as it does under a policy the inventory reads
        # (Resolve-DemoT5NetworkAccess).
        if ($Action -eq 'Create' -and -not $t5PrivateAccess -and -not $t5PrivateTried -and (Test-DemoT5Enabled -Config $effective)) {
            $t5Denied = Get-DemoT5OnlyFailure -Config $effective -Cause $cause -ErrorText ([string]$run.StdErr)
            if ($t5Denied.T5Only -and [string]$t5Denied.Text -match '(?i)\bRequestDisallowedByPolicy\b') {
                $t5PrivateTried = $true
                $t5PrivateAccess = $true
                $t5EndpointCost = $true
                $t5NetworkResult = & $t5ToPrivate 'Denied' ([string]$t5Denied.Text) $t5State $t5NetworkResult
                Write-DemoLog -Level Warning -Message ('Azure Policy denied T5 with public network access ({0}); deploying again with its private endpoint, which works under it.' -f [string]$t5Denied.Text)
                continue
            }
        }
        # T5's creation failed, and nothing else did (review, 2026-11-19): a region that refuses new Azure Cosmos DB accounts,
        # or a policy that denies them that preflight couldn't evaluate. The template is deployed again once without T5, so
        # the rest of the run finishes and can end DONE; DEPLOY.T5 says why, with the fix (t5Enabled false), and the group
        # records it (DbHubT5Refused), so a resume leaves T5 out instead of starting from preflight. A run that deploys the
        # template tries T5 again. An account that existed before this run is never left out.
        if ($Action -eq 'Create' -and $t5Creating -and -not $t5OffTried -and (Test-DemoT5Enabled -Config $effective)) {
            $t5Only = Get-DemoT5OnlyFailure -Config $effective -Cause $cause -ErrorText ([string]$run.StdErr)
            if ($t5Only.T5Only) {
                $t5OffTried = $true
                $t5Off = New-DemoT5LeftOutResult -Cause ([string]$t5Only.Text)
                $t5LeftOut = [string]$t5Only.Text
                $effective = Copy-DemoT5OffConfig -Config $effective -Reason $t5LeftOut
                $t5FreeTier = $false
                if ($null -ne $t5FreeResult) {
                    [void]$results.Remove($t5FreeResult)
                    $t5FreeResult = $null
                }
                # Nor does T5's network: DEPLOY.T5 says T5 is left out.
                if ($null -ne $t5NetworkResult) {
                    [void]$results.Remove($t5NetworkResult)
                    $t5NetworkResult = $null
                }
                $results.Add($t5Off)
                & $recordT5 ([DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture))
                Write-DemoLog -Level Warning -Message ('{0} Deploying the rest again without T5.' -f $t5Off.message)
                continue
            }
        }
        # A what-if that failed only because T4 is stopped (2026-11-30, deploy.ps1 -WhatIf on a stopped demo) is a Warning: a
        # real run starts T4 before its template (Get-DemoT4StoppedWhatIfResult). Anything else stays DEPLOY.TEMPLATE's Fail.
        if ($Action -eq 'WhatIf') {
            $t4Stopped = Get-DemoT4StoppedWhatIfResult -Config $effective -CheckId 'DEPLOY.TEMPLATE.WHATIF' -Area 'infra' -ErrorText ([string]$run.StdErr) -DeploymentId $(if ([string]$tags['deploymentId'] -match '^[a-z0-9]{6}$') { [string]$tags['deploymentId'] } else { '' })
            if ($null -ne $t4Stopped) {
                $results.Add($t4Stopped)
                return [pscustomobject]@{ Succeeded = $false; Results = $results.ToArray(); Outputs = @{}; Changes = @(); T3UseFreeLimit = $useFreeLimit }
            }
        }
        $failure = New-DemoTemplateFailureResult -Config $Config -Verb $verb -DeploymentName $deploymentName -ErrorText ([string]$run.StdErr) -Cause $cause -DocUrl $docUrl
        # T5's resources alone failed, with an account that existed before this run, which is never left out (review,
        # 2026-11-19): the fix says how to deploy without T5.
        if ($Action -eq 'Create' -and (Test-DemoT5Enabled -Config $effective) -and (Get-DemoT5OnlyFailure -Config $effective -Cause $cause -ErrorText ([string]$run.StdErr)).T5Only) {
            $failure.remediation = '{0} Every failed operation is T5''s (Azure Cosmos DB): to deploy the rest without T5, set "t5Enabled": false in config/demo.config.json.' -f $failure.remediation
        }
        $results.Add($failure)
        if ($null -ne $t4Failure -and [string]$t4Failure.Sku -ceq $current) {
            # A size Azure refused for T4 that the configuration sets gets its own Fail, with the documented fallback (Phase 24, ADR 0019).
            $results.Add((New-DemoT4SkuFailureResult -CheckId 'DEPLOY.T4.SKU' -Failure $t4Failure -Location ([string]$Config['location'])))
        }
        return [pscustomobject]@{ Succeeded = $false; Results = $results.ToArray(); Outputs = @{}; Changes = @(); T3UseFreeLimit = $useFreeLimit; T4Enabled = (Test-DemoT4Enabled -Config $effective); T4SkuName = (Get-DemoT4SkuName -Config $effective); T4Note = $t4Note; T5Enabled = (Test-DemoT5Enabled -Config $effective); T5LeftOut = $t5LeftOut }
    }
    # Every attempt above returns or moves on to a next one; this is reached only if they all moved on.
    $results.Add((New-DemoResult -CheckId 'DEPLOY.TEMPLATE' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message 'The template deployment didn''t succeed within its attempts (the T3 free offer''s and T4''s fallbacks included).' -Remediation 'Run deploy.ps1 -Resume; the results above say what each attempt changed.' -DocUrl $docUrl))
    return [pscustomobject]@{ Succeeded = $false; Results = $results.ToArray(); Outputs = @{}; Changes = @(); T3UseFreeLimit = $useFreeLimit; T4Enabled = (Test-DemoT4Enabled -Config $effective); T4SkuName = (Get-DemoT4SkuName -Config $effective); T4Note = $t4Note; T5Enabled = (Test-DemoT5Enabled -Config $effective); T5LeftOut = $t5LeftOut }
}
