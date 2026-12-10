import { describe, expect, it } from "vitest";
import { analyzeQueries, notInHistoryYet, QS_EVIDENCE_FIX, QS_RETENTION_DAYS, type QueryIncident } from "./queries";
import { emptySidecar, type QueryCoverage, type SidecarEvidence } from "./sidecar";
import { fixtureSidecar, namesAScenario, readContractText } from "./testdata/contract";
import { SHOWCASE, showcaseAt, showcaseCycle2, showcaseCycle3, showcaseHms, showcaseLogWriter, showcasePlan, showcaseStat, showcaseSteady, showcaseWait } from "./testdata/showcase-t3";

const at = (text: string) => new Date(`2026-11-${text}Z`);
const NOW = at("21T12:00:00");
const cpuAt = (start: string): QueryIncident => ({ family: "cpu", start: at(start), end: at("20T17:11:00"), last: at("20T17:10:00") });

/** T3's CPU incident in the sidecar's minutes (rca/fixtures/README.md, What a blind RCA finds in the sidecars). */
const t3 = (sidecar: SidecarEvidence = fixtureSidecar("t3"), incident: QueryIncident | undefined = cpuAt("20T17:04:00")) =>
    analyzeQueries({ target: "T3", from: at("20T17:03:00"), to: at("20T17:10:00"), sidecar, now: NOW, incident });

