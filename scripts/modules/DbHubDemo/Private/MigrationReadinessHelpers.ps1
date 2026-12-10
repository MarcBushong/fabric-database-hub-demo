# T2's migration readiness at every history save (item 10 of Feature Enhancements 2, 2026-12-09; ADR 0030's amendment of
# 2026-12-09): deploy.ps1's history snapshot and stop-demo.ps1 -SaveHistory read it with the person's own sign-in and pass
# it to NB_DatabaseHub_LiveActivity as MIGRATION_READINESS, the document the session control's runbook writes at a
# session's stop (Read-DbHubT2Migration), so the history keeps one reading per save in migration_readiness.

$script:MigrationReadinessTargets = @('azureSqlManagedInstance', 'azureSqlVirtualMachine', 'azureSqlDatabase')

function ConvertTo-DemoMigrationReading {
    <#
    .SYNOPSIS
    One reading of T2's migration readiness as NB_DatabaseHub_LiveActivity's MIGRATION_READINESS document, version 1, the
    same document the runbook's Read-DbHubT2Migration writes: source, sessionId, status (Read, NoAssessment, NotFound, or
    Failed), readAtUtc, and with Read or NoAssessment resource, enabled, assessedAtUtc, and targets ({type: {readiness,
    tier, vcores}}). Words and numbers only, each checked against a pattern, as ConvertTo-DemoT2MigrationVerdict checks
    them. Internal and pure.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()]
        [object] $Instance,

        [Parameter(Mandatory)]
        [ValidateSet('deploy', 'stop')]
        [string] $Source,

        [Parameter(Mandatory)]
        [datetime] $ReadAt,

        [switch] $Failed
    )

    $answer = [ordered]@{ version = 1; source = $Source; sessionId = ''; status = 'Failed'; readAtUtc = $ReadAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) }
    if ($Failed) {
        return $answer
    }
    $name = [string](Get-DemoMemberValue -InputObject $Instance -Name 'name')
    if ($name -notmatch '^[A-Za-z0-9._-]{1,128}$') {
        $answer['status'] = 'NotFound'
        return $answer
    }
    $assessment = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $Instance -Name 'properties') -Name 'migration') -Name 'assessment'
    $results = Get-DemoMemberValue -InputObject $assessment -Name 'skuRecommendationResults'
    $targets = [ordered]@{}
    foreach ($key in $script:MigrationReadinessTargets) {
        $result = Get-DemoMemberValue -InputObject $results -Name $key
        $readiness = [string](Get-DemoMemberValue -InputObject $result -Name 'recommendationStatus')
        if ($readiness -cnotmatch '^[A-Za-z][A-Za-z ]{0,31}$') {
            continue
        }
        $entry = [ordered]@{ readiness = $readiness }
        $sku = Get-DemoMemberValue -InputObject $result -Name 'targetSku'
        $tier = ([string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $sku -Name 'category') -Name 'sqlServiceTier')) -creplace '([a-z])([A-Z])', '$1 $2'
        if ($tier -cmatch '^[A-Za-z][A-Za-z ]{0,47}$') {
            $entry['tier'] = $tier
        }
        $size = [string](Get-DemoMemberValue -InputObject $sku -Name 'computeSize')
        if ($size -match '^[1-9][0-9]{0,3}$') {
            $entry['vcores'] = [int]$size
        }
        $targets[$key] = $entry
    }
    $enabled = Get-DemoMemberValue -InputObject $assessment -Name 'enabled'
    $uploaded = ConvertTo-DemoUtcDate -Value (Get-DemoMemberValue -InputObject $assessment -Name 'assessmentUploadTime')
    $answer['status'] = if ($targets.Count -gt 0) { 'Read' } else { 'NoAssessment' }
    $answer['resource'] = $name
    $answer['enabled'] = ($enabled -eq $true -or [string]$enabled -eq 'true')
    $answer['assessedAtUtc'] = if ($uploaded -is [datetime]) { $uploaded.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $answer['targets'] = $targets
    return $answer
}

