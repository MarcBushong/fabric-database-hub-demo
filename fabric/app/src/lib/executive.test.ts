import { describe, expect, it } from "vitest";

import type { Bin, PostgresCapture } from "@/data/model";
import { coverageOf, gradedBand, headlineOf, incidentLines, longestIncidents, serviceHealth, shareText, toBlindIncidents, type BlindIncident } from "./executive";
import type { FaultScore } from "./scoreboard";

const at = (hhmm: string) => new Date(`2026-11-17T${hhmm}:00Z`);
const FROM = at("13:30");
const TO = at("15:15");

const incident = (target: BlindIncident["target"], family: string, start: string, end: string | null): BlindIncident => ({
    key: `${target}-${family}-${start}`,
    target,
    family,
    signal: family === "cpu" ? "CPU" : "blocked processes",
    peak: family === "cpu" ? "92 %" : "6 processes",
    start: at(start),
    end: end ? at(end) : null,
    source: "Database Hub's telemetry",
});

const bins = (target: "T1" | "T2" | "T3", from: string, to: string, stepMin: number): Array<Pick<Bin, "at" | "target">> => {
    const out: Array<Pick<Bin, "at" | "target">> = [];
    for (let t = at(from).getTime(); t < at(to).getTime(); t += stepMin * 60_000) out.push({ at: new Date(t), target });
    return out;
};

