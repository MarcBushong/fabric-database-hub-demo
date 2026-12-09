// The incident log's checks and storage (ADR 0032, W2-b), pure, so the app's tests run them: who may read it (a caller
// whose token is tied to this app) and write it (an operator, Manage's own list); what an entry and a change hold, and
// their bounds; and the log's files in the demo's lakehouse, through OneLake's Blob and ADLS APIs, as the app identity
// (the app item's owner). incident-log.ts registers it with the Rayfin runtime's context. No Node.js or SDK import: Web
// Crypto and fetch only.
//
// Storage: each entry is a folder named by a UUID the function makes, and each change a new file, 000001.json and on,
// holding the change, the entry's whole state after it, and the SHA-256 of the previous file. Files are created with
// If-None-Match: *, in one request (Put Blob), so the function never overwrites or deletes one.
// https://learn.microsoft.com/fabric/onelake/onelake-access-api, https://learn.microsoft.com/fabric/onelake/onelake-api-parity

import { isOperator, verifyCaller, type ManageSettings, type VerifiedCaller } from "./manage-core.js";

/** What configure-fabric-app.ps1 writes for the log (incident-log.generated.ts in the stage): the demo's workspace and lakehouse, never a secret. */
export interface IncidentLogSettings {
    workspaceId: string;
    lakehouseId: string;
}

/** The log's folder in the lakehouse: the deployment notebook's purge leaves it, since it's people's records. */
export const LOG_FOLDER = "Files/insights-app/incident-log/v1";
export const BLOB_HOST = "https://onelake.blob.fabric.microsoft.com";
export const DFS_HOST = "https://onelake.dfs.fabric.microsoft.com";
// The version OneLake's own samples answer with, as the module's OneLake helpers use (scripts/.../OneLakeHelpers.ps1).
const STORAGE_VERSION = "2021-06-08";

export type IncidentStatus = "open" | "investigating" | "resolved";
export const STATUSES: readonly IncidentStatus[] = ["open", "investigating", "resolved"];
export const LOG_TARGETS: readonly string[] = ["T1", "T2", "T3", "T4", "T4-replica", "T5"];

/** The bounds of what the log keeps (ADR 0032). */
export const LIMITS = { title: 120, owner: 80, note: 2000, notes: 100, linkLabel: 80, url: 500, links: 10, changes: 500, entries: 200, keyLength: 80 } as const;
/** How many of an entry's newest notes the list carries; the detail has them all. */
export const LIST_NOTES = 3;
const READ_PARALLEL = 8;
const WRITE_TRIES = 3;
const LIST_PAGES = 10;

export interface LogNote {
    at: string;
    by: string;
    text: string;
}

export interface LogLink {
    at: string;
    by: string;
    label: string;
    url: string;
}

/** An entry's fields, as a change leaves them. */
export interface EntryState {
    title: string;
    status: IncidentStatus;
    owner: string;
    targets: string[];
    startedAt: string | null;
    endedAt: string | null;
    /** The blind detector's key for the incident it found (Root cause's Log it), never one from the answer key. */
    rcaKey: string | null;
    sessionId: string | null;
    createdAt: string;
    createdBy: string;
    notes: LogNote[];
    links: LogLink[];
}

type Fields = Pick<EntryState, "title" | "status" | "owner" | "targets" | "startedAt" | "endedAt" | "rcaKey" | "sessionId">;
const FIELD_NAMES: ReadonlyArray<keyof Fields> = ["title", "status", "owner", "targets", "startedAt", "endedAt", "rcaKey", "sessionId"];

/** One change: fields set, a note, a link, or any of them. */
export interface LogChange {
    set?: Partial<Fields>;
    note?: string;
    link?: { label: string; url: string };
}

/** What the page sends: a new entry (no entryId, set.title required), or a change to one, from the view it saw (baseSeq). */
export interface LogChangeRequest extends LogChange {
    entryId?: string;
    baseSeq?: number;
}

/** A change's file, as stored. by.objectId never leaves the function. */
interface ChangeFile {
    schema: "dbhub.incident-log.v1";
    entryId: string;
    seq: number;
    at: string;
    by: { name: string; objectId: string };
    prev: string;
    change: LogChange;
    state: EntryState;
}

/** An entry as the page and the chat get it: never an object ID. */
export interface EntryView extends EntryState {
    id: string;
    /** Its newest change's number, which a change from this view names (baseSeq). */
    seq: number;
    updatedAt: string;
    updatedBy: string;
    /** All its notes, though the list carries only the newest LIST_NOTES of them. */
    noteCount: number;
}

export interface EntryDetail extends EntryView {
    changes: Array<{ seq: number; at: string; by: string; what: string[] }>;
    /** Set when the entry's files don't agree with each other: it was changed outside the app. */
    tampered?: string;
}

