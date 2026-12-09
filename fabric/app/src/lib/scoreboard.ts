// "Did we catch it?" (ADR 0030): every fault the demo injected (Scenario Runs), when its signal first showed in the
// telemetry, when it was answered (the response step, where one exists), and when it recovered; and the times to signal
// and recover per engine and fault type, across sessions. Only the app can say this: it knows what was injected.
//
// "Signal visible in telemetry" is measured here from the history's bins, by their sample time, with the analysis
// notebook's own rules (NB_DatabaseHub_LiveActivity: SCENARIO_SIGNALS, EPISODE_RULES, the CPU correlation's 1.5 times
// and 10 points, TELEMETRY_LAG_MINUTES). It never claims what Database Hub detected: the app can't read that, and Database
// Hub shows the telemetry 3 to 15 minutes after its sample time. Pure, so the tests pin every number.

import type { AgentBeat, Bin, CosmosCapture, Incident, PostgresCapture, SessionRun } from "@/data/model";
import { COSMOS_METRICS, cosmosSeries, grainMinutes, oneReadingEach, POSTGRES_METRICS, postgresSeries, replicaCatchUp, SESSION_PROFILES, spanMinutes, throttledRuns } from "@/data/model";
import type { Row } from "@/data/query-client";
import { impactOf, type Impact } from "./business";
import { engineOf } from "./estate";
import { formatLevel, formatNumberDigits, formatTimeUtc, toDate, type NumberKind } from "./format";
import { FAMILY_SIGNAL, POSTGRES_MAX_CONNECTIONS, POSTGRES_RESERVED_CONNECTIONS, POSTGRES_USABLE_CONNECTIONS, REPLICA_LAG_WARNING_SECONDS, signalValue } from "./insights";
import { SCENARIOS } from "./scenarios";
import { quantile } from "./stats";
import type { StatusName } from "./status";
import { isEstateTarget, type EstateTarget } from "./view-state";

/** The notebook's: telemetry arrives 3 to 15 minutes after the activity, so a fault's signal is looked for this long after its window. */
export const TELEMETRY_LAG_MINUTES = 15;
/** What "Did we catch it?" means: the scoreboard verifies the injected faults, it doesn't detect blind (the owner's rule). */
export const SCOREBOARD_SUBTITLE = "Verified against the injected faults: each one's expected signal, in its own window";
/** How long after a fault's window its recovery is looked for. */
export const RECOVERY_SLACK_MINUTES = 30;
/** Why a visible signal has no recovery, in a sentence and in a table's few words. */
const NO_RECOVERY = {
    ongoing: { note: "Still visible when the telemetry ends.", word: "Still visible" },
    next: { note: "The next fault with this signal began first.", word: "Next fault first" },
    late: { note: `Not back under its bound ${RECOVERY_SLACK_MINUTES} min after its window.`, word: `Not in ${RECOVERY_SLACK_MINUTES} min` },
    unconfirmed: { note: "Back under its bound, but its telemetry ends before its recovery is confirmed.", word: "Unconfirmed" },
    brokeOff: { note: "Its telemetry breaks off after its last bin at its bound, so its recovery isn't measured.", word: "Telemetry breaks off" },
} as const;
/** Bins under the detection bound, in a row, that make a recovery. */
export const RECOVERED_BINS = 2;
/** Bins outside every window that expects the signal, at the least, for a baseline; with fewer, the notebook's floor alone. */
export const BASELINE_MIN_BINS = 5;

const MIN = 60000;

/** The notebook's SCENARIO_SIGNALS: the signal families each scenario is built to raise. */
export const SCENARIO_SIGNALS: Readonly<Record<string, readonly string[]>> = {
    "locking-blocking": ["blocking"],
    "cpu-pressure": ["cpu"],
    "io-pressure": ["io"],
    "inefficient-query": ["cpu", "log_rate"],
    "missing-index": ["cpu", "io"],
    "resource-governance": ["cpu"],
    "log-rate-pressure": ["log_rate"],
    "blocking-chain": ["blocking"],
    "deadlock-storm": ["deadlock", "blocking"],
    "tempdb-contention": ["latch"],
    "memory-grant-pressure": ["memory"],
    "parallel-scans": ["parallelism", "cpu"],
    "log-flush-waits": ["tran_log"],
    "slow-consumer": ["network"],
    "capacity-max": ["cpu", "io"],
    "plan-regression": ["cpu"],
    // T4's connection surge (F34): its Connections (active_connections) at the slots clients can use, never its Failed
    // connections, which didn't count its refused attempts live (2026-11-21).
    "connection-surge": ["connections"],
};

/** The families a scenario raises: the notebook's map, or its keywords for a scenario it doesn't list. */
export function expectedFamilies(scenario: string): string[] {
    const listed = SCENARIO_SIGNALS[scenario];
    if (listed) return [...listed];
    const words: Array<[string, string]> = [
        ["lock", "blocking"],
        ["block", "blocking"],
        ["cpu", "cpu"],
        ["io", "io"],
        ["log", "log_rate"],
        ["index", "cpu"],
    ];
    // A keyword starts one of the scenario's words, as the notebook matches it: "io" in io-pressure, never inside
    // "connection" or "transaction" (F34: connection-surge and idle-in-transaction read as IO).
    const parts = scenario.split("-");
    return [...new Set(words.filter(([word]) => parts.some((part) => part.startsWith(word))).map(([, family]) => family))].sort();
}

/** Families measured in a capture of a target's Azure Monitor metrics rather than in bins: their signal's name and unit. */
const CAPTURE_SIGNALS: Readonly<Record<string, { label: string; kind: NumberKind }>> = {
    connections: { label: "active connections", kind: "int" },
};

interface Rule {
    floor: number;
    strict: boolean;
    minBins: number;
}

/** The notebook's EPISODE_RULES: the level a bin reaches (strictly above it, or at it), for how many bins in a row. */
const RULES: Readonly<Record<string, Rule>> = {
    blocking: { floor: 0, strict: true, minBins: 1 },
    deadlock: { floor: 0, strict: true, minBins: 1 },
    cpu: { floor: 80, strict: false, minBins: 2 },
    io: { floor: 1, strict: false, minBins: 2 },
    log_rate: { floor: 0, strict: true, minBins: 1 },
    latch: { floor: 5, strict: false, minBins: 2 },
    memory: { floor: 5, strict: false, minBins: 2 },
    parallelism: { floor: 5, strict: false, minBins: 2 },
    tran_log: { floor: 5, strict: false, minBins: 2 },
    network: { floor: 5, strict: false, minBins: 2 },
};

export interface Bound {
    value: number;
    strict: boolean;
    minBins: number;
    /** How the bound was set, in words. */
    basis: string;
    /** The same, short, for a table cell: "its baseline of 24.2 %" or "episode level". */
    short: string;
}

/**
 * When a bin shows a family's signal. CPU: at the notebook's episode level (80 %), or at 1.5 times and 10 points above its
 * baseline when that's lower (its correlation rule). Every other family: at its episode floor, or 1.5 times its baseline
 * when that's higher. Without a baseline, the floor alone.
 */
export function detectionBound(family: string, baseline: number | null): Bound | null {
    const rule = RULES[family];
    if (!rule) return null;
    const episode = { basis: "the notebook's episode level", short: "episode level" };
    if (family === "cpu") {
        const relative = baseline === null ? null : Math.max(baseline * 1.5, baseline + 10);
        return relative !== null && relative < rule.floor
            ? { value: relative, strict: false, minBins: rule.minBins, basis: `1.5 times and 10 points above its baseline of ${formatLevel(baseline, "percent")}`, short: `baseline ${formatLevel(baseline, "percent")}` }
            : { value: rule.floor, strict: false, minBins: rule.minBins, ...episode };
    }
    const relative = baseline === null ? 0 : baseline * 1.5;
    if (relative > rule.floor) return { value: relative, strict: false, minBins: rule.minBins, basis: `1.5 times its baseline of ${formatLevel(baseline, "decimal")}`, short: `baseline ${formatLevel(baseline, "decimal")}` };
    return { value: rule.floor, strict: rule.strict, minBins: rule.minBins, ...episode };
}

function meets(value: number | null, bound: Bound): boolean {
    return value !== null && (bound.strict ? value > bound.value : value >= bound.value);
}

/** The bound in words, its level written as it is: "at least 0.45" for 1.5 times a baseline of 0.3, never "at least 0". */
export function boundText(bound: Bound, kind: NumberKind): string {
    return `${bound.strict ? "above" : "at least"} ${formatLevel(bound.value, kind)}`;
}

/** The scoreboard's "How it was measured": the bound in short, and why the signal wasn't visible when it wasn't. */
export function howMeasured(s: Pick<FaultScore, "bound" | "kind" | "status" | "note">): string {
    if (!s.bound) return s.note;
    return `${boundText(s.bound, s.kind)} (${s.bound.short})${s.bound.minBins > 1 ? `, ${s.bound.minBins} bins` : ""}${s.status === "Pass" ? "" : `. ${s.note}`}`;
}

