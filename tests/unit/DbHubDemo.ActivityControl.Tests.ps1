BeforeAll {
    # The on-demand activity control's module side (ADR 0020): names, the approved role and assignments, the vault mode,
    # the webhook's secrecy, -WhatIf, -Remove, deploy.ps1's A1 re-grant, validation, status, and cost. Azure is a fake
    # behind Invoke-DemoAzCli, so Invoke-DemoAz (the subscription guard) and the private body files run for real. IDs
    # are placeholders, and the webhook URL is built at run time so that no scanner finds one in the repository.
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
    Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1') -Force
    . (Join-Path -Path $PSScriptRoot -ChildPath 'DbHubDemo.Guard.Helpers.ps1')

    $script:sub = '11111111-2222-3333-4444-555555555555'
    $script:callerId = 'aaaaaaaa-0000-0000-0000-000000000001'
    $script:identityPrincipal = 'dddddddd-0000-0000-0000-000000000004'
    $script:customRoleId = 'eeeeeeee-0000-0000-0000-000000000005'
    $script:approvedActions = @(
        'Microsoft.Resources/subscriptions/resourceGroups/read'
        'Microsoft.Compute/virtualMachines/read'
        'Microsoft.Compute/virtualMachines/instanceView/read'
        'Microsoft.Compute/virtualMachines/start/action'
        'Microsoft.Compute/virtualMachines/deallocate/action'
        'Microsoft.Compute/virtualMachines/extensions/read'
        'Microsoft.Compute/virtualMachines/runCommands/read'
        'Microsoft.Compute/virtualMachines/runCommands/write'
        'Microsoft.Compute/virtualMachines/runCommands/delete'
        'Microsoft.Sql/servers/databases/read'
        'Microsoft.DBforPostgreSQL/flexibleServers/read'
        'Microsoft.DBforPostgreSQL/flexibleServers/start/action'
        'Microsoft.DBforPostgreSQL/flexibleServers/stop/action'
        'Microsoft.DBforPostgreSQL/flexibleServers/write'
        'Microsoft.DBforPostgreSQL/flexibleServers/delete'
        'Microsoft.DBforPostgreSQL/flexibleServers/configurations/write'
        # T4's read replica's join of T4's subnet and private DNS zone, which Azure checks in West Central US (2026-11-23).
        'Microsoft.Network/virtualNetworks/subnets/join/action'
        'Microsoft.Network/privateDnsZones/join/action'
        # T5's container, which exists only during a session (2026-11-19, ADR 0027).
        'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/read'
        'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/write'
        'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/delete'
        'Microsoft.Insights/metrics/read'
        # T2's migration readiness, which a session's stop reads for the history (2026-12-09, item 10).
        'Microsoft.AzureArcData/sqlServerInstances/read'
        # The demo resource group's costs, which a session's stop reads for the history (2026-12-09, W2-e).
        'Microsoft.CostManagement/query/read'
        'Microsoft.Resources/tags/write'
        'Microsoft.Automation/automationAccounts/read'
        'Microsoft.Automation/automationAccounts/runbooks/read'
        'Microsoft.Automation/automationAccounts/jobs/read'
        'Microsoft.Automation/automationAccounts/schedules/read'
        'Microsoft.Automation/automationAccounts/schedules/write'
        'Microsoft.Automation/automationAccounts/schedules/delete'
        'Microsoft.Automation/automationAccounts/jobSchedules/read'
        'Microsoft.Automation/automationAccounts/jobSchedules/write'
        'Microsoft.Automation/automationAccounts/jobSchedules/delete'
    )

    function New-ControlConfig([bool] $Enabled = $true, [bool] $AssignRoles = $false, [string] $Mode = 'auto', [string] $WorkspaceName = '') {
        $config = Get-DemoConfig -Path (Join-Path -Path $repoRoot -ChildPath 'config/demo.config.example.json')
        $config['subscriptionId'] = $script:sub
        $config['tenantId'] = '66666666-7777-8888-9999-000000000000'
        $config['assignRoles'] = $AssignRoles
        $config['autoShutdownTime'] = '1900'
        $config['autoShutdownTimeZone'] = 'Eastern Standard Time'
        $config['control']['enabled'] = $Enabled
        $config['control']['vaultNetworkMode'] = $Mode
        # A control set up before 2026-11-14 kept init.ps1's "DBHub Control" ("enabled": true); a new one is named after
        # the demo's workspace (ADR 0026).
        if ($WorkspaceName) {
            $config['control']['fabricWorkspaceName'] = $WorkspaceName
        }
        $config['fabric']['workspaceId'] = 'abcdabcd-abcd-abcd-abcd-abcdabcdabcd'
        return $config
    }

    function New-AzResult([int] $ExitCode = 0, [string] $StdOut = '', [string] $StdErr = '') {
        [pscustomobject]@{ ExitCode = $ExitCode; StdOut = $StdOut; StdErr = $StdErr }
    }

    # Azure's answer when the subscription's quota for Automation accounts in the region is used up (F28; live on dbhubra,
    # 2026-11-21, with 10 Automation accounts in westus3).
    function Get-QuotaError([string] $Account = 'aa-dbhub-control') {
        'ERROR: {"status":"Failed","error":{"code":"DeploymentFailed","target":"/subscriptions/<subscription>/resourceGroups/rg-dbhub-control/providers/Microsoft.Resources/deployments/dbhub-control","message":"At least one resource deployment operation failed. Please list deployment operations for details. Please see https://aka.ms/arm-deployment-operations for usage details.","details":[{"code":"Conflict","target":"/subscriptions/<subscription>/resourceGroups/rg-dbhub-control/providers/Microsoft.Automation/automationAccounts/' + $Account + '","message":"{\r\n  \"code\": \"Conflict\",\r\n  \"message\": \"The operation could not be completed because it exceeded your quota for Automation accounts in your subscription in the region. Please check the applicable quotas for your subscription. Requests for quota increase are subject to approval and resource availability in the region.  Learn more- https://aka.ms/Azure-Automation-Quotas-and-Limits\"\r\n}"}]}}'
    }

    function Get-ArgumentValue([object[]] $Arguments, [string] $Name) {
        $index = [array]::IndexOf($Arguments, $Name)
        if ($index -ge 0 -and $index + 1 -lt $Arguments.Count) {
            return [string]$Arguments[$index + 1]
        }
        return ''
    }

    function Get-ControlName([System.Collections.IDictionary] $Config) {
        InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $Config } { Get-DemoActivityControlName -Config $Config }
    }

    function New-TestWebhookUrl {
        $token = [System.Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(30)).Replace('+', '%2b').Replace('/', '%2f').Replace('=', '%3d')
        return ('https://{0}.webhook.wus3.{1}/webhooks?token={2}' -f [guid]::NewGuid().ToString('N'), ('azure-' + 'automation.net'), $token)
    }

    function Get-NotFound([string] $What) {
        return (New-AzResult -ExitCode 3 -StdErr ("ERROR: (ResourceNotFound) The Resource '{0}' was not found." -f $What))
    }

    function New-TestSecureString {
        $secure = [System.Security.SecureString]::new()
        foreach ($character in [guid]::NewGuid().ToString('N').ToCharArray()) {
            $secure.AppendChar($character)
        }
        return $secure
    }

    # A schedule's startTime as the fake stores it: ConvertFrom-Json turns an ISO 8601 time into a DateTime already.
    function ConvertTo-FakeUtc([object] $Value) {
        if ($Value -is [datetime]) {
            return $Value.ToUniversalTime()
        }
        return ([DateTimeOffset]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture)).UtcDateTime
    }

    # The fake Azure Resource Manager behind 'az rest'. -Query is what --url-parameters carried.
    function Invoke-FakeArm([string] $Method, [string] $Url, [string] $Body, [string] $Query = '') {
        $path = ([uri]$Url).AbsolutePath
        $query = [uri]::UnescapeDataString(([uri]$Url).Query) + $Query
        # The control's group gone (2026-11-22: destroy.ps1 deletes it once it's empty): everything in it is a 404.
        if ($script:controlGroupGone -and $path -match '/resourceGroups/rg-dbhub-control(/|$)') {
            return (New-AzResult -ExitCode 3 -StdErr "ERROR: (ResourceGroupNotFound) Resource group 'rg-dbhub-control' could not be found.")
        }
        switch -Regex ($path) {
            '/providers/Microsoft\.Authorization/permissions$' {
                $actions = if ($script:canAssign) { @('*') } else { @('*/read') }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = @(@{ actions = $actions; notActions = @() }) } -Depth 5))
            }
            '/providers/Microsoft\.Authorization/roleDefinitions$' {
                if ($script:roleReadFails) {
                    return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access.')
                }
                $value = @()
                if ($script:roleExists -and $query -match 'DbHub Demo Activity Operator') {
                    $value += @{ name = $script:customRoleId; properties = @{ roleName = 'DbHub Demo Activity Operator'; permissions = @(@{ actions = @($script:roleActions) }) } }
                }
                if ($script:writerExists -and $query -match 'DbHub Demo Session Writer') {
                    $value += @{ name = $script:writerRoleId; properties = @{ roleName = 'DbHub Demo Session Writer'; permissions = @(@{ actions = @('Microsoft.KeyVault/vaults/secrets/read', 'Microsoft.KeyVault/vaults/secrets/write') }) } }
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = @($value) } -Depth 6))
            }
            '/providers/Microsoft\.Authorization/roleDefinitions/([0-9a-f-]+)$' {
                $id = $Matches[1]
                if ($Method -eq 'put') {
                    $definition = ($Body | ConvertFrom-Json -AsHashtable)['properties']
                    if ($definition['roleName'] -eq 'DbHub Demo Session Writer') {
                        $script:writerExists = $true
                        $script:writerRoleId = $id
                    }
                    else {
                        $script:roleExists = $true
                        $script:customRoleId = $id
                        $script:roleActions = @($definition['permissions'][0]['actions'])
                    }
                }
                elseif ($Method -eq 'delete') {
                    if ($id -eq $script:writerRoleId) {
                        $script:writerExists = $false
                    }
                    else {
                        $script:roleExists = $false
                    }
                }
                return (New-AzResult -StdOut '{}')
            }
            '/userAssignedIdentities/' {
                # Resource Manager checks access before it looks for the resource (the review of 842a3e5c): a role without
                # the action gets 403 whether the identity is there or not.
                if ($Method -in $script:identityRefuses) {
                    $action = if ($Method -eq 'get') { 'read' } else { $Method }
                    return (New-AzResult -ExitCode 1 -StdErr ("ERROR: (AuthorizationFailed) The client has no access to perform action 'Microsoft.ManagedIdentity/userAssignedIdentities/{0}'." -f $action))
                }
                # Another run deletes the control's group after this identity's read, just before its delete.
                if ($Method -eq 'delete' -and $script:groupGoesAtDelete -and $script:identityExists) {
                    $script:controlGroupGone = $true
                    $script:identityExists = $false
                    $script:vaultExists = $false
                    $script:accountExists = $false
                    return (New-AzResult -ExitCode 3 -StdErr "ERROR: (ResourceGroupNotFound) Resource group 'rg-dbhub-control' could not be found.")
                }
                if (-not $script:identityExists) {
                    # Resource Manager answers a delete of a resource that doesn't exist with 204 No Content.
                    if ($Method -eq 'delete') {
                        return (New-AzResult)
                    }
                    return (Get-NotFound 'id-dbhub-automation')
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ properties = @{ principalId = $script:identityPrincipal } }))
            }
            '^(?<scope>.+)/providers/Microsoft\.Authorization/roleAssignments$' {
                $scope = $Matches['scope']
                if ($scope -match '/resourceGroups/rg-dbhub-demo$' -and -not $script:demoGroupExists) {
                    return (New-AzResult -ExitCode 3 -StdErr "ERROR: (ResourceGroupNotFound) Resource group 'rg-dbhub-demo' could not be found.")
                }
                if ($scope -match '/secrets/' -and -not $script:secretExists) {
                    return (Get-NotFound 'dbhub-activity-webhook')
                }
                $value = @($script:assignments | Where-Object {
                        ($query -match 'atScope\(\)' -and $_.scope -eq $scope) -or
                        ($query -match "principalId eq '([0-9a-f-]+)'" -and $_.principalId -eq $Matches[1] -and ($_.scope -eq $scope -or $_.scope.StartsWith($scope + '/')))
                    } | ForEach-Object { @{ id = ('{0}/providers/Microsoft.Authorization/roleAssignments/{1}' -f $_.scope, $_.name); properties = @{ scope = $_.scope; roleDefinitionId = $_.roleDefinitionId; principalId = $_.principalId } } })
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value } -Depth 6))
            }
            '^(?<scope>.+)/providers/Microsoft\.Authorization/roleAssignments/(?<name>[0-9a-f-]+)$' {
                $scope = $Matches['scope']
                $name = $Matches['name']
                if ($Method -eq 'put') {
                    $properties = ($Body | ConvertFrom-Json -AsHashtable)['properties']
                    $script:assignments.Add([pscustomobject]@{ name = $name; scope = $scope; roleDefinitionId = $properties['roleDefinitionId']; principalId = $properties['principalId']; principalType = $properties['principalType'] })
                }
                elseif ($Method -eq 'delete') {
                    $script:assignments = [System.Collections.Generic.List[object]]@($script:assignments | Where-Object { $_.name -ne $name })
                }
                return (New-AzResult -StdOut '{}')
            }
            '/automationAccounts/aa-dbhub-control$' {
                if (-not $script:accountExists) {
                    if ($Method -eq 'delete') {
                        return (New-AzResult)
                    }
                    return (Get-NotFound 'aa-dbhub-control')
                }
                return (New-AzResult -StdOut '{"name":"aa-dbhub-control"}')
            }
            '/automationAccounts/aa-dbhub-control/variables/DbHubSessionStatus$' {
                # The session's status variable (2026-11-23): '' when there's none, Plain or Encrypted as Variable - Get
                # answers (an encrypted one without its value), Forbidden, or Throttled. A put creates it (the review of
                # 40124992), unless $script:statusVariablePutFails.
                if ($Method -eq 'put') {
                    if ($script:statusVariablePutFails) {
                        return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (RequestDisallowedByPolicy) A policy denied the variable.')
                    }
                    $script:statusVariable = 'Plain'
                    return (New-AzResult -StdOut '{"name":"DbHubSessionStatus","properties":{"isEncrypted":false}}')
                }
                switch ($script:statusVariable) {
                    'Plain' { return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ name = 'DbHubSessionStatus'; properties = @{ isEncrypted = $false; value = (ConvertTo-Json -InputObject '{"sessionId":"5f1c0e7a9b2d4c6e8f0a1b3c5d7e9f21","phase":"stopped"}') } } -Depth 4)) }
                    'Encrypted' { return (New-AzResult -StdOut '{"name":"DbHubSessionStatus","properties":{"isEncrypted":true}}') }
                    'Forbidden' { return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to read the variable.') }
                    'Throttled' { return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (TooManyRequests) The request was throttled.') }
                    default { return (Get-NotFound 'DbHubSessionStatus') }
                }
            }
            '/runbooks/DbHub-Control/content$' {
                # The published DbHub-Control's content (Runbook - Get Content, 2026-11-19): with the start-demo.ps1 marker
                # unless $script:controlRunbookOld (published before 2026-11-19), or missing.
                if ($script:controlRunbookMissing) {
                    return (Get-NotFound 'DbHub-Control')
                }
                $text = "<#`n.SYNOPSIS`nThe DbHub-Control runbook.`n#>`n"
                if (-not $script:controlRunbookOld) {
                    $text += "`$script:DbHubStartDemoMarker = '[start-demo.ps1]'`n"
                }
                return (New-AzResult -StdOut ($text + "function Get-DbHubActiveRun { }`n"))
            }
            '/runbooks/(DbHub-Control|DbHub-Stop|DbHub-Monitor)$' {
                return (New-AzResult -StdOut '{"properties":{"state":"Published"}}')
            }
            '/privateEndpointConnections$' {
                $value = @(foreach ($connection in $script:connections) { @{ id = ('{0}/{1}' -f $path, $connection.name); properties = @{ privateLinkServiceConnectionState = @{ status = $connection.status; description = $connection.description } } } })
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value } -Depth 8))
            }
            '/privateEndpointConnections/(?<connection>[^/]+)$' {
                $connectionName = $Matches['connection']
                if ($Method -eq 'put') {
                    $state = ($Body | ConvertFrom-Json -AsHashtable)['properties']['privateLinkServiceConnectionState']
                    foreach ($connection in @($script:connections | Where-Object name -EQ $connectionName)) {
                        $connection.status = $state['status']
                        $connection.description = $state['description']
                    }
                }
                return (New-AzResult -StdOut '{}')
            }
            '/vaults/kv-dbhub-ctl-[0-9a-f]{6}$' {
                if (-not $script:vaultExists) {
                    if ($Method -eq 'delete') {
                        return (New-AzResult)
                    }
                    return (Get-NotFound 'kv-dbhub-ctl')
                }
                # systemData (2026-11-19): who last changed the vault, as Azure records it, which names the environment's deployer.
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ properties = @{ publicNetworkAccess = $script:vaultAccess }; systemData = $script:vaultSystemData } -Depth 4))
            }
            '/secrets/dbhub-activity-webhook$' {
                if (-not $script:secretExists) {
                    return (Get-NotFound 'dbhub-activity-webhook')
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ properties = @{ attributes = @{ exp = [DateTimeOffset]::new($script:webhookExpiry).ToUnixTimeSeconds() } } } -Depth 4))
            }
            '/secrets/(dbhub-session-status|dbhub-session-metrics)$' {
                # The session's secrets (2026-11-14), which setup creates when they're missing.
                if ($Method -eq 'put') {
                    $script:ops.Add(('arm put session secret {0}' -f $Matches[1]))
                    return (New-AzResult -StdOut '{}')
                }
                if (-not $script:secretExists) {
                    return (Get-NotFound $Matches[1])
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ name = $Matches[1]; properties = @{ contentType = 'application/json' } } -Depth 4))
            }
            '/webhooks/generateUri$' {
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject $script:webhookUrl))
            }
            '/webhooks$' {
                $value = @($script:webhooks | ForEach-Object { @{ name = $_; properties = @{ isEnabled = $true; expiryTime = $script:webhookExpiry.ToString('o'); runbook = @{ name = 'DbHub-Control' } } } })
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value } -Depth 6))
            }
            '/webhooks/' {
                return (New-AzResult -StdOut '{}')
            }
            '/schedules/dbhub-autostop-backup$' {
                # A control session's backup auto-stop (ADR 0026), and a start-demo.ps1 session's (2026-11-19).
                if ($Method -eq 'delete' -and $script:backupDeleteFails) {
                    return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to delete the schedule.')
                }
                if ($Method -eq 'put') {
                    $properties = ($Body | ConvertFrom-Json -AsHashtable)['properties']
                    $script:backupStop = ConvertTo-FakeUtc $properties['startTime']
                    $script:backupDescription = [string]$properties['description']
                    return (New-AzResult -StdOut '{}')
                }
                if (-not $script:backupStop) {
                    return (Get-NotFound 'dbhub-autostop-backup')
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ properties = @{ startTime = $script:backupStop.ToString('o'); description = $script:backupDescription } }))
            }
            '/schedules/dbhub-autostop$' {
                if ($Method -eq 'delete' -and $script:autoStopDeleteFails) {
                    return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to delete the schedule.')
                }
                if ($Method -eq 'put') {
                    # start-demo.ps1's own auto-stop (2026-11-19): what it wrote is what a later read returns.
                    if ($script:autoStopPutFails) {
                        return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to write the schedule.')
                    }
                    $properties = ($Body | ConvertFrom-Json -AsHashtable)['properties']
                    $script:autoStop = ConvertTo-FakeUtc $properties['startTime']
                    $script:autoStopDescription = [string]$properties['description']
                    return (New-AzResult -StdOut '{}')
                }
                if (-not $script:autoStop) {
                    return (Get-NotFound 'dbhub-autostop')
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ properties = @{ startTime = $script:autoStop.ToString('o'); description = $script:autoStopDescription } }))
            }
            '/schedules/dbhub-t4-safety-stop$' {
                if ($script:safetyStopReadFails) {
                    return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to read the schedule.')
                }
                if (-not $script:safetyStop) {
                    return (Get-NotFound 'dbhub-t4-safety-stop')
                }
                # Azure Automation reports the zone in its IANA form, whatever form it was given (Phase 25d, live).
                return (New-AzResult -StdOut '{"properties":{"isEnabled":true,"timeZone":"America/New_York","nextRun":"2026-10-27T23:15:00Z"}}')
            }
            '/automationAccounts/aa-dbhub-control/jobs$' {
                # An old finished DbHub-Stop job and a running DbHub-Control job are always listed; $script:stopJobStates
                # gives a DbHub-Stop job's status for each read, the last one repeating.
                $script:jobReads++
                if (-not $script:accountExists) {
                    return (Get-NotFound 'aa-dbhub-control')
                }
                if ($script:jobsReadFailAt -gt 0 -and $script:jobReads -ge $script:jobsReadFailAt) {
                    return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (AuthorizationFailed) The client has no access to read the jobs.')
                }
                $value = [System.Collections.Generic.List[object]]::new()
                $value.Add(@{ properties = @{ jobId = 'cccccccc-cccc-cccc-cccc-cccccccccccc'; status = 'Completed'; runbook = @{ name = 'DbHub-Stop' } } })
                $value.Add(@{ properties = @{ jobId = 'dddddddd-dddd-dddd-dddd-dddddddddddd'; status = 'Running'; runbook = @{ name = 'DbHub-Control' } } })
                $states = @($script:stopJobStates)
                if ($states.Count -gt 0) {
                    $job = @{ jobId = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'; status = $states[[Math]::Min($script:jobReads, $states.Count) - 1]; runbook = @{ name = 'DbHub-Stop' } }
                    if ($script:stopJobCreated) {
                        $job['creationTime'] = $script:stopJobCreated
                    }
                    $value.Add(@{ properties = $job })
                }
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value.ToArray() } -Depth 6))
            }
            '/jobSchedules$' {
                $value = @(
                    if ($script:safetyStop -and $script:safetyStopLinked) { @{ properties = @{ jobScheduleId = 'ffffffff-0000-0000-0000-000000000006'; schedule = @{ name = 'dbhub-t4-safety-stop' }; runbook = @{ name = 'DbHub-Stop' } } } }
                    if ($script:autoStop) { @{ properties = @{ jobScheduleId = 'ffffffff-0000-0000-0000-000000000007'; schedule = @{ name = 'dbhub-autostop' }; runbook = @{ name = 'DbHub-Stop' } } } }
                    if ($script:backupStop) { @{ properties = @{ jobScheduleId = 'ffffffff-0000-0000-0000-000000000008'; schedule = @{ name = 'dbhub-autostop-backup' }; runbook = @{ name = 'DbHub-Stop' } } } }
                    foreach ($recheck in @($script:monitorSchedules)) { @{ properties = @{ jobScheduleId = ('ffffffff-0000-0000-0000-00000000010{0}' -f $recheck.Substring($recheck.Length - 1)); schedule = @{ name = $recheck }; runbook = @{ name = 'DbHub-Monitor' } } } }
                )
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value } -Depth 6))
            }
            '/automationAccounts/aa-dbhub-control/schedules$' {
                $value = @(
                    @{ name = 'dbhub-t4-safety-stop' }
                    if ($script:autoStop) { @{ name = 'dbhub-autostop' } }
                    foreach ($recheck in @($script:monitorSchedules)) { @{ name = $recheck } }
                )
                return (New-AzResult -StdOut (ConvertTo-Json -InputObject @{ value = $value } -Depth 4))
            }
            '/deletedVaults/.+/purge$' {
                if (-not $script:vaultPurgeable) {
                    return (Get-NotFound 'kv-dbhub-ctl')
                }
                return (New-AzResult -StdOut '{}')
            }
        }
        if ($Method -in 'put', 'post', 'delete', 'patch') {
            return (New-AzResult -StdOut '{}')
        }
        return (Get-NotFound $path)
    }

    function Reset-FakeAzure {
        $script:azCalls = [System.Collections.Generic.List[string]]::new()
        $script:ops = [System.Collections.Generic.List[string]]::new()
        $script:policyRules = @()
        $script:rest = [System.Collections.Generic.List[object]]::new()
        $script:bodyFiles = [System.Collections.Generic.List[string]]::new()
        $script:deployments = [System.Collections.Generic.List[object]]::new()
        $script:assignments = [System.Collections.Generic.List[object]]::new()
        $script:canAssign = $true
        $script:roleExists = $true
        $script:roleReadFails = $false
        $script:customRoleId = 'eeeeeeee-0000-0000-0000-000000000005'
        # The operator role's actions as Azure holds them (all approved ones by default), and the session writer role
        # (2026-11-14).
        $script:roleActions = @($script:approvedActions)
        $script:writerExists = $true
        $script:writerRoleId = 'eeeeeeee-0000-0000-0000-000000000006'
        $script:identityExists = $true
        $script:identityRefuses = @()
        $script:groupGoesAtDelete = $false
        $script:demoGroupExists = $true
        $script:secretExists = $true
        $script:accountExists = $true
        $script:groupExists = $true
        $script:vaultExists = $true
        $script:vaultPurgeable = $true
        $script:controlGroupGone = $false
        $script:leftInGroup = 0
        $script:vaultAccess = 'Enabled'
        $script:vaultSystemData = $null
        $script:webhooks = @()
        $script:webhookExpiry = [datetime]::new(2027, 1, 25, 15, 0, 0, [System.DateTimeKind]::Utc)
        $script:webhookUrl = ''
        $script:autoStop = $null
        $script:autoStopDescription = ''
        $script:autoStopDeleteFails = $false
        $script:autoStopPutFails = $false
        $script:controlRunbookOld = $false
        $script:controlRunbookMissing = $false
        $script:backupStop = $null
        $script:backupDescription = ''
        $script:backupDeleteFails = $false
        $script:monitorSchedules = @()
        $script:stopJobStates = @()
        $script:stopJobCreated = $null
        $script:jobReads = 0
        $script:jobsReadFailAt = 0
        $script:safetyStop = $true
        $script:safetyStopLinked = $true
        $script:safetyStopReadFails = $false
        $script:connections = [System.Collections.Generic.List[object]]::new()
        $script:controlTemplateError = ''
        $script:statusVariable = ''
        # What the variable is once a deployment ran ($null: as it was), whether creating it fails, and whether the
        # deployment fails (the review of 40124992).
        $script:statusVariableAfterDeploy = $null
        $script:statusVariablePutFails = $false
        $script:deployFails = $false
    }

    function Register-FakeAzure {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { $script:logs.Add([string]$Message) }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith {
            $words = @($ArgumentList)
            $text = $words -join ' '
            $script:azCalls.Add($text)
            # The real Invoke-DemoAzCli refuses these (ConvertTo-DemoBatchArgument): cmd.exe can't pass them to az.cmd
            # (Phase 25d, live: the role checks' encoded filters failed that way, which this mock didn't catch).
            foreach ($word in $words) {
                if ([string]$word -match '["%]') {
                    throw "An Azure CLI argument contains '`"' or '%', which cmd.exe can't pass to az.cmd unchanged. Put the value in a file and pass '@<path>' instead."
                }
            }
            if ($words[0] -eq 'rest') {
                $bodyText = ''
                $bodyArgument = Get-ArgumentValue $words '--body'
                if ($bodyArgument) {
                    $file = $bodyArgument.Substring(1)
                    $script:bodyFiles.Add($file)
                    $bodyText = Get-Content -LiteralPath $file -Raw
                }
                $queryText = ''
                $queryArgument = Get-ArgumentValue $words '--url-parameters'
                if ($queryArgument) {
                    $parameters = Get-Content -LiteralPath $queryArgument.Substring(1) -Raw | ConvertFrom-Json -AsHashtable
                    $queryText = '?' + ((@($parameters.Keys) | ForEach-Object { '{0}={1}' -f $_, $parameters[$_] }) -join '&')
                }
                $script:rest.Add([pscustomobject]@{ Method = (Get-ArgumentValue $words '--method'); Url = (Get-ArgumentValue $words '--url'); Query = $queryText; Body = $bodyText })
                if ((Get-ArgumentValue $words '--method') -ne 'get') {
                    $script:ops.Add(('arm {0} {1}' -f (Get-ArgumentValue $words '--method'), ([uri](Get-ArgumentValue $words '--url')).AbsolutePath))
                }
                return (Invoke-FakeArm -Method (Get-ArgumentValue $words '--method') -Url (Get-ArgumentValue $words '--url') -Body $bodyText -Query $queryText)
            }
            switch -Wildcard ($text) {
                'provider show*' { return (New-AzResult -StdOut "Registered`n") }
                'group exists*' { return (New-AzResult -StdOut ($(if ($script:groupExists) { 'true' } else { 'false' }) + "`n")) }
                'deployment group create*' {
                    $file = (Get-ArgumentValue $words '--parameters').Substring(1)
                    $script:deployments.Add([pscustomobject]@{ Text = $text; File = $file; Parameters = (Get-Content -LiteralPath $file -Raw) })
                    if ($script:controlTemplateError -and $text -match 'control\.bicep') {
                        return (New-AzResult -ExitCode 1 -StdErr $script:controlTemplateError)
                    }
                    if ($script:deployFails) {
                        return (New-AzResult -ExitCode 1 -StdErr 'ERROR: (InvalidTemplateDeployment) The template deployment failed.')
                    }
                    if ($null -ne $script:statusVariableAfterDeploy) {
                        $script:statusVariable = $script:statusVariableAfterDeploy
                    }
                    return (New-AzResult -StdOut '{"identityClientId":{"value":"99999999-9999-9999-9999-999999999999"}}')
                }
                'deployment group delete*' { return (New-AzResult) }
                # The group's resources by name (2026-11-17): a deleted account's runbook can still be listed for a moment,
                # and doesn't count; $script:leftInGroup is what else is there.
                'resource list*' {
                    if ($script:controlGroupGone) {
                        return (New-AzResult -ExitCode 3 -StdErr "ERROR: (ResourceGroupNotFound) Resource group 'rg-dbhub-control' could not be found.")
                    }
                    $names = @('aa-dbhub-control/DbHub-Control') + @(if ($script:leftInGroup -gt 0) { 1..$script:leftInGroup | ForEach-Object { 'id-github-oidc-{0}' -f $_ } })
                    return (New-AzResult -StdOut (ConvertTo-Json -InputObject @($names) -Compress))
                }
                'group delete*' { return (New-AzResult) }
                # A custom role's assignments, counted before its definition goes (2026-11-17): the fake's own ones.
                'role assignment list --all --role *' {
                    $roleId = Get-ArgumentValue $words '--role'
                    $held = @($script:assignments | Where-Object { ([string]$_.roleDefinitionId).EndsWith('/' + $roleId, [System.StringComparison]::OrdinalIgnoreCase) }).Count
                    return (New-AzResult -StdOut ("{0}`n" -f $held))
                }
            }
            return (New-AzResult -ExitCode 1 -StdErr ('ERROR: the fake has no answer for: {0}' -f $text))
        }
    }
}

