// "Find the fault"'s sessions (W2-d): only each session's own row of Scenario Runs, its profile a whole session's, never
// the beats it injected, which the game reads at its reveal alone.

import { dateFilter } from "@/lib/dax";
import { filterParams, type Filters, type QuerySpec } from "./queries";

export function gameSessionsQuery(f: Filters): QuerySpec {
    const filter = dateFilter(f.window);
    const scope = filter ? `CALCULATETABLE ( 'Scenario Runs', ${filter} )` : "'Scenario Runs'";
    return {
        id: "game-sessions",
        title: "Saved sessions, without what they injected",
        rowLimit: 200,
        params: filterParams(f),
        mayBeEmpty: "until the first session: Run all in NB_DatabaseHub_Control records one",
        dax: `EVALUATE
TOPN (
    100,
    SELECTCOLUMNS (
        FILTER ( ${scope}, 'Scenario Runs'[Profile] IN { "session", "showcase" } ),
        "RequestId", 'Scenario Runs'[Request ID],
        "RequestedAt", 'Scenario Runs'[Requested At UTC],
        "TargetKey", 'Scenario Runs'[Target Key],
        "Profile", 'Scenario Runs'[Profile],
        "DurationMin", 'Scenario Runs'[Duration (min)],
        "Status", 'Scenario Runs'[Status Key],
        "WindowStart", 'Scenario Runs'[Window Start UTC],
        "WindowEnd", 'Scenario Runs'[Window End UTC]
    ),
    [RequestedAt], DESC
)
ORDER BY [RequestedAt] DESC`,
        columns: [
            { key: "RequestId", label: "Session", kind: "text" },
            { key: "RequestedAt", label: "Requested (UTC)", kind: "datetime" },
            { key: "WindowStart", label: "From (UTC)", kind: "datetime" },
            { key: "WindowEnd", label: "To (UTC)", kind: "datetime" },
        ],
    };
}
