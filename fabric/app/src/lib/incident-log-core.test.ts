// @vitest-environment node
// The incident log's function (rayfin/functions/src/incident-log-core.ts, ADR 0032): who may read and write it, what a
// change may hold, and its files in OneLake, run against a stand-in for the app's keys and for OneLake's Blob and ADLS
// APIs, which keeps the files in memory and records every call. Fake tokens and fake secrets are built at run time.
import { describe, expect, it, vi } from "vitest";

import { answerEntry, answerRead, answerWrite, BLOB_HOST, checkChange, DFS_HOST, LIST_NOTES, LOG_FOLDER, logSettingsProblem, logUrl, looksSecret, type IncidentLogSettings, type LogCall } from "../../rayfin/functions/src/incident-log-core";
import type { ManageSettings } from "../../rayfin/functions/src/manage-core";
import { entriesAbout, entryFromIncident, functionsIncidentLogApi, keyStart, LOG_MISSING, LOG_TIMEOUT_MS, logStateOf, LogUnreachable, READ_KEPT_MS, type EntryView } from "./incident-log-client";

const API = "https://example.invalid/v1/tenants/t/workspaces/w/appbackends/a/BaaSService/";
const NOW = Date.UTC(2026, 11, 9, 21, 0);
const TENANT = "11111111-1111-1111-1111-111111111111";
const WORKSPACE = "22222222-2222-2222-2222-222222222222";
const APP = "33333333-3333-3333-3333-333333333333";
const OPERATOR = "00000000-0000-0000-0000-0000000000aa";
const VIEWER = "00000000-0000-0000-0000-0000000000bb";
const LAKE_WS = "44444444-4444-4444-4444-444444444444";
const LAKEHOUSE = "55555555-5555-5555-5555-555555555555";
const ENTRY = "66666666-6666-4666-8666-666666666666";
const ISSUER = "https://issuer.example.invalid/";
const STORAGE_TOKEN = ["storage", "token", "from", "the", "runtime"].join("-");
const LOG: IncidentLogSettings = { workspaceId: LAKE_WS, lakehouseId: LAKEHOUSE };
const MANAGE: ManageSettings = {
    apiUrl: API,
    tenantId: TENANT,
    workspaceId: WORKSPACE,
    appId: APP,
    issuer: "",
    audience: "",
    controlWorkspaceId: "",
    controlNotebookId: "",
    operators: [{ objectId: OPERATOR, names: ["ops@contoso.example"] }],
    catalog: null,
};
const FOLDER = `/${LAKE_WS}/${LAKEHOUSE}/${LOG_FOLDER}`;
const b64url = (data: ArrayBuffer | string) => Buffer.from(typeof data === "string" ? data : new Uint8Array(data)).toString("base64url");
const sha256 = async (text: string) => Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))).toString("hex");

interface WorldOptions {
    /** Answers a create of this change's number with 409 the first time, after another writer's file lands there. */
    raceAt?: number;
    /** OneLake's answer to every create, instead of creating the file. */
    putAnswer?: () => Response;
    /** Headers OneLake says it ignored on a create. */
    rejected?: string;
}