Describe 'The control''s names' {
    It 'derives the vault''s suffix from the subscription and prefix, so its global name is stable' {
        $name = Get-ControlName (New-ControlConfig)
        $hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes(('{0}|dbhub|control' -f $script:sub)))
        $suffix = -join ($hash[0..2] | ForEach-Object { $_.ToString('x2') })
        $name.KeyVault | Should -Be ('kv-dbhub-ctl-{0}' -f $suffix)
        $name.ResourceGroup | Should -Be 'rg-dbhub-control'
        $name.AutomationAccount | Should -Be 'aa-dbhub-control'
        $name.Identity | Should -Be 'id-dbhub-automation'
        $name.DemoResourceGroupId | Should -Be ('/subscriptions/{0}/resourceGroups/rg-dbhub-demo' -f $script:sub)
        $name.SecretId | Should -Be ('/subscriptions/{0}/resourceGroups/rg-dbhub-control/providers/Microsoft.KeyVault/vaults/kv-dbhub-ctl-{1}/secrets/dbhub-activity-webhook' -f $script:sub, $suffix)
        $upper = New-ControlConfig
        $upper['subscriptionId'] = $script:sub.ToUpperInvariant()
        (Get-ControlName $upper).KeyVault | Should -Be $name.KeyVault
    }

    It 'fits Key Vault''s 24-character limit with the longest prefix the schema allows' {
        $config = New-ControlConfig
        $config['prefix'] = 'abcdefgh'
        (Get-ControlName $config).KeyVault.Length | Should -BeLessOrEqual 24
    }

    It 'tags the control without environment or deploymentId, so destroy.ps1''s residual check never matches it' {
        $tags = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Get-DemoActivityControlTag -Config $Config }
        $tags['component'] | Should -Be 'activity-control'
        $tags.Contains('environment') | Should -BeFalse
        $tags.Contains('deploymentId') | Should -BeFalse
    }
}

Describe 'The custom role "DbHub Demo Activity Operator" (owner-approved, 2026-10-26)' {
    It 'has exactly the approved actions and nothing else' {
        $definition = InModuleScope -ModuleName DbHubDemo -Parameters @{ Sub = $script:sub } { Get-DemoActivityControlRoleDefinition -SubscriptionId $Sub }
        $permissions = $definition['properties']['permissions']
        @($permissions).Count | Should -Be 1
        @($permissions[0]['actions']) | Should -Be $script:approvedActions
        @($permissions[0]['notActions']).Count | Should -Be 0
        @($permissions[0]['dataActions']).Count | Should -Be 0
        @($permissions[0]['notDataActions']).Count | Should -Be 0
        @($definition['properties']['assignableScopes']) | Should -Be @(('/subscriptions/{0}' -f $script:sub))
        foreach ($action in $permissions[0]['actions']) {
            $action | Should -Not -Match '\*' -Because 'no wildcard'
            $action | Should -Not -Match '^Microsoft\.Authorization/' -Because 'it never grants roles'
            $action | Should -Not -Match 'runCommand/action' -Because 'the runbook uses managed Run Command only'
        }
    }

    It 'matches the list ADR 0020 records' {
        $adr = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'docs/adr/0020-on-demand-activity-control.md') -Raw
        $section = [regex]::Match($adr, '(?s)### The role\b(.+?)(?=\n### |\n## |\z)').Groups[1].Value
        $section | Should -Not -BeNullOrEmpty
        $listed = @([regex]::Matches($section, '`(Microsoft\.[A-Za-z]+/[A-Za-z/]+)`') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        @($listed | Sort-Object) | Should -Be @($script:approvedActions | Sort-Object)
    }

    It 'plans A1 to A4 at exactly their approved scopes' {
        $config = New-ControlConfig
        $config['control']['notebookUserObjectIds'] = @('BBBBBBBB-0000-0000-0000-000000000002', $script:callerId)
        $name = Get-ControlName $config
        $plan = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config; Name = $name; Role = $script:customRoleId; Principal = $script:identityPrincipal; Caller = $script:callerId } {
                Get-DemoActivityControlGrantPlan -Name $Name -Config $Config -RoleId $Role -WriterRoleId 'eeeeeeee-0000-0000-0000-000000000005' -PrincipalId $Principal -CallerObjectId $Caller -CallerPrincipalType 'User'
            })
        @($plan | ForEach-Object Id) | Should -Be @('A1', 'A2', 'A3', 'A3', 'A3', 'A3', 'A3', 'A3', 'A4', 'A4')
        $plan[0].Scope | Should -Be $name.DemoResourceGroupId
        $plan[0].PrincipalId | Should -Be $script:identityPrincipal
        $plan[0].PrincipalType | Should -Be 'ServicePrincipal'
        $plan[0].Role | Should -Be 'DbHub Demo Activity Operator'
        $plan[1].Scope | Should -Be $name.AutomationAccountId
        $plan[1].PrincipalType | Should -Be 'ServicePrincipal'
        foreach ($item in $plan[2..7]) {
            $item.Role | Should -Be 'Key Vault Secrets User'
            $item.RoleDefinitionId | Should -Match '/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6$'
        }
        @($plan[2..4] | ForEach-Object Scope) | Should -Be @($name.SecretId, $name.StatusSecretId, $name.MetricsSecretId)
        @($plan[2..4] | ForEach-Object PrincipalId | Select-Object -Unique) | Should -Be @($script:callerId)
        $plan[2].PrincipalType | Should -Be 'User'
        @($plan[5..7] | ForEach-Object PrincipalId | Select-Object -Unique) | Should -Be @('bbbbbbbb-0000-0000-0000-000000000002') -Because 'the caller is listed once'
        # A4 (2026-11-14): the session writer role for the identity at the two session secrets only.
        foreach ($item in $plan[8..9]) {
            $item.Role | Should -Be 'DbHub Demo Session Writer'
            $item.RoleDefinitionId | Should -Match '/roleDefinitions/eeeeeeee-0000-0000-0000-000000000005$'
            $item.PrincipalId | Should -Be $script:identityPrincipal
            $item.PrincipalType | Should -Be 'ServicePrincipal'
        }
        @($plan[8..9] | ForEach-Object Scope) | Should -Be @($name.StatusSecretId, $name.MetricsSecretId)
        @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config; Name = $name } { Get-DemoActivityControlGrantPlan -Name $Name -Config $Config -RoleId 'x' -PrincipalId 'y' -Assignment 'A1' }).Count | Should -Be 1
    }

    It 'has a second role, "DbHub Demo Session Writer", with only the two secret actions (2026-11-14)' {
        $definition = InModuleScope -ModuleName DbHubDemo -Parameters @{ Sub = $script:sub } { Get-DemoActivityControlRoleDefinition -SubscriptionId $Sub -Writer }
        $definition['properties']['roleName'] | Should -Be 'DbHub Demo Session Writer'
        @($definition['properties']['permissions'][0]['actions']) | Should -Be @('Microsoft.KeyVault/vaults/secrets/read', 'Microsoft.KeyVault/vaults/secrets/write')
        @($definition['properties']['permissions'][0]['dataActions']).Count | Should -Be 0
        @($definition['properties']['assignableScopes']) | Should -Be @(('/subscriptions/{0}' -f $script:sub))
    }
}

Describe 'The vault''s network mode (control.vaultNetworkMode)' {
    BeforeAll {
        # Shaped like a tenant's Key Vault network policy assignment (2026-10-26 probe), with placeholder names.
        $script:modifyRule = [pscustomobject]@{
            Policy = 'Key Vaults should disable public network access (example)'; Effect = 'Modify'; Types = @('Microsoft.KeyVault/vaults'); AnyType = $false
            Fields = @('Microsoft.KeyVault/vaults/publicNetworkAccess'); Condition = @{}
            Then = @{ details = @{ operations = @(@{ field = 'Microsoft.KeyVault/vaults/publicNetworkAccess'; operation = 'addOrReplace'; value = 'Disabled' }) }; effect = "[parameters('effect')]" }
            Parameters = @{ AllowedTagName = 'ExampleControl'; AllowedTagValue = 'Ignore'; effect = 'modify' }
        }
        $script:hsmRule = [pscustomobject]@{
            Policy = 'Managed HSMs need purge protection (example)'; Effect = 'Deny'; Types = @('Microsoft.KeyVault/managedHSMs'); AnyType = $false
            Fields = @('Microsoft.KeyVault/managedHsms/enablePurgeProtection'); Condition = @{ field = 'type'; equals = 'Microsoft.KeyVault/managedHSMs' }; Then = @{}; Parameters = @{}
        }
        $script:denyRule = [pscustomobject]@{
            Policy = 'Deny public vaults (example)'; Effect = 'Deny'; Types = @('Microsoft.KeyVault/vaults'); AnyType = $false
            Fields = @('Microsoft.KeyVault/vaults/publicNetworkAccess')
            Condition = @{ allOf = @(@{ field = 'type'; equals = 'Microsoft.KeyVault/vaults' }, @{ field = 'Microsoft.KeyVault/vaults/publicNetworkAccess'; notEquals = 'Disabled' }) }
            Then = @{}; Parameters = @{}
        }
        $script:storageRule = [pscustomobject]@{
            Policy = 'Storage example'; Effect = 'Modify'; Types = @('Microsoft.Storage/storageAccounts'); AnyType = $false; Fields = @(); Condition = @{}
            Then = @{ details = @{ operations = @(@{ field = 'Microsoft.Storage/storageAccounts/publicNetworkAccess'; operation = 'addOrReplace'; value = 'Disabled' }) } }; Parameters = @{}
        }
        $script:unresolvedRule = [pscustomobject]@{
            Policy = 'Parameterized example'; Effect = 'Modify'; Types = @('Microsoft.KeyVault/vaults'); AnyType = $false; Fields = @(); Condition = @{}
            Then = @{ details = @{ operations = @(@{ field = 'Microsoft.KeyVault/vaults/publicNetworkAccess'; operation = 'addOrReplace'; value = "[parameters('access')]" }) } }; Parameters = @{}
        }
        function Resolve-Mode([string] $Mode, [object[]] $Rule = @(), [switch] $Unknown) {
            InModuleScope -ModuleName DbHubDemo -Parameters @{ Mode = $Mode; Rule = $Rule; Unknown = [bool]$Unknown } { Resolve-DemoActivityControlVaultMode -ConfiguredMode $Mode -Rule $Rule -PolicyUnknown:$Unknown }
        }
    }

    It '<Case>' -ForEach @(
        @{ Case = 'auto with no forcing policy: public (a folder of the existing workspace)'; Mode = 'auto'; Rules = 'none'; Unknown = $false; Expected = 'public'; Status = 'Pass' }
        @{ Case = 'auto with a Modify to Disabled: private (the DBHub Control workspace)'; Mode = 'auto'; Rules = 'modify'; Unknown = $false; Expected = 'private'; Status = 'Pass' }
        @{ Case = 'auto with a Deny on public vaults: private'; Mode = 'auto'; Rules = 'deny'; Unknown = $false; Expected = 'private'; Status = 'Pass' }
        @{ Case = 'auto with a Modify to a value it can''t resolve: private'; Mode = 'auto'; Rules = 'unresolved'; Unknown = $false; Expected = 'private'; Status = 'Pass' }
        @{ Case = 'auto with policies for other types only: public'; Mode = 'auto'; Rules = 'others'; Unknown = $false; Expected = 'public'; Status = 'Pass' }
        @{ Case = 'auto when the policy can''t be read: private, with a Warning'; Mode = 'auto'; Rules = 'none'; Unknown = $true; Expected = 'private'; Status = 'Warning' }
        @{ Case = 'private: private whatever the policy says'; Mode = 'private'; Rules = 'none'; Unknown = $false; Expected = 'private'; Status = 'Pass' }
        @{ Case = 'public with no forcing policy: public'; Mode = 'public'; Rules = 'others'; Unknown = $false; Expected = 'public'; Status = 'Pass' }
        @{ Case = 'public when the policy can''t be read: public, with a Warning'; Mode = 'public'; Rules = 'none'; Unknown = $true; Expected = 'public'; Status = 'Warning' }
        @{ Case = 'public where a Modify would flip the vault: Fail, and nothing is created'; Mode = 'public'; Rules = 'modify'; Unknown = $false; Expected = 'public'; Status = 'Fail' }
    ) {
        $rules = switch ($Rules) {
            'modify' { @($script:modifyRule, $script:hsmRule) }
            'deny' { @($script:denyRule) }
            'unresolved' { @($script:unresolvedRule) }
            'others' { @($script:hsmRule, $script:storageRule) }
            default { @() }
        }
        $result = Resolve-Mode -Mode $Mode -Rule $rules -Unknown:$Unknown
        $result.Mode | Should -Be $Expected
        $result.Status | Should -Be $Status
        $result.Evidence['configuredMode'] | Should -Be $Mode
        $result.DocUrl | Should -Be 'https://learn.microsoft.com/fabric/security/security-managed-vnets-fabric-overview'
    }

    It 'names the forcing policy and its exclusion tag, and never offers to add the tag' {
        $result = Resolve-Mode -Mode 'public' -Rule @($script:modifyRule)
        $result.Evidence['forcingPolicies'] | Should -Be @('Key Vaults should disable public network access (example) (Modify)')
        $result.Evidence['exclusionTags'] | Should -Be @('ExampleControl=Ignore')
        $result.Message | Should -Match 'never adds that tag'
        $result.Remediation | Should -Match 'auto or private'
    }
}

Describe 'The runbooks'' settings' {
    It 'hold the allow-lists from the scenario catalog, the bounds, the pinned API versions, and the template, and no secret' {
        $config = New-ControlConfig
        $setting = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config } { Get-DemoActivityControlRunbookSetting -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -IdentityClientId '99999999-9999-9999-9999-999999999999' }
        # T5 (2026-11-18, ADR 0027) since ru-storm lists it; the example configuration leaves it on.
        @($setting['targets'].Keys) | Should -Be @('T1', 'T2', 'T3', 'T4', 'T5')
        $setting['scenarios'].Contains('healthy-baseline') | Should -BeFalse
        $folders = @(Get-ChildItem -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scenarios') -Directory | Where-Object Name -NE 'healthy-baseline' | ForEach-Object Name)
        @($setting['scenarios'].Keys | Sort-Object) | Should -Be @($folders | Sort-Object)
        @($setting['scenarios']['ru-storm']['targets']) | Should -Be @('T5')
        # Run all's showcase (2026-11-04): its bounds from scenarios/activity-profiles.json.
        @($setting['profiles'].Keys) | Should -Be @('showcase')
        $setting['profiles']['showcase']['maxMinutes'] | Should -Be 120
        $setting['profiles']['showcase']['defaultMinutes'] | Should -Be 90
        @($setting['profiles']['showcase']['targets']) | Should -Be @('T1', 'T2', 'T3', 'T4', 'T5')
        # T5's ru-storm slots in each cycle, with their recovery (2026-11-19, risk R896), from which the runbook says when T5 is back at its baseline after its last one.
        @($setting['profiles']['showcase']['t5Slots'] | ForEach-Object { '{0}+{1}+{2}' -f $_['startMinute'], $_['durationMinutes'], $_['recoveryMinutes'] }) | Should -Be @('3+10+2', '18+8+2')
        $setting['t5AccountPrefix'] | Should -Be 'cosmos01-'
        # T5's container (2026-11-19, ADR 0027): config/versions.json's definition, which a session creates it again from.
        $cosmos = InModuleScope -ModuleName DbHubDemo { Get-DemoCosmosSetting }
        $container = $setting['t5Container']
        @($container.Keys) | Should -Be @('databaseName', 'containerName', 'partitionKeyPath', 'partitionKeyVersion', 'throughput', 'indexingPolicy')
        '{0}/{1} {2} v{3} {4}' -f $container['databaseName'], $container['containerName'], $container['partitionKeyPath'], $container['partitionKeyVersion'], $container['throughput'] | Should -Be 'contosocare/patient-events /patientId v2 400'
        (ConvertTo-Json -InputObject $container['indexingPolicy'] -Depth 6 -Compress) | Should -Be (ConvertTo-Json -InputObject $cosmos['indexingPolicy'] -Depth 6 -Compress)
        $setting['apiVersions']['Microsoft.DocumentDB/databaseAccounts'] | Should -Be '2025-10-15'
        $setting['minDurationMinutes'] | Should -Be 5
        $setting['maxDurationMinutes'] | Should -Be 120
        $setting['maxBodyBytes'] | Should -Be 4096
        $setting['autoStopBufferMinutes'] | Should -Be 10
        $setting['shutdownMarginMinutes'] | Should -Be 2
        # Live, 2026-11-03: T2's guest takes minutes to come up after its host, so its wait is longer (ADR 0020).
        $setting['readySeconds']['T1'] | Should -Be 600
        $setting['readySeconds']['T2'] | Should -Be 1200
        $setting['readySeconds']['T3'] | Should -Be 600
        $setting['readySeconds']['T4'] | Should -Be 600
        $setting['readySeconds']['T5'] | Should -Be 600
        $setting['monitorRunbook'] | Should -Be 'DbHub-Monitor'
        $setting['monitorSchedulePrefix'] | Should -Be 'dbhub-monitor-'
        $setting['monitorRecheckMinutes'] | Should -Be 30
        $setting['monitoring']['featureFlag'] | Should -Be 'DatabaseWatcheronAzureVM'
        $setting['monitoring']['statusPlugin'] | Should -Be 'DatabaseMonitorArcPlugin'
        # 8 since 2026-11-04 (5 before): the look waits for a status reported after sqlvm01's start, not the one from before the stop.
        $setting['monitoring']['settleMinutes'] | Should -Be 8
        $setting['monitoring']['verifyMinutes'] | Should -Be 5
        foreach ($type in $setting['apiVersions'].Keys) {
            $setting['apiVersions'][$type] | Should -Match '^\d{4}-\d{2}-\d{2}(-preview)?$' -Because $type
        }
        $setting['controlScriptTemplate'] | Should -Match '__REQUEST__'
        $setting['controlScriptTemplate'] | Should -Not -Match '__ACTION__'
        $setting['controlScriptTemplate'] | Should -Match "-Action 'Runner'"
        $json = ConvertTo-Json -InputObject $setting -Depth 16 -Compress
        $json | Should -Not -Match '(?i)"[^"]*(password|secret|token)[^"]*"\s*:' -Because 'no setting is a credential'
        $json | Should -Not -Match '(?i)token=|vault\.azure\.net'
    }

    It 'leave T5 out, and its account unnamed, when the configuration turns it off (t5Enabled false, ADR 0027)' {
        $config = New-ControlConfig
        $config['t5Enabled'] = $false
        $setting = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config } { Get-DemoActivityControlRunbookSetting -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -IdentityClientId '99999999-9999-9999-9999-999999999999' }
        @($setting['targets'].Keys) | Should -Be @('T1', 'T2', 'T3', 'T4')
        $setting['readySeconds'].Contains('T5') | Should -BeFalse
        $setting['t5AccountPrefix'] | Should -Be ''
        $setting['t5Container'] | Should -BeNullOrEmpty
    }

    It 'give the guide each scenario''s Database Hub signal for T5 apart from the SQL targets'' and T4''s (2026-11-18)' {
        $showcase = InModuleScope -ModuleName DbHubDemo { Get-DemoActivityControlShowcase }
        @($showcase['incidents'] | Where-Object { $_['target'] -eq 'T5' } | ForEach-Object { '{0}@{1}+{2}+{3}' -f $_['scenario'], $_['startMinute'], $_['durationMinutes'], $_['recoveryMinutes'] }) | Should -Be @('ru-storm@3+10+2', 'ru-storm@18+8+2') -Because 'the guide lists a ru-storm only when it and its recovery fit, as the runner runs it (2026-11-19)'
        @($showcase['incidents'] | Where-Object { $_['target'] -ne 'T5' -and $_.Contains('recoveryMinutes') }) | Should -BeNullOrEmpty
        $storm = $showcase['scenarios']['ru-storm']
        $storm['t5']['signal'] | Should -Match '^T5: Normalized RU consumption'
        $storm['t5']['surface'] | Should -Be 'Performance'
        $storm.Contains('sql') | Should -BeFalse -Because 'a T5 signal is never the SQL targets'' one'
        $storm.Contains('t4') | Should -BeFalse
    }
}

