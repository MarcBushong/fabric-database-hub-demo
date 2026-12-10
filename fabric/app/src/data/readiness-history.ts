// T2's migration readiness at every session (item 10; ADR 0030's amendment of 2026-12-09, section 2): the history's reads
// of its SQL Server instance enabled by Azure Arc, one row per read and Azure SQL target type, from the session control's
// stop, stop-demo.ps1 -SaveHistory, and each deploy. A history from before them has no Migration Readiness table: the
// views keep the verdict saved at deploy (dbhub-app.json's t2Migration), labeled as such.

import { daxDate, type DateWindow } from "@/lib/dax";
import { toDate } from "@/lib/format";
import { savedMigration, type LiveMigration } from "@/lib/live-findings";
import type { DeployedMigration } from "@/lib/runtime-config";
import type { QuerySpec } from "./queries";
import type { Row } from "./query-client";

/** The newest reads the views take: about 200 reads, past any period the filter offers. */
export const READINESS_ROW_LIMIT = 600;

/** T2's readiness reads up to the period's last day, newest first: the newest is the latest verdict, even from before the period. */
export function readinessReadsQuery(window: DateWindow | null): QuerySpec {
    const table = window ? `FILTER ( 'Migration Readiness', 'Migration Readiness'[Read At UTC] < ${daxDate(window.to)} + 1 )` : "'Migration Readiness'";
    return {
        id: "migration-readiness",
        title: "T2's migration readiness, read at each session's stop and each deploy",
        rowLimit: READINESS_ROW_LIMIT + 10,
        params: { to: window ? window.to.toISOString().slice(0, 10) : null },
        mayBeEmpty: "Until a session's stop, stop-demo.ps1 -SaveHistory, or a deploy reads T2's assessment into the history.",
        dax: `EVALUATE
TOPN (
    ${READINESS_ROW_LIMIT},
    SELECTCOLUMNS (
        ${table},
        "ReadId", 'Migration Readiness'[Read ID],
        "Source", 'Migration Readiness'[Source],
        "SessionId", 'Migration Readiness'[Session ID],
        "ReadAt", 'Migration Readiness'[Read At UTC],
        "Resource", 'Migration Readiness'[Resource Name],
        "Enabled", 'Migration Readiness'[Assessment Enabled],
        "AssessedAt", 'Migration Readiness'[Assessed At UTC],
        "TargetType", 'Migration Readiness'[Target Type],
        "Readiness", 'Migration Readiness'[Readiness],
        "Tier", 'Migration Readiness'[Recommended Tier],
        "VCores", 'Migration Readiness'[Recommended vCores]
    ),
    [ReadAt], DESC
)
ORDER BY [ReadAt] DESC, [TargetType]`,
        columns: [
            { key: "ReadAt", label: "Read at (UTC)", kind: "datetime" },
            { key: "Source", label: "Read by", kind: "text" },
            { key: "Resource", label: "SQL Server instance", kind: "text" },
            { key: "TargetType", label: "Azure SQL target", kind: "text" },
            { key: "Readiness", label: "Readiness", kind: "text" },
            { key: "Tier", label: "Recommended tier", kind: "text" },
            { key: "VCores", label: "Recommended vCores", kind: "int" },
            { key: "AssessedAt", label: "Assessed at (UTC)", kind: "datetime" },
        ],
    };
}

/** One read of T2's assessment, with its readiness per Azure SQL target type. */
export interface ReadinessRead {
    readId: string;
    /** session (the session control's stop), stop (stop-demo.ps1 -SaveHistory), or deploy. */
    source: string;
    sessionId: string;
    readAt: Date;
    resource: string;
    enabled: boolean;
    /** When Azure Arc last uploaded the assessment; null until it has. */
    assessedAt: Date | null;
    /** Readiness per target type, in Azure's names (azureSqlDatabase: "Ready"); empty on a read before Azure assessed T2. */
    targets: Record<string, string>;
    /** The recommended tier and size per target type ("General Purpose, 4 vCores"), when Azure names one. */
    recommended: Record<string, string>;
}

const READ_ID = /^[a-z]{1,16}:\d{8}T\d{6}Z$/;
const SOURCES = new Set(["session", "stop", "deploy"]);
const RESOURCE = /^[A-Za-z0-9._-]{1,128}$/;
const TARGET_TYPE = /^[A-Za-z]{1,64}$/;
const READINESS = /^[A-Za-z][A-Za-z ]{0,31}$/;
const TIER = /^[\w][\w ,.()-]{0,63}$/;

