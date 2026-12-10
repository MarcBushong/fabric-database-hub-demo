// The FinOps lens, "Costs" (W2-e, ADR 0030's amendment of 2026-12-09, section 3): the demo's own Azure cost, as Cost
// Management reports it, by day, by what each resource serves, by service, and by session, next to the repository's
// estimate at list price. Days no read covered say so, never a zero; recent days are still changing; currencies stay
// apart; and the Fabric capacity and licenses, outside the demo's resource groups, are said once to be left out.

import { useMemo } from "react";
import { MessageBar, MessageBarBody } from "@fluentui/react-components";

import { useApp } from "@/app-context";
import { EmptyState } from "@/components/EmptyState";
import { VisualCard } from "@/components/VisualCard";
import { toSessions } from "@/data/model";
import { sessionsQuery, type ColumnSpec } from "@/data/queries";
import type { Row } from "@/data/query-client";
import { useCostLens } from "@/data/use-costs";
import { useQuery } from "@/data/use-query";
import { ACTUAL_COST, costSourceText, FABRIC_EXCLUDED, formatMoney, moneyText, outcomeText, COST_GROUP_LABEL, COST_GROUPS, type CostLens } from "@/lib/finops";
import { formatDateTimeUtc, formatDayUtc, formatNumber } from "@/lib/format";
import { toPlans } from "@/lib/scoreboard";
import { PageHeader } from "@/shell/PageHeader";
import { CostByDay } from "@/visuals/CostByDay";

import "@/styles/wave2.css";

const DAY_COLUMNS: ColumnSpec[] = [
    { key: "day", label: "Day (UTC)", kind: "text" },
    { key: "status", label: "Read", kind: "text" },
    { key: "serves", label: "Serves", kind: "text" },
    { key: "currency", label: "Currency", kind: "text" },
    { key: "cost", label: "Actual cost", kind: "decimal" },
];

const SERVICE_COLUMNS: ColumnSpec[] = [
    { key: "service", label: "Service", kind: "text" },
    { key: "currency", label: "Currency", kind: "text" },
    { key: "cost", label: "Actual cost", kind: "decimal" },
];

const SESSION_COLUMNS: ColumnSpec[] = [
    { key: "session", label: "Session", kind: "text" },
    { key: "day", label: "Day (UTC)", kind: "text" },
    { key: "actual", label: "The day's actual cost", kind: "text" },
    { key: "shared", label: "Shared with", kind: "text" },
    { key: "estimate", label: "Estimate at list price, a session", kind: "text" },
];

const STATUS_WORD = { read: "Read", partly: "Partly read", notread: "Not read" } as const;

/** What the lens says instead of costs, or null when it has some to show. */
function emptyOf(lens: CostLens): { title: string; body: string } | null {
    switch (lens.state) {
        case "noread":
            return { title: "No read of the demo's costs yet", body: "Each deploy reads them, and so does stop-demo.ps1 -SaveHistory; a session's stop does once an Owner runs ./scripts/grant-safety-stop.ps1. Cost Management has a day's costs 8 to 72 hours later." };
        case "refused":
            return { title: "Cost Management refused the reads", body: outcomeText("NotGranted") };
        case "unsupported":
            return { title: "No cost data for this subscription yet", body: outcomeText("Unsupported") };
        case "failed":
            return { title: "The read of the demo's costs failed", body: outcomeText("Failed") };
        default:
            return null;
    }
}

const NO_ROWS: readonly Row[] = [];

