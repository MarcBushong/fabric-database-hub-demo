# The demo's Azure costs in the history (W2-e of Feature Enhancements 2, 2026-12-09; ADR 0030's amendment of 2026-12-09,
# section 3): deploy.ps1's history snapshot and stop-demo.ps1 -SaveHistory read Cost Management's actual costs of the demo's
# resource groups with the person's own sign-in, and pass them to NB_DatabaseHub_LiveActivity as AZURE_COSTS, the document
# the session control's runbook writes at a session's stop (Read-DbHubAzureCost), so the history keeps them in cost_reads
# and azure_costs. deploy.ps1 also passes the estimate at list price that its preflight made as COST_ESTIMATE
# (cost_estimates). Names, dates, and numbers only: never an ID, nor Azure's error text.

$script:CostSkippedTypes = @('microsoft.fabric/capacities', 'microsoft.powerbidedicated/capacities')
$script:CostDocumentBytes = 60000
# Cost Management throttles the Query API per tenant, scope, and client type (rehearsal of 2026-12-10: the stop's reads); a
# request without a ClientType header shares one client type's quota with every caller that sends none, as Microsoft's
# answer on Learn Q&A says, so these reads send their own. The Azure CLI doesn't show a 429's headers, so a read waits as
# long as the error's text asks, or 15 seconds.
# https://learn.microsoft.com/azure/cost-management-billing/costs/manage-automation
# https://learn.microsoft.com/answers/questions/1340993/exception-429-too-many-requests-for-azure-cost-man
$script:CostClientType = 'DbHubDemo-Scripts'
$script:CostDefaultWait = 15

function ConvertTo-DemoCostResource {
    <#
    .SYNOPSIS
    A Cost Management ResourceId as its resource group, type (<provider>/<type>[/<child type>...]), and name
    (<name>[/<child name>...]), lowercase, without the subscription, as the runbook's ConvertTo-DbHubCostResource reads
    it. Empty parts for what isn't a resource ID, or holds characters a resource name can't. Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()]
        [string] $ResourceId = ''
    )

    $empty = [pscustomobject]@{ Group = ''; Type = ''; Name = '' }
    $match = [regex]::Match($ResourceId.ToLowerInvariant(), '^/subscriptions/[^/]+/resourcegroups/([a-z0-9._()-]{1,90})/providers/([a-z0-9.]{1,80})/(.+)$')
    if (-not $match.Success) {
        return $empty
    }
    $segments = $match.Groups[3].Value.Split('/')
    if ($segments.Count % 2 -ne 0) {
        return $empty
    }
    $types = [System.Collections.Generic.List[string]]::new()
    $names = [System.Collections.Generic.List[string]]::new()
    for ($index = 0; $index -lt $segments.Count; $index += 2) {
        $types.Add($segments[$index])
        $names.Add($segments[$index + 1])
    }
    $type = '{0}/{1}' -f $match.Groups[2].Value, ($types -join '/')
    $name = $names -join '/'
    if ($type -notmatch '^[a-z0-9.]+(/[a-z0-9]+){1,4}$' -or $name -notmatch '^[a-z0-9._()-]{1,260}(/[a-z0-9._()-]{1,260}){0,3}$') {
        return [pscustomobject]@{ Group = $match.Groups[1].Value; Type = ''; Name = '' }
    }
    return [pscustomobject]@{ Group = $match.Groups[1].Value; Type = $type; Name = $name }
}

