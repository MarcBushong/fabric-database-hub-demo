import { describe, expect, it } from "vitest";

import { newestVerdict, readMark, readinessReadsQuery, toReadinessReads } from "./readiness-history";

const row = (readAt: string, source: string, type: string, readiness: string, over: Record<string, unknown> = {}) => ({
    ReadId: `${source}:${readAt.replace(/[-:]/g, "")}Z`,
    Source: source,
    SessionId: source === "session" ? "b7d41e09" : "",
    ReadAt: readAt,
    Resource: "arcsql01",
    Enabled: true,
    AssessedAt: "2026-12-06T23:00:00",
    TargetType: type,
    Readiness: readiness,
    Tier: "",
    VCores: null,
    ...over,
});

describe("T2's readiness at every session (item 10)", () => {
    it("groups the history's rows into reads, newest first, each with its readiness and recommended size per Azure SQL target", () => {
        const reads = toReadinessReads([
            row("2026-12-08T15:05:00", "session", "azureSqlDatabase", "Not Ready"),
            row("2026-12-08T15:05:00", "session", "azureSqlManagedInstance", "Ready", { Tier: "General Purpose", VCores: 4 }),
            row("2026-12-09T09:00:00", "deploy", "azureSqlDatabase", "Ready", { VCores: 2 }),
            // A read before Azure assessed T2: one row, with no target type.
            row("2026-12-01T09:00:00", "deploy", "", "", { AssessedAt: null }),
            // Out of the contract's shape: left out.
            row("2026-12-09T10:00:00", "deploy", "azureSqlDatabase", "Ready", { Resource: "/subscriptions/x" }),
        ]);
        expect(reads.map((r) => [r.source, r.readAt.toISOString(), r.targets, r.recommended])).toEqual([
            ["deploy", "2026-12-09T09:00:00.000Z", { azureSqlDatabase: "Ready" }, { azureSqlDatabase: "2 vCores" }],
            ["session", "2026-12-08T15:05:00.000Z", { azureSqlDatabase: "Not Ready", azureSqlManagedInstance: "Ready" }, { azureSqlManagedInstance: "General Purpose, 4 vCores" }],
            ["deploy", "2026-12-01T09:00:00.000Z", {}, {}],
        ]);
        expect(reads.map((r) => readMark(r).text)).toEqual(["Ready for 1 of 1", "Ready for 1 of 2", "Not assessed yet"]);
    });

    it("shows the newest verdict: the history's latest read when it's newer than the one saved at deploy, else that one", () => {
        const [latest] = toReadinessReads([row("2026-12-08T15:05:00", "session", "azureSqlDatabase", "Ready")]);
        const saved = { resource: "arcsql01", readAt: "2026-12-07T09:00:00Z", enabled: true, uploadedAt: null, targets: { azureSqlDatabase: "Not Ready" }, recommended: {} };
        expect(newestVerdict(latest, saved)).toMatchObject({ origin: "history", by: "a session's stop", migration: { ready: ["Azure SQL Database"] } });
        expect(newestVerdict(latest, { ...saved, readAt: "2026-12-09T09:00:00Z" })).toMatchObject({ origin: "deploy", by: "a deploy", migration: { notReady: ["Azure SQL Database"] } });
        expect(newestVerdict(null, undefined)).toBeNull();
    });

    it("reads up to the period's last day, so the latest verdict can be from before the period", () => {
        const spec = readinessReadsQuery({ from: new Date("2026-12-03T00:00:00Z"), to: new Date("2026-12-09T00:00:00Z") });
        expect(spec.dax).toContain("'Migration Readiness'[Read At UTC] < DATE ( 2026, 12, 9 ) + 1");
        expect(spec.dax).not.toMatch(/>=\s*DATE/);
    });
});
