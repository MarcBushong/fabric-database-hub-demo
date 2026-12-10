// The executive view (W2-c, ADR 0030's amendment of 2026-12-09, Wave 2's views): a session in plain words. What it
// measures comes from the evidence alone: each service's minutes from its telemetry and Azure Monitor metrics, and the
// blind investigation's incidents (find_incidents, as the postmortem's Cause reads them). What it grades sits apart, in
// its own labeled band, from the scoreboard's own scores: nothing here but gradedBand reads the answer key.

import { spanMinutes, type Bin, type CosmosCapture, type PostgresCapture } from "@/data/model";
import type { InvestigationResult } from "@/rca/types";
import { businessWhat, serviceOf } from "./business";
import { formatDayUtc, formatDuration, formatTimeUtc, percent } from "./format";
import { summarize, type FaultScore, type PlanSummary } from "./scoreboard";
import { isEstateTarget, type EstateTarget } from "./view-state";

const MIN = 60_000;
/** The longest stretch a strip draws minute by minute: two days, past any session's hard maximum. */
const MAX_STRIP_MINUTES = 2 * 24 * 60;

/** One incident the blind detector found in the session's minutes. */
export interface BlindIncident {
    key: string;
    target: EstateTarget;
    family: string;
    /** What the signal is, in words: "CPU", "blocked processes". */
    signal: string;
    /** Its peak, as the investigation writes it: "92 %". */
    peak: string;
    start: Date;
    /** Its first sample back under its level; null when it was still on, or its data ended first. */
    end: Date | null;
    /** Where it was seen: the RCA capture, Database Hub's telemetry, or Azure Monitor. */
    source: string;
}

/** find_incidents' episodes on the demo's targets, oldest first. */
export function toBlindIncidents(found: Pick<InvestigationResult, "episodes">): BlindIncident[] {
    const out: BlindIncident[] = [];
    for (const e of found.episodes) {
        const start = new Date(e.start);
        if (!isEstateTarget(e.target) || !Number.isFinite(start.getTime())) continue;
        const end = e.end ? new Date(e.end) : null;
        out.push({ key: e.key, target: e.target, family: e.family, signal: e.signal, peak: e.peak, start, end: end && Number.isFinite(end.getTime()) ? end : null, source: e.source });
    }
    return out.sort((a, b) => a.start.getTime() - b.start.getTime() || a.target.localeCompare(b.target));
}

/** A stretch with a sample of a target's telemetry or metrics, in epoch milliseconds. */
export interface Covered {
    target: EstateTarget;
    from: number;
    to: number;
}

function medianGap(times: readonly number[]): number | null {
    const gaps = times
        .slice(1)
        .map((t, i) => t - times[i])
        .filter((g) => g > 0)
        .sort((a, b) => a - b);
    if (gaps.length === 0) return null;
    const mid = Math.floor(gaps.length / 2);
    return gaps.length % 2 ? gaps[mid] : (gaps[mid - 1] + gaps[mid]) / 2;
}

/**
 * Where each target has a sample between `from` and `to`: T1 to T3's bins, each over its series' step around these
 * minutes (the history bins by 1, 5, or 15 minutes), and T4's, its read replica's, and T5's Azure Monitor points, each
 * over its own span. A minute with none of them has no data, which the strip says, never as healthy.
 */
export function coverageOf(input: { bins: ReadonlyArray<Pick<Bin, "at" | "target">>; postgres: PostgresCapture | null; cosmos: CosmosCapture | null }, from: Date, to: Date): Covered[] {
    const lo = from.getTime() - 60 * MIN;
    const hi = to.getTime() + 60 * MIN;
    const out: Covered[] = [];
    const byTarget = new Map<EstateTarget, number[]>();
    for (const b of input.bins) {
        const t = b.at.getTime();
        if (t < lo || t > hi) continue;
        const list = byTarget.get(b.target) ?? [];
        list.push(t);
        byTarget.set(b.target, list);
    }
    for (const [target, times] of byTarget) {
        const sorted = [...new Set(times)].sort((a, b) => a - b);
        const step = medianGap(sorted) ?? MIN;
        for (const t of sorted) out.push({ target, from: t, to: t + step });
    }
    const fallbackPg = input.postgres?.intervalMinutes ?? 1;
    for (const p of input.postgres?.points ?? []) {
        const t = p.at.getTime();
        if (t >= lo && t <= hi) out.push({ target: p.target, from: t, to: t + spanMinutes(p, fallbackPg) * MIN });
    }
    const fallbackCosmos = input.cosmos?.intervalMinutes ?? 1;
    for (const p of input.cosmos?.points ?? []) {
        const t = p.at.getTime();
        if (t >= lo && t <= hi) out.push({ target: "T5", from: t, to: t + spanMinutes(p, fallbackCosmos) * MIN });
    }
    return out;
}