function ConvertTo-DemoCostRead {
    <#
    .SYNOPSIS
    One read's rows, dictionary-coded as the runbook's ConvertTo-DbHubCostRead codes them, from Cost Management's columns
    and rows (Query - Usage): resources ([type, name]), services, and currencies listed once, then one row per day,
    resource, and service: [yyyymmdd, resource, service, currency, cost, costUsd or null]. Fabric's and Power BI's
    capacities are left out: they aren't the demo's. Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Columns = @(),

        [AllowEmptyCollection()]
        [object[]] $Rows = @()
    )

    $names = @($Columns | ForEach-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'name') })
    $costAt = [array]::IndexOf($names, 'Cost')
    if ($costAt -lt 0) {
        $costAt = [array]::IndexOf($names, 'PreTaxCost')
    }
    $usdAt = [array]::IndexOf($names, 'CostUSD')
    $dayAt = [array]::IndexOf($names, 'UsageDate')
    $idAt = [array]::IndexOf($names, 'ResourceId')
    $serviceAt = [array]::IndexOf($names, 'ServiceName')
    $currencyAt = [array]::IndexOf($names, 'Currency')
    $resources = [System.Collections.Generic.List[object]]::new()
    $resourceIndex = @{}
    $services = [System.Collections.Generic.List[string]]::new()
    $currencies = [System.Collections.Generic.List[string]]::new()
    $coded = [System.Collections.Generic.List[object]]::new()
    if ($costAt -lt 0 -or $dayAt -lt 0) {
        return [pscustomobject]@{ Resources = @(); Services = @(); Currencies = @(); Rows = @() }
    }
    $needed = (@($costAt, $usdAt, $dayAt, $idAt, $serviceAt, $currencyAt) | Measure-Object -Maximum).Maximum
    foreach ($row in $Rows) {
        $values = @($row)
        if ($values.Count -le $needed) {
            continue
        }
        $day = [string]$values[$dayAt]
        if ($day -notmatch '^20[0-9]{6}$') {
            continue
        }
        $resource = ConvertTo-DemoCostResource -ResourceId $(if ($idAt -ge 0) { [string]$values[$idAt] } else { '' })
        if ($script:CostSkippedTypes -contains $resource.Type) {
            continue
        }
        $key = '{0}|{1}' -f $resource.Type, $resource.Name
        if (-not $resourceIndex.ContainsKey($key)) {
            $resourceIndex[$key] = $resources.Count
            $resources.Add(@($resource.Type, $resource.Name))
        }
        $service = if ($serviceAt -ge 0) { [string]$values[$serviceAt] } else { '' }
        if ($service -notmatch '^[A-Za-z0-9 .,&()/+-]{0,100}$') {
            $service = ''
        }
        if (-not $services.Contains($service)) {
            $services.Add($service)
        }
        $currency = if ($currencyAt -ge 0) { ([string]$values[$currencyAt]).ToUpperInvariant() } else { '' }
        if ($currency -notmatch '^[A-Z]{3}$') {
            $currency = ''
        }
        if (-not $currencies.Contains($currency)) {
            $currencies.Add($currency)
        }
        $usd = $null
        if ($usdAt -ge 0 -and $null -ne $values[$usdAt]) {
            $usd = [System.Math]::Round([double]$values[$usdAt], 6)
        }
        $coded.Add(@([int]$day, [int]$resourceIndex[$key], [int]$services.IndexOf($service), [int]$currencies.IndexOf($currency), [System.Math]::Round([double]$values[$costAt], 6), $usd))
    }
    return [pscustomobject]@{ Resources = $resources.ToArray(); Services = $services.ToArray(); Currencies = $currencies.ToArray(); Rows = $coded.ToArray() }
}

function Get-DemoCostReadFailure {
    <#
    .SYNOPSIS
    What a query that the Azure CLI's az rest didn't complete means, from its exit code and error text, never the text
    itself: TimedOut (the CLI was stopped at its time limit), Missing (the resource group doesn't exist), NotGranted,
    Throttled (429), BadRequest (400), Unsupported (404 or 422: Cost Management has no data for the scope yet), or Failed.
    Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [int] $ExitCode = 1,

        [AllowEmptyString()]
        [string] $ErrorText = ''
    )

    if ($ExitCode -eq -1) {
        return 'TimedOut'
    }
    if ($ErrorText -match 'ResourceGroupNotFound') {
        return 'Missing'
    }
    if ($ErrorText -match '(?i)AuthorizationFailed|Forbidden|Unauthorized|RBACAccessDenied') {
        return 'NotGranted'
    }
    if ($ErrorText -match '(?i)Too Many Requests|TooManyRequests|\b429\b') {
        return 'Throttled'
    }
    if ($ErrorText -match '(?i)Bad Request|BadRequest') {
        return 'BadRequest'
    }
    if ($ErrorText -match '(?i)Not Found|NotFound|Unprocessable|\b422\b') {
        return 'Unsupported'
    }
    return 'Failed'
}