/** A family's signal in a bin: its column, or its wait category (null when the bin has no categories). */
interface Signal {
    label: string;
    kind: NumberKind;
    read: (b: Bin) => number | null;
}

export function signalOf(family: string): Signal | null {
    const own = FAMILY_SIGNAL[family === "deadlock" ? "blocking" : family];
    if (!own) return null;
    return { label: family === "deadlock" ? "blocked processes (deadlocks)" : own.label, kind: own.kind, read: (b) => signalValue(own, b) };
}

// ---------- Plans: what the control ran ----------

/** A session's plan, as Scenario Runs recorded it at its end, or one incident request outside a session. */
export interface Plan {
    /** The session's request ID ("session:<id>"), or the request's own. */
    key: string;
    kind: "session" | "request";
    /** "Session 7f3a9c21", or the request's scenario and target. */
    label: string;
    start: Date;
    end: Date;
    requestedAt: Date | null;
    status: string;
    message: string;
    /** Its incident requests, by start. */
    faults: SessionRun[];
}

/** The short session ID: the first 8 characters after "session:". */
export function shortSessionId(key: string): string {
    const match = /^session:([^:]+)$/.exec(key);
    return match ? match[1].slice(0, 8) : key;
}

/** A recorded request that injected a fault: an incident scenario other than the baseline, that didn't fail, with its window. */
export function isFault(run: SessionRun): boolean {
    return run.profile.startsWith("incident:") && run.profile !== "incident:healthy-baseline" && isEstateTarget(run.target) && run.status !== "Fail" && run.windowStart !== null && run.windowEnd !== null;
}

export function scenarioOf(run: Pick<SessionRun, "profile">): string {
    return run.profile.replace(/^incident:/, "");
}

export function scenarioTitle(scenario: string): string {
    return SCENARIOS.find((s) => s.id === scenario)?.title ?? scenario;
}

/** The sessions and lone incident requests in the runs, newest first, each with its faults. */
export function toPlans(runs: readonly SessionRun[]): Plan[] {
    const sessions: Plan[] = runs
        .filter((r) => SESSION_PROFILES.has(r.profile.trim()) && r.windowStart !== null && r.windowEnd !== null)
        .map((r) => ({
            key: r.requestId,
            kind: "session",
            label: `Session ${shortSessionId(r.requestId)}`,
            start: r.windowStart as Date,
            end: r.windowEnd as Date,
            requestedAt: r.requestedAt,
            status: r.status,
            message: r.message,
            faults: [],
        }));
    const lone: Plan[] = [];
    for (const run of runs.filter(isFault)) {
        const start = (run.windowStart as Date).getTime();
        const owner =
            sessions.find((s) => run.requestId.startsWith(`${s.key}:`)) ??
            sessions.find((s) => start >= s.start.getTime() && start < s.end.getTime() + MIN);
        if (owner) owner.faults.push(run);
        else
            lone.push({
                key: run.requestId,
                kind: "request",
                label: `${scenarioTitle(scenarioOf(run))} on ${run.target}`,
                start: run.windowStart as Date,
                end: run.windowEnd as Date,
                requestedAt: run.requestedAt,
                status: run.status,
                message: run.message,
                faults: [run],
            });
    }
    const all = [...sessions, ...lone];
    for (const plan of all) plan.faults.sort((a, b) => (a.windowStart?.getTime() ?? 0) - (b.windowStart?.getTime() ?? 0) || a.target.localeCompare(b.target));
    return all.sort((a, b) => b.start.getTime() - a.start.getTime());
}

// ---------- Scores ----------

export interface FaultScore {
    /** The request's ID. */
    key: string;
    planKey: string;
    target: EstateTarget;
    scenario: string;
    title: string;
    /** The family whose signal showed first, or the first one the scenario raises. */
    family: string;
    signal: string;
    kind: NumberKind;
    /** When it was injected: its window's start, or, for the Database Agent beat, when the plan regressed. */
    injectedAt: Date;
    injectedEnd: Date;
    baseline: number | null;
    bound: Bound | null;
    /** When its signal first showed in the telemetry (by sample time), or null. */
    visibleAt: Date | null;
    peak: number | null;
    peakAt: Date | null;
    /** The response step, where one exists: the Database Agent beat's documented response, or a reset. */
    answeredAt: Date | null;
    answer: string;
    recoveredAt: Date | null;
    /** True when the signal was still above its bound at the end of the telemetry; false when its telemetry only breaks off there. */
    ongoing: boolean;
    /** Injected to visible, in minutes. */
    ttdMin: number | null;
    /** Injected to recovered, in minutes. */
    ttrMin: number | null;
    /** Visible to recovered (or to the end of the telemetry when ongoing), in minutes: how long the service felt it. */
    visibleMin: number | null;
    /** Pass: its signal showed. Warning: it didn't, or no telemetry covers it. Not supported: the history has no signal for it. */
    status: StatusName;
    /** One line: how it was measured, or why it wasn't. */
    note: string;
    /** Why a visible signal has no recovery: still visible at the telemetry's end, the next fault came first, not back under in time, or back under too late in the telemetry to confirm; empty otherwise. */
    recoveryNote: string;
    /** The same reason in two or three words, for a table's Recovered column; empty when it recovered or wasn't visible. */
    recoveryWord: string;
    binMinutes: number | null;
    /** The incident window the notebook recorded for it (Incidents' drill-down), when there is one. */
    incidentKey: string | null;
    /** The notebook's own expected-signal verdict for it, when it has one. */
    notebookVerdict: string;
    impact: Impact | null;
}

export interface ScoreContext {
    /** T1 to T3 bins, with their wait categories where the page loaded them (withCategoryWaits). */
    bins: readonly Bin[];
    beats: readonly AgentBeat[];
    /** Every recorded run in the period: the faults of other plans set the baselines' windows, and resets answer. */
    runs: readonly SessionRun[];
    incidents?: readonly Incident[];
    /** T4's latest capture of its Azure Monitor metrics: its beats' signals (F34, W2-f), its read replica's lag among them. */
    postgres?: PostgresCapture | null;
    /** T5's latest capture of its Azure Monitor metrics: its RU storms' 429s (W2-f). */
    cosmos?: CosmosCapture | null;
}

/**
 * The bin size around a fault, in minutes: the median gap between the target's bins in the fault's own window, or, when
 * that holds fewer than two, in the hour around it. The history mixes bin sizes (the notebook bins a window of 120 minutes
 * or less by the minute, 720 by 5, and longer by 15: a session of about 110 minutes or more, `stop-demo -SaveHistory`, and
 * deploy's snapshot), so a fault is read in its own bins' step, never the smallest step anywhere in the period.
 */
function stepAround(bins: readonly Bin[], from: number, to: number): number | null {
    const gapsIn = (start: number, end: number) => {
        const gaps: number[] = [];
        let previous: number | null = null;
        for (const b of bins) {
            const t = b.at.getTime();
            if (t < start || t >= end) continue;
            if (previous !== null && t > previous) gaps.push((t - previous) / MIN);
            previous = t;
        }
        return gaps;
    };
    const own = gapsIn(from, to);
    const gaps = own.length ? own : gapsIn(from - 60 * MIN, to + 60 * MIN);
    return gaps.length ? median(gaps) : null;
}

/** Bins spaced like `step` (their nearer neighbor within half to one and a half steps): a different bin size sums its waits over a different time. */
function spacedLike(bins: readonly Bin[], step: number): Bin[] {
    return bins.filter((b, i) => {
        const before = i > 0 ? (b.at.getTime() - bins[i - 1].at.getTime()) / MIN : Number.POSITIVE_INFINITY;
        const after = i < bins.length - 1 ? (bins[i + 1].at.getTime() - b.at.getTime()) / MIN : Number.POSITIVE_INFINITY;
        const nearer = Math.min(before, after);
        return nearer >= step * 0.5 && nearer <= step * 1.5;
    });
}

function median(values: readonly number[]): number | null {
    return quantile(values, 0.5);
}

/** The measure a family's signal reads: a deadlock shows as blocked processes, like blocking. */
function signalKey(family: string): string {
    return family === "deadlock" ? "blocking" : family;
}

/** Whether a recorded fault is built to raise the signal a family reads, by the families `familiesOf` gives each scenario. */
function raisesBy(run: SessionRun, family: string, familiesOf: (scenario: string) => readonly string[]): boolean {
    return familiesOf(scenarioOf(run)).some((f) => signalKey(f) === signalKey(family));
}

/** Whether a recorded fault is built to raise the signal a family reads. */
function raises(run: SessionRun, family: string): boolean {
    return raisesBy(run, family, expectedFamilies);
}