Describe 'Granting the roles (setup-activity-control.ps1 -GrantRole)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { [pscustomobject]@{ checkId = 'PREFLIGHT.GUARD.CONTEXT'; status = 'Pass'; message = 'ok'; remediation = '' } }
    }

    It 'never writes or assigns the shared custom roles when control.roleNameSuffix gives this environment its own (2026-11-14)' {
        # The subscription's shared roles exist, as another environment's (live: the owner's control identity holds "DbHub
        # Demo Activity Operator", with its first 22 actions, at its own demo resource group).
        $script:roleActions = @($script:approvedActions | Select-Object -First 22)
        $sharedOperator = $script:customRoleId
        $sharedWriter = $script:writerRoleId
        $config = New-ControlConfig
        $config['control']['roleNameSuffix'] = 'dbhubup'
        $results = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        $writes = @($script:rest | Where-Object { $_.Method -ne 'get' -and $_.Url -match '/roleDefinitions/' })
        @($writes | Where-Object { $_.Url -match ('/roleDefinitions/({0}|{1})' -f [regex]::Escape($sharedOperator), [regex]::Escape($sharedWriter)) }) | Should -BeNullOrEmpty -Because 'the shared roles belong to every environment in the subscription'
        @($writes | ForEach-Object { ($_.Body | ConvertFrom-Json -AsHashtable)['properties']['roleName'] }) | Should -Be @('DbHub Demo Activity Operator (dbhubup)', 'DbHub Demo Session Writer (dbhubup)')
        @($script:assignments | Where-Object { $_.roleDefinitionId -match ('/({0}|{1})$' -f [regex]::Escape($sharedOperator), [regex]::Escape($sharedWriter)) }) | Should -BeNullOrEmpty
        @($script:assignments | Where-Object { $_.principalId -eq $script:identityPrincipal }).Count | Should -Be 4 -Because 'A1, A2, and A4 at its two secrets, all with the suffixed roles'
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION').message | Should -Match 'The custom role "DbHub Demo Activity Operator \(dbhubup\)"'
    }

    It 'creates the roles with exactly the approved actions, then assigns A1 to A4 at their scopes only' {
        $script:roleExists = $false
        $script:writerExists = $false
        $config = New-ControlConfig
        $name = Get-ControlName $config
        $results = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        $definition = @($script:rest | Where-Object { $_.Method -eq 'put' -and $_.Url -match '/roleDefinitions/' })
        $definition.Count | Should -Be 2
        $body = $definition[0].Body | ConvertFrom-Json -AsHashtable
        @($body['properties']['permissions'][0]['actions']) | Should -Be $script:approvedActions
        @($body['properties']['assignableScopes']) | Should -Be @(('/subscriptions/{0}' -f $script:sub))
        $writer = $definition[1].Body | ConvertFrom-Json -AsHashtable
        $writer['properties']['roleName'] | Should -Be 'DbHub Demo Session Writer'
        @($writer['properties']['permissions'][0]['actions']) | Should -Be @('Microsoft.KeyVault/vaults/secrets/read', 'Microsoft.KeyVault/vaults/secrets/write')
        @($script:assignments | ForEach-Object scope) | Should -Be @($name.DemoResourceGroupId, $name.AutomationAccountId, $name.SecretId, $name.StatusSecretId, $name.MetricsSecretId, $name.StatusSecretId, $name.MetricsSecretId)
        $script:assignments[0].principalId | Should -Be $script:identityPrincipal
        $script:assignments[0].principalType | Should -Be 'ServicePrincipal'
        $script:assignments[1].principalType | Should -Be 'ServicePrincipal'
        foreach ($index in 2..4) {
            $script:assignments[$index].principalId | Should -Be $script:callerId
            $script:assignments[$index].principalType | Should -Be 'User'
            $script:assignments[$index].roleDefinitionId | Should -Match '/4633458b-17de-408a-b874-0445c86b69e6$'
        }
        foreach ($index in 5..6) {
            $script:assignments[$index].principalId | Should -Be $script:identityPrincipal
            $script:assignments[$index].roleDefinitionId | Should -Match ('/{0}$' -f $script:writerRoleId)
        }
        foreach ($id in 'CONTROL.ROLE.DEFINITION', 'CONTROL.ROLE.WRITER', 'CONTROL.ROLE.A1', 'CONTROL.ROLE.A2', 'CONTROL.ROLE.A3', 'CONTROL.ROLE.A4') {
            @($results | Where-Object checkId -EQ $id | ForEach-Object status | Select-Object -Unique) | Should -Be @('Pass') -Because $id
        }
        # The grant's output says what each action added on 2026-11-14 could touch.
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION').message | Should -Match 'flexibleServers/delete: deletes T4''s read replica after a session; it could also delete T4'
        # And each one added on 2026-11-19 for T5's container (ADR 0027).
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION').message | Should -Match 'sqlDatabases/containers/delete: deletes T5''s container after a session; it could delete any container in the demo resource group, which the runbook never does'
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.WRITER').message | Should -Match 'at those two secrets only'
        foreach ($file in $script:bodyFiles) {
            Test-Path -LiteralPath $file | Should -BeFalse -Because 'each request body''s private file is deleted'
        }
    }

    It 'updates the shared operator role from main in place, keeps its assignments with no duplicate, adds the writer role, and says what changed (the default, unsuffixed path; 2026-11-16)' {
        # The owner's own upgrade: main's -GrantRole left "DbHub Demo Activity Operator" with its 22 actions, assigned to the
        # control's identity at A1 (the demo resource group) and A2 (the Automation account), and no writer role.
        $script:roleActions = @($script:approvedActions | Select-Object -First 22)
        $script:writerExists = $false
        $roleId = $script:customRoleId
        $config = New-ControlConfig
        $name = Get-ControlName $config
        $role = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $roleId
        $script:assignments.Add([pscustomobject]@{ name = '1'; scope = $name.DemoResourceGroupId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '2'; scope = $name.AutomationAccountId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $results = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        $puts = @($script:rest | Where-Object { $_.Method -eq 'put' -and $_.Url -match '/roleDefinitions/' })
        $puts.Count | Should -Be 2
        $puts[0].Url | Should -Match ('/roleDefinitions/{0}\?' -f [regex]::Escape($roleId)) -Because 'the role is updated under its own ID, not created again'
        @(($puts[0].Body | ConvertFrom-Json -AsHashtable)['properties']['permissions'][0]['actions']) | Should -Be $script:approvedActions
        ($puts[1].Body | ConvertFrom-Json -AsHashtable)['properties']['roleName'] | Should -Be 'DbHub Demo Session Writer'
        foreach ($scope in $name.DemoResourceGroupId, $name.AutomationAccountId) {
            @($script:assignments | Where-Object { $_.scope -eq $scope -and $_.principalId -eq $script:identityPrincipal -and $_.roleDefinitionId -eq $role }).Count | Should -Be 1 -Because "the assignment at $scope stays, with no duplicate"
        }
        @($script:assignments | Where-Object { $_.principalId -eq $script:identityPrincipal -and $_.roleDefinitionId -match ('/{0}$' -f [regex]::Escape($script:writerRoleId)) } | ForEach-Object scope) | Should -Be @($name.StatusSecretId, $name.MetricsSecretId)
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Pass'
        $definition.message | Should -Match '^The custom role "DbHub Demo Activity Operator" was updated in place, under the same ID, so its assignments stay, from 22 to exactly the \d+ approved actions; added: '
        @($definition.evidence['added']).Count | Should -Be ($script:approvedActions.Count - 22)
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.WRITER').message | Should -Match '^The custom role "DbHub Demo Session Writer" was created with exactly the 2 approved actions'
        foreach ($id in 'CONTROL.ROLE.A1', 'CONTROL.ROLE.A2') {
            ($results | Where-Object checkId -EQ $id).message | Should -Match 'is in place\.$' -Because $id
        }
    }

    It 'gives the environment''s deployer A3 too, as Azure records them on the control vault, and no one else (2026-11-19)' {
        # A Contributor deployed, so their deploy.ps1 couldn't give them the vault's secrets. The Owner's grant-safety-stop.ps1
        # gives them A3, beside the Owner's own and control.notebookUserObjectIds', with no change to the configuration.
        $deployer = 'cccccccc-0000-0000-0000-000000000003'
        $notebookUser = 'bbbbbbbb-0000-0000-0000-000000000002'
        $script:vaultSystemData = @{ createdBy = 'first@contoso.example'; createdByType = 'User'; lastModifiedBy = 'deployer@contoso.example'; lastModifiedByType = 'User' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -MockWith {
            if ($Method -eq 'GET' -and $Uri -eq 'https://graph.microsoft.com/v1.0/users/deployer%40contoso.example?$select=id,userPrincipalName,mail') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = '{"id":"CCCCCCCC-0000-0000-0000-000000000003","userPrincipalName":"deployer@contoso.example"}'; StdErr = ''; StatusCode = 200 }
            }
            return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'HTTP 404: Request_ResourceNotFound'; StatusCode = 404 }
        }
        $config = New-ControlConfig
        $config['control']['notebookUserObjectIds'] = @($notebookUser)
        $name = Get-ControlName $config
        $results = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        foreach ($scope in $name.SecretId, $name.StatusSecretId, $name.MetricsSecretId) {
            @($script:assignments | Where-Object { $_.scope -eq $scope -and $_.roleDefinitionId -match '/4633458b-17de-408a-b874-0445c86b69e6$' } | ForEach-Object principalId | Sort-Object) | Should -Be @($script:callerId, $notebookUser, $deployer) -Because "only you, the notebook user, and the deployer hold Key Vault Secrets User at $scope"
        }
        @($script:assignments | Where-Object principalId -EQ $deployer | ForEach-Object principalType | Select-Object -Unique) | Should -Be @('User')
        $found = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEPLOYER'
        $found.status | Should -Be 'Pass'
        $found.message | Should -Match '^The environment''s deployer is deployer@contoso\.example: the control vault''s last change'
        $found.evidence['deployerObjectId'] | Should -Be $deployer
        @($results | Where-Object { $_.checkId -eq 'CONTROL.ROLE.A3' -and $_.message -match '^A3: Key Vault Secrets User for the deployer deployer@contoso\.example at ' }).Count | Should -Be 3
    }

    It 'gives no one else A3 when the vault''s last change isn''t a person''s or doesn''t resolve, and doesn''t repeat you when it''s yours' {
        $config = New-ControlConfig
        $readers = { @($script:assignments | Where-Object { $_.roleDefinitionId -match '/4633458b-17de-408a-b874-0445c86b69e6$' } | ForEach-Object principalId | Select-Object -Unique) }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'HTTP 404: Request_ResourceNotFound'; StatusCode = 404 } }

        # A GitHub workflow's deployment: an application, no person to give a secret to, and no Microsoft Graph read.
        $script:vaultSystemData = @{ lastModifiedBy = '99999999-9999-9999-9999-999999999999'; lastModifiedByType = 'Application' }
        $app = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        $none = $app | Where-Object checkId -EQ 'CONTROL.ROLE.DEPLOYER'
        $none.status | Should -Be 'Not selected'
        $none.message | Should -Match 'was last deployed by Application 99999999-9999-9999-9999-999999999999, not by a person'
        & $readers | Should -Be @($script:callerId)
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -Times 0 -Exactly

        # A user Microsoft Graph finds neither by name nor by mail.
        $script:vaultSystemData = @{ lastModifiedBy = 'gone@contoso.example'; lastModifiedByType = 'User' }
        $gone = (@(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false) | Where-Object checkId -EQ 'CONTROL.ROLE.DEPLOYER')
        $gone.status | Should -Be 'Warning'
        $gone.message | Should -Match 'Microsoft Graph found 0 user\(s\) named gone@contoso\.example'
        $gone.remediation | Should -Match 'control\.notebookUserObjectIds'
        & $readers | Should -Be @($script:callerId)
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -Times 1 -Exactly -ParameterFilter { $Uri -match '/users\?\$filter=mail%20eq%20%27gone%40contoso\.example%27&' }

        # An address that two users share: ambiguous, so nobody.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -MockWith {
            if ($Uri -match '/users\?\$filter=') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = '{"value":[{"id":"cccccccc-0000-0000-0000-000000000003"},{"id":"cccccccc-0000-0000-0000-000000000004"}]}'; StdErr = ''; StatusCode = 200 }
            }
            return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'HTTP 404: Request_ResourceNotFound'; StatusCode = 404 }
        }
        $script:vaultSystemData = @{ lastModifiedBy = 'shared@contoso.example'; lastModifiedByType = 'User' }
        $shared = (@(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false) | Where-Object checkId -EQ 'CONTROL.ROLE.DEPLOYER')
        $shared.status | Should -Be 'Warning'
        $shared.message | Should -Match 'Microsoft Graph found 2 user\(s\) named shared@contoso\.example'
        & $readers | Should -Be @($script:callerId)

        # You deployed it last: one grant for you, none repeated.
        $script:assignments.Clear()
        $caller = $script:callerId
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoRestRequest -MockWith { [pscustomobject]@{ ExitCode = 0; StdOut = ('{{"id":"{0}"}}' -f $caller); StdErr = ''; StatusCode = 200 } }
        $script:vaultSystemData = @{ lastModifiedBy = 'owner@contoso.example'; lastModifiedByType = 'User' }
        $mine = @(Invoke-DemoActivityControlSetup -Config $config -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        ($mine | Where-Object checkId -EQ 'CONTROL.ROLE.DEPLOYER').message | Should -Match '^You deployed this environment last \(owner@contoso\.example'
        @($mine | Where-Object checkId -EQ 'CONTROL.ROLE.A3').Count | Should -Be 3
        & $readers | Should -Be @($script:callerId)
    }

    It 'keeps assignments that exist, and writes nothing then' {
        $config = New-ControlConfig
        $name = Get-ControlName $config
        $role = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:customRoleId
        $reader = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6' -f $script:sub
        $writer = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:writerRoleId
        $script:assignments.Add([pscustomobject]@{ name = '1'; scope = $name.DemoResourceGroupId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '2'; scope = $name.AutomationAccountId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '3'; scope = $name.SecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '4'; scope = $name.StatusSecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '5'; scope = $name.MetricsSecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '6'; scope = $name.StatusSecretId; roleDefinitionId = $writer; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '7'; scope = $name.MetricsSecretId; roleDefinitionId = $writer; principalId = $script:identityPrincipal })
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config } { Grant-DemoActivityControlRole -Config $Config -Confirm:$false })
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        @($results | Where-Object status -NE 'Pass') | Should -BeNullOrEmpty
    }

    It 'changes nothing with -WhatIf, and says what it would do' {
        $script:roleExists = $false
        $script:writerExists = $false
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -GrantRole -WhatIf)
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        foreach ($id in 'CONTROL.ROLE.DEFINITION', 'CONTROL.ROLE.WRITER', 'CONTROL.ROLE.A1', 'CONTROL.ROLE.A2', 'CONTROL.ROLE.A3', 'CONTROL.ROLE.A4') {
            @($results | Where-Object checkId -EQ $id | ForEach-Object status | Select-Object -Unique) | Should -Be @('Not selected') -Because $id
        }
        ($results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION').message | Should -Match 'Microsoft\.Compute/virtualMachines/deallocate/action'
    }

    It 'reports a Warning with the grant script when the caller can''t create role assignments, as the safety stop does (2026-11-14)' {
        $script:canAssign = $false
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        foreach ($id in 'CONTROL.ROLE.A1', 'CONTROL.ROLE.A2', 'CONTROL.ROLE.A3', 'CONTROL.ROLE.A4') {
            foreach ($result in @($results | Where-Object checkId -EQ $id)) {
                $result.status | Should -Be 'Warning' -Because $id
                $result.remediation | Should -Match ([regex]::Escape('./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
            }
        }
        # Roles that already have exactly the approved actions need no write, so nothing about them needs an Owner.
        foreach ($id in 'CONTROL.ROLE.DEFINITION', 'CONTROL.ROLE.WRITER') {
            ($results | Where-Object checkId -EQ $id).status | Should -Be 'Pass' -Because $id
            ($results | Where-Object checkId -EQ $id).message | Should -Match 'has exactly the \d+ approved actions'
        }
    }

    It 'reports an outdated or missing role as a Warning with the grant script when the caller can''t write role definitions' {
        $script:canAssign = $false
        $script:roleActions = @($script:approvedActions | Select-Object -First 22)
        $script:writerExists = $false
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Warning'
        $definition.message | Should -Match ('lacks {0} of its approved actions \(.+\), and writing it needs Microsoft\.Authorization/roleDefinitions/write, which the signed-in caller doesn''t have\. Until an Owner writes it, a session in the control notebook runs without T4''s read replica' -f ($script:approvedActions.Count - 22))
        @($definition.evidence['lacking']).Count | Should -Be ($script:approvedActions.Count - 22)
        $writer = $results | Where-Object checkId -EQ 'CONTROL.ROLE.WRITER'
        $writer.status | Should -Be 'Warning'
        $writer.message | Should -Match 'doesn''t exist yet'
        $writer.remediation | Should -Match ([regex]::Escape('./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
    }

    It 'updates a role from before 2026-11-23 in place with the network join actions that T4''s read replica needs where Azure checks them' {
        $script:roleActions = @($script:approvedActions | Where-Object { $_ -notlike 'Microsoft.Network/*' })
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        $puts = @($script:rest | Where-Object { $_.Method -eq 'put' -and $_.Url -match '/roleDefinitions/' })
        $puts.Count | Should -Be 1 -Because 'only the operator role changes'
        $puts[0].Url | Should -Match ('/roleDefinitions/{0}\?' -f [regex]::Escape($script:customRoleId)) -Because 'the role is updated under its own ID, so its assignments stay'
        @(($puts[0].Body | ConvertFrom-Json -AsHashtable)['properties']['permissions'][0]['actions']) | Should -Be $script:approvedActions
        @(($puts[0].Body | ConvertFrom-Json -AsHashtable)['properties']['assignableScopes']) | Should -Be @(('/subscriptions/{0}' -f $script:sub))
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Pass'
        $definition.message | Should -Match ('^The custom role "DbHub Demo Activity Operator" was updated in place, under the same ID, so its assignments stay, from {0} to exactly the {1} approved actions; added: Microsoft\.Network/virtualNetworks/subnets/join/action, Microsoft\.Network/privateDnsZones/join/action, assignable in this subscription only\.' -f ($script:approvedActions.Count - 2), $script:approvedActions.Count)
        $definition.message | Should -Match 'Microsoft\.Network/virtualNetworks/subnets/join/action: puts the read replica in T4''s delegated subnet'
    }

    It 'says what a role without the network join actions can''t do when the caller can''t write it, rather than skip it (2026-11-23)' {
        $script:canAssign = $false
        $script:roleActions = @($script:approvedActions | Where-Object { $_ -notlike 'Microsoft.Network/*' })
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -GrantRole -Confirm:$false)
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Warning'
        $definition.message | Should -Be 'The custom role "DbHub Demo Activity Operator" lacks 2 of its approved actions (Microsoft.Network/virtualNetworks/subnets/join/action, Microsoft.Network/privateDnsZones/join/action), and writing it needs Microsoft.Authorization/roleDefinitions/write, which the signed-in caller doesn''t have. Until an Owner writes it, Run all can''t create T4''s read replica where Azure checks that it may join T4''s subnet and private DNS zone, as in West Central US since 2026-11-23: a session there runs without it, and Database Hub''s Read replica lag stays empty.'
        @($definition.evidence['lacking']) | Should -Be @('Microsoft.Network/virtualNetworks/subnets/join/action', 'Microsoft.Network/privateDnsZones/join/action')
        $definition.remediation | Should -Match ([regex]::Escape('./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
    }
}

Describe 'The session control in every deployment (deploy.ps1, ADR 0026, 2026-11-14)' {
    BeforeEach {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        $script:steps = [System.Collections.Generic.List[object]]::new()
        # Through PesterBoundParameters: a parameter the caller didn't pass isn't a variable, which strict mode refuses.
        Mock -ModuleName DbHubDemo -CommandName Set-DemoProgressStep -MockWith { $script:steps.Add([pscustomobject]@{ Id = (@($PesterBoundParameters['Id']) -join ','); State = $PesterBoundParameters['State']; Status = $PesterBoundParameters['Status']; Message = $PesterBoundParameters['Message'] }) }
        $script:clientId = 'cccccccc-0000-0000-0000-000000000003'
        $script:vaultAnswer = 'Disabled'
        # What Run all needs in Azure (F28, 2026-11-21): the control's account, a live webhook for DbHub-Control, and the
        # secrets; all there by default. 'Missing' answers HTTP 404, 'Error' a read that fails otherwise.
        $script:accountAnswer = 'Ok'
        $script:hookSecretAnswer = 'Ok'
        $script:statusSecretAnswer = 'Ok'
        $script:controlHooks = @(@{ name = 'dbhub-activity-202611140000'; properties = @{ isEnabled = $true; expiryTime = [DateTime]::UtcNow.AddDays(300).ToString('o'); runbook = @{ name = 'DbHub-Control' } } })
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoActivityControlArm -MockWith {
            $missing = [pscustomobject]@{ Ok = $false; Missing = $true; Value = $null; Error = 'ResourceNotFound' }
            if ($Url -match '/vaults/') {
                if ($script:vaultAnswer -eq 'Missing' -or ($Url -match '/secrets/dbhub-activity-webhook\?' -and $script:hookSecretAnswer -eq 'Missing') -or ($Url -match '/secrets/dbhub-session-status\?' -and $script:statusSecretAnswer -eq 'Missing')) {
                    return $missing
                }
                return [pscustomobject]@{ Ok = $true; Missing = $false; Value = @{ properties = @{ publicNetworkAccess = $script:vaultAnswer } }; Error = '' }
            }
            if ($Url -match '/userAssignedIdentities/') {
                return [pscustomobject]@{ Ok = $true; Missing = $false; Value = @{ properties = @{ clientId = $script:clientId } }; Error = '' }
            }
            if ($Url -match '/automationAccounts/aa-dbhub-control(/webhooks)?\?') {
                $isHooks = [bool]$Matches[1]
                if ($script:accountAnswer -eq 'Missing') {
                    return $missing
                }
                if ($script:accountAnswer -eq 'Error') {
                    return [pscustomobject]@{ Ok = $false; Missing = $false; Value = $null; Error = 'AuthorizationFailed' }
                }
                if ($isHooks) {
                    return [pscustomobject]@{ Ok = $true; Missing = $false; Value = @{ value = @($script:controlHooks | Where-Object { $null -ne $_ }) }; Error = '' }
                }
                return [pscustomobject]@{ Ok = $true; Missing = $false; Value = @{ name = 'aa-dbhub-control' }; Error = '' }
            }
            throw ('unexpected ARM call: {0}' -f $Url)
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricToken -MockWith { [System.Security.SecureString]::new() }
        # The workspaces' record on the demo group and Resource Graph's answer (2026-11-17): by default, no other environment.
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith { $script:recorded.Add($Value) }
        $script:claim = [pscustomobject]@{ Ok = $true; Error = ''; Others = @() }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricWorkspaceClaim -MockWith { $script:claim }
        $script:demoId = 'dddddddd-0000-0000-0000-000000000001'
        $script:controlId = 'cccccccc-0000-0000-0000-000000000001'
    }

    It 'is on whatever an older configuration says, and notes an older "enabled": false once' {
        $setting = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig -Enabled $false) } { Get-DemoActivityControlSetting -Config $Config }
        $setting.Enabled | Should -BeTrue
        $setting.LegacyOff | Should -BeTrue
        $fresh = New-ControlConfig
        $fresh['control'].Remove('enabled')
        $setting = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $fresh } { Get-DemoActivityControlSetting -Config $Config }
        $setting.Enabled | Should -BeTrue
        $setting.LegacyOff | Should -BeFalse
        # A new configuration, from the example, as init.ps1 writes it: no "enabled": false, and no shared workspace name.
        $example = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'config/demo.config.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $example['control'].Contains('enabled') | Should -BeFalse
        $example['control'].Contains('fabricWorkspaceName') | Should -BeFalse
    }

    It 'names the control''s workspace "<Expected>" when <Case>, so two environments in one tenant never share it' -ForEach @(
        @{ Case = 'a new configuration names none'; Enabled = $null; Name = $null; Expected = 'Database Hub Demo Control' }
        @{ Case = 'an older configuration has init.ps1''s defaults and no control'; Enabled = $false; Name = 'DBHub Control'; Expected = 'Database Hub Demo Control' }
        @{ Case = 'a control was set up before 2026-11-14 ("enabled": true)'; Enabled = $true; Name = 'DBHub Control'; Expected = 'DBHub Control' }
        @{ Case = 'the configuration names its own'; Enabled = $false; Name = 'Contoso Control'; Expected = 'Contoso Control' }
    ) {
        $config = New-ControlConfig
        $config['fabric']['workspaceName'] = 'Database Hub Demo'
        if ($null -eq $Enabled) { $config['control'].Remove('enabled') } else { $config['control']['enabled'] = $Enabled }
        if ($null -eq $Name) { $config['control'].Remove('fabricWorkspaceName') } else { $config['control']['fabricWorkspaceName'] = $Name }
        (Get-ControlName $config).FabricWorkspace | Should -Be $Expected
    }

    It 'gives the two custom roles this environment''s own names with control.roleNameSuffix, and keeps the shared ones without it' {
        $config = New-ControlConfig
        $config['control']['roleNameSuffix'] = 'dbhubup'
        $name = Get-ControlName $config
        $name.RoleName | Should -Be 'DbHub Demo Activity Operator (dbhubup)'
        $name.WriterRoleName | Should -Be 'DbHub Demo Session Writer (dbhubup)'
        $plan = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config; Name = $name } { Get-DemoActivityControlGrantPlan -Name $Name -Config $Config -RoleId 'r1' -WriterRoleId 'r2' -PrincipalId 'p1' })
        @($plan | Where-Object Id -In 'A1', 'A2' | ForEach-Object Role | Select-Object -Unique) | Should -Be 'DbHub Demo Activity Operator (dbhubup)'
        @($plan | Where-Object Id -EQ 'A4' | ForEach-Object Role | Select-Object -Unique) | Should -Be 'DbHub Demo Session Writer (dbhubup)'
        $definition = InModuleScope -ModuleName DbHubDemo -Parameters @{ Sub = $script:sub } { Get-DemoActivityControlRoleDefinition -SubscriptionId $Sub -Writer -RoleName 'DbHub Demo Session Writer (dbhubup)' }
        $definition['properties']['roleName'] | Should -Be 'DbHub Demo Session Writer (dbhubup)'
        $shared = Get-ControlName (New-ControlConfig)
        $shared.RoleName | Should -Be 'DbHub Demo Activity Operator'
        $shared.WriterRoleName | Should -Be 'DbHub Demo Session Writer'
    }

    It 'reports the setup as deploy.ps1 does: never a Fail or a blocking step, and its fixes as deploy.ps1 or the grant script' {
        $converted = @(InModuleScope -ModuleName DbHubDemo {
                $items = @(
                    New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Pass' -Message 'The guard passed.'
                    New-DemoResult -CheckId 'CONTROL.TEMPLATE' -Area 'workload' -Target 'subscription' -Status 'Fail' -Message 'The template failed: RequestDisallowedByPolicy.' -Remediation 'Fix the policy, then run setup-activity-control.ps1 again.'
                    New-DemoResult -CheckId 'CONTROL.ROLE.A1' -Area 'workload' -Target 'subscription' -Status 'Manual action required' -Message 'A1 is missing.' -Remediation 'An Owner runs: ./scripts/setup-activity-control.ps1 -ConfigPath ./config/demo.config.json -GrantRole'
                    New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'The Fabric part was skipped (-SkipFabric).'
                    New-DemoResult -CheckId 'CONTROL.SUMMARY' -Area 'workload' -Target 'subscription' -Status 'Fail' -Message '1 step(s) failed.'
                    New-DemoResult -CheckId 'CONTROL.RUNBOOKS' -Area 'workload' -Target 'subscription' -Status 'Fail' -Message 'DbHub-Control: couldn''t publish.'
                )
                ConvertTo-DemoControlDeployResult -Result $items
            })
        @($converted | ForEach-Object checkId) | Should -Be @('CONTROL.TEMPLATE', 'CONTROL.ROLE.A1', 'CONTROL.RUNBOOKS')
        @($converted | ForEach-Object status | Select-Object -Unique) | Should -Be 'Warning'
        $converted[0].remediation | Should -Be 'Fix the policy, then run ./scripts/deploy.ps1 again.'
        $converted[1].remediation | Should -Be 'An Owner runs: ./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'
        $converted[2].remediation | Should -Match '^Run \./scripts/deploy\.ps1 again; it sets the session control up each time\.'
    }

    It 'sets the control up in Azure on every run, adopting an earlier one, says so for an older "enabled": false, and never fails the run' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoActivityControlSetup -MockWith {
            New-DemoResult -CheckId 'CONTROL.TEMPLATE' -Area 'workload' -Target 'subscription' -Status 'Fail' -Message 'The template failed.' -Remediation 'Run setup-activity-control.ps1 again.'
            New-DemoResult -CheckId 'CONTROL.SUMMARY' -Area 'workload' -Target 'subscription' -Status 'Fail' -Message '1 step(s) failed.'
        }
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig -Enabled $false) } { Invoke-DemoControlDeployStep -Config $Config -Part Azure -ConfigPath './config/demo.config.json' -ProgressPath 'out/progress.json' })
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoActivityControlSetup -Times 1 -Exactly -ParameterFilter { $SkipFabric -and $AssumeGuarded -and $ConfigPath -eq './config/demo.config.json' }
        $results[0].checkId | Should -Be 'DEPLOY.CONTROL.ON'
        $results[0].message | Should -Match 'part of every deployment since 2026-11-14'
        @($results | Where-Object status -In 'Fail', 'Manual action required') | Should -BeNullOrEmpty
        ($results | Where-Object checkId -EQ 'CONTROL.TEMPLATE').remediation | Should -Be 'Run ./scripts/deploy.ps1 again.'
        $script:steps[-1].Id | Should -Be 'Control'
        $script:steps[-1].State | Should -Be 'Running'
        $script:steps[-1].Message | Should -Be '1 item(s) need attention: The template failed. The notebook follows the Fabric track.'
    }

    It 'reports a setup that throws as a Warning with deploy.ps1 as the fix' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoActivityControlSetup -MockWith { throw 'The Automation provider isn''t registered.' }
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Azure -SkipFabric })
        $results.Count | Should -Be 1
        $results[0].checkId | Should -Be 'CONTROL.SETUP'
        $results[0].status | Should -Be 'Warning'
        $results[0].remediation | Should -Match '^Run \./scripts/deploy\.ps1 again'
        $script:steps[-1].State | Should -Be 'Done' -Because 'without the Fabric part, the row ends with the Azure part'
        $script:steps[-1].Message | Should -Match 'The notebook wasn''t set up \(-SkipFabric\)\.$'
    }

    It 'puts the notebook in the control workspace for a private vault, and DEPLOY.CONTROL says where Run all is' {
        Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith {
            New-DemoResult -CheckId 'CONTROL.FABRIC.WORKSPACE' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'The workspace exists.'
            New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'NB_DatabaseHub_Control was updated.' -Evidence ([ordered]@{ workspace = $Name.FabricWorkspace; folder = ''; mode = $Mode })
        }
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric -ProgressPath 'out/progress.json' })
        Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -Times 1 -Exactly -ParameterFilter { $Mode -eq 'private' -and $Setting['identityClientId'] -eq $script:clientId }
        $control = $results | Where-Object checkId -EQ 'DEPLOY.CONTROL'
        $control.status | Should -Be 'Pass'
        $control.message | Should -BeExactly 'Run all is ready: open NB_DatabaseHub_Control in the workspace "Database Hub Demo Control" and select Run all. It runs the whole session and stops it.'
        $script:steps[-1].State | Should -Be 'Done'
        $script:steps[-1].Status | Should -Be 'Pass'
    }

    It 'leaves Fabric alone while the capacity isn''t Active: a Warning that names the next deploy.ps1, never a Fail' {
        $script:vaultAnswer = 'Enabled'
        Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith {
            New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Manual action required' -Message 'The existing workspace''s capacity isn''t usable now (Paused), so nothing was created in Fabric; this script never resumes, pauses, or scales a capacity.' -Remediation 'When the capacity''s administrator has it Active, run setup-activity-control.ps1 again.'
        }
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric })
        Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -Times 1 -Exactly -ParameterFilter { $Mode -eq 'public' }
        @($results | Where-Object status -In 'Fail', 'Manual action required') | Should -BeNullOrEmpty
        $control = $results | Where-Object checkId -EQ 'DEPLOY.CONTROL'
        $control.status | Should -Be 'Warning'
        $control.message | Should -Match '^NB_DatabaseHub_Control isn''t in Fabric yet: The existing workspace''s capacity isn''t usable now \(Paused\)'
        $control.remediation | Should -Be 'When the capacity''s administrator has it Active, run ./scripts/deploy.ps1 again.'
    }

    It 'says the notebook waits for the Azure part when the vault isn''t there' {
        $script:vaultAnswer = 'Missing'
        Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith { throw 'not expected' }
        $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric })
        Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -Times 0 -Exactly
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK').message | Should -Match 'kv-dbhub-ctl-[0-9a-f]{6} isn''t there'
        ($results | Where-Object checkId -EQ 'DEPLOY.CONTROL').status | Should -Be 'Warning'
        $results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED' | Should -BeNullOrEmpty -Because 'no workspace was resolved, so nothing is recorded'
        $script:recorded | Should -BeNullOrEmpty
    }

    Context 'what Run all needs in Azure (F28, live on dbhubra 2026-11-21)' {
        BeforeEach {
            Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith {
                New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'NB_DatabaseHub_Control was updated.' -Evidence ([ordered]@{ workspace = $Name.FabricWorkspace; folder = ''; mode = $Mode })
            }
            # This run's Azure part, as Invoke-DemoActivityControlSetup returns it: by default, the template refused for the
            # subscription's quota for Automation accounts, where the setup stops.
            $script:quotaFix = 'Free an Automation account in westus3: ./scripts/destroy.ps1 on a demo environment you no longer use deletes its two, the session control''s and the nightly safety stop''s. Or raise the subscription''s quota for Automation accounts in westus3 (the Azure portal''s Quotas page, provider Automation accounts, or a support request; Free Trial and Azure for Students subscriptions can''t be raised). Then run ./scripts/deploy.ps1 again.'
            $script:setupResults = @(
                [pscustomobject]@{ CheckId = 'CONTROL.MODE'; Status = 'Pass'; Message = 'The vault is private.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.PROVIDER'; Status = 'Pass'; Message = 'The Microsoft.Automation resource provider is registered.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.GROUP'; Status = 'Pass'; Message = 'rg-dbhub-control exists; destroy.ps1 keeps it.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.RESOURCES'; Status = 'Fail'; Message = 'infra/control/control.bicep couldn''t be deployed: Azure refused aa-dbhub-control because the subscription''s quota for Azure Automation accounts in westus3 is used up (Conflict).'; Remediation = $script:quotaFix }
                [pscustomobject]@{ CheckId = 'CONTROL.SUMMARY'; Status = 'Fail'; Message = '1 step(s) failed; fix them and run ./scripts/deploy.ps1 again.'; Remediation = '' }
            )
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoActivityControlSetup -MockWith {
                foreach ($item in $script:setupResults) {
                    New-DemoResult -CheckId $item.CheckId -Area 'workload' -Target 'subscription' -Status $item.Status -Message $item.Message -Remediation $item.Remediation
                }
            }
            $script:bothParts = {
                $azure = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Azure -ProgressPath 'out/progress.json' })
                $fabric = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig); Prior = $azure } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric -ProgressPath 'out/progress.json' -PriorResult $Prior })
                [pscustomobject]@{ All = @($azure) + @($fabric); Control = ($fabric | Where-Object checkId -EQ 'DEPLOY.CONTROL') }
            }
        }

        It 'never says Run all is ready when Azure refused the control''s Automation account: a Warning with the quota and its fix, on the status page and in DONE' {
            $script:accountAnswer = 'Missing'
            $run = & $script:bothParts
            $control = $run.Control
            $control.status | Should -Be 'Warning'
            $control.message | Should -BeExactly 'NB_DatabaseHub_Control is in the workspace "Database Hub Demo Control", but Run all can''t start a session yet: the session control''s Azure Automation account aa-dbhub-control isn''t in rg-dbhub-control: Azure refused it because the subscription''s quota for Azure Automation accounts in westus3 is used up.'
            $control.remediation | Should -BeExactly ('{0} Meanwhile ./scripts/start-demo.ps1 runs a session from this PC.' -f $script:quotaFix)
            $control.evidence['ready'] | Should -BeFalse -Because 'DONE then names only the scripts for each session'
            $control.evidence['missing'] | Should -Be 'Account'
            $control.evidence['cause'] | Should -Be 'CONTROL.RESOURCES'
            @($run.All | Where-Object status -In 'Fail', 'Manual action required') | Should -BeNullOrEmpty -Because 'the session control never keeps the run from DONE (ADR 0026)'
            $script:steps[-1].Id | Should -Be 'Control'
            $script:steps[-1].Status | Should -Be 'Warning'
            $script:steps[-1].Message | Should -Match '^NB_DatabaseHub_Control is in .*, but Run all can''t start a session yet: .* is used up\. Free an Automation account in westus3: '
            # DONE's line says it once, with the fix, and doesn't repeat the template's refusal under "In Azure".
            $note = InModuleScope -ModuleName DbHubDemo -Parameters @{ All = $run.All } { Get-DemoControlDeployNote -Result $All }
            $note | Should -Match '^NB_DatabaseHub_Control is in the workspace "Database Hub Demo Control", but Run all can''t start a session yet: '
            $note | Should -Not -Match 'Run all is ready|In Azure:'
            ([regex]::Matches($note, 'is used up')).Count | Should -Be 1
            $note | Should -Match 'Meanwhile \./scripts/start-demo\.ps1 runs a session from this PC\.$'
            # The notebook says it too, at Run all (F29): what deploy.ps1 found goes into its CONTROL_PROBLEM.
            Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -Times 1 -Exactly -ParameterFilter { $ControlProblem -match '^\./scripts/deploy\.ps1 found on \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC that Run all can''t start a session: the session control''s Azure Automation account aa-dbhub-control isn''t in rg-dbhub-control: Azure refused it because the subscription''s quota for Azure Automation accounts in westus3 is used up\. Fix: Free an Automation account in westus3: .* Then run \./scripts/deploy\.ps1 again\. Meanwhile \./scripts/start-demo\.ps1 runs a session from a PC, and \./scripts/stop-demo\.ps1 stops the demo\.$' }
        }

        It 'names a missing <Case>, with this run''s step that says why' -ForEach @(
            @{ Case = 'webhook'; Hooks = 'none'; HookSecret = 'Ok'; Status = 'Ok'; Failing = 'CONTROL.WEBHOOK'; Message = 'The webhook or its secret couldn''t be created: Conflict.'; Missing = 'Webhook'; Text = 'has no webhook that starts DbHub-Control, or the control vault kv-dbhub-ctl-[0-9a-f]{6} doesn''t keep its URL \(dbhub-activity-webhook\); this run''s CONTROL\.WEBHOOK says: The webhook or its secret couldn''t be created: Conflict\.$' }
            @{ Case = 'webhook, only an expired one left'; Hooks = 'expired'; HookSecret = 'Ok'; Status = 'Ok'; Failing = 'CONTROL.WEBHOOK'; Message = 'The webhook or its secret couldn''t be created: Conflict.'; Missing = 'Webhook'; Text = 'has no webhook that starts DbHub-Control' }
            @{ Case = 'webhook URL in the vault'; Hooks = 'live'; HookSecret = 'Missing'; Status = 'Ok'; Failing = 'CONTROL.WEBHOOK'; Message = 'The webhook or its secret couldn''t be created: Conflict.'; Missing = 'Webhook'; Text = 'doesn''t keep its URL \(dbhub-activity-webhook\)' }
            @{ Case = 'session status'; Hooks = 'live'; HookSecret = 'Ok'; Status = 'Missing'; Failing = 'CONTROL.SECRETS'; Message = 'The session''s secret dbhub-session-status couldn''t be created: Forbidden.'; Missing = 'StatusSecret'; Text = 'the control vault kv-dbhub-ctl-[0-9a-f]{6} has no session status \(dbhub-session-status\), which Run all reads first; this run''s CONTROL\.SECRETS says: The session''s secret dbhub-session-status couldn''t be created: Forbidden\.$' }
        ) {
            $script:setupResults = @(
                [pscustomobject]@{ CheckId = 'CONTROL.MODE'; Status = 'Pass'; Message = 'The vault is private.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.PROVIDER'; Status = 'Pass'; Message = 'Registered.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.GROUP'; Status = 'Pass'; Message = 'It exists.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.RESOURCES'; Status = 'Pass'; Message = 'Deployed.'; Remediation = '' }
                [pscustomobject]@{ CheckId = 'CONTROL.RUNBOOKS'; Status = 'Pass'; Message = 'Published.'; Remediation = '' }
                [pscustomobject]@{ CheckId = $Failing; Status = 'Fail'; Message = $Message; Remediation = 'Run setup-activity-control.ps1 again; a webhook without its secret is replaced.' }
            )
            $script:controlHooks = switch ($Hooks) {
                'none' { @() }
                'expired' { @(@{ name = 'dbhub-activity-202601010000'; properties = @{ isEnabled = $true; expiryTime = [DateTime]::UtcNow.AddDays(-1).ToString('o'); runbook = @{ name = 'DbHub-Control' } } }) }
                default { $script:controlHooks }
            }
            $script:hookSecretAnswer = $HookSecret
            $script:statusSecretAnswer = $Status
            $control = (& $script:bothParts).Control
            $control.status | Should -Be 'Warning'
            $control.message | Should -Match ('^NB_DatabaseHub_Control is in the workspace "Database Hub Demo Control", but Run all can''t start a session yet: .*{0}' -f $Text)
            $control.remediation | Should -BeExactly 'Run ./scripts/deploy.ps1 again; a webhook without its secret is replaced. Meanwhile ./scripts/start-demo.ps1 runs a session from this PC.'
            $control.evidence['ready'] | Should -BeFalse
            $control.evidence['missing'] | Should -Be $Missing
            $control.evidence['cause'] | Should -Be $Failing
        }

        It 'says this run''s setup stopped, as a Warning, when what an earlier deploy.ps1 set up still starts a session' {
            $script:setupResults[3] = [pscustomobject]@{ CheckId = 'CONTROL.RESOURCES'; Status = 'Fail'; Message = 'infra/control/control.bicep couldn''t be deployed: ERROR: (RequestDisallowedByPolicy) Resource ''kv-dbhub-ctl-000000'' was disallowed by policy.'; Remediation = 'Fix the cause (a policy denial names its policy), then run ./scripts/deploy.ps1 again.' }
            $run = & $script:bothParts
            $control = $run.Control
            $control.status | Should -Be 'Warning' -Because 'this run''s Azure part didn''t finish'
            $control.message | Should -Match '^NB_DatabaseHub_Control is in the workspace "Database Hub Demo Control", and Run all starts a session with the session control an earlier \./scripts/deploy\.ps1 set up in rg-dbhub-control: this run''s setup of the session control stopped at CONTROL\.RESOURCES: infra/control/control\.bicep couldn''t be deployed: .*RequestDisallowedByPolicy'
            $control.remediation | Should -BeExactly 'Fix the cause (a policy denial names its policy), then run ./scripts/deploy.ps1 again.'
            $control.evidence['ready'] | Should -BeTrue
            $control.evidence['missing'] | Should -Be ''
            $control.evidence['cause'] | Should -Be 'CONTROL.RESOURCES'
            $script:steps[-1].Status | Should -Be 'Warning'
            $note = InModuleScope -ModuleName DbHubDemo -Parameters @{ All = $run.All } { Get-DemoControlDeployNote -Result $All }
            $note | Should -Not -Match 'In Azure:'
            ([regex]::Matches($note, 'RequestDisallowedByPolicy')).Count | Should -Be 1

            # When the control's account can't be read, Run all may not start a session: not ready.
            $script:accountAnswer = 'Error'
            $control = (& $script:bothParts).Control
            $control.status | Should -Be 'Warning'
            $control.message | Should -Match '^NB_DatabaseHub_Control is in the workspace "Database Hub Demo Control", but Run all may not start a session: this run''s setup of the session control stopped at CONTROL\.RESOURCES: '
            $control.remediation | Should -BeExactly 'Fix the cause (a policy denial names its policy), then run ./scripts/deploy.ps1 again. Meanwhile ./scripts/start-demo.ps1 runs a session from this PC.'
            $control.evidence['ready'] | Should -BeFalse
        }

        It 'claims nothing it couldn''t read, and is Pass, as before, when the setup finished' {
            $script:setupResults = @($script:setupResults | Select-Object -First 3) + @([pscustomobject]@{ CheckId = 'CONTROL.RESOURCES'; Status = 'Pass'; Message = 'Deployed.'; Remediation = '' })
            foreach ($answer in 'Ok', 'Error') {
                $script:accountAnswer = $answer
                $control = (& $script:bothParts).Control
                $control.status | Should -Be 'Pass' -Because $answer
                $control.message | Should -BeExactly 'Run all is ready: open NB_DatabaseHub_Control in the workspace "Database Hub Demo Control" and select Run all. It runs the whole session and stops it.'
                $control.evidence['ready'] | Should -BeTrue
            }
            # The notebook's CONTROL_PROBLEM is cleared, so a problem an earlier run put there goes (F29).
            Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -Times 2 -Exactly -ParameterFilter { $ControlProblem -eq '' }
        }

        It 'counts CONTROL.MODE as where the setup stopped only when nothing after it ran' {
            $stopAt = {
                param([string[]] $Pairs)
                $items = @(foreach ($pair in $Pairs) {
                        $id, $status = $pair -split '='
                        [pscustomobject]@{ checkId = $id; status = $status; message = $id; remediation = '' }
                    })
                $stop = InModuleScope -ModuleName DbHubDemo -Parameters @{ Items = $items } { Get-DemoControlSetupStop -Result $Items }
                if ($null -eq $stop) { '' } else { [string]$stop.checkId }
            }
            & $stopAt @('CONTROL.MODE=Warning', 'CONTROL.PROVIDER=Pass', 'CONTROL.GROUP=Pass', 'CONTROL.RESOURCES=Pass') | Should -Be '' -Because 'a note about the vault''s mode'
            & $stopAt @('CONTROL.MODE=Warning') | Should -Be 'CONTROL.MODE' -Because 'a vault mode the policy refuses stops the setup'
            & $stopAt @('CONTROL.MODE=Pass', 'CONTROL.PROVIDER=Pass', 'CONTROL.GROUP=Warning') | Should -Be 'CONTROL.GROUP'
            & $stopAt @('CONTROL.SETUP=Warning') | Should -Be 'CONTROL.SETUP'
            & $stopAt @('CONTROL.MODE=Pass', 'CONTROL.RESOURCES=Pass', 'CONTROL.RUNBOOKS=Warning', 'CONTROL.WEBHOOK=Warning') | Should -Be '' -Because 'the runbooks have their own note'
            & $stopAt @() | Should -Be ''
        }
    }

    Context 'the Fabric workspaces it uses, recorded on its resource group (2026-11-17)' {
        BeforeEach {
            Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith {
                New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'NB_DatabaseHub_Control was updated.' -Evidence ([ordered]@{ workspace = $Name.FabricWorkspace; folder = ''; mode = $Mode; workspaceId = $script:controlId.ToUpperInvariant(); demoWorkspaceId = $script:demoId })
            }
        }

        It 'records both on every run, and says no other environment records them' {
            $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric -ProgressPath 'out/progress.json' })
            $script:recorded.Count | Should -Be 1
            $script:recorded[0]['FabricWorkspaceId'] | Should -Be $script:demoId
            $script:recorded[0]['ControlWorkspaceId'] | Should -Be $script:controlId
            Should -Invoke -ModuleName DbHubDemo -CommandName Get-DemoFabricWorkspaceClaim -Times 1 -Exactly
            $shared = $results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED'
            $shared.status | Should -Be 'Pass'
            $shared.message | Should -BeExactly 'Recorded the Fabric workspaces this environment uses on rg-dbhub-demo (the workspace "Database Hub Demo" and the workspace "Database Hub Demo Control"), and no other environment records them.'
            $script:steps[-1].Status | Should -Be 'Pass'
        }

        It 'warns when another environment records the same workspace, names it, gives the fix, and the status page shows it; never a Fail' {
            $script:claim = [pscustomobject]@{ Ok = $true; Error = ''; Others = @(
                    [pscustomobject]@{ Name = 'rg-dbhubfd-demo'; SubscriptionId = '11111111-2222-3333-4444-555555555555'; Label = 'rg-dbhubfd-demo'; Tagged = $true; Claims = @($script:demoId) }
                    [pscustomobject]@{ Name = 'rg-other-demo'; SubscriptionId = '11111111-2222-3333-4444-555555555555'; Label = 'rg-other-demo'; Tagged = $true; Claims = @('eeeeeeee-0000-0000-0000-000000000001') }
                ) }
            $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric -ProgressPath 'out/progress.json' })
            @($results | Where-Object status -In 'Fail', 'Manual action required') | Should -BeNullOrEmpty
            $shared = $results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED'
            $shared.status | Should -Be 'Warning'
            $shared.message | Should -Match '^Another environment uses the same Fabric workspace as this one: rg-dbhubfd-demo records the workspace "Database Hub Demo"\. Each deploy\.ps1 then puts its own notebooks there'
            $shared.message | Should -Not -Match 'rg-other-demo'
            $shared.remediation | Should -BeExactly 'Give each environment its own fabric.workspaceName and control.fabricWorkspaceName in its configuration, then run ./scripts/deploy.ps1 for it.'
            @($shared.evidence.sharedWith) | Should -Be @('rg-dbhubfd-demo records the workspace "Database Hub Demo"')
            ($results | Where-Object checkId -EQ 'DEPLOY.CONTROL').status | Should -Be 'Pass' -Because 'Run all is still ready'
            $script:steps[-1].Status | Should -Be 'Warning'
            $script:steps[-1].Message | Should -Match 'rg-dbhubfd-demo records the workspace "Database Hub Demo"'
            $script:recorded.Count | Should -Be 1 -Because 'it records its own workspaces either way'
        }

        It 'records them, and says so, when Resource Graph can''t check; and says so when the record fails' {
            $script:claim = [pscustomobject]@{ Ok = $false; Error = 'AccessDenied.'; Others = @() }
            $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric })
            $shared = $results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED'
            $shared.status | Should -Be 'Warning'
            $shared.message | Should -BeExactly 'Whether another environment uses the same Fabric workspaces couldn''t be checked: AccessDenied.'
            $shared.remediation | Should -Match '^Nothing to do now'
            $script:recorded.Count | Should -Be 1

            $script:claim = [pscustomobject]@{ Ok = $true; Error = ''; Others = @() }
            Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith { throw 'Recording the deployment state failed: AuthorizationFailed.' }
            $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric })
            $shared = $results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED'
            $shared.status | Should -Be 'Warning'
            $shared.message | Should -Match '^The Fabric workspaces this environment uses couldn''t be recorded on rg-dbhub-demo \(Recording the deployment state failed: AuthorizationFailed\), so destroy\.ps1 in another environment keeps them until a later deploy\.ps1 records them\.$'
            $shared.remediation | Should -Be 'Run ./scripts/deploy.ps1 again.'
        }

        It 'records the demo''s workspace while the capacity isn''t Active, when that''s all it knows' {
            Mock -ModuleName DbHubDemo -CommandName Set-DemoActivityControlFabric -MockWith {
                New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Manual action required' -Message 'The existing workspace''s capacity isn''t usable now (Paused).' -Evidence ([ordered]@{ demoWorkspaceId = $script:demoId }) -Remediation 'When the capacity''s administrator has it Active, run setup-activity-control.ps1 again.'
            }
            $results = @(InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoControlDeployStep -Config $Config -Part Fabric })
            @($script:recorded[0].Keys) | Should -Be @('FabricWorkspaceId')
            ($results | Where-Object checkId -EQ 'DEPLOY.FABRIC.SHARED').message | Should -Match '\(the workspace "Database Hub Demo"\), and no other environment records them\.$'
        }
    }

    It 'runs on both deploy paths: the Azure part beside the nightly safety stop, the notebook after the Fabric track, a status page row, and DONE''s line' {
        foreach ($file in 'Public/Invoke-DemoDeployment.ps1', 'Private/ParallelDeployment.ps1') {
            $text = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath ('scripts/modules/DbHubDemo/{0}' -f $file)) -Raw
            $between = [regex]::Matches($text, '(?s)\$safetyResults = @\(Invoke-DemoSafetyStopSetup -Config \$Config -ConfigPath \$ConfigPath -Confirm:\$false\)\s+& \$addAll \$safetyResults(.*?)& \$addAll @\(Invoke-DemoControlDeployStep -Config \$Config -ConfigPath \$ConfigPath -Part Azure')
            $between.Count | Should -BeGreaterThan 0 -Because $file
            foreach ($match in $between) {
                # Only the safety stop's plan Warning comes between them (2026-11-19, the coordinator's option 2).
                @([regex]::Matches($match.Groups[1].Value, '\b[A-Z][a-z]+-Demo[A-Za-z]+') | ForEach-Object { $_.Value } | Sort-Object -Unique) | Should -Be @('Add-DemoProgressStepNote', 'New-DemoSafetyStopPlanResult', 'Write-DemoLog') -Because $file
            }
            $text | Should -Match 'Invoke-DemoControlDeployStep -Config \$Config -ConfigPath \$ConfigPath -Part Fabric -ProgressPath \$ProgressPath -PriorResult \$results\.ToArray\(\)' -Because ('{0}: the notebook''s part reads where the Azure part stopped (F28)' -f $file)
            $text | Should -Not -Match 'Invoke-DemoActivityControlRegrant' -Because $file
            # Since Phase 28 both paths build DEPLOY.SUMMARY in one place.
            $text | Should -Match 'Get-DemoDeploySummary -Result \$all' -Because $file
        }
        $source = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/Private/DeployExperience.ps1') -Raw
        $source | Should -Match 'Get-DemoControlDeployNote -Result \$all'
        $row = @(InModuleScope -ModuleName DbHubDemo { @(Get-DemoProgressCatalog -T4Enabled) | Where-Object { $_.name -eq 'Validation' } | ForEach-Object { $_.steps } | Where-Object { $_.id -eq 'Control' } })
        $row.Count | Should -Be 1
        $row[0].nonBlocking | Should -BeTrue
        $note = InModuleScope -ModuleName DbHubDemo {
            Get-DemoControlDeployNote -Result @(
                New-DemoResult -CheckId 'DEPLOY.CONTROL' -Area 'workload' -Target 'fabric' -Status 'Pass' -Message 'Run all is ready: open NB_DatabaseHub_Control in the workspace "X" and select Run all.'
                New-DemoResult -CheckId 'CONTROL.ROLE.A4' -Area 'workload' -Target 'subscription' -Status 'Warning' -Message 'A4 isn''t in place.' -Remediation 'An Owner of the subscription runs, signed in with multifactor authentication: ./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'
            )
        }
        $note | Should -Match '^Run all is ready: open NB_DatabaseHub_Control'
        $note | Should -Match 'Until its roles are granted, Run all runs a session without what they allow .*: An Owner of the subscription runs, signed in with multifactor authentication: \./scripts/grant-safety-stop\.ps1'
        (InModuleScope -ModuleName DbHubDemo { Get-DemoControlDeployNote -Result @() }) | Should -Be ''
    }
}