function Get-DemoCostRetryAfterSecond {
    <#
    .SYNOPSIS
    How long a 429's error text asks to wait, in whole seconds ("retry after 58 seconds"), or -1 when it says no number.
    The Azure CLI shows the answer's body, not its Retry-After or x-ms-ratelimit-*-retry-after headers. Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowEmptyString()]
        [string] $ErrorText = ''
    )

    $match = [regex]::Match($ErrorText, '(?i)retry\s+after\s+([0-9]{1,5})\s*(?:s\b|sec|second)')
    if (-not $match.Success) {
        return -1
    }
    return [System.Math]::Max(1, [int]$match.Groups[1].Value)
}

function Get-DemoAzureCostRead {
    <#
    .SYNOPSIS
    The demo's Azure costs now, as NB_DatabaseHub_LiveActivity's AZURE_COSTS document, version 1, the one the runbook's
    Read-DbHubAzureCost writes (W2-e, 2026-12-09; ADR 0030's amendment, section 3). Internal.

    .DESCRIPTION
    One read per resource group of the demo's: its own, rg-<prefix>-control, and rg-<prefix>-golden, each only once
    az group exists says it exists (through Invoke-DemoAz, pinned to the configured subscription): Cost Management can
    answer a resource group that doesn't exist with an empty read (rehearsal of 2026-12-10), so one that doesn't, or that
    can't be checked, gets no read and no cost_reads row. Each is Cost Management's Query API (Query - Usage) at the
    resource group, ActualCost, daily, from midnight UTC 31 days before today until now, grouped by ResourceId and
    ServiceName, with Cost and CostUSD (PreTaxCost when the offer answers 400 to them), at most 5 pages, through
    Invoke-DemoAz's az rest pinned to the configured subscription, with the body in a private file and the scripts' own
    ClientType header. All of it ends within -BudgetSeconds (about 90): a 429 waits as long as its error's text asks, or
    15 seconds (Get-DemoCostRetryAfterSecond), and tries again, as often as the time allows, never waiting past it; a read
    still throttled then is Throttled, with that wait when it named one (retryAfterSeconds), and one that ran out of time
    otherwise is TimedOut. Each read's outcome is Read, NotGranted, Throttled, TimedOut, Unsupported, or Failed, never
    Azure's error text. Rows keep the resource group, type, and name only, never
    an ID (ConvertTo-DemoCostRead); the oldest days are dropped while the document is over 60,000 bytes, and the reads
    whose rows they were say so in their window. Returns Json ('' without a read) and Reads (each read's resource group,
    outcome, and rows). Never throws, except for a stop of the run.
    https://learn.microsoft.com/rest/api/cost-management/query/usage
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('deploy', 'stop')]
        [string] $Source,

        [ValidateRange(10, 600)]
        [int] $BudgetSeconds = 90
    )

    $subscriptionId = [string]$Config['subscriptionId']
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $now = Get-DemoUtcNow
    $deadline = $now.AddSeconds($BudgetSeconds)
    $today = [datetime]::SpecifyKind($now.Date, [System.DateTimeKind]::Utc)
    $from = $today.AddDays(-31).ToString('yyyy-MM-dd', $culture)
    $readAt = $now.ToString('yyyy-MM-ddTHH:mm:ssZ', $culture)
    $version = Get-DemoPinnedApiVersion -ResourceType 'Microsoft.CostManagement/query'
    $groups = @((Get-DemoResourceGroupName -Config $Config), ('rg-{0}-control' -f $Config['prefix']), (Get-DemoGoldenResourceGroupName -Config $Config)) | ForEach-Object { ([string]$_).ToLowerInvariant() } | Select-Object -Unique
    $grouping = @([ordered]@{ type = 'Dimension'; name = 'ResourceId' }, [ordered]@{ type = 'Dimension'; name = 'ServiceName' })
    $aggregations = @(
        [ordered]@{ totalCost = [ordered]@{ name = 'Cost'; function = 'Sum' }; totalCostUSD = [ordered]@{ name = 'CostUSD'; function = 'Sum' } }
        [ordered]@{ totalCost = [ordered]@{ name = 'PreTaxCost'; function = 'Sum' } }
    )
    $prefix = 'https://management.azure.com/subscriptions/{0}/' -f $subscriptionId
    $reads = [System.Collections.Generic.List[object]]::new()
    $directory = Initialize-DemoPrivateDirectory -Prefix 'dbhub-costs'
    try {
        foreach ($group in $groups) {
            # Only a resource group that exists is read: Cost Management answered rg-<prefix>-golden, which never existed,
            # with an empty read, and later throttled it (rehearsal of 2026-12-10).
            $checkSeconds = [int][System.Math]::Max(5, [System.Math]::Min(30, [System.Math]::Floor(($deadline - (Get-DemoUtcNow)).TotalSeconds)))
            $exists = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('group', 'exists', '--name', $group) -AllowFailure -TimeoutSeconds $checkSeconds
            if ([int]$exists.ExitCode -ne 0) {
                Write-DemoLog -Message ('The demo''s Azure costs: {0} couldn''t be checked, so it wasn''t read; the next read takes the same days.' -f $group)
                continue
            }
            if (([string]$exists.StdOut).Trim() -ne 'true') {
                continue
            }
            $url = '{0}resourceGroups/{1}/providers/Microsoft.CostManagement/query?api-version={2}' -f $prefix, $group, $version
            $outcome = ''
            $asked = -1
            $throttled = $false
            $columns = @()
            $rows = [System.Collections.Generic.List[object]]::new()
            foreach ($aggregation in $aggregations) {
                $body = [ordered]@{
                    type       = 'ActualCost'
                    timeframe  = 'Custom'
                    timePeriod = [ordered]@{ from = ('{0}T00:00:00Z' -f $from); to = $readAt }
                    dataset    = [ordered]@{ granularity = 'Daily'; aggregation = $aggregation; grouping = $grouping }
                }
                $file = Write-DemoPrivateFile -Directory $directory -Name 'query.json' -Content (ConvertTo-Json -InputObject $body -Depth 10)
                $next = $url
                $pages = 0
                $outcome = ''
                $rows.Clear()
                while ($next -and $pages -lt 5) {
                    $remaining = ($deadline - (Get-DemoUtcNow)).TotalSeconds
                    if ($remaining -lt 5) {
                        $outcome = if ($throttled) { 'Throttled' } else { 'TimedOut' }
                        break
                    }
                    $answer = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('rest', '--method', 'post', '--url', $next, '--body', ('@{0}' -f $file), '--headers', ('ClientType={0}' -f $script:CostClientType)) -AllowFailure -TimeoutSeconds ([int][System.Math]::Max(5, [System.Math]::Min(60, [System.Math]::Floor($remaining))))
                    $throttled = $false
                    if ([int]$answer.ExitCode -ne 0) {
                        $failure = Get-DemoCostReadFailure -ExitCode ([int]$answer.ExitCode) -ErrorText ([string]$answer.StdErr)
                        if ($failure -eq 'Throttled') {
                            # Wait as long as it asks, and try again while the time allows another request after the wait.
                            $throttled = $true
                            $asked = Get-DemoCostRetryAfterSecond -ErrorText ([string]$answer.StdErr)
                            $wait = if ($asked -ge 0) { $asked } else { $script:CostDefaultWait }
                            if ((($deadline - (Get-DemoUtcNow)).TotalSeconds - $wait) -ge 5) {
                                Write-DemoLog -Message ('The demo''s Azure costs: Cost Management throttled the read of {0} (HTTP 429); waiting {1} seconds, then trying again.' -f $group, $wait)
                                Start-Sleep -Seconds $wait
                                continue
                            }
                        }
                        $outcome = switch ($failure) {
                            'BadRequest' { if ($pages -eq 0) { 'Refused' } else { 'Unsupported' } }
                            default { $failure }
                        }
                        break
                    }
                    $properties = Get-DemoMemberValue -InputObject (ConvertFrom-Json -InputObject ([string]$answer.StdOut) -Depth 64) -Name 'properties'
                    # Get-DemoMemberValue returns an array as one object: @() goes around the variable, as Get-DemoMonthToDateCost does.
                    $columnValue = Get-DemoMemberValue -InputObject $properties -Name 'columns'
                    $rowValue = Get-DemoMemberValue -InputObject $properties -Name 'rows'
                    if ($pages -eq 0) {
                        $columns = @($columnValue)
                    }
                    foreach ($row in @($rowValue)) {
                        if ($null -ne $row) {
                            $rows.Add($row)
                        }
                    }
                    $pages++
                    $link = [string](Get-DemoMemberValue -InputObject $properties -Name 'nextLink')
                    $next = if ($link.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { $link } else { '' }
                }
                if ($outcome -ne 'Refused') {
                    break
                }
            }
            if ($outcome -eq 'Missing') {
                continue
            }
            $read = [ordered]@{ resourceGroup = $group; readAtUtc = $readAt; fromDate = $from; toDate = $today.ToString('yyyy-MM-dd', $culture); outcome = $(if ($outcome -eq 'Refused') { 'Unsupported' } elseif ($outcome) { $outcome } else { 'Read' }) }
            if ($outcome -eq 'Throttled' -and $asked -gt 0) {
                $read['retryAfterSeconds'] = $asked
            }
            if (-not $outcome) {
                $coded = ConvertTo-DemoCostRead -Columns $columns -Rows $rows.ToArray()
                $read['resources'] = $coded.Resources
                $read['services'] = $coded.Services
                $read['currencies'] = $coded.Currencies
                $read['rows'] = $coded.Rows
            }
            $reads.Add($read)
        }
    }
    catch {
        if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) {
            throw
        }
        # Not a Warning: the history keeps what earlier reads saved, and the next read takes the same days.
        Write-DemoLog -Message ('The demo''s Azure costs weren''t all read for the history ({0}); the next read takes the same days.' -f $_.Exception.GetType().Name)
    }
    finally {
        Remove-DemoPrivateDirectory -Path $directory -Confirm:$false | Out-Null
    }
    if ($reads.Count -eq 0) {
        return [pscustomobject]@{ Json = ''; Reads = @() }
    }
    $document = [ordered]@{ version = 1; source = $Source; sessionId = ''; reads = $reads.ToArray() }
    $json = ConvertTo-Json -InputObject $document -Depth 8 -Compress
    # The oldest days go first while the document is larger than the activity notebook's parameter takes, as the runbook's.
    while ([System.Text.Encoding]::UTF8.GetByteCount($json) -gt $script:CostDocumentBytes) {
        $days = @($reads | Where-Object { $_.Contains('rows') } | ForEach-Object { @($_['rows']) | ForEach-Object { [int]$_[0] } })
        if ($days.Count -eq 0) {
            break
        }
        $oldest = ($days | Measure-Object -Minimum).Minimum
        $next = [datetime]::ParseExact([string]$oldest, 'yyyyMMdd', $culture).AddDays(1).ToString('yyyy-MM-dd', $culture)
        foreach ($read in @($reads | Where-Object { $_.Contains('rows') })) {
            $kept = @(@($read['rows']) | Where-Object { [int]$_[0] -ne $oldest })
            if ($kept.Count -ne @($read['rows']).Count) {
                $read['rows'] = $kept
                $read['fromDate'] = $next
            }
        }
        $json = ConvertTo-Json -InputObject $document -Depth 8 -Compress
    }
    $summary = @($reads | ForEach-Object { [pscustomobject]@{ ResourceGroup = [string]$_['resourceGroup']; Outcome = [string]$_['outcome']; Rows = $(if ($_.Contains('rows')) { @($_['rows']).Count } else { 0 }) } })
    return [pscustomobject]@{ Json = $json; Reads = $summary }
}