/**
 * Whether a bin of `stepMs` that starts at `t` is in a search from `from` to `to`: the bin that holds `from` counts, and
 * none that starts at `to` or later. The scoreboard's rule; ADR 0031's evaluation set grades blind episodes by it too.
 */
export function inSearch(t: number, stepMs: number, from: number, to: number): boolean {
    return t + stepMs > from && t < to;
}

/**
 * When the next fault on a fault's target that raises the same signal starts, at or after the end of its window (deadlocks
 * and blocking are one signal): the scoreboard looks for its signal, and for its recovery, only until then. `familiesOf` is
 * the notebook's map; ADR 0031's evaluation set adds T4's beats, which the scoreboard doesn't grade.
 */
export function nextRaisingStart(run: SessionRun, family: string, runs: readonly SessionRun[], familiesOf: (scenario: string) => readonly string[] = expectedFamilies): number | undefined {
    const end = (run.windowEnd as Date).getTime();
    return runs
        .filter((r) => isFault(r) && r.target === run.target && r.requestId !== run.requestId && raisesBy(r, family, familiesOf))
        .map((r) => (r.windowStart as Date).getTime())
        .filter((t) => t >= end)
        .sort((a, b) => a - b)[0];
}

/** Where the scoreboard's search for a fault's signal of one family ends: TELEMETRY_LAG_MINUTES after its window, or where the next fault that raises it starts. */
export function searchEndOf(run: SessionRun, family: string, runs: readonly SessionRun[], familiesOf: (scenario: string) => readonly string[] = expectedFamilies): number {
    return Math.min((run.windowEnd as Date).getTime() + TELEMETRY_LAG_MINUTES * MIN, nextRaisingStart(run, family, runs, familiesOf) ?? Number.POSITIVE_INFINITY);
}

/** The beat of the Database Agent loop for the fault: its own finding, or, for a plan regression, the beat whose window overlaps it on the same target. */
function agentBeatOf(run: SessionRun, beats: readonly AgentBeat[]): AgentBeat | null {
    const own = beats.find((b) => b.requestId !== "" && b.requestId === run.requestId);
    if (own) return own;
    if (scenarioOf(run) !== "plan-regression") return null;
    const start = run.windowStart?.getTime() ?? 0;
    const end = run.windowEnd?.getTime() ?? 0;
    return beats.find((b) => b.target === run.target && b.windowStart !== null && b.windowEnd !== null && b.windowStart.getTime() < end && b.windowEnd.getTime() > start) ?? null;
}

/** How far around a fault its baseline is read: the analysis notebook reads it from its own window, a session's. */
const BASELINE_REACH_MINUTES = 120;

/** The baseline of a signal on a target: the median of its bins near the fault, outside every window (plus the telemetry's lag) of a fault that raises it. */
function baselineOf(signal: Signal, targetBins: readonly Bin[], hot: ReadonlyArray<{ from: number; to: number }>, near: { from: number; to: number }): number | null {
    const clean = targetBins
        .filter((b) => b.at.getTime() >= near.from && b.at.getTime() < near.to && !hot.some((w) => b.at.getTime() >= w.from && b.at.getTime() < w.to))
        .map(signal.read)
        .filter((v): v is number => v !== null);
    return clean.length >= BASELINE_MIN_BINS ? median(clean) : null;
}

interface Detection {
    family: string;
    signal: Signal;
    bound: Bound;
    baseline: number | null;
    at: Date;
    searchEnd: number;
}

/** The first run of `minBins` bins in a row (one bin apart at most) that meet the bound, from `from` to `to`. */
function firstRun(bins: readonly Bin[], signal: Signal, bound: Bound, from: number, to: number, stepMs: number): Date | null {
    let runStart: Bin | null = null;
    let count = 0;
    let previous: number | null = null;
    for (const b of bins) {
        const t = b.at.getTime();
        if (!inSearch(t, stepMs, from, to)) continue;
        const contiguous = previous === null || t - previous <= stepMs * 1.5;
        if (meets(signal.read(b), bound)) {
            if (!runStart || !contiguous) {
                runStart = b;
                count = 0;
            }
            count++;
            if (count >= bound.minBins) return runStart.at;
        } else {
            runStart = null;
            count = 0;
        }
        previous = t;
    }
    return null;
}

/** What a signal measured from `from` to `to`, in the bins firstRun reads. */
interface LevelSeen {
    peak: number | null;
    peakAt: Date | null;
    /** The bins in the window, and those with a value for the signal. */
    bins: number;
    valued: number;
    /** The bins that met the bound, and the longest run of them in a row (one bin apart at most), as firstRun counts it. */
    atBound: number;
    longest: number;
}

function levelOf(bins: readonly Bin[], signal: Signal, bound: Bound, from: number, to: number, stepMs: number): LevelSeen {
    const seen: LevelSeen = { peak: null, peakAt: null, bins: 0, valued: 0, atBound: 0, longest: 0 };
    let run = 0;
    let previous: number | null = null;
    for (const b of bins) {
        const t = b.at.getTime();
        if (!inSearch(t, stepMs, from, to)) continue;
        const v = signal.read(b);
        seen.bins++;
        if (v !== null) {
            seen.valued++;
            if (seen.peak === null || v > seen.peak) {
                seen.peak = v;
                seen.peakAt = b.at;
            }
        }
        if (meets(v, bound)) {
            run = previous !== null && t - previous <= stepMs * 1.5 ? run + 1 : 1;
            seen.atBound++;
            seen.longest = Math.max(seen.longest, run);
        } else {
            run = 0;
        }
        previous = t;
    }
    return seen;
}

/**
 * The level a signal stayed under and its peak, as text that never writes them alike: as formatLevel writes them, or with
 * more decimals where that rounds the peak to the level (0.999 s under 1 s). Null when they're alike even at 4 decimals.
 */
function levelAndPeak(level: number, peak: number, kind: NumberKind): { level: string; peak: string } | null {
    const texts = { level: formatLevel(level, kind), peak: formatLevel(peak, kind) };
    for (let digits = 1; texts.level === texts.peak; digits++) {
        if (digits > 4) return null;
        texts.level = formatNumberDigits(level, kind, digits);
        texts.peak = formatNumberDigits(peak, kind, digits);
    }
    return texts;
}

/**
 * Why a fault's signal wasn't visible, from what its bins measured, never from its bound alone (F23): "stayed under" only
 * when no bin reached the bound, with the measured peak, written apart from the level; otherwise how many bins reached it,
 * never as many in a row as the rule asks.
 */
function notVisibleNote(signal: Signal, bound: Bound, seen: LevelSeen, until: string, yet: boolean): string {
    const lead = `Not visible${yet ? " yet" : ""}`;
    // The level as boundText writes it, so this note and the bound beside it in a table read alike.
    const level = formatLevel(bound.value, signal.kind);
    if (seen.peak === null || !seen.peakAt) return `${lead}: no bin had a value for ${signal.label} from its injection ${until}.`;
    const at = `at ${formatTimeUtc(seen.peakAt)} UTC`;
    if (seen.atBound === 0) {
        // A strict bound (the floor of 0) reads "at or under", which its peak may equal; "under" never sits beside an equal peak.
        if (bound.strict) return `${lead}: ${signal.label} stayed at or under ${level} ${until}; its peak was ${formatLevel(seen.peak, signal.kind)} ${at}.`;
        const apart = levelAndPeak(bound.value, seen.peak, signal.kind);
        if (!apart) return `${lead}: ${signal.label} stayed under ${level} ${until}; its peak, ${at}, was just under it.`;
        return `${lead}: ${signal.label} stayed under ${apart.level} ${until}; its peak was ${apart.peak} ${at}.`;
    }
    // The peak as its level is written (formatLevel), so a bin at 23.33 % never reads 23.3 % beside a level of 23.32 %.
    const peak = `its peak was ${formatLevel(seen.peak, signal.kind)} ${at}`;
    const reached = bound.strict ? `went above ${level}` : `reached ${level} or more`;
    const blank = seen.bins - seen.valued;
    return `${lead} by its rule: ${signal.label} ${reached} in ${seen.atBound} bin${seen.atBound === 1 ? "" : "s"}, never ${bound.minBins} in a row${blank > 0 ? ` (${blank} of its ${seen.bins} bins had no value)` : ""}, ${until}; ${peak}.`;
}

/** The end of the telemetry that runs on from `from` without a gap of more than one and a half bins. */
function contiguousEnd(bins: readonly Bin[], from: number, stepMs: number): number {
    let end = from;
    for (const b of bins) {
        const t = b.at.getTime();
        if (t < from) continue;
        if (t - end > stepMs * 1.5) break;
        end = t + stepMs;
    }
    return end;
}

interface Recovery {
    at: Date | null;
    /** The telemetry ends, or breaks off, while its last bin is still at the bound. */
    ongoing: boolean;
    /** Its last bins were back under the bound from this time, too few to confirm a recovery before the telemetry ends. */
    backUnder: Date | null;
    /** The telemetry breaks off there (a gap, or a bin without a value), rather than ends. */
    brokeOff: boolean;
    /** The start of its last bin at the bound. */
    lastHot: number;
}