export type MinuteState = "healthy" | "incident" | "nodata";

/** A stretch of a strip in one state. */
export interface Segment {
    state: MinuteState;
    from: Date;
    to: Date;
    minutes: number;
}

/** A service over the session's minutes, from the evidence alone. */
export interface ServiceHealth {
    target: EstateTarget;
    service: string;
    what: string;
    segments: Segment[];
    healthyMin: number;
    incidentMin: number;
    noDataMin: number;
    /** Its measured minutes without an incident, of all its measured minutes; null with none measured. */
    healthyShare: number | null;
    /** Its incidents in these minutes. */
    incidents: number;
}

/**
 * Each service's minutes from `from` to `to`: an incident's minutes (the blind detector's, from its start to its end, or
 * while its data lasts when it has no end), then the minutes with a sample (healthy), then the rest (no data). Its share
 * is of the minutes measured, so a stretch without data never counts as healthy, nor as an incident.
 */
export function serviceHealth(targets: readonly EstateTarget[], incidents: readonly BlindIncident[], coverage: readonly Covered[], from: Date, to: Date): ServiceHealth[] {
    const start = Math.floor(from.getTime() / MIN) * MIN;
    const cells = Math.max(0, Math.min(MAX_STRIP_MINUTES, Math.ceil((to.getTime() - start) / MIN)));
    const cellOf = (t: number) => Math.floor((t - start) / MIN);
    return targets.map((target) => {
        const covered = new Uint8Array(cells);
        const state: MinuteState[] = new Array<MinuteState>(cells).fill("nodata");
        for (const c of coverage) {
            if (c.target !== target) continue;
            const first = Math.max(0, cellOf(c.from));
            const last = Math.min(cells - 1, Math.ceil((c.to - start) / MIN) - 1);
            for (let i = first; i <= last; i++) covered[i] = 1;
        }
        for (let i = 0; i < cells; i++) if (covered[i]) state[i] = "healthy";
        const mine = incidents.filter((e) => e.target === target);
        for (const e of mine) {
            const first = Math.max(0, cellOf(e.start.getTime()));
            const last = e.end ? Math.min(cells - 1, Math.ceil((e.end.getTime() - start) / MIN) - 1) : cells - 1;
            for (let i = first; i <= last; i++) {
                // Without an end, it lasts as long as its data does: past that, the minutes have no data.
                if (e.end || covered[i]) state[i] = "incident";
            }
        }
        const segments: Segment[] = [];
        for (let i = 0; i < cells; i++) {
            const previous = segments[segments.length - 1];
            if (previous && previous.state === state[i]) {
                previous.minutes++;
                previous.to = new Date(start + (i + 1) * MIN);
            } else {
                segments.push({ state: state[i], from: new Date(start + i * MIN), to: new Date(start + (i + 1) * MIN), minutes: 1 });
            }
        }
        const count = (s: MinuteState) => state.filter((x) => x === s).length;
        const healthyMin = count("healthy");
        const incidentMin = count("incident");
        const measured = healthyMin + incidentMin;
        const info = serviceOf(target);
        return {
            target,
            service: info?.service ?? target,
            what: info?.what ?? "",
            segments,
            healthyMin,
            incidentMin,
            noDataMin: count("nodata"),
            healthyShare: measured > 0 ? healthyMin / measured : null,
            incidents: mine.length,
        };
    });
}

/** One incident, in business words. */
export interface IncidentLine {
    incident: BlindIncident;
    service: string;
    /** Its first sample at its level to its first sample back under, in minutes; null when it wasn't back under. */
    clearedMin: number | null;
    /** Without an end: from its start to the end of the minutes read, a minimum. */
    atLeastMin: number | null;
    /** "Scheduling: under heavy load, cleared in 23 min". */
    headline: string;
    /** "CPU, peak 92 %". */
    evidence: string;
}

export function incidentLines(incidents: readonly BlindIncident[], readTo: Date): IncidentLine[] {
    return incidents.map((incident) => {
        const service = serviceOf(incident.target)?.service ?? incident.target;
        const cleared = incident.end ? Math.max(0, (incident.end.getTime() - incident.start.getTime()) / MIN) : null;
        const atLeast = cleared === null ? Math.max(0, (readTo.getTime() - incident.start.getTime()) / MIN) : null;
        const how = cleared !== null ? `cleared in ${formatDuration(Math.max(1, cleared))}` : `still on when the minutes read end, after at least ${formatDuration(Math.max(1, atLeast ?? 0))}`;
        return {
            incident,
            service,
            clearedMin: cleared,
            atLeastMin: atLeast,
            headline: `${service}: ${businessWhat(incident.family)}, ${how}`,
            evidence: `${incident.signal}, peak ${incident.peak}`,
        };
    });
}

