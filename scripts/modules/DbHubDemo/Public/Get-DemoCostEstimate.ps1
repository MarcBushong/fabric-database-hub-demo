function Get-DemoCostEstimate {
    <#
    .SYNOPSIS
    Estimates the demo's cost for one profile from live Azure retail prices (ADR 0016).

    .DESCRIPTION
    Prices come from the public Azure Retail Prices API at run time; nothing is hard-coded. SQL Server
    license meters (Virtual Machines Licenses) and Arc SQL meters (Azure Arc Enabled Databases) are
    published in the Global region. The Arc billable core count is the t2ArcBillableCores setting, or
    the larger of the guest vCPU count and the documented minimum of four cores per OSE
    (arc.billing.minimumCoresPerOse in config/versions.json).

    Microsoft Defender for Cloud is included when -DefenderPlans is given (Get-DemoDefenderPlan reads
    the plans). Only plans on the Standard tier count, on the billing basis Microsoft documents:
    - Defender for Servers (VirtualMachines, P1 or P2): T1 and the T2 host while they're running (Azure
      VMs aren't billed when deallocated), and the Arc machine arcsql01 while it's Connected, which is
      while the T2 host runs.
    - Defender for SQL servers on machines (SqlServerVirtualMachines): the T1 and Arc SQL instances while
      they run. Billing for a disconnected Arc SQL instance isn't documented, so the worst case (billed
      all month) is reported but left out of the totals.
    - Defender for Azure SQL (SqlServers): the T3 server, all month.
    - Defender for open-source relational databases (OpenSourceRelationalDatabases): the T4 server, per month,
      stopped or not (Phase 24, ADR 0019), and T4's read replica for the hours it exists (ADR 0025).
    - Defender CSPM (CloudPosture): T1 and the T2 host while they aren't deallocated, the T4 server all month, T4's read
      replica while it exists, and the T3 server all month. Arc machines aren't billable resources, and neither is an
      Azure Cosmos DB account (https://learn.microsoft.com/azure/defender-for-cloud/concept-cloud-security-posture-management).
    - Defender for Azure Cosmos DB (CosmosDbs): T5's provisioned throughput, per 100 RU/s an hour, for the hours T5's
      container exists: a session's running hours since 2026-11-19, or all month with -T5ContainerLifecycle AlwaysOn
      (ADR 0027). The database has no throughput of its own, so without the container nothing is provisioned.
    - Defender for Storage: the deployment creates no storage accounts, so it adds nothing.
    Subscription-wide plans, such as Defender for Resource Manager, aren't attributed to the demo.
    Without -DefenderPlans the estimate excludes Defender and reports a Warning.

    T4's read replica (2026-11-13, ADR 0025) exists only during a session: start-demo.ps1 creates it and
    stop-demo.ps1 deletes it. So its compute (at T4's size), its storage (prorated by the hour), and its Defender
    plans are running costs, and no 7-day restart applies to it. A Burstable T4 has no replica.

    T5's container (2026-11-19, ADR 0027) exists only during a session by default (-T5ContainerLifecycle Session): an
    Azure Cosmos DB account has no stop, so start-demo.ps1 and Run all create the container and the stop paths delete it.
    So its throughput, its storage (prorated by the hour), and Defender for Azure Cosmos DB are running costs; the
    account's private endpoint and private DNS zone stay, and bill all month.

    Bastion (2026-11-19): a default deployment and a default session have none. Only start-demo.ps1 -Interactive creates
    it, for interactive access such as T2's missing-index fix, and it goes after bastionMaxHours. So -BastionHours defaults
    to bastionHoursPerSession in config/profiles.json, 0 (it was 1); start-demo.ps1 -Interactive counts it for up to
    bastionMaxHours, and estimate-cost.ps1 -BastionHours prices such a session.

    Returns hourly running cost, one demo-day session, idle monthly cost, and a light-use month, plus
    validation results that compare them with the configured ceilings. PREFLIGHT.COST.MONTHLY says the month's worst case,
    the total it compares with monthlyCeilingUsd (the light-use month plus T4's automatic restart), the ceiling, the
    margin, and what it assumed: T4's restart hours and T5's container lifecycle (2026-11-19). The monthly ceiling is hard: a
    light-use month above monthlyCeilingUsd is Fail, or a Warning when only a T4 size the person didn't choose puts it
    over (2026-11-09; -SkipCeilingReference says when). A session above sessionCeilingUsd is a Warning. A
    missing price is reported as a Warning and left out of the totals, never guessed. Data disk tiers
    follow the template through Resolve-DemoDataDiskTier (ADR 0016): an explicit dataDiskSku wins;
    otherwise a zone selects Premium SSD v2 (capacity per GiB-hour; the baseline IOPS and throughput are
    free), and no zone selects the profile's regional tier. Tier None, the lowest-cost default, adds no
    data disk.

    .PARAMETER NetworkMode
    The effective network mode from Resolve-DemoNetworkMode. Without it, a public or private value in
    the configuration is used, and auto is assumed to resolve to private, the more expensive mode.

    .PARAMETER DefenderPlans
    Defender for Cloud plans with name, pricingTier, and subPlan, as 'az security pricing list' returns
    them (Get-DemoDefenderPlan). An empty list means no plan is on Standard.

    .PARAMETER T3UseFreeLimit
    Whether T3 uses the Azure SQL Database free offer, from Get-DemoT3FreeOfferStatus. With it, the
    light-use month subtracts the offer's monthly allowance (100,000 vCore-seconds) and the first 32 GB of
    data storage; the session stays at list price, an upper bound. Without it, T3 is priced as regular
    serverless, and when t3FreeOffer is auto the monthly message says the offer wasn't checked.

    .PARAMETER GoldenSnapshots
    The T2 golden snapshots in rg-<prefix>-golden (Get-DemoT2GoldenSnapshot; ADR 0018). Each is an idle
    monthly cost: the snapshot price per GB-month for its storage type (incremental snapshots are stored as
    Standard HDD, LRS or ZRS) on the provisioned size, an upper bound: Azure bills an incremental snapshot's
    used size, which only the usage report shows (the used size is in the component's name).

    .PARAMETER PriceCache
    A hashtable that several estimates in one run share, so each Retail Prices query runs once: preflight prices the
    demo, and then T4's 2-vCore fallback, with the same prices (ADR 0019). Without it, each estimate
    reads its own prices.

    .PARAMETER ActivityProfile
    The activity profile the run uses (start-demo.ps1 -ActivityProfile); empty uses the configuration's, or the default,
    business-day (Get-DemoActivityProfile). business-day's T3 incidents (resource-governance and log-rate-pressure, 10 of
    every 60 minutes in scenarios/activity-profiles.json) drive T3 to its maximum vCores, so its running hour is priced at
    the maximum for those minutes and at t3ActiveShareOfMaxVcores for the rest. Serverless bills each second the larger
    of the CPU and the memory used (3 GB a vCore), never above the maximum vCores
    (https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-overview), so the shipped share, 1.0, already
    covers them: the increment is then 0, and the messages say so (2026-11-03, ADR 0016). The VMs and a provisioned T4
    bill the same whatever the load.

    .PARAMETER T4RestartCoverage
    Whether a safety stop caps T4's 7-day automatic restart (Get-DemoT4RestartCoverage; 2026-11-04, ADR 0016): the nightly
    safety stop, part of every deployment (ADR 0024), or the on-demand control's daily T4 safety stop. When it Counts, each
    restart counts as about a day, until the next safety stop: at most 4 a month, 96 hours (Get-DemoT4RestartWorstCase).
    Otherwise, or without it, the worst case counts T4 running for the rest of the month. PREFLIGHT.COST.MONTHLY says which
    one applies and why.

    .PARAMETER T5FreeTier
    Whether T5's Azure Cosmos DB account has, or gets, the subscription's free tier (Get-DemoT5FreeTierStatus; 2026-11-18,
    ADR 0027): true prices its throughput and storage with the Free Tier meters (the first 1000 RU/s and 25 GB of an account
    are free, so its 400 RU/s cost nothing); false, or $null when it wasn't checked, at list price, an upper bound, and
    PREFLIGHT.COST.MONTHLY says which. -T5ContainerLifecycle says whether they bill all month or only while the demo
    runs.

    .PARAMETER T5PrivateEndpoint
    Whether T5 has, or gets, a private endpoint and its private DNS zone, which bill all month (Get-DemoT5PrivateEndpointStatus;
    2026-11-21, ADR 0027): true prices them; false leaves them out (public mode with no policy that needs them, where T1's
    subnet reaches T5 through its service endpoint, as T3); $null, when it wasn't told, prices them, an upper bound, since a
    new account gets them unless preflight finds no policy that needs them. In private mode they're always priced.

    .PARAMETER T5ContainerLifecycle
    When T5's container, the only part of the account with provisioned throughput, exists (2026-11-19, ADR 0027): Session,
    the default, once the session control's role can create it (the resource group's DbHubT5Container tag), so it exists
    only during a session, and its throughput, its storage (prorated by the hour), and Defender for Azure Cosmos DB, when
    its plan (CosmosDbs) is on Standard, are running costs; AlwaysOn while that role can't create it, or in an environment
    deployed before then (until ./scripts/deploy.ps1 runs as an Owner, or an Owner runs ./scripts/grant-safety-stop.ps1), so
    the container stays between sessions and they bill all month, as before. T5's private endpoint and private DNS zone, when
    it has them (-T5PrivateEndpoint), bill all month either way. PREFLIGHT.COST.MONTHLY gives the difference between the two
    (T5AlwaysOnExtraMonthly).

    .PARAMETER T5ManualDeleteOnly
    With -T5ContainerLifecycle AlwaysOn (2026-11-19, the re-review of 0590bbe; the coordinator's decision, which the owner
    can reverse): the container is priced all month only because nothing automatic deletes it after a session (the session
    control holds no role, and no nightly safety stop can; Get-DemoT5CostLifecycle -Detail's ManualDeleteOnly), while
    ./scripts/stop-demo.ps1 still does. Then, as for a T4 size the person didn't choose, the hard ceiling is a Warning, not
    a Fail, when only that puts the month over monthlyCeilingUsd: the month with the container for the running hours only
    fits. The Warning names the three fixes (an Owner's ./scripts/grant-safety-stop.ps1, a higher monthlyCeilingUsd, or
    t5Enabled false), and the configured ceiling and its budget stay as they are. A month over the ceiling for any other
    reason is still a Fail.

    .PARAMETER SkipCeilingReference
    Internal (2026-11-09): skips the reference size's estimate behind PREFLIGHT.COST.MONTHLY's Warning instead of a Fail
    when only a T4 size the person didn't choose puts the month over monthlyCeilingUsd: monthlyCeilingUsd at exactly 250,
    which init.ps1 wrote from 2026-10-27 to 2026-11-04 (R727), without t4SkuName, priced at Standard_B1ms; or a size the
    fallback chose instead of the one t4SkuName sets, priced at that size. The estimate passes it to itself.

    .EXAMPLE
    Get-DemoCostEstimate -Config (Get-DemoConfig -Path ./config/demo.config.json)

    .EXAMPLE
    Get-DemoCostEstimate -Config $config -NetworkMode private -DefenderPlans @(Get-DemoDefenderPlan -SubscriptionId $config.subscriptionId)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidateSet('lowest-cost', 'demo-day', 'enhanced-performance')]
        [string] $ProfileName,

        [ValidateRange(-1, 24)]
        [double] $DemoHours = -1,

        [ValidateRange(-1, 744)]
        [double] $LightUseHoursPerMonth = -1,

        [ValidateRange(-1, 24)]
        [double] $BastionHours = -1,

        [ValidatePattern('^[A-Z]{3}$')]
        [string] $CurrencyCode = 'USD',

        [ValidateSet('public', 'private')]
        [string] $NetworkMode,

        [AllowEmptyCollection()]
        [object[]] $DefenderPlans,

        [bool] $T3UseFreeLimit,

        [AllowEmptyCollection()]
        [object[]] $GoldenSnapshots = @(),

        [hashtable] $PriceCache,

        [AllowEmptyString()]
        [ValidatePattern('^((off|baseline|business-day|incident:[a-z0-9][a-z0-9-]{0,47}))?$')]
        [string] $ActivityProfile = '',

        [AllowNull()]
        [object] $T4RestartCoverage = $null,

        [AllowNull()]
        [object] $T5FreeTier = $null,

        [AllowNull()]
        [object] $T5PrivateEndpoint = $null,

        [ValidateSet('Session', 'AlwaysOn')]
        [string] $T5ContainerLifecycle = 'Session',

        [switch] $T5ManualDeleteOnly,

        [switch] $SkipCeilingReference
    )

    $catalog = Get-DemoProfile
    if (-not $ProfileName) {
        $ProfileName = $Config['profile']
    }
    $sizing = $catalog.profiles[$ProfileName]
    $assumptions = $catalog.assumptions
    if ($DemoHours -lt 0) { $DemoHours = $assumptions.demoHoursPerSession }
    if ($LightUseHoursPerMonth -lt 0) { $LightUseHoursPerMonth = $assumptions.lightUseHoursPerMonth }
    if ($BastionHours -lt 0) { $BastionHours = $assumptions.bastionHoursPerSession }
    $hoursPerMonth = $assumptions.hoursPerMonth
    $location = $Config['location']

    $networkModeAssumed = $false
    $effectiveNetworkMode = if ($NetworkMode) {
        $NetworkMode
    }
    elseif ($Config['networkMode'] -in 'public', 'private') {
        [string]$Config['networkMode']
    }
    else {
        $networkModeAssumed = $true
        'private'
    }

    $priceCache = if ($null -ne $PriceCache) { $PriceCache } else { @{} }
    $components = [System.Collections.Generic.List[object]]::new()
    $missing = [System.Collections.Generic.List[string]]::new()

    function Get-CachedPrice([string] $Filter) {
        $key = '{0}|{1}' -f $CurrencyCode, $Filter
        if (-not $priceCache.ContainsKey($key)) {
            $priceCache[$key] = @(Get-DemoRetailPrice -Filter $Filter -CurrencyCode $CurrencyCode)
        }
        return $priceCache[$key]
    }

    function Add-Component([string] $Name, [string] $Basis, [object] $Item, [double] $Quantity, [string] $Unit, [switch] $Defender) {
        if ($null -eq $Item) {
            $missing.Add($Name)
            return
        }
        $components.Add([pscustomobject]@{
                Name      = $Name
                Basis     = $Basis
                Meter     = ('{0} / {1} / {2}' -f $Item.productName, $Item.skuName, $Item.meterName)
                UnitPrice = [double]$Item.retailPrice
                Quantity  = $Quantity
                Unit      = $Unit
                Cost      = [System.Math]::Round([double]$Item.retailPrice * $Quantity, 4)
                Defender  = [bool]$Defender
            })
    }

    function Select-VmPrice([string] $Size, [bool] $Spot, [bool] $HybridBenefit) {
        $items = Get-CachedPrice "serviceName eq 'Virtual Machines' and armRegionName eq '$location' and armSkuName eq '$Size' and priceType eq 'Consumption'"
        $wantWindows = -not $HybridBenefit
        $candidates = @($items | Where-Object { (($_.productName -match 'Windows') -eq $wantWindows) -and $_.unitOfMeasure -eq '1 Hour' })
        if ($Spot) {
            return ($candidates | Where-Object { $_.skuName -match 'Spot' } | Select-Object -First 1)
        }
        return ($candidates | Where-Object { $_.skuName -notmatch 'Spot|Low Priority' } | Select-Object -First 1)
    }

    function Select-DiskPrice([string] $Sku) {
        $product = if ($Sku.StartsWith('P')) { 'Premium SSD Managed Disks' } else { 'Standard SSD Managed Disks' }
        $items = Get-CachedPrice "serviceName eq 'Storage' and armRegionName eq '$location' and skuName eq '$Sku LRS' and priceType eq 'Consumption'"
        return ($items | Where-Object { $_.productName -eq $product -and $_.meterName -eq "$Sku LRS Disk" } | Select-Object -First 1)
    }

    # Some meters (Defender, Private Link, NAT Gateway) are published only under Global; a regional meter
    # wins when both exist. The meter name must match exactly: other Private Link meters cost far more.
    function Select-HourlyPrice([string] $Filter, [string] $Meter) {
        $items = Get-CachedPrice "$Filter and priceType eq 'Consumption' and (armRegionName eq '$location' or armRegionName eq 'Global')"
        $candidates = @($items | Where-Object { $_.meterName -eq $Meter -and $_.unitOfMeasure -match '^1\s*/?\s*Hour$' })
        $regional = $candidates | Where-Object { $_.armRegionName -eq $location } | Select-Object -First 1
        if ($regional) {
            return $regional
        }
        return ($candidates | Where-Object { $_.armRegionName -eq 'Global' } | Select-Object -First 1)
    }

    $hybridWindows = [bool]$Config['hybridBenefit']['windows']
    $hybridSql = [bool]$Config['hybridBenefit']['sql']

    # Running (per hour)
    Add-Component 'T1 compute' 'running' (Select-VmPrice $sizing.t1.size ($Config['t1Priority'] -eq 'Spot') $hybridWindows) 1 'hour'
    if ($hybridSql) {
        $components.Add([pscustomobject]@{ Name = 'T1 SQL Server license'; Basis = 'running'; Meter = 'Azure Hybrid Benefit (AHUB)'; UnitPrice = 0.0; Quantity = 1; Unit = 'hour'; Cost = 0.0; Defender = $false })
    }
    else {
        $bucket = if ($sizing.t1.vcpus -le 4) { '1-4 vCPU VM' } else { '{0} vCPU VM' -f $sizing.t1.vcpus }
        $sqlItems = Get-CachedPrice "serviceName eq 'Virtual Machines Licenses' and productName eq 'SQL Server Standard' and skuName eq '$bucket' and priceType eq 'Consumption'"
        Add-Component 'T1 SQL Server license' 'running' ($sqlItems | Select-Object -First 1) 1 'hour'
    }

    Add-Component 'T2 host compute' 'running' (Select-VmPrice $sizing.t2Host.size ($Config['hostPriority'] -eq 'Spot') $hybridWindows) 1 'hour'
    if ($Config['t2SqlInstallMode'] -ne 'Developer') {
        # Learn's manage-license-billing (Metering section) bills at least four cores per OSE.
        $cores = if ($Config.Contains('t2ArcBillableCores') -and $Config['t2ArcBillableCores']) { [int]$Config['t2ArcBillableCores'] } else { [Math]::Max((Get-DemoArcSetting).MinimumCoresPerOse, [int]$sizing.t2Guest.vcpus) }
        $arcItems = @(Get-CachedPrice "serviceName eq 'Azure Arc Enabled Databases' and productName eq 'Azure Arc-enabled SQL Server - Arc-enabled servers' and skuName eq 'Std edition - PAYG' and priceType eq 'Consumption'")
        $arcItem = ($arcItems | Where-Object { $_.armRegionName -in '', 'Global' } | Select-Object -First 1)
        if (-not $arcItem) {
            $arcItem = ($arcItems | Where-Object { $_.armRegionName -notmatch 'Gov' } | Select-Object -First 1)
        }
        Add-Component 'T2 Arc SQL Standard PAYG' 'running' $arcItem $cores 'core-hour'
    }

    $t3Share = [double]$assumptions.t3ActiveShareOfMaxVcores
    $t3Vcores = [double]$sizing.t3.maxVcores * $t3Share
    # business-day (the default since 2026-11-03): T3's incidents run at its maximum vCores for their minutes of each hour,
    # read from scenarios/activity-profiles.json; the rest of the hour stays at the assumed share. 0 with the shipped share.
    $activity = Get-DemoActivityProfile -Config $Config -Requested $ActivityProfile
    $t3IncidentShare = if ($activity.Name -ceq 'business-day') { Get-DemoT3IncidentShare } else { 0.0 }
    $t3IncrementVcores = [double]$sizing.t3.maxVcores * [System.Math]::Max(0.0, 1.0 - $t3Share) * $t3IncidentShare
    # Azure SQL Database free offer: each database gets 100,000 vCore-seconds of compute and 32 GB of data a
    # month (https://learn.microsoft.com/azure/azure-sql/database/free-offer, checked 2026-10-20). With
    # 'continue using database for additional charges', usage above that bills at serverless rates.
    $t3FreeOfferUnchecked = $false
    $t3UsesFreeOffer = if ($PSBoundParameters.ContainsKey('T3UseFreeLimit')) {
        $T3UseFreeLimit
    }
    else {
        $t3FreeOfferUnchecked = [string]$Config['t3FreeOffer'] -ne 'off'
        $false
    }
    $t3Items = Get-CachedPrice "serviceName eq 'SQL Database' and armRegionName eq '$location' and productName eq 'SQL Database General Purpose - Serverless - Compute Gen5' and skuName eq '1 vCore' and priceType eq 'Consumption'"
    $t3VcoreItem = $t3Items | Where-Object { $_.meterName -eq 'vCore' } | Select-Object -First 1
    # The session stays at list price (an upper bound); the light-use month subtracts the free allowance.
    Add-Component 'T3 compute (serverless)' 'running' $t3VcoreItem $t3Vcores 'vCore-hour'
    if ($t3IncrementVcores -gt 0) {
        Add-Component ('T3 compute, business-day incidents ({0:N0} of every 60 minutes at the maximum vCores)' -f ($t3IncidentShare * 60)) 'running' $t3VcoreItem $t3IncrementVcores 'vCore-hour'
    }

    # Interactive access (per session)
    $bastionItems = Get-CachedPrice "serviceName eq 'Azure Bastion' and armRegionName eq '$location' and skuName eq 'Basic' and priceType eq 'Consumption'"
    Add-Component 'Bastion Basic' 'bastion' ($bastionItems | Where-Object { $_.meterName -eq 'Basic Gateway' } | Select-Object -First 1) 1 'hour'
    $ipItems = Get-CachedPrice "serviceName eq 'Virtual Network' and armRegionName eq '$location' and productName eq 'IP Addresses' and skuName eq 'Standard' and priceType eq 'Consumption'"
    $ipItem = $ipItems | Where-Object { $_.meterName -eq 'Standard IPv4 Static Public IP' } | Select-Object -First 1
    Add-Component 'Bastion public IP' 'bastion' $ipItem 1 'hour'

    # Ask's chat relay (ADR 0028): billed per second only while its replica runs, that is while someone uses the Copilot
    # chat in the Insights app (it scales to zero after a few idle minutes), so a running hour is its upper bound; idle,
    # it costs nothing.
    $askSetting = Get-DemoAskSetting -Config $Config
    if ($askSetting.Enabled) {
        $acaItems = Get-CachedPrice "serviceName eq 'Azure Container Apps' and armRegionName eq '$location' and skuName eq 'Standard' and priceType eq 'Consumption'"
        $askCpu = [double]$askSetting.ContainerApp['cpu']
        $askMemory = [double](([string]$askSetting.ContainerApp['memory']) -replace 'Gi$', '')
        Add-Component 'Ask relay vCPU (only while someone uses the Copilot chat)' 'running' ($acaItems | Where-Object { $_.meterName -eq 'Standard vCPU Active Usage' } | Select-Object -First 1) (3600 * $askCpu) 'vCPU-second'
        Add-Component 'Ask relay memory (only while someone uses the Copilot chat)' 'running' ($acaItems | Where-Object { $_.meterName -eq 'Standard Memory Active Usage' } | Select-Object -First 1) (3600 * $askMemory) 'GiB-second'
    }

    # Always billed (per month). Data disk tiers match the template (Resolve-DemoDataDiskTier, ADR 0016).
    $zone = if ($Config.Contains('zone') -and $Config['zone']) { [string]$Config['zone'] } else { '' }
    $diskOverride = Get-DemoDataDiskOverride -Config $Config
    $diskTiers = $catalog.diskTiers
    $dataTier = {
        param([hashtable] $Vm)
        Resolve-DemoDataDiskTier -VmSizing $Vm -Zone $zone -Override $diskOverride
    }
    foreach ($disk in @(
            @{ Name = 'T1 OS disk'; Tier = $sizing.t1.osDisk }
            @{ Name = 'T1 data disk'; Tier = (& $dataTier $sizing.t1) }
            @{ Name = 'T2 host OS disk'; Tier = $sizing.t2Host.osDisk }
            @{ Name = 'T2 host data disk'; Tier = (& $dataTier $sizing.t2Host) }
        )) {
        if ($disk.Tier -eq 'None') {
            # No separate data disk (the lowest-cost default): the OS disk, priced above, holds the data.
            continue
        }
        if ($disk.Tier -eq 'PremiumV2') {
            $tier = $diskTiers['PremiumV2']
            $v2Items = @(Get-CachedPrice "serviceName eq 'Storage' and armRegionName eq '$location' and productName eq 'Azure Premium SSD v2' and skuName eq 'Premium LRS' and priceType eq 'Consumption'")
            $capacity = $v2Items | Where-Object { $_.meterName -eq 'Premium LRS Provisioned Capacity' } | Select-Object -First 1
            Add-Component ('{0} (Premium SSD v2, {1} GiB)' -f $disk.Name, $tier.sizeGiB) 'idle' $capacity ([double]$tier.sizeGiB * $hoursPerMonth) 'GiB-hour'
            # IOPS and throughput up to the baseline (the meters' first tier) are free; only the excess bills.
            foreach ($performance in @(
                    @{ Meter = 'Premium LRS Provisioned IOPS'; Provisioned = [double]$tier.iops; Label = 'IOPS above baseline' }
                    @{ Meter = 'Premium LRS Provisioned Throughput (MBps)'; Provisioned = [double]$tier.mbps; Label = 'throughput above baseline' }
                )) {
                $paid = $v2Items | Where-Object { $_.meterName -eq $performance.Meter -and [double]$_.tierMinimumUnits -gt 0 } | Select-Object -First 1
                if ($paid -and $performance.Provisioned -gt [double]$paid.tierMinimumUnits) {
                    Add-Component ('{0} {1}' -f $disk.Name, $performance.Label) 'idle' $paid (($performance.Provisioned - [double]$paid.tierMinimumUnits) * $hoursPerMonth) 'unit-hour'
                }
            }
        }
        else {
            Add-Component ('{0} ({1})' -f $disk.Name, $disk.Tier) 'idle' (Select-DiskPrice $disk.Tier) 1 'month'
        }
    }

    $t3StorageItems = Get-CachedPrice "serviceName eq 'SQL Database' and armRegionName eq '$location' and productName eq 'SQL Database Single/Elastic Pool General Purpose - Storage' and skuName eq 'General Purpose' and priceType eq 'Consumption'"
    $t3BillableGB = if ($t3UsesFreeOffer) { [System.Math]::Max(0.0, [double]$sizing.t3.maxSizeGB - 32.0) } else { [double]$sizing.t3.maxSizeGB }
    Add-Component 'T3 storage' 'idle' ($t3StorageItems | Where-Object { $_.meterName -eq 'General Purpose Data Stored' } | Select-Object -First 1) $t3BillableGB 'GB-month'

    # T4 (Phase 24, ADR 0019): the flexible server's compute while the demo runs, and its storage and
    # private DNS zone (virtual network integration in both network modes) all month, stopped or not. Its
    # backups stay within the free allowance (backup storage up to the provisioned size). A stopped server
    # starts on its own after seven days, so the worst case adds the rest of the month's compute.
    $t4On = Test-DemoT4Enabled -Config $Config
    $t4ComputeItem = $null
    $t4WorstCase = $null
    $t4Restart = $null
    $t4WorstCaseWithout = $null
    $t4WorstCaseCapped = $null
    $t4ReplicaOn = $false
    if ($t4On -and $null -ne $sizing.t4) {
        # The size actually deployed: the t4SkuName setting or the default (General Purpose Standard_D4ds_v5 since
        # 2026-11-04), the fallback's D4ads_v5 or D2ds_v5 (General Purpose, priced per vCore-hour), or a Burstable size
        # (one meter per server-hour; ADR 0019).
        $t4SkuName = Get-DemoT4SkuName -Config $Config
        $t4Spec = Get-DemoT4SkuSpec -SkuName $t4SkuName
        $t4ComputeItems = Get-CachedPrice "serviceName eq 'Azure Database for PostgreSQL' and armRegionName eq '$location' and productName eq '$($t4Spec.Product)' and priceType eq 'Consumption'"
        $t4ComputeItem = Select-DemoT4ComputePrice -Item @($t4ComputeItems) -Spec $t4Spec
        $t4ComputeQuantity = if ($t4Spec.PerVCore) { [double]$t4Spec.VCores } else { 1.0 }
        Add-Component ('T4 compute ({0})' -f $t4SkuName) 'running' $t4ComputeItem $t4ComputeQuantity $(if ($t4Spec.PerVCore) { 'vCore-hour' } else { 'hour' })
        $t4StorageItems = Get-CachedPrice "serviceName eq 'Azure Database for PostgreSQL' and armRegionName eq '$location' and productName eq 'Azure Database for PostgreSQL Flex Server Storage' and skuName eq 'Storage' and priceType eq 'Consumption'"
        Add-Component 'T4 storage' 'idle' ($t4StorageItems | Where-Object { $_.meterName -eq 'Storage Data Stored' } | Select-Object -First 1) ([double]$sizing.t4.storageSizeGB) 'GB-month'
        $t4DnsItems = Get-CachedPrice "serviceName eq 'Azure DNS' and skuName eq 'Private' and meterName eq 'Private Zone' and priceType eq 'Consumption'"
        Add-Component 'T4 private DNS zone' 'idle' ($t4DnsItems | Where-Object { $_.armRegionName -notmatch 'Gov' } | Sort-Object -Property tierMinimumUnits, armRegionName | Select-Object -First 1) 1 'zone-month'
        if ($t4ComputeItem) {
            # T4's 7-day automatic restart (2026-11-04, ADR 0016): with a safety stop in place (-T4RestartCoverage: the nightly
            # safety stop, ADR 0024, or the control's), each restart counts as about a day; otherwise the rest of the month.
            $t4Capped = $null -ne $T4RestartCoverage -and [bool](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Counts')
            $t4Restart = Get-DemoT4RestartWorstCase -HoursPerMonth $hoursPerMonth -LightUseHoursPerMonth $LightUseHoursPerMonth -Capped $t4Capped -StoppedDays ([int](Get-DemoPostgresSetting)['autoStartAfterStoppedDays'])
            $t4WorstCase = [System.Math]::Round([double]$t4ComputeItem.retailPrice * $t4ComputeQuantity * $t4Restart.Hours, 2)
            # A safety stop that deploy.ps1 sets up in this run (2026-11-19, the coordinator's option 2): the worst case
            # without it too, which the run reports when its setup doesn't put it in place (DEPLOY.COST.T4RESTART).
            if ($t4Capped -and [bool](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Planned')) {
                $t4Uncapped = Get-DemoT4RestartWorstCase -HoursPerMonth $hoursPerMonth -LightUseHoursPerMonth $LightUseHoursPerMonth -Capped $false -StoppedDays ([int](Get-DemoPostgresSetting)['autoStartAfterStoppedDays'])
                $t4WorstCaseWithout = [System.Math]::Round([double]$t4ComputeItem.retailPrice * $t4ComputeQuantity * $t4Uncapped.Hours, 2)
            }
            # With a safety stop in place, whatever this estimate counts (the re-review of 0590bbe): the month after an Owner's
            # grant-safety-stop.ps1, which T5's ceiling exception names.
            $t4WorstCaseCapped = if ($t4Capped) { $t4WorstCase } else {
                $t4CappedHours = (Get-DemoT4RestartWorstCase -HoursPerMonth $hoursPerMonth -LightUseHoursPerMonth $LightUseHoursPerMonth -Capped $true -StoppedDays ([int](Get-DemoPostgresSetting)['autoStartAfterStoppedDays'])).Hours
                [System.Math]::Round([double]$t4ComputeItem.retailPrice * $t4ComputeQuantity * $t4CappedHours, 2)
            }
        }
        # T4's read replica (2026-11-13, ADR 0025): created for each session and deleted after it, so everything it bills is
        # counted for the session's running hours only: its compute at T4's size, and its storage prorated by the hour (its
        # Defender plans are below). No 7-day restart applies: stop-demo.ps1 deletes it rather than stopping it. A Burstable T4
        # has no replica (Azure doesn't support one there).
        $t4ReplicaOn = $t4Spec.Tier -ne 'Burstable'
        if ($t4ReplicaOn) {
            Add-Component ('T4 read replica compute ({0}; for each session only)' -f $t4SkuName) 'running' $t4ComputeItem $t4ComputeQuantity $(if ($t4Spec.PerVCore) { 'vCore-hour' } else { 'hour' })
            Add-Component 'T4 read replica storage (for each session only)' 'running' ($t4StorageItems | Where-Object { $_.meterName -eq 'Storage Data Stored' } | Select-Object -First 1) ([double]$sizing.t4.storageSizeGB / $hoursPerMonth) 'GB-month'
        }
    }

    # T2 golden snapshots (ADR 0018): incremental snapshots are stored as Standard HDD, LRS or ZRS
    # (https://learn.microsoft.com/azure/virtual-machines/disks-incremental-snapshots).
    # T5, the Azure Cosmos DB account (2026-11-18, ADR 0027): an account has no stop, so its private endpoint and its private
    # DNS zone, when it has them (in private mode, under a policy that needs them, or an account that already has them;
    # 2026-11-21, -T5PrivateEndpoint), bill all month. Its container, the only part with provisioned throughput (the database
    # has none of its own), exists only during a session since 2026-11-19 (Session): start-demo.ps1 and Run all create it,
    # and stop-demo.ps1, the session's end, and the nightly safety stop delete it. So its throughput and its storage
    # (prorated by the hour, as T4's read replica's) bill for the running hours only. Cosmos DB bills provisioned throughput
    # by the hour, and storage by the hourly amount stored (https://learn.microsoft.com/azure/cosmos-db/understand-your-bill).
    # AlwaysOn, while the session control's role can't create the container, keeps it between sessions, so they bill all
    # month, as before. On the free tier (the first 1000 RU/s and 25 GB of one account per subscription,
    # https://learn.microsoft.com/azure/cosmos-db/free-tier), its throughput and storage are priced with the Free Tier
    # meters, which cost nothing. Its periodic backup's two copies are free.
    $t5On = Test-DemoT5Enabled -Config $Config
    $t5Free = if ($null -eq $T5FreeTier) { $null } else { [bool]$T5FreeTier }
    $t5EndpointKnown = $effectiveNetworkMode -eq 'private' -or $null -ne $T5PrivateEndpoint
    $t5Endpoint = $effectiveNetworkMode -eq 'private' -or $null -eq $T5PrivateEndpoint -or [bool]$T5PrivateEndpoint
    $t5Session = $T5ContainerLifecycle -ceq 'Session'
    $t5Units = 0.0
    if ($t5On) {
        $cosmos = Get-DemoCosmosSetting
        $t5Units = [double]$cosmos['throughputRUs'] / 100.0
        $cosmosItems = Get-CachedPrice "serviceName eq 'Azure Cosmos DB' and armRegionName eq '$location' and productName eq 'Azure Cosmos DB' and priceType eq 'Consumption'"
        $t5Sku = if ($t5Free -eq $true) { 'Free Tier' } else { 'RUs' }
        $t5Label = if ($t5Free -eq $true) { 'free tier' } else { 'list price' }
        $t5Throughput = $cosmosItems | Where-Object { $_.skuName -eq $t5Sku -and $_.meterName -eq '100 RU/s' -and $_.unitOfMeasure -match '^1\s*/?\s*Hour$' } | Select-Object -First 1
        $t5Storage = $cosmosItems | Where-Object { $_.skuName -eq $t5Sku -and $_.meterName -eq 'Data Stored' } | Select-Object -First 1
        if ($t5Session) {
            Add-Component ('T5 throughput ({0} RU/s manual, {1}, for each session only)' -f $cosmos['throughputRUs'], $t5Label) 'running' $t5Throughput $t5Units '100 RU/s-hour'
            Add-Component ('T5 storage (about {0} GB, {1}, for each session only)' -f $cosmos['estimatedStorageGB'], $t5Label) 'running' $t5Storage ([double]$cosmos['estimatedStorageGB'] / $hoursPerMonth) 'GB-month'
        }
        else {
            Add-Component ('T5 throughput ({0} RU/s manual, {1})' -f $cosmos['throughputRUs'], $t5Label) 'idle' $t5Throughput ($t5Units * $hoursPerMonth) '100 RU/s-hour'
            Add-Component ('T5 storage (about {0} GB, {1})' -f $cosmos['estimatedStorageGB'], $t5Label) 'idle' $t5Storage ([double]$cosmos['estimatedStorageGB']) 'GB-month'
        }
        if ($t5Endpoint) {
            Add-Component 'T5 private endpoint' 'idle' (Select-HourlyPrice "serviceName eq 'Virtual Network' and productName eq 'Virtual Network Private Link' and skuName eq 'Standard'" 'Standard Private Endpoint') $hoursPerMonth 'hour'
            $t5DnsItems = Get-CachedPrice "serviceName eq 'Azure DNS' and skuName eq 'Private' and meterName eq 'Private Zone' and priceType eq 'Consumption'"
            Add-Component 'T5 private DNS zone' 'idle' ($t5DnsItems | Where-Object { $_.armRegionName -notmatch 'Gov' } | Sort-Object -Property tierMinimumUnits, armRegionName | Select-Object -First 1) 1 'zone-month'
        }
    }
    foreach ($snapshot in @($GoldenSnapshots | Where-Object { $null -ne $_ })) {
        $snapshotSku = [string](Get-DemoMemberValue -InputObject $snapshot -Name 'Sku')
        $redundancy = if ($snapshotSku -match 'ZRS') { 'ZRS' } else { 'LRS' }
        $product = if ([bool](Get-DemoMemberValue -InputObject $snapshot -Name 'Incremental') -or $snapshotSku -notmatch '^(Premium|StandardSSD)') { 'Standard HDD Managed Disks' } elseif ($snapshotSku -match '^Premium') { 'Premium SSD Managed Disks' } else { 'Standard SSD Managed Disks' }
        $snapshotItems = Get-CachedPrice "serviceName eq 'Storage' and armRegionName eq '$location' and skuName eq 'Snapshots $redundancy' and priceType eq 'Consumption'"
        $snapshotItem = $snapshotItems | Where-Object { $_.productName -eq $product -and $_.unitOfMeasure -eq '1 GB/Month' } | Select-Object -First 1
        $sizeGiB = [double](Get-DemoMemberValue -InputObject $snapshot -Name 'SizeGiB')
        $usedGiB = [double](Get-DemoMemberValue -InputObject $snapshot -Name 'UsedGiB')
        Add-Component ('T2 golden snapshot {0} ({1:N0} GiB provisioned, about {2:N0} GiB used)' -f [string](Get-DemoMemberValue -InputObject $snapshot -Name 'Name'), $sizeGiB, $usedGiB) 'idle' $snapshotItem $sizeGiB 'GB-month'
    }

    if ($effectiveNetworkMode -eq 'private') {
        $peItem = Select-HourlyPrice "serviceName eq 'Virtual Network' and productName eq 'Virtual Network Private Link' and skuName eq 'Standard'" 'Standard Private Endpoint'
        Add-Component 'T3 private endpoint' 'idle' $peItem $hoursPerMonth 'hour'
        # Azure DNS bills private zones per zone per month, in tiers; one zone is in the first tier.
        $dnsItems = Get-CachedPrice "serviceName eq 'Azure DNS' and skuName eq 'Private' and meterName eq 'Private Zone' and priceType eq 'Consumption'"
        $dnsItem = $dnsItems | Where-Object { $_.armRegionName -notmatch 'Gov' } | Sort-Object -Property tierMinimumUnits, armRegionName | Select-Object -First 1
        Add-Component 'T3 private DNS zone' 'idle' $dnsItem 1 'zone-month'
    }

    if ($Config['outboundMode'] -eq 'NatGateway') {
        $natItem = Select-HourlyPrice "serviceName eq 'NAT Gateway' and skuName eq 'Standard'" 'Standard Gateway'
        Add-Component 'NAT gateway' 'idle' $natItem $hoursPerMonth 'hour'
        Add-Component 'NAT gateway public IP' 'idle' $ipItem $hoursPerMonth 'hour'
    }

    # Azure Automation includes the first 500 job minutes a month (https://azure.microsoft.com/pricing/details/automation/),
    # so the tier that starts at 0 is the one priced.
    $automationItems = Get-CachedPrice "serviceName eq 'Automation' and armRegionName eq '$location' and skuName eq 'Basic' and meterName eq 'Basic Runtime' and priceType eq 'Consumption'"
    $automationItem = $automationItems | Sort-Object -Property { [double]$_.tierMinimumUnits } | Select-Object -First 1
    # The nightly safety stop (ADR 0024), part of every deployment: two short jobs a night, the stop and its T3 check, about
    # 2 to 4 minutes, more on a night it waits up to 10 minutes for a T4 that's starting. A ceiling: 120 job minutes a month.
    Add-Component 'Nightly safety stop job minutes (the first 500 a month are included)' 'idle' $automationItem 120 'minute'

    # The session control (ADR 0020, ADR 0026), in rg-<prefix>-control: the vault bills per 10,000 operations and a session
    # reads its few secrets a few times and writes its few dozen Incident RCA bundles (ADR 0031), so one block of
    # operations is a ceiling. Automation includes the first 500 job minutes a month. A session's jobs: DbHub-Control's
    # start, 2 to 20 minutes, plus up to 51 while it follows T2's Run Command after a cold start (2026-11-20, ADR 0026), its
    # stop or DbHub-Stop, up to 3, and DbHub-Monitor's re-checks, a few: 80 minutes. The Incident RCA's export (ADR 0031)
    # adds its limits to them: 6 at the stop, 8 at each of the session's about three 30-minute re-checks, and 6 at a start
    # that fetches an earlier session's evidence, 36 more, so a ceiling of 116 minutes a session. Query Store's sidecars
    # (2026-11-23) come within those same limits, after the evidence, and so do the start's acknowledgements of them
    # (rca/README.md, Run all's path for the sidecars), so the ceiling holds; they use what the evidence leaves of it.
    # The light-use month's sessions are Run all sessions, the owner's main path, at about 2 billed hours each (a 90-minute
    # showcase touches 2 clock hours): 5 in 10 running hours (the coordinator's decision, 2026-11-21). What the nightly
    # stop's 120 leave of the 500 is priced at the included tier, and the rest at the next one.
    if ((Get-DemoActivityControlSetting -Config $Config).Enabled) {
        $vaultItems = Get-CachedPrice "serviceName eq 'Key Vault' and armRegionName eq '$location' and skuName eq 'Standard' and priceType eq 'Consumption'"
        Add-Component 'Activity control vault operations' 'idle' ($vaultItems | Where-Object { $_.meterName -eq 'Operations' } | Select-Object -First 1) 1 '10K operations'
        $runAllSessionHours = 2.0
        $sessionsPerMonth = [System.Math]::Ceiling($LightUseHoursPerMonth / $runAllSessionHours)
        $controlMinutes = $sessionsPerMonth * (80 + 36)
        $includedMinutes = [System.Math]::Min($controlMinutes, [System.Math]::Max(0, 500 - 120))
        Add-Component 'Activity control job minutes (the first 500 a month are included)' 'idle' $automationItem $includedMinutes 'minute'
        if ($controlMinutes -gt $includedMinutes) {
            $paidItem = $automationItems | Where-Object { [double]$_.tierMinimumUnits -gt 0 } | Sort-Object -Property { [double]$_.tierMinimumUnits } | Select-Object -First 1
            Add-Component 'Activity control job minutes past the 500 included' 'idle' $paidItem ($controlMinutes - $includedMinutes) 'minute'
        }
    }

    # Microsoft Defender for Cloud, from the subscription's plans.
    $defenderIncluded = $PSBoundParameters.ContainsKey('DefenderPlans')
    $standardPlans = [ordered]@{}
    foreach ($plan in @($DefenderPlans)) {
        $planName = [string](Get-DemoMemberValue -InputObject $plan -Name 'name')
        if ($planName -and [string](Get-DemoMemberValue -InputObject $plan -Name 'pricingTier') -eq 'Standard') {
            $standardPlans[$planName] = [string](Get-DemoMemberValue -InputObject $plan -Name 'subPlan')
        }
    }
    $billedPlans = [System.Collections.Generic.List[string]]::new()
    $arcSqlWorstCase = $null
    if ($standardPlans.Contains('VirtualMachines')) {
        $subPlan = if ($standardPlans['VirtualMachines'] -in 'P1', 'P2') { $standardPlans['VirtualMachines'].ToUpperInvariant() } else { 'P2' }
        $billedPlans.Add("VirtualMachines ($subPlan)")
        $item = Select-HourlyPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender for Servers' and skuName eq 'Standard $subPlan'" "Standard $subPlan Node"
        Add-Component "Defender for Servers $subPlan (T1)" 'running' $item 1 'hour' -Defender
        Add-Component "Defender for Servers $subPlan (T2 host)" 'running' $item 1 'hour' -Defender
        Add-Component "Defender for Servers $subPlan (Arc machine arcsql01)" 'running' $item 1 'hour' -Defender
    }
    if ($standardPlans.Contains('SqlServerVirtualMachines')) {
        $billedPlans.Add('SqlServerVirtualMachines')
        $item = Select-HourlyPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender for SQL' and skuName eq 'Standard'" 'Standard Instance'
        Add-Component 'Defender for SQL on machines (T1)' 'running' $item 1 'hour' -Defender
        Add-Component 'Defender for SQL on machines (Arc SQL arcsql01)' 'running' $item 1 'hour' -Defender
        if ($item) {
            $arcSqlWorstCase = [System.Math]::Round([double]$item.retailPrice * ($hoursPerMonth - $LightUseHoursPerMonth), 2)
        }
    }
    if ($standardPlans.Contains('SqlServers')) {
        $billedPlans.Add('SqlServers')
        $item = Select-HourlyPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender for SQL' and skuName eq 'Standard'" 'Standard Instance'
        Add-Component 'Defender for Azure SQL (T3 server)' 'idle' $item $hoursPerMonth 'hour' -Defender
    }
    if ($standardPlans.Contains('CloudPosture')) {
        $billedPlans.Add('CloudPosture')
        $item = Select-HourlyPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender CSPM' and skuName eq 'Standard'" 'Standard Node'
        Add-Component 'Defender CSPM (T1)' 'running' $item 1 'hour' -Defender
        Add-Component 'Defender CSPM (T2 host)' 'running' $item 1 'hour' -Defender
        Add-Component 'Defender CSPM (T3 server)' 'idle' $item $hoursPerMonth 'hour' -Defender
        if ($t4On) {
            # A stopped flexible server is still a billable CSPM resource.
            Add-Component 'Defender CSPM (T4 server)' 'idle' $item $hoursPerMonth 'hour' -Defender
            if ($t4ReplicaOn) {
                # T4's read replica is a billable resource while it exists, during sessions only (ADR 0025).
                Add-Component 'Defender CSPM (T4 read replica, for each session only)' 'running' $item 1 'hour' -Defender
            }
        }
    }
    if ($t4On -and $standardPlans.Contains('OpenSourceRelationalDatabases')) {
        # Defender for open-source relational databases bills each PostgreSQL server per month, stopped or not.
        $billedPlans.Add('OpenSourceRelationalDatabases')
        $ossItems = Get-CachedPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender for PostgreSQL' and skuName eq 'Standard' and priceType eq 'Consumption' and (armRegionName eq '$location' or armRegionName eq 'Global')"
        $ossItem = @($ossItems | Where-Object { $_.meterName -eq 'Standard Node' -and $_.unitOfMeasure -match 'Month' } | Sort-Object -Property @{ Expression = { $_.armRegionName -ne $location } }) | Select-Object -First 1
        Add-Component 'Defender for open-source relational databases (T4 server)' 'idle' $ossItem 1 'server-month' -Defender
        if ($t4ReplicaOn) {
            # The replica is a PostgreSQL server of its own while it exists: its month prorated by the hour (ADR 0025).
            Add-Component 'Defender for open-source relational databases (T4 read replica, for each session only)' 'running' $ossItem (1.0 / $hoursPerMonth) 'server-month' -Defender
        }
    }
    if ($t5On -and $standardPlans.Contains('CosmosDbs')) {
        # Defender for Azure Cosmos DB bills an account's provisioned throughput per 100 RU/s an hour
        # (https://azure.microsoft.com/pricing/details/defender-for-cloud/), so only while T5's container exists: the running
        # hours with Session, all month with AlwaysOn (2026-11-19, ADR 0027).
        $billedPlans.Add('CosmosDbs')
        $item = Select-HourlyPrice "serviceFamily eq 'Security' and productName eq 'Microsoft Defender for Azure Cosmos DB' and skuName eq 'Standard'" 'Standard 100 RU/s'
        if ($t5Session) {
            Add-Component ('Defender for Azure Cosmos DB (T5, {0:N0} RU/s, for each session only)' -f ($t5Units * 100)) 'running' $item $t5Units '100 RU/s-hour' -Defender
        }
        else {
            Add-Component ('Defender for Azure Cosmos DB (T5, {0:N0} RU/s)' -f ($t5Units * 100)) 'idle' $item ($t5Units * $hoursPerMonth) '100 RU/s-hour' -Defender
        }
    }
    $attributed = @('VirtualMachines', 'SqlServerVirtualMachines', 'SqlServers', 'CloudPosture', 'StorageAccounts') + @(if ($t4On) { 'OpenSourceRelationalDatabases' }) + @(if ($t5On) { 'CosmosDbs' })
    $notAttributed = @($standardPlans.Keys | Where-Object { $_ -notin $attributed })

    $sum = {
        param([string] $Basis, [bool] $DefenderOnly)
        $total = 0.0
        foreach ($component in $components) {
            if ($component.Basis -eq $Basis -and (-not $DefenderOnly -or $component.Defender)) {
                $total += [double]$component.Cost
            }
        }
        $total
    }
    $running = & $sum 'running' $false
    $bastion = & $sum 'bastion' $false
    $idle = & $sum 'idle' $false
    $defenderRunning = & $sum 'running' $true
    $defenderIdle = & $sum 'idle' $true
    $hourlyRunning = [System.Math]::Round($running, 2)
    $bastionHourly = [System.Math]::Round($bastion, 2)
    $idleMonthly = [System.Math]::Round($idle, 2)
    $t3FreeCredit = 0.0
    if ($t3UsesFreeOffer -and $t3VcoreItem) {
        $t3FreeCredit = [System.Math]::Min(($t3Vcores + $t3IncrementVcores) * $LightUseHoursPerMonth, 100000.0 / 3600.0) * [double]$t3VcoreItem.retailPrice
    }
    $t3FreeCreditMonthly = [System.Math]::Round($t3FreeCredit, 2)
    # business-day's T3 increment, before the free allowance (which it uses faster), for the messages and the evidence.
    $t3IncrementPrice = if ($t3VcoreItem) { [double]$t3VcoreItem.retailPrice } else { 0.0 }
    $t3IncrementSession = [System.Math]::Round($t3IncrementVcores * $DemoHours * $t3IncrementPrice, 2)
    $t3IncrementMonthly = [System.Math]::Round($t3IncrementVcores * $LightUseHoursPerMonth * $t3IncrementPrice, 2)
    $sessionCost = [System.Math]::Round($running * $DemoHours + $bastion * $BastionHours, 2)
    $lightUseMonthly = [System.Math]::Round($idle + $running * $LightUseHoursPerMonth + $bastion * $BastionHours - $t3FreeCredit, 2)
    # T4's read replica (ADR 0025): its running hours, and the session and month without them, for T4's size verdicts
    # (ConvertTo-DemoT4FallbackCost), which leave it out so it never changes one (2026-11-13).
    $replicaRunning = 0.0
    foreach ($component in $components) {
        if ($component.Basis -eq 'running' -and $component.Name -match 'T4 read replica') {
            $replicaRunning += [double]$component.Cost
        }
    }
    $sessionCostWithoutReplica = [System.Math]::Round(($running - $replicaRunning) * $DemoHours + $bastion * $BastionHours, 2)
    $lightUseMonthlyWithoutReplica = [System.Math]::Round($idle + ($running - $replicaRunning) * $LightUseHoursPerMonth + $bastion * $BastionHours - $t3FreeCredit, 2)
    $defenderSession = [System.Math]::Round($defenderRunning * $DemoHours, 2)
    $defenderMonthly = [System.Math]::Round($defenderIdle + $defenderRunning * $LightUseHoursPerMonth, 2)
    # T4's fixed monthly cost: everything billed while it's stopped (storage, DNS zone, its Defender plans).
    $t4Fixed = 0.0
    foreach ($component in $components) {
        if ($component.Basis -eq 'idle' -and $component.Name -match '\(T4 server\)|^T4 ') {
            $t4Fixed += [double]$component.Cost
        }
    }
    $t4FixedMonthly = if ($t4On) { [System.Math]::Round($t4Fixed, 2) } else { $null }
    # T5 (ADR 0027): its fixed month, what it bills whatever the demo does (its private endpoint and DNS zone, and with
    # AlwaysOn its container too), and its running hour (its container's, with Session; 2026-11-19). Then what AlwaysOn adds
    # to the light-use month, or what Session saves: the container's month less its light-use hours, at the same prices.
    $t5Fixed = 0.0
    $t5Running = 0.0
    $t5ContainerHourly = 0.0
    $t5ContainerMonthly = 0.0
    foreach ($component in $components) {
        if ($component.Name -notmatch '^T5 |\(T5[,)]') {
            continue
        }
        if ($component.Basis -eq 'idle') {
            $t5Fixed += [double]$component.Cost
        }
        else {
            $t5Running += [double]$component.Cost
        }
        if ($component.Name -match '^T5 (throughput|storage) |^Defender for Azure Cosmos DB \(T5,') {
            $hourlyQuantity = if ($component.Basis -eq 'running') { [double]$component.Quantity } else { [double]$component.Quantity / $hoursPerMonth }
            $t5ContainerHourly += [System.Math]::Round([double]$component.UnitPrice * $hourlyQuantity, 4)
            $t5ContainerMonthly += [System.Math]::Round([double]$component.UnitPrice * $hourlyQuantity * $hoursPerMonth, 4)
        }
    }
    $t5FixedMonthly = if ($t5On) { [System.Math]::Round($t5Fixed, 2) } else { $null }
    $t5RunningHourly = if ($t5On) { [System.Math]::Round($t5Running, 4) } else { $null }
    $t5AlwaysOnExtra = if ($t5On) { [System.Math]::Round([System.Math]::Max(0.0, $t5ContainerMonthly - $t5ContainerHourly * $LightUseHoursPerMonth), 2) } else { $null }

    $results = [System.Collections.Generic.List[object]]::new()
    $evidence = @{
        profile              = $ProfileName
        currency             = $CurrencyCode
        location             = $location
        networkMode          = $effectiveNetworkMode
        networkModeAssumed   = $networkModeAssumed
        defenderIncluded     = $defenderIncluded
        t3FreeOffer          = [bool]$t3UsesFreeOffer
        t3FreeOfferUnchecked = $t3FreeOfferUnchecked
        t3FreeOfferCredit    = $t3FreeCreditMonthly
        t4Enabled            = [bool]$t4On
        activityProfile      = $activity.Name
        activityProfileSource = $activity.Source
        t3IncidentShare      = [System.Math]::Round($t3IncidentShare, 4)
        t3ActiveShareOfMax   = $t3Share
        t3BusinessDayVcoreHoursPerHour = [System.Math]::Round($t3IncrementVcores, 4)
        t3BusinessDaySession = $t3IncrementSession
        t3BusinessDayMonthly = $t3IncrementMonthly
    }
    if ($t4On) {
        $evidence['t4FixedMonthly'] = $t4FixedMonthly
        $evidence['t4AutoRestartWorstCaseMonthly'] = $t4WorstCase
        $evidence['t4AutoRestartWithSafetyStopMonthly'] = $t4WorstCaseCapped
        $evidence['t4RestartAssumption'] = if ($null -ne $t4Restart -and $t4Restart.Restarts -gt 0) { 'SafetyStop' } else { 'RestOfMonth' }
        $evidence['t4RestartHours'] = if ($null -ne $t4Restart) { $t4Restart.Hours } else { $null }
        $evidence['t4RestartMissing'] = if ($null -eq $T4RestartCoverage) { 'NotChecked' } else { [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Missing') }
        # A safety stop that this run sets up (option 2): the worst case without it, for DEPLOY.COST.T4RESTART.
        $evidence['t4RestartPlanned'] = $null -ne $t4WorstCaseWithout
        if ($null -ne $t4WorstCaseWithout) {
            $evidence['t4AutoRestartWorstCaseWithoutSafetyStopMonthly'] = $t4WorstCaseWithout
            $evidence['monthlyWorstCaseWithoutSafetyStop'] = [System.Math]::Round($lightUseMonthly + $t4WorstCaseWithout, 2)
            $evidence['t4RestartWithoutReason'] = [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'WithoutReason')
            $evidence['t4RestartWithoutFix'] = [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'WithoutFix')
        }
        # T4's read replica (ADR 0025): per session, so only in the running hours.
        $evidence['t4ReplicaIncluded'] = [bool]$t4ReplicaOn
        $evidence['t4ReplicaHourly'] = [System.Math]::Round($replicaRunning, 4)
        $evidence['t4ReplicaSession'] = [System.Math]::Round($replicaRunning * $DemoHours, 2)
        $evidence['t4ReplicaMonthly'] = [System.Math]::Round($replicaRunning * $LightUseHoursPerMonth, 2)
    }
    $evidence['t5Enabled'] = [bool]$t5On
    if ($t5On) {
        $evidence['t5FixedMonthly'] = $t5FixedMonthly
        $evidence['t5FreeTier'] = $t5Free
        # T5's private endpoint and DNS zone (2026-11-21): priced or not, and whether that was told or assumed.
        $evidence['t5PrivateEndpoint'] = [bool]$t5Endpoint
        $evidence['t5PrivateEndpointChecked'] = [bool]$t5EndpointKnown
        # T5's container (2026-11-19, ADR 0027): Session or AlwaysOn, its running hour, and the difference between the two.
        $evidence['t5ContainerLifecycle'] = $T5ContainerLifecycle
        $evidence['t5RunningHourly'] = $t5RunningHourly
        $evidence['t5AlwaysOnExtraMonthly'] = $t5AlwaysOnExtra
        $evidence['t5ManualDeleteOnly'] = [bool]$T5ManualDeleteOnly -and -not $t5Session
    }
    # The monthly check's worst case (2026-11-19): DEPLOY.T5.LIFECYCLE prices it again when the run records what preflight
    # didn't assume.
    $evidence['lightUseMonthly'] = $lightUseMonthly
    $evidence['monthlyWorstCase'] = [System.Math]::Round($lightUseMonthly + [double]$t4WorstCase, 2)
    # The rest of the estimate's figures (W2-e, 2026-12-09): deploy.ps1's history snapshot keeps them in cost_estimates.
    $evidence['sessionHours'] = $DemoHours
    $evidence['sessionCost'] = $sessionCost
    $evidence['hourlyRunning'] = $hourlyRunning
    $evidence['idleMonthly'] = $idleMonthly
    $evidence['pricesOn'] = [System.DateTime]::UtcNow.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $evidence['bastionHours'] = $BastionHours
    if ($defenderIncluded) {
        $evidence['defenderSession'] = $defenderSession
        $evidence['defenderMonthly'] = $defenderMonthly
        if ($null -ne $arcSqlWorstCase) {
            $evidence['arcSqlDefenderWorstCaseMonthly'] = $arcSqlWorstCase
        }
    }
    $retailPricesDoc = 'https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices'
    if ($CurrencyCode -eq 'USD') {
        # The monthly ceiling is hard (user-directed, 2026-10-20): above it is Fail. The session ceiling is a Warning.
        $sessionCeiling = [double]$Config['sessionCeilingUsd']
        $monthlyCeiling = [double]$Config['monthlyCeilingUsd']
        $sessionStatus = if ($sessionCost -le $sessionCeiling) { 'Pass' } else { 'Warning' }
        # T4's 7-day automatic restart counts against the ceiling: about a day per restart where a safety stop is in place,
        # otherwise the rest of the month (2026-11-04).
        $monthlyStatus = if ($lightUseMonthly + [double]$t4WorstCase -le $monthlyCeiling) { 'Pass' } else { 'Fail' }
        $sessionDefender = if ($defenderIncluded) { ' (of which Defender for Cloud: {0:N2} USD)' -f $defenderSession } else { '' }
        $monthlyDefender = if ($defenderIncluded) { ' (of which Defender for Cloud: {0:N2} USD)' -f $defenderMonthly } else { '' }
        # The total the ceiling is checked against, its margin, and what it assumes (2026-11-19, the docs audit): the
        # light-use month, T4's automatic restart, and T5's container, so the result says why it passed or failed.
        $worstCulture = [System.Globalization.CultureInfo]::InvariantCulture
        $worstMonth = [double]$evidence['monthlyWorstCase']
        $worstMargin = [System.Math]::Round($monthlyCeiling - $worstMonth, 2)
        $evidence['monthlyCeiling'] = $monthlyCeiling
        $evidence['monthlyMargin'] = $worstMargin
        $counted = [System.Collections.Generic.List[string]]::new()
        $counted.Add([string]::Format($worstCulture, 'idle plus {0} hours of use, {1:N2} USD{2}', $LightUseHoursPerMonth, $lightUseMonthly, $monthlyDefender))
        if ($t4On) {
            if ($null -ne $t4Restart -and $null -ne $t4WorstCase) {
                $counted.Add([string]::Format($worstCulture, 'T4''s automatic restart for {0:N0} hours, {1:N2} USD', [double]$t4Restart.Hours, [double]$t4WorstCase))
            }
            else {
                $counted.Add('no T4 restart (its price couldn''t be read)')
            }
        }
        if ($t5On) {
            $counted.Add($(if ($t5Session) { 'T5''s container for the running hours only (Session)' } else { 'T5''s container all month (AlwaysOn)' }))
        }
        $countedText = if ($counted.Count -gt 1) { (@($counted)[0..($counted.Count - 2)] -join '; ') + '; and ' + $counted[$counted.Count - 1] } else { $counted[0] }
        $versus = if ($worstMargin -ge 0) { [string]::Format($worstCulture, '{0:N2} USD under', $worstMargin) } else { [string]::Format($worstCulture, '{0:N2} USD over', -$worstMargin) }
        $monthlyMessage = [string]::Format($worstCulture, '{0}: the month''s worst case is {1:N2} USD, {2} the hard ceiling of {3:N2} USD. It counts {4}.', $ProfileName, $worstMonth, $versus, $monthlyCeiling, $countedText)
        if ($null -ne $arcSqlWorstCase) {
            $monthlyMessage += ' If Defender for SQL also bills the Arc SQL instance while it''s disconnected (not documented), add up to {0:N2} USD.' -f $arcSqlWorstCase
        }
        $monthlyRemediation = 'Pick a cheaper profile or options (lowest-cost, Spot, or parking T2 between demos), or raise monthlyCeilingUsd in the configuration (ADR 0016).'
        if ($t4On) {
            $t4Sku = Get-DemoT4SkuName -Config $Config
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            $restartText = if ($null -eq $t4Restart) {
                ' Its compute price couldn''t be read, so its automatic restart isn''t counted.'
            }
            elseif ($t4Restart.Restarts -gt 0) {
                $plannedText = if ($null -ne $t4WorstCaseWithout) { [string]::Format($culture, ' If its setup in this run doesn''t put it in place, the worst case is {0:N2} USD a month, which the run then says (DEPLOY.COST.T4RESTART).', $lightUseMonthly + $t4WorstCaseWithout) } else { '' }
                [string]::Format($culture, ' Azure starts a stopped T4 again on its own after 7 days, and {0}, so the worst case counts up to {1} restarts a month of about a day each, until the next safety stop: {2:N0} hours, {3:N2} USD of T4 compute, against the ceiling.{4}', [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Reason'), $t4Restart.Restarts, $t4Restart.Hours, [double]$t4WorstCase, $plannedText)
            }
            else {
                $why = if ($null -eq $T4RestartCoverage) { 'whether the nightly safety stop is in place wasn''t checked' } else { [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Reason') }
                [string]::Format($culture, ' Azure starts a stopped T4 again on its own after 7 days, and {0}, so the worst case counts it running for the rest of the month: {1:N0} hours, {2:N2} USD of T4 compute, against the ceiling.', $why, $t4Restart.Hours, [double]$t4WorstCase)
            }
            $monthlyMessage += [string]::Format($culture, ' T4 (PostgreSQL, {0}) costs {1:N2} USD a month even while stopped (storage, its private DNS zone, and its Defender plans).{2}', $t4Sku, $t4FixedMonthly, $restartText)
            if ($t4ReplicaOn) {
                # T4's read replica (ADR 0025): created for each session and deleted after it, so it's in the running hours.
                $monthlyMessage += [string]::Format($culture, ' T4''s read replica exists only during a session (start-demo.ps1 creates it, stop-demo.ps1 deletes it), so it adds {0:N3} USD a running hour and nothing between sessions, with no automatic restart to count.', $replicaRunning)
            }

            $safetyFix = if ($null -ne $t4Restart -and $t4Restart.Restarts -eq 0) {
                $fix = if ($null -ne $T4RestartCoverage) { [string](Get-DemoMemberValue -InputObject $T4RestartCoverage -Name 'Fix') } else { '' }
                if ($fix) { ' Or put the nightly safety stop fully in place, so each restart counts as about a day: {0}' -f $fix } else { ' Or run ./scripts/deploy.ps1, which sets up the nightly safety stop, so each restart counts as about a day.' }
            }
            else { '' }
            # The ceiling to raise: NOT DONE's next step comes from here (2026-11-09), so it never asks for a size to be set
            # (an agent that pinned a size from it left T4 out when Azure refused that size).
            $monthlyRemediation = [string]::Format($culture, 'Raise monthlyCeilingUsd to at least {0:N0} in your configuration (the budget follows it at the next deploy.ps1 -FromStage Infrastructure).{1}', [System.Math]::Ceiling($lightUseMonthly + [double]$t4WorstCase), $safetyFix)
            # 2026-11-09: a T4 size the person didn't choose never makes the hard ceiling a Fail by itself, when the month at
            # the reference size fits: (a) R727, monthlyCeilingUsd at exactly 250, which init.ps1 wrote from 2026-10-27 to
            # 2026-11-04, when T4's default was Standard_B1ms, and no t4SkuName; (b) a size the fallback chose instead of
            # the one t4SkuName sets, because Azure refused it (Resolve-DemoEffectiveConfig). Then it's a Warning that names
            # the amount, the configured value stays, and the budget keeps alerting at it.
            if ($monthlyStatus -eq 'Fail' -and -not $SkipCeilingReference) {
                $asked = Get-DemoT4AskedSku -Config $Config
                $pinnedSku = Get-DemoT4PinnedSku -Config $Config
                $reference = if (-not $pinnedSku -and $monthlyCeiling -eq 250) { 'Standard_B1ms' } elseif ($t4Sku -cne $asked) { $asked } else { '' }
                if ($reference) {
                    $again = @{}
                    foreach ($key in $PSBoundParameters.Keys) {
                        $again[$key] = $PSBoundParameters[$key]
                    }
                    $again['Config'] = Copy-DemoT4Config -Config $Config -Source fallback -SkuName $reference
                    $again['PriceCache'] = $priceCache
                    $again['SkipCeilingReference'] = $true
                    $referenceMonth = $null
                    try {
                        $referenceEstimate = Get-DemoCostEstimate @again
                        $referenceMonth = [System.Math]::Round([double]$referenceEstimate.LightUseMonthly + [double]$referenceEstimate.T4AutoRestartWorstCaseMonthly, 2)
                    }
                    catch {
                        Write-DemoLog -Level Warning -Message ('The month at {0} couldn''t be estimated, so the monthly ceiling stays a Fail: {1}' -f $reference, $_.Exception.Message)
                    }
                    if ($null -ne $referenceMonth -and $referenceMonth -le $monthlyCeiling) {
                        $monthlyStatus = 'Warning'
                        $month = [System.Math]::Round($lightUseMonthly + [double]$t4WorstCase, 2)
                        $evidence['ceilingReference'] = [ordered]@{ skuName = $reference; monthlyUsd = $referenceMonth; reason = $(if ($reference -ceq $asked -and $pinnedSku) { 'fallback' } else { 'init250' }) }
                        $referenceText = if ($evidence['ceilingReference']['reason'] -eq 'fallback') {
                            [string]::Format($culture, 'This is a Warning, not a Fail: T4 runs as {0} only because Azure refused {1}, the size t4SkuName sets (deploy.ps1''s fallback chose {0}), and with T4 at {1} the month would be {2:N2} USD, within the ceiling; {0} brings it to {3:N2} USD.', $t4Sku, $reference, $referenceMonth, $month)
                        }
                        else {
                            [string]::Format($culture, 'This is a Warning, not a Fail: monthlyCeilingUsd is 250, which init.ps1 wrote by default from 2026-10-27 to 2026-11-04, when T4''s default size was Standard_B1ms; with T4 at that size the month would be {0:N2} USD, within it, and T4 at {1} brings it to {2:N2} USD.', $referenceMonth, $t4Sku, $month)
                        }
                        $monthlyMessage += ' ' + $referenceText
                        # What the status page's Preflight row says (2026-11-19): the worst case against the ceiling, and why it's a Warning.
                        $evidence['ceilingWarning'] = [string]::Format($culture, 'The month''s worst case is {0:N2} USD, {1:N2} USD over the hard ceiling of {2:N2} USD. {3}', $worstMonth, -$worstMargin, $monthlyCeiling, $referenceText)
                        $monthlyRemediation = [string]::Format($culture, 'Raise monthlyCeilingUsd to at least {0:N0} in your configuration (the budget follows it at the next deploy.ps1 -FromStage Infrastructure), or keep it: deploy.ps1 and start-demo.ps1 go on, the Azure budget alerts at 50, 80, and 100 percent of it, and start-demo.ps1 stops starting the demo once this month''s actual cost reaches it.{1}', [System.Math]::Ceiling($month), $safetyFix)
                    }
                }
            }
        }
        if ($networkModeAssumed) {
            $monthlyMessage += ' networkMode auto isn''t resolved yet, so the estimate assumes private mode (private endpoint and private DNS zone).'
        }
        if ($t5On) {
            # T5 (ADR 0027): its private endpoint and DNS zone all month; its container's throughput, storage, and Defender
            # for the running hours with Session (2026-11-19), all month with AlwaysOn; the free tier, when it was checked,
            # prices the throughput and storage. Each case names the other's difference.
            $t5Culture = [System.Globalization.CultureInfo]::InvariantCulture
            $t5Defender = if ($billedPlans -contains 'CosmosDbs') { ', and Defender for Azure Cosmos DB' } else { '' }
            $t5FreeText = if ($t5Free -eq $true) {
                ' It has the subscription''s free tier, so its throughput and storage cost nothing.'
            }
            elseif ($t5Free -eq $false) {
                ' It doesn''t have the free tier (another account in the subscription has it, or t5UseFreeTier is false), so its throughput is at list price.'
            }
            else {
                ' Whether it can have the subscription''s free tier wasn''t checked, so its throughput is at list price, an upper bound; preflight checks it, and on the free tier it costs nothing.'
            }
            $t5Rus = (Get-DemoCosmosSetting)['throughputRUs']
            # Its private endpoint and DNS zone (2026-11-21): in the list when priced; a note when that's only because
            # whether a policy needs them wasn't told (an upper bound).
            $t5Kept = if ($t5Endpoint) { ', storage, private endpoint, and private DNS zone' } else { ' and storage' }
            $t5EndpointNote = if ($t5Endpoint -and -not $t5EndpointKnown) {
                ' Whether a policy needs its private endpoint wasn''t checked, so the endpoint and its private DNS zone are counted, an upper bound; preflight checks it, and in public mode with no such policy a new T5 has none.'
            }
            else { '' }
            if ($t5Session) {
                $t5Other = if ($t5AlwaysOnExtra -gt 0) {
                    [string]::Format($t5Culture, ' If the session control holds a role without the container''s actions (an update by someone who isn''t an Owner, until an Owner runs ./scripts/grant-safety-stop.ps1 once), the container stays between sessions and adds about {0:N2} USD a month.', [double]$t5AlwaysOnExtra)
                }
                else { '' }
                $t5Parts = if ($billedPlans -contains 'CosmosDbs') { ', its storage, and Defender for Azure Cosmos DB' } else { ' and its storage' }
                $t5Idle = if ($t5Endpoint) {
                    [string]::Format($t5Culture, ' T5 (Azure Cosmos DB) costs {0:N2} USD a month whether the demo runs or not (its private endpoint and private DNS zone).', [double]$t5FixedMonthly)
                }
                else {
                    ' T5 (Azure Cosmos DB) has no private endpoint (in public mode, T1''s subnet reaches it through its service endpoint, as T3), so it costs nothing while the demo is stopped.'
                }
                $monthlyMessage += $t5Idle + [string]::Format($t5Culture, ' Its container exists only during a session (start-demo.ps1 and Run all create it; stop-demo.ps1, the session''s end, and the nightly safety stop delete it), so its {0} RU/s of throughput{1} add {2:N3} USD a running hour.{3}{4}{5}', $t5Rus, $t5Parts, [double]$t5RunningHourly, $t5FreeText, $t5Other, $t5EndpointNote)
            }
            elseif ($T5ManualDeleteOnly) {
                # Only ./scripts/stop-demo.ps1 deletes the container (2026-11-19, the re-review): it's priced all month because
                # nothing automatic does, not because it stays.
                $monthlyMessage += [string]::Format($t5Culture, ' T5 (Azure Cosmos DB) is priced at {0:N2} USD a month (its {1} RU/s of throughput{2}{3}): its container exists only during a session, but only ./scripts/stop-demo.ps1 deletes it after one, since the session control has no role and the nightly safety stop''s role can''t, so the estimate counts it all month, about {4:N2} USD more than for the running hours only.{5}{6}', [double]$t5FixedMonthly, $t5Rus, $t5Kept, $t5Defender, [double]$t5AlwaysOnExtra, $t5FreeText, $t5EndpointNote)
            }
            else {
                $t5Other = if ($t5AlwaysOnExtra -gt 0) {
                    [string]::Format($t5Culture, ' Once ./scripts/deploy.ps1 runs as an Owner of the subscription, or an Owner runs ./scripts/grant-safety-stop.ps1 once, the container exists only during a session, which saves about {0:N2} USD a month.', [double]$t5AlwaysOnExtra)
                }
                else { '' }
                $monthlyMessage += [string]::Format($t5Culture, ' T5 (Azure Cosmos DB) costs {0:N2} USD a month whether the demo runs or not (its {1} RU/s of throughput{2}{3}): its container stays between sessions until the session control''s role can create it.{4}{5}{6}', [double]$t5FixedMonthly, $t5Rus, $t5Kept, $t5Defender, $t5FreeText, $t5Other, $t5EndpointNote)
            }
        }
        if ($t3UsesFreeOffer) {
            $monthlyMessage += ' T3 uses the Azure SQL Database free offer, whose monthly allowance covers {0:N2} USD of T3 compute and 32 GB of data.' -f $t3FreeCreditMonthly
        }
        elseif ($t3FreeOfferUnchecked) {
            $monthlyMessage += ' The Azure SQL Database free offer wasn''t checked, so T3 is priced as regular serverless; preflight checks it.'
        }
        # business-day's T3 incidents (2026-11-03): counted in both checks, with what they add.
        $sessionActivity = ''
        if ($activity.Name -ceq 'business-day') {
            $incidentMinutes = [int][System.Math]::Round($t3IncidentShare * 60)
            if ($t3IncrementVcores -gt 0) {
                $activityText = ' With activityProfile business-day, T3''s incidents run at its maximum vCores {0} of every 60 minutes, which adds {1:N2} USD to a session and {2:N2} USD to the light-use month before the free allowance.' -f $incidentMinutes, $t3IncrementSession, $t3IncrementMonthly
            }
            else {
                $activityText = ' With activityProfile business-day, T3''s incidents run at its maximum vCores {0} of every 60 minutes; the estimate already prices T3 at its maximum for every running hour, so they add nothing.' -f $incidentMinutes
            }
            $monthlyMessage += $activityText
            $sessionActivity = $activityText
        }
        # 2026-11-19 (the re-review of 0590bbe; the coordinator's decision, which the owner can reverse): T5's container priced
        # all month only because nothing automatic deletes it after a session (-T5ManualDeleteOnly: no session-control role,
        # and no nightly safety stop that can, while ./scripts/stop-demo.ps1 does) never makes the hard ceiling a Fail by
        # itself, when the month fits with it for the running hours only, as for a T4 size the person didn't choose (above):
        # an existing configuration keeps its own ceiling, and a Contributor's update and start stay one click. A month over
        # the ceiling for any other reason stays a Fail; the configured value stays, and the budget keeps alerting at it.
        if ($monthlyStatus -eq 'Fail' -and $t5On -and -not $t5Session -and $T5ManualDeleteOnly -and [double]$t5AlwaysOnExtra -gt 0) {
            $exceptionCulture = [System.Globalization.CultureInfo]::InvariantCulture
            $sessionMonth = [System.Math]::Round($worstMonth - [double]$t5AlwaysOnExtra, 2)
            if ($sessionMonth -le $monthlyCeiling) {
                $monthlyStatus = 'Warning'
                # After an Owner's grant: the container for the running hours only, and T4's restart about a day each, since
                # the nightly safety stop then holds its role.
                $grantMonth = $sessionMonth
                if ($t4On -and $null -ne $t4WorstCase -and $null -ne $t4WorstCaseCapped) {
                    $grantMonth = [System.Math]::Round($sessionMonth - [double]$t4WorstCase + [double]$t4WorstCaseCapped, 2)
                }
                $evidence['t5CeilingException'] = [ordered]@{ sessionMonthlyUsd = $sessionMonth; t5AlwaysOnExtraMonthly = [double]$t5AlwaysOnExtra; grantMonthlyUsd = $grantMonth }
                $exception = Get-DemoT5CeilingExceptionText -ExtraMonthly ([double]$t5AlwaysOnExtra) -SessionMonthly $sessionMonth -GrantMonthly $grantMonth -WorstMonthly $worstMonth
                $monthlyMessage += ' ' + $exception.Text
                $evidence['ceilingWarning'] = [string]::Format($exceptionCulture, 'The month''s worst case is {0:N2} USD, {1:N2} USD over the hard ceiling of {2:N2} USD. {3}', $worstMonth, -$worstMargin, $monthlyCeiling, $exception.Text)
                $monthlyRemediation = $exception.Fix
            }
        }
        # T4's read replica (ADR 0025): its share of the session, which start-demo.ps1 -SkipT4Replica leaves out.
        $sessionReplica = ''
        if ($t4ReplicaOn) {
            $sessionReplica = ' T4''s read replica, which exists only during a session, is {0:N2} USD of it (start-demo.ps1 -SkipT4Replica starts a session without it).' -f [double]$evidence['t4ReplicaSession']
        }
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.SESSION' -Area 'preflight' -Target 'subscription' -Status $sessionStatus `
                    -Message ('{0}: a {1}-hour demo session is estimated at {2:N2} USD{3} against a ceiling of {4:N2} USD.{5}{6}' -f $ProfileName, $DemoHours, $sessionCost, $sessionDefender, $sessionCeiling, $sessionReplica, $sessionActivity) `
                    -Evidence $evidence -Remediation 'Shorten the session, choose a smaller profile, or opt in to Spot (ADR 0016).' -DocUrl $retailPricesDoc))
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.MONTHLY' -Area 'preflight' -Target 'subscription' -Status $monthlyStatus `
                    -Message $monthlyMessage -Evidence $evidence -Remediation $monthlyRemediation -DocUrl $retailPricesDoc))
    }

    if (-not $defenderIncluded) {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.DEFENDER' -Area 'preflight' -Target 'subscription' -Status 'Warning' `
                    -Message 'The estimate excludes Microsoft Defender for Cloud, because the subscription''s Defender plans weren''t read. Sign in to the configured subscription and run preflight.ps1 or estimate-cost.ps1 again; both read the plans (read-only).' `
                    -Evidence $evidence -Remediation 'Sign in yourself with az login --tenant <tenantId>; scripts never sign in.' -DocUrl 'https://learn.microsoft.com/cli/azure/security/pricing'))
    }
    else {
        $defenderMessage = if ($billedPlans.Count -gt 0) {
            'Defender for Cloud plans on Standard that bill the demo''s resources: {0}. They add {1:N2} {2} to a session and {3:N2} {2} to a light-use month.' -f ($billedPlans -join ', '), $defenderSession, $CurrencyCode, $defenderMonthly
        }
        else {
            'No Defender for Cloud plan that bills the demo''s resources is on Standard, so Defender adds nothing.'
        }
        if ($standardPlans.Contains('StorageAccounts')) {
            $defenderMessage += ' Defender for Storage adds nothing: the deployment creates no storage accounts.'
        }
        if ($null -ne $arcSqlWorstCase) {
            $defenderMessage += ' Billing for a disconnected Arc SQL instance isn''t documented; if it''s billed all month, add up to {0:N2} {1} (not in the totals).' -f $arcSqlWorstCase, $CurrencyCode
        }
        if ($notAttributed.Count -gt 0) {
            $defenderMessage += ' Subscription-wide plans aren''t attributed to the demo: {0}.' -f ($notAttributed -join ', ')
        }
        $defenderEvidence = @{}
        foreach ($key in $evidence.Keys) {
            $defenderEvidence[$key] = $evidence[$key]
        }
        $defenderEvidence['standardPlans'] = @($standardPlans.Keys)
        $defenderEvidence['billedPlans'] = $billedPlans.ToArray()
        $defenderEvidence['notAttributed'] = $notAttributed
        $defenderEvidence['note'] = 'Priced with the per-plan meters. Defender Workload Unit meters (effective 2026-10-01) may appear on the invoice instead.'
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.DEFENDER' -Area 'preflight' -Target 'subscription' -Status 'Pass' `
                    -Message $defenderMessage -Evidence $defenderEvidence -DocUrl 'https://learn.microsoft.com/azure/defender-for-cloud/faq-defender-for-servers'))
    }

    if ($missing.Count -gt 0) {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.PRICES' -Area 'preflight' -Target 'subscription' -Status 'Warning' `
                    -Message ('No retail price was found for: {0}. Those items are left out of the totals.' -f ($missing -join ', ')) -Evidence $evidence))
    }

    [pscustomobject]@{
        Profile                        = $ProfileName
        Location                       = $location
        Currency                       = $CurrencyCode
        QueriedOn                      = [System.DateTime]::UtcNow.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        NetworkMode                    = $effectiveNetworkMode
        NetworkModeAssumed             = $networkModeAssumed
        DemoHours                      = $DemoHours
        LightUseHoursPerMonth          = $LightUseHoursPerMonth
        HourlyRunning                  = $hourlyRunning
        BastionHourly                  = $bastionHourly
        SessionCost                    = $sessionCost
        IdleMonthly                    = $idleMonthly
        LightUseMonthly                = $lightUseMonthly
        MonthlyWorstCase               = [System.Math]::Round($lightUseMonthly + [double]$t4WorstCase, 2)
        MonthlyCeiling                 = $(if ($CurrencyCode -eq 'USD') { [double]$Config['monthlyCeilingUsd'] } else { $null })
        MonthlyMargin                  = $(if ($CurrencyCode -eq 'USD') { [System.Math]::Round([double]$Config['monthlyCeilingUsd'] - ($lightUseMonthly + [double]$t4WorstCase), 2) } else { $null })
        BastionHours                   = $BastionHours
        DefenderIncluded               = $defenderIncluded
        DefenderSession                = $defenderSession
        DefenderMonthly                = $defenderMonthly
        ArcSqlDefenderWorstCaseMonthly = $arcSqlWorstCase
        T4FixedMonthly                 = $t4FixedMonthly
        T4AutoRestartWorstCaseMonthly  = $t4WorstCase
        T4RestartHours                 = $(if ($null -ne $t4Restart) { $t4Restart.Hours } else { $null })
        T4RestartAssumption            = $(if ($null -ne $t4Restart -and $t4Restart.Restarts -gt 0) { 'SafetyStop' } elseif ($null -ne $t4Restart) { 'RestOfMonth' } else { '' })
        T4ReplicaIncluded              = [bool]$t4ReplicaOn
        T4ReplicaHourly                = $(if ($t4On) { $evidence['t4ReplicaHourly'] } else { $null })
        T4ReplicaSession               = $(if ($t4On) { $evidence['t4ReplicaSession'] } else { $null })
        T4ReplicaMonthly               = $(if ($t4On) { $evidence['t4ReplicaMonthly'] } else { $null })
        SessionCostWithoutReplica      = $sessionCostWithoutReplica
        LightUseMonthlyWithoutReplica  = $lightUseMonthlyWithoutReplica
        T5Enabled                      = [bool]$t5On
        T5FixedMonthly                 = $t5FixedMonthly
        T5FreeTier                     = $t5Free
        T5ContainerLifecycle           = $(if ($t5On) { $T5ContainerLifecycle } else { $null })
        T5RunningHourly                = $t5RunningHourly
        T5AlwaysOnExtraMonthly         = $t5AlwaysOnExtra
        T3FreeOffer                    = [bool]$t3UsesFreeOffer
        T3FreeOfferUnchecked           = $t3FreeOfferUnchecked
        T3FreeOfferCreditMonthly       = $t3FreeCreditMonthly
        ActivityProfile                = $activity.Name
        T3BusinessDaySession           = $t3IncrementSession
        T3BusinessDayMonthly           = $t3IncrementMonthly
        Components                     = $components.ToArray()
        MissingPrices                  = $missing.ToArray()
        Results                        = $results.ToArray()
    }
}