/** A stand-in for the app's keys and for OneLake, with the log's files in memory and every OneLake call recorded. */
async function world(options: WorldOptions = {}) {
    const pair = await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]);
    const jwk = { ...(await crypto.subtle.exportKey("jwk", pair.publicKey)), kid: "k1", alg: "RS256" };
    const sign = async (claims: Record<string, unknown>) => {
        const h = b64url(JSON.stringify({ alg: "RS256", kid: "k1", typ: "JWT" }));
        const p = b64url(JSON.stringify(claims));
        const s = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, new TextEncoder().encode(`${h}.${p}`));
        return `${h}.${p}.${b64url(s)}`;
    };
    const files = new Map<string, { text: string; modified: number }>();
    const calls: Array<{ method: string; url: string; headers: Record<string, string>; redirect?: string }> = [];
    let clock = NOW;
    let raced = false;
    const json = (body: unknown, status = 200, headers: Record<string, string> = {}) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", ...headers } });
    const fetch = vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
        const url = new URL(String(input));
        if (url.href.startsWith(API)) return json({ keys: [jwk] }, url.pathname.endsWith("/.well-known/jwks.json") ? 200 : 404);
        const method = init?.method ?? "GET";
        calls.push({ method, url: url.href, headers: { ...(init?.headers as Record<string, string>) }, redirect: init?.redirect });
        if (url.origin === DFS_HOST && url.searchParams.get("resource") === "filesystem") {
            const directory = `/${url.pathname.slice(1)}/${url.searchParams.get("directory")}`;
            const paths = [...files.entries()].filter(([path]) => path.startsWith(`${directory}/`)).map(([path, f]) => ({ name: path.slice(`/${LAKE_WS}/`.length), contentLength: String(f.text.length), lastModified: new Date(f.modified).toUTCString() }));
            return paths.length > 0 || files.size > 0 ? json({ paths }) : json({ error: { code: "PathNotFound" } }, 404);
        }
        if (url.origin === DFS_HOST && method === "GET") {
            const file = files.get(url.pathname);
            return file ? new Response(file.text, { status: 200 }) : json({ error: { code: "PathNotFound" } }, 404);
        }
        if (url.origin === BLOB_HOST && method === "PUT") {
            if (options.putAnswer) return options.putAnswer();
            const seq = Number(url.pathname.split("/").pop()?.replace(".json", ""));
            if (options.raceAt === seq && !raced) {
                raced = true;
                // Another operator's change lands first, at the same number: a note, made by the function as it makes them.
                const prior = files.get(url.pathname.replace(/\d{6}\.json$/, `${String(seq - 1).padStart(6, "0")}.json`));
                const before = JSON.parse(prior!.text);
                const state = { ...before.state, notes: [...before.state.notes, { at: new Date(clock).toISOString(), by: "dba@contoso.example", text: "On it." }] };
                const other = { schema: "dbhub.incident-log.v1", entryId: before.entryId, seq, at: new Date(clock).toISOString(), by: { name: "dba@contoso.example", objectId: OPERATOR }, prev: await sha256(prior!.text), change: { note: "On it." }, state };
                files.set(url.pathname, { text: JSON.stringify(other), modified: clock });
                return json({ error: { code: "BlobAlreadyExists" } }, 409);
            }
            if (init?.headers && (init.headers as Record<string, string>)["If-None-Match"] === "*" && files.has(url.pathname)) return json({ error: { code: "BlobAlreadyExists" } }, 409);
            files.set(url.pathname, { text: String(init?.body), modified: clock });
            return new Response(null, { status: 201, headers: options.rejected ? { "x-ms-rejected-headers": options.rejected } : {} });
        }
        return json({}, 404);
    });
    const call = async (oid = OPERATOR, extra: Record<string, unknown> = {}): Promise<LogCall> => ({
        token: await sign({ sub: "user-1", aud: APP, iss: ISSUER, tid: TENANT, exp: NOW / 1000 + 600, email: oid === OPERATOR ? "Ops@Contoso.example" : "viewer@contoso.example", oid, ...extra }),
        publishableKey: "pk-test",
        storageToken: () => STORAGE_TOKEN,
    });
    let ids = 0;
    const deps = { fetch, now: () => clock, uuid: () => (ids++ === 0 ? ENTRY : `77777777-7777-4777-8777-77777777777${ids}`), audit: vi.fn() };
    return { files, calls, call, deps, tick: (ms: number) => (clock += ms) };
}

const newEntry = { set: { title: "T3 CPU at 98%", targets: ["T3"], startedAt: "2026-12-09T20:45:00Z", rcaKey: "T3-cpu-20261209T204500Z" } };