function ConvertTo-DemoCostEstimateParameter {
    <#
    .SYNOPSIS
    The estimate at list price that this run's preflight made (PREFLIGHT.COST.SESSION's evidence, Get-DemoCostEstimate),
    as NB_DatabaseHub_LiveActivity's COST_ESTIMATE document, version 1, for its cost_estimates table (W2-e, 2026-12-09):
    when it was made, the profile, region, currency, the day of its prices, the session's hours and cost, the running
    hour, the idle, light-use, and worst-case months, and whether Defender is in it. '' when the run has no such estimate
    (a resumed run that didn't run preflight, or an estimate that couldn't be computed). Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()]
        [object[]] $Result = @()
    )

    $item = @($Result | Where-Object { $null -ne $_ -and [string](Get-DemoMemberValue -InputObject $_ -Name 'checkId') -eq 'PREFLIGHT.COST.SESSION' }) | Select-Object -Last 1
    $evidence = Get-DemoMemberValue -InputObject $item -Name 'evidence'
    $at = ConvertTo-DemoUtcDate -Value (Get-DemoMemberValue -InputObject $item -Name 'timestamp')
    if ($null -eq $evidence -or $null -eq (Get-DemoMemberValue -InputObject $evidence -Name 'sessionCost') -or $at -isnot [datetime]) {
        return ''
    }
    $number = {
        param([string] $Name)
        $value = Get-DemoMemberValue -InputObject $evidence -Name $Name
        if ($null -eq $value -or [string]$value -eq '') { $null } else { [double]$value }
    }
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $document = [ordered]@{
        version          = 1
        estimatedAtUtc   = $at.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', $culture)
        profile          = [string](Get-DemoMemberValue -InputObject $evidence -Name 'profile')
        region           = [string](Get-DemoMemberValue -InputObject $evidence -Name 'location')
        currency         = [string](Get-DemoMemberValue -InputObject $evidence -Name 'currency')
        pricesOn         = [string](Get-DemoMemberValue -InputObject $evidence -Name 'pricesOn')
        sessionHours     = & $number 'sessionHours'
        sessionCost      = & $number 'sessionCost'
        hourlyRunning    = & $number 'hourlyRunning'
        idleMonthly      = & $number 'idleMonthly'
        lightUseMonthly  = & $number 'lightUseMonthly'
        monthlyWorstCase = & $number 'monthlyWorstCase'
        defenderIncluded = [bool](Get-DemoMemberValue -InputObject $evidence -Name 'defenderIncluded')
    }
    return (ConvertTo-Json -InputObject $document -Compress)
}