function Get-DemoMigrationReading {
    <#
    .SYNOPSIS
    T2's migration readiness now, as ConvertTo-DemoMigrationReading's document: one read-only list of the demo resource
    group's Microsoft.AzureArcData/sqlServerInstances through Invoke-DemoAz, pinned to the configured subscription, as
    Get-DemoT2Migration reads it for the Insights app; the instance hosted on T2's Arc machine, the default instance
    (MSSQLSERVER) first. A read that fails is status Failed, and its reason goes to the log only, redacted. Never throws.
    Internal.
    https://learn.microsoft.com/rest/api/arcdata/sql-server-instances/list-by-resource-group
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('deploy', 'stop')]
        [string] $Source
    )

    try {
        $target = Get-DemoArcTarget -Config $Config
        # Both return their array as one object (return , $array), as Get-DemoT2Migration reads them: no @() around them.
        $instances = Get-DemoArmCollection -SubscriptionId $target.SubscriptionId -Url $target.SqlInstancesUrl
        $hosted = Select-DemoArcSqlInstance -Instance $instances -MachineId $target.MachineId
    }
    catch {
        # Not a Warning: the history keeps its last reading, and the Insights app the readiness saved at the last deploy.
        Write-DemoLog -Message ('T2''s migration readiness wasn''t read for the history, which keeps its last reading: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        return (ConvertTo-DemoMigrationReading -Instance $null -Source $Source -ReadAt ([datetime]::UtcNow) -Failed)
    }
    $first = @($hosted | Sort-Object -Property @{ Expression = { [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $_ -Name 'properties') -Name 'instanceName') -ne 'MSSQLSERVER' } }) | Select-Object -First 1
    return (ConvertTo-DemoMigrationReading -Instance $first -Source $Source -ReadAt ([datetime]::UtcNow))
}

function Add-DemoMigrationReadinessParameter {
    <#
    .SYNOPSIS
    Adds T2's migration readiness to a history run's parameters as MIGRATION_READINESS (item 10, 2026-12-09), when it was
    read (Read or NoAssessment) and the workspace's copy of NB_DatabaseHub_LiveActivity declares the parameter
    (Test-DemoFabricNotebookParameter; one whose definition can't be read gets it, as for COSMOS_METRICS). Returns Sent,
    Status (the reading's), and Note: why it wasn't sent, for the run's evidence. A reading that didn't work, or a copy of
    the notebook from before it, changes nothing else: the history keeps its last reading. Never throws. Internal.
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
        [string] $Source
    )

    try {
        $reading = Get-DemoMigrationReading -Config $Config -Source $Source
        $status = [string]$reading['status']
        if ($status -notin 'Read', 'NoAssessment') {
            return [pscustomobject]@{ Sent = $false; Status = $status; Note = $(if ($status -eq 'NotFound') { 'T2 has no SQL Server instance enabled by Azure Arc yet' } else { 'it couldn''t be read' }) }
        }
        $knows = Test-DemoFabricNotebookParameter -WorkspaceId $WorkspaceId -Name 'NB_DatabaseHub_LiveActivity' -Parameter 'MIGRATION_READINESS' -Token $Token
        if ([bool]$knows.Known -and -not [bool]$knows.Has) {
            return [pscustomobject]@{ Sent = $false; Status = $status; Note = 'the workspace''s NB_DatabaseHub_LiveActivity is from before T2''s readiness in the history (2026-12-09), so it would ignore it' }
        }
        $Parameter['MIGRATION_READINESS'] = ConvertTo-Json -InputObject $reading -Depth 6 -Compress
        return [pscustomobject]@{ Sent = $true; Status = $status; Note = '' }
    }
    catch {
        # A stop of the run goes through; anything else leaves the history's last reading as it is.
        if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) {
            throw
        }
        return [pscustomobject]@{ Sent = $false; Status = 'Failed'; Note = ('it couldn''t be read ({0})' -f (Protect-DemoText -Text $_.Exception.Message)) }
    }
}
