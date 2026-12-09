// The local preview's Incident RCA (ADR 0031), answering the RCA's own DAX the way the history model would, with the
// model's column names: T1 from the contract's fixture (shifted into the sample session's second blocking beat), and T4
// with its replica from a real capture (data/pg-local.evidence.json: the repo's runner against a local PostgreSQL 18.6
// primary and hot standby on 2026-11-20, a chain, a deadlock, and a replay stall, found blind; its module names since
// renamed to the workload's realistic ones, ADR 0031 decision 6), shifted onto the sample's replica lag. Query Store's
// evidence, the sidecar (FE2 item 11b): T3's showcase regression by the showcase's own timing (rca/testdata/showcase-t3.ts,
// which the sample session's T3 beats follow), with the contract fixture's plan shapes, and T4's from the contract fixture,
// shifted onto T4's chain. Preview only: Vite builds only index.html, so none of this ships; vite.config.ts lets it read
// rca/fixtures.

import t1Text from "../../../../rca/fixtures/t1-blocking-chain.evidence.json?raw";
import t3SidecarText from "../../../../rca/fixtures/t3-plan-regression.sidecar.json?raw";
import t4SidecarText from "../../../../rca/fixtures/t4-query-store.sidecar.json?raw";
import pgText from "./data/pg-local.evidence.json?raw";
import type { QuerySpec } from "@/data/queries";
import type { Row } from "@/data/query-client";
import { NEWEST_BIN_DAX } from "@/rca/client";
import { RCA_PRESENCE_DAX, SIDECAR_PRESENCE_DAX } from "@/rca/loader";
import { decodeSidecar, parseExact, SIDECAR_MEMBER, type SidecarEvidence } from "@/rca/sidecar";
import { RCA_SPEC, SIDECAR_SPEC, SIDECAR_TABLES, type RcaTableKey, type TableSpec } from "@/rca/spec";
import { showcaseAt, showcaseCycle3 } from "@/rca/testdata/showcase-t3";
import { sampleRows } from "./sample-data";
import { SESSION_END, SESSION_START } from "./sample-session";

interface FixtureDocument {
    epochUtc: string;
    strings: string[];
    tables: Record<string, { rows: number; columns: Record<string, unknown[]> }>;
}

/** Each document, the targets the preview takes from it, and its shift onto the sample session's 17 Nov. */
const DOCUMENTS: ReadonlyArray<{ text: string; targets: readonly string[]; shift: number }> = [
    { text: t1Text, targets: ["T1"], shift: Date.UTC(2026, 10, 17, 14, 2, 30) - Date.UTC(2026, 10, 20, 16, 52, 30) },
    { text: pgText, targets: ["T4", "T4-replica"], shift: Date.UTC(2026, 10, 17, 14, 22, 0) - Date.UTC(2026, 10, 20, 22, 30, 20) },
];

const TABLES = Object.keys(RCA_SPEC) as RcaTableKey[];

/** A row with its time and target; an interval's row (RCA Coverage, RCA Waits) also has its end. */
interface SampleRow {
    at: number;
    end: number | null;
    target: string;
    row: Row;
}

let cached: Map<string, SampleRow[]> | null = null;

