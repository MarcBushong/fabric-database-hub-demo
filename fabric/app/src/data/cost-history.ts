// The demo's own Azure cost (W2-e; ADR 0030's amendment of 2026-12-09, section 3): Cost Management's actual cost, read at
// each deploy, each stop-demo.ps1 -SaveHistory, and each session's stop once an Owner granted the session control its
// read. Cost Reads says which days each read covered, and how it went, so a view tells a day that wasn't read from a day
// with no cost; Azure Costs holds the latest read of each resource group's day; Cost Estimates, the repository's own
// estimates at list price. No subscription or tenant ID is in any of them. A history from before them has no such table:
// the views say so, never a zero.

import { daxDate, type DateWindow } from "@/lib/dax";
import type { QuerySpec } from "./queries";

/** The cost queries' window: the period, from the first of its last month, so the month to date is whole. */
export function costWindow(window: DateWindow | null): DateWindow | null {
    if (!window) return null;
    const monthStart = new Date(Date.UTC(window.to.getUTCFullYear(), window.to.getUTCMonth(), 1));
    return { from: monthStart < window.from ? monthStart : window.from, to: window.to };
}

const dayParams = (window: DateWindow | null) => ({ from: window ? window.from.toISOString().slice(0, 10) : null, to: window ? window.to.toISOString().slice(0, 10) : null });

const usageDays = (window: DateWindow | null) =>
    window ? `,\n    FILTER ( ALL ( 'Azure Costs'[Usage Date] ), 'Azure Costs'[Usage Date] >= ${daxDate(window.from)} && 'Azure Costs'[Usage Date] <= ${daxDate(window.to)} )` : "";

const NOT_YET = "Until a deploy, stop-demo.ps1 -SaveHistory, or a session's stop reads the demo's costs into the history.";

/** How many reads the history has, and the newest: whether there's been a read at all, when none covers the period. */
export function costReadsSummaryQuery(): QuerySpec {
    return {
        id: "cost-reads-summary",
        title: "Reads of the demo's costs",
        rowLimit: 1,
        mayBeEmpty: NOT_YET,
        dax: `EVALUATE
ROW ( "Reads", COUNTROWS ( 'Cost Reads' ), "Newest", MAX ( 'Cost Reads'[Read At UTC] ) )`,
        columns: [
            { key: "Reads", label: "Reads", kind: "int" },
            { key: "Newest", label: "Newest read (UTC)", kind: "datetime" },
        ],
    };
}

/** Each read and resource group whose window reaches the cost window: its days, its outcome, and its rows. */
export function costReadsQuery(window: DateWindow | null): QuerySpec {
    const w = costWindow(window);
    const table = w ? `FILTER ( 'Cost Reads', 'Cost Reads'[Read To Date] >= ${daxDate(w.from)} && 'Cost Reads'[Read From Date] <= ${daxDate(w.to)} )` : "'Cost Reads'";
    return {
        id: "cost-reads",
        title: "Cost Management's reads: each read's days and outcome",
        rowLimit: 5000,
        params: dayParams(w),
        mayBeEmpty: NOT_YET,
        dax: `EVALUATE
SELECTCOLUMNS (
    ${table},
    "ReadId", 'Cost Reads'[Read ID],
    "Source", 'Cost Reads'[Source],
    "ReadAt", 'Cost Reads'[Read At UTC],
    "ResourceGroup", 'Cost Reads'[Resource Group],
    "FromDate", 'Cost Reads'[Read From Date],
    "ToDate", 'Cost Reads'[Read To Date],
    "Outcome", 'Cost Reads'[Outcome],
    "CostRows", 'Cost Reads'[Cost Rows]
)
ORDER BY [ReadAt] DESC, [ResourceGroup]`,
        columns: [
            { key: "ReadAt", label: "Read at (UTC)", kind: "datetime" },
            { key: "Source", label: "Read by", kind: "text" },
            { key: "ResourceGroup", label: "Resource group", kind: "text" },
            { key: "FromDate", label: "First day", kind: "datetime" },
            { key: "ToDate", label: "Last day", kind: "datetime" },
            { key: "Outcome", label: "Outcome", kind: "text" },
            { key: "CostRows", label: "Cost rows", kind: "int" },
        ],
    };
}