describe("Query Store's rules: T3's plan regression (t3-plan-regression)", () => {
    // The review of d441fe13: the facts through details, and the text only for its numbers, so the reader's own words (the
    // plan summaries, A1's) can change without changing what the rules found.
    it("finds the regression from the sidecar alone: both plans, the baseline, the mixed interval, and the response as measured", () => {
        const a = t3();
        expect(a.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        expect(a.rootCause?.confidence).toBe("high");
        const change = a.details.planChanges[0];
        expect(change).toMatchObject({ queryId: "412", measure: "cpu", regression: true, mixed: { start: "2026-11-20T17:00:00Z", end: "2026-11-20T17:15:00Z", otherExecutions: 668 } });
        expect(change.newPlan).toMatchObject({ planId: "58", compiledInWindow: true, isParallel: true, maxDop: 4, estimatedCost: 38.6, executions: 524, firstExecutionUtc: "2026-11-20T17:03:12Z" });
        expect(change.newPlan.perExecution.cpuMs).toBeCloseTo(176, 1);
        expect(change.before).toEqual([expect.objectContaining({ planId: "31", intervals: 3, from: "2026-11-20T16:15:00Z", to: "2026-11-20T17:00:00Z", executions: 3576, estimatedCost: 0.0331 })]);
        expect(change.times).toBeCloseTo(83.4, 1);
        // Plan 58's waits, by Query Store's categories, are in its query's view.
        expect(a.details.top[0].waits.slice(0, 2)).toEqual([
            { category: "CPU", waitMs: 18_900 },
            { category: "Parallelism", waitMs: 11_620 },
        ]);
        expect(a.details.forcings).toEqual([expect.objectContaining({ kind: "forced", queryId: "412", planId: "31", forcingType: "AUTO", from: "2026-11-20T17:09:00Z", at: "2026-11-20T17:10:00Z" })]);
        expect(a.details.forcings[0].after).toMatchObject({ executions: 371, from: "2026-11-20T17:15:00Z", openWhenRead: true });
        expect(a.details.forcings[0].after?.cpuMs).toBeCloseTo(2.1, 1);
        // Automatic tuning's recommendation, from its first appearance (Active, with no state before it).
        expect(a.details.tuning.map((t) => [t.state, t.previousState ?? null, t.at])).toEqual([
            ["Active", null, "2026-11-20T17:06:00Z"],
            ["Executing", "Active", "2026-11-20T17:09:30Z"],
            ["Verifying", "Executing", "2026-11-20T17:10:30Z"],
        ]);
        expect(a.details).toMatchObject({ recorded: "yes", intervalMinutes: 15, intervals: { from: "2026-11-20T17:00:00Z", to: "2026-11-20T17:15:00Z" }, state: { state: "READ_WRITE", captureMode: "AUTO", intervalMinutes: 15 } });
        // The statement says the same numbers.
        const s = a.rootCause!.statement;
        for (const figure of ["plan 58", "17:03:11 UTC", "176 ms", "524 executions", "2.1 ms for plan 31", "83 times", "668 times", "96 %", "92,224 of 95,644 ms", "17:09:00 and 17:10:00 UTC", "371 times", "17:20:10 UTC"]) expect(s, figure).toContain(figure);
        // Automatic plan correction already forced it: no advice to turn it on.
        expect(a.recommendations.map((r) => r.id)).toContain("CPU-FORCE-PLAN");
        expect(a.recommendations.map((r) => r.id)).not.toContain("CPU-AUTO-CORRECT");
    });

    it("says why it's sure: the CPU's rise at the new plan's first run, or a tuning recommendation naming the same plans; medium with neither", () => {
        const withoutTuning = { ...fixtureSidecar("t3"), events: fixtureSidecar("t3").events.filter((e) => e.kind !== "tuning") };
        expect(t3(withoutTuning).rootCause?.confidence).toBe("high");
        expect(t3(withoutTuning).rootCause?.statement).toContain("The CPU rose at 17:04:00 UTC, as the new plan first ran.");
        // A CPU incident from 17:09, more than 5 minutes after the new plan's first execution: no rise is claimed.
        expect(t3(withoutTuning, cpuAt("20T17:09:00")).rootCause?.confidence).toBe("medium");
        expect(t3(fixtureSidecar("t3"), cpuAt("20T17:09:00")).rootCause?.statement).toContain("Automatic tuning recommended forcing the earlier plan for the same query.");
    });

    it("says new only when the plan was compiled in the minutes, and otherwise only that the query hadn't run it in the hour before", () => {
        const s = fixtureSidecar("t3");
        s.plans = s.plans.map((p) => (p.planId === "58" ? { ...p, compiled: at("20T09:00:00") } : p));
        const a = t3(s);
        expect(a.details.planChanges[0].newPlan.compiledInWindow).toBe(false);
        expect(a.rootCause?.statement).toContain("changed to a plan it hadn't run in the hour before: plan 58, compiled at 09:00:00 UTC, before these minutes, which took 176 ms");
        expect(a.rootCause?.statement).not.toContain("a new plan");
    });

    it("compares with 2 of the earlier plans' whole intervals, or at least 100 of their executions, and otherwise states the new plan's figures, never compared (R1)", () => {
        const s = fixtureSidecar("t3");
        s.stats = s.stats.filter((r) => r.intervalStart.getTime() >= at("20T16:45:00").getTime());
        // One whole interval of plan 31's before plan 58's first execution, with 1,192 executions: enough to compare.
        const one = t3(s);
        expect(one.details.planChanges[0]).toMatchObject({ newPlan: { planId: "58" }, beforeSize: { wholeIntervals: 1, executions: 1192, compared: true }, regression: true });
        expect(one.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        // The same interval with 60: stated, never compared.
        s.stats = s.stats.map((r) => (r.planId === "31" && r.intervalStart.getTime() === at("20T16:45:00").getTime() ? { ...r, executions: 60, cpuMs: 126 } : r));
        const few = t3(s);
        expect(few.details.planChanges[0]).toMatchObject({ times: null, regression: false, beforeSize: { wholeIntervals: 1, executions: 60, compared: false } });
        expect(few.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        expect(few.findings.map((f) => f.ruleId)).not.toContain("QS-PLAN-REGRESSION");
        // A query's own baseline (its top-list change) still needs 2 intervals in the hour before.
        expect(few.details.top.find((q) => q.queryId === "377")?.change.kind).toBe("no-baseline");
    });

    it("counts an interval read twice once, with its latest read", () => {
        const s = fixtureSidecar("t3");
        const earlier = s.stats.filter((r) => r.intervalStart.getTime() === at("20T17:00:00").getTime()).map((r) => ({ ...r, capturedAt: at("20T17:08:00"), executions: Math.round(r.executions / 2), cpuMs: (r.cpuMs ?? 0) / 2 }));
        s.stats = [...earlier, ...s.stats];
        expect(t3(s).rootCause?.statement).toBe(t3().rootCause?.statement);
    });

    it("counts a plan's waits in an interval read twice once, with its latest read", () => {
        const parallelism: QueryIncident = { family: "parallelism", start: at("20T17:04:00"), end: at("20T17:10:00"), last: at("20T17:10:00") };
        const waits = (sidecar: SidecarEvidence) => t3(sidecar, parallelism).findings.find((f) => f.ruleId === "QS-WAITS")?.detail;
        // An earlier, partial read of every interval beside the settled one, as a sidecar can hold (rca/README.md, Limits).
        const s = fixtureSidecar("t3");
        s.waits = [...s.waits.map((w) => ({ ...w, capturedAt: new Date(w.capturedAt.getTime() - 60_000), waitMs: w.waitMs / 2 })), ...s.waits];
        expect(waits(fixtureSidecar("t3"))).toContain("11,620 ms");
        expect(waits(s)).toBe(waits(fixtureSidecar("t3")));
        expect(t3(s).details.top[0].waits).toEqual(t3().details.top[0].waits);
    });

    it("lists the top queries with their shares of the captured top lists, and what changed against the hour before", () => {
        const top = t3().details.top;
        expect(top.map((q) => [q.queryId, q.figures.executions, Math.round(q.share!.percent), q.change.kind])).toEqual([
            ["412", 1192, 98, "plan-change"],
            ["377", 401, 2, "costlier"],
            ["902", 30, 0, "not-in-top-lists-before"],
        ]);
        expect(top[1].change.text).toBe("the same plan costing more: 4.7 ms of CPU an execution, against 0.9 ms in the hour before");
        expect(top[2].change.text).toBe("not in the capture's top lists in the hour before, which doesn't mean it didn't run then");
        expect(t3().findings.find((f) => f.ruleId === "QS-TOP-CPU")?.detail).toContain('query 902 ("SELECT r.session_id, r.status, r.wait_type, r.wait_time, r.cpu_time FROM…"): 30 executions, 151 ms of CPU, under 1 % of the captured top queries\' CPU');
    });

    it("names a wait family's queries by its Query Store category and figure", () => {
        const a = analyzeQueries({ target: "T3", from: at("20T17:03:00"), to: at("20T17:10:00"), sidecar: fixtureSidecar("t3"), now: NOW, incident: { family: "parallelism", start: at("20T17:04:00"), end: at("20T17:10:00"), last: at("20T17:10:00") } });
        const waits = a.findings.find((f) => f.ruleId === "QS-WAITS")!;
        expect(waits.detail).toBe(
            "In Query Store's 15-minute interval from 17:00 to 17:15 UTC, the queries by Parallelism waits: query 412 ([frontdesk].[usp_visit_summary]) 11,620 ms; and by the highest degree of parallelism: query 412 ([frontdesk].[usp_visit_summary]) 4; query 377 (\"SELECT TOP (?) p.patient_id, p.last_name, p.first_name FROM care.patient…\") 1; query 902 (\"SELECT r.session_id, r.status, r.wait_type, r.wait_time, r.cpu_time FROM…\") 1.",
        );
        expect(a.recommendations.map((r) => r.id)).toContain("PAR-MAXDOP");
    });
});

// R1 (2026-11-24; rca/README.md, What a reader may claim), and the review of ef670638: T3's showcase regression, by the
// showcase's own timing (testdata/showcase-t3.ts).
describe("Query Store's rules: the showcase's own plan regression (R1)", () => {
    const day = showcaseAt;
    const hms = showcaseHms;
    const { lookup: LOOKUP, a: A, b: B } = SHOWCASE;
    const qs = showcaseStat;
    const steady = showcaseSteady;
    const plan = showcasePlan;
    const cycle2 = showcaseCycle2;
    const cycle3 = showcaseCycle3;
    const incident = (family: string, start: string, end: string): QueryIncident => ({ family, start: day(start), end: day(end), last: day(end) });
    const cpu = (start: string, end: string) => incident("cpu", start, end);
    const analyze = (sidecar: SidecarEvidence, from: string, to: string, inc?: QueryIncident) => analyzeQueries({ target: "T3", from: day(from), to: day(to), sidecar, now: day("23:00:00"), incident: inc });
    const wait = showcaseWait;
    const severityOf = (a: ReturnType<typeof analyze>) => a.findings.find((f) => f.ruleId === "QS-PLAN-REGRESSION")?.severity;

    it("cycle 2: compares plan B with plan A's row in the switch's interval, whose last execution ended by plan B's first, and says so", () => {
        const a = analyze(cycle2(), "14:33:30", "14:56:00", cpu("14:33:30", "14:56:00"));
        expect(severityOf(a)).toBe("critical");
        expect(a.details.planChanges.map((c) => [c.newPlan.planId, c.kind, c.regression])).toEqual([
            [B, "new", true],
            [A, "came-back", false],
        ]);
        const b = a.details.planChanges[0];
        expect(b).toMatchObject({
            before: [expect.objectContaining({ planId: A, intervals: 1, executions: 9_000, from: "2026-11-24T14:30:00Z", to: "2026-11-24T14:45:00Z" })],
            edges: [{ planId: A, side: "switch", start: "2026-11-24T14:30:00Z", end: "2026-11-24T14:45:00Z", executions: 9_000, lastExecutionUtc: "2026-11-24T14:32:58Z" }],
            // The switch's row isn't a whole interval: it's compared by its executions.
            beforeSize: { wholeIntervals: 0, executions: 9_000, compared: true },
            predominantBefore: false,
            mixed: { start: "2026-11-24T14:30:00Z", end: "2026-11-24T14:45:00Z", otherExecutions: 9_000 },
        });
        expect(b.times).toBeCloseTo(176 / 2.1, 1);
        expect(a.rootCause).toMatchObject({ ruleIds: ["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"], confidence: "high" });
        for (const words of [
            "Query 412 ([frontdesk].[usp_visit_summary]) changed to a new plan: plan 58, compiled at 14:33:00 UTC, which took 176 ms of CPU an execution over its 7,500 executions from 14:33:00 to 14:55:31 UTC, against 2.1 ms for plan 31 in Query Store's 15-minute interval from 14:30 to 14:45 UTC: 84 times as much.",
            "Query Store's 15-minute interval from 14:30 to 14:45 UTC is mixed: plan 31 also ran 9,000 times in it",
            "Plan 31's row in Query Store's 15-minute interval from 14:30 to 14:45 UTC counts as before: its last execution ended at 14:32:58 UTC, no later than 5 s after plan 58's first execution.",
            "The CPU rose at 14:33:30 UTC, as the new plan first ran.",
            "The response, as measured: Plan 31 of query 412 was forced by hand (sys.sp_query_store_force_plan) between 14:55:05 and 14:56:05 UTC. Plan 58 last ran at 14:55:31 UTC.",
        ])
            expect(a.rootCause!.statement, words).toContain(words);
        // Plan A's own return at the force is a change too: against plan B's rows between, an improvement, never a regression.
        expect(a.details.planChanges[1]).toMatchObject({
            lastBeforeUtc: "2026-11-24T14:32:58Z",
            before: [expect.objectContaining({ planId: B, intervals: 2, executions: 7_500 })],
            edges: [
                { planId: B, side: "stop", start: "2026-11-24T14:30:00Z", firstExecutionUtc: "2026-11-24T14:33:00Z" },
                { planId: B, side: "switch", start: "2026-11-24T14:45:00Z", lastExecutionUtc: "2026-11-24T14:55:31Z" },
            ],
            beforeSize: { wholeIntervals: 0, executions: 7_500, compared: true },
            predominantBefore: false,
        });
        expect(a.details.planChanges[1].times).toBeLessThan(0.02);
        expect(a.findings.filter((f) => f.ruleId === "QS-PLAN-REGRESSION").map((f) => f.title)).toEqual(["Plan 58 of query 412: 176 ms of CPU an execution, 84 times its earlier plan's"]);
        expect(a.findings.filter((f) => f.ruleId === "QS-PLAN-FORCED")).toHaveLength(1);
        expect(namesAScenario(JSON.stringify(a))).toEqual([]);
    });

    it("cycle 2: with plan A's row there ending more than 5 s after plan B's first, and no whole interval before, states plan B's figures, never compared", () => {
        const late = analyze(cycle2("14:33:06"), "14:33:30", "14:50:00", cpu("14:33:30", "14:50:00"));
        expect(late.details.planChanges.find((c) => c.newPlan.planId === B)).toMatchObject({ kind: "new", before: [], edges: [], beforeSize: { wholeIntervals: 0, executions: 0, compared: false }, times: null, regression: false, mixed: { otherExecutions: 9_000 } });
        expect(late.findings.map((f) => f.ruleId)).not.toContain("QS-PLAN-REGRESSION");
        expect(late.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        // Ending 5 s after it, an execution in flight at the switch: before.
        const inFlight = analyze(cycle2("14:33:05"), "14:33:30", "14:50:00", cpu("14:33:30", "14:50:00"));
        expect(inFlight.details.planChanges.find((c) => c.newPlan.planId === B)).toMatchObject({ regression: true, edges: [{ planId: A, side: "switch", lastExecutionUtc: "2026-11-24T14:33:05Z" }] });
    });

    it("cycle 2 in a session from 13:57: plan A's 3 minutes, wholly in one interval, compare by their executions; under 100 in one interval, never", () => {
        const shifted = (executions: number, intervals: 1 | 2 = 1) => {
            const s = emptySidecar();
            s.stats = [
                ...steady(),
                ...(intervals === 2 ? [qs(A, "14:00:00", executions / 2, 2.1, "14:10:00", "14:14:59")] : []),
                qs(A, "14:15:00", executions / intervals, 2.1, "14:27:00.400", "14:29:58"),
                qs(B, "14:30:00", 4_500, 176, "14:30:00.600", "14:44:59.800"),
            ];
            s.plans = [plan(B, "14:47:05", { compiled: day("14:30:00"), lastCompiled: day("14:30:00"), forcingType: "NONE" })];
            return analyze(s, "14:30:30", "14:44:00", cpu("14:30:30", "14:44:00"));
        };
        const thousands = shifted(9_000);
        expect(thousands.details.planChanges[0]).toMatchObject({ newPlan: { planId: B }, edges: [], mixed: null, beforeSize: { wholeIntervals: 1, executions: 9_000, compared: true }, regression: true });
        expect(thousands.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION"]);
        const few = shifted(60);
        expect(few.details.planChanges[0]).toMatchObject({ beforeSize: { wholeIntervals: 1, executions: 60, compared: false }, times: null, regression: false });
        expect(few.findings.map((f) => f.ruleId)).not.toContain("QS-PLAN-REGRESSION");
        // Two whole intervals compare whatever their executions.
        expect(shifted(80, 2).details.planChanges[0]).toMatchObject({ beforeSize: { wholeIntervals: 2, executions: 80, compared: true }, regression: true });
    });

    it("cycle 3: plan B came back with cycle 2's plan ID, against plan A's forced rows between alone, with automatic plan correction's force", () => {
        const a = analyze(cycle3(), "15:19:00", "15:22:30", cpu("15:19:00", "15:22:30"));
        // Plan A ran again at 15:15 with no other plan between: not a change.
        expect(a.details.planChanges.map((c) => [c.newPlan.planId, c.kind, c.regression])).toEqual([[B, "came-back", true]]);
        const b = a.details.planChanges[0];
        expect(b).toMatchObject({
            lastBeforeUtc: "2026-11-24T14:55:31Z",
            newPlan: { executions: 900, firstExecutionUtc: "2026-11-24T15:18:30Z", lastExecutionUtc: "2026-11-24T15:22:01Z" },
            // Plan A's forced rows from 14:55:30 to 15:00 alone: its row with plan B's return ends after it, at 15:24:59.
            before: [expect.objectContaining({ planId: A, intervals: 1, executions: 25_000, from: "2026-11-24T14:45:00Z", to: "2026-11-24T15:00:00Z" })],
            edges: [{ planId: A, side: "stop", start: "2026-11-24T14:45:00Z", firstExecutionUtc: "2026-11-24T14:55:30Z" }],
            beforeSize: { wholeIntervals: 0, executions: 25_000, compared: true },
            // Plan B ran 7,500 of the lookup's 41,500 executions in the hour before: not its usual plan.
            predominantBefore: false,
            mixed: { start: "2026-11-24T15:15:00Z", otherExecutions: 4_300 },
        });
        expect(b.times).toBeCloseTo(176 / 2.1, 1);
        expect(a.rootCause).toMatchObject({ ruleIds: ["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"], confidence: "high" });
        const s = a.rootCause!.statement;
        for (const words of [
            "Query 412 ([frontdesk].[usp_visit_summary]) came back to plan 58, which it had last run at 14:55:31 UTC, after plan 31 ran, and took 176 ms of CPU an execution over its 900 executions from 15:18:30 to 15:22:01 UTC, against 2.1 ms for plan 31 in Query Store's 15-minute interval from 14:45 to 15:00 UTC: 84 times as much.",
            "Query Store's 15-minute interval from 15:15 to 15:30 UTC is mixed: plan 31 also ran 4,300 times in it",
            "Plan 31's row in Query Store's 15-minute interval from 14:45 to 15:00 UTC counts as before: its first execution ended at 14:55:30 UTC, no earlier than 5 s before plan 58's last there.",
            "The CPU rose at 15:19:00 UTC, as plan 58 came back, and automatic tuning recommended forcing the earlier plan for the same query.",
            "The response, as measured: Plan 31 of query 412 was forced by automatic plan correction between 15:21:00 and 15:22:00 UTC (automatic tuning's recommendation: Active at 15:20:30 UTC).",
        ])
            expect(s, words).toContain(words);
        // Named as come back, never as new.
        expect(s).not.toMatch(/new plan|hadn't run/);
        expect(a.findings.find((f) => f.ruleId === "QS-PLAN-REGRESSION")?.title).toBe("Plan 58 of query 412 came back: 176 ms of CPU an execution, 84 times plan 31's before it");
        // The run's unforcing at its start is in the forcings, never a finding; the force is the regression's response.
        expect(a.details.forcings.map((f) => [f.kind, f.forcingType])).toEqual([
            ["unforced", "MANUAL"],
            ["forced", "AUTO"],
        ]);
        expect(a.findings.filter((f) => f.ruleId === "QS-PLAN-FORCED")).toHaveLength(1);
        expect(namesAScenario(JSON.stringify(a))).toEqual([]);
        // Had plan A's executions there begun more than 5 s before plan B's last, its row would hold executions from while plan
        // B still ran: never before. With nothing else between, plan B's return isn't counted at all (the review of ef670638).
        const interleaved = cycle3();
        interleaved.stats = interleaved.stats.map((r) => (r.planId === A && r.intervalStart.getTime() === day("14:45:00").getTime() ? { ...r, firstExecution: day("14:50:00") } : r));
        expect(analyze(interleaved, "15:19:00", "15:22:30", cpu("15:19:00", "15:22:30")).details.planChanges).toEqual([]);
    });

    // The review of ef670638, High: a regression set the cause of whatever incident read its minutes. Cycle 3's log-rate
    // incident (minutes 85 to 90) reads back to 15:09, past plan B's return at 15:18:30, and the lookup only reads.
    it("keeps a regression a finding of a wait class's incident it didn't wait in: cycle 3's log rate, whose top waiter writes", () => {
        const logRate = incident("log_rate", "15:25:00", "15:30:00");
        const quiet = analyze(cycle3(), "15:24:00", "15:30:00", logRate);
        expect(quiet.details.planChanges[0]).toMatchObject({ newPlan: { planId: B }, kind: "came-back", regression: true });
        expect(quiet.findings.map((f) => f.ruleId)).toEqual(expect.arrayContaining(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]));
        expect(quiet.rootCause).toBeNull();
        expect(severityOf(quiet)).toBe("warning");
        expect(quiet.recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        // With the writer that waited on the log rate governor in Query Store: QS-WAITS is the cause, and the return a finding.
        const writer = analyze(showcaseLogWriter(cycle3()), "15:24:00", "15:30:00", logRate);
        expect(writer.rootCause?.ruleIds).toEqual(["QS-WAITS"]);
        expect(writer.rootCause?.statement).toContain('query 640 ("INSERT INTO care.visit_notes (visit_id, note) VALUES (?, ?)") 48,000 ms');
        expect(writer.findings.map((f) => f.ruleId)).toContain("QS-PLAN-REGRESSION");
        expect(writer.recommendations.map((r) => r.id)).toContain("LOG-BATCH");
        expect(writer.recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        // With no incident, as explain_queries asks of a window without a CPU incident in it, it's the minutes' cause, as before.
        expect(analyze(cycle3(), "15:24:00", "15:30:00").rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
    });

    it("makes it the cause of a wait class's incident when its query waited most in that class: cycle 3's parallel scan", () => {
        const parallelism = incident("parallelism", "15:19:00", "15:25:00");
        const s = cycle3();
        s.waits.push(wait(LOOKUP, B, "15:15:00", "Parallelism", 9_400));
        const a = analyze(s, "15:18:00", "15:25:00", parallelism);
        expect(a.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        expect(severityOf(a)).toBe("critical");
        expect(a.recommendations.map((r) => r.id)).toEqual(expect.arrayContaining(["CPU-FORCE-PLAN", "PAR-MAXDOP"]));
        // Only a CPU incident's rise is the CPU's.
        expect(a.rootCause?.statement).not.toContain("The CPU rose");
        expect(a.rootCause?.statement).toContain("Automatic tuning recommended forcing the earlier plan for the same query.");
        // Without its waits in Query Store, the same incident's cause isn't the regression.
        expect(analyze(cycle3(), "15:18:00", "15:25:00", parallelism).rootCause).toBeNull();
        // The re-check of 17b36ed1: among the waiters, but not the top one, and under half of the class's wait time: a finding.
        // The top waiter, ahead of the steady query's 9,000 ms, it's the cause again.
        const second = (steadyMs: number) => {
            const t = cycle3();
            t.waits.push(wait(LOOKUP, B, "15:15:00", "Parallelism", 9_400), wait("377", "12", "15:15:00", "Parallelism", steadyMs));
            return analyze(t, "15:18:00", "15:25:00", parallelism);
        };
        expect(second(12_000).rootCause?.ruleIds).toEqual(["QS-WAITS"]);
        expect(severityOf(second(12_000))).toBe("warning");
        expect(second(12_000).recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        expect(second(9_000).rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        // In minutes that hold a CPU incident and that parallelism incident, the cause of each, by each one's own rule (R1's
        // final check of 51701f98): with the lookup's Parallelism waits, both; without them, neither the return nor the top
        // queries by CPU are the minutes' cause.
        const both = (sidecar: SidecarEvidence) => analyzeQueries({ target: "T3", from: day("15:18:00"), to: day("15:25:00"), sidecar, now: day("23:00:00"), incident: cpu("15:19:00", "15:25:00"), incidents: [cpu("15:19:00", "15:25:00"), parallelism] });
        expect(both(s).rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        expect(both(s).causeOfSome).toEqual([]);
        expect(both(cycle3()).rootCause).toBeNull();
        expect(severityOf(both(cycle3()))).toBe("warning");
        // Each found the cause of the CPU incident alone (the review of 4b35ee1c): what explain_queries' step says. The regression's
        // only: for the CPU incident alone, it's the cause, never the top query beside it (the review of f1b76895).
        expect(both(cycle3()).causeOfSome).toEqual(["QS-PLAN-REGRESSION"]);
    });

    // R1's live check of 63f4f9bb: a regression was counted as the cause of every CPU or connections incident in the minutes,
    // whenever its plan changed. Plan B's return at 15:18:30.600 raised only an incident it came before.
    it("makes a regression the cause only of an incident whose onset its change came no later than: on the wait-class path, beside QS-TOP-CPU, and with its time unrecorded", () => {
        const s = cycle3();
        s.waits.push(wait(LOOKUP, B, "15:15:00", "Parallelism", 9_400));
        // The lookup waited most in a parallelism incident that opened at 15:17, before its return: QS-WAITS is its cause.
        const early = analyze(s, "15:17:00", "15:25:00", incident("parallelism", "15:17:00", "15:25:00"));
        expect(early.rootCause?.ruleIds).toEqual(["QS-WAITS"]);
        expect(severityOf(early)).toBe("warning");
        expect(early.recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        // A CPU incident that opened at 15:12, with a blocking chain in the minutes too: the top query found the cause of the CPU
        // incident, never the return.
        const bothOf = (sidecar: SidecarEvidence, cpuIncident: QueryIncident) =>
            analyzeQueries({ target: "T3", from: day("15:14:00"), to: day("15:25:00"), sidecar, now: day("23:00:00"), incident: cpuIncident, incidents: [cpuIncident, incident("blocking", "15:20:00", "15:22:00")] });
        const opened = bothOf(cycle3(), cpu("15:12:00", "15:24:00"));
        expect(opened.rootCause).toBeNull();
        expect(opened.causeOfSome).toEqual(["QS-TOP-CPU"]);
        // Given its bin to 15:19 (onsetBy), the return raised it: the regression's.
        expect(bothOf(cycle3(), { ...cpu("15:18:00", "15:24:00"), onsetBy: day("15:19:00") }).causeOfSome).toEqual(["QS-PLAN-REGRESSION"]);
        // Its return's time unrecorded, it isn't known to have come before the CPU incident of cycle 3: a finding.
        const unrecorded = cycle3();
        unrecorded.stats = unrecorded.stats.map((r) => (r.planId === B && r.intervalStart.getTime() === day("15:15:00").getTime() ? { ...r, firstExecution: undefined } : r));
        const unknown = analyze(unrecorded, "15:19:00", "15:22:30", cpu("15:19:00", "15:22:30"));
        expect(unknown.details.planChanges[0]).toMatchObject({ newPlan: { planId: B }, kind: "came-back", regression: true });
        expect(unknown.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        expect(severityOf(unknown)).toBe("warning");
        // With no incident in the minutes, the return is still their cause.
        expect(analyze(unrecorded, "15:19:00", "15:22:30").rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
    });

    // FE2 item 7: a window's regression counted as the cause of any CPU incident whose onset it came before, however long before.
    // explain_incident reads an incident's plan changes from an interval before its minutes, and a whole window's answer agrees.
    it("makes a regression the cause only of an incident whose plan changes explain_incident reads it in: cycle 2's change and a CPU incident from 15:19", () => {
        const window = analyze(cycle2(), "14:30:00", "15:30:00", cpu("15:19:00", "15:24:00"));
        expect(window.details.planChanges.find((c) => c.newPlan.planId === B)).toMatchObject({ kind: "new", regression: true });
        expect(window.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        expect(severityOf(window)).toBe("warning");
        expect(window.recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        expect(window.byIncident).toEqual([{ checked: ["QS-PLAN-REGRESSION", "QS-TOP-CPU"], found: [] }]);
        // Its own CPU incident, in the same minutes, has it for its cause.
        expect(analyze(cycle2(), "14:30:00", "15:30:00", cpu("14:33:30", "14:56:00")).rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
    });

    // The review of ef670638, Medium: plan 7 at 1.0 ms all hour, plan 9 at 0.3 ms from 14:44:30 to 14:45:20, across the
    // 14:45 boundary, then plan 7 again. Two partial rows read as 2 intervals, and the return as a 3.3-times regression.
    it("compares a return over partial rows only through their executions, and never calls a return to the query's usual plan a regression", () => {
        const statement = "SELECT v.visit_id, v.status FROM care.visits AS v WHERE v.patient_id = ?";
        const usual = (blip: number) => {
            const s = emptySidecar();
            s.stats = [
                ...steady(),
                qs("7", "14:00:00", 400, 1.0, "14:00:01", "14:14:59", "730", statement),
                qs("7", "14:15:00", 400, 1.0, "14:15:01", "14:29:59", "730", statement),
                qs("7", "14:30:00", 390, 1.0, "14:30:01", "14:44:29", "730", statement),
                qs("9", "14:30:00", blip, 0.3, "14:44:30", "14:44:59", "730", statement),
                qs("9", "14:45:00", blip, 0.3, "14:45:00", "14:45:20", "730", statement),
                qs("7", "14:45:00", 380, 1.0, "14:45:21", "14:59:59", "730", statement),
            ];
            return analyze(s, "14:46:00", "14:55:00", cpu("14:46:00", "14:55:00"));
        };
        const back = (a: ReturnType<typeof usual>) => a.details.planChanges.find((c) => c.queryId === "730" && c.newPlan.planId === "7");
        // 40 executions over 50 s, in two intervals' edges and no whole one: stated, never compared.
        const light = usual(20);
        expect(back(light)).toMatchObject({ kind: "came-back", beforeSize: { wholeIntervals: 0, executions: 40, compared: false }, times: null, regression: false });
        // 300 in the same 50 s: compared, at 3.3 times plan 9's, but plan 7 ran most of the query's executions in the hour before.
        const heavy = usual(150);
        expect(back(heavy)).toMatchObject({ kind: "came-back", beforeSize: { wholeIntervals: 0, executions: 300, compared: true }, predominantBefore: true, regression: false });
        expect(back(heavy)?.times).toBeCloseTo(1 / 0.3, 1);
        for (const a of [light, heavy]) {
            expect(a.findings.map((f) => f.ruleId)).not.toContain("QS-PLAN-REGRESSION");
            expect(a.rootCause?.ruleIds ?? []).not.toContain("QS-PLAN-REGRESSION");
            expect(a.recommendations.map((r) => r.id)).not.toContain("CPU-FORCE-PLAN");
        }
    });

    it("keeps a change it can compare over a later return it can't, and when neither can be, the earlier: plan B after a blip of plan A at 15:00", () => {
        const s = emptySidecar();
        s.stats = [
            ...steady(),
            qs(A, "14:30:00", 9_000, 2.1, "14:30:00.400", "14:32:58"),
            qs(B, "14:30:00", 3_900, 176, "14:33:00.600", "14:44:59.800"),
            qs(B, "14:45:00", 3_600, 176, "14:45:00.200", "14:59:50"),
            qs(A, "14:45:00", 20, 2.1, "14:59:52", "14:59:59.900"),
            qs(A, "15:00:00", 20, 2.1, "15:00:00.100", "15:00:08"),
            qs(B, "15:00:00", 3_500, 176, "15:00:10", "15:14:59"),
        ];
        s.plans = [plan(B, "15:02:05", { compiled: day("14:33:00"), lastCompiled: day("14:33:00"), forcingType: "NONE", isParallel: true })];
        const a = analyze(s, "14:33:30", "15:10:00", cpu("14:33:30", "15:10:00"));
        // Plan B's return at 15:00:10 has 40 executions of plan A's in edges before it: it can't be compared.
        expect(a.details.planChanges.find((c) => c.newPlan.planId === B)).toMatchObject({ kind: "new", beforeSize: { wholeIntervals: 0, executions: 9_000, compared: true }, regression: true });
        expect(a.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION"]);
        // With plan A's row there ending past the switch, neither can be: the earlier is kept, stated, never compared.
        s.stats = s.stats.map((r) => (r.planId === A && r.intervalStart.getTime() === day("14:30:00").getTime() ? { ...r, lastExecution: day("14:33:06") } : r));
        expect(analyze(s, "14:33:30", "15:10:00", cpu("14:33:30", "15:10:00")).details.planChanges.find((c) => c.newPlan.planId === B)).toMatchObject({ kind: "new", beforeSize: { compared: false }, times: null, regression: false });
    });

    it("says a forcing as a finding of its own, by hand or by automatic plan correction, with its figures after, when no regression is found", () => {
        // T3's fixture without its regressed plan: automatic plan correction's force of plan 31, and no plan change.
        const s = fixtureSidecar("t3");
        s.stats = s.stats.filter((r) => r.planId !== "58");
        const auto = t3(s);
        expect(auto.details.planChanges).toEqual([]);
        const forced = auto.findings.filter((f) => f.ruleId === "QS-PLAN-FORCED");
        expect(forced).toHaveLength(1);
        expect(forced[0]).toMatchObject({ title: "Plan 31 forced by automatic plan correction", severity: "info" });
        expect(forced[0].detail).toContain("Plan 31 of query 412 was forced by automatic plan correction between 17:09:00 and 17:10:00 UTC");
        expect(forced[0].detail).toContain("plan 31 ran alone, 371 times at 2.1 ms of CPU each");
        // A response, never the cause.
        expect(auto.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        // Cycle 2's force by hand, where plan B can't be compared: on its own too.
        const byHand = analyze(cycle2("14:33:06"), "14:33:30", "14:50:00", cpu("14:33:30", "14:50:00"));
        expect(byHand.findings.filter((f) => f.ruleId === "QS-PLAN-FORCED").map((f) => f.title)).toEqual(["Plan 31 forced by hand (sys.sp_query_store_force_plan)"]);
        expect(byHand.rootCause?.ruleIds).not.toContain("QS-PLAN-FORCED");
    });

    it("finds no plan change in the healthy baseline, a recompile to the same plan, or a plan that ran again with no other plan between", () => {
        // The healthy baseline: the steady query on its one plan, compiled again in the minutes; the lookup doesn't run.
        const healthy = emptySidecar();
        healthy.stats = steady();
        healthy.plans = [{ target: "T3", capturedAt: day("14:47:05"), queryId: "377", planId: "12", compiled: day("09:00:00"), lastCompiled: day("14:36:10"), forcingType: "NONE" }];
        const h = analyze(healthy, "14:33:30", "14:56:00", cpu("14:33:30", "14:56:00"));
        expect(h.details.planChanges).toEqual([]);
        expect(h.findings.filter((f) => f.ruleId === "QS-PLAN-REGRESSION" || f.ruleId === "QS-PLAN-FORCED")).toEqual([]);
        // Plan A ran again in cycle 3 after a quarter hour with no lookup: no other plan ran between, so it didn't change.
        expect(analyze(cycle3(), "15:15:30", "15:18:00").details.planChanges).toEqual([]);
    });

    // The review of ef670638, Medium: at about one execution every 3 s each, a plan's first or last execution in an interval
    // falls more than 5 s from the other's at about one boundary in five, which read as a return with nothing before it.
    it("finds no plan change in two plans that run side by side through every interval, at the lookups' own rate, wherever their boundaries fall", () => {
        const s = emptySidecar();
        s.stats = [
            ...steady(),
            ...Array.from({ length: 5 }, (_, i) => new Date(day("14:00:00").getTime() + i * 15 * 60_000)).flatMap((start, i) => {
                // 7 s apart at each end, by turns: plan A first at one boundary, plan B at the next.
                const [early, late] = i % 2 === 0 ? [2, 9] : [9, 2];
                const second = (n: number) => hms(new Date(start.getTime() + n * 1000));
                return [qs(A, hms(start), 300, 2.1, second(early), second(900 - late)), qs(B, hms(start), 300, 2.4, second(late), second(900 - early))];
            }),
        ];
        expect(analyze(s, "14:33:30", "14:56:00", cpu("14:33:30", "14:56:00")).details.planChanges).toEqual([]);
    });

    it("finds no regression in a plan change that costs about what the plan before it did", () => {
        const s = cycle2();
        s.stats = s.stats.map((r) => (r.planId === B ? { ...r, cpuMs: r.executions * 2.5, durationMs: r.executions * 3.1 } : r));
        const a = analyze(s, "14:33:30", "14:56:00", cpu("14:33:30", "14:56:00"));
        expect(a.details.planChanges[0]).toMatchObject({ newPlan: { planId: B }, beforeSize: { compared: true }, regression: false });
        expect(a.details.planChanges[0].times).toBeCloseTo(2.5 / 2.1, 2);
        expect(a.findings.map((f) => f.ruleId)).not.toContain("QS-PLAN-REGRESSION");
        expect(a.rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
    });

    // The review of 4b35ee1c: with a queryId, the top list holds that query alone, so its first entry read as the query that
    // used the most CPU of the captured top queries, whatever its share; ranked by executions, the most executed one did.
    it("names a CPU incident's cause as the query that used the most CPU only when it did: never a queryId's other query, or the first by another rank", () => {
        const s = cycle2();
        s.stats = s.stats.map((r) => (r.planId === B ? { ...r, cpuMs: r.executions * 2.5, durationMs: r.executions * 3.1 } : r));
        // A heartbeat that runs more often than the lookup, at a fraction of its CPU.
        s.stats.push(qs("90", "14:30:00", 60_000, 0.001, "14:30:01", "14:44:59", "900", "SELECT h.beat_at FROM care.heartbeat AS h WHERE h.node_id = ?"), qs("90", "14:45:00", 60_000, 0.001, "14:45:01", "14:59:59", "900", "SELECT h.beat_at FROM care.heartbeat AS h WHERE h.node_id = ?"));
        const ask = (extra: { queryId?: string; rankBy?: "executions" }) => analyzeQueries({ target: "T3", from: day("14:33:30"), to: day("14:56:00"), sidecar: s, now: day("23:00:00"), incident: cpu("14:33:30", "14:56:00"), ...extra });
        const lookupFirst = "query 412 ([frontdesk].[usp_visit_summary]) used the most CPU of the queries in Query Store's top lists";
        // The steady query, at under 1 % of the captured top queries' CPU: its share stays in the finding, no cause names it, and
        // a next step says whose the most was (the review of f1b76895).
        const steadyOnly = ask({ queryId: "377" });
        expect(steadyOnly.details.top.map((q) => q.queryId)).toEqual(["377"]);
        expect(steadyOnly.findings.find((f) => f.ruleId === "QS-TOP-CPU")?.detail).toMatch(/query 377 \("SELECT TOP .*"\): 800 executions, .* of the captured top queries' CPU/);
        expect(steadyOnly.rootCause).toBeNull();
        expect(steadyOnly.nextSteps[0]).toMatch(/^Query 377 didn't use the most CPU of the captured top queries in Query Store's 15-minute intervals from 14:30 to 15:00 UTC, so this answer names no cause from them: query 412 \(\[frontdesk\]\.\[usp_visit_summary\]\) did, \d+ % of the captured top queries' CPU\. explain_queries without queryId reads all of these minutes' queries\.$/);
        // The lookup, which did use the most: its cause, asked about it or not.
        expect(ask({ queryId: "412" }).rootCause).toMatchObject({ ruleIds: ["QS-TOP-CPU"], statement: expect.stringContaining(lookupFirst) });
        expect(ask({ queryId: "412" }).nextSteps.join(" ")).not.toContain("didn't use the most");
        expect(ask({}).rootCause?.statement).toContain(lookupFirst);
        // Ranked by executions, the heartbeat is first in the list, and the cause is still the lookup's.
        const byExecutions = ask({ rankBy: "executions" });
        expect(byExecutions.details.top[0].queryId).toBe("900");
        expect(byExecutions.rootCause?.statement).toContain(lookupFirst);
        expect(byExecutions.rootCause?.statement).not.toContain("query 900");
    });
});

describe("Query Store's rules: T4 (t4-query-store)", () => {
    const blocking: QueryIncident = { family: "blocking", start: at("20T17:02:30"), end: at("20T17:12:20"), last: at("20T17:11:20") };

    it("names the queries that waited on locks, by time, with their sampled waits, and states the interval before without comparing", () => {
        const a = analyzeQueries({ target: "T4", from: at("20T17:02:30"), to: at("20T17:12:20"), sidecar: fixtureSidecar("t4"), now: NOW, incident: blocking });
        expect(a.findings.find((f) => f.ruleId === "QS-LOCK-WAITS")?.detail).toBe(
            'In Query Store\'s 15-minute interval from 17:00 to 17:15 UTC, the queries that waited on locks: query -6412873301142229951 ("UPDATE care.work_queues SET status = $1, claimed_at = now() WHERE queue_…"), run by contosocare_runner, 214 executions at 1,174 ms each, the longest 20,050 ms, waits Lock:transactionid 2,480 times (about 248 s from its samples). In the interval before, from 16:45 to 17:00 UTC, it ran 220 times in 61.6 ms, with no lock waits recorded.',
        );
        // A 64-bit query ID whole, and the plan PostgreSQL's Query Store reports here, 0.
        expect(a.details.top[0]).toMatchObject({ queryId: "-6412873301142229951", plans: ["0"], login: "contosocare_runner", baseline: null, change: { kind: "no-baseline" } });
        expect(a.details.planChanges).toEqual([]);
        expect(a.notCaptured).toContain("T4: PostgreSQL's Query Store records no CPU time, and here no plans (pg_qs.store_query_plans is off), so its queries are ranked by their time, and a plan change can't be told.");
    });

    it("says T4's last minutes are pending publication, never not captured, and expired past its 7 days", () => {
        const pending = analyzeQueries({ target: "T4", from: at("20T17:15:00"), to: at("20T17:20:00"), sidecar: fixtureSidecar("t4"), now: NOW });
        expect(pending.details).toMatchObject({ recorded: "pending", pending: [{ from: "2026-11-20T17:15:00Z", to: "2026-11-20T17:20:00Z", expired: false }] });
        expect(pending.notCaptured).toEqual([
            "T4: Query Store's minutes from 17:15:00 to 17:20:00 UTC are pending publication: PostgreSQL's Query Store shows an interval only once it ends (https://learn.microsoft.com/azure/postgresql/monitor/concepts-query-store), so the capture couldn't read them when it stopped. Its next start, with T4 running, reads them into this history; until then, which queries ran in them isn't known.",
        ]);
        expect(pending.notCaptured.join(" ")).not.toMatch(/not captured|no Query Store statistics/);
        const later = analyzeQueries({ target: "T4", from: at("20T17:15:00"), to: at("20T17:20:00"), sidecar: fixtureSidecar("t4"), now: new Date(at("20T17:20:00").getTime() + (QS_RETENTION_DAYS.T4! + 1) * 86_400_000) });
        expect(later.details.pending[0].expired).toBe(true);
        expect(later.notCaptured[0]).toMatch(/were pending publication when the capture read them, and are past what T4's Query Store keeps \(7 days, pg_qs\.retention_period_in_days\)/);
        // A later read of those intervals (a backfill) takes them out of what's pending.
        const s = fixtureSidecar("t4");
        s.coverage.push({ ...s.coverage[0], from: at("21T09:00:00"), to: at("21T09:20:00"), readFrom: at("20T17:15:00"), readTo: at("20T17:30:00"), pendingFrom: undefined, pendingTo: undefined, backfill: true, gaps: [] });
        expect(analyzeQueries({ target: "T4", from: at("20T17:15:00"), to: at("20T17:20:00"), sidecar: s, now: NOW }).details.pending).toEqual([]);
    });

    it("says a read replica records nothing in Query Store, and T5 has none, whatever the history holds", () => {
        const replica = analyzeQueries({ target: "T4-replica", from: at("20T17:11:00"), to: at("20T17:15:00"), sidecar: fixtureSidecar("t4"), now: NOW });
        expect(replica.details.recorded).toBe("replica");
        expect(replica.notCaptured).toEqual(["T4-replica: Query Store doesn't record a read replica's queries (https://learn.microsoft.com/azure/postgresql/monitor/concepts-query-store), so neither this history nor T4-replica has them."]);
        expect(analyzeQueries({ target: "T5", from: at("20T17:11:00"), to: at("20T17:15:00"), sidecar: fixtureSidecar("t4"), now: NOW }).details.recorded).toBe("none");
    });

    it("names each interval with its own length when a history holds T4's 15-minute windows and its 5-minute ones (2026-12-09)", () => {
        // FE2 item 6: an environment updated mid-day has 15-minute windows before the update and 5-minute ones after it, and
        // older sessions keep theirs; each claim names the intervals it rests on with their own lengths, from their rows.
        const s = emptySidecar();
        const window = (start: string, minutes: number, executions: number, durationMs: number) => {
            const from = at(`20T${start}`);
            const to = new Date(from.getTime() + minutes * 60_000);
            return { target: "T4" as const, capturedAt: new Date(to.getTime() + 2 * 60_000), intervalStart: from, intervalEnd: to, queryId: "-6412873301142229951", planId: "0", login: "contosocare_runner", statement: "UPDATE care.work_queues SET status = $1 WHERE queue_id = $2", executions, durationMs };
        };
        s.stats = [window("13:30:00", 15, 300, 9_000), window("13:45:00", 15, 310, 9_300), window("14:00:00", 5, 100, 3_000), window("14:05:00", 5, 105, 3_150)];
        const coverage = (from: string, to: string, intervalMinutes: number): QueryCoverage => ({ target: "T4", from: at(`20T${from}`), to: at(`20T${to}`), state: "all", intervalMinutes, readFrom: at(`20T${from}`), readTo: at(`20T${to}`), backfill: false, sources: ["RCA-PG-13", "RCA-PG-14"], gaps: [] });
        s.coverage = [coverage("13:30:00", "14:00:00", 15), coverage("14:00:00", "14:10:00", 5)];
        const mixed = analyzeQueries({ target: "T4", from: at("20T13:50:00"), to: at("20T14:08:00"), sidecar: s, now: NOW });
        expect(mixed.details).toMatchObject({ recorded: "yes", intervalMinutes: 15, intervals: { from: "2026-11-20T13:45:00Z", to: "2026-11-20T14:10:00Z" } });
        expect(mixed.findings.find((f) => f.ruleId === "QS-TOP-CPU")?.title).toBe("T4's top queries by time in Query Store's 5- and 15-minute intervals from 13:45 to 14:10 UTC");
        const after = analyzeQueries({ target: "T4", from: at("20T14:01:00"), to: at("20T14:08:00"), sidecar: s, now: NOW });
        expect(after.findings.find((f) => f.ruleId === "QS-TOP-CPU")?.title).toBe("T4's top queries by time in Query Store's 5-minute intervals from 14:00 to 14:10 UTC");
        const before = analyzeQueries({ target: "T4", from: at("20T13:31:00"), to: at("20T13:58:00"), sidecar: s, now: NOW });
        expect(before.findings.find((f) => f.ruleId === "QS-TOP-CPU")?.title).toBe("T4's top queries by time in Query Store's 15-minute intervals from 13:30 to 14:00 UTC");
    });
});

describe("Query Store's rules: what this history doesn't hold", () => {
    const window = { target: "T3" as const, from: at("20T17:03:00"), to: at("20T17:10:00"), now: NOW };

    it("says a model from before the sidecar lacks the tables, with its fix, never that the target has no Query Store", () => {
        const a = analyzeQueries({ ...window, sidecar: { ...emptySidecar(), missing: ["RCA Query Coverage", "RCA Query Stats"] } });
        expect(a.details.recorded).toBe("model-missing");
        expect(a.notCaptured).toEqual(["T3: this history's model doesn't have Query Store's tables yet (RCA Query Coverage, RCA Query Stats), so it holds no per-query statistics; ./scripts/deploy.ps1 updates the model."]);
    });

    // Decision C (unit 2's plan, revision 2; the review of d441fe13): after a Run all session the capture did read Query
    // Store, and its evidence waits on the VMs, so "it didn't read Query Store then" was a false cause.
    it("says minutes with no coverage row aren't in this history yet, or were saved by an older part, with the fix, never that they weren't captured", () => {
        const a = analyzeQueries({ ...window, sidecar: emptySidecar() });
        expect(a.details).toMatchObject({ recorded: "no-rows", state: null });
        expect(a.notCaptured).toEqual([
            `T3: Query Store's evidence from 17:03:00 to 17:10:00 UTC isn't in this history yet, or those minutes were saved by a part of the demo older than Query Store's evidence. ${QS_EVIDENCE_FIX} That says nothing about Query Store on T3.`,
        ]);
        expect(a.notCaptured[0]).not.toMatch(/not captured|no Query Store\b|didn't read|wasn't running/i);
    });

    // The re-check of fc430a78: where the evidence waits, for how long, and the fix are one sentence, QS_EVIDENCE_FIX, which
    // T2c (Run all's own path) changed in one place; and the runner deletes a sidecar no save took 30 days after sealing it.
    it("says a Run all session's evidence comes with its save, where the rest waits and for how long, and the fix, in the one sentence", () => {
        const days = /A sealed sidecar stays until it's acknowledged, or for (\d+) days after its sealing\./.exec(readContractText("README.md"))?.[1];
        expect(days, "rca/README.md, The sidecar: how long the runner keeps a sealed sidecar").toBeDefined();
        expect(QS_EVIDENCE_FIX).toMatch(
            new RegExp(`^After a Run all session, that evidence comes with the session's own history save; what the stop had no time left for waits on the VMs for ${days} days, for the next Run all's start or \\./scripts/stop-demo\\.ps1 -SaveHistory with the VMs running \\(\\./scripts/start-demo\\.ps1 first when they're stopped\\)\\. For minutes an older part of the demo saved, \\./scripts/deploy\\.ps1 brings the evidence from the next session on\\.$`),
        );
        // The words around it name none of the path: no Run all, VMs, script, or time the runner keeps it.
        for (const line of [notInHistoryYet("T3", "Which queries drove it"), notInHistoryYet("T4", "who held the connections from 10:06:00 to 10:12:00 UTC")]) {
            expect(line.split(QS_EVIDENCE_FIX)).toHaveLength(2);
            expect(line.replace(QS_EVIDENCE_FIX, "")).not.toMatch(/Run all|\bVMs?\b|\bscripts?\b|\.ps1|\bdays?\b|\bwaits?\b/i);
        }
    });

    it("says what the capture read held no query, with Query Store's state when it's worth saying, and each gap as its own line", () => {
        const readOnly = emptySidecar();
        readOnly.coverage.push({ target: "T3", from: at("20T16:50:00"), to: at("20T17:20:00"), state: "READ_ONLY", backfill: false, sources: ["RCA-SQL-15"], gaps: ["Query Store was READ_ONLY from 16:58: it reached its size limit (readonly_reason 65536)."] });
        const a = analyzeQueries({ ...window, sidecar: readOnly });
        expect(a.details).toMatchObject({ recorded: "no-rows", state: { state: "READ_ONLY" } });
        expect(a.notCaptured).toEqual([
            "T3: Query Store's evidence in this history holds no query from 17:03:00 to 17:10:00 UTC: Query Store was READ_ONLY when the capture read it.",
            "T3: Query Store was READ_ONLY from 16:58: it reached its size limit (readonly_reason 65536).",
        ]);
        for (const line of a.notCaptured) expect(line).not.toMatch(/T3 (has|doesn't have) (no )?Query Store/);
    });

    // The review of d441fe13: on PostgreSQL the state is the capture mode, and "all" read as an abnormal state.
    it("says T4's capture mode only when it's none, and only the gaps of rows whose own window holds the minutes", () => {
        const minutes = { target: "T4" as const, from: at("20T18:00:00"), to: at("20T18:10:00"), now: NOW };
        const row = (state: string, gaps: string[]): QueryCoverage => ({ target: "T4", from: at("20T17:55:00"), to: at("20T18:20:00"), state, readFrom: at("20T17:45:00"), readTo: at("20T18:15:00"), backfill: false, sources: ["RCA-PG-13"], gaps });
        const holding = "T4: Query Store's evidence in this history holds no query from 18:00:00 to 18:10:00 UTC";
        const all = { ...emptySidecar(), coverage: [row("all", ["Pending publication: Query Store shows an interval only once it ends, so 18:15 to 18:20 is read at the next start while T4 runs."])] };
        expect(analyzeQueries({ ...minutes, sidecar: all }).notCaptured).toEqual([`${holding}.`]);
        expect(analyzeQueries({ ...minutes, sidecar: { ...emptySidecar(), coverage: [row("none", [])] } }).notCaptured).toEqual([`${holding}: its capture mode was none.`]);
        // A row whose read reached the minutes, but whose own window doesn't hold them, says nothing of them.
        const earlier = { ...emptySidecar(), coverage: [{ ...row("all", ["The sidecar's budget cut each plan's waits past its three largest."]), from: at("20T17:30:00"), to: at("20T17:55:00") }] };
        expect(analyzeQueries({ ...minutes, sidecar: earlier }).notCaptured).toEqual([`${holding}.`]);
    });

    // The review of d441fe13: with Query Store's rows there, a cut of the sidecar's budget or a refused read vanished.
    it("says each overlapping row's gaps beside Query Store's rows too, as lines with their target", () => {
        const s = fixtureSidecar("t3");
        const gaps = ["The sidecar's budget cut the plan summaries of query 377's plans.", "RCA-AZ-04 was refused: it needs VIEW SERVER PERFORMANCE STATE, through ##MS_ServerStateReader##."];
        s.coverage = s.coverage.map((c) => ({ ...c, gaps }));
        const a = t3(s);
        expect(a.details.recorded).toBe("yes");
        expect(a.notCaptured).toEqual(gaps.map((g) => `T3: ${g}`));
        expect(t3().notCaptured).toEqual([]);
    });

    // Contract b1c12d23: a backfill that finds T4 started again during a pending range calls what Query Store doesn't show of
    // it "Lost when T4 stopped", never pending (A2's gap, as the runner writes it).
    it("takes a range a backfill finished out of what's pending, and says what it lost in its gap's words", () => {
        const lost = "Lost when T4 stopped: Query Store shows nothing of 2026-11-20 17:15 to 2026-11-20 17:20 UTC, which it still held in memory when T4 stopped, and T4 has started again since, so none of it will show.";
        const backfill = (extra: Partial<QueryCoverage>): QueryCoverage => ({ target: "T4", from: at("20T17:15:00"), to: at("20T17:20:00"), state: "all", backfill: true, sources: ["RCA-PG-13"], gaps: [], ...extra });
        const minutes = { target: "T4" as const, from: at("20T17:15:00"), to: at("20T17:20:00"), now: NOW };
        const s = fixtureSidecar("t4");
        s.coverage.push(backfill({ gaps: [lost] }));
        const a = analyzeQueries({ ...minutes, sidecar: s });
        expect(a.details).toMatchObject({ recorded: "no-rows", pending: [] });
        expect(a.notCaptured).toEqual(["T4: Query Store's evidence in this history holds no query from 17:15:00 to 17:20:00 UTC.", `T4: ${lost}`]);
        expect(a.notCaptured.join(" ")).not.toMatch(/pending publication|next start/i);
        // A backfill that still waits takes the range's place with what's left of it.
        const waits = fixtureSidecar("t4");
        waits.coverage.push(backfill({ readFrom: at("20T17:15:00"), readTo: at("20T17:15:00"), pendingFrom: at("20T17:15:00"), pendingTo: at("20T17:20:00") }));
        expect(analyzeQueries({ ...minutes, sidecar: waits }).details.pending).toEqual([{ from: "2026-11-20T17:15:00Z", to: "2026-11-20T17:20:00Z", expired: false }]);
        // One that waited, then one that finished: neither range is pending any more.
        const twice = fixtureSidecar("t4");
        twice.coverage.push(backfill({ readFrom: at("20T17:15:00"), readTo: at("20T17:15:00"), pendingFrom: at("20T17:15:00"), pendingTo: at("20T17:20:00") }), backfill({ gaps: [lost] }));
        const after = analyzeQueries({ ...minutes, sidecar: twice });
        expect(after.details.pending).toEqual([]);
        expect(after.notCaptured).toContain(`T4: ${lost}`);
    });

    it("sends a DBA to the target's own Query Store while it keeps the minutes, and says when it no longer does", () => {
        expect(t3().nextSteps[0]).toMatch(/^Read the queries and plans in Query Store on T3 for from 17:03:00 to 17:10:00 UTC while it keeps them \(14 days\)/);
        const late = analyzeQueries({ ...window, sidecar: fixtureSidecar("t3"), now: at("20T17:10:00") });
        expect(late.details.retention).toEqual({ days: 14, past: false });
        const past = analyzeQueries({ ...window, sidecar: fixtureSidecar("t3"), now: new Date(at("20T17:10:00").getTime() + 15 * 86_400_000) });
        expect(past.details.retention).toEqual({ days: 14, past: true });
        expect(past.nextSteps[0]).toBe("Query Store on T3 keeps 14 days (STALE_QUERY_THRESHOLD_DAYS), less when it nears its size limit, so it no longer holds from 17:03:00 to 17:10:00 UTC: this history's rows are what's left of them.");
    });
});

describe("Query Store's rules, blind", () => {
    it("names no scenario in what they say", () => {
        const said = [t3(), analyzeQueries({ target: "T4", from: at("20T17:00:00"), to: at("20T17:20:00"), sidecar: fixtureSidecar("t4"), now: NOW })];
        expect(namesAScenario(JSON.stringify(said))).toEqual([]);
    });

    it("never branches on a module's or a statement's text: the same rows under other names reach the same causes and figures", () => {
        const renamed = fixtureSidecar("t3");
        const rename = <T extends { module?: string; statement?: string }>(r: T): T => ({ ...r, ...(r.module ? { module: "[x].[m]" } : {}), ...(r.statement ? { statement: "S" } : {}) });
        renamed.stats = renamed.stats.map(rename);
        renamed.plans = renamed.plans.map(rename);
        const a = t3();
        const b = t3(renamed);
        expect(b.rootCause?.ruleIds).toEqual(a.rootCause?.ruleIds);
        expect(b.findings.map((f) => f.ruleId)).toEqual(a.findings.map((f) => f.ruleId));
        expect(b.details.planChanges.map((c) => [c.queryId, c.newPlan.planId, c.times])).toEqual(a.details.planChanges.map((c) => [c.queryId, c.newPlan.planId, c.times]));
        expect(b.details.top.map((q) => [q.queryId, q.figures, q.change.kind])).toEqual(a.details.top.map((q) => [q.queryId, q.figures, q.change.kind]));
    });
});
