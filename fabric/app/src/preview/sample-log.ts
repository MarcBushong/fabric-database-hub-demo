// A sample incident log for the local preview (ADR 0032): the log's three calls in memory, with the function's own checks
// (checkChange) and state (applyChange), for a sample operator or viewer. Made-up entries: no IDs or names from a real
// deployment.

import { applyChange, changeWords, checkChange, LIST_NOTES, type EntryDetail, type EntryState, type LogChange } from "../../rayfin/functions/src/incident-log-core";
import type { IncidentLogApi, LogReadAnswer } from "../lib/incident-log-client";

interface Change {
    seq: number;
    at: string;
    by: string;
    change: LogChange;
    state: EntryState;
}

const sampleId = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

/** The log's calls for the preview: `operator` writes, anyone else reads. */
export function sampleIncidentLog({ operator, who = "presenter@contoso.example", now = Date.now }: { operator: boolean; who?: string; now?: () => number }): IncidentLogApi {
    const entries = new Map<string, Change[]>();
    let made = 0;
    const iso = (minutesAgo: number) => new Date(now() - minutesAgo * 60_000).toISOString();
    const add = (id: string, by: string, change: LogChange, at: string) => {
        const changes = entries.get(id) ?? [];
        const prior = changes[changes.length - 1];
        changes.push({ seq: changes.length + 1, at, by, change, state: applyChange(prior ? prior.state : null, change, by, at) });
        entries.set(id, changes);
    };
    const first = sampleId(++made);
    add(first, "dba@contoso.example", { set: { title: "T3: CPU", status: "open", targets: ["T3"], startedAt: iso(70), endedAt: null } }, iso(60));
    add(first, "dba@contoso.example", { set: { status: "investigating", owner: "DBA on call" }, note: "Appointments are slow. The plan for the booking search changed; checking Query Store." }, iso(45));
    const second = sampleId(++made);
    add(second, "platform@contoso.example", { set: { title: "T5: throttling (429s)", status: "open", targets: ["T5"], startedAt: iso(300), endedAt: iso(270) } }, iso(280));
    add(second, "platform@contoso.example", { note: "Patient events hit 100 % normalized RU on one partition." }, iso(275));
    add(second, "platform@contoso.example", { set: { status: "resolved", owner: "Platform team" }, link: { label: "Postmortem", url: "https://contoso.example/postmortems/patient-events" } }, iso(240));

    const view = (id: string, changes: Change[], notes: "newest" | "all") => {
        const newest = changes[changes.length - 1];
        const s = newest.state;
        return { id, seq: newest.seq, updatedAt: newest.at, updatedBy: newest.by, ...s, notes: notes === "all" ? s.notes : s.notes.slice(-LIST_NOTES), noteCount: s.notes.length };
    };
    const answer = (): LogReadAnswer => ({
        configured: true,
        canWrite: operator,
        who,
        reason: "",
        entries: [...entries.entries()].map(([id, changes]) => view(id, changes, "newest")).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)),
        truncated: false,
        at: new Date(now()).toISOString(),
    });
    return {
        read: async () => answer(),
        entry: async (entryId) => {
            const changes = entries.get(entryId);
            if (!changes) return { ok: false, reason: "No entry of the log has that ID." };
            const entry: EntryDetail = { ...view(entryId, changes, "all"), changes: changes.map((c) => ({ seq: c.seq, at: c.at, by: c.by, what: changeWords(c.change) })) };
            return { ok: true, reason: "", entry };
        },
        write: async (input) => {
            if (!operator) return { ok: false, reason: "Only the demo's operators write in the incident log: the deployer and the members of its admin group. Everyone who can open the app reads it." };
            const checked = checkChange(input, now());
            if (!checked.ok) return { ok: false, reason: checked.reason };
            const id = checked.entryId ?? sampleId(++made);
            if (checked.entryId && !entries.has(id)) return { ok: false, reason: "No entry of the log has that ID." };
            add(id, who, checked.change, new Date(now()).toISOString());
            return { ok: true, reason: "", entry: view(id, entries.get(id) ?? [], "newest") };
        },
    };
}