/**
 * The recovery after the signal showed: the first bin after its last bin at the bound (before `to`), with RECOVERED_BINS
 * bins under it in a row, with no gap. When the telemetry ends (or breaks off) first: `ongoing` only if its last bin was
 * still at the bound; if it was already back under, `backUnder`, since too few bins confirm the recovery.
 */
function recoveryOf(bins: readonly Bin[], signal: Signal, bound: Bound, visible: number, to: number, stepMs: number): Recovery {
    const window = bins.filter((b) => b.at.getTime() >= visible && b.at.getTime() < to);
    let lastHot = visible;
    for (const b of window) if (meets(signal.read(b), bound)) lastHot = b.at.getTime();
    const under: Bin[] = [];
    let previous = lastHot;
    const ends = (brokeOff: boolean): Recovery => ({ at: null, ongoing: under.length === 0, backUnder: under[0]?.at ?? null, brokeOff, lastHot });
    for (const b of bins) {
        const t = b.at.getTime();
        if (t <= lastHot) continue;
        if (t - previous > stepMs * 1.5 || signal.read(b) === null) return ends(true);
        if (meets(signal.read(b), bound)) return { at: null, ongoing: false, backUnder: null, brokeOff: false, lastHot };
        under.push(b);
        previous = t;
        if (under.length >= RECOVERED_BINS) return { at: under[0].at, ongoing: false, backUnder: null, brokeOff: false, lastHot };
    }
    return ends(false);
}

const minutesBetween = (a: Date | null, b: Date | null) => (a && b ? Math.max(0, (b.getTime() - a.getTime()) / MIN) : null);

/** Scores one injected fault on a SQL target (T1 to T3) from the bins. */
export function scoreFault(run: SessionRun, planKey: string, ctx: ScoreContext): FaultScore {
    const target = run.target as EstateTarget;
    const scenario = scenarioOf(run);
    const families = expectedFamilies(scenario);
    const beat = agentBeatOf(run, ctx.beats);
    const windowStart = run.windowStart as Date;
    const injectedEnd = run.windowEnd as Date;
    const injectedAt = beat?.regressAt && beat.regressAt >= windowStart && beat.regressAt < injectedEnd ? beat.regressAt : windowStart;
    const incident = ctx.incidents?.find((i) => i.key === `request:${run.requestId}` || i.key === `request:${run.requestId}:${target}`) ?? null;
    const base: Omit<FaultScore, "family" | "signal" | "kind" | "status" | "note"> = {
        key: run.requestId,
        planKey,
        target,
        scenario,
        title: scenarioTitle(scenario),
        injectedAt,
        injectedEnd,
        baseline: null,
        bound: null,
        visibleAt: null,
        peak: null,
        peakAt: null,
        answeredAt: null,
        answer: "",
        recoveredAt: null,
        ongoing: false,
        ttdMin: null,
        ttrMin: null,
        visibleMin: null,
        binMinutes: null,
        incidentKey: incident?.key ?? null,
        notebookVerdict: incident?.verdict ?? "",
        impact: null,
        recoveryNote: "",
        recoveryWord: "",
    };
    const first = signalOf(families[0] ?? "");
    const captured = CAPTURE_SIGNALS[families[0] ?? ""];
    const unmeasured = (status: StatusName, note: string): FaultScore => ({ ...base, family: families[0] ?? "", signal: first?.label ?? captured?.label ?? scenario, kind: first?.kind ?? captured?.kind ?? "decimal", status, note });
    if (target === "T4" && families[0] === "connections") return scoreConnectionSurge(base, ctx.postgres ?? null);
    // T4's and T5's other beats, in Scenario Runs since 2026-12-09 (W2-f): from their Azure Monitor metrics, as the
    // notebook's verdict reads them. A kind whose signal those metrics don't hold is named by its title, never by the first
    // family a keyword in its name gives (the review of 96abcf65: "connection" read as Buffer IO waits).
    if (target === "T4" || target === "T5") return scoreMonitorBeat(base, scenario, ctx);
    if (target !== "T1" && target !== "T2" && target !== "T3") return { ...unmeasured("Not supported", `${target}'s beats show in its Azure Monitor metrics, which the history keeps per capture, not per request.`), signal: scenarioTitle(scenario) };

    const targetBins = ctx.bins.filter((b) => b.target === target).sort((a, b) => a.at.getTime() - b.at.getTime());
    const step = stepAround(targetBins, injectedAt.getTime(), injectedEnd.getTime());
    const stepMs = (step ?? 1) * MIN;
    const baselineBins = step === null ? targetBins : spacedLike(targetBins, step);
    const lagMs = TELEMETRY_LAG_MINUTES * MIN;
    const covered = targetBins.filter((b) => b.at.getTime() + stepMs > injectedAt.getTime() && b.at.getTime() < injectedEnd.getTime() + lagMs);
    if (covered.length === 0) {
        if (incident?.verdict === "Pass") return { ...unmeasured("Pass", "Visible by the notebook's own check of its window; its bins aren't in this view, so its times aren't measured here."), binMinutes: step };
        return { ...unmeasured("Warning", `No telemetry from ${target} covers it in the history: its target may have been stopped, or the history wasn't saved.`), binMinutes: step };
    }

    // Every fault on this target that raises the same signal sets its hot windows: the baseline comes from outside them.
    // Faults that raise it at the same time share its signal; the search stops where the next one after this window starts.
    const faultsHere = ctx.runs.filter((r) => isFault(r) && r.target === target);
    const successorOf = (family: string) => nextRaisingStart(run, family, ctx.runs);
    const near = { from: injectedAt.getTime() - BASELINE_REACH_MINUTES * MIN, to: injectedEnd.getTime() + BASELINE_REACH_MINUTES * MIN };
    const detections: Detection[] = [];
    const measurable: string[] = [];
    for (const family of families) {
        const signal = signalOf(family);
        if (!signal || !covered.some((b) => signal.read(b) !== null)) continue;
        measurable.push(family);
        const hot = faultsHere.filter((r) => raises(r, family)).map((r) => ({ from: (r.windowStart as Date).getTime(), to: (r.windowEnd as Date).getTime() + lagMs }));
        const baseline = baselineOf(signal, baselineBins, hot, near);
        const bound = detectionBound(family, baseline);
        if (!bound) continue;
        const searchEnd = searchEndOf(run, family, ctx.runs);
        const at = firstRun(targetBins, signal, bound, injectedAt.getTime(), searchEnd, stepMs);
        if (at) detections.push({ family, signal, bound, baseline, at, searchEnd });
        else if (!detections.length && family === measurable[0]) detections.push({ family, signal, bound, baseline, at: new Date(Number.NaN), searchEnd });
    }
    const found = detections.filter((d) => Number.isFinite(d.at.getTime())).sort((a, b) => a.at.getTime() - b.at.getTime())[0];
    const chosen = found ?? detections[0];
    if (!chosen) {
        if (families.length === 0) return { ...unmeasured("Not supported", `The notebook doesn't map ${scenario} to a signal it measures.`), binMinutes: step };
        const label = families.map((f) => signalOf(f)?.label ?? f.replace(/_/g, " ")).join(" or ");
        return { ...unmeasured("Not supported", `Its signal (${label}) has no values in ${target}'s telemetry for this window in this view.`), binMinutes: step };
    }

    const { signal, bound, baseline } = chosen;
    // What its signal measured over the window it was looked for in: the bins firstRun read.
    const seen = levelOf(targetBins, signal, bound, injectedAt.getTime(), chosen.searchEnd, stepMs);
    const { peak, peakAt } = seen;

    // The response step, where one exists: the Database Agent beat's run forcing the last good plan, or a reset of the target.
    let answeredAt: Date | null = null;
    let answer = "";
    if (beat?.respondAt) {
        answeredAt = beat.respondAt;
        answer = "The run forced the last good plan (Query Store), the documented response";
    } else {
        const reset = ctx.runs.find((r) => r.profile === "reset" && r.requestedAt !== null && (r.target === target || r.target === "" || r.target === "all") && r.requestedAt >= injectedAt && r.requestedAt.getTime() <= injectedEnd.getTime() + lagMs);
        if (reset?.requestedAt) {
            answeredAt = reset.requestedAt;
            answer = "A reset returned ContosoCare to its seed state";
        }
    }

    const common = {
        ...base,
        family: chosen.family,
        signal: signal.label,
        kind: signal.kind,
        baseline,
        bound,
        peak,
        peakAt,
        answeredAt,
        answer,
        binMinutes: step,
    };
    if (!found) {
        const lastBin = covered[covered.length - 1].at.getTime() + stepMs;
        const yet = lastBin < chosen.searchEnd;
        const capped = chosen.searchEnd < injectedEnd.getTime() + lagMs;
        const until = yet
            ? `until the telemetry ends, ${formatTimeUtc(new Date(lastBin))} UTC`
            : capped
              ? `until the next fault that raises it began, at ${formatTimeUtc(new Date(chosen.searchEnd))} UTC`
              : `until ${formatTimeUtc(new Date(chosen.searchEnd))} UTC, ${TELEMETRY_LAG_MINUTES} minutes after its window`;
        return { ...common, status: "Warning", note: notVisibleNote(signal, bound, seen, until, yet) };
    }

    const nextRaising = successorOf(chosen.family);
    const recoveryEnd = Math.min(injectedEnd.getTime() + RECOVERY_SLACK_MINUTES * MIN, nextRaising ?? Number.POSITIVE_INFINITY);
    const recovery = recoveryOf(targetBins, signal, bound, found.at.getTime(), recoveryEnd, stepMs);
    const telemetryEnd = contiguousEnd(targetBins, found.at.getTime(), stepMs);
    // The telemetry breaks off (a gap, or a bin without a value) right after its last bin at the bound: what's measured ends
    // there, though the telemetry may go on after the hole, so it's never "still visible when the telemetry ends".
    const heldToBreak = recovery.ongoing && recovery.brokeOff;
    const visibleMin = recovery.at
        ? minutesBetween(found.at, recovery.at)
        : heldToBreak
          ? minutesBetween(found.at, new Date(recovery.lastHot + stepMs))
          : recovery.ongoing
            ? minutesBetween(found.at, new Date(telemetryEnd))
            : recovery.backUnder
              ? minutesBetween(found.at, recovery.backUnder)
              : null;
    const how = `${signal.label} ${boundText(bound, signal.kind)} (${bound.basis})${bound.minBins > 1 ? ` for ${bound.minBins} bins in a row` : ""}`;
    const why: keyof typeof NO_RECOVERY | null = recovery.at
        ? null
        : heldToBreak
          ? "brokeOff"
          : recovery.ongoing
            ? "ongoing"
            : recovery.backUnder
              ? "unconfirmed"
              : nextRaising !== undefined && nextRaising < injectedEnd.getTime() + RECOVERY_SLACK_MINUTES * MIN
                ? "next"
                : "late";
    // Back under in its last bins, too few to confirm the recovery: when it went under, measured, never "still visible".
    const recoveryNote = !why
        ? ""
        : why === "unconfirmed" && recovery.backUnder
          ? `Back under its bound at ${formatTimeUtc(recovery.backUnder)} UTC, but its telemetry ${recovery.brokeOff ? "breaks off" : "ends"} before ${RECOVERED_BINS} bins in a row under it.`
          : why === "brokeOff"
            ? `Its telemetry breaks off after ${formatTimeUtc(new Date(recovery.lastHot))} UTC, its last bin at its bound, so its recovery isn't measured.`
            : NO_RECOVERY[why].note;
    return {
        ...common,
        visibleAt: found.at,
        recoveredAt: recovery.at,
        // At its bound when the telemetry ends; one whose telemetry only breaks off isn't known to be (its note says so).
        ongoing: recovery.ongoing && !recovery.brokeOff,
        ttdMin: minutesBetween(injectedAt, found.at),
        ttrMin: recovery.at ? minutesBetween(injectedAt, recovery.at) : null,
        visibleMin,
        status: "Pass",
        note: `Visible: ${how}.${recoveryNote ? ` ${recoveryNote}` : ""}`,
        recoveryNote,
        recoveryWord: why ? NO_RECOVERY[why].word : "",
        // "At least" its visible time when the telemetry ends, or breaks off, while it's at its bound.
        impact: impactOf({ target, family: chosen.family === "deadlock" ? "blocking" : chosen.family, durationMin: visibleMin, ongoing: recovery.ongoing, peak, baseline }),
    };
}

