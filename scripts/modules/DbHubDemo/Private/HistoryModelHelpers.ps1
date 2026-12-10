# The history's tables added since the Incident RCA (ADR 0030's amendment of 2026-12-09, Feature Enhancements 2), which the
# history model reads once the lakehouse has them, as it does the RCA tables (Get-DemoRcaModelTablePlan): Direct Lake can't
# frame a table that doesn't exist, and NB_DatabaseHub_LiveActivity creates each on its next history save.

function Get-DemoHistoryExtraTable {
    <#
    .SYNOPSIS
    The history's tables added since 2026-12-09, beside the five history tables and the RCA's: Name (the lakehouse's),
    Model (the history model's), and What (what it holds, for the plan's messages). Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    [pscustomobject]@{ Name = 'migration_readiness'; Model = 'Migration Readiness'; What = 'T2''s migration readiness at each read, so the Insights app shows it as of the last deploy until then' }
    # The demo's Azure costs (W2-e, 2026-12-09): each read's window and outcome, its rows, and each deploy's estimate.
    [pscustomobject]@{ Name = 'cost_reads'; Model = 'Cost Reads'; What = 'each read of the demo''s Azure costs, so the Insights app has no costs until then' }
    [pscustomobject]@{ Name = 'azure_costs'; Model = 'Azure Costs'; What = 'the demo''s Azure costs as Cost Management reports them, so the Insights app has no costs until then' }
    [pscustomobject]@{ Name = 'cost_estimates'; Model = 'Cost Estimates'; What = 'each deploy''s estimate at list price, so the Insights app has no estimate until then' }
}