Describe 'Setting up the control (setup-activity-control.ps1)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { [pscustomobject]@{ checkId = 'PREFLIGHT.GUARD.CONTEXT'; status = 'Pass'; message = 'ok'; remediation = '' } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoPolicyConstraint -MockWith { [pscustomobject]@{ Rules = @($script:policyRules); Results = @([pscustomobject]@{ checkId = 'PREFLIGHT.POLICY.INVENTORY'; status = 'Pass' }) } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricToken -MockWith { throw 'a test must not reach Fabric' }
    }

    It 'keeps a daily safety stop that''s already scheduled and linked, though Azure names its zone in IANA form' {
        # Phase 25d, live: the zone came back as America/New_York, the check expected Eastern Standard Time, so a
        # rerun of setup replaced the schedule, and then couldn't link it again with the link's old ID.
        $result = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Set-DemoActivityControlSafetyStop -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -NowUtc ([datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)) -Confirm:$false }
        $result.status | Should -Be 'Pass'
        @($script:ops | Where-Object { $_ -match '/(schedules|jobSchedules)/' }) | Should -BeNullOrEmpty
    }

    It 'links the daily safety stop again, each time with a new link ID, when its link is gone' {
        $script:safetyStopLinked = $false
        foreach ($attempt in 1, 2) {
            $result = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Set-DemoActivityControlSafetyStop -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -NowUtc ([datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)) -Confirm:$false }
            $result.status | Should -Be 'Pass'
        }
        $links = @($script:ops | Where-Object { $_ -match '^arm put .*/jobSchedules/' } | ForEach-Object { ($_ -split '/')[-1] })
        $links.Count | Should -Be 2
        $links[0] | Should -Not -Be $links[1]
        ($script:rest | Where-Object { $_.Method -eq 'put' -and $_.Url -match '/jobSchedules/' } | Select-Object -First 1).Body | Should -Match '"Scope":\s*"T4"'
    }

    It 'sets the control up whatever an older configuration says: it''s part of every deployment since 2026-11-14 (ADR 0026)' {
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig -Enabled $false) -WhatIf)
        @($results | Where-Object { $_.checkId -eq 'CONTROL.SETUP' -and $_.status -eq 'Not selected' }) | Should -BeNullOrEmpty
        @($results | ForEach-Object checkId) | Should -Contain 'CONTROL.MODE'
        @($results | ForEach-Object checkId) | Should -Contain 'CONTROL.RUNBOOKS'
    }

    It 'changes nothing with -WhatIf: every step is Not selected' {
        $script:groupExists = $false
        $script:safetyStop = $false
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -WhatIf)
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        @($script:azCalls | Where-Object { $_ -match '^(group create|provider register|deployment group create|deployment group delete|group delete)' }) | Should -BeNullOrEmpty
        foreach ($id in 'CONTROL.GROUP', 'CONTROL.RESOURCES', 'CONTROL.RUNBOOKS', 'CONTROL.SAFETYSTOP', 'CONTROL.WEBHOOK', 'CONTROL.FABRIC.NOTEBOOK', 'CONTROL.SUMMARY') {
            ($results | Where-Object checkId -EQ $id).status | Should -Be 'Not selected' -Because $id
        }
        ($results | Where-Object checkId -EQ 'CONTROL.MODE').status | Should -Be 'Pass'
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK').message | Should -Match 'folder "DBHub Control"'
    }

    It 'refuses public where a policy would make the vault private, before it creates anything' {
        $script:policyRules = @([pscustomobject]@{ Policy = 'Example'; Effect = 'Modify'; Types = @('Microsoft.KeyVault/vaults'); AnyType = $false; Fields = @(); Condition = @{}; Then = @{ details = @{ operations = @(@{ field = 'Microsoft.KeyVault/vaults/publicNetworkAccess'; value = 'Disabled' }) } }; Parameters = @{} })
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig -Mode 'public') -Confirm:$false)
        ($results | Where-Object checkId -EQ 'CONTROL.MODE').status | Should -Be 'Fail'
        $script:azCalls.Count | Should -Be 0
    }

    It 'says the subscription''s quota for Automation accounts in the region is used up, with how to free one or raise it, and stops there (F28, live 2026-11-21)' {
        $script:controlTemplateError = Get-QuotaError
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -SkipFabric -Confirm:$false)
        $template = $results | Where-Object checkId -EQ 'CONTROL.RESOURCES'
        $template.status | Should -Be 'Fail'
        $template.message | Should -BeExactly 'infra/control/control.bicep couldn''t be deployed: Azure refused aa-dbhub-control because the subscription''s quota for Azure Automation accounts in westus3 is used up (Conflict).'
        $template.remediation | Should -BeExactly 'Free an Automation account in westus3: ./scripts/destroy.ps1 on a demo environment you no longer use deletes its two, the session control''s and the nightly safety stop''s. Or raise the subscription''s quota for Automation accounts in westus3 (the Azure portal''s Quotas page, provider Automation accounts, or a support request; Free Trial and Azure for Students subscriptions can''t be raised). Then run ./scripts/deploy.ps1 again.'
        $template.evidence['quotaUsedUp'] | Should -BeTrue
        $template.evidence['error'] | Should -Match 'exceeded your quota for Automation accounts'
        $template.docUrl | Should -Be 'https://learn.microsoft.com/azure/automation/automation-limits-quotas'
        @($results | Where-Object checkId -In 'CONTROL.RUNBOOKS', 'CONTROL.WEBHOOK', 'CONTROL.SECRETS') | Should -BeNullOrEmpty -Because 'the setup stops at its template'
        # Any other refusal keeps its own words and fix.
        $script:controlTemplateError = 'ERROR: (RequestDisallowedByPolicy) Resource ''aa-dbhub-control'' was disallowed by policy.'
        $other = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -SkipFabric -Confirm:$false) | Where-Object checkId -EQ 'CONTROL.RESOURCES'
        $other.message | Should -Match 'RequestDisallowedByPolicy'
        $other.remediation | Should -Be 'Fix the cause (a policy denial names its policy), then run ./scripts/deploy.ps1 again.'
    }

    It 'creates the session''s status variable only when Azure has none, so an update keeps a stopped session''s lists, encrypted or not (2026-11-23)' {
        # Every update deployed control.bicep, which wrote DbHubSessionStatus again empty: a start after it no longer had what
        # the stop's status listed of the Incident RCA's evidence still on the VMs (ADR 0031).
        $deploy = {
            $script:deployments.Clear()
            $answer = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Invoke-DemoActivityControlTemplate -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -Mode 'public' -Confirm:$false }
            $script:deployments.Count | Should -Be 1
            $script:deployments[0].Text | Should -Match 'control\.bicep'
            $script:deployments[0].Text | Should -Not -Match '--mode' -Because 'only an incremental deployment, the default, leaves a variable the template doesn''t deploy as it is'
            return [pscustomobject]@{ Result = $answer.Result; Create = ($script:deployments[0].Parameters | ConvertFrom-Json -AsHashtable)['parameters']['createSessionStatus']['value'] }
        }
        $script:statusVariable = ''
        $new = & $deploy
        $new.Create | Should -BeTrue
        $new.Result.status | Should -Be 'Pass'
        $new.Result.evidence.sessionStatus | Should -Be 'created'
        $new.Result.message | Should -Not -Match 'DbHubSessionStatus'

        $script:statusVariable = 'Plain'
        $kept = & $deploy
        $kept.Create | Should -BeFalse
        $kept.Result.status | Should -Be 'Pass'
        $kept.Result.evidence.sessionStatus | Should -Be 'kept'
        $kept.Result.message | Should -Match 'Its variable DbHubSessionStatus was kept as it was: the last session''s status, which the next session''s start reads\.$'

        $script:statusVariable = 'Encrypted'
        $encrypted = & $deploy
        $encrypted.Create | Should -BeFalse
        $encrypted.Result.evidence.sessionStatus | Should -Be 'kept, encrypted'
        $encrypted.Result.message | Should -Match 'was kept as it was, encrypted:'
        @($script:rest | Where-Object { $_.Url -match '/variables/' } | ForEach-Object Method | Select-Object -Unique) | Should -Be @('get') -Because 'the variable is only read: the template creates it'

        # One that can't be read, read twice before the deployment and twice after it, is left as it is, never emptied, and
        # says so.
        $script:statusVariable = 'Forbidden'
        $script:rest.Clear()
        $unread = & $deploy
        $unread.Create | Should -BeFalse
        $unread.Result.status | Should -Be 'Warning'
        $unread.Result.evidence.sessionStatus | Should -Be 'unread, left as it is'
        $unread.Result.message | Should -Match 'Its variable DbHubSessionStatus couldn''t be read \(ERROR: \(AuthorizationFailed\) The client has no access to read the variable\), so it was left as it was, never emptied'
        $unread.Result.remediation | Should -Be 'Run ./scripts/deploy.ps1 again.'
        @($script:rest | Where-Object { $_.Url -match '/variables/DbHubSessionStatus\?api-version=2024-10-23$' }).Count | Should -Be 4
        @($script:rest | Where-Object { $_.Url -match '/variables/' } | ForEach-Object Method | Select-Object -Unique) | Should -Be @('get')
    }

    It 'reads a variable it couldn''t read again after the deployment, and creates it then when it''s missing, as the template does (the review of 40124992)' {
        # A new environment's first deployment, or one after the variable's deletion, whose read failed twice (throttling,
        # a 5xx, the network) left createSessionStatus false, and the runbooks without the variable.
        $deploy = {
            $script:deployments.Clear()
            $script:rest.Clear()
            InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { (Invoke-DemoActivityControlTemplate -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -Mode 'public' -Confirm:$false).Result }
        }
        $script:statusVariable = 'Throttled'
        $script:statusVariableAfterDeploy = ''
        $created = & $deploy
        ($script:deployments[0].Parameters | ConvertFrom-Json -AsHashtable)['parameters']['createSessionStatus']['value'] | Should -BeFalse
        $created.status | Should -Be 'Pass'
        $created.evidence.sessionStatus | Should -Be 'created'
        $created.message | Should -Match 'Its variable DbHubSessionStatus couldn''t be read before the deployment \(ERROR: \(TooManyRequests\) The request was throttled\), and it was missing after it, so it was created, empty, as the template creates it\.$'
        $puts = @($script:rest | Where-Object { $_.Method -eq 'put' -and $_.Url -match '/automationAccounts/aa-dbhub-control/variables/DbHubSessionStatus\?api-version=2024-10-23$' })
        $puts.Count | Should -Be 1
        $body = $puts[0].Body | ConvertFrom-Json -AsHashtable
        $body['name'] | Should -Be 'DbHubSessionStatus'
        $body['properties']['isEncrypted'] | Should -BeFalse
        $body['properties']['value'] | Should -Be '""'
        $template = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'infra/control/control.bicep') -Raw
        $template | Should -Match ([regex]::Escape(("description: '{0}'" -f $body['properties']['description'].Replace("'", "\'")))) -Because 'it''s created as the template creates it'
        $script:statusVariable | Should -Be 'Plain'

        # Kept when the read after the deployment finds it, and created by nothing.
        $script:statusVariable = 'Throttled'
        $script:statusVariableAfterDeploy = 'Encrypted'
        $kept = & $deploy
        $kept.status | Should -Be 'Pass'
        $kept.evidence.sessionStatus | Should -Be 'kept, encrypted'
        $kept.message | Should -Match 'was kept as it was, encrypted:'
        @($script:rest | Where-Object { $_.Method -ne 'get' -and $_.Url -match '/variables/' }) | Should -BeNullOrEmpty

        # Missing, and refused: a Warning, with deploy.ps1 again.
        $script:statusVariable = 'Throttled'
        $script:statusVariableAfterDeploy = ''
        $script:statusVariablePutFails = $true
        $refused = & $deploy
        $refused.status | Should -Be 'Warning'
        $refused.evidence.sessionStatus | Should -Be 'missing, not created'
        $refused.message | Should -Match 'it was missing after it, but it couldn''t be created \(ERROR: \(RequestDisallowedByPolicy\) A policy denied the variable\): the runbooks can''t keep the session''s status until it exists\.$'
        $refused.remediation | Should -Be 'Run ./scripts/deploy.ps1 again.'
    }

    It 'says the variable was created only once the deployment that creates it succeeded (the review of 40124992)' {
        $script:statusVariable = ''
        $script:deployFails = $true
        $result = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { (Invoke-DemoActivityControlTemplate -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -Mode 'public' -Confirm:$false).Result }
        $result.status | Should -Be 'Fail'
        $result.evidence.sessionStatus | Should -Be 'to create'
        $result.message | Should -Match 'control\.bicep couldn''t be deployed'
    }

    It 'makes the template create the variable only when asked' {
        $template = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'infra/control/control.bicep') -Raw
        $template | Should -Match 'param createSessionStatus bool = true'
        $template | Should -Match "resource sessionStatus 'Microsoft\.Automation/automationAccounts/variables@[0-9-]+' = if \(createSessionStatus\) \{"
    }

    It 'stores the webhook URL only through the secure template parameter, never in a result or the log' {
        $script:webhookUrl = New-TestWebhookUrl
        $result = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { New-DemoActivityControlWebhook -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -NowUtc ([datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)) -Confirm:$false }
        $result.status | Should -Be 'Pass'
        $script:deployments.Count | Should -Be 1
        $script:deployments[0].Text | Should -Match 'webhook\.bicep'
        $script:deployments[0].Text | Should -Not -Match 'token='
        ($script:deployments[0].Parameters | ConvertFrom-Json -AsHashtable)['parameters']['webhookUri']['value'] | Should -Be $script:webhookUrl
        Test-Path -LiteralPath $script:deployments[0].File | Should -BeFalse -Because 'the parameters file is deleted'
        $token = ($script:webhookUrl -split 'token=')[1]
        (ConvertTo-Json -InputObject $result -Depth 8) | Should -Not -Match ([regex]::Escape($token))
        ($script:logs -join "`n") | Should -Not -Match ([regex]::Escape($token))
        (Protect-DemoText -Text ('POST {0}' -f $script:webhookUrl)) | Should -Not -Match ([regex]::Escape($token))
        $result.message | Should -Match 'until 2027-01-25'
    }

    It 'replaces only the control''s own older webhooks' {
        $script:webhookUrl = New-TestWebhookUrl
        $script:webhooks = @('dbhub-activity-202607010000', 'someone-elses-webhook')
        $null = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { New-DemoActivityControlWebhook -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -NowUtc ([datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)) -Confirm:$false }
        @($script:rest | Where-Object Method -EQ 'delete' | ForEach-Object { ([uri]$_.Url).AbsolutePath.Split('/')[-1] }) | Should -Be @('dbhub-activity-202607010000')
    }

    It 'fails without a URL when generateUri answers something else, and deploys nothing' {
        $script:webhookUrl = 'not a webhook URL'
        $result = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { New-DemoActivityControlWebhook -Config $Config -Name (Get-DemoActivityControlName -Config $Config) -Confirm:$false }
        $result.status | Should -Be 'Fail'
        $script:deployments.Count | Should -Be 0
    }
}