/**
 * T4's connection surge (F34): visible when T4's Connections, Azure Monitor's active_connections (the highest value in each
 * interval of T4's capture, which Database Hub's PostgreSQL dashboard charts), reach the slots clients can use in its
 * window. Never by Failed connections: Azure Monitor didn't count the surge's refused attempts live (2026-11-21). This view
 * reads T4's metrics in its latest capture's window (F35: from every save there), so a surge before it isn't measured here.
 */
function scoreConnectionSurge(base: Omit<FaultScore, "family" | "signal" | "kind" | "status" | "note">, capture: PostgresCapture | null): FaultScore {
    const signal = CAPTURE_SIGNALS.connections;
    const fallback = capture?.intervalMinutes ?? 5;
    const stepMs = fallback * MIN;
    const from = base.injectedAt.getTime();
    const to = base.injectedEnd.getTime();
    const points = postgresSeries(capture, "T4", POSTGRES_METRICS.connections);
    const inWindow = points.filter((p) => p.at.getTime() + spanMinutes(p, fallback) * MIN > from && p.at.getTime() < to);
    // Its points' own interval when saves at different grains meet (F35), the coarsest there; else the capture's step.
    const step = (capture?.saves ?? 1) > 1 && inWindow.length > 0 ? Math.max(...inWindow.map((p) => grainMinutes(p, fallback))) : (capture?.intervalMinutes ?? null);
    const common = { ...base, family: "connections", signal: signal.label, kind: signal.kind, binMinutes: step };
    if (inWindow.length === 0) {
        return { ...common, status: "Not supported", note: "No capture of T4's Azure Monitor metrics in view covers it: this view reads T4's metrics in its latest capture's window, from every save there, and the history keeps them per capture, not per request." };
    }
    const bound: Bound = {
        value: POSTGRES_USABLE_CONNECTIONS,
        strict: false,
        minBins: 1,
        basis: `the slots clients can use: max_connections ${POSTGRES_MAX_CONNECTIONS}, less ${POSTGRES_RESERVED_CONNECTIONS} reserved`,
        short: "the slots clients can use",
    };
    const top = inWindow.reduce((a, p) => (p.value > a.value ? p : a));
    const measured = { ...common, bound, peak: top.value, peakAt: top.at };
    const run = runsAtOrAbove(oneReadingEach(points), bound.value, 1, stepMs).find((r) => r.from.getTime() < to && r.end.getTime() > from);
    if (!run) {
        return {
            ...measured,
            status: "Warning",
            note: `Not visible: ${signal.label} stayed under ${formatLevel(bound.value, signal.kind)} in its window, until ${formatTimeUtc(base.injectedEnd)} UTC; its peak was ${formatLevel(top.value, signal.kind)} at ${formatTimeUtc(top.at)} UTC.`,
        };
    }
    const visibleMin = minutesBetween(run.from, run.to ?? run.end);
    const why: "ongoing" | "brokeOff" | null = run.to ? null : run.ongoing ? "ongoing" : "brokeOff";
    const recoveryNote = !why ? "" : why === "ongoing" ? NO_RECOVERY.ongoing.note : `Its metrics break off after ${formatTimeUtc(run.last)} UTC, its last interval at its bound, so its recovery isn't measured.`;
    return {
        ...measured,
        visibleAt: run.from,
        recoveredAt: run.to,
        ongoing: run.ongoing,
        ttdMin: minutesBetween(base.injectedAt, run.from),
        ttrMin: run.to ? minutesBetween(base.injectedAt, run.to) : null,
        visibleMin,
        status: "Pass",
        note: `Visible: ${signal.label} ${boundText(bound, signal.kind)} (${bound.basis}) in T4's Azure Monitor metrics.${recoveryNote ? ` ${recoveryNote}` : ""}`,
        recoveryNote,
        recoveryWord: why ? NO_RECOVERY[why].word : "",
        impact: impactOf({ target: "T4", family: "connections", durationMin: visibleMin, ongoing: run.ongoing, peak: top.value }),
    };
}

/** Scores every fault of a plan. */
export function scorePlan(plan: Plan, ctx: ScoreContext): FaultScore[] {
    return plan.faults.map((run) => scoreFault(run, plan.key, ctx));
}

/** How long after a T4 or T5 beat's window its signal is looked for: the notebook's verdict's MONITOR_LAG_MINUTES (W2-f). */
export const MONITOR_LAG_MINUTES = 5;

/** A T4 or T5 beat's signal in its Azure Monitor metrics, as the notebook's verdict reads it (MONITOR_BEAT_SIGNALS). */
interface MonitorSignal {
    family: string;
    /** Whose series: T4's, its read replica's, or T5's. */
    series: "T4" | "T4-replica" | "T5";
    metric: string;
    label: string;
    kind: NumberKind;
    level: number;
    /** How many intervals in a row. */
    minPoints: number;
    basis: string;
    short: string;
}

