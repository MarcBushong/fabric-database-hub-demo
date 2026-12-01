function Invoke-DemoPreflight {
    <#
    .SYNOPSIS
    Checks every prerequisite before anything is deployed (ADR 0008, ADR 0012).

    .DESCRIPTION
    Runs, in order:
    - Subscription guard (Assert-DemoAzContext): the configured subscription's Azure CLI account must reach
      the configured subscription and tenant through every authentication path, without the default
      subscription.
    - The .NET SDK that builds the workload runner (Test-DemoDotNetSdk, PREFLIGHT.TOOLS.DOTNETSDK; 2026-11-09 live
      finding): the dotnet the build runs, with --version in workload-generator, where global.json applies. A Fail
      before anything is created says which dotnet ran, which SDKs it has, what global.json needs, and the exact fix.
      Not selected with -SkipRunner. Local and read-only.
    - P1: Contributor-level permissions on the subscription (and role-assignment rights if assignRoles is set).
    - P2: resource providers; missing ones are registered unless -SkipProviderRegistration is set.
    - P3: region, VM sizes, nested-virtualization families, vCPU quota, and public IP quota; with a zone
      configured, that both sizes and (for demo-day and enhanced-performance) Premium SSD v2 are offered in
      that zone; and the VM security types, resolving securityType.t1 = Auto from the image's features. And the
      Azure Automation accounts this deployment adds, against the subscription's quota in the region
      (Get-DemoAutomationAccountQuotaResult, PREFLIGHT.P3.AUTOMATION; F30, 2026-11-22): a Fail only for a new deployment.
      And, for diagnosis only, the subscription's vCore usage for Azure Database for PostgreSQL in the region against T4's
      size and its read replica's (Read-DemoPostgresQuotaUsage; F37, 2026-11-22): a log line and PREFLIGHT.T4.REPLICA's
      quotaUsage evidence, never a status, because Azure created servers past those readings; a refusal at creation moves
      T4's or its replica's size fallback on.
    - C6: Azure Hybrid Benefit only with the entitlement attestation.
    - P4 and P5: the Fabric tenant setting, read through the Fabric admin API when the caller is a Fabric
      administrator, otherwise a reminder to confirm it (Test-DemoFabricHubSetting -CheckId PREFLIGHT.P4.HUBSETTING;
      Phase 28 live finding), and the Fabric workspace and lakehouse by
      name, read-only (Test-DemoFabricResolution, Phase 26a): your role and the capacity of a workspace that exists,
      or the capacity deploy.ps1 would create it on; the optional P11, Power BI viewer licensing, which
      the demo assumes since 2026-11-14 (Test-DemoFabricViewerLicense, Not selected, nothing read); and P12 and P13, the tenant settings the Insights
      app needs, which never block the run (Test-DemoFabricAppTenantSetting, PREFLIGHT.FABRIC.APPSETTINGS: a Pass, or a
      Warning when one is off or can't be read; 2026-11-05). A workspace that exists and that another demo environment
      records, while this one doesn't, is a Fail before anything is created (DEPLOY.FABRIC.SHARED, Get-DemoFabricSharedResult;
      2026-11-19): one Azure Resource Graph query.
    - P6: the T3 Entra admin group exists and the caller owns it, read from Microsoft Graph with a token
      verified for the configured tenant (Invoke-DemoRestRequest). The group's display name is in the
      evidence (groupDisplayName), for T3's administrator login.
    - Policy inventory: a read-only list of the Azure Policy rules that apply to the subscription
      (Get-DemoPolicyConstraint). It resolves networkMode auto to public or private and reports
      conflicts. Unless -SkipPolicyInventory is set.
    - T3 free offer: whether the Azure SQL Database free offer is available (Get-DemoT3FreeOfferStatus,
      read-only). When it isn't, T3 falls back to regular serverless with a Warning.
    - Policy what-if: a subscription what-if of infra/main.bicep with the effective network mode, the
      free-offer result, and the existing budget's start date, as the deployment sends them (no resources change).
      VMs that already exist keep osProfile out; a VM that would be created gets a throwaway in-memory password
      for the what-if only. A what-if that failed only because T4 is stopped (ServerStoppedError for its child
      resources, while nothing started it) is a Warning, since deploy.ps1 starts T4 before its template
      (Get-DemoT4StoppedWhatIfResult; 2026-11-30).
    - Cost: live-price estimate against the ceilings, with the subscription's Defender for Cloud plans
      (az security pricing list, read-only), the effective network mode, and the free-offer result. The
      monthly ceiling is hard: a light-use month above it is Fail.
    Every Azure CLI call goes through Invoke-DemoAz, so it carries --subscription; Microsoft Graph and
    tenant-level Resource Manager reads go through Invoke-DemoRestRequest. Nothing signs in.
    The effective network mode is in the evidence of PREFLIGHT.POLICY.SQLPUBLIC (effectiveNetworkMode),
    and the free-offer setting in the evidence of PREFLIGHT.T3.FREEOFFER (useFreeLimit), for later stages.

    .PARAMETER Config
    Configuration from Get-DemoConfig.

    .PARAMETER SkipProviderRegistration
    Report unregistered providers instead of registering them.

    .PARAMETER SkipWhatIf
    Skip the what-if policy check.

    .PARAMETER SkipPolicyInventory
    Skip the policy inventory, which reads every policy definition that applies to the subscription and
    can take a few minutes. networkMode auto then resolves to private, which works under any policy.

    .PARAMETER PolicyCacheHours
    Reuse the last complete policy inventory when it's at most this many hours old and the policy
    assignments that apply to the subscription, the configuration it reads, and its code are unchanged
    (Get-DemoPolicyConstraint -CacheHours). The assignments are listed every time; the reused results say
    so. 0 (the default) always reads every definition and saves nothing.

    .PARAMETER DeferPolicyInventory
    With networkMode private, leave the policy inventory to the caller (deploy.ps1 runs it alongside the template,
    Phase 28): PREFLIGHT.POLICY.INVENTORY and PREFLIGHT.POLICY.SQLPUBLIC are Not selected, with the configured mode.
    Ignored with networkMode auto, which needs the inventory, and with public, whose conflict with a Modify policy that
    turns SQL public access off must stop the run before anything is created (review finding 7).

    .PARAMETER SkipRunner
    The run builds no workload runner (deploy.ps1 -SkipRunner), so it needs no .NET SDK: PREFLIGHT.TOOLS.DOTNETSDK is
    Not selected, and no dotnet runs.

    .EXAMPLE
    Invoke-DemoPreflight -Config (Get-DemoConfig -Path ./config/demo.config.json)
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [switch] $SkipProviderRegistration,

        [switch] $SkipWhatIf,

        [switch] $SkipPolicyInventory,

        [ValidateRange(0, 720)]
        [int] $PolicyCacheHours = 0,

        [switch] $DeferPolicyInventory,

        [switch] $SkipRunner
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $subscriptionId = $Config['subscriptionId']
    $location = $Config['location']

    function Add-Check {
        param([string] $CheckId, [string] $Target, [string] $Status, [string] $Message, [hashtable] $Evidence = @{}, [string] $Remediation = '', [string] $DocUrl = '')
        $results.Add((New-DemoResult -CheckId $CheckId -Area 'preflight' -Target $Target -Status $Status -Message $Message -Evidence $Evidence -Remediation $Remediation -DocUrl $DocUrl))
    }

    function Invoke-Az {
        param([string[]] $Arguments, [switch] $Json, [switch] $AllowFailure)
        Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList $Arguments -AsJson:$Json -AllowFailure:$AllowFailure
    }

    # Subscription guard. A failure here stops everything else.
    try {
        $results.Add((Assert-DemoAzContext -SubscriptionId $subscriptionId -TenantId $Config['tenantId'] -Account ([string]$Config['azureAccount'])))
    }
    catch {
        Add-Check 'PREFLIGHT.GUARD.CONTEXT' 'subscription' 'Fail' $_.Exception.Message
        return $results.ToArray()
    }

    # The .NET SDK that builds the workload runner, before anything is created (2026-11-09 live finding: a runtime-only
    # dotnet first on PATH failed the Artifacts step about 15 minutes into the run). Local and read-only.
    if ($SkipRunner) {
        Add-Check 'PREFLIGHT.TOOLS.DOTNETSDK' 'repo' 'Not selected' 'The workload runner isn''t built (-SkipRunner), so no .NET SDK is needed.'
    }
    else {
        $results.Add((Test-DemoDotNetSdk))
    }

    # P1: permissions on the subscription.
    $permissionUrl = "https://management.azure.com/subscriptions/$subscriptionId/providers/Microsoft.Authorization/permissions?api-version=2022-04-01"
    $permissions = @((Invoke-Az -Arguments @('rest', '--method', 'get', '--url', $permissionUrl) -Json).value)
    $requiredActions = @(
        'Microsoft.Resources/subscriptions/resourceGroups/write'
        'Microsoft.Resources/deployments/write'
        'Microsoft.Compute/virtualMachines/runCommands/write'
        'Microsoft.HybridCompute/machines/write'
        'Microsoft.Consumption/budgets/write'
    )
    $missingActions = @($requiredActions | Where-Object { -not (Test-DemoPermission -Permission $permissions -Action $_) })
    if ($missingActions.Count -eq 0) {
        Add-Check 'PREFLIGHT.P1.CONTRIBUTOR' 'subscription' 'Pass' 'The caller has Contributor-level permissions on the subscription.'
    }
    else {
        Add-Check 'PREFLIGHT.P1.CONTRIBUTOR' 'subscription' 'Fail' ('The caller is missing: {0}.' -f ($missingActions -join ', ')) -Remediation 'Ask a subscription Owner to assign Contributor on the subscription (prerequisite P1).' -DocUrl 'https://learn.microsoft.com/azure/role-based-access-control/built-in-roles'
    }

    if ($Config['assignRoles']) {
        if (Test-DemoPermission -Permission $permissions -Action 'Microsoft.Authorization/roleAssignments/write') {
            Add-Check 'PREFLIGHT.P1.ROLEASSIGNMENTS' 'subscription' 'Pass' 'assignRoles is set and the caller can create role assignments.'
        }
        else {
            Add-Check 'PREFLIGHT.P1.ROLEASSIGNMENTS' 'subscription' 'Fail' 'assignRoles is set, but the caller cannot create role assignments.' -Remediation 'Set assignRoles to false, or have an administrator grant Role Based Access Control Administrator with a condition (ADR 0008).'
        }
    }
    else {
        Add-Check 'PREFLIGHT.P1.ROLEASSIGNMENTS' 'subscription' 'Not selected' 'assignRoles is false; no role assignments will be created.'
    }

    # P2: resource providers. The session control (ADR 0026), part of every deployment since 2026-11-14, needs Automation,
    # Key Vault, and managed identities; with a private vault, its notebook reads the vault through a Fabric managed private
    # endpoint (Fabric capacities only, Trial capacities included), which needs Microsoft.Network registered:
    # https://learn.microsoft.com/fabric/security/security-managed-private-endpoints-overview
    # https://learn.microsoft.com/fabric/security/security-managed-private-endpoints-create#prerequisites
    $requiredProviders = @(
        'Microsoft.Sql', 'Microsoft.SqlVirtualMachine', 'Microsoft.AzureArcData', 'Microsoft.HybridCompute',
        'Microsoft.GuestConfiguration', 'Microsoft.HybridConnectivity', 'Microsoft.Compute', 'Microsoft.Network',
        'Microsoft.Storage', 'Microsoft.Consumption', 'Microsoft.DevTestLab', 'Microsoft.Automation', 'Microsoft.KeyVault',
        'Microsoft.ManagedIdentity'
    ) + @(if (Test-DemoT4Enabled -Config $Config) { 'Microsoft.DBforPostgreSQL' }) + @(if (Test-DemoT5Enabled -Config $Config) { 'Microsoft.DocumentDB' })
    $providerStates = @{}
    foreach ($provider in @(Invoke-Az -Arguments @('provider', 'list') -Json)) {
        $providerStates[$provider.namespace] = $provider.registrationState
    }
    $unregistered = @($requiredProviders | Where-Object { $providerStates[$_] -ne 'Registered' })
    if ($unregistered.Count -eq 0) {
        Add-Check 'PREFLIGHT.P2.PROVIDERS' 'subscription' 'Pass' 'Every required resource provider is registered.'
    }
    elseif ($SkipProviderRegistration) {
        Add-Check 'PREFLIGHT.P2.PROVIDERS' 'subscription' 'Fail' ('Unregistered providers: {0}.' -f ($unregistered -join ', ')) -Remediation 'Re-run preflight without -SkipProviderRegistration, or run: az provider register --namespace <name> --subscription <id>.'
    }
    else {
        foreach ($namespace in $unregistered) {
            Invoke-Az -Arguments @('provider', 'register', '--namespace', $namespace) | Out-Null
        }
        Add-Check 'PREFLIGHT.P2.PROVIDERS' 'subscription' 'Warning' ('Registration started for: {0}. It can take several minutes; re-run preflight to confirm.' -f ($unregistered -join ', ')) -Evidence @{ registering = $unregistered }
    }

    # P3: region, sizes, families, and quota.
    $knownRegions = @('westus3', 'eastus2')
    if ($location -in $knownRegions) {
        Add-Check 'PREFLIGHT.P3.REGION' 'subscription' 'Pass' "$location is in the Database Hub performance-monitoring and SQL VM unified-inventory region lists (checked 2026-10-19)."
    }
    else {
        Add-Check 'PREFLIGHT.P3.REGION' 'subscription' 'Warning' "$location hasn't been verified against the Database Hub and SQL VM unified-inventory region lists." -DocUrl 'https://learn.microsoft.com/fabric/database/hub/monitor-sql'
    }

    $catalog = Get-DemoProfile
    $sizing = $catalog.profiles[$Config['profile']]
    $zone = if ($Config.Contains('zone') -and $Config['zone']) { [string]$Config['zone'] } else { '' }
    $vmRequests = @(
        @{ Role = 'T1'; Size = $sizing.t1.size; Family = $sizing.t1.family; Vcpus = [int]$sizing.t1.vcpus; Nested = $false }
        @{ Role = 'T2 host'; Size = $sizing.t2Host.size; Family = $sizing.t2Host.family; Vcpus = [int]$sizing.t2Host.vcpus; Nested = $true }
    )
    $skuByRole = @{}
    $zoneProblems = [System.Collections.Generic.List[string]]::new()
    # One read for every size and disk SKU of the region (Get-DemoRegionSku: seconds, where 'az vm list-skus' takes minutes).
    $regionSkus = @(Get-DemoRegionSku -SubscriptionId $subscriptionId -Location $location)
    foreach ($request in $vmRequests) {
        $sku = $regionSkus | Where-Object { [string]$_.resourceType -eq 'virtualMachines' -and [string]$_.name -eq $request.Size } | Select-Object -First 1
        $skuByRole[$request.Role] = $sku
        $checkId = 'PREFLIGHT.P3.SIZE_{0}' -f ($request.Role -replace '[^A-Za-z0-9]', '').ToUpperInvariant()
        $restricted = $sku -and @($sku.restrictions | Where-Object { $_.reasonCode -eq 'NotAvailableForSubscription' -and $_.type -eq 'Location' }).Count -gt 0
        if (-not $sku -or $restricted) {
            Add-Check $checkId 'subscription' 'Fail' ('{0} size {1} is not available to this subscription in {2}.' -f $request.Role, $request.Size, $location) -Remediation 'Choose another profile or region; preflight checks the profiles in config/profiles.json.'
        }
        elseif ($request.Nested -and $request.Family -notin $catalog.nestedVirtualizationFamilies) {
            Add-Check $checkId 'subscription' 'Fail' ('{0} size {1} is not in a documented nested-virtualization family.' -f $request.Role, $request.Size) -Remediation 'Use a Dsv5, Dasv5, Dsv6, Esv5, or Esv6 size (ADR 0003). If none fits, the evaluation-only fallback is opt-in (ADR 0006).'
        }
        else {
            Add-Check $checkId 'subscription' 'Pass' ('{0} size {1} is available in {2}.' -f $request.Role, $request.Size, $location)
        }
        if ($zone -and $sku -and -not (Test-DemoSkuZone -Sku $sku -Zone $zone)) {
            $zoneProblems.Add(('{0} size {1}' -f $request.Role, $request.Size))
        }
        elseif ($zone -and -not $sku) {
            $zoneProblems.Add(('{0} size {1}' -f $request.Role, $request.Size))
        }
    }

    # Availability zone (ADR 0016, C10): both VMs go in the configured zone, and Premium SSD v2 data disks need it.
    # Tiers come from the same resolver as the cost estimate, which mirrors infra/modules/demo.bicep.
    $diskOverride = Get-DemoDataDiskOverride -Config $Config
    $dataDiskTiers = @(
        (Resolve-DemoDataDiskTier -VmSizing $sizing.t1 -Zone $zone -Override $diskOverride)
        (Resolve-DemoDataDiskTier -VmSizing $sizing.t2Host -Zone $zone -Override $diskOverride)
    )
    $usesPremiumV2 = $dataDiskTiers -contains 'PremiumV2'
    $tierEvidence = @{ t1DataDisk = $dataDiskTiers[0]; t2HostDataDisk = $dataDiskTiers[1]; dataDiskSku = $diskOverride }
    $tierText = if ($dataDiskTiers[0] -eq 'None' -and $dataDiskTiers[1] -eq 'None') {
        'there are no separate data disks (dataDiskSku None; the OS disks hold the data)'
    }
    else {
        $tierNames = foreach ($tier in $dataDiskTiers) { if ($tier -eq 'None') { 'no data disk' } else { $tier } }
        'the data disks use {0} (T1) and {1} (T2 host)' -f $tierNames[0], $tierNames[1]
    }
    if (-not $zone) {
        Add-Check 'PREFLIGHT.P3.ZONE' 'subscription' 'Not selected' ('No zone is configured: the VMs are regional, and {0}.' -f $tierText) -Evidence $tierEvidence
        if ($usesPremiumV2) {
            Add-Check 'PREFLIGHT.P3.PREMIUMV2' 'subscription' 'Fail' 'dataDiskSku is PremiumV2, but Premium SSD v2 needs a zonal VM and no zone is configured.' -Remediation 'Set zone to 1, 2, or 3, or set dataDiskSku to Auto, None, E10, or P10 (ADR 0016).' -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/disks-deploy-premium-v2'
        }
        else {
            Add-Check 'PREFLIGHT.P3.PREMIUMV2' 'subscription' 'Not selected' 'Premium SSD v2 data disks need a zone; none is configured (ADR 0016, C10).'
        }
    }
    else {
        if ($zoneProblems.Count -eq 0) {
            Add-Check 'PREFLIGHT.P3.ZONE' 'subscription' 'Pass' ('Both VM sizes are offered in zone {0} of {1}.' -f $zone, $location) -Evidence @{ zone = $zone }
        }
        else {
            Add-Check 'PREFLIGHT.P3.ZONE' 'subscription' 'Fail' ('Not offered in zone {0} of {1}: {2}.' -f $zone, $location, ($zoneProblems -join '; ')) -Remediation 'Pick another zone, or set zone to null for regional VMs (the data disks then use the profile''s fallback tier).' -DocUrl 'https://learn.microsoft.com/azure/reliability/availability-zones-overview'
        }
        if (-not $usesPremiumV2) {
            Add-Check 'PREFLIGHT.P3.PREMIUMV2' 'subscription' 'Not selected' ('Premium SSD v2 isn''t used: {0}.' -f $tierText) -Evidence $tierEvidence
        }
        else {
            $premiumV2 = $regionSkus | Where-Object { [string]$_.resourceType -eq 'disks' -and [string]$_.name -eq 'PremiumV2_LRS' } | Select-Object -First 1
            if ($premiumV2 -and (Test-DemoSkuZone -Sku $premiumV2 -Zone $zone)) {
                Add-Check 'PREFLIGHT.P3.PREMIUMV2' 'subscription' 'Pass' ('Premium SSD v2 is available in zone {0} of {1}; the data disks use it (ADR 0016, C10).' -f $zone, $location)
            }
            else {
                Add-Check 'PREFLIGHT.P3.PREMIUMV2' 'subscription' 'Fail' ('Premium SSD v2 is not available in zone {0} of {1}.' -f $zone, $location) -Remediation 'Pick a zone that offers Premium SSD v2, set dataDiskSku to E10 (or P10, an opt-in that can exceed the monthly ceiling), or set zone to null for regional VMs (ADR 0016).' -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/disks-deploy-premium-v2'
            }
        }
    }

    # Security types (ADR 0003). T1 Auto resolves from the image's features; a Trusted Launch host is warned about.
    $t1Security = Resolve-DemoT1SecurityType -Config $Config -SizeSku $skuByRole['T1']
    Add-Check 'PREFLIGHT.P3.SECURITYTYPE_T1' 'subscription' $t1Security.Status $t1Security.Message -Evidence $t1Security.Evidence -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/trusted-launch-faq'
    if ($Config['securityType']['t2Host'] -eq 'TrustedLaunch') {
        Add-Check 'PREFLIGHT.P3.SECURITYTYPE_T2HOST' 'subscription' 'Warning' 'The T2 host uses Trusted Launch, which is reported as incompatible with nested virtualization. If the host bootstrap reports that nested virtualization is unavailable, set securityType.t2Host to Standard (ADR 0003).' -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/trusted-launch'
    }
    else {
        Add-Check 'PREFLIGHT.P3.SECURITYTYPE_T2HOST' 'subscription' 'Pass' 'The T2 host uses the Standard security type for nested virtualization (ADR 0003).'
    }

    # T4 (Phase 24, ADR 0019): the region offers the configured size in its tier's edition (General Purpose for the D
    # sizes, Burstable for the B sizes) and the pinned PostgreSQL major version, read with 'az postgres flexible-server
    # list-skus' (Phase 28, brief item 10), or the documented Location Based Capabilities API when the Azure CLI can't
    # answer. When T4 doesn't exist yet, the fallback applies (since T4's 4-vCore default, 2026-11-04: Standard_D4ds_v5,
    # once more in another zone, Standard_D4ads_v5, then Standard_D2ds_v5 with autonomous tuning off after its cost check;
    # and since 2026-11-09 for a size t4SkuName sets: the size once more in another zone, then the next size Azure accepts,
    # cheapest first, Get-DemoT4FallbackOrder), so a size the region doesn't list isn't a Fail: the furthest step any check
    # found is where deploy.ps1 starts (PREFLIGHT.T4.FALLBACK's startSku). An existing server keeps its own size, or moves
    # to the default once (PREFLIGHT.T4.SIZE), or to the size t4SkuName names, so the fallback doesn't apply to it.
    # PREFLIGHT.T4.TUNING says whether the size T4 gets runs autonomous tuning.
    $t4On = Test-DemoT4Enabled -Config $Config
    # T4's size as an earlier run recorded it (#24, 2026-11-17): deploy.ps1 hands preflight a configuration whose record it
    # resolved already, but preflight.ps1 and validate.ps1 handed it the file's, so after a refused scale preflight announced
    # a scale that won't happen and priced Standard_D4ds_v5. One read of the resource group's tags, as deploy.ps1's; one
    # that can't be read keeps the file's configuration.
    if ($t4On -and -not ($Config.Contains('t4SkuSource') -and [string]$Config['t4SkuSource'])) {
        try {
            $Config = Resolve-DemoEffectiveConfig -Config $Config -State (Get-DemoDeploymentState -Config $Config) -TemplateRuns
        }
        catch {
            Write-DemoLog -Level Warning -Message ('T4''s recorded size couldn''t be read, so preflight checks the configured one: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        }
    }
    $t4Explicit = Test-DemoT4SkuExplicit -Config $Config
    $t4Exists = $false
    $t4ServerSku = ''
    $t4Scale = $false
    $t4Starts = [System.Collections.Generic.List[string]]::new()
    if ($t4On) {
        $postgres = Get-DemoPostgresSetting
        # One read: the server, when it exists, and its own size (Servers - Get). A size t4SkuName sets has the fallback for
        # a new server too (2026-11-09), so the server is read for it as well; an existing server keeps its own size without
        # t4SkuName, or moves to the size t4SkuName sets (#24, PREFLIGHT.T4.SIZE says so).
        $t4Current = Get-DemoT4State -Config $Config
        $t4Exists = [bool](Get-DemoMemberValue -InputObject $t4Current -Name 'Exists')
        # A server Azure is deleting (Dropping, the shell of a size it refused: 2026-11-09) has no size to keep.
        if ($t4Exists) {
            $t4ServerSku = Get-DemoT4ServerSku -Server (Get-DemoMemberValue -InputObject $t4Current -Name 'Server')
        }
        $t4Planned = Get-DemoT4SkuName -Config $Config
        $t4Default = Get-DemoT4DefaultSkuName -Config $Config
        # An existing server that no record keeps moves to the default at deploy.ps1's run (2026-11-04), and one whose size
        # t4SkuName sets to another size moves to it (#24).
        $t4Scale = $t4Exists -and [bool]$t4ServerSku -and $t4ServerSku -cne $t4Planned -and ($t4Explicit -or $t4Planned -ceq $t4Default)
        $t4Sku = if ($t4ServerSku -and -not $t4Scale) { $t4ServerSku } else { $t4Planned }
        $t4Tier = (Get-DemoT4SkuSpec -SkuName $t4Sku).Tier
        $t4Ladder = -not $t4Exists
        $t4Pinned = Get-DemoT4PinnedSku -Config $Config
        $t4Order = @(@(Get-DemoT4AskedSku -Config $Config) + @(Get-DemoT4FallbackOrder -Config $Config))
        if ($t4Ladder -and -not $t4Pinned -and $t4Sku -cin 'Standard_D4ads_v5', 'Standard_D2ds_v5') {
            # An earlier run's record (DbHubT4Size Standard_D4ads_v5 or Standard_D2ds_v5) for a server that wasn't created:
            # the fallback starts there, and its cost check below reports.
            $t4Starts.Add($t4Sku)
        }
        $capabilitySource = 'az postgres flexible-server list-skus'
        $listed = @(Invoke-Az -Arguments @('postgres', 'flexible-server', 'list-skus', '--location', $location, '--output', 'json') -Json -AllowFailure | Where-Object { $null -ne $_ })
        $capabilityItems = if ($listed.Count -eq 1 -and $null -ne (Get-DemoMemberValue -InputObject $listed[0] -Name 'value')) { Get-DemoMemberList -InputObject $listed[0] -Name 'value' } else { $listed }
        # Only an answer in the shape this check reads counts (the capability's supportedServerEditions); anything else
        # falls back to the REST API at the version config/versions.json pins.
        $capabilityItems = @($capabilityItems | Where-Object { $null -ne (Get-DemoMemberValue -InputObject $_ -Name 'supportedServerEditions') })
        if (@($capabilityItems).Count -eq 0) {
            $capabilitySource = 'Location Based Capabilities'
            $capabilityUrl = 'https://management.azure.com/subscriptions/{0}/providers/Microsoft.DBforPostgreSQL/locations/{1}/capabilities?api-version={2}' -f $subscriptionId, $location, $postgres['capabilitiesApiVersion']
            $capabilities = Invoke-Az -Arguments @('rest', '--method', 'get', '--url', $capabilityUrl, '--output', 'json') -Json -AllowFailure
            # Get-DemoMemberList returns its list as one object: assign it before piping.
            $capabilityItems = Get-DemoMemberList -InputObject $capabilities -Name 'value'
        }
        $capability = $capabilityItems | Select-Object -First 1
        $editions = Get-DemoMemberList -InputObject $capability -Name 'supportedServerEditions'
        $skusOf = {
            param([string] $Tier)
            $edition = $editions | Where-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'name') -eq $Tier } | Select-Object -First 1
            $skuItems = Get-DemoMemberList -InputObject $edition -Name 'supportedServerSkus'
            @($skuItems | ForEach-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'name') })
        }
        $offers = { param([string] $Sku) $Sku -in @(& $skusOf (Get-DemoT4SkuSpec -SkuName $Sku).Tier) }
        $skus = @(& $skusOf $t4Tier)
        $versionItems = Get-DemoMemberList -InputObject $capability -Name 'supportedServerVersions'
        $versions = @($versionItems | ForEach-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'name') })
        $t4Evidence = @{ sku = $t4Sku; tier = $t4Tier; majorVersion = [string]$postgres['majorVersion']; editionSkus = $skus; versions = $versions; source = $capabilitySource; explicit = $t4Explicit; exists = $t4Exists; startSku = '' }
        $capabilityDoc = 'https://learn.microsoft.com/cli/azure/postgres/flexible-server#az-postgres-flexible-server-list-skus'
        $versionOffered = [string]$postgres['majorVersion'] -in $versions
        if ($null -eq $capability) {
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Warning' ('The PostgreSQL flexible server sizes of {0} couldn''t be read, so T4''s size and version weren''t checked.' -f $location) -Evidence $t4Evidence -Remediation 'Run preflight again once Microsoft.DBforPostgreSQL is registered.' -DocUrl $capabilityDoc
        }
        elseif ($t4Exists -and $t4Scale) {
            $scaleStatus = if (& $offers $t4Sku) { 'Pass' } else { 'Warning' }
            # The default, or the size t4SkuName sets (#24).
            $scaleTo = if ($t4Explicit) { 'the size t4SkuName sets' } else { 'the default' }
            $scaleMessage = if ($scaleStatus -eq 'Pass') { 'T4 exists as {0}, and {1} offers {5} it moves to, {2} {3} ({4}; PREFLIGHT.T4.SIZE).' -f $t4ServerSku, $location, $t4Tier, $t4Sku, $capabilitySource, $scaleTo } elseif ($t4Explicit) { 'T4 exists as {0}, and {1} doesn''t list {5} it would move to, {2} {3} ({4}): deploy.ps1 tries the move anyway, because the list can lag (PREFLIGHT.T4.SIZE).' -f $t4ServerSku, $location, $t4Tier, $t4Sku, $capabilitySource, $scaleTo } else { 'T4 exists as {0}, and {1} doesn''t list {5} it would move to, {2} {3} ({4}): deploy.ps1 tries the scale, and if Azure refuses it, T4 keeps {0} (PREFLIGHT.T4.SIZE).' -f $t4ServerSku, $location, $t4Tier, $t4Sku, $capabilitySource, $scaleTo }
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' $scaleStatus $scaleMessage -Evidence $t4Evidence -Remediation $(if ($scaleStatus -eq 'Pass') { '' } else { ('To keep T4 as it is, set t4SkuName to {0}.' -f $t4ServerSku) }) -DocUrl $capabilityDoc
        }
        elseif ($t4Exists -and -not $t4Explicit) {
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Pass' ('T4 exists as {0} {1}, and deploy.ps1 keeps its size, so the sizes {2} lists matter only for a new server.' -f $t4Tier, $t4Sku, $location) -Evidence $t4Evidence -DocUrl $capabilityDoc
        }
        elseif ((& $offers $t4Sku) -and $versionOffered) {
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Pass' ('{0} offers T4''s {1} {2} and PostgreSQL {3} ({4}).' -f $location, $t4Tier, $t4Sku, $postgres['majorVersion'], $capabilitySource) -Evidence $t4Evidence -DocUrl $capabilityDoc
        }
        elseif ($t4Ladder -and $versionOffered -and $t4Pinned) {
            # A size t4SkuName sets that the region doesn't list (2026-11-09, user-directed): deploy.ps1 starts at the next size
            # in its fallback order that the region lists, or tries them all when it lists none (the list can lag).
            $next = @($t4Order | Select-Object -Skip ([array]::IndexOf([string[]]$t4Order, $t4Sku) + 1) | Where-Object { & $offers $_ }) | Select-Object -First 1
            $start = if ($next) { [string]$next } else { '' }
            $t4Evidence['startSku'] = $start
            $t4Starts.Add($start)
            $startText = if ($start) { 'so deploy.ps1 creates T4 as {0}, the next size the region lists in the fallback''s order, cheapest first; a Warning then names the size and both monthly estimates, and later runs keep it' -f $start } else { 'nor any other size the fallback tries ({0}). T4 is part of every deployment, so deploy.ps1 tries them anyway, and if Azure refuses them all, the run ends NOT DONE with the fix' -f (@($t4Order | Select-Object -Skip 1) -join ', ') }
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Warning' ('{0} doesn''t list {1}, the size t4SkuName sets, {2}.' -f $location, $t4Sku, $startText) -Evidence $t4Evidence -Remediation $(if ($start) { 'Nothing to do: T4 is part of every deployment, and the fallback chooses its size.' } else { 'Pick a region that offers one of them, or ask for access with a Region access request (Learn: Resolve capacity errors).' }) -DocUrl $capabilityDoc
        }
        elseif ($t4Ladder -and $versionOffered) {
            # The fallback's next sizes after this one, in its order; the first one the region lists is where it starts.
            $steps = @('Standard_D4ds_v5', 'Standard_D4ads_v5', 'Standard_D2ds_v5')
            $next = @($steps | Select-Object -Skip ([array]::IndexOf($steps, $t4Sku) + 1) | Where-Object { & $offers $_ }) | Select-Object -First 1
            # 2026-11-09 (user-directed): T4 is part of every deployment, so a region that lists none of the fallback's sizes
            # still gets every size tried (the list can lag); only Azure's refusal of them all ends the run NOT DONE.
            $start = if ($next) { [string]$next } else { '' }
            $t4Evidence['startSku'] = $start
            $t4Starts.Add($start)
            switch ($start) {
                'Standard_D4ads_v5' {
                    Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Warning' ('{0} doesn''t list T4''s default Standard_D4ds_v5, so deploy.ps1 starts with Standard_D4ads_v5, General Purpose with 4 vCores too, so autonomous tuning stays on (estimate-cost.ps1 prices it).' -f $location) -Evidence $t4Evidence -Remediation 'Nothing to do. To choose T4''s size yourself, set t4SkuName.' -DocUrl $capabilityDoc
                }
                'Standard_D2ds_v5' {
                    Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Warning' ('{0} lists neither of T4''s 4-vCore sizes (Standard_D4ds_v5, Standard_D4ads_v5), so deploy.ps1 goes to the 2-vCore fallback, Standard_D2ds_v5, with autonomous tuning off (PREFLIGHT.T4.FALLBACK gives its price).' -f $location) -Evidence $t4Evidence -Remediation 'Nothing to do: PREFLIGHT.T4.FALLBACK gives its price and worst case. To choose T4''s size yourself, set t4SkuName.' -DocUrl $capabilityDoc
                }
                default {
                    Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Warning' ('{0} lists none of the sizes T4''s fallback tries (Standard_D4ds_v5, Standard_D4ads_v5, Standard_D2ds_v5). T4 is part of every deployment, so deploy.ps1 tries them anyway, and if Azure refuses them all, the run ends NOT DONE with the fix.' -f $location) -Evidence $t4Evidence -Remediation 'Pick a region that offers one of them, ask for access with a Region access request (Learn: Resolve capacity errors), or set t4SkuName to a size the region offers.' -DocUrl $capabilityDoc
                }
            }
        }
        else {
            Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Fail' ('{0} doesn''t offer T4''s {1} {2} with PostgreSQL {3}.' -f $location, $t4Tier, $t4Sku, $postgres['majorVersion']) -Evidence $t4Evidence -Remediation 'Pick a region that offers it, or set t4SkuName to a size the region offers (Phase 24, ADR 0019). T4 is part of every deployment.' -DocUrl 'https://learn.microsoft.com/azure/postgresql/compute-storage/concepts-compute'
        }
        # The capability list doesn't show a size that's temporarily unavailable: Azure refused B1ms with
        # SkuNotAvailable on 2026-10-26 while the list included it. A refusal on record for this size and zone is a
        # Warning, since T4 is part of every deployment (2026-11-09): for a size t4SkuName sets, deploy.ps1 tries it
        # again, then its fallback; otherwise the fallback starts one step on, Standard_D4ds_v5 to Standard_D4ads_v5,
        # Standard_D4ads_v5 to Standard_D2ds_v5 (after its cost check), and after Standard_D2ds_v5, every size again
        # from the default. The retry in another zone happens only in deploy.ps1, right after a refusal. A refusal over the
        # subscription's vCore quota (F37, 2026-11-22) counts the same, with no zone to try: a quota is the region's.
        if (-not $t4Exists) {
            $refused = Get-DemoT4CreateFailure -Config $Config
            if ($null -ne $refused -and $refused.Sku -eq $t4Sku) {
                $t4Zone = Get-DemoT4AvailabilityZone -Config $Config
                $refusedQuota = $null -ne (Get-DemoMemberValue -InputObject $refused -Name 'Quota')
                $refusedWhy = Format-DemoT4RefusalReason -Failure $refused
                $otherZone = $t4Zone -and $t4Zone -ne $refused.Zone -and -not $refusedQuota
                if (-not $otherZone -and $t4Ladder -and $t4Pinned) {
                    # A size t4SkuName sets that Azure refused on record (2026-11-09, user-directed): deploy.ps1 tries it again,
                    # since Azure's regional capacity changes, and then its fallback; a size after it in the order (a record's)
                    # moves the start one step on, as without t4SkuName.
                    $start = if ($t4Sku -ceq $t4Pinned) { '' } else { Get-DemoT4NextSku -Config $Config -Current $t4Sku }
                    $t4Starts.Add($start)
                    $then = if ($start) { 'starts at {0}, the next size in the fallback''s order' -f $start } elseif ($refusedQuota) { 'tries it again, since room in the quota can come back, and then the next size Azure accepts, cheapest first ({0})' -f (@($t4Order | Select-Object -Skip 1) -join ', ') } else { 'tries it again, since Azure''s regional capacity changes, once more in another zone the region lists, and then the next size Azure accepts, cheapest first ({0})' -f (@($t4Order | Select-Object -Skip 1) -join ', ') }
                    $results.Add((New-DemoResult -CheckId 'PREFLIGHT.T4.SKU' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message ('Azure refused T4''s {0} at {1} ({3}), so deploy.ps1 {2}. A Warning names the size T4 gets and both monthly estimates.' -f $t4Sku, $refused.TimeUtc, $then, $refusedWhy) -Evidence ([ordered]@{ refusedSku = $refused.Sku; refusedUtc = $refused.TimeUtc; startSku = $start; pinnedSku = $t4Pinned }) -Remediation 'Nothing to do: T4 is part of every deployment, and the fallback chooses its size.' -DocUrl 'https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors'))
                }
                elseif (-not $otherZone -and $t4Ladder) {
                    # The last size refused: every run tries the sizes again from the default (2026-11-09, T4 is required).
                    $start = switch ($t4Sku) { 'Standard_D4ds_v5' { 'Standard_D4ads_v5' } 'Standard_D4ads_v5' { 'Standard_D2ds_v5' } default { '' } }
                    $t4Starts.Add($start)
                    $what = switch ($start) {
                        'Standard_D4ads_v5' { 'starts with Standard_D4ads_v5, General Purpose with 4 vCores too' }
                        'Standard_D2ds_v5' { 'goes to the 2-vCore fallback, Standard_D2ds_v5, with autonomous tuning off (PREFLIGHT.T4.FALLBACK gives its price)' }
                        default { 'tries every size again from the default, because T4 is part of every deployment and Azure''s regional capacity changes; if Azure refuses them all, the run ends NOT DONE with the fix' }
                    }
                    $lastFix = if ($refusedQuota) { 'If Azure keeps refusing them over the quota: {0}' -f (Get-DemoT4QuotaRemediation -Location $location) } else { 'If Azure keeps refusing them, ask for access with a Region access request (Learn: Resolve capacity errors), or set t4SkuName to a size Azure offers you here.' }
                    $results.Add((New-DemoResult -CheckId 'PREFLIGHT.T4.SKU' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message ('Azure refused T4''s {0} at {1} ({3}), so deploy.ps1 {2}.' -f $t4Sku, $refused.TimeUtc, $what, $refusedWhy) -Evidence ([ordered]@{ refusedSku = $refused.Sku; refusedUtc = $refused.TimeUtc; startSku = $start }) -Remediation $(if (-not $start) { $lastFix } else { 'Nothing to do. To choose T4''s size yourself, set t4SkuName.' }) -DocUrl 'https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors'))
                }
                else {
                    $skuStatus = if ($otherZone) { 'Warning' } else { 'Fail' }
                    $results.Add((New-DemoT4SkuFailureResult -CheckId 'PREFLIGHT.T4.SKU' -Failure $refused -Status $skuStatus -NextZone $t4Zone))
                }
            }
        }
    }
    else {
        Add-Check 'PREFLIGHT.T4.CAPABILITY' 'T4' 'Not selected' 'T4 is off in this configuration (t4Enabled is false).'
    }
    $t4Start = if ($t4On) { Select-DemoT4StartSku -Sku $t4Starts.ToArray() -Order ([string[]]@(@('') + @(Get-DemoT4FallbackOrder -Config $Config))) } else { '' }
    if ($t4On) {
        # The one-time move of an existing T4 to the default (2026-11-04), and whether the size T4 gets runs autonomous
        # tuning: the configured or recorded size, the server's own, or where the fallback starts.
        if ($t4Scale) {
            $results.Add((New-DemoT4SizeResult -CheckPrefix PREFLIGHT -ServerSku $t4ServerSku -SkuName $t4Sku -Outcome Scale -Explicit:$t4Explicit))
        }
        $tuningSku = if ($t4Start) { $t4Start } else { $t4Sku }
        $tuningWhy = if ($t4Start -and $t4Pinned) { 'deploy.ps1''s fallback starts at {0} because {1}, the size t4SkuName sets, is ruled out here (PREFLIGHT.T4.CAPABILITY or PREFLIGHT.T4.SKU).' -f $t4Start, $t4Pinned } elseif ($t4Start -eq 'Standard_D2ds_v5') { 'deploy.ps1''s fallback uses Standard_D2ds_v5 because the 4-vCore sizes are ruled out here (PREFLIGHT.T4.CAPABILITY or PREFLIGHT.T4.SKU).' } elseif ($t4Explicit) { ('t4SkuName sets {0}.' -f $tuningSku) } else { '' }
        $results.Add((New-DemoT4TuningResult -Config $Config -SkuName $tuningSku -Why $tuningWhy -CheckPrefix PREFLIGHT))
        # T4's read replica (2026-11-13, ADR 0025), on the size T4 gets: a Burstable size has none (Not supported, with the fix).
        $replicaCheck = New-DemoT4ReplicaPreflightResult -SkuName $tuningSku
        # The subscription's vCore usage for Azure Database for PostgreSQL in the region, for diagnosis only (F37,
        # 2026-11-22): Azure didn't enforce it as reported, so it's logged and kept in this check's evidence, redacted as
        # New-DemoResult does, and never judged; a refusal at creation moves the size fallback on, and says so.
        try {
            $quotaLine = Format-DemoPostgresQuotaUsageText -Usage (Read-DemoPostgresQuotaUsage -Config $Config) -SkuName $tuningSku -Location $location
            Write-DemoLog -Message $quotaLine.Text
            if ($replicaCheck.evidence -is [System.Collections.IDictionary]) {
                $replicaCheck.evidence['quotaUsage'] = (Protect-DemoText -Text ($quotaLine.Evidence | ConvertTo-Json -Depth 4 -Compress)) | ConvertFrom-Json -AsHashtable
            }
        }
        catch {
            Write-DemoLog -Message ('For diagnosis only: Azure Database for PostgreSQL flexible server''s vCore usage in {0} couldn''t be read: {1}' -f $location, (Protect-DemoText -Text $_.Exception.Message))
        }
        $results.Add($replicaCheck)
    }
    else {
        $results.Add((New-DemoT4TuningResult -Config $Config -CheckPrefix PREFLIGHT))
    }

    # T2 mode (ADR 0006). The evaluation-only fallback is opt-in, and everything about it is labeled. The Jumpstart image
    # is a Hyper-V guest disk, so it needs the nested host; an existing guest's source is checked on the host itself
    # (its GuestSource step), which refuses a mode the guest wasn't made for.
    $installMode = if ([string]$Config['t2SqlInstallMode']) { [string]$Config['t2SqlInstallMode'] } else { 'JumpstartImage' }
    if ([string]$Config['t2Mode'] -eq 'EvaluationOnlyAzureVm' -and $installMode -eq 'JumpstartImage') {
        # 2026-11-09: no SQL Server setup wizard anywhere, so the fix names only the unattended modes this VM runs. An older
        # configuration's PaygWizard (its default before 2026-11-05) runs as JumpstartImage, which it can't.
        $unattended = 'Set t2SqlInstallMode to ProductKey (your own SQL Server Standard product key, prerequisite P10) or Developer (T2 in Database Hub''s Estate only); both install unattended on the evaluation-only Azure VM (ADR 0006).'
        if ((Get-DemoT2InstallModeSource -Config $Config) -eq 'legacy') {
            Add-Check 'PREFLIGHT.T2.MODE' 'T2' 'Fail' 't2SqlInstallMode PaygWizard in your configuration is retired: the one-click deployment has no SQL Server setup wizard, so it runs as JumpstartImage, and Arc Jumpstart''s image is a Hyper-V guest disk, which t2Mode EvaluationOnlyAzureVm can''t use: it makes T2 an Azure VM.' -Remediation $unattended -DocUrl 'https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine'
        }
        else {
            Add-Check 'PREFLIGHT.T2.MODE' 'T2' 'Fail' 't2SqlInstallMode JumpstartImage needs the nested Hyper-V host: Arc Jumpstart''s image is a Hyper-V guest disk, but t2Mode EvaluationOnlyAzureVm makes T2 an Azure VM.' -Remediation ($unattended + ' Or, to keep Arc Jumpstart''s image, use t2Mode Nested with a nested-virtualization size.') -DocUrl 'https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine'
        }
    }
    elseif ([string]$Config['t2Mode'] -eq 'EvaluationOnlyAzureVm') {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.T2.MODE' -Area 'preflight' -Target 'T2' -Status 'Warning' -Message 't2Mode is EvaluationOnlyAzureVm: T2 is the Azure VM arcsql01, onboarded to Azure Arc with Microsoft''s evaluation procedure, which is for evaluation and testing only. Use it only when the nested-virtualization checks fail (ADR 0006).' -Remediation 'Set t2Mode to Nested when a nested-virtualization size is available.' -DocUrl 'https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine' -EvaluationOnly))
    }
    elseif ($installMode -eq 'JumpstartImage') {
        Add-Check 'PREFLIGHT.T2.MODE' 'T2' 'Pass' 'T2 is the nested Hyper-V guest arcsql01 on archost01 (t2Mode Nested), made from Arc Jumpstart''s prebuilt SQL Server 2022 Standard guest (t2SqlInstallMode JumpstartImage): no T2 step needs a person (ADR 0006).'
    }
    else {
        Add-Check 'PREFLIGHT.T2.MODE' 'T2' 'Pass' 'T2 is the nested Hyper-V guest arcsql01 on archost01 (t2Mode Nested, ADR 0006).'
    }

    # Azure Hybrid Benefit fails closed without the entitlement attestation (ADR 0006, C6).
    $hybrid = $Config['hybridBenefit']
    if (-not ($hybrid['windows'] -or $hybrid['sql'])) {
        Add-Check 'PREFLIGHT.C6.HYBRIDBENEFIT' 'subscription' 'Not selected' 'Azure Hybrid Benefit is off.'
    }
    elseif ($hybrid['entitlementAttested']) {
        Add-Check 'PREFLIGHT.C6.HYBRIDBENEFIT' 'subscription' 'Pass' 'Azure Hybrid Benefit is on, and the entitlement is attested.'
    }
    else {
        Add-Check 'PREFLIGHT.C6.HYBRIDBENEFIT' 'subscription' 'Fail' 'Azure Hybrid Benefit is requested, but hybridBenefit.entitlementAttested is false.' -Remediation 'Set hybridBenefit.entitlementAttested to true only if you hold the licenses, or turn the benefit off (ADR 0006).' -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/windows/hybrid-use-benefit-licensing'
    }

    $usage = @(Invoke-Az -Arguments @('vm', 'list-usage', '--location', $location) -Json)
    $needed = @{}
    foreach ($request in $vmRequests) {
        $needed[$request.Family] = [int]$needed[$request.Family] + $request.Vcpus
    }
    $needed['cores'] = ($vmRequests | Measure-Object -Property Vcpus -Sum).Sum
    $short = foreach ($family in $needed.Keys) {
        $row = $usage | Where-Object { $_.name.value -eq $family } | Select-Object -First 1
        if (-not $row -or ([int]$row.limit - [int]$row.currentValue) -lt $needed[$family]) {
            '{0} (need {1}, available {2})' -f $family, $needed[$family], $(if ($row) { [int]$row.limit - [int]$row.currentValue } else { 0 })
        }
    }
    if (@($short).Count -eq 0) {
        Add-Check 'PREFLIGHT.P3.QUOTA' 'subscription' 'Pass' ('vCPU quota in {0} covers the {1} profile.' -f $location, $Config['profile'])
    }
    else {
        Add-Check 'PREFLIGHT.P3.QUOTA' 'subscription' 'Fail' ('Not enough vCPU quota in {0}: {1}.' -f $location, ($short -join '; ')) -Remediation 'Request a quota increase, or choose a smaller profile or another region.' -DocUrl 'https://learn.microsoft.com/azure/quotas/per-vm-quota-requests'
    }

    $networkUsage = @(Invoke-Az -Arguments @('network', 'list-usages', '--location', $location) -Json)
    $ipRow = $networkUsage | Where-Object { $_.name.value -eq 'PublicIPAddresses' } | Select-Object -First 1
    if ($ipRow -and ([int]$ipRow.limit - [int]$ipRow.currentValue) -ge 1) {
        Add-Check 'PREFLIGHT.P3.PUBLICIP' 'subscription' 'Pass' 'Public IP quota allows on-demand Bastion (the PaygWizard guided stop, or optional interactive access).'
    }
    elseif ($installMode -eq 'PaygWizard') {
        Add-Check 'PREFLIGHT.P3.PUBLICIP' 'subscription' 'Warning' 'No public IP quota is left, so on-demand Bastion, which the PaygWizard guided stop needs, cannot be created.' -Remediation 'Request a public IP quota increase, or choose t2SqlInstallMode JumpstartImage, which needs no Bastion.'
    }
    else {
        Add-Check 'PREFLIGHT.P3.PUBLICIP' 'subscription' 'Warning' 'No public IP quota is left, so optional on-demand Bastion cannot be created; the deployment itself doesn''t need it.' -Remediation 'Request a public IP quota increase if you need interactive access.'
    }

    # The Azure Automation accounts this deployment adds, the session control's and the nightly safety stop's (F30,
    # 2026-11-22): a new deployment whose accounts don't fit the subscription's quota in the region stops here, before
    # anything is created; an update never does.
    try {
        $results.Add((Get-DemoAutomationAccountQuotaResult -Config $Config))
    }
    catch {
        Add-Check 'PREFLIGHT.P3.AUTOMATION' 'subscription' 'Warning' ('Whether this deployment''s Azure Automation accounts fit the subscription''s quota in {0} couldn''t be checked: {1}' -f $location, (Protect-DemoText -Text $_.Exception.Message)) -Remediation 'Nothing to do now. If Azure refuses one, DEPLOY.CONTROL or SAFETYSTOP.RESOURCES says so, with the fix.' -DocUrl 'https://learn.microsoft.com/azure/azure-resource-manager/management/azure-subscription-service-limits#automation-limits'
    }

    # P4 and P5: Fabric. P4 (Phase 28 live finding, 2026-10-30): the Hub setting is read through the Fabric admin API,
    # which needs a Fabric administrator; for anyone else it's a reminder to confirm it, which never stops the run or
    # keeps it from DONE, and only a setting read as disabled does. P5 (Phase 26a, ADR 0021): the workspace and the
    # lakehouse by name, read-only; preflight never creates them.
    $results.Add((Test-DemoFabricHubSetting -Config $Config -CheckId 'PREFLIGHT.P4.HUBSETTING'))
    $fabricCheck = Test-DemoFabricResolution -Config $Config
    $results.Add($fabricCheck.Result)
    # 2026-11-19: the workspace P5 found, when another demo environment records it and this one doesn't, is a Fail here,
    # before anything is created, so a second environment never puts its items in another's workspace
    # (DEPLOY.FABRIC.SHARED, Get-DemoFabricSharedResult); one this environment shares already is a Warning, and its update
    # goes on. Nothing when the workspace is nobody else's or doesn't exist yet.
    $sharedCheck = Get-DemoFabricSharedResult -Config $Config -WorkspaceId ([string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $fabricCheck.Result -Name 'evidence') -Name 'workspaceId'))
    if ($null -ne $sharedCheck) {
        $results.Add($sharedCheck)
    }
    # P11 (optional): Power BI viewer licenses are assumed since 2026-11-14 (the user), so it's Not selected and reads
    # nothing; it used to warn on every deployment below F64.
    $results.Add((Test-DemoFabricViewerLicense -Config $fabricCheck.Config))
    # P12 and P13 (2026-11-05): the tenant settings the Insights app needs, which is part of every deployment but never
    # blocks it; read through the Fabric admin API, and never more than a Warning.
    $results.Add((Test-DemoFabricAppTenantSetting -Config $Config))

    # P6: the T3 admin group exists and the caller owns it. Microsoft Graph is read with a token verified for
    # the configured tenant; 'az ad' would answer for the Azure CLI's default account, which can be in another
    # tenant. The caller's object ID comes from the subscription guard's verified token.
    $groupId = [string]$Config['t3AdminGroupObjectId']
    $groupDisplayName = ''
    $graph = 'https://graph.microsoft.com/v1.0'
    $groupRead = Invoke-DemoRestRequest -SubscriptionId $subscriptionId -Method 'GET' -Uri ('{0}/groups/{1}?$select=id,displayName' -f $graph, $groupId)
    $group = if ($groupRead.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$groupRead.StdOut)) { [string]$groupRead.StdOut | ConvertFrom-Json -Depth 8 } else { $null }
    if (-not $group) {
        # Only a group Graph says isn't there needs a new one. A token Graph refused (live, 2026-11-16: HTTP 401, Continuous
        # Access Evaluation's "InteractionRequired ... TokenCreatedWithOutdatedPolicies" after the tenant's sign-in policies
        # changed) needs a new sign-in; following "create a group" there would change a working configuration.
        if ($groupRead.StatusCode -eq 404) {
            Add-Check 'PREFLIGHT.P6.GROUP' 'tenant' 'Fail' "The T3 admin group $groupId was not found in the configured tenant." -Remediation 'Create an Entra security group you own in the demo tenant and set t3AdminGroupObjectId (prerequisite P6).' -DocUrl 'https://learn.microsoft.com/graph/api/group-get'
        }
        elseif ($groupRead.StatusCode -eq 401 -or [string](Get-DemoMemberValue -InputObject $groupRead -Name 'Challenge')) {
            Add-Check 'PREFLIGHT.P6.GROUP' 'tenant' 'Fail' ('The T3 admin group {0} could not be read: Microsoft Graph refused the Azure CLI''s sign-in and asks for a new one ({1}).' -f $groupId, ([string]$groupRead.StdErr).Trim()) -Remediation 'Sign in again yourself: az login (az login --use-device-code in a codespace), for the demo''s tenant. Then run the script again; nothing in the configuration changes.' -DocUrl 'https://learn.microsoft.com/entra/identity-platform/claims-challenge'
        }
        else {
            Add-Check 'PREFLIGHT.P6.GROUP' 'tenant' 'Fail' ('The T3 admin group {0} could not be read from Microsoft Graph ({1}).' -f $groupId, ([string]$groupRead.StdErr).Trim()) -Remediation 'Check that you can read the group in the demo tenant, then run the script again. Only if it doesn''t exist, create an Entra security group you own and set t3AdminGroupObjectId (prerequisite P6).' -DocUrl 'https://learn.microsoft.com/graph/api/group-get'
        }
    }
    else {
        $groupDisplayName = [string](Get-DemoMemberValue -InputObject $group -Name 'displayName')
        $callerId = (Get-DemoCallerIdentity -SubscriptionId $subscriptionId).ObjectId
        $ownersRead = Invoke-DemoRestRequest -SubscriptionId $subscriptionId -Method 'GET' -Uri ('{0}/groups/{1}/owners?$select=id' -f $graph, $groupId)
        $owners = if ($ownersRead.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$ownersRead.StdOut)) { @(Get-DemoMemberValue -InputObject ([string]$ownersRead.StdOut | ConvertFrom-Json -Depth 8) -Name 'value') } else { @() }
        $ownerIds = @($owners | Where-Object { $_ } | ForEach-Object { ([string](Get-DemoMemberValue -InputObject $_ -Name 'id')).ToLowerInvariant() })
        if ($callerId -and $ownerIds -contains $callerId) {
            Add-Check 'PREFLIGHT.P6.GROUP' 'tenant' 'Pass' 'The caller owns the T3 admin group, so T1 can configure T3 automatically.' -Evidence @{ groupDisplayName = $groupDisplayName }
        }
        else {
            Add-Check 'PREFLIGHT.P6.GROUP' 'tenant' 'Warning' 'The caller does not own the T3 admin group, so T1 cannot be added to it automatically. The fallback is the interactive T-SQL step (ADR 0008).' -Remediation 'Ask a group owner to add you as an owner, or plan for the fallback.' -Evidence @{ groupDisplayName = $groupDisplayName }
        }
    }

    # Policy inventory: read-only; resolves networkMode auto and reports conflicts. Phase 28: with networkMode private it
    # resolves nothing the template needs, so -DeferPolicyInventory leaves it to deploy.ps1, which runs it alongside the
    # template; the what-if below still catches a policy that denies part of the deployment. Never with public (review
    # finding 7): a Modify policy that turns SQL public access off isn't a denial the what-if sees, and its conflict
    # (PREFLIGHT.POLICY.SQLPUBLIC Fail) must stop the run before anything is created.
    $configuredNetworkMode = if ($Config['networkMode']) { [string]$Config['networkMode'] } else { 'auto' }
    $network = $null
    # T5 (2026-11-21, ADR 0027): without a complete inventory, a new T5 keeps its private endpoint, which works under any
    # policy (PREFLIGHT.POLICY.COSMOSPUBLIC, Get-DemoT5PolicyAccess).
    $addT5Unread = {
        param([string] $Mode, [string] $Why, [switch] $Deferred)
        if (Test-DemoT5Enabled -Config $Config) {
            $t5Access = Get-DemoT5PolicyAccess -NetworkMode $Mode -NotRead -Why $Why
            $t5Evidence = @{ privateEndpointRequired = $t5Access.Required; reason = $t5Access.Reason; policies = @(); complete = $false }
            if ($Deferred) {
                # The deferred inventory's own result replaces it at the end of the run (ParallelDeployment's $applyPolicy).
                $t5Evidence['deferred'] = $true
            }
            Add-Check 'PREFLIGHT.POLICY.COSMOSPUBLIC' 'subscription' $t5Access.Status $t5Access.Message -Evidence $t5Evidence -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['privateEndpoint'])
        }
    }
    if ($DeferPolicyInventory -and -not $SkipPolicyInventory -and $configuredNetworkMode -eq 'private') {
        $network = Resolve-DemoNetworkMode -ConfiguredMode $configuredNetworkMode -PolicyUnknown
        Add-Check 'PREFLIGHT.POLICY.INVENTORY' 'subscription' 'Not selected' ('Deferred: networkMode is {0}, so the policy inventory resolves nothing the template needs. deploy.ps1 runs it alongside the template and adds its results at the end; the what-if check below catches policy denials before anything is created.' -f $configuredNetworkMode) -Evidence @{ deferred = $true }
        Add-Check 'PREFLIGHT.POLICY.SQLPUBLIC' 'subscription' 'Not selected' ('networkMode is {0}, as configured; the deferred policy inventory reports any conflict at the end of the run.' -f $configuredNetworkMode) -Evidence @{ configuredNetworkMode = $configuredNetworkMode; effectiveNetworkMode = $configuredNetworkMode; assumed = $false; policies = @(); deferred = $true }
        & $addT5Unread 'private' 'deferred to the end of the run' -Deferred
    }
    elseif ($SkipPolicyInventory) {
        $network = Resolve-DemoNetworkMode -ConfiguredMode $configuredNetworkMode -PolicyUnknown
        $assumption = if ($network.Assumed) { ' (private works under any policy)' } else { '' }
        Add-Check 'PREFLIGHT.POLICY.INVENTORY' 'subscription' 'Not selected' 'The policy inventory was skipped (-SkipPolicyInventory). The what-if check still catches policy denials.'
        Add-Check 'PREFLIGHT.POLICY.SQLPUBLIC' 'subscription' 'Not selected' ('Without the policy inventory, networkMode {0} resolves to {1}{2}.' -f $network.ConfiguredMode, $network.EffectiveMode, $assumption) -Evidence @{ configuredNetworkMode = $network.ConfiguredMode; effectiveNetworkMode = $network.EffectiveMode; assumed = $network.Assumed; policies = @() }
        & $addT5Unread $network.EffectiveMode '-SkipPolicyInventory'
    }
    else {
        try {
            $policy = Get-DemoPolicyConstraint -Config $Config -CacheHours $PolicyCacheHours
            foreach ($result in $policy.Results) {
                $results.Add($result)
            }
            $network = $policy.NetworkMode
        }
        catch {
            $network = Resolve-DemoNetworkMode -ConfiguredMode $configuredNetworkMode -PolicyUnknown
            Add-Check 'PREFLIGHT.POLICY.INVENTORY' 'subscription' 'Warning' ('The policy inventory failed ({0}). The what-if check still catches policy denials.' -f $_.Exception.Message.TrimEnd('.'))
            Add-Check 'PREFLIGHT.POLICY.SQLPUBLIC' 'subscription' $network.Status $network.Message -Evidence @{ configuredNetworkMode = $network.ConfiguredMode; effectiveNetworkMode = $network.EffectiveMode; assumed = $network.Assumed; policies = @() } -Remediation $network.Remediation
            & $addT5Unread $network.EffectiveMode 'the inventory failed'
        }
    }
    $effectiveNetworkMode = $network.EffectiveMode

    # T3 free offer: read-only; decides whether T3 uses the Azure SQL Database free offer (ADR 0016, C7). It runs
    # before the what-if, which needs the result.
    $freeOfferDoc = 'https://learn.microsoft.com/azure/azure-sql/database/free-offer'
    try {
        $freeOffer = Get-DemoT3FreeOfferStatus -Config $Config
        $results.Add($freeOffer.Result)
        $t3UseFreeLimit = [bool]$freeOffer.UseFreeLimit
    }
    catch {
        $t3UseFreeLimit = [string]$Config['t3FreeOffer'] -ne 'off'
        Add-Check 'PREFLIGHT.T3.FREEOFFER' 'T3' 'Warning' ('The free-offer check failed ({0}). T3 tries the free offer, and the deployment falls back to regular serverless if Azure rejects it.' -f $_.Exception.Message.TrimEnd('.')) -Evidence @{ useFreeLimit = $t3UseFreeLimit } -DocUrl $freeOfferDoc
    }

    # Policy: what-if of the subscription deployment. No resources change. T5's network as the template step decides it
    # (2026-11-21, ADR 0027; the review of fae05b4, 2026-11-22), from the account and the policies read above
    # (PREFLIGHT.POLICY.COSMOSPUBLIC): the what-if checks the T5 this run deploys, and the estimate below prices its endpoint
    # and DNS zone only when it's kept. $null, T5 off or not known, is the endpoint, the template's default.
    $t5PolicyCheck = $results | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'PREFLIGHT.POLICY.COSMOSPUBLIC' } | Select-Object -First 1
    # T5's account, read once (2026-11-22): what the template step keeps or creates, and whether the account is public now, so
    # the what-if keeps snet-sqlvm's Azure Cosmos DB service endpoint while it moves, as the template step does
    # (Test-DemoT5WasPublic). A read that fails leaves both to their own fallbacks.
    $t5Account = $null
    if (Test-DemoT5Enabled -Config $Config) {
        try {
            $t5Account = Get-DemoT5State -Config $Config
        }
        catch {
            $t5Account = $null
        }
    }
    $t5PrivateEndpoint = Get-DemoT5PrivateEndpointStatus -Config $Config -NetworkMode $effectiveNetworkMode -Policy $(if ($null -ne $t5PolicyCheck) { $t5PolicyCheck.evidence } else { $null }) -AccountState $t5Account
    $t5WasPublic = Test-DemoT5WasPublic -Config $Config -AccountState $t5Account
    if ($SkipWhatIf) {
        Add-Check 'PREFLIGHT.POLICY.WHATIF' 'subscription' 'Not selected' 'The what-if policy check was skipped.'
    }
    else {
        # VMs that already exist keep their osProfile out of the template (ADR 0001). A VM that would be created
        # needs an administrator password even for what-if, so a throwaway one is generated in memory,
        # registered for redaction, and never used to create anything.
        $resourceGroupName = 'rg-{0}-{1}' -f $Config['prefix'], $Config['environment']
        $listed = Invoke-Az -Arguments @('vm', 'list', '--resource-group', $resourceGroupName, '--query', '[].name') -Json -AllowFailure
        $existingVms = @(@($listed) | Where-Object { $_ -is [string] -and $_ -in @('sqlvm01', 'archost01', 'arcsql01') })
        $runWhatIf = {
            param([bool] $T5Private)
            $parametersPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('dbhub-preflight-{0}.json' -f [guid]::NewGuid())
            try {
                # The same budget start date the deployment sends: the budget's own, which Azure never changes (Phase 28 live
                # finding, 2026-11-02).
                $whatIfParameters = @{ Config = $Config; NetworkMode = $effectiveNetworkMode; ExistingVmName = $existingVms; T1SecurityType = $t1Security.SecurityType; T3UseFreeLimit = $t3UseFreeLimit; T3AdminGroupDisplayName = $groupDisplayName; T5PrivateAccess = $T5Private; T5WasPublic = $t5WasPublic }
                $budgetStart = Get-DemoBudgetStartDate -Config $Config
                if ($budgetStart) {
                    $whatIfParameters['BudgetStartDate'] = $budgetStart
                }
                # Written and deleted under deploy.ps1 -WhatIf too (2026-11-30): the what-if's own temporary file, which an
                # inherited -WhatIf skipped, so the what-if had no parameters and failed.
                Get-DemoDeploymentParameter @whatIfParameters | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $parametersPath -Encoding utf8NoBOM -WhatIf:$false -Confirm:$false
                $template = Join-Path -Path $script:RepoRoot -ChildPath 'infra/main.bicep'
                $arguments = [System.Collections.Generic.List[string]]::new([string[]]@('deployment', 'sub', 'what-if', '--location', $location, '--name', ('preflight-{0}-{1}' -f $Config['prefix'], $Config['environment']), '--template-file', $template, '--parameters', "@$parametersPath"))
                if ($existingVms.Count -lt 2) {
                    $throwaway = [System.Net.NetworkCredential]::new('', (New-DemoAdminPassword)).Password
                    $arguments.AddRange([string[]]@('--parameters', "adminPassword=$throwaway"))
                }
                $arguments.AddRange([string[]]@('--no-pretty-print', '--output', 'json'))
                Invoke-Az -Arguments $arguments.ToArray() -AllowFailure
            }
            finally {
                Remove-Item -LiteralPath $parametersPath -Force -WhatIf:$false -Confirm:$false -ErrorAction SilentlyContinue
            }
        }
        $whatIf = $null
        $t5Denied = ''
        try {
            $whatIfPrivate = $null -eq $t5PrivateEndpoint -or [bool]$t5PrivateEndpoint
            $whatIf = & $runWhatIf $whatIfPrivate
            # A policy that denies T5 with public network access where the inventory doesn't read it, one assigned to the
            # resource group, say (the review of fae05b4, 2026-11-22): the what-if names T5 alone. T5 is then deployed behind
            # its private endpoint, which works under it, so the what-if checks that instead, and COSMOSPUBLIC says so, for
            # the template step (Resolve-DemoT5NetworkAccess) and the estimate.
            if (-not $whatIfPrivate -and $null -ne $whatIf -and $whatIf.ExitCode -ne 0) {
                $t5Only = Get-DemoT5OnlyFailure -Config $Config -Cause $null -ErrorText ([string]$whatIf.StdErr)
                if ($t5Only.T5Only) {
                    $t5Denied = [string]$t5Only.Text
                    $t5PrivateEndpoint = $true
                    $t5Previous = if ($null -ne $t5PolicyCheck) { $t5PolicyCheck.evidence } else { $null }
                    # Assigned first: Get-DemoMemberList returns its array as one object.
                    $t5PreviousPolicies = Get-DemoMemberList -InputObject $t5Previous -Name 'policies'
                    $t5Access = Get-DemoT5PolicyAccess -NetworkMode $effectiveNetworkMode -Denied $t5Denied
                    $t5Evidence = @{ privateEndpointRequired = $true; reason = $t5Access.Reason; policies = @($t5PreviousPolicies); complete = [bool](Get-DemoMemberValue -InputObject $t5Previous -Name 'complete'); whatIfDenied = $t5Denied }
                    $t5Updated = New-DemoResult -CheckId 'PREFLIGHT.POLICY.COSMOSPUBLIC' -Area $(if ($null -ne $t5PolicyCheck) { [string]$t5PolicyCheck.area } else { 'preflight' }) -Target 'subscription' -Status $t5Access.Status -Message $t5Access.Message -Evidence $t5Evidence -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['privateEndpoint'])
                    if ($null -ne $t5PolicyCheck) {
                        $results[$results.IndexOf($t5PolicyCheck)] = $t5Updated
                    }
                    else {
                        $results.Add($t5Updated)
                    }
                    Write-DemoLog -Level Warning -Message ('The what-if found that Azure Policy denies T5 with public network access ({0}); checking T5 behind its private endpoint instead, as the template step deploys it.' -f $t5Denied)
                    $whatIf = & $runWhatIf $true
                }
            }
        }
        catch {
            Add-Check 'PREFLIGHT.POLICY.WHATIF' 'subscription' 'Fail' ('The what-if could not run: {0}' -f $_.Exception.Message)
        }
        $t5WhatIfText = if ($t5Denied) { ', with T5 behind its private endpoint, because Azure Policy denies it with public network access (PREFLIGHT.POLICY.COSMOSPUBLIC)' } else { '' }
        if ($null -ne $whatIf -and $whatIf.ExitCode -eq 0) {
            $changes = @(($whatIf.StdOut | ConvertFrom-Json -Depth 64).changes)
            $summary = $changes | Group-Object -Property changeType | ForEach-Object { '{0} {1}' -f $_.Count, $_.Name }
            Add-Check 'PREFLIGHT.POLICY.WHATIF' 'subscription' 'Pass' ('What-if succeeded with no policy denials{0}: {1}.' -f $t5WhatIfText, ($summary -join ', ')) -Evidence @{ changes = $changes.Count; t5PolicyDenied = $t5Denied }
        }
        elseif ($null -ne $whatIf -and $whatIf.StdErr -match 'RequestDisallowedByPolicy|PolicyViolation') {
            Add-Check 'PREFLIGHT.POLICY.WHATIF' 'subscription' 'Fail' 'Azure Policy would deny part of the deployment.' -Evidence @{ error = (Protect-DemoText -Text $whatIf.StdErr.Trim()) } -Remediation 'Review the policy assignment named in the error; request an exemption or adjust the configuration (plan risk R9).'
        }
        elseif ($null -ne $whatIf) {
            # A what-if that failed only because T4 is stopped (2026-11-30, deploy.ps1 -WhatIf on a stopped demo) is a
            # Warning: deploy.ps1 starts T4 before its template (Get-DemoT4StoppedWhatIfResult). Anything else stays a Fail.
            $t4Stopped = Get-DemoT4StoppedWhatIfResult -Config $Config -CheckId 'PREFLIGHT.POLICY.WHATIF' -ErrorText ([string]$whatIf.StdErr)
            if ($null -ne $t4Stopped) {
                $results.Add($t4Stopped)
            }
            else {
                Add-Check 'PREFLIGHT.POLICY.WHATIF' 'subscription' 'Fail' 'What-if failed.' -Evidence @{ error = (Protect-DemoText -Text $whatIf.StdErr.Trim()) }
            }
        }
    }

    # Cost: live retail prices against the ceilings, with the subscription's Defender for Cloud plans. T4 is priced at the
    # size it gets (ADR 0019): an existing server's own size or the default it moves to (PREFLIGHT.T4.SIZE), or the step the
    # fallback starts at; nothing leaves T4 out since 2026-11-09. The estimates share one price cache, so the fallback's
    # own estimate reads only the prices it adds. The
    # activity profile's T3 incidents count (business-day by default since 2026-11-03), and a configuration that doesn't
    # set activityProfile gets one notice (PREFLIGHT.ACTIVITYPROFILE).
    $notice = New-DemoActivityProfileNotice -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix 'PREFLIGHT'
    if ($null -ne $notice) {
        $results.Add($notice)
    }
    $costConfig = $Config
    if ($t4On -and $t4Exists -and -not $t4Explicit -and $t4ServerSku -and -not $t4Scale -and $t4ServerSku -cne (Get-DemoT4SkuName -Config $Config)) {
        $costConfig = Copy-DemoT4Config -Config $Config -Source server -SkuName $t4ServerSku
    }
    elseif ($t4On -and $t4Start) {
        $costConfig = Copy-DemoT4Config -Config $Config -Source fallback -SkuName $t4Start
    }
    $costParameters = @{ Config = $costConfig; NetworkMode = $effectiveNetworkMode; T3UseFreeLimit = $t3UseFreeLimit; PriceCache = @{} }
    try {
        $costParameters['DefenderPlans'] = @(Get-DemoDefenderPlan -SubscriptionId $subscriptionId)
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The Defender for Cloud plans could not be read, so the cost estimate excludes them: {0}' -f $_.Exception.Message)
    }
    try {
        $costParameters['GoldenSnapshots'] = @(Get-DemoT2GoldenSnapshot -Config $Config)
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The T2 golden snapshots could not be listed, so the cost estimate leaves them out: {0}' -f $_.Exception.Message)
    }
    # T5's free tier (2026-11-18, ADR 0027): the account's own, or whether the subscription's one free-tier account is free.
    $costParameters['T5FreeTier'] = Get-DemoT5FreeTierStatus -Config $Config
    # T5's private endpoint and DNS zone (2026-11-21): what this run's template step keeps or creates, from the account and
    # the policies read above (PREFLIGHT.POLICY.COSMOSPUBLIC), as Resolve-DemoT5NetworkAccess decides it, and the what-if's
    # policy denial (the review of fae05b4, 2026-11-22).
    $costParameters['T5PrivateEndpoint'] = $t5PrivateEndpoint
    # What deploy.ps1 can set up in this run (2026-11-19, the coordinator's option 2 and gap fix): the nightly safety stop's
    # and the session control's roles need the deployer to assign them, and to write them when they aren't current.
    $deployer = Get-DemoDeployerRolePermission -Config $Config
    # T5's container lifecycle (2026-11-19): its throughput bills for the running hours only, as this run's lifecycle step
    # will record it (Get-DemoT5CostLifecycle -ThisRunDeploys), unless the container stays between sessions. Priced all month
    # only because nothing automatic deletes it (the re-review of 0590bbe), it never makes the hard ceiling a Fail by itself.
    $t5Cost = Get-DemoT5CostLifecycle -Config $Config -ThisRunDeploys -Permission $deployer -Detail
    $costParameters['T5ContainerLifecycle'] = $t5Cost.Lifecycle
    if ($t5Cost.ManualDeleteOnly) {
        $costParameters['T5ManualDeleteOnly'] = $true
    }
    # T4's 7-day automatic restart (2026-11-04, ADR 0016): about a day per restart in the worst case only where a safety stop
    # is fully in place (the nightly safety stop, ADR 0024: its schedule, its role, and a last run that didn't fail; or the
    # control's); otherwise the rest of the month, with a Warning that names what's missing (PREFLIGHT.COST.T4RESTART). On
    # a first deployment the nightly safety stop doesn't exist yet, and deploy.ps1 sets it up in this run, after its
    # template: it counts as in place when the deployer can assign its role (Resolve-DemoT4RestartCoverage; 2026-11-19, the
    # coordinator's option 2, which estimate-cost.ps1 uses too), and DEPLOY.COST.T4RESTART says so again if its setup then
    # doesn't put it in place.
    if ($t4On) {
        $costParameters['T4RestartCoverage'] = (Resolve-DemoT4RestartCoverage -Config $Config -Permission $deployer).Coverage
    }
    $results.Add((New-DemoT4RestartCoverageResult -Config $Config -Coverage $(if ($t4On) { $costParameters['T4RestartCoverage'] } else { $null }) -CheckPrefix 'PREFLIGHT'))
    $estimate = $null
    try {
        $estimate = Get-DemoCostEstimate @costParameters
    }
    catch {
        Add-Check 'PREFLIGHT.COST.SESSION' 'subscription' 'Warning' ('The cost estimate could not be computed: {0}' -f $_.Exception.Message)
    }
    if ($null -ne $estimate) {
        $costResults = @($estimate.Results)
        if ($t4On) {
            # The 2-vCore fallback's cost check, and where the fallback starts (ADR 0019). Its failure never
            # drops the run's own cost checks, a monthly-ceiling Fail included (review of 20e855c).
            try {
                $fallback = Get-DemoT4FallbackPreflight -Config $Config -CostParameters $costParameters -Estimate $estimate -Start $t4Start -Explicit:$t4Explicit -Exists:$t4Exists -ServerSku $t4ServerSku
                if ($null -ne $fallback.CostResults) {
                    $costResults = @($fallback.CostResults)
                }
                $results.Add($fallback.Result)
            }
            catch {
                $problem = Protect-DemoText -Text $_.Exception.Message
                $results.Add((New-DemoResult -CheckId 'PREFLIGHT.T4.FALLBACK' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message ('T4''s 2-vCore fallback couldn''t be priced in preflight: {0}. PREFLIGHT.COST.* are the run''s own estimate; deploy.ps1 prices the fallback again right before it would create anything.' -f $problem) -Evidence ([ordered]@{ startSku = $t4Start; skipReason = 'Price'; priceError = $problem }) -Remediation 'Nothing to do: run preflight again later to see the fallback''s price.' -DocUrl 'https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices'))
            }
        }
        foreach ($result in $costResults) {
            $results.Add($result)
        }
    }

    return $results.ToArray()
}