const text = (v: unknown) => (typeof v === "string" ? v.trim() : "");
const flag = (v: unknown) => v === true || v === 1 || (typeof v === "string" && /^true$/i.test(v.trim()));

/** The rows as reads, newest first: one per Read ID, each with its target types; a row out of the contract's shape is left out. */
export function toReadinessReads(rows: readonly Row[]): ReadinessRead[] {
    const reads = new Map<string, ReadinessRead>();
    for (const r of rows) {
        const readId = text(r.ReadId);
        const readAt = toDate(r.ReadAt);
        const resource = text(r.Resource);
        if (!READ_ID.test(readId) || !readAt || !RESOURCE.test(resource)) continue;
        const read = reads.get(readId) ?? {
            readId,
            source: SOURCES.has(text(r.Source)) ? text(r.Source) : "",
            sessionId: /^[A-Za-z0-9-]{1,64}$/.test(text(r.SessionId)) ? text(r.SessionId) : "",
            readAt,
            resource,
            enabled: flag(r.Enabled),
            assessedAt: toDate(r.AssessedAt),
            targets: {},
            recommended: {},
        };
        const type = text(r.TargetType);
        const readiness = text(r.Readiness);
        if (TARGET_TYPE.test(type) && READINESS.test(readiness) && Object.keys(read.targets).length < 8) {
            read.targets[type] = readiness;
            const tier = TIER.test(text(r.Tier)) ? text(r.Tier) : "";
            const vcores = typeof r.VCores === "number" && Number.isInteger(r.VCores) && r.VCores > 0 && r.VCores <= 1024 ? r.VCores : null;
            const size = [tier, vcores !== null ? `${vcores} vCore${vcores === 1 ? "" : "s"}` : ""].filter(Boolean).join(", ");
            if (size) read.recommended[type] = size;
        }
        reads.set(readId, read);
    }
    return [...reads.values()].sort((a, b) => b.readAt.getTime() - a.readAt.getTime());
}

/** A read in the shape of the verdict saved at deploy, so the card and the executive view show both alike. */
export function asDeployedMigration(read: ReadinessRead): DeployedMigration {
    return { resource: read.resource, readAt: read.readAt.toISOString(), enabled: read.enabled, uploadedAt: read.assessedAt ? read.assessedAt.toISOString() : null, targets: read.targets, recommended: read.recommended };
}

/** Who read it, in words. */
export function readSourceText(source: string): string {
    if (source === "session") return "a session's stop";
    if (source === "stop") return "stop-demo.ps1 -SaveHistory";
    if (source === "deploy") return "a deploy";
    return "a read";
}

/** T2's verdict to show: the newest of the history's latest read and the one saved at deploy. */
export interface ReadinessVerdict {
    migration: LiveMigration;
    at: Date;
    /** Its time as its source wrote it: the deploy file's own text, or the read's instant. */
    atText: string;
    origin: "history" | "deploy";
    /** The history read's source, in words; "a deploy" for the one saved at deploy. */
    by: string;
}

export function newestVerdict(latest: ReadinessRead | null, saved: DeployedMigration | undefined): ReadinessVerdict | null {
    const savedAt = saved ? new Date(saved.readAt) : null;
    if (latest && (!savedAt || latest.readAt.getTime() >= savedAt.getTime())) {
        return { migration: savedMigration(asDeployedMigration(latest)), at: latest.readAt, atText: latest.readAt.toISOString(), origin: "history", by: readSourceText(latest.source) };
    }
    if (saved && savedAt) return { migration: savedMigration(saved), at: savedAt, atText: saved.readAt, origin: "deploy", by: "a deploy" };
    return null;
}

/** One read as a mark of the trend: how many Azure SQL targets were ready, of those Azure assessed. */
export function readMark(read: ReadinessRead): { ready: number; known: number; text: string } {
    const m = savedMigration(asDeployedMigration(read));
    const known = m.ready.length + m.notReady.length;
    return { ready: m.ready.length, known, text: known === 0 ? "Not assessed yet" : `Ready for ${m.ready.length} of ${known}` };
}