/** Each T4 or T5 scenario its metrics show, by target and scenario; connection-surge's is F34's (scoreConnectionSurge). */
export const MONITOR_SIGNALS: Readonly<Record<string, MonitorSignal>> = {
    "T4|replica-lag": { family: "replica_lag", series: "T4-replica", metric: POSTGRES_METRICS.lag, label: "read replica lag", kind: "seconds", level: REPLICA_LAG_WARNING_SECONDS, minPoints: 1, basis: "the replica lag's warning level, its catch-up after a restart left out", short: "lag warning level" },
    "T4|cpu-pressure": { family: "cpu", series: "T4", metric: POSTGRES_METRICS.cpu, label: "CPU", kind: "percent", level: 80, minPoints: 2, basis: "the notebook's episode level", short: "episode level" },
    "T5|ru-storm": { family: "throttle", series: "T5", metric: COSMOS_METRICS.throttled, label: "throttled requests (429s)", kind: "int", level: 1, minPoints: 1, basis: "a throttled request, a 429, or more", short: "a 429" },
};

/** Whether a T4 or T5 scenario has a signal in its Azure Monitor metrics: the others are Not supported on the scoreboard. */
export function monitorShows(target: string, scenario: string): boolean {
    return (target === "T4" && scenario === "connection-surge") || `${target}|${scenario}` in MONITOR_SIGNALS;
}

/**
 * A T4 or T5 beat (W2-f), from its target's latest Azure Monitor capture, as the notebook's verdict reads it: visible when
 * its signal reaches its level for its intervals in a row between its start and MONITOR_LAG_MINUTES after its window
 * (T4's read replica lag at 60 s, its catch-up after a restart left out; T4's CPU at 80 % for 2 intervals; T5's 429s).
 * Not supported when no capture in view covers it, or for a kind whose signal those metrics don't hold, which the Incident
 * RCA's capture of T4 shows.
 */
function scoreMonitorBeat(base: Omit<FaultScore, "family" | "signal" | "kind" | "status" | "note">, scenario: string, ctx: ScoreContext): FaultScore {
    const spec = MONITOR_SIGNALS[`${base.target}|${scenario}`];
    if (!spec) {
        const what = scenarioTitle(scenario);
        return {
            ...base,
            family: expectedFamilies(scenario)[0] ?? "",
            signal: what,
            kind: "decimal",
            status: "Not supported",
            note: `${base.target}'s Azure Monitor metrics don't hold ${what}'s signal${base.target === "T4" ? `: the Incident RCA's capture of T4 shows it` : ""}.`,
        };
    }
    const owner = spec.series === "T5" ? "T5" : "T4";
    const postgres = ctx.postgres ?? null;
    const cosmos = ctx.cosmos ?? null;
    const capture = spec.series === "T5" ? cosmos : postgres;
    const fallback = capture?.intervalMinutes ?? (spec.series === "T5" ? 1 : 5);
    const stepMs = fallback * MIN;
    type Point = { at: Date; value: number; minutes?: number; grain?: number };
    let points: Point[] = [];
    if (spec.series === "T5") points = cosmos ? oneReadingEach(cosmosSeries(cosmos, spec.metric)) : [];
    else if (postgres) {
        const series = oneReadingEach(postgresSeries(postgres, spec.series, spec.metric));
        // The read replica's catch-up after a restart is never its lag (replicaCatchUp), as the notebook's verdict.
        const caught = new Set(spec.family === "replica_lag" ? replicaCatchUp(postgres, series) : []);
        points = series.filter((p) => !caught.has(p));
    }
    const from = base.injectedAt.getTime();
    const to = base.injectedEnd.getTime() + MONITOR_LAG_MINUTES * MIN;
    const inWindow = points.filter((p) => p.at.getTime() + spanMinutes(p, fallback) * MIN > from && p.at.getTime() < to);
    const step = (capture?.saves ?? 1) > 1 && inWindow.length > 0 ? Math.max(...inWindow.map((p) => grainMinutes(p, fallback))) : (capture?.intervalMinutes ?? null);
    const common = { ...base, family: spec.family, signal: spec.label, kind: spec.kind, binMinutes: step };
    if (inWindow.length === 0) {
        return { ...common, status: "Not supported", note: `No capture of ${owner}'s Azure Monitor metrics in view covers it: this view reads ${owner}'s metrics in its latest capture's window, from every save there, and the history keeps them per capture, not per request.` };
    }
    const bound: Bound = { value: spec.level, strict: false, minBins: spec.minPoints, basis: spec.basis, short: spec.short };
    const top = inWindow.reduce((a, p) => (p.value > a.value ? p : a));
    const measured = { ...common, bound, peak: top.value, peakAt: top.at };
    const run = runsAtOrAbove(points, spec.level, spec.minPoints, stepMs).find((r) => r.from.getTime() < to && r.end.getTime() > from);
    const until = new Date(to);
    if (!run) {
        return {
            ...measured,
            status: "Warning",
            note: `Not visible: ${spec.label} didn't reach ${formatLevel(spec.level, spec.kind)}${spec.minPoints > 1 ? ` for ${spec.minPoints} intervals in a row` : ""} from its injection until ${formatTimeUtc(until)} UTC, ${MONITOR_LAG_MINUTES} minutes after its window; its peak was ${formatLevel(top.value, spec.kind)} at ${formatTimeUtc(top.at)} UTC.`,
        };
    }
    const visibleMin = minutesBetween(run.from, run.to ?? run.end);
    const why: "ongoing" | "brokeOff" | null = run.to ? null : run.ongoing ? "ongoing" : "brokeOff";
    const recoveryNote = !why ? "" : why === "ongoing" ? NO_RECOVERY.ongoing.note : `Its metrics break off after ${formatTimeUtc(run.last)} UTC, its last interval at its bound, so its recovery isn't measured.`;
    // T5's business words take its normalized RU's peak, its 429s, and its requests over the run, as its episodes' do.
    const t5 = spec.series === "T5" && cosmos ? cosmosOver(cosmos, run.from.getTime(), (run.to ?? run.end).getTime()) : null;
    return {
        ...measured,
        visibleAt: run.from,
        recoveredAt: run.to,
        ongoing: run.ongoing,
        ttdMin: minutesBetween(base.injectedAt, run.from),
        ttrMin: run.to ? minutesBetween(base.injectedAt, run.to) : null,
        visibleMin,
        status: "Pass",
        note: `Visible: ${spec.label} ${boundText(bound, spec.kind)} (${spec.basis})${spec.minPoints > 1 ? ` for ${spec.minPoints} intervals in a row` : ""} in ${owner}'s Azure Monitor metrics.${recoveryNote ? ` ${recoveryNote}` : ""}`,
        recoveryNote,
        recoveryWord: why ? NO_RECOVERY[why].word : "",
        impact: impactOf({ target: spec.series === "T4-replica" ? "T4-replica" : base.target, family: spec.family, durationMin: visibleMin, ongoing: run.ongoing, peak: t5 ? t5.peak : top.value, ...(t5 ? { throttled: t5.throttled, requests: t5.requests } : {}) }),
    };
}

/** T5's normalized RU peak, 429s, and requests over some minutes of its capture. */
function cosmosOver(capture: CosmosCapture, from: number, to: number): { peak: number | null; throttled: number; requests: number | null } {
    const within = (metric: string) => oneReadingEach(cosmosSeries(capture, metric)).filter((p) => p.at.getTime() >= from && p.at.getTime() < to);
    const peak = within(COSMOS_METRICS.normalizedRu).reduce<number | null>((a, p) => (a === null || p.value > a ? p.value : a), null);
    const requests = within(COSMOS_METRICS.requests).reduce((a, p) => a + p.value, 0);
    return { peak, throttled: within(COSMOS_METRICS.throttled).reduce((a, p) => a + p.value, 0), requests: requests || null };
}

// ---------- T4 and T5: what their Azure Monitor metrics show ----------

/** A signal episode in T4's or T5's captured metrics. The history doesn't record when their beats were injected. */
export interface MeasuredEpisode {
    key: string;
    target: EstateTarget;
    /** throttle (T5), replica_lag (T4's replica), cpu (T4), or connections (T4's connections at the slots clients can use, F34). */
    family: string;
    signal: string;
    kind: NumberKind;
    visibleAt: Date;
    /** When the signal stopped (T5: the last 429), or null. */
    endAt: Date | null;
    recoveredAt: Date | null;
    ongoing: boolean;
    peak: number | null;
    throttled: number | null;
    requests: number | null;
    visibleMin: number | null;
    note: string;
    impact: Impact;
}

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

function evidenceOf(value: unknown): Record<string, unknown> {
    if (typeof value !== "string" || !value.trim().startsWith("{")) return {};
    try {
        const parsed: unknown = JSON.parse(value);
        return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? (parsed as Record<string, unknown>) : {};
    } catch {
        return {};
    }
}

/**
 * T5's throttling episodes: the notebook's own (cosmosdb.T5.throttle.<time> findings, with their 429s, requests, and
 * recovery), or, without them, the capture's throttled intervals (a 429, or normalized RU at 100 %).
 */