export default function CostsPage() {
    const { filters } = useApp();
    const sessionsSpec = useMemo(() => sessionsQuery(filters), [filters]);
    const sessions = useQuery(sessionsSpec);
    const sessionRows = (sessions.data ?? sessions.stale)?.rows ?? NO_ROWS;
    const plans = useMemo(() => toPlans(toSessions(sessionRows)).filter((p) => p.kind === "session"), [sessionRows]);
    const costs = useCostLens(plans);
    const { lens } = costs;
    const empty = lens ? emptyOf(lens) : null;
    const currencies = lens ? [...new Set([...lens.days.flatMap((d) => d.total.map((m) => m.currency)), ...lens.byService.map((s) => s.currency)])].sort() : [];
    const estimate = lens?.estimate ?? null;
    const estimateText = estimate?.sessionCost !== null && estimate?.sessionCost !== undefined ? `${formatMoney({ currency: estimate.currency, amount: estimate.sessionCost })} (estimate at list price, on ${estimate.pricesOn ?? formatDayUtc(estimate.estimatedAt)})` : "No estimate saved";
    const dayRows = useMemo(
        () =>
            (lens?.days ?? []).flatMap((d): Array<{ day: string; status: string; serves: string; currency: string; cost: number | null }> =>
                d.status === "notread"
                    ? [{ day: d.day, status: STATUS_WORD.notread, serves: "", currency: "", cost: null }]
                    : COST_GROUPS.flatMap((g) => (d.byGroup[g] ?? []).map((m) => ({ day: d.day, status: `${STATUS_WORD[d.status]}${d.stillChanging ? ", still changing" : ""}`, serves: COST_GROUP_LABEL[g], currency: m.currency, cost: m.amount }))),
            ),
        [lens],
    );
    const serviceRows = useMemo(() => (lens?.byService ?? []).map((s) => ({ service: s.service, currency: s.currency, cost: s.cost })), [lens]);
    const sessionTable = useMemo(
        () =>
            (lens?.sessions ?? []).map((s) => ({
                session: s.label,
                day: s.days.join(", "),
                actual: s.status === "notread" ? "Not read" : `${moneyText(s.total)}${s.status === "partly" ? ", partly read" : ""}${s.stillChanging ? ", still changing" : ""}`,
                shared: s.sharedWith > 0 ? `${s.sharedWith} other session${s.sharedWith === 1 ? "" : "s"} that day` : "",
                estimate: estimateText,
            })),
        [lens, estimateText],
    );
    const maxService = Math.max(0, ...serviceRows.map((r) => r.cost));

    return (
        <div className="page costs-page">
            <PageHeader title="Costs" description="The demo's own Azure cost, by day, by what each resource serves, by service, and by session, next to the repository's estimate at list price." />

            <p className="span-12 costs-head">
                <strong>{ACTUAL_COST}</strong>
                {lens?.asOf ? `, as of ${formatDateTimeUtc(lens.asOf.readAt)}, read by ${costSourceText(lens.asOf.source)}.` : "."} {FABRIC_EXCLUDED}
            </p>

            {costs.missing ? (
                <EmptyState title="This history's model doesn't have the cost tables yet">
                    <p>./scripts/deploy.ps1 updates it, and reads the demo's costs into the history.</p>
                </EmptyState>
            ) : costs.error && !lens ? (
                <MessageBar intent="warning">
                    <MessageBarBody>{costs.error.message}</MessageBarBody>
                </MessageBar>
            ) : !lens ? (
                <p className="span-12 muted">Reading the demo's costs…</p>
            ) : empty ? (
                <EmptyState title={empty.title}>
                    <p>{empty.body}</p>
                </EmptyState>
            ) : (
                <>
                    {costs.error ? (
                        <MessageBar intent="warning" className="span-12">
                            <MessageBarBody>{costs.error.message}</MessageBarBody>
                        </MessageBar>
                    ) : null}
                    {lens.newestAttempt ? (
                        <MessageBar intent="info" className="span-12">
                            <MessageBarBody>{`The newest read, ${formatDateTimeUtc(lens.newestAttempt.readAt)} by ${costSourceText(lens.newestAttempt.source)}, has no costs: ${outcomeText(lens.newestAttempt.outcome)}`}</MessageBarBody>
                        </MessageBar>
                    ) : null}
                    {lens.state === "nocost" ? (
                        <MessageBar intent="info" className="span-12">
                            <MessageBarBody>Read, with no cost reported for these days yet: Cost Management has a day's costs 8 to 72 hours later.</MessageBarBody>
                        </MessageBar>
                    ) : null}
                    {lens.days.length > 0 && lens.days.every((d) => d.status === "notread") ? (
                        <MessageBar intent="info" className="span-12">
                            <MessageBarBody>No read covers this period: pick All history, or wait for the next deploy or session's stop to read it.</MessageBarBody>
                        </MessageBar>
                    ) : null}

                    <div className="span-12 costs-tiles">
                        <div className="costs-tile">
                            <span className="costs-tile-label">The period</span>
                            <span className="costs-tile-value">{lens.days.some((d) => d.status !== "notread") ? moneyText(lens.total) : "Not read"}</span>
                            <span className="costs-tile-sub">{`${lens.days.filter((d) => d.status !== "notread").length} of ${lens.days.length} days read`}</span>
                        </div>
                        <div className="costs-tile">
                            <span className="costs-tile-label">A session day, on average</span>
                            <span className="costs-tile-value">{lens.sessionDays > 0 ? moneyText(lens.perSessionDay) : "–"}</span>
                            <span className="costs-tile-sub">{lens.sessionDays > 0 ? `over ${lens.sessionDays} read day${lens.sessionDays === 1 ? "" : "s"} with a session` : "no read day with a session"}</span>
                        </div>
                        <div className="costs-tile">
                            <span className="costs-tile-label">Month to date</span>
                            <span className="costs-tile-value">{lens.month && lens.month.read > 0 ? moneyText(lens.month.total) : "Not read"}</span>
                            <span className="costs-tile-sub">{lens.month ? `${formatDayUtc(new Date(`${lens.month.from}T00:00:00Z`))} to ${formatDayUtc(new Date(`${lens.month.to}T00:00:00Z`))}: ${lens.month.read} of ${lens.month.days} days read` : ""}</span>
                        </div>
                        <div className="costs-tile">
                            <span className="costs-tile-label">Estimate at list price, a session</span>
                            <span className="costs-tile-value">{estimate?.sessionCost !== null && estimate?.sessionCost !== undefined ? formatMoney({ currency: estimate.currency, amount: estimate.sessionCost }) : "–"}</span>
                            <span className="costs-tile-sub">
                                {estimate
                                    ? `${formatNumber(estimate.sessionHours, "decimal")} h, ${estimate.profile} in ${estimate.region}, prices on ${estimate.pricesOn ?? formatDayUtc(estimate.estimatedAt)}: an estimate, not a cost`
                                    : "deploy.ps1 saves its estimate in the history"}
                            </span>
                        </div>
                    </div>

                    <VisualCard
                        id="costs.byday"
                        className="span-12"
                        title="Cost by day"
                        subtitle={`Each UTC day, stacked by what its resources serve${currencies.length > 1 ? ", a chart per currency" : ""}. Cost Management's Query API is daily, so a session's cost is its day's.`}
                        specs={costs.specs}
                        loading={costs.loading && lens.days.length === 0}
                        table={{ columns: DAY_COLUMNS, rows: dayRows, caption: "Actual cost per day" }}
                        summary={`${ACTUAL_COST}: ${moneyText(lens.total)} over ${lens.days.filter((d) => d.status !== "notread").length} days read of ${lens.days.length}.`}
                        askPrompt="What drove the demo's cost day by day, and which days cost the most?"
                    >
                        {currencies.length > 0 ? (
                            currencies.map((currency, i) => <CostByDay key={currency} days={lens.days} currency={currency} heading={currencies.length > 1 ? `In ${currency}` : undefined} notes={i === currencies.length - 1} />)
                        ) : (
                            <p className="muted">No cost on the days read.</p>
                        )}
                    </VisualCard>

                    <VisualCard
                        id="costs.byservice"
                        className="span-6"
                        title="Cost by service"
                        subtitle="Cost Management's service names, over the period's days read."
                        specs={costs.specs}
                        loading={costs.loading && serviceRows.length === 0}
                        empty={serviceRows.length === 0}
                        emptyText="No cost by service on the days read."
                        table={{ columns: SERVICE_COLUMNS, rows: serviceRows, caption: "Actual cost per service" }}
                        summary={serviceRows.map((r) => `${r.service}: ${formatMoney({ currency: r.currency, amount: r.cost })}`).join("; ")}
                        askPrompt="Which Azure services cost the most in this demo, and why?"
                    >
                        <ul className="costs-services">
                            {serviceRows.map((r) => (
                                <li key={`${r.service}|${r.currency}`}>
                                    <span className="costs-service-name">{r.service}</span>
                                    <span className="costs-service-bar" aria-hidden="true">
                                        <i style={{ width: `${maxService > 0 ? Math.max(1, (r.cost / maxService) * 100) : 0}%` }} />
                                    </span>
                                    <span className="costs-service-value">{currencies.length > 1 ? `${formatMoney({ currency: r.currency, amount: r.cost })} ${r.currency}` : formatMoney({ currency: r.currency, amount: r.cost })}</span>
                                </li>
                            ))}
                        </ul>
                    </VisualCard>

                    <VisualCard
                        id="costs.sessions"
                        className="span-6"
                        title="Sessions: the day's actual cost, and the estimate"
                        subtitle="Each session's day with its actual cost, shared when two sessions ran that day, beside the newest estimate at list price for a session."
                        specs={[...costs.specs, sessionsSpec]}
                        loading={sessions.loading && sessionTable.length === 0}
                        empty={sessionTable.length === 0}
                        emptyText="No session in this period: Run all in NB_DatabaseHub_Control runs one."
                        table={{ columns: SESSION_COLUMNS, rows: sessionTable, caption: "Sessions and their days' cost" }}
                        summary={sessionTable.map((r) => `${r.session}: ${r.actual}`).join("; ")}
                        askPrompt="How does each session's actual cost compare with the estimate, and why?"
                        ask={{
                            // The sessions' days come from Scenario Runs, the answer key's table: the chat gets the costs and the rows only (ADR 0031).
                            specs: costs.specs,
                        }}
                    >
                        <ul className="costs-sessions">
                            {sessionTable.map((r) => (
                                <li key={`${r.session}|${r.day}`}>
                                    <strong>{r.session}</strong>
                                    <span>{`${r.day}: ${r.actual}${r.shared ? `, shared with ${r.shared}` : ", the day's whole cost"}`}</span>
                                </li>
                            ))}
                        </ul>
                        <p className="muted">{`Estimate at list price, a session: ${estimateText}. An estimate is never a cost.`}</p>
                    </VisualCard>
                </>
            )}
        </div>
    );
}
