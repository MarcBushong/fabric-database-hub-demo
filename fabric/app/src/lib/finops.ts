// The FinOps lens (W2-e; ADR 0030's amendment of 2026-12-09, section 3): the demo's actual cost, as Cost Management reports
// it, by day, by what each resource serves, by service, and by session, next to the repository's estimate at list price.
// A day no read covered is "not read", never a zero; a read day with no cost row had no cost; the last 3 days of each
// resource group's newest read are still changing; and costs in different currencies are never added together.

import { formatDayUtc, toDate } from "./format";
import type { Plan } from "./scoreboard";
import type { Row } from "@/data/query-client";

const DAY = 86_400_000;

/**
 * Cost Reads' outcomes, as the history writes them. Throttled (2026-12-10): Cost Management answered 429 and asked to wait
 * longer than the read could; TimedOut: it didn't answer in time. Neither is a permission problem, as NotGranted is.
 */
export type CostOutcome = "Read" | "NotGranted" | "TimedOut" | "Throttled" | "Unsupported" | "Failed";
const OUTCOMES: readonly CostOutcome[] = ["Read", "NotGranted", "TimedOut", "Throttled", "Unsupported", "Failed"];

/** One read of one resource group: the UTC days it covered (ISO dates), and how it went. */
export interface CostRead {
    readId: string;
    /** session (the session control's stop), stop (stop-demo.ps1 -SaveHistory), or deploy. */
    source: string;
    readAt: Date;
    resourceGroup: string;
    from: string;
    to: string;
    outcome: CostOutcome;
    costRows: number;
}

/** One day's cost of what a resource group's resources serve, in one currency. */
export interface CostRow {
    day: string;
    resourceGroup: string;
    group: CostGroup;
    currency: string;
    cost: number;
}

export interface ServiceCost {
    service: string;
    currency: string;
    cost: number;
}

/** One of the repository's estimates at list price (Get-DemoCostEstimate), always in USD. */
export interface CostEstimate {
    estimatedAt: Date;
    profile: string;
    region: string;
    currency: string;
    pricesOn: string | null;
    sessionHours: number | null;
    sessionCost: number | null;
    hourlyRunning: number | null;
    idleMonthly: number | null;
    lightUseMonthly: number | null;
    monthlyWorstCase: number | null;
    defenderIncluded: boolean;
}

/** What a resource serves, as Azure Costs' Target Key says it; anything else is "other". */
export const COST_GROUPS = ["T1", "T2", "T3", "T4", "T4-replica", "T5", "ask", "shared", "control", "golden", "other"] as const;
export type CostGroup = (typeof COST_GROUPS)[number];

export const COST_GROUP_LABEL: Record<CostGroup, string> = {
    T1: "T1",
    T2: "T2",
    T3: "T3",
    T4: "T4",
    "T4-replica": "T4's read replica",
    T5: "T5",
    ask: "Ask's relay",
    shared: "Shared: network, Bastion, monitoring",
    control: "The session control",
    golden: "T2's golden snapshots",
    other: "Other",
};

/** Each cost group's mark: the targets' own colors, then the charts' others and the neutral marks, all theme tokens. */
export const COST_GROUP_COLOR: Record<CostGroup, string> = {
    T1: "var(--target-t1)",
    T2: "var(--target-t2)",
    T3: "var(--target-t3)",
    T4: "var(--target-t4)",
    "T4-replica": "var(--target-t4r)",
    T5: "var(--target-t5)",
    ask: "var(--chart-8)",
    shared: "var(--mark-neutral)",
    control: "var(--chart-7)",
    golden: "var(--mark-neutral-2)",
    other: "var(--chart-6)",
};

const RESOURCE_GROUP = /^[a-z0-9._()-]{1,90}$/;
const CURRENCY = /^[A-Z]{3}$/;
const READ_ID = /^[a-z]{1,16}:\d{8}T\d{6}Z$/;
const SOURCES = new Set(["session", "stop", "deploy"]);

const text = (v: unknown) => (typeof v === "string" ? v.trim() : "");
const amount = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** A UTC day as ISO text: 2026-12-08. */
export const isoDay = (d: Date) => d.toISOString().slice(0, 10);
const dayOf = (v: unknown): string | null => {
    const d = toDate(v);
    return d ? isoDay(d) : null;
};
/** The day `n` days after an ISO day. */
export const addDays = (day: string, n: number) => isoDay(new Date(Date.parse(`${day}T00:00:00Z`) + n * DAY));