/** The actual cost per day, resource group, target, and currency, over the cost window. */
export function costByDayQuery(window: DateWindow | null): QuerySpec {
    const w = costWindow(window);
    return {
        id: "cost-by-day",
        title: "Actual cost per day, as Cost Management reports it",
        rowLimit: 20000,
        params: dayParams(w),
        mayBeEmpty: NOT_YET,
        dax: `EVALUATE
SUMMARIZECOLUMNS (
    'Azure Costs'[Usage Date],
    'Azure Costs'[Resource Group],
    'Azure Costs'[Target Key],
    'Azure Costs'[Currency]${usageDays(w)},
    "Cost", SUM ( 'Azure Costs'[Cost] )
)
ORDER BY 'Azure Costs'[Usage Date], 'Azure Costs'[Target Key]`,
        columns: [
            { key: "Usage Date", label: "Day (UTC)", kind: "datetime" },
            { key: "Resource Group", label: "Resource group", kind: "text" },
            { key: "Target Key", label: "Serves", kind: "text" },
            { key: "Currency", label: "Currency", kind: "text" },
            { key: "Cost", label: "Actual cost", kind: "decimal" },
        ],
    };
}

/** The actual cost per Cost Management service and currency, over the period. */
export function costByServiceQuery(window: DateWindow | null): QuerySpec {
    return {
        id: "cost-by-service",
        title: "Actual cost per service, as Cost Management reports it",
        rowLimit: 500,
        params: dayParams(window),
        mayBeEmpty: NOT_YET,
        dax: `EVALUATE
SUMMARIZECOLUMNS (
    'Azure Costs'[Service Name],
    'Azure Costs'[Currency]${usageDays(window)},
    "Cost", SUM ( 'Azure Costs'[Cost] )
)
ORDER BY [Cost] DESC`,
        columns: [
            { key: "Service Name", label: "Service", kind: "text" },
            { key: "Currency", label: "Currency", kind: "text" },
            { key: "Cost", label: "Actual cost", kind: "decimal" },
        ],
    };
}

/** The newest estimates deploy.ps1 made at list price (Get-DemoCostEstimate): the newest is the lens's. */
export function costEstimatesQuery(): QuerySpec {
    return {
        id: "cost-estimates",
        title: "The repository's estimates at list price",
        rowLimit: 20,
        mayBeEmpty: "Until a deploy saves its estimate into the history.",
        dax: `EVALUATE
TOPN (
    10,
    SELECTCOLUMNS (
        'Cost Estimates',
        "EstimatedAt", 'Cost Estimates'[Estimated At UTC],
        "Profile", 'Cost Estimates'[Profile],
        "Region", 'Cost Estimates'[Region],
        "Currency", 'Cost Estimates'[Currency],
        "PricesOn", 'Cost Estimates'[Prices On],
        "SessionHours", 'Cost Estimates'[Session Hours],
        "SessionCost", 'Cost Estimates'[Session Cost],
        "HourlyRunning", 'Cost Estimates'[Hourly Running],
        "IdleMonthly", 'Cost Estimates'[Idle Monthly],
        "LightUseMonthly", 'Cost Estimates'[Light Use Monthly],
        "MonthlyWorstCase", 'Cost Estimates'[Monthly Worst Case],
        "DefenderIncluded", 'Cost Estimates'[Defender Included]
    ),
    [EstimatedAt], DESC
)
ORDER BY [EstimatedAt] DESC`,
        columns: [
            { key: "EstimatedAt", label: "Estimated at (UTC)", kind: "datetime" },
            { key: "Profile", label: "Profile", kind: "text" },
            { key: "Region", label: "Region", kind: "text" },
            { key: "Currency", label: "Currency", kind: "text" },
            { key: "PricesOn", label: "Prices on", kind: "datetime" },
            { key: "SessionHours", label: "Session hours", kind: "decimal" },
            { key: "SessionCost", label: "A session", kind: "decimal" },
            { key: "HourlyRunning", label: "An hour running", kind: "decimal" },
            { key: "IdleMonthly", label: "A month idle", kind: "decimal" },
            { key: "LightUseMonthly", label: "A month of light use", kind: "decimal" },
            { key: "MonthlyWorstCase", label: "A month's worst case", kind: "decimal" },
        ],
    };
}