export interface LogReadAnswer {
    /** False when this deployment's log isn't set up: reason says why. */
    configured: boolean;
    /** True when the verified caller is an operator. */
    canWrite: boolean;
    /** The verified caller's name, or "". */
    who: string;
    /** Why the log can't be read, or written, in one sentence; "" when it can be. */
    reason: string;
    entries: EntryView[];
    /** True when the log has more entries than the list carries. */
    truncated: boolean;
    at: string;
}

export interface LogEntryAnswer {
    ok: boolean;
    reason: string;
    entry?: EntryDetail;
}

export interface LogWriteAnswer {
    ok: boolean;
    reason: string;
    entry?: EntryView;
    /** A field change from an older view: who changed the entry since, and when. */
    conflict?: { by: string; at: string };
}

/** What a call brings from the function's Rayfin context: never anything the browser names. */
export interface LogCall {
    token: string;
    publishableKey: string;
    /** The Storage token the runtime minted for the function (ctx.Tokens.Storage), the app identity's; it throws when there's none. */
    storageToken: () => string;
}

export interface LogDeps {
    fetch: typeof fetch;
    now?: () => number;
    /** A new entry's ID (the tests pass their own). */
    uuid?: () => string;
    /** The function's log line for a write: the verified object ID, the entry, the change, and its hash; never text. */
    audit?: (line: string) => void;
}

const GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const ANY_GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const KEY = /^[A-Za-z0-9_-]{1,80}$/;
const SESSION = /^[A-Za-z0-9-]{1,64}$/;
const NOT_OPERATOR = "Only the demo's operators write in the incident log: the deployer and the members of its admin group. Everyone who can open the app reads it.";
const SECRET = "That looks like a secret: every viewer of the app reads the incident log, and so can Copilot. Leave credentials out of it.";

/**
 * Text that looks like a credential: a password, key, secret, or token assignment, a connection string's key, a SAS
 * signature, a JWT, a GitHub or AWS key, or a private key block. The log is visible to every viewer and to Copilot.
 */
const SECRET_SHAPES: readonly RegExp[] = [
    /\b(password|passwd|pwd|secret|api[_-]?key|access[_-]?key|client[_-]?secret|token)\s*[:=]\s*\S{4,}/i,
    /\b(AccountKey|SharedAccessKey|SharedAccessSignature)\s*=/i,
    /[?&]sig=[A-Za-z0-9%+/=]{16,}/i,
    /\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/,
    /\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})/,
    /\bAKIA[0-9A-Z]{16}\b/,
    /-----BEGIN [A-Z ]*PRIVATE KEY-----/,
];

export function looksSecret(text: string): boolean {
    return SECRET_SHAPES.some((shape) => shape.test(text));
}

