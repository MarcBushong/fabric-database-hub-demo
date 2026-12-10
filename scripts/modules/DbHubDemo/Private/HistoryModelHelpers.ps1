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
}