export function cosmosEpisodes(capture: CosmosCapture | null, findingRows: readonly Row[]): MeasuredEpisode[] {
    const out: MeasuredEpisode[] = [];
    const last = capture?.points[capture.points.length - 1] ?? null;
    const lastPoint = last?.at ?? null;
    const step = (last ? spanMinutes(last, capture?.intervalMinutes ?? 1) : (capture?.intervalMinutes ?? 1)) * MIN;
    for (const r of findingRows) {
        const id = typeof r.FindingId === "string" ? r.FindingId : "";
        if (!id.startsWith("cosmosdb.T5.throttle.")) continue;
        const start = toDate(r.WindowStart);
        if (!start) continue;
        const end = toDate(r.WindowEnd);
        const evidence = evidenceOf(r.Evidence);
        // Only the notebook's measured recovery counts: "stopped" says the 429s stopped, not that the account recovered.
        const recovered = toDate(evidence.recoveredAtUtc);
        const ongoing = !recovered && evidence.stopped !== true;
        const throttled = num(evidence.throttled);
        const requests = num(evidence.requests);
        const peak = num(evidence.peakNormalizedRuPercent);
        const until = recovered ?? (ongoing ? lastPoint : end);
        const visibleMin = until ? minutesBetween(start, until) : null;
        out.push({
            key: id,
            target: "T5",
            family: "throttle",
            signal: "normalized RU and 429s",
            kind: "percent",
            visibleAt: start,
            endAt: end,
            recoveredAt: recovered,
            ongoing,
            peak,
            throttled,
            requests,
            visibleMin,
            note: recovered ? `Recovered: normalized RU under 100 % with no 429s from ${formatTimeUtc(recovered)} UTC.` : ongoing ? "Still throttled at the capture's end." : "The 429s stopped; its recovery isn't in the capture.",
            impact: impactOf({ target: "T5", family: "throttle", durationMin: visibleMin, ongoing, peak, throttled, requests }),
        });
    }
    if (out.length > 0 || !capture) return out.sort((a, b) => a.visibleAt.getTime() - b.visibleAt.getTime());
    const sum = (metric: string, from: number, to: number) =>
        cosmosSeries(capture, metric)
            .filter((p) => p.at.getTime() >= from && p.at.getTime() < to)
            .reduce((a, p) => a + p.value, 0);
    for (const run of throttledRuns(capture)) {
        const from = run.from.getTime();
        const to = run.to.getTime();
        const peak = cosmosSeries(capture, COSMOS_METRICS.normalizedRu)
            .filter((p) => p.at.getTime() >= from && p.at.getTime() < to)
            .reduce<number | null>((a, p) => (a === null || p.value > a ? p.value : a), null);
        const ongoing = lastPoint !== null && to > lastPoint.getTime() + step / 2;
        const recovered = ongoing ? null : run.to;
        const visibleMin = minutesBetween(run.from, recovered ?? lastPoint);
        const throttled = sum(COSMOS_METRICS.throttled, from, to);
        const requests = sum(COSMOS_METRICS.requests, from, to);
        out.push({
            key: `cosmos:${run.from.toISOString()}`,
            target: "T5",
            family: "throttle",
            signal: "normalized RU and 429s",
            kind: "percent",
            visibleAt: run.from,
            endAt: run.to,
            recoveredAt: recovered,
            ongoing,
            peak,
            throttled,
            requests: requests || null,
            visibleMin,
            note: recovered ? `Recovered from ${formatTimeUtc(recovered)} UTC.` : "Still throttled at the capture's end.",
            impact: impactOf({ target: "T5", family: "throttle", durationMin: visibleMin, ongoing, peak, throttled, requests: requests || null }),
        });
    }
    return out;
}

interface LevelRun {
    from: Date;
    /** The first point back under the level: its recovery; null when the capture ends or breaks off first. */
    to: Date | null;
    /** Its last point at the level, plus one interval: where the run is known to end. */
    end: Date;
    /** Its last point at the level. */
    last: Date;
    /** True only when the capture ends while it's at the level; a run the metrics break off from has no known recovery. */
    ongoing: boolean;
    peak: number;
}

/** Runs of points at or above a level (one interval apart at most), by each point's own interval when it has one (F35): its save's step for the gap, its span for its end. */
function runsAtOrAbove(points: ReadonlyArray<{ at: Date; value: number; minutes?: number; grain?: number }>, level: number, minPoints: number, stepMs: number): LevelRun[] {
    const out: LevelRun[] = [];
    let run: Array<{ at: Date; value: number; minutes?: number; grain?: number }> = [];
    const close = (next: { at: Date } | null, ongoing: boolean) => {
        if (run.length >= minPoints) {
            const last = run[run.length - 1];
            out.push({ from: run[0].at, to: next ? next.at : null, end: next ? next.at : new Date(last.at.getTime() + spanMinutes(last, stepMs / MIN) * MIN), last: last.at, ongoing, peak: Math.max(...run.map((p) => p.value)) });
        }
        run = [];
    };
    for (const p of points) {
        const previous = run[run.length - 1];
        const gap = previous !== undefined && p.at.getTime() - previous.at.getTime() > grainMinutes(previous, stepMs / MIN) * MIN * 1.5;
        if (gap) close(null, false);
        if (p.value >= level) run.push(p);
        else close(p, false);
    }
    close(null, true);
    return out;
}

/** T4's episodes: its read replica's lag at or above 60 s (its catch-up after a restart left out), its CPU at 80 % or more for 2 intervals, and its connections at the slots clients can use, connection-surge's signal (F34). */
export function postgresEpisodes(capture: PostgresCapture | null): MeasuredEpisode[] {
    if (!capture) return [];
    const stepMs = (capture.intervalMinutes ?? 5) * MIN;
    const out: MeasuredEpisode[] = [];
    const episode = (target: EstateTarget, family: string, signal: string, kind: NumberKind, level: string, run: LevelRun): MeasuredEpisode => {
        const visibleMin = minutesBetween(run.from, run.to ?? run.end);
        const brokeOff = `Its metrics break off after ${formatTimeUtc(run.last)} UTC, so its recovery isn't in the capture.`;
        return {
            key: `postgres:${family}:${run.from.toISOString()}`,
            target,
            family,
            signal,
            kind,
            visibleAt: run.from,
            endAt: run.to ?? (run.ongoing ? null : run.end),
            recoveredAt: run.to,
            ongoing: run.ongoing,
            peak: run.peak,
            throttled: null,
            requests: null,
            visibleMin,
            note: run.to ? `Back under ${level} at ${formatTimeUtc(run.to)} UTC.` : run.ongoing ? `Still at ${level} or more at the capture's end.` : brokeOff,
            impact: impactOf({ target, family, durationMin: visibleMin, ongoing: run.ongoing, peak: run.peak }),
        };
    };
    const lag = oneReadingEach(postgresSeries(capture, "T4-replica", POSTGRES_METRICS.lag));
    const caught = new Set(replicaCatchUp(capture, lag));
    const replayed = lag.filter((p) => !caught.has(p));
    for (const run of runsAtOrAbove(replayed, REPLICA_LAG_WARNING_SECONDS, 1, stepMs)) out.push(episode("T4-replica", "replica_lag", "read replica lag", "seconds", `${REPLICA_LAG_WARNING_SECONDS} s`, run));
    const cpu = oneReadingEach(postgresSeries(capture, "T4", POSTGRES_METRICS.cpu));
    for (const run of runsAtOrAbove(cpu, 80, 2, stepMs)) out.push(episode("T4", "cpu", "CPU", "percent", "80 %", run));
    // A session's connection surges (F34), by T4's connections at the slots clients can use, never by its failed connections,
    // which didn't count the surge's refused attempts live. A surge the plan records is scored there instead (episodesIn).
    const connections = oneReadingEach(postgresSeries(capture, "T4", POSTGRES_METRICS.connections));
    for (const run of runsAtOrAbove(connections, POSTGRES_USABLE_CONNECTIONS, 1, stepMs)) out.push(episode("T4", "connections", CAPTURE_SIGNALS.connections.label, "int", `${POSTGRES_USABLE_CONNECTIONS} connections`, run));
    return out.sort((a, b) => a.visibleAt.getTime() - b.visibleAt.getTime());
}

/**
 * The episodes that overlap a plan's window (T4's and T5's captures cover the latest session they were saved with). One
 * that a recorded T4 or T5 beat of the plan accounts for, a fault of the same target's signal over the same minutes, is
 * scored there (scoreConnectionSurge, scoreMonitorBeat: W2-f), so it isn't listed twice; a session saved before 2026-12-09
 * recorded none of T4's and T5's beats, so its episodes all show here.
 */