Describe 'Putting the notebook in Fabric (Set-DemoActivityControlFabric)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        $script:shared = 'abcdabcd-abcd-abcd-abcd-abcdabcdabcd'
        $script:capacityStatus = 'Pass'
        $script:folders = @()
        $script:folderStatus = 201
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' })
        $script:outbound = 'Allow'
        $script:endpoints = @()
        $script:fabricPosts = [System.Collections.Generic.List[object]]::new()
        $script:fabricDeletes = [System.Collections.Generic.List[string]]::new()
        # What a created endpoint does: nothing more (the default), puts a pending connection on the vault ('Pending'), or
        # fails like the live one ('Failed', 2026-11-16).
        $script:createdEndpoint = ''
        # Status codes Fabric answers the next endpoint creations with before it accepts one (live, 2026-11-17: HTTP 500
        # seconds after the failed one's delete); with $script:serverErrorCreates, such a creation still makes the endpoint.
        $script:endpointPostStatus = [System.Collections.Generic.Queue[int]]::new()
        $script:serverErrorCreates = $false
        $script:sleeps = [System.Collections.Generic.List[int]]::new()
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { $script:sleeps.Add([int]$Seconds) }
        $script:imports = [System.Collections.Generic.List[object]]::new()
        $script:lakehouses = @(@{ id = 'cccccccc-0000-0000-0000-000000000003'; displayName = 'LH_DatabaseHub' })
        Mock -ModuleName DbHubDemo -CommandName Test-DemoFabricWorkspace -MockWith { @([pscustomobject]@{ checkId = 'FABRIC.P5.CAPACITY'; status = $script:capacityStatus; message = ('The capacity is {0}.' -f $(if ($script:capacityStatus -eq 'Pass') { 'Active' } else { 'Paused' })) }) }
        Mock -ModuleName DbHubDemo -CommandName Import-DemoFabricNotebook -MockWith {
            # A parameter that wasn't passed has no variable in a mock's body under strict mode.
            $folder = [string](Get-Variable -Name 'FolderId' -ValueOnly -ErrorAction SilentlyContinue)
            $script:imports.Add([pscustomobject]@{ WorkspaceId = $WorkspaceId; FolderId = $folder; Notebook = $Notebook })
            [pscustomobject]@{ status = 'Pass'; message = 'was imported.'; remediation = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricRequest -MockWith {
            $path = ([uri]$Uri).AbsolutePath
            if ($Method -eq 'Delete') {
                $script:fabricDeletes.Add($path)
                $script:endpoints = @($script:endpoints | Where-Object { $path -notlike ('*/managedPrivateEndpoints/{0}' -f $_['id']) })
                return [pscustomobject]@{ StatusCode = 200; Body = $null }
            }
            if ($Method -eq 'Post') {
                $script:fabricPosts.Add([pscustomobject]@{ Path = $path; Body = $Body })
                switch -Regex ($path) {
                    '/folders$' { return [pscustomobject]@{ StatusCode = $script:folderStatus; Body = @{ id = '0f0f0f0f-0000-0000-0000-000000000002'; errorCode = 'PreviewApiNotEnabled' } } }
                    '^/v1/workspaces$' { return [pscustomobject]@{ StatusCode = 201; Body = @{ id = '0c0c0c0c-0000-0000-0000-000000000002' } } }
                    '/managedPrivateEndpoints$' {
                        $id = 'endpoint-new-{0}' -f $script:fabricPosts.Count
                        if ($script:endpointPostStatus.Count -gt 0) {
                            $code = $script:endpointPostStatus.Dequeue()
                            if ($script:serverErrorCreates) {
                                $script:endpoints = @($script:endpoints) + @(@{ id = $id; name = $Body['name']; provisioningState = 'Succeeded' })
                                $script:connections.Add([pscustomobject]@{ name = ('connection-{0}' -f $id); status = 'Pending'; description = $Body['requestMessage'] })
                            }
                            return [pscustomobject]@{ StatusCode = $code; Body = @{ errorCode = 'InternalServerError'; message = 'An error occured'; requestId = 'request-1' } }
                        }
                        if ($script:createdEndpoint -eq 'Failed') {
                            $script:endpoints = @($script:endpoints) + @(@{ id = $id; name = $Body['name']; provisioningState = 'Failed' })
                        }
                        elseif ($script:createdEndpoint -eq 'Pending') {
                            $script:endpoints = @($script:endpoints) + @(@{ id = $id; name = $Body['name']; provisioningState = 'Succeeded' })
                            $script:connections.Add([pscustomobject]@{ name = ('connection-{0}' -f $id); status = 'Pending'; description = $Body['requestMessage'] })
                        }
                        return [pscustomobject]@{ StatusCode = 201; Body = @{ id = $id } }
                    }
                }
                return [pscustomobject]@{ StatusCode = 400; Body = $null }
            }
            switch -Regex ($path) {
                '/folders$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ value = @($script:folders) } } }
                '/networking/communicationPolicy$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ outbound = @{ publicAccessRules = @{ defaultAction = $script:outbound } } } } }
                '/managedPrivateEndpoints$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ value = @($script:endpoints) } } }
                '/lakehouses$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ value = @($script:lakehouses) } } }
                '^/v1/workspaces$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ value = @($script:fabricWorkspaces) } } }
                '^/v1/workspaces/[^/]+$' { return [pscustomobject]@{ StatusCode = 200; Body = @{ id = $script:shared; capacityId = 'capacity-1' } } }
            }
            return [pscustomobject]@{ StatusCode = 404; Body = $null }
        }
        function Invoke-Placement([string] $Mode) {
            $config = New-ControlConfig -WorkspaceName 'DBHub Control'
            InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config; Mode = $Mode; Token = (New-TestSecureString) } {
                $name = Get-DemoActivityControlName -Config $Config
                $setting = Get-DemoActivityControlRunbookSetting -Config $Config -Name $name -IdentityClientId '99999999-9999-9999-9999-999999999999'
                Set-DemoActivityControlFabric -Config $Config -Name $name -Mode $Mode -Setting $setting -Token $Token -ApprovalWaitMinutes 0 -Confirm:$false
            }
        }
    }

    It 'public: imports the notebook into the existing folder "DBHub Control"' {
        $script:folders = @(@{ id = '0f0f0f0f-0000-0000-0000-000000000001'; displayName = 'DBHub Control' })
        $results = @(Invoke-Placement -Mode 'public')
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.FOLDER').status | Should -Be 'Pass'
        $script:fabricPosts.Count | Should -Be 0
        $script:imports.Count | Should -Be 1
        $script:imports[0].WorkspaceId | Should -Be $script:shared
        $script:imports[0].FolderId | Should -Be '0f0f0f0f-0000-0000-0000-000000000001'
    }

    It 'public: creates the folder (Folders - Create Folder), then imports the notebook into it' {
        $results = @(Invoke-Placement -Mode 'public')
        @($script:fabricPosts | ForEach-Object Path) | Should -Be @(('/v1/workspaces/{0}/folders' -f $script:shared))
        $script:fabricPosts[0].Body['displayName'] | Should -Be 'DBHub Control'
        $script:imports[0].FolderId | Should -Be '0f0f0f0f-0000-0000-0000-000000000002'
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK').status | Should -Be 'Pass'
    }

    It 'public: puts the notebook in the workspace''s root, with a Warning, when the preview Folders API refuses' {
        $script:folderStatus = 403
        $results = @(Invoke-Placement -Mode 'public')
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.FOLDER').status | Should -Be 'Warning'
        $script:imports[0].WorkspaceId | Should -Be $script:shared
        $script:imports[0].FolderId | Should -BeNullOrEmpty
    }

    It 'makes the demo''s lakehouse the notebook''s default lakehouse, read by name, so Run all saves each history in its own Spark session' {
        # Fabric blocks a reference run whose notebook names another lakehouse than the caller's (Learn, NotebookUtils).
        $script:folders = @(@{ id = '0f0f0f0f-0000-0000-0000-000000000001'; displayName = 'DBHub Control' })
        $results = @(Invoke-Placement -Mode 'public')
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.LAKEHOUSE').status | Should -Be 'Pass'
        $text = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:imports[0].Notebook.Definition['parts'][0]['payload']))
        $binding = ($text | ConvertFrom-Json -AsHashtable -Depth 64)['metadata']['dependencies']['lakehouse']
        $binding['default_lakehouse'] | Should -Be 'cccccccc-0000-0000-0000-000000000003'
        $binding['default_lakehouse_workspace_id'] | Should -Be $script:shared
        $binding['default_lakehouse_name'] | Should -Be 'LH_DatabaseHub'
        $text | Should -Match 'DEMO_LAKEHOUSE_ID = \\"cccccccc-0000-0000-0000-000000000003\\"'
        $script:fabricPosts.Count | Should -Be 0 -Because 'the lakehouse is only read'
    }

    It 'imports the notebook without a lakehouse, with a Warning that says what that means, when the demo''s lakehouse isn''t there' {
        $script:folders = @(@{ id = '0f0f0f0f-0000-0000-0000-000000000001'; displayName = 'DBHub Control' })
        $script:lakehouses = @()
        $results = @(Invoke-Placement -Mode 'public')
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK').status | Should -Be 'Pass'
        $lakehouse = @($results | Where-Object checkId -EQ 'CONTROL.FABRIC.LAKEHOUSE')
        $lakehouse.Count | Should -Be 1
        $lakehouse[0].status | Should -Be 'Warning'
        $lakehouse[0].message | Should -Match 'separate Spark job, which a capacity whose Spark cores are all in use refuses \(HTTP 430\)'
        $lakehouse[0].remediation | Should -Match 'deploy\.ps1'
        $text = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:imports[0].Notebook.Definition['parts'][0]['payload']))
        ($text | ConvertFrom-Json -AsHashtable -Depth 64)['metadata'].Contains('dependencies') | Should -BeFalse
        $text | Should -Match 'DEMO_LAKEHOUSE_ID = \\"\\"'
        $script:fabricPosts.Count | Should -Be 0 -Because 'nothing here creates a lakehouse'
    }

    It 'creates nothing, and never touches the capacity, when it isn''t Active' {
        $script:capacityStatus = 'Fail'
        $results = @(Invoke-Placement -Mode 'private')
        $results.Count | Should -Be 1
        $results[0].status | Should -Be 'Manual action required'
        $results[0].message | Should -Match 'never resumes, pauses, or scales'
        $script:fabricPosts.Count | Should -Be 0
        $script:imports.Count | Should -Be 0
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
    }

    It 'tells deploy.ps1 which workspaces it used, for destroy.ps1''s guard: the demo''s, and the one the notebook is in (2026-11-17)' {
        $public = @(Invoke-Placement -Mode 'public') | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK'
        $public.evidence.demoWorkspaceId | Should -Be $script:shared
        $public.evidence.workspaceId | Should -Be $script:shared -Because 'a public vault''s notebook is in a folder of the demo''s workspace'
        $script:connections.Add([pscustomobject]@{ name = 'connection-1'; status = 'Pending'; description = 'DBHub Control notebook to the control vault (ADR 0020)' })
        $private = @(Invoke-Placement -Mode 'private') | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK'
        $private.evidence.demoWorkspaceId | Should -Be $script:shared
        $private.evidence.workspaceId | Should -Be '0c0c0c0c-0000-0000-0000-000000000002'
        $script:capacityStatus = 'Fail'
        $paused = @(Invoke-Placement -Mode 'private')
        $paused[0].evidence.demoWorkspaceId | Should -Be $script:shared -Because 'the demo''s workspace is known before the capacity is read'
    }

    It 'private: creates the DBHub Control workspace on the same capacity, a managed private endpoint to the vault, approves it on the vault, and imports the notebook there' {
        $script:connections.Add([pscustomobject]@{ name = 'connection-1'; status = 'Pending'; description = 'DBHub Control notebook to the control vault (ADR 0020)' })
        $script:connections.Add([pscustomobject]@{ name = 'connection-2'; status = 'Pending'; description = 'Someone else''s endpoint' })
        $name = Get-ControlName (New-ControlConfig)
        $results = @(Invoke-Placement -Mode 'private')
        @($script:fabricPosts | ForEach-Object Path) | Should -Be @('/v1/workspaces', '/v1/workspaces/0c0c0c0c-0000-0000-0000-000000000002/managedPrivateEndpoints')
        $script:fabricPosts[0].Body['displayName'] | Should -Be 'DBHub Control'
        $script:fabricPosts[0].Body['capacityId'] | Should -Be 'capacity-1'
        $endpoint = $script:fabricPosts[1].Body
        $endpoint['name'] | Should -Be $name.PrivateEndpoint
        $endpoint['targetPrivateLinkResourceId'] | Should -Be $name.KeyVaultId
        $endpoint['targetSubresourceType'] | Should -Be 'vault'
        $script:connections[0].status | Should -Be 'Approved'
        $script:connections[1].status | Should -Be 'Pending' -Because 'only the control''s own request is approved'
        @($script:rest | Where-Object Method -EQ 'put' | ForEach-Object { ([uri]$_.Url).AbsolutePath }) | Should -Be @(('{0}/privateEndpointConnections/connection-1' -f $name.KeyVaultId))
        $script:imports[0].WorkspaceId | Should -Be '0c0c0c0c-0000-0000-0000-000000000002'
        foreach ($id in 'CONTROL.FABRIC.WORKSPACE', 'CONTROL.FABRIC.OUTBOUND', 'CONTROL.FABRIC.ENDPOINT', 'CONTROL.FABRIC.NOTEBOOK') {
            ($results | Where-Object checkId -EQ $id).status | Should -Be 'Pass' -Because $id
        }
    }

    It 'private: deletes a managed private endpoint that Fabric failed to provision, creates it again, and approves the new one' {
        # Live, 2026-11-16: Fabric's write of the connection to the vault ended BadRequest, the endpoint read Failed, and
        # the vault never got a connection, so waiting for one, or a rerun that found the endpoint by name, couldn't help.
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $name = Get-ControlName (New-ControlConfig)
        $script:endpoints = @(@{ id = 'endpoint-failed'; name = $name.PrivateEndpoint; provisioningState = 'Failed' })
        $script:createdEndpoint = 'Pending'
        $results = @(Invoke-Placement -Mode 'private')
        @($script:fabricDeletes) | Should -Be @('/v1/workspaces/0c0c0c0c-0000-0000-0000-000000000002/managedPrivateEndpoints/endpoint-failed')
        @($script:fabricPosts | ForEach-Object Path) | Should -Be @('/v1/workspaces/0c0c0c0c-0000-0000-0000-000000000002/managedPrivateEndpoints')
        $script:fabricPosts[0].Body['name'] | Should -Be $name.PrivateEndpoint
        @($script:connections | Where-Object status -EQ 'Approved').Count | Should -Be 1
        $endpoint = $results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT'
        $endpoint.status | Should -Be 'Pass'
        $endpoint.message | Should -Match 'failed to provision it at first, so it was deleted and created again'
        $endpoint.evidence['replaced'] | Should -BeTrue
    }

    It 'private: replaces a failed endpoint once per run, and says what works, when Fabric fails it again' {
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $name = Get-ControlName (New-ControlConfig)
        $script:endpoints = @(@{ id = 'endpoint-failed'; name = $name.PrivateEndpoint; provisioningState = 'Failed' })
        $script:createdEndpoint = 'Failed'
        $results = @(Invoke-Placement -Mode 'private')
        $script:fabricDeletes.Count | Should -Be 1 -Because 'a run replaces a failed endpoint once, so it never loops'
        $script:fabricPosts.Count | Should -Be 1
        $endpoint = $results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT'
        $endpoint.status | Should -Be 'Manual action required'
        $endpoint.message | Should -Match 'Fabric failed to provision the managed private endpoint to kv-dbhub-ctl-\w+ \(again after this run deleted it and created it again\), so the vault has no connection to approve'
        $endpoint.message | Should -Not -Match 'Fabric creates it in a few minutes' -Because 'a failed endpoint isn''t created by waiting'
        $endpoint.remediation | Should -Match 'it deletes the failed endpoint and creates it again'
        $endpoint.remediation | Should -Not -Match 'approve the pending connection' -Because 'there''s no connection to approve'
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.NOTEBOOK').status | Should -Be 'Pass' -Because 'the notebook is still imported'
    }

    It 'private: creates the replacement again when Fabric answers its creation with a server error, in the same run' {
        # Live, 2026-11-17: the create sent seconds after the failed one's delete got HTTP 500, and the same create succeeded
        # two minutes later, in a second run.
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $name = Get-ControlName (New-ControlConfig)
        $script:endpoints = @(@{ id = 'endpoint-failed'; name = $name.PrivateEndpoint; provisioningState = 'Failed' })
        $script:createdEndpoint = 'Pending'
        $script:endpointPostStatus.Enqueue(500)
        $results = @(Invoke-Placement -Mode 'private')
        $script:fabricDeletes.Count | Should -Be 1
        $script:fabricPosts.Count | Should -Be 2
        @($script:sleeps) | Should -Contain 60
        $endpoint = $results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT'
        $endpoint.status | Should -Be 'Pass'
        $endpoint.message | Should -Match 'failed to provision it at first, so it was deleted and created again'
    }

    It 'private: doesn''t create the endpoint twice when Fabric made it despite the server error' {
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $script:endpointPostStatus.Enqueue(500)
        $script:serverErrorCreates = $true
        $results = @(Invoke-Placement -Mode 'private')
        @($script:fabricPosts | Where-Object Path -Like '*/managedPrivateEndpoints').Count | Should -Be 1 -Because 'the list is read before a new try, and the POST isn''t idempotent'
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT').status | Should -Be 'Pass'
    }

    It 'private: stops after three tries when Fabric keeps answering the creation with a server error' {
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $name = Get-ControlName (New-ControlConfig)
        $script:endpoints = @(@{ id = 'endpoint-failed'; name = $name.PrivateEndpoint; provisioningState = 'Failed' })
        foreach ($code in 500, 503, 500, 500) {
            $script:endpointPostStatus.Enqueue($code)
        }
        $results = @(Invoke-Placement -Mode 'private')
        $script:fabricPosts.Count | Should -Be 3
        @($script:sleeps) | Should -Be @(60, 120)
        $endpoint = $results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT'
        $endpoint.status | Should -Be 'Manual action required'
        $endpoint.message | Should -Match 'replacing it failed: HTTP 500 InternalServerError An error occured \(request request-1\) \(3 tries\)'
    }

    It 'private: reports outbound access protection that someone turned on as a Fail, and never changes it' {
        $script:fabricWorkspaces = @(@{ id = $script:shared; displayName = 'Demo workspace' }, @{ id = '0c0c0c0c-0000-0000-0000-000000000002'; displayName = 'DBHub Control' })
        $script:outbound = 'Deny'
        $script:endpoints = @(@{ id = 'endpoint-1'; name = (Get-ControlName (New-ControlConfig)).PrivateEndpoint })
        $script:connections.Add([pscustomobject]@{ name = 'connection-1'; status = 'Approved'; description = 'Approved by setup-activity-control.ps1 for the DBHub Control workspace (ADR 0020)' })
        $results = @(Invoke-Placement -Mode 'private')
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.OUTBOUND').status | Should -Be 'Fail'
        $script:fabricPosts.Count | Should -Be 0 -Because 'the workspace and its endpoint exist, and nothing changes the policy'
        ($results | Where-Object checkId -EQ 'CONTROL.FABRIC.ENDPOINT').status | Should -Be 'Pass'
    }
}