/** Why the log can't run in this deployment, or "": the app's binding (Manage's settings) and the lakehouse. */
export function logSettingsProblem(manage: ManageSettings, log: IncidentLogSettings): string {
    if (!/^https:\/\//i.test(manage.apiUrl) || ![manage.tenantId, manage.workspaceId, manage.appId].every((id) => ANY_GUID.test(id))) return "it can't check who's calling yet: the app's first deploy records what it needs";
    if (!GUID.test(log.workspaceId) || !GUID.test(log.lakehouseId)) return "the demo's lakehouse wasn't found when the app was deployed";
    return "";
}

/** Text from the page: control characters out (a note keeps its line breaks), trimmed, and within its bound, or null. */
function text(value: unknown, max: number, multiline = false): string | null {
    if (typeof value !== "string") return null;
    const cleaned = (multiline ? value.replace(/\r\n?/g, "\n").replace(/[^\S\n]+/g, " ") : value.replace(/\s+/g, " "))
        .replace(multiline ? /(?!\n)[\p{Cc}\p{Cf}]/gu : /[\p{Cc}\p{Cf}]/gu, "")
        .replace(/\n{3,}/g, "\n\n")
        .trim()
        .normalize("NFC");
    return cleaned.length <= max ? cleaned : null;
}

/** A time from the page, as UTC ISO 8601, between 2020 and a day from now; null clears it; undefined is invalid. */
function utcTime(value: unknown, now: number): string | null | undefined {
    if (value === null) return null;
    if (typeof value !== "string") return undefined;
    const at = Date.parse(value);
    if (Number.isNaN(at) || at < Date.UTC(2020, 0, 1) || at > now + 86_400_000) return undefined;
    return new Date(at).toISOString();
}

/** https only, with no user name or password, within its bound. */
function linkUrl(value: unknown): string | null {
    if (typeof value !== "string" || value.length > LIMITS.url) return null;
    let url: URL;
    try {
        url = new URL(value.trim());
    } catch {
        return null;
    }
    if (url.protocol !== "https:" || url.username || url.password) return null;
    return url.toString();
}

const KEYS = new Set(["entryId", "baseSeq", "set", "note", "link"]);

/** A change the page sent, checked, with every value as the log keeps it, or why not. Nothing the page sends names who. */
export function checkChange(input: unknown, now: number): { ok: true; entryId: string | null; baseSeq: number | null; change: LogChange } | { ok: false; reason: string } {
    if (!input || typeof input !== "object" || Array.isArray(input)) return { ok: false, reason: "The change isn't an object." };
    const r = input as Record<string, unknown>;
    const extra = Object.keys(r).filter((k) => !KEYS.has(k));
    if (extra.length > 0) return { ok: false, reason: `Unknown fields: ${extra.join(", ")}.` };
    const entryId = r.entryId === undefined ? null : typeof r.entryId === "string" && GUID.test(r.entryId) ? r.entryId : undefined;
    if (entryId === undefined) return { ok: false, reason: "That isn't an entry of the log." };
    const baseSeq = r.baseSeq === undefined ? null : Number.isInteger(r.baseSeq) && (r.baseSeq as number) >= 1 && (r.baseSeq as number) <= LIMITS.changes ? (r.baseSeq as number) : undefined;
    if (baseSeq === undefined) return { ok: false, reason: "The change names a view the log never had." };
    const change: LogChange = {};
    if (r.set !== undefined) {
        if (!r.set || typeof r.set !== "object" || Array.isArray(r.set)) return { ok: false, reason: "set must be an object." };
        const s = r.set as Record<string, unknown>;
        const unknown = Object.keys(s).filter((k) => !(FIELD_NAMES as readonly string[]).includes(k));
        if (unknown.length > 0) return { ok: false, reason: `Unknown fields: ${unknown.join(", ")}.` };
        const set: Partial<Fields> = {};
        if (s.title !== undefined) {
            const title = text(s.title, LIMITS.title);
            if (!title) return { ok: false, reason: `A title is 1 to ${LIMITS.title} characters.` };
            set.title = title;
        }
        if (s.status !== undefined) {
            if (!STATUSES.includes(s.status as IncidentStatus)) return { ok: false, reason: "The status is open, investigating, or resolved." };
            set.status = s.status as IncidentStatus;
        }
        if (s.owner !== undefined) {
            const owner = text(s.owner, LIMITS.owner);
            if (owner === null) return { ok: false, reason: `An owner is at most ${LIMITS.owner} characters.` };
            set.owner = owner;
        }
        if (s.targets !== undefined) {
            if (!Array.isArray(s.targets) || s.targets.some((t) => typeof t !== "string" || !LOG_TARGETS.includes(t))) return { ok: false, reason: `Targets are among ${LOG_TARGETS.join(", ")}.` };
            set.targets = LOG_TARGETS.filter((t) => (s.targets as string[]).includes(t));
        }
        for (const field of ["startedAt", "endedAt"] as const) {
            if (s[field] === undefined) continue;
            const at = utcTime(s[field], now);
            if (at === undefined) return { ok: false, reason: "A time is a date and time in UTC, from 2020 to now." };
            set[field] = at;
        }
        if (s.rcaKey !== undefined) {
            if (s.rcaKey !== null && (typeof s.rcaKey !== "string" || !KEY.test(s.rcaKey))) return { ok: false, reason: "That isn't a detected incident's key." };
            set.rcaKey = s.rcaKey as string | null;
        }
        if (s.sessionId !== undefined) {
            if (s.sessionId !== null && (typeof s.sessionId !== "string" || !SESSION.test(s.sessionId))) return { ok: false, reason: "That isn't a session's ID." };
            set.sessionId = s.sessionId as string | null;
        }
        if (Object.keys(set).length > 0) change.set = set;
    }
    if (r.note !== undefined) {
        const note = text(r.note, LIMITS.note, true);
        if (!note) return { ok: false, reason: `A note is 1 to ${LIMITS.note} characters.` };
        change.note = note;
    }
    if (r.link !== undefined) {
        const l = r.link as Record<string, unknown> | null;
        if (!l || typeof l !== "object" || Array.isArray(l) || Object.keys(l).some((k) => k !== "label" && k !== "url")) return { ok: false, reason: "A link has a label and an address." };
        const label = text(l.label, LIMITS.linkLabel);
        const url = linkUrl(l.url);
        if (!label || !url) return { ok: false, reason: `A link has a label of 1 to ${LIMITS.linkLabel} characters and an https:// address of at most ${LIMITS.url}, with no user name or password in it.` };
        change.link = { label, url };
    }
    if (!change.set && change.note === undefined && !change.link) return { ok: false, reason: "The change has nothing to keep." };
    if (entryId === null && !change.set?.title) return { ok: false, reason: "A new entry needs a title." };
    if (entryId !== null && change.set && baseSeq === null) return { ok: false, reason: "A change to an entry's fields names the view it was made from." };
    const words = [change.set?.title, change.set?.owner, change.note, change.link?.label, change.link?.url].filter((w): w is string => typeof w === "string");
    if (words.some(looksSecret)) return { ok: false, reason: SECRET };
    return { ok: true, entryId, baseSeq, change };
}

/** An entry's state after a change, built from its known fields only: never merged from what was parsed. */
export function applyChange(prev: EntryState | null, change: LogChange, by: string, at: string): EntryState {
    const base: EntryState = prev
        ? {
              title: prev.title,
              status: prev.status,
              owner: prev.owner,
              targets: [...prev.targets],
              startedAt: prev.startedAt,
              endedAt: prev.endedAt,
              rcaKey: prev.rcaKey,
              sessionId: prev.sessionId,
              createdAt: prev.createdAt,
              createdBy: prev.createdBy,
              notes: prev.notes.map((n) => ({ at: n.at, by: n.by, text: n.text })),
              links: prev.links.map((l) => ({ at: l.at, by: l.by, label: l.label, url: l.url })),
          }
        : { title: "", status: "open", owner: "", targets: [], startedAt: null, endedAt: null, rcaKey: null, sessionId: null, createdAt: at, createdBy: by, notes: [], links: [] };
    const set = change.set ?? {};
    if (set.title !== undefined) base.title = set.title;
    if (set.status !== undefined) base.status = set.status;
    if (set.owner !== undefined) base.owner = set.owner;
    if (set.targets !== undefined) base.targets = [...set.targets];
    if (set.startedAt !== undefined) base.startedAt = set.startedAt;
    if (set.endedAt !== undefined) base.endedAt = set.endedAt;
    if (set.rcaKey !== undefined) base.rcaKey = set.rcaKey;
    if (set.sessionId !== undefined) base.sessionId = set.sessionId;
    if (change.note !== undefined) base.notes.push({ at, by, text: change.note });
    if (change.link) base.links.push({ at, by, label: change.link.label, url: change.link.url });
    return base;
}

/** What a change did, in words, for the entry's history. */
export function changeWords(change: LogChange): string[] {
    const set = change.set ?? {};
    const out: string[] = [];
    if (set.title !== undefined) out.push(`title: ${set.title}`);
    if (set.status !== undefined) out.push(`status: ${set.status}`);
    if (set.owner !== undefined) out.push(set.owner ? `owner: ${set.owner}` : "owner cleared");
    if (set.targets !== undefined) out.push(`targets: ${set.targets.join(", ") || "none"}`);
    if (set.startedAt !== undefined) out.push(set.startedAt ? `started: ${set.startedAt}` : "start cleared");
    if (set.endedAt !== undefined) out.push(set.endedAt ? `ended: ${set.endedAt}` : "end cleared");
    if (set.rcaKey !== undefined) out.push(set.rcaKey ? `detected incident: ${set.rcaKey}` : "detected incident cleared");
    if (set.sessionId !== undefined) out.push(set.sessionId ? `session: ${set.sessionId}` : "session cleared");
    if (change.note !== undefined) out.push("a note");
    if (change.link) out.push(`a link: ${change.link.label}`);
    return out;
}

// Reading what's stored: a reviver drops the keys that could reach an object's prototype, and every value is checked and
// copied into a fresh object; nothing parsed is merged (the log's functions share the Node.js process with Manage's).
const DROP = new Set(["__proto__", "constructor", "prototype"]);
const parse = (raw: string): unknown => JSON.parse(raw, (key, value: unknown) => (DROP.has(key) ? undefined : value));
const str = (v: unknown, max = 4000): string | null => (typeof v === "string" && v.length <= max ? v : null);
const strOrNull = (v: unknown, max = 200): string | null | undefined => (v === null ? null : typeof v === "string" && v.length <= max ? v : undefined);

function stateOf(v: unknown): EntryState | null {
    if (!v || typeof v !== "object") return null;
    const s = v as Record<string, unknown>;
    const title = str(s.title, LIMITS.title);
    const owner = str(s.owner, LIMITS.owner);
    const createdAt = str(s.createdAt, 40);
    const createdBy = str(s.createdBy, 300);
    const startedAt = strOrNull(s.startedAt, 40);
    const endedAt = strOrNull(s.endedAt, 40);
    const rcaKey = strOrNull(s.rcaKey, LIMITS.keyLength);
    const sessionId = strOrNull(s.sessionId, 64);
    if (title === null || owner === null || createdAt === null || createdBy === null || startedAt === undefined || endedAt === undefined || rcaKey === undefined || sessionId === undefined) return null;
    if (!STATUSES.includes(s.status as IncidentStatus) || !Array.isArray(s.targets) || !Array.isArray(s.notes) || !Array.isArray(s.links)) return null;
    const targets = s.targets.filter((t): t is string => typeof t === "string" && LOG_TARGETS.includes(t));
    const notes: LogNote[] = [];
    for (const n of s.notes.slice(0, LIMITS.notes)) {
        const note = n as Record<string, unknown>;
        const at = str(note?.at, 40);
        const by = str(note?.by, 300);
        const body = str(note?.text, LIMITS.note);
        if (at === null || by === null || body === null) return null;
        notes.push({ at, by, text: body });
    }
    const links: LogLink[] = [];
    for (const l of s.links.slice(0, LIMITS.links)) {
        const link = l as Record<string, unknown>;
        const at = str(link?.at, 40);
        const by = str(link?.by, 300);
        const label = str(link?.label, LIMITS.linkLabel);
        const url = linkUrl(link?.url);
        if (at === null || by === null || label === null || url === null) return null;
        links.push({ at, by, label, url });
    }
    return { title, status: s.status as IncidentStatus, owner, targets, startedAt, endedAt, rcaKey, sessionId, createdAt, createdBy, notes, links };
}

function changeOf(v: unknown): LogChange | null {
    if (!v || typeof v !== "object") return null;
    const c = v as Record<string, unknown>;
    const change: LogChange = {};
    if (c.set !== undefined) {
        if (!c.set || typeof c.set !== "object") return null;
        const s = c.set as Record<string, unknown>;
        const set: Partial<Fields> = {};
        for (const field of FIELD_NAMES) {
            if (s[field] === undefined) continue;
            const value = s[field];
            if (field === "targets") {
                if (!Array.isArray(value)) return null;
                set.targets = value.filter((t): t is string => typeof t === "string");
            } else if (field === "status") {
                if (!STATUSES.includes(value as IncidentStatus)) return null;
                set.status = value as IncidentStatus;
            } else if (field === "title" || field === "owner") {
                if (typeof value !== "string") return null;
                set[field] = value;
            } else {
                if (value !== null && typeof value !== "string") return null;
                set[field] = value as string | null;
            }
        }
        change.set = set;
    }
    if (c.note !== undefined) {
        if (typeof c.note !== "string") return null;
        change.note = c.note;
    }
    if (c.link !== undefined) {
        const l = c.link as Record<string, unknown> | null;
        if (!l || typeof l.label !== "string" || typeof l.url !== "string") return null;
        change.link = { label: l.label, url: l.url };
    }
    return change;
}

/** A stored change's file, checked field by field, or null when it can't be read as one. */
export function fileOf(raw: string, entryId: string, seq: number): ChangeFile | null {
    let v: unknown;
    try {
        v = parse(raw);
    } catch {
        return null;
    }
    if (!v || typeof v !== "object") return null;
    const f = v as Record<string, unknown>;
    const by = f.by as Record<string, unknown> | null;
    const at = str(f.at, 40);
    const name = str(by?.name, 300);
    const objectId = str(by?.objectId, 36);
    const prev = str(f.prev, 64);
    const change = changeOf(f.change);
    const state = stateOf(f.state);
    if (f.schema !== "dbhub.incident-log.v1" || f.entryId !== entryId || f.seq !== seq || at === null || name === null || objectId === null || prev === null || !change || !state) return null;
    return { schema: "dbhub.incident-log.v1", entryId, seq, at, by: { name, objectId }, prev, change, state };
}

async function sha256(textToHash: string): Promise<string> {
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(textToHash));
    return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

const pad = (seq: number) => String(seq).padStart(6, "0");

/**
 * A OneLake address for the log, built with URL from a fixed host, the deploy-time GUIDs, the fixed folder, and only a
 * canonical lowercase UUID and a change's number from the page; its resolved path is checked against the folder before any
 * call (the design's security review: the owner's Storage token reaches much more than the log).
 */
export function logUrl(settings: IncidentLogSettings, host: typeof BLOB_HOST | typeof DFS_HOST, entryId?: string, seq?: number): URL {
    if (!GUID.test(settings.workspaceId) || !GUID.test(settings.lakehouseId)) throw new Error("The log's lakehouse isn't set up.");
    if (entryId !== undefined && !GUID.test(entryId)) throw new Error("That isn't an entry of the log.");
    if (seq !== undefined && (!Number.isInteger(seq) || seq < 1 || seq > LIMITS.changes)) throw new Error("That isn't a change of the entry.");
    const root = `/${settings.workspaceId}/${settings.lakehouseId}/${LOG_FOLDER}`;
    const path = `${root}${entryId ? `/${entryId}` : ""}${entryId && seq ? `/${pad(seq)}.json` : ""}`;
    const url = new URL(path, host);
    if (url.origin !== host || !(url.pathname === root || url.pathname.startsWith(`${root}/`)) || url.pathname.split("/").some((part) => part === ".." || part === ".")) throw new Error("The address left the log's folder.");
    return url;
}

/** ADLS List Paths for the log's folder or one entry's, as the filesystem (the workspace) sees it, checked like logUrl. */
function listUrl(settings: IncidentLogSettings, entryId: string | undefined, continuation: string): URL {
    const folder = logUrl(settings, DFS_HOST, entryId);
    const directory = folder.pathname.slice(`/${settings.workspaceId}/`.length);
    const url = new URL(`/${settings.workspaceId}`, DFS_HOST);
    url.searchParams.set("resource", "filesystem");
    url.searchParams.set("recursive", entryId ? "false" : "true");
    url.searchParams.set("directory", directory);
    url.searchParams.set("maxResults", "5000");
    if (continuation) url.searchParams.set("continuation", continuation);
    if (url.origin !== DFS_HOST || url.pathname !== `/${settings.workspaceId}` || !directory.startsWith(`${settings.lakehouseId}/${LOG_FOLDER}`)) throw new Error("The address left the log's folder.");
    return url;
}

function storage(call: LogCall, deps: LogDeps, url: URL, init: { method?: string; headers?: Record<string, string>; body?: string } = {}): Promise<Response> {
    const headers: Record<string, string> = { Authorization: `Bearer ${call.storageToken()}`, "x-ms-version": STORAGE_VERSION, ...(init.headers ?? {}) };
    // No redirect is followed: the token goes only to the address built above.
    return deps.fetch(url.toString(), { method: init.method ?? "GET", headers, body: init.body, redirect: "error" });
}

/** Never a storage answer's body: the status only, in the function's own words. */
const said = (what: string, status: number) => `${what} (HTTP ${status})`;

interface Listed {
    entryId: string;
    seq: number;
    size: number;
    modified: number;
}

/** The log's files, from ADLS List Paths: only names the log writes, under its folder. A folder that isn't there yet is an empty log. */
async function listFiles(call: LogCall, settings: IncidentLogSettings, deps: LogDeps, entryId?: string): Promise<Listed[] | string> {
    const out: Listed[] = [];
    // The listing is of the log's folder only (its directory parameter); its names start with the lakehouse, by its ID or
    // its name, then the folder, the entry, and the change.
    const name = new RegExp(`^[^/]+/${LOG_FOLDER}/([0-9a-f-]{36})/(\\d{6})\\.json$`);
    let continuation = "";
    for (let page = 0; page < LIST_PAGES; page++) {
        const response = await storage(call, deps, listUrl(settings, entryId, continuation));
        if (response.status === 404) return out;
        if (!response.ok) return said("OneLake didn't list the incident log", response.status);
        const body = (await response.json().catch(() => ({}))) as { paths?: unknown };
        for (const p of Array.isArray(body.paths) ? (body.paths as Array<Record<string, unknown>>) : []) {
            if (p.isDirectory === true || p.isDirectory === "true") continue;
            const m = typeof p.name === "string" ? name.exec(p.name) : null;
            if (!m || !GUID.test(m[1]) || (entryId && m[1] !== entryId)) continue;
            const seq = Number(m[2]);
            if (seq < 1 || seq > LIMITS.changes) continue;
            out.push({ entryId: m[1], seq, size: Number(p.contentLength ?? 0), modified: Date.parse(String(p.lastModified ?? "")) || 0 });
        }
        continuation = response.headers.get("x-ms-continuation") ?? "";
        if (!continuation) return out;
    }
    return out;
}

async function readText(call: LogCall, settings: IncidentLogSettings, deps: LogDeps, entryId: string, seq: number): Promise<string | null> {
    const response = await storage(call, deps, logUrl(settings, DFS_HOST, entryId, seq));
    return response.ok ? response.text() : null;
}

/** Runs fn over items, `limit` at a time, keeping their order. */
async function mapLimit<T, R>(items: readonly T[], limit: number, fn: (item: T) => Promise<R>): Promise<R[]> {
    const out = new Array<R>(items.length);
    let next = 0;
    await Promise.all(
        Array.from({ length: Math.min(limit, items.length) }, async () => {
            while (next < items.length) {
                const i = next++;
                out[i] = await fn(items[i]);
            }
        }),
    );
    return out;
}

function viewOf(file: ChangeFile, notes: "newest" | "all"): EntryView {
    const s = file.state;
    return {
        id: file.entryId,
        seq: file.seq,
        updatedAt: file.at,
        updatedBy: file.by.name,
        ...s,
        targets: [...s.targets],
        notes: notes === "all" ? s.notes : s.notes.slice(-LIST_NOTES),
        noteCount: s.notes.length,
        links: s.links,
    };
}

/** The newest readable change of each entry, from a listing: an empty file (a write cut off) is passed over. */
function newestByEntry(files: readonly Listed[]): Listed[] {
    const newest = new Map<string, Listed>();
    for (const f of files) {
        if (f.size <= 0) continue;
        const known = newest.get(f.entryId);
        if (!known || f.seq > known.seq) newest.set(f.entryId, f);
    }
    return [...newest.values()].sort((a, b) => b.modified - a.modified || a.entryId.localeCompare(b.entryId));
}

type ReadGate = { ok: true; caller: VerifiedCaller; canWrite: boolean } | { ok: false; configured: boolean; reason: string };

/** Who may read: a caller whose token is tied to this app, checked like Manage's; an operator may also write. */
async function readGate(call: LogCall, manage: ManageSettings, log: IncidentLogSettings, deps: LogDeps): Promise<ReadGate> {
    const problem = logSettingsProblem(manage, log);
    if (problem) return { ok: false, configured: false, reason: `This deployment's incident log isn't set up: ${problem}. Run ./scripts/deploy.ps1.` };
    const caller = await verifyCaller(call.token, { ...manage, publishableKey: call.publishableKey }, deps);
    if (!caller.verified) return { ok: false, configured: true, reason: `The app couldn't confirm who you are (${caller.reason}), so the incident log can't be read or written now.` };
    return { ok: true, caller, canWrite: isOperator(caller, manage) };
}

/** incidentLogRead: the log's entries, newest change first, each with its newest notes, for a caller tied to this app. */
export async function answerRead(call: LogCall, manage: ManageSettings, log: IncidentLogSettings, deps: LogDeps): Promise<LogReadAnswer> {
    const at = new Date((deps.now ?? Date.now)()).toISOString();
    const g = await readGate(call, manage, log, deps);
    if (!g.ok) return { configured: g.configured, canWrite: false, who: "", reason: g.reason, entries: [], truncated: false, at };
    const base = { configured: true, canWrite: g.canWrite, who: g.caller.display, at };
    try {
        const files = await listFiles(call, log, deps);
        if (typeof files === "string") return { ...base, reason: `${files}.`, entries: [], truncated: false };
        const newest = newestByEntry(files);
        const read = await mapLimit(newest.slice(0, LIMITS.entries), READ_PARALLEL, async (f) => {
            const raw = await readText(call, log, deps, f.entryId, f.seq);
            const file = raw === null ? null : fileOf(raw, f.entryId, f.seq);
            return file ? viewOf(file, "newest") : null;
        });
        const entries = read.filter((e): e is EntryView => e !== null).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
        const skipped = read.length - entries.length;
        return { ...base, reason: skipped > 0 ? `${skipped} ${skipped === 1 ? "entry" : "entries"} couldn't be read just now.` : "", entries, truncated: newest.length > LIMITS.entries };
    } catch (error) {
        return { ...base, reason: `The incident log couldn't be read just now (${error instanceof Error ? error.message.slice(0, 200) : "no answer"}).`, entries: [], truncated: false };
    }
}

/** An entry's files in order, read and checked: its newest state, its history, and whether the files agree with each other. */
async function readEntry(call: LogCall, log: IncidentLogSettings, deps: LogDeps, entryId: string): Promise<{ files: ChangeFile[]; raws: string[]; tampered?: string } | string> {
    const listed = await listFiles(call, log, deps, entryId);
    if (typeof listed === "string") return `${listed}.`;
    const seqs = listed.filter((f) => f.size > 0).map((f) => f.seq).sort((a, b) => a - b);
    if (seqs.length === 0) return "No entry of the log has that ID.";
    const raws = await mapLimit(seqs, READ_PARALLEL, (seq) => readText(call, log, deps, entryId, seq));
    const files: ChangeFile[] = [];
    const texts: string[] = [];
    let tampered: string | undefined;
    for (let i = 0; i < seqs.length; i++) {
        const raw = raws[i];
        const file = raw === null ? null : fileOf(raw, entryId, seqs[i]);
        if (!file || raw === null) {
            tampered ??= `Change ${seqs[i]} of this entry couldn't be read, so its history may be incomplete.`;
            continue;
        }
        const expectedSeq = i + 1;
        const prior = files[files.length - 1];
        // Each change names the hash of the one before it, and its state is that one's with the change applied.
        const chained = expectedSeq === seqs[i] && (prior ? file.prev === (await sha256(texts[texts.length - 1])) : file.prev === "");
        const applied = JSON.stringify(applyChange(prior ? prior.state : null, file.change, file.by.name, file.at)) === JSON.stringify(file.state);
        if (!chained || !applied) tampered ??= `This entry was changed outside the app, from change ${seqs[i]}.`;
        files.push(file);
        texts.push(raw);
    }
    if (files.length === 0) return "That entry couldn't be read just now.";
    return { files, raws: texts, ...(tampered ? { tampered } : {}) };
}

/** An entry's newest change, for a write: its file and its exact text, whose hash the next change names. */
async function readNewest(call: LogCall, log: IncidentLogSettings, deps: LogDeps, entryId: string): Promise<{ file: ChangeFile; raw: string } | string> {
    const listed = await listFiles(call, log, deps, entryId);
    if (typeof listed === "string") return `${listed}.`;
    const newest = newestByEntry(listed)[0];
    if (!newest) return "No entry of the log has that ID.";
    const raw = await readText(call, log, deps, entryId, newest.seq);
    const file = raw === null ? null : fileOf(raw, entryId, newest.seq);
    return file && raw !== null ? { file, raw } : "That entry's newest change couldn't be read just now.";
}

/** incidentLogEntry: one entry with all its notes and every change, each with who and when, for a caller tied to this app. */
export async function answerEntry(entryId: unknown, call: LogCall, manage: ManageSettings, log: IncidentLogSettings, deps: LogDeps): Promise<LogEntryAnswer> {
    const g = await readGate(call, manage, log, deps);
    if (!g.ok) return { ok: false, reason: g.reason };
    if (typeof entryId !== "string" || !GUID.test(entryId)) return { ok: false, reason: "That isn't an entry of the log." };
    try {
        const read = await readEntry(call, log, deps, entryId);
        if (typeof read === "string") return { ok: false, reason: read };
        const newest = read.files[read.files.length - 1];
        const entry: EntryDetail = { ...viewOf(newest, "all"), changes: read.files.map((f) => ({ seq: f.seq, at: f.at, by: f.by.name, what: changeWords(f.change) })), ...(read.tampered ? { tampered: read.tampered } : {}) };
        return { ok: true, reason: "", entry };
    } catch (error) {
        return { ok: false, reason: `That entry couldn't be read just now (${error instanceof Error ? error.message.slice(0, 200) : "no answer"}).` };
    }
}

/**
 * incidentLogWrite: a new entry, or a change to one, for a verified operator only, before any OneLake call. The change
 * becomes a new file after the entry's newest, created only if its number is free; when another write took it, the
 * newest is read again and the change applied to it (at most three tries). A field change from a view older than the
 * entry is refused, with who changed it since; a note or a link is added either way.
 */
export async function answerWrite(input: unknown, call: LogCall, manage: ManageSettings, log: IncidentLogSettings, deps: LogDeps): Promise<LogWriteAnswer> {
    const now = deps.now ?? Date.now;
    const g = await readGate(call, manage, log, deps);
    if (!g.ok) return { ok: false, reason: g.reason };
    if (!g.canWrite) return { ok: false, reason: NOT_OPERATOR };
    const checked = checkChange(input, now());
    if (!checked.ok) return { ok: false, reason: checked.reason };
    const { change, baseSeq } = checked;
    const who = g.caller.display;
    try {
        for (let attempt = 0; attempt < WRITE_TRIES; attempt++) {
            let entryId = checked.entryId;
            let prior: { file: ChangeFile; raw: string } | null = null;
            if (entryId === null) {
                entryId = (deps.uuid ?? (() => crypto.randomUUID()))().toLowerCase();
                if (!GUID.test(entryId)) return { ok: false, reason: "The function couldn't make an entry's ID." };
            } else {
                const read = await readNewest(call, log, deps, entryId);
                if (typeof read === "string") return { ok: false, reason: read };
                const newest = read.file;
                prior = read;
                if (change.set && baseSeq !== null && baseSeq < newest.seq) return { ok: false, reason: `${newest.by.name} changed this entry at ${newest.at}, after the view this change was made from. Read it again, then make the change.`, conflict: { by: newest.by.name, at: newest.at } };
                if (change.note !== undefined && newest.state.notes.length >= LIMITS.notes) return { ok: false, reason: `This entry has ${LIMITS.notes} notes, the most it keeps: start a new entry.` };
                if (change.link && newest.state.links.length >= LIMITS.links) return { ok: false, reason: `This entry has ${LIMITS.links} links, the most it keeps.` };
                if (newest.seq >= LIMITS.changes) return { ok: false, reason: `This entry has ${LIMITS.changes} changes, the most it keeps: start a new entry.` };
            }
            const seq = prior ? prior.file.seq + 1 : 1;
            const at = new Date(now()).toISOString();
            const state = applyChange(prior ? prior.file.state : null, change, who, at);
            const file: ChangeFile = { schema: "dbhub.incident-log.v1", entryId, seq, at, by: { name: who, objectId: g.caller.objectId }, prev: prior ? await sha256(prior.raw) : "", change, state };
            const body = JSON.stringify(file);
            const response = await storage(call, deps, logUrl(log, BLOB_HOST, entryId, seq), {
                method: "PUT",
                headers: { "x-ms-blob-type": "BlockBlob", "If-None-Match": "*", "Content-Type": "application/json; charset=utf-8" },
                body,
            });
            // OneLake ignores some headers and says so: a create that ignored If-None-Match wasn't create-only.
            const rejected = response.headers.get("x-ms-rejected-headers");
            if (rejected) return { ok: false, reason: `OneLake ignored ${rejected.slice(0, 100)} on the write, so the log can't keep its changes create-only. The change may be stored; the log stays as it was until that's fixed.` };
            if (response.status === 409 || response.status === 412) continue;
            if (!response.ok) return { ok: false, reason: `${said("OneLake didn't keep the change", response.status)}.` };
            deps.audit?.(`caller ${g.caller.objectId || "without an object ID (the app's sign-in email)"}, entry ${entryId}, change ${seq}, sha256 ${(await sha256(body)).slice(0, 16)}`);
            return { ok: true, reason: "", entry: viewOf(file, "newest") };
        }
        return { ok: false, reason: "Others changed this entry at the same moment, three times over: read it again, then make the change." };
    } catch (error) {
        return { ok: false, reason: `The change couldn't be kept just now (${error instanceof Error ? error.message.slice(0, 200) : "no answer"}).` };
    }
}
