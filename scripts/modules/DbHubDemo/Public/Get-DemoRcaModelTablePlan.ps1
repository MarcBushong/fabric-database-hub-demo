function Get-DemoRcaModelTablePlan {
    <#
    .SYNOPSIS
    Which of the Incident RCA's tables the history model reads in this deployment (ADR 0031), and of the history's tables
    added since 2026-12-09 (Get-DemoHistoryExtraTable: migration_readiness, and the Azure costs' cost_reads, azure_costs, and cost_estimates): those the lakehouse has. Returns Excluded (the
    model's names of the tables it leaves out), Result (FABRIC.SEMANTICMODEL.RCA), History (FABRIC.SEMANTICMODEL.HISTORY,
    the same for the history's added tables), Missing (the lakehouse's names of the tables it doesn't have), and Listed
    (whether the lakehouse's tables were listed).

    .DESCRIPTION
    Direct Lake can't frame a table that doesn't exist, and an environment that updates to this release has the RCA tables
    only once this release's NB_DatabaseHub_LiveActivity has run (configure-fabric.ps1 runs it once when it updated the
    notebook and the lakehouse lacked a table the model reads; deploy.ps1's history snapshot runs it at the end). Until
    then configure-powerbi.ps1 leaves the missing ones out (Get-DemoFabricSemanticModelDefinition -ExcludeTable), and the
    rest of the model works as before. The RCA tables are the evidence document's eight and, since 2026-11-23, the
    sidecar's six (Get-DemoRcaHistoryTable; rca/README.md, The sidecar), so an environment from the release before gets
    the sidecar's the same way:
    - Pass: the lakehouse has all of them.
    - Warning: some are missing, with the fix; or the lakehouse's tables couldn't be listed, and all of them are left out,
      so the refresh can't fail on one that isn't there.
    The RCA tables relate only to Target and Date, and the report reads none of them, so leaving them out changes nothing
    else; nor do the history's added tables (FABRIC.SEMANTICMODEL.HISTORY: Pass, or a Warning with the same fix), which the
    Insights app reads when they're there. Read-only: OneLake's Path - List (Get-DemoLakehouseTable) with a Storage token, from -Token, or from the Azure
    CLI for -Config's subscription after the subscription guard (Get-DemoStorageToken). The caller's workspace role reads
    it; nothing requests or assigns a role.
    - Direct Lake: https://learn.microsoft.com/fabric/fundamentals/direct-lake-overview
    - OneLake APIs: https://learn.microsoft.com/fabric/onelake/onelake-access-api

    .PARAMETER Config
    The demo configuration, for the Storage token's subscription. Without it and -Token, the plan leaves all of them out.

    .PARAMETER WorkspaceId
    The workspace that holds the lakehouse.

    .PARAMETER LakehouseId
    The lakehouse the model reads.

    .PARAMETER Token
    A Storage-audience token to use instead of the Azure CLI's.

    .EXAMPLE
    Get-DemoRcaModelTablePlan -Config $config -WorkspaceId $config.fabric.workspaceId -LakehouseId $config.fabric.lakehouseId
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $LakehouseId,

        [AllowNull()]
        [securestring] $Token
    )

    $tables = @(Get-DemoRcaHistoryTable)
    $extras = @(Get-DemoHistoryExtraTable)
    $docUrl = 'https://learn.microsoft.com/fabric/fundamentals/direct-lake-overview'
    $fix = 'Run ./scripts/configure-fabric.ps1 -SkipHubChecks -Notebook NB_DatabaseHub_LiveActivity -RunLiveActivity, which updates that notebook alone and runs it (it creates the tables), then ./scripts/configure-powerbi.ps1; ./scripts/deploy.ps1 does both, unless someone edited that notebook in Fabric while fabric.importNotebooks is false (follow-ups decision 2a).'
    $why = ''
    $names = @()
    try {
        if ($null -eq $Token) {
            if ($null -eq $Config -or -not [string]$Config['subscriptionId']) {
                throw 'without the configuration, no OneLake (Storage) token was requested'
            }
            $Token = Get-DemoStorageToken -SubscriptionId ([string]$Config['subscriptionId'])
        }
        $listing = Get-DemoLakehouseTable -WorkspaceId $WorkspaceId -LakehouseId $LakehouseId -Token $Token
        $why = [string]$listing.Error
        $names = @($listing.Names)
    }
    catch {
        $why = Get-DemoExceptionText -Exception $_.Exception
    }
    # The history's tables added since 2026-12-09, by the same listing: FABRIC.SEMANTICMODEL.HISTORY.
    $extraNames = (@($extras | ForEach-Object Name) -join ', ')
    if ($why) {
        $result = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.RCA' -Area 'fabric' -Target 'fabric' -Status 'Warning' `
            -Message ('The lakehouse''s tables couldn''t be listed ({0}), so the history model leaves the Incident RCA''s {1} tables out, in case they aren''t there yet: Direct Lake can''t read a missing table. The rest of the model is deployed as before.' -f (Protect-DemoText -Text $why).TrimEnd('.', ' '), $tables.Count) `
            -Evidence ([ordered]@{ excluded = @($tables | ForEach-Object Name); listed = $false }) -Remediation 'Run ./scripts/configure-powerbi.ps1 again once OneLake answers.' -DocUrl $docUrl
        $history = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.HISTORY' -Area 'fabric' -Target 'fabric' -Status 'Warning' `
            -Message ('The lakehouse''s tables couldn''t be listed, so the history model leaves out {0} too, in case {1} there yet (FABRIC.SEMANTICMODEL.RCA says why).' -f $extraNames, $(if ($extras.Count -eq 1) { 'it isn''t' } else { 'they aren''t' })) `
            -Evidence ([ordered]@{ excluded = @($extras | ForEach-Object Name); listed = $false }) -Remediation 'Run ./scripts/configure-powerbi.ps1 again once OneLake answers.' -DocUrl $docUrl
        return [pscustomobject]@{ Excluded = @(@($tables | ForEach-Object Model) + @($extras | ForEach-Object Model)); Result = $result; History = $history; Missing = @(@($tables | ForEach-Object Name) + @($extras | ForEach-Object Name)); Listed = $false }
    }
    $missingExtras = @($extras | Where-Object { $_.Name -notin $names })
    if ($missingExtras.Count -eq 0) {
        $history = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.HISTORY' -Area 'fabric' -Target 'fabric' -Status 'Pass' `
            -Message ('The lakehouse has the history''s tables added since 2026-12-09 ({0}), so the history model reads them.' -f $extraNames) -Evidence ([ordered]@{ excluded = @(); listed = $true }) -DocUrl $docUrl
    }
    else {
        $history = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.HISTORY' -Area 'fabric' -Target 'fabric' -Status 'Warning' `
            -Message ('The lakehouse doesn''t have {0} yet, so the history model leaves {1} out until it does: Direct Lake can''t read a missing table. It holds {2}. This release''s NB_DatabaseHub_LiveActivity creates {3} on its next history save; the rest of the model is deployed as before.' -f (@($missingExtras | ForEach-Object Name) -join ', '), (@($missingExtras | ForEach-Object Model) -join ', '), (@($missingExtras | ForEach-Object What) -join '; and '), $(if ($missingExtras.Count -eq 1) { 'it' } else { 'them' })) `
            -Evidence ([ordered]@{ excluded = @($missingExtras | ForEach-Object Name); listed = $true }) -Remediation $fix -DocUrl $docUrl
    }
    $missing = @($tables | Where-Object { $_.Name -notin $names })
    $absent = @(@($missing | ForEach-Object Name) + @($missingExtras | ForEach-Object Name))
    $left = @(@($missing | ForEach-Object Model) + @($missingExtras | ForEach-Object Model))
    if ($missing.Count -eq 0) {
        $result = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.RCA' -Area 'fabric' -Target 'fabric' -Status 'Pass' `
            -Message ('The lakehouse has the Incident RCA''s {0} tables (ADR 0031), so the history model reads them.' -f $tables.Count) -Evidence ([ordered]@{ excluded = @(); listed = $true }) -DocUrl $docUrl
        return [pscustomobject]@{ Excluded = $left; Result = $result; History = $history; Missing = $absent; Listed = $true }
    }
    $result = New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.RCA' -Area 'fabric' -Target 'fabric' -Status 'Warning' `
        -Message ('The lakehouse doesn''t have {0} of the Incident RCA''s {1} tables yet ({2}), so the history model leaves them out until it does: Direct Lake can''t read a missing table, and the Insights app says no RCA capture is recorded. This release''s NB_DatabaseHub_LiveActivity creates them on its next run. The rest of the model is deployed as before.' -f $missing.Count, $tables.Count, (@($missing | ForEach-Object Name) -join ', ')) `
        -Evidence ([ordered]@{ excluded = @($missing | ForEach-Object Name); listed = $true }) -Remediation $fix -DocUrl $docUrl
    return [pscustomobject]@{ Excluded = $left; Result = $result; History = $history; Missing = $absent; Listed = $true }
}