Describe 'Removing the control (setup-activity-control.ps1 -Remove)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { [pscustomobject]@{ checkId = 'PREFLIGHT.GUARD.CONTEXT'; status = 'Pass'; message = 'ok'; remediation = '' } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricToken -MockWith { New-TestSecureString }
        Mock -ModuleName DbHubDemo -CommandName Find-DemoFabricItem -MockWith { [pscustomobject]@{ Items = @(@{ id = 'notebook-1'; displayName = 'NB_DatabaseHub_Control' }) } }
        # Fabric lists the endpoint until its delete, then for $script:endpointReads more reads: it deletes it in the
        # background (live, 2026-12-02).
        $script:endpointDeleted = $false
        $script:endpointReads = 0
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricRequest -MockWith {
            if ($Method -eq 'Delete') {
                $script:ops.Add(('fabric delete {0}' -f ([uri]$Uri).AbsolutePath))
                if ($Uri -like '*/managedPrivateEndpoints/*') { $script:endpointDeleted = $true }
                return [pscustomobject]@{ StatusCode = 200; Body = $null }
            }
            $path = ([uri]$Uri).AbsolutePath
            $value = switch -Regex ($path) {
                '/folders$' { @(@{ id = 'folder-1'; displayName = 'DBHub Control' }) }
                '/workspaces$' { @(@{ id = 'workspace-2'; displayName = 'DBHub Control' }, @{ id = 'workspace-3'; displayName = 'Someone else' }) }
                '/managedPrivateEndpoints$' {
                    if (-not $script:endpointDeleted) { @(@{ id = 'endpoint-1'; name = 'mpe-kv' }) }
                    elseif ($script:endpointReads -ne 0) { $script:endpointReads--; @(@{ id = 'endpoint-1'; name = 'mpe-kv' }) }
                }
                default { @() }
            }
            return [pscustomobject]@{ StatusCode = 200; Body = @{ value = $value } }
        }
        $config = New-ControlConfig
        $name = Get-ControlName $config
        $role = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:customRoleId
        $script:assignments.Add([pscustomobject]@{ name = '10000000-0000-0000-0000-000000000001'; scope = $name.DemoResourceGroupId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '10000000-0000-0000-0000-000000000003'; scope = $name.SecretId; roleDefinitionId = ('/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6' -f $script:sub); principalId = $script:callerId })
    }

    It 'deletes nothing with -WhatIf' {
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -WhatIf)
        $script:ops.Count | Should -Be 0
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        @($script:azCalls | Where-Object { $_ -match 'delete' }) | Should -BeNullOrEmpty
        foreach ($id in 'CONTROL.REMOVE.FABRIC', 'CONTROL.REMOVE.ROLES', 'CONTROL.REMOVE.RESOURCES') {
            ($results | Where-Object checkId -EQ $id).status | Should -Be 'Not selected' -Because $id
        }
    }

    It 'removes Fabric first, then the roles, then the resources, and keeps a group that still holds something' {
        $script:leftInGroup = 1
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig -WorkspaceName 'DBHub Control') -Remove -Force)
        $script:ops | Should -Contain 'fabric delete /v1/workspaces/abcdabcd-abcd-abcd-abcd-abcdabcdabcd/items/notebook-1'
        $script:ops | Should -Contain 'fabric delete /v1/workspaces/workspace-2'
        $script:ops | Should -Not -Contain 'fabric delete /v1/workspaces/workspace-3'
        $ops = [string[]]$script:ops.ToArray()
        $lastFabric = [array]::FindLastIndex($ops, [Predicate[string]] { param($op) $op -like 'fabric delete*' })
        $firstRole = [array]::FindIndex($ops, [Predicate[string]] { param($op) $op -like 'arm delete */roleAssignments/*' })
        $lastRole = [array]::FindLastIndex($ops, [Predicate[string]] { param($op) $op -like 'arm delete */roleDefinitions/*' })
        $account = [array]::FindIndex($ops, [Predicate[string]] { param($op) $op -like 'arm delete */automationAccounts/aa-dbhub-control' })
        $lastFabric | Should -BeGreaterOrEqual 0
        $firstRole | Should -BeGreaterThan $lastFabric
        $lastRole | Should -BeGreaterThan $firstRole
        $account | Should -BeGreaterThan $lastRole
        $script:assignments.Count | Should -Be 0
        @($script:rest | Where-Object { $_.Method -eq 'post' -and $_.Url -match '/deletedVaults/.+/purge' }).Count | Should -Be 1
        @($script:azCalls | Where-Object { $_ -like 'group delete*' }) | Should -BeNullOrEmpty
        ($results | Where-Object checkId -EQ 'CONTROL.REMOVE.RESOURCES').message | Should -Match 'was kept'
    }

    It 'deletes the control workspace once Fabric has deleted its managed private endpoint, which it does in the background (live, 2026-12-02)' {
        $script:leftInGroup = 1
        $script:endpointReads = 1
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig -WorkspaceName 'DBHub Control') -Remove -Force)
        $ops = [string[]]$script:ops.ToArray()
        @($ops | Where-Object { $_ -like 'fabric delete /v1/workspaces/workspace-2*' }) | Should -Be @('fabric delete /v1/workspaces/workspace-2/managedPrivateEndpoints/endpoint-1', 'fabric delete /v1/workspaces/workspace-2')
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -ParameterFilter { $Seconds -eq 10 } -Times 1 -Exactly
        $fabric = $results | Where-Object checkId -EQ 'CONTROL.REMOVE.FABRIC'
        $fabric.status | Should -Be 'Pass'
        $fabric.message | Should -Match 'the workspace "DBHub Control"'
    }

    It 'deletes the group when nothing else is left in it' {
        $script:leftInGroup = 0
        $null = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -Force -SkipFabric)
        @($script:azCalls | Where-Object { $_ -like 'group delete --name rg-dbhub-control*' }).Count | Should -Be 1
        @($script:ops | Where-Object { $_ -like 'fabric *' }) | Should -BeNullOrEmpty -Because '-SkipFabric leaves Fabric alone'
    }

    It 'says which resources were already gone, and sends them no delete: <Case>' -ForEach @(
        # Live, 2026-11-22: after destroy.ps1 had deleted the control, -Remove -Force -SkipFabric said "Deleted: " for all
        # three. Resource Manager answers a delete of what doesn't exist with 204, or 404 when its group is gone too.
        @{ Case = 'everything gone, the group too, as after destroy.ps1'; Identity = $false; Vault = $false; Account = $false; GroupGone = $true; Left = 0; Deleted = @(); Expected = 'Already gone: id-dbhub-automation, {vault}, aa-dbhub-control. rg-dbhub-control is already gone.' }
        @{ Case = 'everything gone, the group kept for what else it holds'; Identity = $false; Vault = $false; Account = $false; GroupGone = $false; Left = 1; Deleted = @(); Expected = 'Already gone: id-dbhub-automation, {vault}, aa-dbhub-control. rg-dbhub-control was kept: it holds 1 other resource(s): id-github-oidc-1.' }
        @{ Case = 'only the identity gone'; Identity = $false; Vault = $true; Account = $true; GroupGone = $false; Left = 0; Deleted = @('vaults', 'automationAccounts'); Expected = 'Deleted: {vault}, the vault purge, aa-dbhub-control. Already gone: id-dbhub-automation. rg-dbhub-control was empty and is being deleted.' }
    ) {
        $script:identityExists = $Identity
        $script:vaultExists = $Vault
        $script:vaultPurgeable = $Vault
        $script:secretExists = $Vault
        $script:accountExists = $Account
        $script:controlGroupGone = $GroupGone
        $script:leftInGroup = $Left
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -Force -SkipFabric)

        $resources = $results | Where-Object checkId -EQ 'CONTROL.REMOVE.RESOURCES'
        $resources.status | Should -Be 'Pass'
        $resources.message | Should -BeExactly ($Expected -replace '\{vault\}', (Get-ControlName (New-ControlConfig)).KeyVault)
        # The resources themselves, not the role assignments on the vault's secrets, which the roles' removal deletes.
        $deletes = @($script:ops | Where-Object { $_ -match '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$' } | ForEach-Object { $_ -replace '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$', '$1' })
        ($deletes -join ', ') | Should -Be ($Deleted -join ', ') -Because 'a resource that''s already gone gets no delete'
    }

    # The review of 842a3e5c probed these three (2026-11-22); destroy.ps1 runs the same code for DESTROY.CONTROL.RESOURCES.
    It 'sends the delete when Azure refuses the read, and never calls the resource already gone: <Case>' -ForEach @(
        @{ Case = 'the delete allowed'; Refuses = @('get'); Status = 'Pass'; Deleted = @('userAssignedIdentities', 'vaults', 'automationAccounts') }
        @{ Case = 'the delete refused too'; Refuses = @('get', 'delete'); Status = 'Fail'; Deleted = @('userAssignedIdentities', 'vaults') }
    ) {
        $script:identityRefuses = $Refuses
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -Force -SkipFabric)

        $vault = (Get-ControlName (New-ControlConfig)).KeyVault
        $resources = $results | Where-Object checkId -EQ 'CONTROL.REMOVE.RESOURCES'
        $resources.status | Should -Be $Status
        $resources.message | Should -Not -Match 'Already gone' -Because 'a refused read doesn''t say whether the identity is there'
        if ($Status -eq 'Pass') {
            $resources.message | Should -BeExactly ('Deleted: id-dbhub-automation, {0}, the vault purge, aa-dbhub-control. rg-dbhub-control was empty and is being deleted.' -f $vault)
        }
        else {
            $resources.message | Should -BeLike ('Deleted: {0}, the vault purge. Failed: id-dbhub-automation: ERROR: (AuthorizationFailed) *userAssignedIdentities/delete*; aa-dbhub-control: kept until the rest is deleted.*' -f $vault)
        }
        $deletes = @($script:ops | Where-Object { $_ -match '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$' } | ForEach-Object { $_ -replace '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$', '$1' })
        ($deletes -join ', ') | Should -Be ($Deleted -join ', ') -Because 'the identity''s delete is still sent'
    }

    It 'calls a resource that goes between its read and its delete already gone' {
        # Another run deletes the control's group after the identity's read, so Resource Manager answers the identity's
        # delete with 404, and every later read in the group too. The vault went with the group, soft-deleted, so its purge
        # still runs.
        $script:groupGoesAtDelete = $true
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -Force -SkipFabric)

        $resources = $results | Where-Object checkId -EQ 'CONTROL.REMOVE.RESOURCES'
        $resources.status | Should -Be 'Pass'
        $resources.message | Should -BeExactly ('Deleted: the vault purge. Already gone: id-dbhub-automation, {0}, aa-dbhub-control. rg-dbhub-control is already gone.' -f (Get-ControlName (New-ControlConfig)).KeyVault)
        $deletes = @($script:ops | Where-Object { $_ -match '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$' } | ForEach-Object { $_ -replace '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$', '$1' })
        ($deletes -join ', ') | Should -Be 'userAssignedIdentities' -Because 'the identity was there when it was read'
    }

    It 'purges a vault that''s deleted but not purged yet, and calls it already gone: <Case>' -ForEach @(
        @{ Case = 'the rest still there'; Rest = $true; GroupGone = $false; Deleted = @('userAssignedIdentities', 'automationAccounts'); Expected = 'Deleted: id-dbhub-automation, the vault purge, aa-dbhub-control. Already gone: {vault}. rg-dbhub-control was empty and is being deleted.' }
        @{ Case = 'the rest gone with the group'; Rest = $false; GroupGone = $true; Deleted = @(); Expected = 'Deleted: the vault purge. Already gone: id-dbhub-automation, {vault}, aa-dbhub-control. rg-dbhub-control is already gone.' }
    ) {
        # A deleted vault stays, soft-deleted, until it's purged: a read of it is 404, and its purge works
        # (https://learn.microsoft.com/azure/key-vault/general/soft-delete-overview).
        $script:vaultExists = $false
        $script:vaultPurgeable = $true
        $script:secretExists = $false
        $script:identityExists = $Rest
        $script:accountExists = $Rest
        $script:controlGroupGone = $GroupGone
        $results = @(Invoke-DemoActivityControlSetup -Config (New-ControlConfig) -Remove -Force -SkipFabric)

        $resources = $results | Where-Object checkId -EQ 'CONTROL.REMOVE.RESOURCES'
        $resources.status | Should -Be 'Pass'
        $resources.message | Should -BeExactly ($Expected -replace '\{vault\}', (Get-ControlName (New-ControlConfig)).KeyVault)
        @($script:rest | Where-Object { $_.Method -eq 'post' -and $_.Url -match '/deletedVaults/.+/purge' }).Count | Should -Be 1
        $deletes = @($script:ops | Where-Object { $_ -match '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$' } | ForEach-Object { $_ -replace '^arm delete .*/(userAssignedIdentities|vaults|automationAccounts)/[^/]+$', '$1' })
        ($deletes -join ', ') | Should -Be ($Deleted -join ', ') -Because 'a vault that''s deleted gets its purge, not a delete'
    }
}