/** Every ISO day from `from` to `to`, both included. */
export function daysFrom(from: string, to: string): string[] {
    const out: string[] = [];
    for (let day = from; day <= to && out.length < 3660; day = addDays(day, 1)) out.push(day);
    return out;
}

/** Runs of consecutive ISO days, as text: "5 Dec–7 Dec, 9 Dec". */
export function dayRuns(days: readonly string[]): string {
    const runs: Array<[string, string]> = [];
    for (const day of days) {
        const last = runs[runs.length - 1];
        if (last && addDays(last[1], 1) === day) last[1] = day;
        else runs.push([day, day]);
    }
    const word = (day: string) => formatDayUtc(new Date(`${day}T00:00:00Z`));
    return runs.map(([a, b]) => (a === b ? word(a) : `${word(a)}–${word(b)}`)).join(", ");
}

export function toCostReads(rows: readonly Row[]): CostRead[] {
    const out: CostRead[] = [];
    for (const r of rows) {
        const readAt = toDate(r.ReadAt);
        const from = dayOf(r.FromDate);
        const to = dayOf(r.ToDate);
        const resourceGroup = text(r.ResourceGroup).toLowerCase();
        const outcome = OUTCOMES.find((o) => o === text(r.Outcome));
        if (!readAt || !from || !to || from > to || !RESOURCE_GROUP.test(resourceGroup) || !outcome || !READ_ID.test(text(r.ReadId))) continue;
        out.push({ readId: text(r.ReadId), source: SOURCES.has(text(r.Source)) ? text(r.Source) : "", readAt, resourceGroup, from, to, outcome, costRows: Math.max(0, Math.round(amount(r.CostRows) ?? 0)) });
    }
    return out.sort((a, b) => b.readAt.getTime() - a.readAt.getTime() || a.resourceGroup.localeCompare(b.resourceGroup));
}

const groupOf = (target: string): CostGroup => (COST_GROUPS as readonly string[]).includes(target) && target !== "other" ? (target as CostGroup) : "other";

export function toCostRows(rows: readonly Row[]): CostRow[] {
    const out: CostRow[] = [];
    for (const r of rows) {
        const day = dayOf(r["Usage Date"]);
        const cost = amount(r.Cost);
        const currency = text(r.Currency).toUpperCase();
        const resourceGroup = text(r["Resource Group"]).toLowerCase();
        if (!day || cost === null || !CURRENCY.test(currency) || !RESOURCE_GROUP.test(resourceGroup)) continue;
        out.push({ day, resourceGroup, group: groupOf(text(r["Target Key"])), currency, cost });
    }
    return out;
}

export function toServiceCosts(rows: readonly Row[]): ServiceCost[] {
    const out: ServiceCost[] = [];
    for (const r of rows) {
        const cost = amount(r.Cost);
        const currency = text(r.Currency).toUpperCase();
        const service = text(r["Service Name"]).slice(0, 80);
        if (cost === null || !CURRENCY.test(currency)) continue;
        out.push({ service: service || "Unnamed service", currency, cost });
    }
    return out.sort((a, b) => a.currency.localeCompare(b.currency) || b.cost - a.cost);
}

export function toCostEstimates(rows: readonly Row[]): CostEstimate[] {
    const out: CostEstimate[] = [];
    for (const r of rows) {
        const estimatedAt = toDate(r.EstimatedAt);
        if (!estimatedAt) continue;
        const currency = text(r.Currency).toUpperCase();
        out.push({
            estimatedAt,
            profile: text(r.Profile).slice(0, 40),
            region: text(r.Region).slice(0, 40),
            currency: CURRENCY.test(currency) ? currency : "USD",
            pricesOn: dayOf(r.PricesOn),
            sessionHours: amount(r.SessionHours),
            sessionCost: amount(r.SessionCost),
            hourlyRunning: amount(r.HourlyRunning),
            idleMonthly: amount(r.IdleMonthly),
            lightUseMonthly: amount(r.LightUseMonthly),
            monthlyWorstCase: amount(r.MonthlyWorstCase),
            defenderIncluded: r.DefenderIncluded === true || r.DefenderIncluded === 1,
        });
    }
    return out.sort((a, b) => b.estimatedAt.getTime() - a.estimatedAt.getTime());
}