/** The detection tables' rows by model table, each with its time and target, keyed by the model's column names. */
function modelRows(): Map<string, SampleRow[]> {
    if (cached) return cached;
    const out = new Map<string, SampleRow[]>();
    for (const { text, targets, shift } of DOCUMENTS) {
        const doc = JSON.parse(text) as FixtureDocument;
        const epoch = Date.parse(doc.epochUtc);
        for (const key of TABLES) {
            const spec = RCA_SPEC[key];
            const table = doc.tables[spec.lake];
            if (!table) continue;
            const fields = spec.fields as Record<string, { lake: string; model: string; kind: string }>;
            const timeField = fields[spec.time as string];
            const endField = spec.time === "from" ? fields.to : undefined;
            const list = out.get(spec.model) ?? [];
            for (let i = 0; i < table.rows; i++) {
                const targetIndex = table.columns.target?.[i];
                const target = typeof targetIndex === "number" ? doc.strings[targetIndex] : "";
                if (!targets.includes(target)) continue;
                const row: Row = {};
                for (const def of Object.values(fields)) {
                    const raw = table.columns[def.lake]?.[i];
                    if (raw === null || raw === undefined) row[def.model] = null;
                    else if (def.kind === "string") row[def.model] = doc.strings[raw as number];
                    else if (def.kind === "timestamp") row[def.model] = new Date(epoch + (raw as number) + shift).toISOString();
                    else row[def.model] = raw;
                }
                const at = Date.parse(String(row[timeField.model]));
                const end = endField && row[endField.model] ? Date.parse(String(row[endField.model])) : null;
                list.push({ at, end, target, row });
            }
            out.set(spec.model, list);
        }
    }
    for (const { sidecar, shift } of sampleSidecars()) addSidecar(out, sidecar, shift);
    cached = out;
    return out;
}

/** A clock time in a capture's words ("17:15 to 17:20"), shifted with its rows. */
const shiftClock = (text: string, shift: number) =>
    text.replace(/\b([01]\d|2[0-3]):([0-5]\d)\b/g, (_m, h: string, m: string) => {
        const minutes = (((Number(h) * 60 + Number(m) + Math.round(shift / 60_000)) % 1440) + 1440) % 1440;
        return `${String(Math.floor(minutes / 60)).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`;
    });

/**
 * The sample's Query Store evidence: T3's showcase regression, its Database Agent beat's change at minute 33 and the force
 * at minute 55, then the plan's return in the third cycle, with the steady query's baseline and a coverage row for the
 * session; and T4's lock waits from the contract fixture, its 17:00 interval on the 14:15 one that holds T4's chain.
 */
function sampleSidecars(): Array<{ sidecar: SidecarEvidence; shift: number }> {
    const t3 = showcaseCycle3();
    const fixture = decodeSidecar(parseExact(t3SidecarText)).sidecar;
    // The contract fixture's plan shapes for the showcase's two plans, which have the same IDs.
    const shapes = new Map(fixture.plans.map((p) => [p.planId, p]));
    t3.plans = t3.plans.map((p) => ({ ...p, summary: shapes.get(p.planId)?.summary, estimatedCost: shapes.get(p.planId)?.estimatedCost }));
    const coverage = fixture.coverage[0];
    t3.coverage = [{ ...coverage, from: showcaseAt("14:00:00"), to: showcaseAt("15:30:00"), readFrom: showcaseAt("12:45:00"), readTo: showcaseAt("15:45:00") }];
    return [
        { sidecar: t3, shift: SESSION_START - showcaseAt("14:00:00").getTime() },
        { sidecar: decodeSidecar(parseExact(t4SidecarText)).sidecar, shift: Date.UTC(2026, 10, 17, 14, 15) - Date.UTC(2026, 10, 20, 17, 0) },
    ];
}

/**
 * A decoded sidecar's rows, as the history model gives them: its column names, times shifted, IDs as their digits (the
 * loader converts them to text in DAX), and a list as one text. A row with more spans keeps the hull of them all.
 */
function addSidecar(out: Map<string, SampleRow[]>, sidecar: SidecarEvidence, shift: number): void {
    for (const key of SIDECAR_TABLES) {
        const spec: TableSpec = SIDECAR_SPEC[key];
        const list = out.get(spec.model) ?? [];
        for (const item of sidecar[SIDECAR_MEMBER[key]] as unknown as Array<Record<string, unknown>>) {
            const row: Row = {};
            for (const [name, def] of Object.entries(spec.fields)) {
                const v = item[name];
                if (v === undefined || v === null) row[def.model] = null;
                else if (v instanceof Date) row[def.model] = new Date(v.getTime() + shift).toISOString();
                else if (Array.isArray(v)) row[def.model] = v.map((x) => shiftClock(String(x), shift)).join(name === "gaps" ? "\n" : ",");
                else row[def.model] = v as Row[string];
            }
            const time = (field: string) => (row[spec.fields[field].model] ? Date.parse(String(row[spec.fields[field].model])) : null);
            const starts = [spec.time, ...(spec.spans ?? []).map(([s]) => s)].map(time).filter((t): t is number => t !== null);
            const ends = [...(spec.end ? [spec.end] : []), ...(spec.spans ?? []).map(([, e]) => e)].map(time).filter((t): t is number => t !== null);
            list.push({ at: Math.min(...starts), end: ends.length ? Math.max(...ends) : null, target: String(item.target), row });
        }
        out.set(spec.model, list);
    }
}