Describe 'Validation and status (Test-DemoActivityControl, STATUS.CONTROL)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        $config = New-ControlConfig
        $name = Get-ControlName $config
        $role = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:customRoleId
        $reader = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6' -f $script:sub
        $writer = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:writerRoleId
        $script:assignments.Add([pscustomobject]@{ name = '1'; scope = $name.DemoResourceGroupId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '2'; scope = $name.AutomationAccountId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '3'; scope = $name.SecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '4'; scope = $name.StatusSecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '5'; scope = $name.MetricsSecretId; roleDefinitionId = $reader; principalId = $script:callerId })
        $script:assignments.Add([pscustomobject]@{ name = '6'; scope = $name.StatusSecretId; roleDefinitionId = $writer; principalId = $script:identityPrincipal })
        $script:assignments.Add([pscustomobject]@{ name = '7'; scope = $name.MetricsSecretId; roleDefinitionId = $writer; principalId = $script:identityPrincipal })
        $script:webhooks = @('dbhub-activity-202610270000')
        $script:now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)
    }

    It 'checks the control whatever an older configuration says: it''s part of every deployment since 2026-11-14 (ADR 0026)' {
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig -Enabled $false) -NowUtc $script:now)
        @($results | ForEach-Object checkId) | Should -Contain 'CONTROL.SETUP'
        ($results | Where-Object checkId -EQ 'CONTROL.SETUP').status | Should -Be 'Pass'
    }

    It 'passes when everything is in place' {
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig) -NowUtc $script:now)
        @($results | ForEach-Object checkId) | Should -Be @('CONTROL.SETUP', 'CONTROL.WEBHOOK', 'CONTROL.ROLE.A1', 'CONTROL.ROLE.A2', 'CONTROL.ROLE.A3', 'CONTROL.ROLE.A4', 'CONTROL.AUTOSTOP', 'CONTROL.SAFETYSTOP')
        @($results | Where-Object status -NE 'Pass') | Should -BeNullOrEmpty
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty -Because 'validation only reads'
    }

    It 'names deploy.ps1 for a control that isn''t set up, with -ConfigPath only when one was given, since validate.ps1 and status.ps1 pass none (the review of dd5aee1)' {
        $script:accountExists = $false
        $setup = @(Test-DemoActivityControl -Config (New-ControlConfig) -NowUtc $script:now) | Where-Object checkId -EQ 'CONTROL.SETUP'
        $setup.status | Should -Be 'Manual action required'
        $setup.remediation | Should -BeExactly 'Run ./scripts/deploy.ps1.'
        $other = @(Test-DemoActivityControl -Config (New-ControlConfig) -ConfigPath './config/other.config.json' -NowUtc $script:now) | Where-Object checkId -EQ 'CONTROL.SETUP'
        $other.remediation | Should -BeExactly 'Run ./scripts/deploy.ps1 -ConfigPath ./config/other.config.json.'
    }

    It 'reports a missing A1 after a redeploy as a Warning with the grant script' {
        $script:assignments.RemoveAt(0)
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -NowUtc $script:now)
        $a1 = $results | Where-Object checkId -EQ 'CONTROL.ROLE.A1'
        $a1.status | Should -Be 'Warning'
        $a1.remediation | Should -Match ([regex]::Escape('./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
    }

    It 'reports an operator role from before 2026-11-14, without the session''s actions, and A4 that''s missing, each with the grant script' {
        $script:roleActions = @($script:approvedActions | Where-Object { $_ -notmatch 'flexibleServers/(write|delete)$|configurations/write|/join/action|metrics/read|tags/write' })
        $script:assignments.RemoveAt(6)
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -NowUtc $script:now)
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Warning'
        $definition.message | Should -Match 'lacks 7 of its approved actions'
        $definition.message | Should -Match 'runs without T4''s read replica'
        $a4 = $results | Where-Object checkId -EQ 'CONTROL.ROLE.A4'
        $a4.status | Should -Be 'Warning'
        $a4.message | Should -Match 'dbhub-session-metrics'
        $a4.remediation | Should -Match 'grant-safety-stop\.ps1'
    }

    It 'reports an operator role from before 2026-11-19, without T5''s container actions: its container stays between sessions and bills' {
        $script:roleActions = @($script:approvedActions | Where-Object { $_ -notlike 'Microsoft.DocumentDB/*' })
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -NowUtc $script:now)
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Warning'
        $definition.message | Should -Be 'The custom role "DbHub Demo Activity Operator" lacks 3 of its approved actions (Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/read, Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/write, Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/delete), so T5''s container can''t exist only during a session: it stays between sessions, and its throughput keeps billing.'
        $definition.remediation | Should -Match 'grant-safety-stop\.ps1'
    }

    It 'reports an operator role from before 2026-11-23, without the network join actions: Run all can''t create T4''s read replica where Azure checks them' {
        $script:roleActions = @($script:approvedActions | Where-Object { $_ -notlike 'Microsoft.Network/*' })
        $results = @(Test-DemoActivityControl -Config (New-ControlConfig) -ConfigPath './config/demo.config.json' -NowUtc $script:now)
        $definition = $results | Where-Object checkId -EQ 'CONTROL.ROLE.DEFINITION'
        $definition.status | Should -Be 'Warning'
        $definition.message | Should -Be 'The custom role "DbHub Demo Activity Operator" lacks 2 of its approved actions (Microsoft.Network/virtualNetworks/subnets/join/action, Microsoft.Network/privateDnsZones/join/action), so Run all can''t create T4''s read replica where Azure checks that it may join T4''s subnet and private DNS zone, as in West Central US since 2026-11-23: a session there runs without it, and Database Hub''s Read replica lag stays empty.'
        @($definition.evidence['lacking']) | Should -Be @('Microsoft.Network/virtualNetworks/subnets/join/action', 'Microsoft.Network/privateDnsZones/join/action')
        $definition.remediation | Should -Match ([regex]::Escape('./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
    }

    It 'warns 14 days before the webhook expires, and needs a rotation once it has' -ForEach @(
        @{ Days = 10; Status = 'Warning' }
        @{ Days = -1; Status = 'Manual action required' }
    ) {
        $script:webhookExpiry = $script:now.AddDays($Days)
        $hook = @(Test-DemoActivityControl -Config (New-ControlConfig) -NowUtc $script:now) | Where-Object checkId -EQ 'CONTROL.WEBHOOK'
        $hook.status | Should -Be $Status
        $hook.remediation | Should -Match '-RotateWebhook'
    }

    It 'reports an active run, and warns about an auto-stop that should have run long ago' -ForEach @(
        @{ Minutes = 30; Status = 'Pass'; Match = 'is active' }
        @{ Minutes = -90; Status = 'Warning'; Match = 'may have failed' }
    ) {
        $script:autoStop = $script:now.AddMinutes($Minutes)
        $stop = @(Test-DemoActivityControl -Config (New-ControlConfig) -NowUtc $script:now) | Where-Object checkId -EQ 'CONTROL.AUTOSTOP'
        $stop.status | Should -Be $Status
        $stop.message | Should -Match $Match
    }

    It 'sums the checks up in STATUS.CONTROL with the worst status' {
        $script:assignments.RemoveAt(0)
        $status = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig); Now = $script:now } { Get-DemoActivityControlStatus -Config $Config -NowUtc $Now }
        $status.checkId | Should -Be 'STATUS.CONTROL'
        $status.status | Should -Be 'Warning'
        $status.remediation | Should -Match 'grant-safety-stop\.ps1'
    }

    It 'reads the daily T4 safety stop''s schedule the same way for CONTROL.SAFETYSTOP, stop-demo.ps1, and status.ps1 (review of 20e855c): <Case>' -ForEach @(
        @{ Case = 'scheduled and linked'; Exists = $true; Linked = $true; ReadFails = $false; State = 'Scheduled'; Status = 'Pass'; Match = '^The daily T4 safety stop is scheduled \(next 2026-10-27 23:15 UTC\)\.$' }
        @{ Case = 'scheduled, not linked to DbHub-Stop'; Exists = $true; Linked = $false; ReadFails = $false; State = 'NotScheduled'; Status = 'Warning'; Match = 'isn''t scheduled, so a stopped T4 starts itself after 7 days' }
        @{ Case = 'missing (setup couldn''t schedule it)'; Exists = $false; Linked = $false; ReadFails = $false; State = 'NotScheduled'; Status = 'Warning'; Match = 'isn''t scheduled, so a stopped T4 starts itself after 7 days' }
        @{ Case = 'unreadable'; Exists = $true; Linked = $true; ReadFails = $true; State = 'Unknown'; Status = 'Warning'; Match = 'schedule couldn''t be read' }
    ) {
        $script:safetyStop = $Exists
        $script:safetyStopLinked = $Linked
        $script:safetyStopReadFails = $ReadFails
        $safety = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig) } { Get-DemoT4SafetyStopState -Config $Config }
        $safety.State | Should -Be $State
        if ($State -eq 'Scheduled') {
            $safety.NextRunUtc | Should -Be ([datetime]::new(2026, 10, 27, 23, 15, 0, [System.DateTimeKind]::Utc))
        }
        $check = @(Test-DemoActivityControl -Config (New-ControlConfig) -NowUtc $script:now) | Where-Object checkId -EQ 'CONTROL.SAFETYSTOP'
        $check.status | Should -Be $Status
        $check.message | Should -Match $Match
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty -Because 'it only reads'
    }

    It 'reads the daily T4 safety stop whatever an older configuration says (ADR 0026)' {
        $safety = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig -Enabled $false) } { Get-DemoT4SafetyStopState -Config $Config }
        $safety.State | Should -Be 'Scheduled'
    }

    It 'lets Security validation accept A1 at the demo group, under this environment''s name for the role' {
        $text = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/Private/ValidationSecurity.ps1') -Raw
        $text | Should -Match '\$controlRole = \(Get-DemoActivityControlName -Config \$config\)\.RoleName'
        $text | Should -Match '\$controlOn -and \$role -eq \$controlRole -and \[string\]::Equals\(\$scope, \$groupScope'
    }
}

Describe 'stop-demo.ps1, start-demo.ps1, and a pending auto-stop (Clear-DemoActivityControlAutoStop)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        $script:now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)
        function Invoke-Clear([string] $Purpose, [switch] $DryRun) {
            InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig); Purpose = $Purpose; Now = $script:now; DryRun = [bool]$DryRun } {
                Clear-DemoActivityControlAutoStop -Config $Config -Purpose $Purpose -NowUtc $Now -WhatIf:$DryRun -Confirm:$false
            }
        }
        function Get-Deleted {
            @($script:rest | Where-Object Method -EQ 'delete' | ForEach-Object { ([uri]$_.Url).AbsolutePath.Split('/')[-1] })
        }
    }

    It 'stop-demo.ps1 removes the pending auto-stop and its link, and leaves the daily safety stop alone' {
        $script:autoStop = $script:now.AddMinutes(30)
        $result = Invoke-Clear -Purpose Stop
        $result.checkId | Should -Be 'STOP.CONTROL.AUTOSTOP'
        $result.status | Should -Be 'Pass'
        # The handoff of a Run all session's stop words it for the control's job once that job stopped the session
        # (Invoke-DemoStopHandoff, DbHubDemo.Lifecycle.Tests.ps1); here, and on every other path, stop-demo.ps1 stops it.
        $result.message | Should -Be 'The pending on-demand auto-stop was removed; stop-demo.ps1 stops the demo itself.'
        Get-Deleted | Should -Be @('ffffffff-0000-0000-0000-000000000007', 'dbhub-autostop')
    }

    It '<Purpose> removes a control session''s backup auto-stop and its link too, even after the auto-stop itself fired (ADR 0026)' -ForEach @(
        @{ Purpose = 'Stop' }
        @{ Purpose = 'Start' }
    ) {
        # The auto-stop fired and its job failed before it cleared both, so the backup would stop this session's VMs.
        $script:autoStop = $script:now.AddMinutes(-20)
        $script:backupStop = $script:now.AddMinutes(10)
        $result = @(Invoke-Clear -Purpose $Purpose)[0]
        @(Get-Deleted)[0..1] | Should -Be @('ffffffff-0000-0000-0000-000000000008', 'dbhub-autostop-backup')
        $result.message | Should -Match 'The session''s backup auto-stop dbhub-autostop-backup was removed too\.$'
        $result.evidence['backupRemoved'] | Should -BeTrue
    }

    It 'warns, with how to cancel it, when a session''s backup auto-stop can''t be removed, and removes nothing with -WhatIf' {
        $script:backupStop = $script:now.AddMinutes(40)
        $null = Invoke-Clear -Purpose Stop -DryRun
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
        $script:backupDeleteFails = $true
        $result = Invoke-Clear -Purpose Stop
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match 'No on-demand run is pending.*The session''s backup auto-stop dbhub-autostop-backup is still pending: it couldn''t be removed \(.*AuthorizationFailed'
        $result.remediation | Should -Match 'delete the schedule dbhub-autostop-backup in the Automation account aa-dbhub-control'
    }

    It '<Purpose> removes the run''s monitoring re-checks and their links to DbHub-Monitor with the auto-stop' -ForEach @(
        @{ Purpose = 'Stop' }
        @{ Purpose = 'Start' }
    ) {
        $script:autoStop = $script:now.AddMinutes(90)
        $script:monitorSchedules = @('dbhub-monitor-1', 'dbhub-monitor-2')
        $null = Invoke-Clear -Purpose $Purpose
        Get-Deleted | Should -Be @('ffffffff-0000-0000-0000-000000000007', 'ffffffff-0000-0000-0000-000000000101', 'ffffffff-0000-0000-0000-000000000102', 'dbhub-monitor-1', 'dbhub-monitor-2', 'dbhub-autostop')
    }

    It 'has nothing to do when no run is pending, and changes nothing with -WhatIf' {
        (Invoke-Clear -Purpose Stop).status | Should -Be 'Not selected'
        $script:autoStop = $script:now.AddMinutes(30)
        (Invoke-Clear -Purpose Stop -DryRun).status | Should -Be 'Not selected'
        (Invoke-Clear -Purpose Start -DryRun).status | Should -Be 'Not selected'
        $script:autoStop = $null
        $script:stopJobStates = @('Running')
        @(Invoke-Clear -Purpose Start -DryRun).Count | Should -Be 1
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -Times 0 -Exactly
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
    }

    It 'start-demo.ps1 cancels a pending auto-stop, with a Warning that says until when the VMs now run' {
        $script:autoStop = $script:now.AddMinutes(30)
        $result = Invoke-Clear -Purpose Start
        $result.checkId | Should -Be 'START.CONTROL.AUTOSTOP'
        $result.status | Should -Be 'Warning'
        $result.message | Should -BeExactly "An on-demand run's auto-stop was cancelled; the VMs now run until stop-demo.ps1 or the nightly auto-shutdown at 2026-10-27 23:00 UTC (19:00 Eastern Standard Time)."
        $result.remediation | Should -Match 'stop-demo\.ps1'
        Get-Deleted | Should -Be @('ffffffff-0000-0000-0000-000000000007', 'dbhub-autostop')
    }

    It 'start-demo.ps1 carries on when the auto-stop can''t be cancelled, with a Warning that gives its time and how to cancel it' {
        $script:autoStop = $script:now.AddMinutes(30)
        $script:autoStopDeleteFails = $true
        $result = Invoke-Clear -Purpose Start
        $result.checkId | Should -Be 'START.CONTROL.AUTOSTOP'
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match 'still pending and deallocates the VMs at 2026-10-27 15:30 UTC'
        $result.message | Should -Match 'AuthorizationFailed'
        $result.message | Should -Match 'The start carried on'
        $result.remediation | Should -Match 'delete the schedule dbhub-autostop in the Automation account aa-dbhub-control'
        $result.remediation | Should -Match 'start-demo\.ps1 again'
    }

    It 'start-demo.ps1 leaves alone an auto-stop whose time passed over an hour ago: it isn''t pending' {
        $script:autoStop = $script:now.AddHours(-2)
        $result = Invoke-Clear -Purpose Start
        $result.status | Should -Be 'Not selected'
        $result.message | Should -Match 'has passed'
        Get-Deleted | Should -BeNullOrEmpty
    }

    It 'start-demo.ps1 starts at once when no stop job is queued or running, even just after an auto-stop''s time' {
        $script:autoStop = $script:now.AddMinutes(-5)
        $results = @(Invoke-Clear -Purpose Start)
        $results.Count | Should -Be 1
        $results[0].checkId | Should -Be 'START.CONTROL.AUTOSTOP'
        $results[0].status | Should -Be 'Not selected'
        Get-Deleted | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -Times 0 -Exactly
        $jobReads = @($script:rest | Where-Object { ([uri]$_.Url).AbsolutePath -like '*/automationAccounts/aa-dbhub-control/jobs' })
        $jobReads.Count | Should -Be 1
        $jobReads[0].Query | Should -Match '\$filter=properties/runbook/name eq ''DbHub-Stop'''
        $jobReads[0].Url | Should -Not -Match '[%?]' -Because 'an encoded query string has %, which cmd.exe can''t pass to az.cmd'
    }

    It 'start-demo.ps1 waits for a queued or running stop job, polling every 30 seconds, then starts with an Info line' {
        $script:stopJobStates = @('New', 'Running', 'Completed')
        $results = @(Invoke-Clear -Purpose Start)
        @($results | ForEach-Object checkId) | Should -Be @('START.CONTROL.AUTOSTOP', 'START.CONTROL.STOPJOB')
        $results[0].status | Should -Be 'Not selected'
        $results[1].status | Should -Be 'Pass'
        $results[1].message | Should -Match 'DbHub-Stop \(bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb\) finished after about a minute, before anything started'
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -ParameterFilter { $Seconds -eq 30 } -Times 2 -Exactly
        $script:logs | Should -Contain 'Waited about a minute for the on-demand stop job DbHub-Stop (bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb) to finish; starting now.'
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
    }

    It 'start-demo.ps1 waits up to 10 minutes, then warns and carries on when the stop job still runs, and never stops it' {
        $script:stopJobStates = @('Running')
        $stopJob = @(Invoke-Clear -Purpose Start) | Where-Object checkId -EQ 'START.CONTROL.STOPJOB'
        $stopJob.status | Should -Be 'Warning'
        $stopJob.message | Should -Match 'was still Running after about 10 minutes: the start carried on, and that job may deallocate the VMs this start brings up'
        $stopJob.remediation | Should -Match 'start-demo\.ps1 never stops it'
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -ParameterFilter { $Seconds -eq 30 } -Times 20 -Exactly
        $script:jobReads | Should -Be 21
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
    }

    It 'start-demo.ps1 says a stop job Azure Automation hasn''t started yet is queued, and since when, rather than "still New" (item 9, 2026-12-09)' {
        $script:stopJobStates = @('New')
        $created = [datetime]::UtcNow.AddMinutes(-12)
        $script:stopJobCreated = $created.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $stopJob = @(Invoke-Clear -Purpose Start) | Where-Object checkId -EQ 'START.CONTROL.STOPJOB'
        $stopJob.status | Should -Be 'Warning'
        $stopJob.message | Should -Match ('^The on-demand stop job DbHub-Stop \(bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb\) hadn''t run after about 10 minutes: Azure Automation hasn''t started it yet: it''s been queued since {0} UTC, 1[12] minutes ago\. The start carried on, and that job may deallocate the VMs this start brings up once it runs\.$' -f $created.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture))
        $stopJob.message | Should -Not -Match 'still New'
    }

    It 'words a queued control job by how long it''s been queued, and leaves a started one to its status (Get-DemoQueuedJobText, item 9)' {
        InModuleScope DbHubDemo {
            $now = [datetime]::new(2026, 11, 23, 14, 4, 30, [System.DateTimeKind]::Utc)
            Get-DemoQueuedJobText -Status 'New' -CreatedUtc ([datetime]::new(2026, 11, 23, 13, 52, 0, [System.DateTimeKind]::Utc)) -NowUtc $now | Should -BeExactly 'Azure Automation hasn''t started it yet: it''s been queued since 13:52 UTC, 12 minutes ago'
            Get-DemoQueuedJobText -Status 'Activating' -CreatedUtc ([datetime]::new(2026, 11, 23, 14, 3, 0, [System.DateTimeKind]::Utc)) -NowUtc $now | Should -BeExactly 'Azure Automation hasn''t started it yet: it''s been queued since 14:03 UTC, 1 minute ago'
            Get-DemoQueuedJobText -Status 'New' -CreatedUtc $null -NowUtc $now | Should -BeExactly 'Azure Automation hasn''t started it yet (New)'
            foreach ($status in 'Running', 'Resuming', 'Stopping', '') {
                Get-DemoQueuedJobText -Status $status -CreatedUtc $now.AddMinutes(-30) -NowUtc $now | Should -BeExactly '' -Because $status
            }
        }
    }

    It 'start-demo.ps1 warns with the auto-stop''s due time when the stop jobs can''t be read' {
        $script:autoStop = $script:now.AddMinutes(-5)
        $script:jobsReadFailAt = 1
        $results = @(Invoke-Clear -Purpose Start)
        $results[0].status | Should -Be 'Not selected'
        $stopJob = $results | Where-Object checkId -EQ 'START.CONTROL.STOPJOB'
        $stopJob.status | Should -Be 'Warning'
        $stopJob.message | Should -Match 'auto-stop was due at 2026-10-27 14:55 UTC, so its DbHub-Stop job may be running now and deallocate the VMs this start brings up'
        $stopJob.message | Should -Match 'AuthorizationFailed'
        $stopJob.remediation | Should -Match 'run start-demo\.ps1 again'
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-Sleep -Times 0 -Exactly
    }

    It 'start-demo.ps1 warns and carries on when the stop jobs can''t be read while it waits' {
        $script:stopJobStates = @('Running')
        $script:jobsReadFailAt = 3
        $stopJob = @(Invoke-Clear -Purpose Start) | Where-Object checkId -EQ 'START.CONTROL.STOPJOB'
        $stopJob.status | Should -Be 'Warning'
        $stopJob.message | Should -Match '^A DbHub-Stop job may be running now'
        $stopJob.message | Should -Match 'had waited about a minute for job bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb, and carried on'
    }

    It 'start-demo.ps1 has no stop job to wait for when the control''s Automation account doesn''t exist' {
        $script:accountExists = $false
        $results = @(Invoke-Clear -Purpose Start)
        $results.Count | Should -Be 1
        $results[0].status | Should -Be 'Not selected'
    }

    It 'counts a job as queued or running exactly as the runbooks do' {
        $runbook = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'automation/runbooks/DbHubControl.Common.ps1') -Raw
        $runbook -match '\$script:DbHubActiveJobStatuses = @\((?<list>[^)]+)\)' | Should -BeTrue
        $fromRunbook = @([regex]::Matches($Matches['list'], "'([A-Za-z]+)'") | ForEach-Object { $_.Groups[1].Value })
        $fromModule = @(InModuleScope -ModuleName DbHubDemo { $script:ActivityControlActiveJobStatuses })
        $fromModule | Should -Be $fromRunbook
        $fromModule | Should -Contain 'New'
        $fromModule | Should -Contain 'Running'
    }

    It 'stop-demo.ps1 warns when it can''t remove the auto-stop, and says start-demo.ps1 replaces it at the next start' {
        $script:autoStop = $script:now.AddMinutes(30)
        $script:autoStopDeleteFails = $true
        $result = Invoke-Clear -Purpose Stop
        $result.checkId | Should -Be 'STOP.CONTROL.AUTOSTOP'
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match 'The pending on-demand auto-stop couldn''t be removed'
        $result.message | Should -Match 'start-demo\.ps1 replaces it when the next session starts'
        $result.remediation | Should -Match 'run stop-demo\.ps1 again'
    }

    It 'stop-demo.ps1 removes a start-demo.ps1 session''s auto-stop and its backup, and says whose it was (2026-11-19)' {
        $script:autoStop = $script:now.AddHours(3)
        $script:autoStopDescription = '[start-demo.ps1] Stops the demo 4 hours after this start: the start-demo.ps1 session started at 2026-10-27T14:00:00Z.'
        $script:backupStop = $script:now.AddHours(3.5)
        $result = Invoke-Clear -Purpose Stop
        $result.status | Should -Be 'Pass'
        $result.message | Should -Match '^The pending start-demo\.ps1 session''s auto-stop was removed; stop-demo\.ps1 stops the demo itself\. The session''s backup auto-stop dbhub-autostop-backup was removed too\.$'
        Get-Deleted | Should -Contain 'dbhub-autostop'
        Get-Deleted | Should -Contain 'dbhub-autostop-backup'
    }

    It 'is called by Stop-DemoEnvironment for a full stop with the control on, unless the handoff removed it already, and not for -ParkT2' {
        $text = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/Public/Stop-DemoEnvironment.ps1') -Raw
        # The handoff of a Run all session's stop removes it right before the control's job (review of f5972d2d), and its
        # result is reported instead.
        $text | Should -Match 'if \(-not \$ParkT2 -and \(Get-DemoActivityControlSetting -Config \$Config\)\.Enabled\) \{(\s+#[^\n]*\n)+\s+if \(\$null -ne \$handoff -and \$null -ne \(Get-DemoMemberValue -InputObject \$handoff -Name ''AutoStop''\)\) \{\s+\$results\.Add\(\$handoff\.AutoStop\)\s+\}\s+else \{\s+\$results\.Add\(\(Clear-DemoActivityControlAutoStop -Config \$Config -Confirm:\$false\)\)'
    }
}

