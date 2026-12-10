// The chat's explain_queries (ADR 0031; rca/README.md, Query Store): Query Store's evidence for one target and a time or
// window, from what the capture saved of it (the sidecar), with queries.ts's rules. tools.ts registers it beside the other
// investigations and gives it their window, episodes, and envelope; this file holds what's its own: its parameters, its
// arguments' checks, the minutes it reads (the hour before, for a baseline), and its answer.

import { BASELINE_MINUTES, QS_INTERVAL_MINUTES, QUERY_RANKS, SAMPLE_BEFORE_MS, analyzeQueries, namesCausesOf, notInHistoryYet, queryStoreOf, type QueryIncident, type QueryRank, type QueryStoreAnalysis, type QueryStoreDetails, type QueryStoreRecorded } from "./queries";
import { unexplainedByQuery } from "./query-store";
import { emptySidecar, type SidecarEvidence } from "./sidecar";
import type { SidecarTableKey } from "./spec";
import { dateTime, fromTo, hhmmss, iso, isRcaTarget, RCA_TARGETS, type Episode, type InvestigationResult, type RcaTarget, type ResourcePoint } from "./types";

export const EXPLAIN_QUERIES = "explain_queries";

/** The sidecar's tables a Query Store answer reads: all but T4's connections. */
export const QUERY_STORE_TABLES: readonly SidecarTableKey[] = ["queryStats", "queryWaits", "queryPlans", "queryEvents", "queryCoverage"];

/** The ones a blocking chain's lock waits read (QS-LOCK-WAITS): the statistics, their waits, and the plans. */
export const LOCK_WAIT_TABLES: readonly SidecarTableKey[] = ["queryStats", "queryWaits", "queryPlans"];

/** The sidecar's rows of some minutes and targets, from the given tables (sources.ts's sidecar, through the history connector). */
export type SidecarRead = (from: Date, to: Date, targets: readonly RcaTarget[], tables?: readonly SidecarTableKey[]) => Promise<SidecarEvidence>;

/** Its description, before the investigations' common sentences (tools.ts adds them). */
export const EXPLAIN_QUERIES_DESCRIPTION =
    "Query Store's evidence for one target around a time or in a window, from what the capture saved of it in Query Store's intervals (15 minutes, and T4's 5 since 2026-12-09, each with its own length): the top queries by CPU (on T4 by time: PostgreSQL's Query Store records no CPU time), duration, logical reads, waits, or executions, each with its share of the captured top queries and its change against the hour before; plan changes, each a new plan or one that came back after another of the query's plans ran, and regressions; plans forced by hand or by automatic plan correction, with their figures after, with or without a regression; and Query Store's state. With queryId, that query's plans over the window and the hour before, with their shapes from their showplans. Every claim names its intervals; what the history doesn't hold says why (T4's last minutes pending publication, a read replica records nothing in Query Store, T5 has none), never that a target lacks Query Store. Call it for CPU and the wait classes, and for a blocking chain's statements.";

/** Its own parameters; tools.ts adds the window's (at, from, to, minutesBefore, minutesAfter). */
export const EXPLAIN_QUERIES_PROPS = {
    target: { type: "string", enum: RCA_TARGETS, description: "The target whose Query Store evidence to read." },
    queryId: { type: "string", pattern: "^-?[0-9]+$", description: "A query's Query Store ID, as a finding or an earlier answer gives it, in quotes: a 64-bit ID loses digits as a number. That query's plans and figures instead of the top queries." },
    rankBy: { type: "string", enum: QUERY_RANKS, description: "What the top queries are ranked by: cpu (the default; time on T4), duration, reads, waits, or executions." },
} as const;

export interface QueryArgs {
    target: RcaTarget;
    queryId?: string;
    rankBy: QueryRank;
}

/** Its arguments, or a message when one isn't what it takes, so the chat never reads a guess as an answer. */
export function queryArgs(args: Record<string, unknown>): QueryArgs | string {
    const target = args.target;
    if (!isRcaTarget(target)) return `target takes ${RCA_TARGETS.join(", ")}; ${JSON.stringify(target ?? null)} isn't one of them.`;
    let queryId: string | undefined;
    if (args.queryId !== undefined && args.queryId !== null) {
        if (typeof args.queryId === "string" && /^-?\d+$/.test(args.queryId.trim())) queryId = args.queryId.trim();
        else if (typeof args.queryId === "number" && Number.isSafeInteger(args.queryId)) queryId = String(args.queryId);
        else return `queryId takes a query's Query Store ID as its digits, in quotes; ${JSON.stringify(args.queryId)} isn't one (a 64-bit ID loses digits as a number).`;
    }
    const rankBy = (args.rankBy ?? "cpu") as QueryRank;
    if (!QUERY_RANKS.includes(rankBy)) return `rankBy takes ${QUERY_RANKS.join(", ")}; ${JSON.stringify(args.rankBy)} isn't one of them.`;
    return { target, ...(queryId ? { queryId } : {}), rankBy };
}