describe("the incident log's function", () => {
    it("isn't set up without the app's binding or the lakehouse, and reads nothing", async () => {
        const w = await world();
        expect(logSettingsProblem(MANAGE, { workspaceId: "", lakehouseId: "" })).toBe("the demo's lakehouse wasn't found when the app was deployed");
        expect(logSettingsProblem({ ...MANAGE, apiUrl: "" }, LOG)).toMatch(/can't check who's calling yet/);
        const answer = await answerRead(await w.call(), MANAGE, { workspaceId: "", lakehouseId: "" }, w.deps);
        expect(answer).toMatchObject({ configured: false, canWrite: false, entries: [], reason: expect.stringMatching(/^This deployment's incident log isn't set up: the demo's lakehouse wasn't found/) });
        expect(w.calls).toHaveLength(0);
    });

    it("reads and writes nothing for a token not tied to this app, before any OneLake call", async () => {
        const w = await world();
        const other = await w.call(OPERATOR, { aud: "99999999-9999-9999-9999-999999999999" });
        expect(await answerRead(other, MANAGE, LOG, w.deps)).toMatchObject({ configured: true, canWrite: false, entries: [], reason: expect.stringMatching(/^The app couldn't confirm who you are \(the caller's token isn't for this app\)/) });
        expect(await answerWrite(newEntry, other, MANAGE, LOG, w.deps)).toMatchObject({ ok: false, reason: expect.stringMatching(/couldn't confirm who you are/) });
        expect(await answerEntry(ENTRY, other, MANAGE, LOG, w.deps)).toMatchObject({ ok: false });
        expect(w.calls).toHaveLength(0);
    });

    it("lets a viewer read, and only an operator write, refused before any OneLake call", async () => {
        const w = await world();
        expect(await answerRead(await w.call(VIEWER), MANAGE, LOG, w.deps)).toMatchObject({ configured: true, canWrite: false, who: "viewer@contoso.example", entries: [], reason: "" });
        const calls = w.calls.length;
        expect(await answerWrite(newEntry, await w.call(VIEWER), MANAGE, LOG, w.deps)).toEqual({ ok: false, reason: expect.stringMatching(/^Only the demo's operators write in the incident log/) });
        expect(w.calls).toHaveLength(calls);
        expect((await answerRead(await w.call(), MANAGE, LOG, w.deps)).canWrite).toBe(true);
    });

    it("keeps each change as a new file, create-only, with who and when, its hash chain, and never an object ID in an answer", async () => {
        const w = await world();
        const created = await answerWrite(newEntry, await w.call(), MANAGE, LOG, w.deps);
        expect(created).toMatchObject({ ok: true, entry: { id: ENTRY, seq: 1, title: "T3 CPU at 98%", status: "open", targets: ["T3"], startedAt: "2026-12-09T20:45:00.000Z", rcaKey: "T3-cpu-20261209T204500Z", createdBy: "ops@contoso.example", updatedBy: "ops@contoso.example" } });
        const put = w.calls.find((c) => c.method === "PUT")!;
        expect(put.url).toBe(`${BLOB_HOST}${FOLDER}/${ENTRY}/000001.json`);
        expect(put.headers).toMatchObject({ Authorization: `Bearer ${STORAGE_TOKEN}`, "If-None-Match": "*", "x-ms-blob-type": "BlockBlob", "x-ms-version": "2021-06-08" });
        const first = w.files.get(`${FOLDER}/${ENTRY}/000001.json`)!.text;
        expect(JSON.parse(first)).toMatchObject({ seq: 1, prev: "", by: { name: "ops@contoso.example", objectId: OPERATOR } });
        w.tick(60_000);
        const changed = await answerWrite({ entryId: ENTRY, baseSeq: 1, set: { status: "investigating", owner: "DBA on call" }, note: "Looking at the plan." }, await w.call(), MANAGE, LOG, w.deps);
        expect(changed).toMatchObject({ ok: true, entry: { seq: 2, status: "investigating", owner: "DBA on call", noteCount: 1, notes: [{ by: "ops@contoso.example", text: "Looking at the plan." }] } });
        expect(JSON.parse(w.files.get(`${FOLDER}/${ENTRY}/000002.json`)!.text).prev).toBe(await sha256(first));
        expect(JSON.stringify([created, changed])).not.toContain(OPERATOR);
        expect(w.deps.audit).toHaveBeenLastCalledWith(expect.stringMatching(new RegExp(`^caller ${OPERATOR}, entry ${ENTRY}, change 2, sha256 [0-9a-f]{16}$`)));
        expect(JSON.stringify(w.deps.audit.mock.calls)).not.toContain("Looking at the plan");
        // Every OneLake call stays in the log's folder, and follows no redirect.
        for (const c of w.calls) {
            const url = new URL(c.url);
            const inFolder = url.origin === BLOB_HOST ? url.pathname.startsWith(`${FOLDER}/`) : url.pathname.startsWith(`${FOLDER}/`) || (url.pathname === `/${LAKE_WS}` && (url.searchParams.get("directory") ?? "").startsWith(`${LAKEHOUSE}/${LOG_FOLDER}`));
            expect(inFolder, c.url).toBe(true);
            expect(c.redirect).toBe("error");
        }
        const detail = await answerEntry(ENTRY, await w.call(VIEWER), MANAGE, LOG, w.deps);
        expect(detail).toMatchObject({ ok: true, entry: { seq: 2, changes: [{ seq: 1, by: "ops@contoso.example" }, { seq: 2, what: ["status: investigating", "owner: DBA on call", "a note"] }] } });
        expect(detail.entry?.tampered).toBeUndefined();
        expect(JSON.stringify(detail)).not.toContain(OPERATOR);
    });

    it("refuses a field change from an older view, with who changed it since, and adds a note either way", async () => {
        const w = await world();
        await answerWrite(newEntry, await w.call(), MANAGE, LOG, w.deps);
        await answerWrite({ entryId: ENTRY, baseSeq: 1, set: { status: "investigating" } }, await w.call(), MANAGE, LOG, w.deps);
        const stale = await answerWrite({ entryId: ENTRY, baseSeq: 1, set: { status: "resolved" } }, await w.call(), MANAGE, LOG, w.deps);
        expect(stale).toMatchObject({ ok: false, conflict: { by: "ops@contoso.example" }, reason: expect.stringMatching(/^ops@contoso\.example changed this entry at .+, after the view this change was made from/) });
        expect(await answerWrite({ entryId: ENTRY, baseSeq: 1, note: "Resolved by forcing the last good plan." }, await w.call(), MANAGE, LOG, w.deps)).toMatchObject({ ok: true, entry: { seq: 3, status: "investigating", noteCount: 1 } });
    });

    it("takes the next number when another write took this one, applying the change to the newest state", async () => {
        const w = await world({ raceAt: 2 });
        await answerWrite(newEntry, await w.call(), MANAGE, LOG, w.deps);
        const answer = await answerWrite({ entryId: ENTRY, note: "Paged the app team." }, await w.call(), MANAGE, LOG, w.deps);
        expect(answer).toMatchObject({ ok: true, entry: { seq: 3, noteCount: 2 } });
        expect(answer.entry?.notes.map((n) => n.text)).toEqual(["On it.", "Paged the app team."]);
        expect((await answerEntry(ENTRY, await w.call(), MANAGE, LOG, w.deps)).entry?.tampered).toBeUndefined();
    });

    it("counts a write that OneLake answered with rejected headers as failed, and never passes a storage answer's body on", async () => {
        const rejected = await world({ rejected: "If-None-Match" });
        expect(await answerWrite(newEntry, await rejected.call(), MANAGE, LOG, rejected.deps)).toMatchObject({ ok: false, reason: expect.stringMatching(/^OneLake ignored If-None-Match on the write/) });
        const refused = await world({ putAnswer: () => new Response("<Error><Message>internal detail 7f3a</Message></Error>", { status: 403 }) });
        const answer = await answerWrite(newEntry, await refused.call(), MANAGE, LOG, refused.deps);
        expect(answer).toEqual({ ok: false, reason: "OneLake didn't keep the change (HTTP 403)." });
    });

    it("accepts only canonical entry IDs and change numbers, so no address leaves the log's folder", async () => {
        const w = await world();
        for (const id of ["../../other", "%2e%2e%2fother", "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", `${ENTRY}/..`, "", 1]) {
            expect(await answerEntry(id, await w.call(), MANAGE, LOG, w.deps)).toEqual({ ok: false, reason: "That isn't an entry of the log." });
            expect(await answerWrite({ entryId: id, note: "x" }, await w.call(), MANAGE, LOG, w.deps)).toMatchObject({ ok: false, reason: "That isn't an entry of the log." });
        }
        expect(w.calls).toHaveLength(0);
        expect(() => logUrl(LOG, BLOB_HOST, ENTRY, 501)).toThrow();
        expect(() => logUrl(LOG, BLOB_HOST, "..", 1)).toThrow();
        expect(() => logUrl({ workspaceId: "..", lakehouseId: LAKEHOUSE }, BLOB_HOST)).toThrow();
        expect(logUrl(LOG, BLOB_HOST, ENTRY, 7).href).toBe(`${BLOB_HOST}${FOLDER}/${ENTRY}/000007.json`);
    });

    it("keeps plain text within its bounds, https links without credentials, and no secret", () => {
        const ok = (input: unknown) => checkChange(input, NOW);
        expect(ok({ set: { title: "  T1\u0007 blocked\n twice " } })).toMatchObject({ ok: true, change: { set: { title: "T1 blocked twice" } } });
        expect(ok({ entryId: ENTRY, note: "line one\r\n\tline two\u202e" })).toMatchObject({ ok: true, change: { note: "line one\n line two" } });
        expect(ok({ set: { title: "x".repeat(121) } })).toMatchObject({ ok: false });
        expect(ok({ set: { title: "Fine", status: "closed" } })).toMatchObject({ ok: false, reason: "The status is open, investigating, or resolved." });
        expect(ok({ set: { title: "Fine", targets: ["T1", "T9"] } })).toMatchObject({ ok: false });
        expect(ok({ set: { title: "Fine", startedAt: "2019-12-31T00:00:00Z" } })).toMatchObject({ ok: false });
        expect(ok({ set: { title: "Fine", rcaKey: "T1-cpu-<script>" } })).toMatchObject({ ok: false });
        expect(ok({ set: { title: "Fine" }, objectId: OPERATOR })).toMatchObject({ ok: false, reason: "Unknown fields: objectId." });
        expect(ok({ entryId: ENTRY, set: { status: "resolved" } })).toMatchObject({ ok: false, reason: expect.stringMatching(/names the view/) });
        expect(ok({ note: "no title" })).toMatchObject({ ok: false, reason: "A new entry needs a title." });
        expect(ok({ entryId: ENTRY, link: { label: "Postmortem", url: "https://contoso.sharepoint.example/pm/123" } })).toMatchObject({ ok: true });
        for (const url of ["http://contoso.example/pm", "javascript:alert(1)", "https://user:pw@contoso.example/pm", `https://contoso.example/${"x".repeat(500)}`]) {
            expect(ok({ entryId: ENTRY, link: { label: "Postmortem", url } }), url).toMatchObject({ ok: false });
        }
        const secrets = [["pass", "word", "=", "hunter2-not-real"].join(""), ["Account", "Key=", "abc123"].join(""), ["e", "yJ", "hbGciOiJIUzI1NiJ9", ".", "eyJzdWIiOiIxIn0", ".", "c2lnbmF0dXJlMDE"].join(""), ["gh", "p_", "a".repeat(36)].join("")];
        for (const secret of secrets) {
            expect(looksSecret(secret)).toBe(true);
            expect(ok({ entryId: ENTRY, note: `see ${secret}` })).toMatchObject({ ok: false, reason: expect.stringMatching(/^That looks like a secret/) });
        }
        expect(looksSecret("The password policy blocked the login at 21:47.")).toBe(false);
    });

    it("reads what's stored without merging it, and says when an entry was changed outside the app", async () => {
        const w = await world();
        await answerWrite(newEntry, await w.call(), MANAGE, LOG, w.deps);
        await answerWrite({ entryId: ENTRY, baseSeq: 1, set: { status: "resolved" } }, await w.call(), MANAGE, LOG, w.deps);
        // Someone with the workspace's access rewrites who made the first change: the chain and the state no longer agree.
        const path = `${FOLDER}/${ENTRY}/000001.json`;
        const first = JSON.parse(w.files.get(path)!.text);
        w.files.set(path, { text: JSON.stringify({ ...first, by: { ...first.by, name: "someone-else@contoso.example" } }), modified: NOW });
        expect((await answerEntry(ENTRY, await w.call(), MANAGE, LOG, w.deps)).entry?.tampered).toBe("This entry was changed outside the app, from change 1.");
        // A stored __proto__ reaches no object.
        const second = `${FOLDER}/${ENTRY}/000002.json`;
        w.files.set(second, { text: w.files.get(second)!.text.replace('"state":{', '"state":{"__proto__":{"polluted":true},'), modified: NOW });
        await answerRead(await w.call(), MANAGE, LOG, w.deps);
        await answerEntry(ENTRY, await w.call(), MANAGE, LOG, w.deps);
        expect(({} as Record<string, unknown>).polluted).toBeUndefined();
    });

    it("lists each entry's newest change, newest first, with its newest notes", async () => {
        const w = await world();
        await answerWrite(newEntry, await w.call(), MANAGE, LOG, w.deps);
        for (let i = 1; i <= LIST_NOTES + 2; i++) {
            w.tick(1000);
            await answerWrite({ entryId: ENTRY, note: `note ${i}` }, await w.call(), MANAGE, LOG, w.deps);
        }
        w.tick(1000);
        await answerWrite({ set: { title: "T5 throttled", targets: ["T5"] } }, await w.call(), MANAGE, LOG, w.deps);
        const read = await answerRead(await w.call(VIEWER), MANAGE, LOG, w.deps);
        expect(read.entries.map((e) => e.title)).toEqual(["T5 throttled", "T3 CPU at 98%"]);
        const t3 = read.entries[1];
        expect(t3).toMatchObject({ seq: LIST_NOTES + 3, noteCount: LIST_NOTES + 2 });
        expect(t3.notes.map((n) => n.text)).toEqual(Array.from({ length: LIST_NOTES }, (_, i) => `note ${i + 3}`));
        expect(JSON.stringify(read)).not.toContain(OPERATOR);
    });
});

// The app's side (src/lib/incident-log-client.ts): one read shared for a minute by the page, Root cause, the postmortem,
// and Ask; what a postmortem's minutes take from it; and what Log it takes from a detected incident.
describe("the incident log's client", () => {
    const readAnswer = { configured: true, canWrite: false, who: "viewer@contoso.example", reason: "", entries: [], truncated: false, at: "2026-12-09T21:00:00.000Z" };

    it("shares one read for a minute, reads again when asked, after a failure, or after a write, and says when the functions aren't there", async () => {
        let now = NOW;
        const invoke = {
            incidentLogRead: vi.fn(async () => JSON.stringify(readAnswer)),
            incidentLogWrite: vi.fn<(input: unknown, options?: unknown) => Promise<unknown>>(async () => ({ ok: false, reason: "Only the demo's operators write in the incident log." })),
        };
        const client = { functions: { incidentLogRead: { invoke: invoke.incidentLogRead }, incidentLogWrite: { invoke: invoke.incidentLogWrite } } };
        const api = functionsIncidentLogApi(client, () => now);
        expect(await api.read()).toEqual(readAnswer);
        await api.read();
        expect(invoke.incidentLogRead).toHaveBeenCalledTimes(1);
        await api.read({ fresh: true });
        expect(invoke.incidentLogRead).toHaveBeenCalledTimes(2);
        now += READ_KEPT_MS;
        await api.read();
        expect(invoke.incidentLogRead).toHaveBeenCalledTimes(3);
        // A write, kept or not, sends the change as the function's one parameter, and the next read asks again.
        await api.write({ entryId: ENTRY, note: "x" });
        expect(invoke.incidentLogWrite).toHaveBeenCalledWith({ change: { entryId: ENTRY, note: "x" } }, { timeoutMs: LOG_TIMEOUT_MS });
        await api.read();
        expect(invoke.incidentLogRead).toHaveBeenCalledTimes(4);
        // A read that failed isn't kept.
        invoke.incidentLogRead.mockRejectedValueOnce(new Error("timed out"));
        await expect(api.read({ fresh: true })).rejects.toThrow("The incident log didn't answer just now (timed out).");
        await api.read();
        expect(invoke.incidentLogRead).toHaveBeenCalledTimes(6);
        // Without the functions: missing, said with the deploy that adds them.
        const missing = await functionsIncidentLogApi({ functions: {} }).entry(ENTRY).catch((err: unknown) => err);
        expect(missing).toBeInstanceOf(LogUnreachable);
        expect(missing).toMatchObject({ missing: true, message: LOG_MISSING });
    });

    it("takes the entries about a postmortem's minutes by their times or their detected incident, and Log it's fields from the detector only", () => {
        const from = new Date("2026-12-09T20:00:00Z");
        const to = new Date("2026-12-09T21:30:00Z");
        const entry = (id: string, extra: Partial<EntryView>): EntryView => ({ id, seq: 1, updatedAt: "", updatedBy: "", title: id, status: "open", owner: "", targets: [], startedAt: null, endedAt: null, rcaKey: null, sessionId: null, createdAt: "", createdBy: "", notes: [], links: [], noteCount: 0, ...extra });
        const entries = [
            entry("inside", { startedAt: "2026-12-09T20:45:00Z", endedAt: "2026-12-09T21:00:00Z" }),
            entry("ongoing", { startedAt: "2026-12-09T18:00:00Z" }),
            entry("before", { startedAt: "2026-12-09T18:00:00Z", endedAt: "2026-12-09T19:59:00Z" }),
            entry("after", { startedAt: "2026-12-09T21:31:00Z" }),
            entry("named", { rcaKey: "T3-cpu-20261209T204500Z" }),
            entry("named elsewhere", { rcaKey: "T3-cpu-20261208T204500Z" }),
            entry("no times", {}),
        ];
        expect(entriesAbout(entries, from, to, new Date("2026-12-09T22:00:00Z")).map((e) => e.id)).toEqual(["inside", "ongoing", "named"]);
        expect(keyStart("T4-replica-replica_lag-20261209T204500Z")).toEqual(new Date("2026-12-09T20:45:00Z"));
        expect(keyStart("T3-cpu")).toBeNull();
        expect(entryFromIncident({ key: "T3-cpu-20261209T204500Z", target: "T3", signal: "CPU", start: "2026-12-09T20:45:00.000Z", end: null })).toEqual({
            set: { title: "T3: CPU", status: "open", targets: ["T3"], startedAt: "2026-12-09T20:45:00.000Z", endedAt: null, rcaKey: "T3-cpu-20261209T204500Z" },
        });
        expect(checkChange(entryFromIncident({ key: "T3-cpu-20261209T204500Z", target: "T3", signal: "CPU", start: "2026-12-09T20:45:00.000Z", end: null }), NOW)).toMatchObject({ ok: true });
        expect(logStateOf({ ...readAnswer, configured: false, who: "" })).toBe("not-set-up");
        expect(logStateOf({ ...readAnswer, who: "", reason: "The app couldn't confirm who you are." })).toBe("unavailable");
        expect(logStateOf(readAnswer)).toBe("ready");
    });
});