/** An amount in its currency: costs in different currencies stay apart. */
export interface Money {
    currency: string;
    amount: number;
}

/** "$12.34" for USD, "€12.34" for EUR, or "12.34 XYZ" when the browser doesn't know the code. */
export function formatMoney(m: Money): string {
    try {
        return new Intl.NumberFormat("en-US", { style: "currency", currency: m.currency, currencyDisplay: "narrowSymbol", minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(m.amount);
    } catch {
        return `${m.amount.toFixed(2)} ${m.currency}`;
    }
}

/** Amounts in several currencies, each with its code when there's more than one: never added together. */
export function moneyText(list: readonly Money[]): string {
    if (list.length === 0) return "–";
    if (list.length === 1) return formatMoney(list[0]);
    return list.map((m) => `${formatMoney(m)} ${m.currency}`).join(" · ");
}

const toMoney = (byCurrency: ReadonlyMap<string, number>): Money[] =>
    [...byCurrency]
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([currency, value]) => ({ currency, amount: value }));

const addTo = (map: Map<string, number>, currency: string, value: number) => map.set(currency, (map.get(currency) ?? 0) + value);

/** One day of the period. */
export interface CostDay {
    day: string;
    /** read: every resource group the demo's reads cover had it read; partly: some; notread: none, so no cost is known. */
    status: "read" | "partly" | "notread";
    /** The resource groups the reads cover that weren't read for this day. */
    missing: string[];
    /** One of the last 3 days of a resource group's newest read: its cost can still change. */
    stillChanging: boolean;
    /** Its cost per currency (empty when not read, or read with no cost). */
    total: Money[];
    /** Its cost per cost group, per currency. */
    byGroup: Partial<Record<CostGroup, Money[]>>;
    /** The sessions that ran that day, by their keys. */
    sessions: string[];
}

/** A session next to its day's actual cost, which it shares with the other sessions of that day. */
export interface SessionCost {
    key: string;
    label: string;
    start: Date;
    end: Date;
    days: string[];
    status: CostDay["status"];
    stillChanging: boolean;
    /** Its days' actual cost, per currency. */
    total: Money[];
    /** The other sessions on its days. */
    sharedWith: number;
}

/**
 * What the lens shows: its costs (ready), or, with no read of costs in the period's window, why: no read yet, the newest
 * read refused for want of the session control's grant, throttled, not answered in time, unsupported, or failed; or read,
 * with no cost yet.
 */
export type LensState = "ready" | "noread" | "refused" | "throttled" | "timedout" | "unsupported" | "failed" | "nocost";

/** The state a newest read of each outcome leaves the lens in, when no read in the window has costs. */
const UNREAD_STATE: Record<Exclude<CostOutcome, "Read">, LensState> = { NotGranted: "refused", Throttled: "throttled", TimedOut: "timedout", Unsupported: "unsupported", Failed: "failed" };

export interface CostLens {
    state: LensState;
    /** The period's days, oldest first; empty without a period. */
    days: CostDay[];
    /** The newest read with costs (outcome Read): "as of". */
    asOf: CostRead | null;
    /** The newest read of any outcome, when it isn't asOf. */
    newestAttempt: CostRead | null;
    total: Money[];
    sessionDays: number;
    perSessionDay: Money[];
    /** The month to date: the first of the period's last month to its last day. */
    month: { from: string; to: string; total: Money[]; read: number; days: number } | null;
    byService: ServiceCost[];
    sessions: SessionCost[];
    estimate: CostEstimate | null;
}

/** For each resource group, the days its Read reads covered, and the last day of its newest. */
function coverage(reads: readonly CostRead[]) {
    const windows = new Map<string, Array<[string, string]>>();
    const newestTo = new Map<string, { at: number; to: string }>();
    for (const r of reads) {
        if (r.outcome !== "Read") continue;
        const list = windows.get(r.resourceGroup) ?? [];
        list.push([r.from, r.to]);
        windows.set(r.resourceGroup, list);
        const newest = newestTo.get(r.resourceGroup);
        if (!newest || r.readAt.getTime() > newest.at) newestTo.set(r.resourceGroup, { at: r.readAt.getTime(), to: r.to });
    }
    return { windows, newestTo };
}

/** Each day's cost and status, from the reads that covered it and the costs of its latest read. */
export function costDays(days: readonly string[], reads: readonly CostRead[], rows: readonly CostRow[], plans: readonly Plan[] = []): CostDay[] {
    const { windows, newestTo } = coverage(reads);
    const groups = [...windows.keys()].sort();
    const byDay = new Map<string, CostRow[]>();
    for (const row of rows) {
        const list = byDay.get(row.day) ?? [];
        list.push(row);
        byDay.set(row.day, list);
    }
    const sessionDays = new Map<string, string[]>();
    for (const p of plans) {
        if (p.kind !== "session") continue;
        for (const day of daysFrom(isoDay(p.start), isoDay(new Date(Math.max(p.start.getTime(), p.end.getTime() - 1))))) {
            const list = sessionDays.get(day) ?? [];
            list.push(p.key);
            sessionDays.set(day, list);
        }
    }
    return days.map((day) => {
        const read = groups.filter((g) => (windows.get(g) ?? []).some(([from, to]) => day >= from && day <= to));
        const missing = groups.filter((g) => !read.includes(g));
        const status: CostDay["status"] = read.length === 0 ? "notread" : missing.length === 0 ? "read" : "partly";
        const stillChanging = read.some((g) => {
            const newest = newestTo.get(g);
            return newest !== undefined && day <= newest.to && day >= addDays(newest.to, -2);
        });
        const total = new Map<string, number>();
        const byGroup = new Map<CostGroup, Map<string, number>>();
        // A row of a resource group whose reads didn't cover the day can't be: the history keeps each day's latest read.
        for (const row of (byDay.get(day) ?? []).filter((r) => read.includes(r.resourceGroup))) {
            addTo(total, row.currency, row.cost);
            const map = byGroup.get(row.group) ?? new Map<string, number>();
            addTo(map, row.currency, row.cost);
            byGroup.set(row.group, map);
        }
        return {
            day,
            status,
            missing: status === "notread" ? [] : missing,
            stillChanging,
            total: toMoney(total),
            byGroup: Object.fromEntries([...byGroup].map(([g, m]) => [g, toMoney(m)])),
            sessions: sessionDays.get(day) ?? [],
        };
    });
}

const sum = (days: readonly CostDay[]) => {
    const map = new Map<string, number>();
    for (const d of days) for (const m of d.total) addTo(map, m.currency, m.amount);
    return map;
};

/**
 * The lens: the period's days (`from` to `to`, ISO; null for all the history read), its totals, the month to date, the
 * sessions' days, and the newest estimate. `allReads` counts every read the history has, to tell "no read yet" from "no
 * read covers this period".
 */
export function costLens(input: {
    period: { from: string; to: string } | null;
    reads: readonly CostRead[];
    rows: readonly CostRow[];
    services: readonly ServiceCost[];
    estimates: readonly CostEstimate[];
    plans: readonly Plan[];
    allReads: number;
}): CostLens {
    const { reads, rows } = input;
    const readOk = reads.filter((r) => r.outcome === "Read");
    const asOf = readOk[0] ?? null;
    const newest = reads[0] ?? null;
    let period = input.period;
    if (!period && (readOk.length > 0 || rows.length > 0)) {
        const starts = [...readOk.map((r) => r.from), ...rows.map((r) => r.day)].sort();
        const ends = [...readOk.map((r) => r.to), ...rows.map((r) => r.day)].sort();
        period = { from: starts[0], to: ends[ends.length - 1] };
    }
    const plans = input.plans.filter((p) => p.kind === "session" && (!period || (isoDay(p.end) >= period.from && isoDay(p.start) <= period.to)));
    const days = period ? costDays(daysFrom(period.from, period.to), reads, rows, plans) : [];
    const known = days.filter((d) => d.status !== "notread");
    const sessionDays = known.filter((d) => d.sessions.length > 0);
    const perSessionDay = new Map([...sum(sessionDays)].map(([c, v]) => [c, v / Math.max(1, sessionDays.length)]));
    let month: CostLens["month"] = null;
    if (period) {
        const from = `${period.to.slice(0, 8)}01`;
        const monthDays = costDays(daysFrom(from, period.to), reads, rows);
        month = { from, to: period.to, total: toMoney(sum(monthDays)), read: monthDays.filter((d) => d.status !== "notread").length, days: monthDays.length };
    }
    const byDay = new Map(days.map((d) => [d.day, d]));
    const sessions: SessionCost[] = plans
        .map((p) => {
            const mine = daysFrom(isoDay(p.start), isoDay(new Date(Math.max(p.start.getTime(), p.end.getTime() - 1)))).filter((d) => byDay.has(d));
            const list = mine.map((d) => byDay.get(d) as CostDay);
            const others = new Set(list.flatMap((d) => d.sessions).filter((k) => k !== p.key));
            const status: CostDay["status"] = list.length === 0 || list.every((d) => d.status === "notread") ? "notread" : list.every((d) => d.status === "read") ? "read" : "partly";
            return { key: p.key, label: p.label, start: p.start, end: p.end, days: mine, status, stillChanging: list.some((d) => d.stillChanging), total: toMoney(sum(list.filter((d) => d.status !== "notread"))), sharedWith: others.size };
        })
        .sort((a, b) => b.start.getTime() - a.start.getTime());
    let state: LensState = "ready";
    if (reads.length === 0 && input.allReads === 0) state = "noread";
    else if (readOk.length === 0 && newest && newest.outcome !== "Read") state = UNREAD_STATE[newest.outcome];
    else if (readOk.length > 0 && readOk.every((r) => r.costRows === 0) && rows.length === 0) state = "nocost";
    return {
        state,
        days,
        asOf,
        newestAttempt: newest && newest !== asOf && newest.outcome !== "Read" ? newest : null,
        total: toMoney(sum(known)),
        sessionDays: sessionDays.length,
        perSessionDay: toMoney(perSessionDay),
        month,
        byService: [...input.services],
        sessions,
        estimate: input.estimates[0] ?? null,
    };
}

/** Who read it, in words. */
export function costSourceText(source: string): string {
    if (source === "session") return "a session's stop";
    if (source === "stop") return "stop-demo.ps1 -SaveHistory";
    if (source === "deploy") return "a deploy";
    return "a read";
}

/** Why a read has no costs, in words, by its outcome: only NotGranted asks an Owner for anything. */
export function outcomeText(outcome: CostOutcome): string {
    switch (outcome) {
        case "NotGranted":
            return "Cost Management refused the session control's read: an Owner's ./scripts/grant-safety-stop.ps1 adds it. Until then, each deploy and stop-demo.ps1 -SaveHistory read the costs with your own sign-in.";
        case "Throttled":
            return "Cost Management throttled the read (HTTP 429) and asked to wait longer than the read could, so these days weren't read: the next deploy, stop-demo.ps1 -SaveHistory, or session's stop reads them again.";
        case "TimedOut":
            return "Cost Management didn't answer in time, so these days weren't read: the next deploy, stop-demo.ps1 -SaveHistory, or session's stop reads them again.";
        case "Unsupported":
            return "Cost Management has no data for this subscription or offer yet, as for a subscription less than 48 hours old.";
        case "Failed":
            return "The read failed: the next deploy, stop-demo.ps1 -SaveHistory, or session's stop reads again.";
        default:
            return "Read.";
    }
}

/** The empty state's title for a lens with no costs to show, by its state; null when it has some. */
export function emptyTitle(state: LensState): string | null {
    switch (state) {
        case "noread":
            return "No read of the demo's costs yet";
        case "refused":
            return "Cost Management refused the reads";
        case "throttled":
            return "Cost Management throttled the newest read";
        case "timedout":
            return "Cost Management didn't answer the newest read in time";
        case "unsupported":
            return "No cost data for this subscription yet";
        case "failed":
            return "The read of the demo's costs failed";
        default:
            return null;
    }
}

/** Why the lens has no costs to show, in the newest read's own words; null when it has some, or there was no read yet. */
export function whyNoCosts(lens: Pick<CostLens, "state" | "newestAttempt">): string | null {
    if (lens.state === "ready" || lens.state === "noread" || lens.state === "nocost" || !lens.newestAttempt) return null;
    return outcomeText(lens.newestAttempt.outcome);
}

/** The sentence every view of the costs says once. */
export const FABRIC_EXCLUDED = "The Fabric capacity and licenses aren't included: they're outside the demo's resource groups.";
export const ACTUAL_COST = "Actual cost, as Cost Management reports it";