/** The minutes it reads for a window: the hour before and an interval more, for a baseline, and an interval after, for a forcing's figures after it. */
export function queryReadWindow(from: Date, to: Date, minutes = QS_INTERVAL_MINUTES): { from: Date; to: Date } {
    return { from: new Date(from.getTime() - (BASELINE_MINUTES + minutes) * 60_000), to: new Date(to.getTime() + minutes * 60_000) };
}

/**
 * The incidents on the target in the minutes asked about, each at its level in them: from its start to its last sample at
 * its level. Its end, the first sample back under the level, isn't (R1's final check of 51701f98: cycle 3's CPU incident,
 * back under at 15:25, outranked its log-rate incident in the log rate's minutes from 15:25). The one at its level for most
 * of the minutes first, then the earliest, so a CPU incident's last sample never outranks the wait-class or blocking
 * incident that holds the minutes. A root cause of the minutes is the cause of each (queries.ts's incidents).
 */
export function incidentsIn(episodes: readonly Episode[], target: RcaTarget, from: Date, to: Date): Episode[] {
    const held = (x: Episode) => Math.min(x.last.getTime(), to.getTime()) - Math.max(x.start.getTime(), from.getTime());
    return episodes.filter((x) => x.target === target && x.start <= to && x.last >= from).sort((a, b) => held(b) - held(a) || a.start.getTime() - b.start.getTime());
}

/** An episode as Query Store's rules read it, with the latest a plan change can have come and still raised it (QueryIncident.onsetBy). */
const asIncident = (e: Episode): QueryIncident => ({ family: e.family, start: e.start, end: e.end, last: e.last, onsetBy: e.sampleMs ? new Date(e.start.getTime() + e.sampleMs) : e.start });

/** An incident as explain_queries' answer names it: the one it answered to, and the others in its minutes. */
const incidentView = (e: Episode) => ({ key: e.key, family: e.family, signal: e.signal, startUtc: iso(e.start), lastUtc: iso(e.last), endUtc: e.end ? iso(e.end) : null });

/**
 * The first next step when the minutes hold several incidents (the review of 8197da54): a root cause had to be the cause of
 * each, so a null one needs its why. It names each incident with its episodeKey, for explain_incident's own cause and
 * evidence of it, and the rules here that checked it by its signal, with, without a root cause, those that found its cause
 * (FE2 item 7: it said the answer ran the rules for the first one's signal, though QS-PLAN-REGRESSION checks each).
 */
function incidentsStep(target: RcaTarget, inMinutes: readonly Episode[], a: QueryStoreAnalysis, queryId: string | undefined, withoutQueryId: QueryStoreAnalysis | null): string {
    const each = inMinutes.map((e, k) => `${e.signal} ${fromTo(e.start, e.last)} UTC (episodeKey ${e.key}): ${checkedWords(a.byIncident[k], !!a.rootCause)}`);
    const list = `${each.slice(0, -1).join("; ")}; and ${each[each.length - 1]}`;
    const cause = a.rootCause ? "This answer's root cause is the cause of each of them" : `This answer names no root cause: ${noCauseWords(inMinutes, a, queryId, withoutQueryId)}`;
    return `These minutes hold ${inMinutes.length} incidents on ${target}, each with the rules this answer ran for its signal: ${list}. ${cause}. To see each one's own cause and evidence, call explain_incident with its episodeKey.`;
}

const andList = (items: readonly string[]) => (items.length > 1 ? `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}` : items[0]);

/** The rules that checked an incident, and, without a root cause, those that found its cause; "none" when no rule here did. */
function checkedWords(by: { checked: string[]; found: string[] } | undefined, rootCause: boolean): string {
    if (!by?.checked.length) return "none";
    const rules = andList(by.checked);
    if (rootCause) return rules;
    if (!by.found.length) return `${rules}, which found no cause of it`;
    if (by.found.length === by.checked.length) return `${rules}, which ${by.found.length > 1 ? "each " : ""}found its cause`;
    return `${rules}, of which ${andList(by.found)} found its cause`;
}

