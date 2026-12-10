// The incident log in the app (ADR 0032, W2-b): its three functions over the app's Rayfin client (incidentLogRead,
// incidentLogEntry, and incidentLogWrite, in rayfin/functions/src/incident-log.ts), one read shared for a minute by the
// Incident log page, Root cause, the postmortem, and Ask's read_incident_log, and what the app takes from a detected
// incident. The function checks every caller and every change: nothing here decides who may read or write. Type-only
// imports from the functions' code, so the app's main chunk doesn't grow.

import type { EntryDetail, EntryView, IncidentStatus, LogChangeRequest, LogEntryAnswer, LogReadAnswer, LogWriteAnswer } from "../../rayfin/functions/src/incident-log-core";

export type { EntryDetail, EntryView, IncidentStatus, LogChangeRequest, LogEntryAnswer, LogReadAnswer, LogWriteAnswer };

/** The incident log's functions' schema, for `client.functions` (the shared functions project registers them in incident-log.ts). */
export type IncidentLogFunctionsSchema = {
    incidentLogRead: { input: void; output: LogReadAnswer };
    incidentLogEntry: { input: { entryId: string }; output: LogEntryAnswer };
    incidentLogWrite: { input: { change: LogChangeRequest }; output: LogWriteAnswer };
};

export interface IncidentLogApi {
    /** The log's entries: the same read for a minute, unless fresh. */
    read(options?: { fresh?: boolean }): Promise<LogReadAnswer>;
    /** One entry, with all its notes and every change. */
    entry(entryId: string): Promise<LogEntryAnswer>;
    /** A new entry, or a change to one: the function keeps it for an operator, or says why not. */
    write(change: LogChangeRequest): Promise<LogWriteAnswer>;
}

/** How long the app waits for one of the log's functions, and keeps a read. */
export const LOG_TIMEOUT_MS = 60_000;
export const READ_KEPT_MS = 60_000;

/** The log's functions didn't answer: `missing` when this deployment doesn't have them. */
export class LogUnreachable extends Error {
    missing: boolean;
    constructor(message: string, missing: boolean) {
        super(message);
        this.name = "LogUnreachable";
        this.missing = missing;
    }
}

export const LOG_MISSING = "This app's deployment doesn't have the incident log's functions yet: the next ./scripts/deploy.ps1 adds them.";

type Invoke = (input?: unknown, options?: { timeoutMs?: number }) => Promise<unknown>;

function functionOf(client: unknown, name: keyof IncidentLogFunctionsSchema): Invoke | null {
    try {
        const fn = (client as { functions?: Record<string, { invoke?: Invoke } | undefined> }).functions?.[name];
        return fn && typeof fn.invoke === "function" ? fn.invoke.bind(fn) : null;
    } catch {
        return null;
    }
}

const why = (err: unknown) => (err instanceof Error ? err.message.slice(0, 200) : "no answer");

/** The log's API over the app's Rayfin client; its calls reject with LogUnreachable when a function isn't there or doesn't answer. */
export function functionsIncidentLogApi(client: unknown, now: () => number = Date.now): IncidentLogApi {
    const call = async <T>(name: keyof IncidentLogFunctionsSchema, input?: unknown): Promise<T> => {
        const invoke = functionOf(client, name);
        if (!invoke) throw new LogUnreachable(LOG_MISSING, true);
        let answer: unknown;
        try {
            const raw = await invoke(input, { timeoutMs: LOG_TIMEOUT_MS });
            answer = typeof raw === "string" ? (JSON.parse(raw) as unknown) : raw;
        } catch (err) {
            throw new LogUnreachable(`The incident log didn't answer just now (${why(err)}).`, false);
        }
        if (!answer || typeof answer !== "object") throw new LogUnreachable("The incident log's function returned an unexpected answer.", false);
        return answer as T;
    };
    let kept: { at: number; answer: Promise<LogReadAnswer> } | null = null;
    return {
        read: ({ fresh = false } = {}) => {
            if (!fresh && kept && now() - kept.at < READ_KEPT_MS) return kept.answer;
            const read = { at: now(), answer: call<LogReadAnswer>("incidentLogRead") };
            kept = read;
            // A read that failed isn't kept: the next one asks again.
            read.answer.catch(() => {
                if (kept === read) kept = null;
            });
            return read.answer;
        },
        entry: (entryId) => call<LogEntryAnswer>("incidentLogEntry", { entryId }),
        write: async (change) => {
            try {
                return await call<LogWriteAnswer>("incidentLogWrite", { change });
            } finally {
                // Kept or not, the next read asks the function again.
                kept = null;
            }
        },
    };
}

let current: IncidentLogApi | null = null;

/** The app (main.tsx), the local preview, and the tests set the log's API; null when there's none. */
export function setIncidentLogApi(api: IncidentLogApi | null): void {
    current = api;
}

export function incidentLogApi(): IncidentLogApi | null {
    return current;
}

export const STATUS_LABEL: Record<IncidentStatus, string> = { open: "Open", investigating: "Investigating", resolved: "Resolved" };

/** Where people's words go: the hint beside every field an operator writes in the log. */
export const LOG_VISIBLE = "Every viewer of the app reads the incident log, and Copilot can in their Ask: leave credentials out.";

/** What a read says about the log here: not set up (with the deploy's fix), unavailable (it couldn't confirm who's asking), or ready. */
export type LogState = "not-set-up" | "unavailable" | "ready";

export function logStateOf(answer: LogReadAnswer): LogState {
    if (!answer.configured) return "not-set-up";
    if (!answer.who && answer.entries.length === 0 && answer.reason) return "unavailable";
    return "ready";
}

/** The newest entry that names a detected incident, by its key (Root cause's "In the log"). */
export function entryNaming(entries: readonly EntryView[], key: string): EntryView | null {
    return entries.find((e) => e.rcaKey === key) ?? null;
}

const STAMP = /(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/;

/** A detected incident's start, from its key's stamp ("T3-cpu-20261209T204500Z"), or null. */
export function keyStart(key: string): Date | null {
    const m = STAMP.exec(key);
    if (!m) return null;
    const at = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]));
    return Number.isFinite(at.getTime()) ? at : null;
}

/**
 * The entries about a postmortem's minutes: an entry whose start and end overlap them (one not ended runs to now), or that
 * names a detected incident that started in them. An entry with neither a start nor such a key isn't about any minutes.
 */
export function entriesAbout(entries: readonly EntryView[], from: Date, to: Date, now: Date = new Date()): EntryView[] {
    return entries.filter((e) => {
        const start = e.startedAt ? new Date(e.startedAt) : null;
        if (start && start.getTime() <= to.getTime() && (e.endedAt ? new Date(e.endedAt) : now).getTime() >= from.getTime()) return true;
        const key = e.rcaKey ? keyStart(e.rcaKey) : null;
        return key !== null && key.getTime() >= from.getTime() && key.getTime() <= to.getTime();
    });
}

/** A detected incident, as find_incidents lists it: what Log it takes, and nothing else. */
export interface DetectedIncident {
    key: string;
    target: string;
    signal: string;
    start: string;
    end: string | null;
}

/**
 * A new entry from a detected incident (Root cause's Log it): its signal as the title, its target, its start and end, and
 * its key. Only what the blind detector found: never a field from the answer key.
 */
export function entryFromIncident(incident: DetectedIncident): LogChangeRequest {
    return {
        set: {
            title: `${incident.target}: ${incident.signal}`.slice(0, 120),
            status: "open",
            targets: [incident.target],
            startedAt: incident.start,
            endedAt: incident.end,
            rcaKey: incident.key,
        },
    };
}