const BOUND = /(>=|<=) DATE \( (\d+), (\d+), (\d+) \) \+ TIME \( (\d+), (\d+), (\d+) \)/g;

function bounds(dax: string): { from: number; to: number } {
    let from = -Infinity;
    let to = Infinity;
    for (const m of dax.matchAll(BOUND)) {
        const t = Date.UTC(+m[2], +m[3] - 1, +m[4], +m[5], +m[6], +m[7]);
        if (m[1] === ">=") from = t;
        else to = t;
    }
    return { from, to };
}

const list = (text: string | undefined) => (text ?? "").split(",").map((s) => s.trim().replace(/^"|"$/g, "")).filter(Boolean);

/** The sample's answer to the RCA's own queries, or null for any other query. */
export function sampleRcaRows(spec: QuerySpec): Row[] | null {
    if (spec.dax === RCA_PRESENCE_DAX) return [{ Rows: modelRows().get(RCA_SPEC.coverage.model)?.length ?? 0 }];
    if (spec.dax === SIDECAR_PRESENCE_DAX) return [Object.fromEntries(SIDECAR_TABLES.map((key) => [key, modelRows().get(SIDECAR_SPEC[key].model)?.length ?? 0]))];
    if (spec.dax === NEWEST_BIN_DAX) return [{ Newest: new Date(SESSION_END).toISOString() }];
    const table = /CALCULATETABLE \(\s*'(RCA [A-Za-z ]+)'/.exec(spec.dax)?.[1];
    if (table) {
        const { from, to } = bounds(spec.dax);
        const targets = list(/TREATAS \( \{ ([^}]*) \}, 'Target'\[Target Key\] \)/.exec(spec.dax)?.[1]);
        // The plans' reads name their queries (loader.ts's planDaxQueries), newest first.
        const ids = /\[Query ID\] IN \{ ([^}]*) \}/.exec(spec.dax)?.[1];
        const queryIds = ids === undefined ? null : list(ids);
        const newestFirst = /\nORDER BY .* DESC$/.test(spec.dax);
        return (modelRows().get(table) ?? [])
            // As the history model answers rcaDax: an interval when it overlaps the window, any other row when its time is in it.
            .filter((r) => (r.end !== null ? r.end >= from : r.at >= from) && r.at <= to && (targets.length === 0 || targets.includes(r.target)))
            .filter((r) => queryIds === null || queryIds.includes(String(r.row["Query ID"])))
            .sort((a, b) => (newestFirst ? b.at - a.at : a.at - b.at))
            .map((r) => r.row);
    }
    if (spec.dax.includes(`'Telemetry Snapshots'[Analysis Key] IN { "postgresql", "cosmosdb" }`)) {
        const { from, to } = bounds(spec.dax);
        const targets = list(/'Telemetry Snapshots'\[Target Key\] IN \{ ([^}]*) \}/.exec(spec.dax)?.[1]);
        const monitor: Row[] = [...sampleRows({ ...spec, id: "postgres-series" }), ...sampleRows({ ...spec, id: "cosmos-series" }).map((r): Row => ({ TargetKey: "T5", ...r }))];
        return monitor.filter((r) => {
            const at = Date.parse(String(r.Bucket).endsWith("Z") ? String(r.Bucket) : `${String(r.Bucket)}Z`);
            return at >= from && at <= to && targets.includes(String(r.TargetKey));
        });
    }
    return null;
}