export function episodesIn(episodes: readonly MeasuredEpisode[], plan: Pick<Plan, "start" | "end"> & Partial<Pick<Plan, "faults">>): MeasuredEpisode[] {
    const from = plan.start.getTime();
    const to = plan.end.getTime() + TELEMETRY_LAG_MINUTES * MIN;
    const endOf = (e: MeasuredEpisode) => (e.recoveredAt ?? e.endAt ?? (e.ongoing ? new Date(8.64e15) : e.visibleAt)).getTime();
    // Each recorded beat whose signal an episode can be: its episode's target and family, over its window and the lag after it.
    const signals = (plan.faults ?? []).flatMap((r) => {
        if (r.windowStart === null || r.windowEnd === null) return [];
        const scenario = scenarioOf(r);
        const spec = r.target === "T4" && scenario === "connection-surge" ? { series: "T4", family: "connections" } : MONITOR_SIGNALS[`${r.target}|${scenario}`];
        return spec ? [{ target: spec.series, family: spec.family, from: (r.windowStart as Date).getTime(), to: (r.windowEnd as Date).getTime() + (spec.family === "connections" ? 0 : MONITOR_LAG_MINUTES * MIN) }] : [];
    });
    const scored = (e: MeasuredEpisode) => signals.some((s) => e.target === s.target && e.family === s.family && e.visibleAt.getTime() < s.to && endOf(e) > s.from);
    return episodes.filter((e) => e.visibleAt.getTime() < to && (e.recoveredAt ?? e.endAt ?? e.visibleAt).getTime() >= from && !scored(e));
}

// ---------- Summaries and aggregates ----------

export interface PlanSummary {
    faults: number;
    visible: number;
    notVisible: number;
    unmeasured: number;
    answered: number;
    recovered: number;
    ttdMedian: number | null;
    ttrMedian: number | null;
}

export function summarize(scores: readonly FaultScore[]): PlanSummary {
    const ttd = scores.map((s) => s.ttdMin).filter((v): v is number => v !== null);
    const ttr = scores.map((s) => s.ttrMin).filter((v): v is number => v !== null);
    return {
        faults: scores.length,
        visible: scores.filter((s) => s.status === "Pass").length,
        notVisible: scores.filter((s) => s.status === "Warning").length,
        unmeasured: scores.filter((s) => s.status === "Not supported").length,
        answered: scores.filter((s) => s.answeredAt !== null).length,
        recovered: scores.filter((s) => s.recoveredAt !== null).length,
        ttdMedian: median(ttd),
        ttrMedian: median(ttr),
    };
}

export interface Aggregate {
    key: string;
    label: string;
    faults: number;
    visible: number;
    ttdMedian: number | null;
    ttdN: number;
    ttrMedian: number | null;
    ttrN: number;
}

/** Times to signal and recover per engine (SQL Server, Azure SQL Database, ...) or per fault type, with how many faults each median rests on. */
export function aggregate(scores: readonly FaultScore[], by: "engine" | "type"): Aggregate[] {
    const groups = new Map<string, { label: string; items: FaultScore[] }>();
    for (const s of scores) {
        const key = by === "engine" ? engineOf(s.target).id : s.scenario;
        const label = by === "engine" ? engineOf(s.target).label : s.title;
        const group = groups.get(key) ?? { label, items: [] };
        group.items.push(s);
        groups.set(key, group);
    }
    return [...groups.entries()]
        .map(([key, { label, items }]) => {
            const ttd = items.map((s) => s.ttdMin).filter((v): v is number => v !== null);
            const ttr = items.map((s) => s.ttrMin).filter((v): v is number => v !== null);
            return { key, label, faults: items.length, visible: items.filter((s) => s.status === "Pass").length, ttdMedian: median(ttd), ttdN: ttd.length, ttrMedian: median(ttr), ttrN: ttr.length };
        })
        .sort((a, b) => b.faults - a.faults || a.label.localeCompare(b.label));
}

// ---------- The plan's events, for the ribbon and the replay ----------

export type PlanEventKind = "injected" | "visible" | "answered" | "recovered";

export interface PlanEvent {
    at: Date;
    kind: PlanEventKind;
    target: EstateTarget;
    /** The fault's or episode's key. */
    ref: string;
    label: string;
    /** When it's told, if not at `at`: a signal shows at its bin's start, which can be before its fault's injection in that bin. */
    orderAt?: Date;
}

export const EVENT_LABEL: Record<PlanEventKind, string> = { injected: "Injected", visible: "Signal visible", answered: "Answered", recovered: "Recovered" };

const KIND_ORDER: Record<PlanEventKind, number> = { injected: 0, visible: 1, answered: 2, recovered: 3 };

/**
 * The order moments are told in: by the minute, and within a minute as they happen to a fault: injected, signal visible,
 * answered, recovered. A fault's later moments are never told before its injection (`orderAt`).
 */
export function comparePlanEvents(a: Pick<PlanEvent, "at" | "kind" | "orderAt">, b: Pick<PlanEvent, "at" | "kind" | "orderAt">): number {
    const ta = (a.orderAt ?? a.at).getTime();
    const tb = (b.orderAt ?? b.at).getTime();
    return Math.floor(ta / MIN) - Math.floor(tb / MIN) || KIND_ORDER[a.kind] - KIND_ORDER[b.kind] || ta - tb;
}

/** Every fault's and episode's moments, in the order they happened (comparePlanEvents). */
export function planEvents(scores: readonly FaultScore[], episodes: readonly MeasuredEpisode[] = []): PlanEvent[] {
    const out: PlanEvent[] = [];
    for (const s of scores) {
        const after = (at: Date) => (at.getTime() < s.injectedAt.getTime() ? { orderAt: s.injectedAt } : {});
        out.push({ at: s.injectedAt, kind: "injected", target: s.target, ref: s.key, label: `${s.title} on ${s.target}` });
        if (s.visibleAt) out.push({ at: s.visibleAt, kind: "visible", target: s.target, ref: s.key, label: `${s.target} ${s.signal}`, ...after(s.visibleAt) });
        if (s.answeredAt) out.push({ at: s.answeredAt, kind: "answered", target: s.target, ref: s.key, label: s.answer, ...after(s.answeredAt) });
        if (s.recoveredAt) out.push({ at: s.recoveredAt, kind: "recovered", target: s.target, ref: s.key, label: `${s.target} back under its bound`, ...after(s.recoveredAt) });
    }
    for (const e of episodes) {
        out.push({ at: e.visibleAt, kind: "visible", target: e.target, ref: e.key, label: `${e.target} ${e.signal}` });
        if (e.recoveredAt) out.push({ at: e.recoveredAt, kind: "recovered", target: e.target, ref: e.key, label: `${e.target} recovered` });
    }
    return out.sort(comparePlanEvents);
}

/** The next fault to be injected after `at`, and in how many minutes: the replay's countdown. */
export function nextInjection(scores: readonly FaultScore[], at: Date): { score: FaultScore; inMin: number } | null {
    const next = [...scores].filter((s) => s.injectedAt.getTime() > at.getTime()).sort((a, b) => a.injectedAt.getTime() - b.injectedAt.getTime())[0];
    return next ? { score: next, inMin: (next.injectedAt.getTime() - at.getTime()) / MIN } : null;
}

export type TargetState = "calm" | "injected" | "visible" | "answered";

/** What a target is going through at a moment: a fault running whose signal hasn't shown, a visible signal, or one answered and not yet recovered. */
export function stateAt(scores: readonly FaultScore[], episodes: readonly MeasuredEpisode[], target: EstateTarget, at: Date): TargetState {
    const t = at.getTime();
    let state: TargetState = "calm";
    const rank: Record<TargetState, number> = { calm: 0, injected: 1, answered: 2, visible: 3 };
    const raise = (next: TargetState) => {
        if (rank[next] > rank[state]) state = next;
    };
    for (const s of scores) {
        if (s.target !== target) continue;
        const end = (s.recoveredAt ?? (s.visibleAt ? new Date(s.injectedEnd.getTime() + TELEMETRY_LAG_MINUTES * MIN) : s.injectedEnd)).getTime();
        if (t < s.injectedAt.getTime() || t >= end) continue;
        if (s.answeredAt && t >= s.answeredAt.getTime()) raise("answered");
        else if (s.visibleAt && t >= s.visibleAt.getTime()) raise("visible");
        else raise("injected");
    }
    for (const e of episodes) {
        if (e.target !== target) continue;
        const end = (e.recoveredAt ?? e.endAt ?? e.visibleAt).getTime();
        if (t >= e.visibleAt.getTime() && t < end) raise("visible");
    }
    return state;
}

/** A duration for a table cell: "≤ 1 min" inside the first bin, else whole minutes. */
export function minutesText(minutes: number | null, binMinutes: number | null = null): string {
    if (minutes === null) return "–";
    if (binMinutes !== null && minutes < binMinutes) return `≤ ${binMinutes} min`;
    if (minutes < 1) return "< 1 min";
    return `${Math.round(minutes)} min`;
}