describe("the executive view's measured part (W2-c)", () => {
    it("reads each service's minutes from its samples: an incident's minutes, healthy ones, and no data apart, its share of the measured minutes only", () => {
        // T3 has 5-minute bins from 13:30 to 14:30 only; its CPU incident runs 13:50 to 14:10.
        const coverage = coverageOf({ bins: bins("T3", "13:30", "14:30", 5), postgres: null, cosmos: null }, FROM, TO);
        const [t3] = serviceHealth(["T3"], [incident("T3", "cpu", "13:50", "14:10")], coverage, FROM, TO);
        expect(t3).toMatchObject({ service: "Scheduling", incidentMin: 20, healthyMin: 40, noDataMin: 45, incidents: 1 });
        expect(t3.healthyShare).toBeCloseTo(40 / 60);
        expect(t3.segments.map((s) => [s.state, s.minutes])).toEqual([
            ["healthy", 20],
            ["incident", 20],
            ["healthy", 20],
            ["nodata", 45],
        ]);
        expect(shareText(t3)).toBe("✓ 67 % healthy · ▲ 1 incident, 20 min · ○ no data 45 min");
        // A service with no sample at all has no share, never 0 % or 100 %.
        const [t1] = serviceHealth(["T1"], [], coverage, FROM, TO);
        expect(t1).toMatchObject({ healthyShare: null, noDataMin: 105 });
        expect(shareText(t1)).toBe("○ No data in these minutes");
    });

    it("keeps an incident without an end while its data lasts, never past it, and reads T4's points over their own span", () => {
        const coverage = coverageOf({ bins: bins("T1", "13:30", "14:00", 1), postgres: null, cosmos: null }, FROM, TO);
        const [t1] = serviceHealth(["T1"], [incident("T1", "blocking", "13:45", null)], coverage, FROM, TO);
        expect(t1.segments.map((s) => [s.state, s.minutes])).toEqual([
            ["healthy", 15],
            ["incident", 15],
            ["nodata", 75],
        ]);
        const postgres = {
            capturedAt: at("15:20"),
            windowStart: at("13:30"),
            windowEnd: at("15:15"),
            intervalMinutes: 5,
            servers: { T4: "pgflex01" },
            points: [0, 5, 10].map((m) => ({ at: new Date(at("14:00").getTime() + m * 60_000), target: "T4" as const, server: "pgflex01", metric: "cpu_percent", value: 40 })),
        } satisfies PostgresCapture;
        const [t4] = serviceHealth(["T4"], [], coverageOf({ bins: [], postgres, cosmos: null }, FROM, TO), FROM, TO);
        expect(t4).toMatchObject({ healthyMin: 15, incidentMin: 0, noDataMin: 90, healthyShare: 1 });
    });

    it("words the longest incident in the headline, cleared or still on, and says why there are none", () => {
        const found = toBlindIncidents({
            episodes: [
                { key: "T3-cpu-1", target: "T3", family: "cpu", signal: "CPU", support: "sustained", source: "the RCA capture", start: "2026-11-17T13:50:00Z", end: "2026-11-17T14:13:00Z", peak: "92 %", category: "cpu", severity: "high", severityReason: "" },
                { key: "T1-blocking-1", target: "T1", family: "blocking", signal: "blocked processes", support: "sustained", source: "the RCA capture", start: "2026-11-17T14:20:00Z", end: "2026-11-17T14:30:00Z", peak: "6 processes", category: "blocking", severity: "high", severityReason: "" },
                { key: "x", target: "fabric" as never, family: "cpu", signal: "CPU", support: "sustained", source: "", start: "2026-11-17T14:20:00Z", end: null, peak: "", category: "cpu", severity: "low", severityReason: "" },
            ],
        });
        expect(found.map((e) => e.target)).toEqual(["T3", "T1"]);
        const base = { services: 6, start: at("13:30"), end: at("15:00"), readTo: TO };
        expect(headlineOf({ ...base, investigation: { state: "done", incidents: found, notCaptured: [] } })).toBe(
            "ContosoCare's 6 services ran 1 h 30 min on 17 Nov, from 13:30 UTC. The investigation found 2 incidents from the evidence alone; the longest, Scheduling's, cleared in 23 min.",
        );
        const stillOn = [incident("T5", "throttling", "14:40", null)];
        expect(headlineOf({ ...base, investigation: { state: "done", incidents: stillOn, notCaptured: [] } })).toMatch(/the longest, Patient events', was still on when the minutes read end, after at least 35 min\.$/);
        expect(headlineOf({ ...base, investigation: { state: "done", incidents: [], notCaptured: [] } })).toMatch(/The investigation found no incident from the evidence alone\.$/);
        expect(headlineOf({ ...base, investigation: { state: "off", reason: "this history's model has no Incident RCA tables yet." } })).toMatch(/Its incidents aren't investigated: this history's model has no Incident RCA tables yet\.$/);
        const lines = incidentLines([...found, ...stillOn], TO);
        expect(longestIncidents(lines).map((l) => l.headline)).toEqual([
            "Patient events: requests throttled, still on when the minutes read end, after at least 35 min",
            "Scheduling: under heavy load, cleared in 23 min",
            "Billing: work blocked behind other work, cleared in 10 min",
        ]);
    });
});

describe("the executive view's band, graded against the answer key (W2-c)", () => {
    const score = (key: string, status: FaultScore["status"], title: string, target: FaultScore["target"], note: string): FaultScore =>
        ({ key, planKey: "s", target, scenario: key, title, family: "cpu", signal: "CPU", kind: "percent", injectedAt: at("14:00"), injectedEnd: at("14:15"), status, note, ttdMin: status === "Pass" ? 2 : null, ttrMin: status === "Pass" ? 9 : null }) as FaultScore;

    it("lists every miss, and the faults the evidence can't show apart, never as misses", () => {
        const band = gradedBand([
            score("a", "Pass", "CPU pressure", "T3", "Visible."),
            score("b", "Warning", "Blocking chain", "T1", "Its signal didn't reach its bound."),
            score("c", "Not supported", "Idle in transaction", "T4", "T4's metrics don't hold its signal."),
        ]);
        expect(band.gradable).toBe(2);
        expect(band.summary).toMatchObject({ faults: 3, visible: 1, notVisible: 1, unmeasured: 1 });
        expect(band.misses).toEqual([{ key: "b", text: "Blocking chain on Billing (T1), from 14:00 UTC: Its signal didn't reach its bound." }]);
        expect(band.notInEvidence).toEqual([{ key: "c", text: "Idle in transaction on Reporting (T4), from 14:00 UTC: T4's metrics don't hold its signal." }]);
    });
});