/** Why Query Store's evidence names no cause of minutes whose history doesn't hold it, as notRecordedWords says it in full. */
const NOT_RECORDED: Record<Exclude<QueryStoreRecorded, "yes">, string> = {
    pending: "Query Store's minutes here were pending publication when the capture read them",
    "no-rows": "this history holds no query from Query Store's evidence of these minutes, as its notCaptured says",
    "model-missing": "this history's model doesn't have Query Store's tables yet, as its notCaptured says",
    replica: "Query Store doesn't record a read replica's queries",
    none: "Azure Cosmos DB has no Query Store",
};

/**
 * Why several incidents' minutes have no root cause, as the analysis found it (the review of 4b35ee1c): a cause that a rule
 * found of one or more of them but not of each; Query Store's evidence not in this history; incidents no rule here names a
 * cause of; a queryId that hid a cause the rules find without it; or nothing the rules it ran found. Only the first says
 * that a cause doesn't cover them.
 */
function noCauseWords(inMinutes: readonly Episode[], a: QueryStoreAnalysis, queryId: string | undefined, withoutQueryId: QueryStoreAnalysis | null): string {
    if (a.causeOfSome.length) return `${a.causeOfSome.join(" and ")}${a.causeOfSome.length > 1 ? " each" : ""} found the cause of one or more of them, not of each`;
    if (a.details.recorded !== "yes") return NOT_RECORDED[a.details.recorded];
    if (!inMinutes.some((e) => namesCausesOf(e.family))) return `explain_queries' rules name no cause of ${[...new Set(inMinutes.map((e) => e.signal))].join(" or ")}`;
    // Only when the queryId hid what the rules find without it (the review of f1b76895): QS-WAITS and QS-LOCK-WAITS read every
    // query, and QS-TOP-CPU runs only for a first incident of CPU or connections. It says what they find (FE2 item 7).
    if (queryId && withoutQueryId && (withoutQueryId.rootCause || withoutQueryId.causeOfSome.length)) return `with queryId ${queryId}, its rules read that query alone and found no cause of them in it; explain_queries without queryId reads all of these minutes' queries, where ${foundWords(withoutQueryId)}`;
    return "the rules it ran found no cause of any of them in Query Store's evidence of these minutes";
}

/** What an answer's rules found of several incidents: the root cause of each, or the rules that found the cause of some. */
function foundWords(a: QueryStoreAnalysis): string {
    if (a.rootCause) return `${a.rootCause.ruleIds[0]} finds their root cause, the cause of each of them`;
    return `${andList(a.causeOfSome)} ${a.causeOfSome.length > 1 ? "each find" : "finds"} the cause of one or more of them, not of each`;
}

/**
 * An incident's minutes for Query Store: from the sample before its first one at its level, since what raised it happened
 * after that sample (T3's new plan was compiled 49 s before its CPU incident's first busy minute), to its end.
 */
export function incidentMinutes(e: Pick<Episode, "start" | "end" | "readEnd" | "last">, sampleMs = SAMPLE_BEFORE_MS): { from: Date; to: Date } {
    return { from: new Date(e.start.getTime() - sampleMs), to: e.end ?? e.readEnd ?? e.last };
}

/** A sidecar read that failed, said as such: never as no rows, which would read as a quiet Query Store. */
export function readFailure(target: RcaTarget, from: Date, to: Date, err: unknown): string {
    return `${target}: Query Store's evidence ${fromTo(from, to)} UTC couldn't be read, so nothing about those minutes' queries is concluded: ${err instanceof Error ? err.message : String(err)}`;
}

/**
 * Query Store's evidence for an incident the telemetry found (CPU, a wait class), from what the capture saved of it: queries.ts's
 * rules over the incident's minutes, with the incident itself; or why it couldn't be read. A read replica and T5 read nothing.
 */
export async function incidentQueries(e: Episode, read: SidecarRead, resource: readonly ResourcePoint[], now: Date): Promise<{ analysis: QueryStoreAnalysis } | { failed: string }> {
    const { from, to } = incidentMinutes(e);
    const kind = queryStoreOf(e.target);
    let sidecar = emptySidecar();
    if (kind === "sql" || kind === "postgresql") {
        const w = queryReadWindow(from, to);
        try {
            sidecar = await read(w.from, w.to, [e.target], QUERY_STORE_TABLES);
        } catch (err) {
            return { failed: readFailure(e.target, from, to, err) };
        }
    }
    return { analysis: analyzeQueries({ target: e.target, from, to, sidecar, resource, incident: asIncident(e), now }) };
}