/** The longest incidents first: one still on counts at least its minutes so far. */
export function longestIncidents(lines: readonly IncidentLine[], n = 3): IncidentLine[] {
    const length = (l: IncidentLine) => l.clearedMin ?? l.atLeastMin ?? 0;
    return [...lines].sort((a, b) => length(b) - length(a) || a.incident.start.getTime() - b.incident.start.getTime()).slice(0, n);
}

/** What the investigation of the session's minutes gave: its incidents, or why it has none. */
export type Investigation =
    | { state: "done"; incidents: BlindIncident[]; none?: string; notCaptured: string[] }
    | { state: "loading" }
    | { state: "off"; reason: string }
    | { state: "error"; reason: string };

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
const possessive = (name: string) => (name.endsWith("s") ? `${name}'` : `${name}'s`);

/**
 * The page's first lines: "ContosoCare's 6 services ran 90 minutes on 17 Nov. The investigation found 9 incidents from the
 * evidence alone; the longest, Scheduling's, cleared in 23 minutes."
 */
export function headlineOf(input: { services: number; start: Date; end: Date; investigation: Investigation; readTo: Date }): string {
    const minutes = Math.max(1, Math.round((input.end.getTime() - input.start.getTime()) / MIN));
    const ran = `ContosoCare's ${plural(input.services, "service")} ran ${formatDuration(minutes)} on ${formatDayUtc(input.start)}, from ${formatTimeUtc(input.start)} UTC.`;
    const inv = input.investigation;
    if (inv.state === "loading") return `${ran} The investigation of its minutes is running.`;
    if (inv.state === "off") return `${ran} Its incidents aren't investigated: ${inv.reason}`;
    if (inv.state === "error") return `${ran} Its incidents couldn't be investigated: ${inv.reason}`;
    if (inv.incidents.length === 0) return `${ran} The investigation found no incident from the evidence alone.`;
    const [longest] = longestIncidents(incidentLines(inv.incidents, input.readTo), 1);
    const whose = possessive(longest.service);
    const how =
        longest.clearedMin !== null
            ? `cleared in ${formatDuration(Math.max(1, longest.clearedMin))}`
            : `was still on when the minutes read end, after at least ${formatDuration(Math.max(1, longest.atLeastMin ?? 0))}`;
    return `${ran} The investigation found ${plural(inv.incidents.length, "incident")} from the evidence alone; the longest, ${whose}, ${how}.`;
}

export const STATE_GLYPH: Record<MinuteState, string> = { healthy: "✓", incident: "▲", nodata: "○" };
export const STATE_WORD: Record<MinuteState, string> = { healthy: "Healthy", incident: "Incident", nodata: "No data" };

/** A service's share in words: "✓ 92 % healthy · ▲ 1 incident, 7 min · ○ no data 12 min". */
export function shareText(s: ServiceHealth): string {
    if (s.healthyShare === null) return `${STATE_GLYPH.nodata} No data in these minutes`;
    const parts = [`${STATE_GLYPH.healthy} ${percent(s.healthyShare)} healthy`];
    if (s.incidents > 0) parts.push(`${STATE_GLYPH.incident} ${plural(s.incidents, "incident")}, ${formatDuration(s.incidentMin)}`);
    if (s.noDataMin > 0) parts.push(`${STATE_GLYPH.nodata} no data ${formatDuration(s.noDataMin)}`);
    return parts.join(" · ");
}

/** What the investigation says instead of incidents: still running, not run, or failed; null with incidents to show. */
export function investigationNote(inv: Investigation): string | null {
    if (inv.state === "loading") return "Investigating the session's minutes from the evidence alone…";
    if (inv.state === "off") return `The incidents aren't investigated: ${inv.reason}`;
    if (inv.state === "error") return `The incidents couldn't be investigated: ${inv.reason}`;
    if (inv.incidents.length === 0) return inv.none ?? "The investigation found no incident in these minutes.";
    return null;
}

/** The band graded against the answer key: the scoreboard's own scores, its misses, and what the evidence can't show. */
export interface GradedBand {
    summary: PlanSummary;
    /** The faults the evidence can show: all but the Not supported ones. */
    gradable: number;
    misses: Array<{ key: string; text: string }>;
    notInEvidence: Array<{ key: string; text: string }>;
}

const faultText = (s: FaultScore) => `${s.title} on ${serviceOf(s.target)?.service ?? s.target} (${s.target}), from ${formatTimeUtc(s.injectedAt)} UTC`;

export function gradedBand(scores: readonly FaultScore[]): GradedBand {
    const summary = summarize(scores);
    return {
        summary,
        gradable: summary.faults - summary.unmeasured,
        misses: scores.filter((s) => s.status === "Warning").map((s) => ({ key: s.key, text: `${faultText(s)}: ${s.note}` })),
        notInEvidence: scores.filter((s) => s.status === "Not supported").map((s) => ({ key: s.key, text: `${faultText(s)}: ${s.note}` })),
    };
}