function Add-DemoAzureCostParameter {
    <#
    .SYNOPSIS
    Adds the demo's Azure costs to a history run's parameters as AZURE_COSTS (W2-e, 2026-12-09; Get-DemoAzureCostRead),
    and deploy.ps1's estimate at list price as COST_ESTIMATE (-Estimate, ConvertTo-DemoCostEstimateParameter), when the
    workspace's copy of NB_DatabaseHub_LiveActivity declares AZURE_COSTS (Test-DemoFabricNotebookParameter; one whose
    definition can't be read gets them, as for MIGRATION_READINESS). Returns Sent, Estimate (whether it went), Reads (each
    resource group's outcome and rows), and Note: why nothing was sent, for the run's evidence. A read that didn't work,
    or a copy of the notebook from before it, changes nothing else: the history keeps what earlier reads saved, and the
    next read takes the same days. Never throws, except for a stop of the run. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Parameter,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [securestring] $Token,

        [Parameter(Mandatory)]
        [ValidateSet('deploy', 'stop')]
        [string] $Source,

        [AllowEmptyString()]
        [string] $Estimate = ''
    )

    $answer = { param([bool] $Sent, [bool] $Estimated, [object[]] $Reads, [string] $Note) [pscustomobject]@{ Sent = $Sent; Estimate = $Estimated; Reads = $Reads; Note = $Note } }
    try {
        $knows = Test-DemoFabricNotebookParameter -WorkspaceId $WorkspaceId -Name 'NB_DatabaseHub_LiveActivity' -Parameter 'AZURE_COSTS' -Token $Token
        if ([bool]$knows.Known -and -not [bool]$knows.Has) {
            return (& $answer $false $false @() 'the workspace''s NB_DatabaseHub_LiveActivity is from before the Azure costs in the history (2026-12-09), so it would ignore them')
        }
        $read = Get-DemoAzureCostRead -Config $Config -Source $Source
        $reads = @($read.Reads | ForEach-Object { [ordered]@{ resourceGroup = $_.ResourceGroup; outcome = $_.Outcome; rows = $_.Rows } })
        if ($read.Json) {
            $Parameter['AZURE_COSTS'] = [string]$read.Json
        }
        if ($Estimate) {
            $Parameter['COST_ESTIMATE'] = $Estimate
        }
        return (& $answer ([bool]$read.Json) ([bool]$Estimate) $reads $(if ($read.Json) { '' } else { 'none of the demo''s resource groups could be read' }))
    }
    catch {
        if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) {
            throw
        }
        return (& $answer $false $false @() ('they couldn''t be read ({0})' -f $_.Exception.GetType().Name))
    }
}