/** The last sentence of an incident's cause when Query Store's evidence names no query: why, about this history, never the target. */
export function unexplainedWords(e: Pick<Episode, "target">, a: QueryStoreAnalysis | null): string {
    if (!a) return "Which queries drove it isn't known: this history's Query Store evidence couldn't be read.";
    switch (a.details.recorded) {
        case "yes":
            return "Query Store's evidence in this history names no query behind it: explain_queries gives its top queries for those minutes.";
        case "pending":
            return "Which queries drove it isn't in this history yet: Query Store's minutes were pending publication when the capture read them.";
        case "no-rows":
            // No coverage row for those minutes: decision C (queries.ts's notInHistoryYet); with one, what it read held none.
            return a.details.state === null ? notInHistoryYet(e.target, "Which queries drove it") : "Which queries drove it isn't in this history: Query Store's evidence of those minutes holds no query.";
        case "model-missing":
            return "Which queries drove it isn't in this history: its model doesn't have Query Store's tables yet.";
        default:
            return unexplainedByQuery(e);
    }
}

export interface ExplainQueriesInput {
    args: QueryArgs;
    from: Date;
    to: Date;
    /** The investigations' envelope for the window and the target (tools.ts's): its window, episodes, and what wasn't captured. */
    base: InvestigationResult;
    /** The sidecar's rows of some minutes (loader.ts's loadSidecar, through the history connector). */
    sidecar: SidecarRead;
    /** The window's episodes and RCA Resource rows, which tools.ts gathered. */
    episodes: readonly Episode[];
    resource: readonly ResourcePoint[];
    now: Date;
}

/** explain_queries' answer: the envelope, with Query Store's findings, root cause, recommendations, next steps, and views (details). */
export async function explainQueries(input: ExplainQueriesInput): Promise<InvestigationResult & { details: QueryStoreDetails }> {
    const { args, from, to, base } = input;
    const read = queryReadWindow(from, to);
    const sidecar = await input.sidecar(read.from, read.to, [args.target], QUERY_STORE_TABLES);
    const inMinutes = incidentsIn(input.episodes, args.target, from, to);
    const incidents = inMinutes.map(asIncident);
    const analyze = (queryId: string | undefined) => analyzeQueries({ target: args.target, from, to, sidecar, resource: input.resource, incident: incidents[0], incidents, rankBy: args.rankBy, queryId, now: input.now });
    const a = analyze(args.queryId);
    // The same minutes without the queryId, for the several incidents' step: whether the queryId hid a cause (the review of f1b76895).
    const withoutQueryId = args.queryId && inMinutes.length > 1 && !a.rootCause ? analyze(undefined) : null;
    // A read at its limit holds only up to there, as the RCA tables' (tools.ts's envelope). The plans, read newest first in
    // reads of PLAN_QUERY_IDS queries, back to there: one line for them, from the latest such read's stop.
    const plansCut = (sidecar.cut ?? []).filter((c) => c.newestFirst);
    const cut = [
        ...(sidecar.cut ?? []).filter((c) => !c.newestFirst).map((c) => `${c.table}: the window holds more rows than one query returns, so what it holds from ${hhmmss(c.until)} UTC on wasn't read; ask about a narrower window`),
        ...(plansCut.length
            ? [`${plansCut[0].table}: these minutes' queries have more plan rows than one query returns, so ${plansCut.length > 1 ? "some of " : ""}the rows read before ${dateTime(new Date(Math.max(...plansCut.map((c) => c.until.getTime()))))} UTC weren't read; ask about a narrower window`]
            : []),
    ];
    const missingQuery = args.queryId && a.details.recorded === "yes" && a.details.top.length === 0 ? [`${args.target}: query ${args.queryId} isn't in Query Store's top lists in these minutes, as the capture read them.`] : [];
    return {
        ...base,
        tool: EXPLAIN_QUERIES,
        findings: a.findings,
        rootCause: a.rootCause,
        recommendations: a.recommendations,
        nextSteps: [...(inMinutes.length > 1 ? [incidentsStep(args.target, inMinutes, a, args.queryId, withoutQueryId)] : []), ...a.nextSteps],
        notCaptured: [...new Set([...base.notCaptured, ...a.notCaptured, ...missingQuery, ...cut])],
        // A literal's type has the index signature the envelope's details take, which an interface's doesn't. It names the
        // incident it answered to, and the others in its minutes, whose causes a root cause has to be too.
        details: { ...a.details, incident: inMinutes[0] ? incidentView(inMinutes[0]) : null, otherIncidents: inMinutes.slice(1).map(incidentView) },
    };
}