Describe 'start-demo.ps1''s auto-stop (Register-DemoActivityControlAutoStop, 2026-11-19)' {
    BeforeEach {
        Reset-FakeAzure
        $script:logs = [System.Collections.Generic.List[string]]::new()
        Register-FakeAzure
        Initialize-GuardTestContext -ObjectId $script:callerId
        # 15:00 UTC is 11:00 on the VMs' clock (Eastern, daylight saving time); the nightly stop is at 19:00 there.
        $script:now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc)
        $name = Get-ControlName (New-ControlConfig)
        # A1: the session control's identity holds its role at the demo resource group, so DbHub-Stop can stop the demo.
        $role = '/subscriptions/{0}/providers/Microsoft.Authorization/roleDefinitions/{1}' -f $script:sub, $script:customRoleId
        $script:assignments.Add([pscustomobject]@{ name = '1'; scope = $name.DemoResourceGroupId; roleDefinitionId = $role; principalId = $script:identityPrincipal })
        function Invoke-Register([double] $Hours = 4, [int] $WarmUpMinutes = 0, [switch] $DryRun) {
            InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = (New-ControlConfig); Hours = $Hours; WarmUp = $WarmUpMinutes; Now = $script:now; DryRun = [bool]$DryRun } {
                Register-DemoActivityControlAutoStop -Config $Config -Hours $Hours -WarmUpMinutes $WarmUp -NowUtc $Now -ConfigPath './config/demo.config.json' -WhatIf:$DryRun -Confirm:$false
            }
        }
        function Get-Write([string] $Method, [string] $Pattern) {
            @($script:rest | Where-Object { $_.Method -eq $Method -and ([uri]$_.Url).AbsolutePath -match $Pattern })
        }
    }

    It 'schedules dbhub-autostop 4 hours after the start, linked to DbHub-Stop for the whole demo, with a backup 30 minutes later, and says when the demo stops' {
        $results = @(Invoke-Register)
        $results.Count | Should -Be 1
        $results[0].checkId | Should -Be 'START.CONTROL.AUTOSTOP'
        $results[0].status | Should -Be 'Pass'
        $results[0].message | Should -Match '^The demo stops by itself at 15:00 \(Eastern Standard Time\), 4 hours after this start: its auto-stop deallocates the VMs, stops T4'
        $results[0].message | Should -Match 'running \./scripts/start-demo\.ps1 again starts the hours over \(-Hours sets them\); Run all or the Insights app''s Start replaces it with its own plan\.$'
        $script:autoStop | Should -Be ([datetime]::new(2026, 10, 27, 19, 0, 0, [System.DateTimeKind]::Utc))
        $script:autoStopDescription.StartsWith('[start-demo.ps1] Stops the demo 4 hours after this start', [System.StringComparison]::Ordinal) | Should -BeTrue
        $schedule = (Get-Write 'put' '/schedules/dbhub-autostop$')[0].Body
        $schedule | Should -Match '"frequency":\s*"OneTime"'
        $schedule | Should -Match '"timeZone":\s*"UTC"'
        $schedule | Should -Match '"startTime":\s*"2026-10-27T19:00:00Z"'
        $links = @(Get-Write 'put' '/jobSchedules/[0-9a-f-]{36}$' | ForEach-Object { ($_.Body | ConvertFrom-Json -AsHashtable)['properties'] })
        @($links | ForEach-Object { $_['schedule']['name'] }) | Should -Be @('dbhub-autostop', 'dbhub-autostop-backup')
        @($links | ForEach-Object { $_['runbook']['name'] }) | Should -Be @('DbHub-Stop', 'DbHub-Stop')
        @($links | ForEach-Object { $_['parameters']['Scope'] }) | Should -Be @('All', 'All')
        $script:backupStop | Should -Be ([datetime]::new(2026, 10, 27, 19, 30, 0, [System.DateTimeKind]::Utc))
        $script:backupDescription.StartsWith('[start-demo.ps1] ', [System.StringComparison]::Ordinal) | Should -BeTrue
        @($script:rest | Where-Object Method -EQ 'delete') | Should -BeNullOrEmpty -Because 'no auto-stop was pending'
    }

    It 'counts <Span> from <From>, and says so when the nightly stop comes first' -ForEach @(
        @{ Hours = 2.5; WarmUp = 0; From = 'this start'; Span = '2.5 hours'; Utc = [datetime]::new(2026, 10, 27, 17, 30, 0, [System.DateTimeKind]::Utc); Clock = '13:30'; First = $false }
        @{ Hours = 0.5; WarmUp = 0; From = 'this start'; Span = '30 minutes'; Utc = [datetime]::new(2026, 10, 27, 15, 30, 0, [System.DateTimeKind]::Utc); Clock = '11:30'; First = $false }
        @{ Hours = 4; WarmUp = 30; From = 'the warm-up'; Span = '4 hours'; Utc = [datetime]::new(2026, 10, 27, 19, 30, 0, [System.DateTimeKind]::Utc); Clock = '15:30'; First = $false }
        @{ Hours = 10; WarmUp = 0; From = 'this start'; Span = '10 hours'; Utc = [datetime]::new(2026, 10, 28, 1, 0, 0, [System.DateTimeKind]::Utc); Clock = '21:00'; First = $true }
    ) {
        $result = @(Invoke-Register -Hours $Hours -WarmUpMinutes $WarmUp)[0]
        $result.status | Should -Be 'Pass'
        $script:autoStop | Should -Be $Utc
        $result.message | Should -Match ('^The demo stops by itself at {0} \(Eastern Standard Time\), {1} after {2}: ' -f $Clock, [regex]::Escape($Span), $From)
        if ($First) {
            $result.message | Should -Match 'The nightly stop at 19:00 \(Eastern Standard Time\) comes first and stops the demo then: start-demo\.ps1 sets no busy marker'
        }
        else {
            $result.message | Should -Not -Match 'comes first'
        }
    }

    It 'replaces <Whose> pending auto-stop, with its backup and its monitoring re-checks: the newer session''s plan wins' -ForEach @(
        @{ Whose = 'a Run all session''s'; Description = 'Stops the demo at the end of the run.'; Text = 'the auto-stop of a session from the control notebook' }
        @{ Whose = 'an earlier start-demo.ps1 session''s'; Description = '[start-demo.ps1] Stops the demo 4 hours after this start.'; Text = 'an earlier start-demo.ps1 session''s auto-stop' }
    ) {
        $script:autoStop = $script:now.AddMinutes(90)
        $script:autoStopDescription = $Description
        $script:backupStop = $script:now.AddMinutes(120)
        $script:monitorSchedules = @('dbhub-monitor-1')
        $result = @(Invoke-Register)[0]
        $result.status | Should -Be 'Pass'
        $result.message | Should -Match ('It replaces {0}, which was due 12:30 \(Eastern Standard Time\): the newer session''s plan wins\.' -f [regex]::Escape($Text))
        $deleted = @($script:rest | Where-Object Method -EQ 'delete' | ForEach-Object { ([uri]$_.Url).AbsolutePath.Split('/')[-1] })
        $deleted | Should -Contain 'dbhub-autostop-backup'
        $deleted | Should -Contain 'dbhub-monitor-1'
        $deleted | Should -Contain 'dbhub-autostop'
        $deleted | Should -Contain 'ffffffff-0000-0000-0000-000000000007'
        $lastDelete = [array]::FindLastIndex($script:rest.ToArray(), [Predicate[object]] { param($call) $call.Method -eq 'delete' })
        $firstPut = [array]::FindIndex($script:rest.ToArray(), [Predicate[object]] { param($call) $call.Method -eq 'put' })
        $lastDelete | Should -BeLessThan $firstPut -Because 'the earlier auto-stop goes before the new one is written'
        $script:autoStop | Should -Be ([datetime]::new(2026, 10, 27, 19, 0, 0, [System.DateTimeKind]::Utc))
    }

    It 'without the session control''s role, schedules nothing, removes an earlier session''s pending auto-stop, and warns that the nightly stop is the limit, with the grant' {
        # A Contributor's environment before an Owner's grant: A1 is missing, so DbHub-Stop couldn't stop anything.
        $script:assignments.Clear()
        $script:autoStop = $script:now.AddMinutes(90)
        $results = @(Invoke-Register)
        $results.Count | Should -Be 1
        $results[0].status | Should -Be 'Warning'
        $results[0].message | Should -Match '^The demo doesn''t stop by itself after this session: the session control''s identity .+ doesn''t hold its role .+ yet'
        $results[0].message | Should -Match 'It runs until \./scripts/stop-demo\.ps1 or the nightly stop at 19:00 \(Eastern Standard Time\)\.'
        $results[0].message | Should -Match 'An earlier session''s auto-stop \(due 12:30 \(Eastern Standard Time\)\) was removed, so it doesn''t cut this session off\.$'
        $results[0].remediation | Should -Match ([regex]::Escape('An Owner of the subscription runs, once: ./scripts/grant-safety-stop.ps1 -ConfigPath ./config/demo.config.json'))
        @(Get-Write 'put' '/(schedules|jobSchedules)/') | Should -BeNullOrEmpty
        @(Get-Write 'delete' '/schedules/dbhub-autostop$').Count | Should -Be 1
    }

    It 'schedules it anyway when whether the role is held can''t be read, with a Warning that the nightly stop is the limit if it''s missing' {
        $script:roleReadFails = $true
        $result = @(Invoke-Register)[0]
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match '^The demo stops by itself at 15:00 \(Eastern Standard Time\)'
        $result.message | Should -Match 'Note: the session control''s role couldn''t be read .*; if the role is missing, the auto-stop''s job fails, and the nightly stop at 19:00 \(Eastern Standard Time\) stops the demo\.$'
        $result.remediation | Should -Match 'grant-safety-stop\.ps1'
        $script:autoStop | Should -Be ([datetime]::new(2026, 10, 27, 19, 0, 0, [System.DateTimeKind]::Utc))
    }

    It 'warns, links nothing, and lets the start carry on when the schedule can''t be written' {
        $script:autoStopPutFails = $true
        $result = @(Invoke-Register)[0]
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match '^The demo doesn''t stop by itself after this session: its schedule couldn''t be written \(.*AuthorizationFailed'
        $result.message | Should -Match 'the nightly stop at 19:00'
        @(Get-Write 'put' '/jobSchedules/') | Should -BeNullOrEmpty
    }

    It 'waits for a stop job in flight before it schedules anything, and returns both results' {
        $script:stopJobStates = @('Running', 'Completed')
        $results = @(Invoke-Register)
        @($results | ForEach-Object checkId) | Should -Be @('START.CONTROL.AUTOSTOP', 'START.CONTROL.STOPJOB')
        $results[0].status | Should -Be 'Pass'
        $results[1].status | Should -Be 'Pass'
    }

    It 'does what it did before, with deploy.ps1 as the fix, while the published DbHub-Control <Case> (an update of the scripts before deploy.ps1)' -ForEach @(
        @{ Case = 'is from before 2026-11-19'; Old = $true; Missing = $false; Match = 'the session control''s runbook DbHub-Control is from before 2026-11-19, so a Run all would be refused until the auto-stop''s time' }
        @{ Case = 'isn''t published'; Old = $false; Missing = $true; Match = 'the session control''s runbook DbHub-Control isn''t published' }
    ) {
        # An older DbHub-Control counts any pending auto-stop as an active run, so Run all would be refused until its time.
        $script:controlRunbookOld = $Old
        $script:controlRunbookMissing = $Missing
        $script:autoStop = $script:now.AddMinutes(90)
        $script:stopJobStates = @('Running', 'Completed')
        $results = @(Invoke-Register)
        @($results | ForEach-Object checkId) | Should -Be @('START.CONTROL.AUTOSTOP', 'START.CONTROL.STOPJOB') -Because 'a stop job in flight is still waited for, as before'
        $results[0].status | Should -Be 'Warning'
        $results[0].message | Should -Match ('^The demo doesn''t stop by itself after this session: {0}\. It runs until \./scripts/stop-demo\.ps1 or the nightly stop at 19:00 \(Eastern Standard Time\)\.' -f $Match)
        $results[0].message | Should -Match 'An earlier session''s auto-stop \(due 12:30 \(Eastern Standard Time\)\) was removed, so it doesn''t cut this session off\.$'
        $results[0].remediation | Should -Match '^Run \./scripts/deploy\.ps1: it publishes the current runbooks\.'
        @(Get-Write 'put' '/(schedules|jobSchedules)/') | Should -BeNullOrEmpty
        @(Get-Write 'delete' '/schedules/dbhub-autostop$').Count | Should -Be 1
    }

    It 'removes a pending backup auto-stop too when the first one''s time has passed, as before 2026-11-19, while <Case> (the review''s finding 7)' -ForEach @(
        @{ Case = 'the role is missing'; NoRole = $true; Old = $false }
        @{ Case = 'the published DbHub-Control is from before 2026-11-19'; NoRole = $false; Old = $true }
    ) {
        # A Run all whose auto-stop job failed 10 minutes ago: its backup comes in 20 minutes, and would cut this session off.
        if ($NoRole) {
            $script:assignments.Clear()
        }
        $script:controlRunbookOld = $Old
        $script:autoStop = $script:now.AddMinutes(-10)
        $script:backupStop = $script:now.AddMinutes(20)
        $result = @(Invoke-Register)[0]
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match 'An earlier session''s backup auto-stop \(dbhub-autostop-backup\) was removed, so it doesn''t cut this session off\.$'
        @(Get-Write 'delete' '/schedules/dbhub-autostop-backup$').Count | Should -Be 1
        @(Get-Write 'delete' '/schedules/dbhub-autostop$').Count | Should -Be 0 -Because 'an auto-stop whose time has passed isn''t pending'
        @(Get-Write 'put' '/(schedules|jobSchedules)/') | Should -BeNullOrEmpty
    }

    It 'knows a current DbHub-Control by the variable that holds the marker in the runbooks'' code' {
        $runbook = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'automation/runbooks/DbHubControl.Common.ps1') -Raw
        $token = InModuleScope -ModuleName DbHubDemo { $script:ActivityControlStartDemoRunbookToken }
        $runbook.Contains(('{0} = ' -f $token)) | Should -BeTrue
        (InModuleScope -ModuleName DbHubDemo -Parameters @{ Name = $name } { Test-DemoActivityControlStartDemoRunbook -Name $Name }).Current | Should -BeTrue
        $script:controlRunbookOld = $true
        (InModuleScope -ModuleName DbHubDemo -Parameters @{ Name = $name } { Test-DemoActivityControlStartDemoRunbook -Name $Name }).Current | Should -BeFalse
    }

    It 'changes nothing with -WhatIf' {
        $script:autoStop = $script:now.AddMinutes(90)
        $results = @(Invoke-Register -DryRun)
        $results.Count | Should -Be 1
        $results[0].status | Should -Be 'Not selected'
        $results[0].message | Should -Be 'What if: the demo''s auto-stop would be scheduled 4 hours after this start (dbhub-autostop).'
        @($script:rest | Where-Object Method -NE 'get') | Should -BeNullOrEmpty
    }

    It 'marks its schedule the way the runbooks read it, so a later Run all replaces it' {
        $runbook = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'automation/runbooks/DbHubControl.Common.ps1') -Raw
        $found = $runbook -match '\$script:DbHubStartDemoMarker = ''(?<marker>[^'']+)'''
        $marker = $Matches['marker']
        $found | Should -BeTrue
        (InModuleScope -ModuleName DbHubDemo { $script:ActivityControlStartDemoMarker }) | Should -BeExactly $marker
    }

    It 'is what Start-DemoEnvironment calls before the VMs start, with -AutoStopHours, and start-demo.ps1 passes -Hours' {
        $start = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/Public/Start-DemoEnvironment.ps1') -Raw
        $start | Should -Match 'Register-DemoActivityControlAutoStop -Config \$Config -Hours \$AutoStopHours'
        $script = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'scripts/start-demo.ps1') -Raw
        $script | Should -Match '-AutoStopHours \$Hours'
    }
}

Describe 'The daily T4 safety stop''s time' {
    It '<Case>' -ForEach @(
        @{ Case = 'defaults to 15 minutes after the auto-shutdown'; Configured = ''; Shutdown = '1900'; Now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc); Local = '19:15'; Start = '2026-10-27T19:15:00-04:00' }
        @{ Case = 'takes control.t4SafetyStopTime'; Configured = '06:30'; Shutdown = '1900'; Now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc); Local = '06:30'; Start = '2026-10-28T06:30:00-04:00' }
        @{ Case = 'wraps past midnight'; Configured = ''; Shutdown = '2350'; Now = [datetime]::new(2026, 10, 27, 15, 0, 0, [System.DateTimeKind]::Utc); Local = '00:05'; Start = '2026-10-28T00:05:00-04:00' }
        @{ Case = 'starts tomorrow when today''s time is less than 10 minutes away'; Configured = ''; Shutdown = '1900'; Now = [datetime]::new(2026, 10, 27, 23, 10, 0, [System.DateTimeKind]::Utc); Local = '19:15'; Start = '2026-10-28T19:15:00-04:00' }
        @{ Case = 'follows the zone''s offset after daylight saving time ends'; Configured = ''; Shutdown = '1900'; Now = [datetime]::new(2026, 11, 2, 15, 0, 0, [System.DateTimeKind]::Utc); Local = '19:15'; Start = '2026-11-02T19:15:00-05:00' }
    ) {
        $config = New-ControlConfig
        $config['autoShutdownTime'] = $Shutdown
        $config['control']['t4SafetyStopTime'] = $Configured
        $when = InModuleScope -ModuleName DbHubDemo -Parameters @{ Config = $config; Now = $Now } { Get-DemoActivityControlSafetyStopTime -Config $Config -NowUtc $Now }
        $when.LocalTime | Should -Be $Local
        $when.StartTime | Should -Be $Start
        $when.TimeZone | Should -Be 'Eastern Standard Time'
    }
}
