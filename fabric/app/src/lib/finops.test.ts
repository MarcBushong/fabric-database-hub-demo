import { describe, expect, it } from "vitest";

import { costDays, costLens, dayRuns, daysFrom, emptyTitle, formatMoney, moneyText, outcomeText, toCostReads, toCostRows, whyNoCosts, type CostRead, type CostRow } from "./finops";
import type { Plan } from "./scoreboard";

const DEMO = "rg-dbhub-test";
const CONTROL = "rg-dbhub-test-control";

const read = (over: Partial<CostRead>): CostRead => ({ readId: "deploy:20261215T090000Z", source: "deploy", readAt: new Date("2026-12-15T09:00:00Z"), resourceGroup: DEMO, from: "2026-11-14", to: "2026-12-15", outcome: "Read", costRows: 10, ...over });
const row = (day: string, group: CostRow["group"], cost: number, over: Partial<CostRow> = {}): CostRow => ({ day, resourceGroup: DEMO, group, currency: "USD", cost, ...over });
const session = (key: string, start: string, minutes: number): Plan => ({ key, kind: "session", label: `Session ${key}`, start: new Date(start), end: new Date(new Date(start).getTime() + minutes * 60_000), requestedAt: null, status: "Pass", message: "", faults: [] });

describe("the FinOps lens (W2-e)", () => {
    it("never shows a day no read covered as a zero, and tells a partly read day and a read day without cost apart", () => {
        const reads = [read({ to: "2026-12-12" }), read({ resourceGroup: CONTROL, to: "2026-12-10" })];
        const days = costDays(daysFrom("2026-12-09", "2026-12-14"), reads, [row("2026-12-09", "T1", 1.25), row("2026-12-09", "control", 0.25, { resourceGroup: CONTROL }), row("2026-12-11", "T3", 0.5)]);
        expect(days.map((d) => [d.day, d.status, d.total.map((m) => m.amount)])).toEqual([
            ["2026-12-09", "read", [1.5]],
            // Read, and no cost row: no cost that day.
            ["2026-12-10", "read", []],
            ["2026-12-11", "partly", [0.5]],
            ["2026-12-12", "partly", []],
            // No read covered these: no total at all, never 0.
            ["2026-12-13", "notread", []],
            ["2026-12-14", "notread", []],
        ]);
        expect(days[2].missing).toEqual([CONTROL]);
        expect(days[4].missing).toEqual([]);
    });

    it("labels the last 3 days of each resource group's newest read as still changing, from that read only", () => {
        const reads = [read({ to: "2026-12-12", readAt: new Date("2026-12-12T15:00:00Z") }), read({ to: "2026-12-08", readAt: new Date("2026-12-08T09:00:00Z") })];
        const days = costDays(daysFrom("2026-12-05", "2026-12-13"), reads, []);
        expect(days.filter((d) => d.stillChanging).map((d) => d.day)).toEqual(["2026-12-10", "2026-12-11", "2026-12-12"]);
        expect(dayRuns(days.filter((d) => d.stillChanging).map((d) => d.day))).toBe("10 Dec–12 Dec");
    });

    it("keeps currencies apart, shares a day's cost between its sessions, and gives the month to date", () => {
        const lens = costLens({
            period: { from: "2026-12-08", to: "2026-12-10" },
            reads: [read({})],
            rows: [row("2026-12-01", "T1", 4), row("2026-12-08", "T1", 2), row("2026-12-08", "T5", 1, { currency: "EUR" }), row("2026-12-09", "T2", 3), row("2026-12-10", "T3", 1)],
            services: [],
            estimates: [],
            plans: [session("session:a", "2026-12-09T13:30:00Z", 90), session("session:b", "2026-12-09T18:00:00Z", 60), session("session:c", "2026-12-08T10:00:00Z", 60)],
            allReads: 1,
        });
        expect(lens.total).toEqual([
            { currency: "EUR", amount: 1 },
            { currency: "USD", amount: 6 },
        ]);
        expect(moneyText(lens.total)).toBe("€1.00 EUR · $6.00 USD");
        expect(lens.sessionDays).toBe(2);
        expect(lens.perSessionDay).toEqual([
            { currency: "EUR", amount: 0.5 },
            { currency: "USD", amount: 2.5 },
        ]);
        const byKey = Object.fromEntries(lens.sessions.map((s) => [s.key, s]));
        expect(byKey["session:a"]).toMatchObject({ days: ["2026-12-09"], sharedWith: 1, total: [{ currency: "USD", amount: 3 }] });
        expect(byKey["session:c"]).toMatchObject({ sharedWith: 0 });
        expect(lens.month).toMatchObject({ from: "2026-12-01", to: "2026-12-10", read: 10, days: 10, total: [{ currency: "EUR", amount: 1 }, { currency: "USD", amount: 10 }] });
    });

    it("says why there's no cost: no read yet, a refused read, no data for the offer, a failed read, or read with no cost", () => {
        const lensOf = (reads: CostRead[], allReads = reads.length, rows: CostRow[] = []) => costLens({ period: { from: "2026-12-08", to: "2026-12-10" }, reads, rows, services: [], estimates: [], plans: [], allReads });
        expect(lensOf([]).state).toBe("noread");
        expect(lensOf([read({ outcome: "NotGranted", costRows: 0 })]).state).toBe("refused");
        expect(lensOf([read({ outcome: "Unsupported", costRows: 0 })]).state).toBe("unsupported");
        expect(lensOf([read({ outcome: "Failed", costRows: 0 })]).state).toBe("failed");
        expect(lensOf([read({ costRows: 0 })]).state).toBe("nocost");
        // Reads exist, none covers the period: its days are not read, which the page says, never "no read yet".
        const elsewhere = lensOf([], 3);
        expect(elsewhere.state).toBe("ready");
        expect(elsewhere.days.every((d) => d.status === "notread")).toBe(true);
        // A newer refused read beside an older one with costs: the costs show, and the refusal is named.
        const refusedLater = lensOf([read({ outcome: "NotGranted", readAt: new Date("2026-12-16T15:00:00Z"), source: "session", costRows: 0 }), read({})], 2, [row("2026-12-09", "T1", 1)]);
        expect(refusedLater).toMatchObject({ state: "ready", newestAttempt: { outcome: "NotGranted", source: "session" }, asOf: { source: "deploy" } });
    });

    // S2's rehearsal, 2026-12-10: Cost Management answered 3 of 4 session stops' reads with 429s. The history records them
    // as Throttled, and TimedOut means only no answer in time: neither is the refusal an Owner's grant fixes.
    it("keeps a throttled read: its days not read, its attempt named, and neither it nor a timed-out read taken for a refusal", () => {
        const [throttled] = toCostReads([
            { ReadId: "session:20261210T150500Z", Source: "session", ReadAt: "2026-12-10T15:05:00", ResourceGroup: DEMO, FromDate: "2026-11-09T00:00:00", ToDate: "2026-12-10T00:00:00", Outcome: "Throttled", CostRows: 0 },
        ]);
        expect(throttled).toMatchObject({ outcome: "Throttled", from: "2026-11-09", to: "2026-12-10" });
        const lensOf = (reads: CostRead[], rows: CostRow[] = []) => costLens({ period: { from: "2026-12-08", to: "2026-12-10" }, reads, rows, services: [], estimates: [], plans: [], allReads: reads.length });
        const alone = lensOf([throttled]);
        expect(alone).toMatchObject({ state: "throttled", newestAttempt: { outcome: "Throttled", source: "session" } });
        expect(alone.days.every((d) => d.status === "notread")).toBe(true);
        expect(emptyTitle(alone.state)).toBe("Cost Management throttled the newest read");
        expect(whyNoCosts(alone)).toMatch(/^Cost Management throttled the read \(HTTP 429\) and asked to wait longer than the read could, so these days weren't read: the next deploy/);
        const timedOut = lensOf([read({ outcome: "TimedOut", costRows: 0 })]);
        expect(timedOut.state).toBe("timedout");
        expect(whyNoCosts(timedOut)).toMatch(/^Cost Management didn't answer in time, so these days weren't read/);
        // Only a refusal asks an Owner for the grant.
        for (const outcome of ["Throttled", "TimedOut", "Unsupported", "Failed"] as const) expect(outcomeText(outcome)).not.toMatch(/grant-safety-stop/);
        expect(outcomeText("NotGranted")).toMatch(/an Owner's \.\/scripts\/grant-safety-stop\.ps1 adds it/);
        // A newer throttled read beside an older read with costs: the costs show, and the throttled read is named.
        const later = lensOf([throttled, read({ to: "2026-12-09", readAt: new Date("2026-12-09T09:00:00Z") })], [row("2026-12-09", "T1", 1)]);
        expect(later).toMatchObject({ state: "ready", newestAttempt: { outcome: "Throttled" }, asOf: { source: "deploy" } });
        expect(later.days.map((d) => [d.day, d.status])).toEqual([
            ["2026-12-08", "read"],
            ["2026-12-09", "read"],
            ["2026-12-10", "notread"],
        ]);
    });

    it("keeps no ID: a read or a cost whose resource group isn't a bare name is left out, and a currency stays its own code", () => {
        const reads = toCostReads([
            { ReadId: "session:20261215T150500Z", Source: "session", ReadAt: "2026-12-15T15:05:00", ResourceGroup: "RG-DBHUB-TEST", FromDate: "2026-11-14T00:00:00", ToDate: "2026-12-15T00:00:00", Outcome: "Read", CostRows: 3 },
            { ReadId: "session:20261215T150500Z", Source: "session", ReadAt: "2026-12-15T15:05:00", ResourceGroup: "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg", FromDate: "2026-11-14T00:00:00", ToDate: "2026-12-15T00:00:00", Outcome: "Read", CostRows: 3 },
            { ReadId: "not-a-read", Source: "session", ReadAt: "2026-12-15T15:05:00", ResourceGroup: "rg", FromDate: "2026-11-14T00:00:00", ToDate: "2026-12-15T00:00:00", Outcome: "Read", CostRows: 3 },
        ]);
        expect(reads.map((r) => [r.resourceGroup, r.from, r.to])).toEqual([["rg-dbhub-test", "2026-11-14", "2026-12-15"]]);
        const rows = toCostRows([
            { "Usage Date": "2026-12-14T00:00:00", "Resource Group": DEMO, "Target Key": "T4-replica", Currency: "eur", Cost: 0.6 },
            { "Usage Date": "2026-12-14T00:00:00", "Resource Group": DEMO, "Target Key": "something-else", Currency: "USD", Cost: 0.1 },
            { "Usage Date": "2026-12-14T00:00:00", "Resource Group": DEMO, "Target Key": "T1", Currency: "dollars", Cost: 1 },
        ]);
        expect(rows.map((r) => [r.group, r.currency])).toEqual([
            ["T4-replica", "EUR"],
            ["other", "USD"],
        ]);
        expect(formatMoney({ currency: "USD", amount: 1234.5 })).toBe("$1,234.50");
    });
});
