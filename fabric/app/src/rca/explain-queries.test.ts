import { describe, expect, it } from "vitest";
import { EXPLAIN_QUERIES, EXPLAIN_QUERIES_PROPS, explainQueries, incidentsIn, queryArgs, queryReadWindow, type QueryArgs } from "./explain-queries";
import { INVESTIGATION_PLAYBOOK } from "./playbook";
import { emptySidecar, type SidecarEvidence } from "./sidecar";
import { fixtureSidecar, namesAScenario } from "./testdata/contract";
import { SHOWCASE, showcaseCycle2, showcaseCycle3, showcaseLogWriter, showcaseWait } from "./testdata/showcase-t3";
import type { Episode, InvestigationResult, RcaTarget } from "./types";

const at = (text: string) => new Date(`2026-11-${text}Z`);
const NOW = at("21T12:00:00");
const FROM = at("20T17:03:00");
const TO = at("20T17:10:00");

const episode = (target: RcaTarget, family: string, start: string, last: string): Episode => ({
    key: `${target}-${family}-${start}`,
    target,
    family,
    signal: family,
    unit: "%",
    start: at(start),
    end: null,
    last: at(last),
    peak: 95,
    peakAt: at(start),
    level: 80,
    baseline: 20,
    valued: 6,
    unknown: 0,
    atLevel: 6,
    support: "sustained",
    source: "Database Hub's telemetry",
    confidence: "high",
});

/** An episode as the detector gives one that ended: at its level from `start` to `last`, its first sample back under at `end`. */
const ended = (target: RcaTarget, family: string, start: string, last: string, end: string): Episode => ({ ...episode(target, family, start, last), end: at(end) });

/** The envelope tools.ts gives it: the window, the targets, and a line of what wasn't captured, which the answer keeps. */
const envelope = (target: RcaTarget, from: Date, to: Date): InvestigationResult => ({
    tool: EXPLAIN_QUERIES,
    version: 1,
    window: { fromUtc: from.toISOString(), toUtc: to.toISOString() },
    targets: [target],
    episodes: [],
    findings: [],
    rootCause: null,
    recommendations: [],
    nextSteps: [],
    notCaptured: [`${target}: the envelope's line.`],
});

/** explain_queries on a sidecar, with what its loader was asked. */
async function explain(args: QueryArgs, sidecar: SidecarEvidence, from = FROM, to = TO, episodes: Episode[] = []) {
    const asked: Array<{ from: string; to: string; targets: readonly RcaTarget[] }> = [];
    const result = await explainQueries({
        args,
        from,
        to,
        base: envelope(args.target, from, to),
        sidecar: async (f, t, targets) => {
            asked.push({ from: f.toISOString(), to: t.toISOString(), targets });
            return sidecar;
        },
        episodes,
        resource: [],
        now: NOW,
    });
    return { result, asked };
}

describe("explain_queries' arguments", () => {
    it("takes a target, a query's ID as its digits, and what to rank by", () => {
        expect(queryArgs({ target: "T3" })).toEqual({ target: "T3", rankBy: "cpu" });
        expect(queryArgs({ target: "T4", queryId: "-6412873301142229951", rankBy: "duration" })).toEqual({ target: "T4", queryId: "-6412873301142229951", rankBy: "duration" });
        expect(queryArgs({ target: "T3", queryId: 412 })).toEqual({ target: "T3", queryId: "412", rankBy: "cpu" });
        expect(queryArgs({ target: "T3", queryId: " 412 ", rankBy: "executions" })).toEqual({ target: "T3", queryId: "412", rankBy: "executions" });
        expect(new RegExp(EXPLAIN_QUERIES_PROPS.queryId.pattern).test("-6412873301142229951")).toBe(true);
        expect(new RegExp(EXPLAIN_QUERIES_PROPS.queryId.pattern).test("1e5")).toBe(false);
    });

    it("refuses what it doesn't take, in words, so a guess is never read as an answer", () => {
        expect(queryArgs({ target: "T9" })).toBe('target takes T1, T2, T3, T4, T4-replica, T5; "T9" isn\'t one of them.');
        expect(queryArgs({})).toMatch(/^target takes .*; null isn't one of them\.$/);
        // A 64-bit ID as a JSON number has already lost its last digits.
        expect(queryArgs({ target: "T4", queryId: Number("-6412873301142229951") })).toMatch(/^queryId takes a query's Query Store ID as its digits, in quotes; .* \(a 64-bit ID loses digits as a number\)\.$/);
        for (const queryId of ["412a", "", 4.5, true]) expect(queryArgs({ target: "T3", queryId }), String(queryId)).toMatch(/^queryId takes/);
        expect(queryArgs({ target: "T3", rankBy: "memory" })).toBe('rankBy takes cpu, duration, reads, waits, executions; "memory" isn\'t one of them.');
    });
});

describe("the minutes explain_queries reads", () => {
    it("reads the hour and an interval before the minutes, for a baseline, and an interval after, for a forcing's figures", () => {
        expect(queryReadWindow(FROM, TO)).toEqual({ from: at("20T15:48:00"), to: at("20T17:25:00") });
    });

    // R1's final check of 51701f98: an episode's end, its first sample back under its level, counted as in the minutes, and any
    // CPU incident outranked the rest, so cycle 3's CPU incident, back under at 15:25, was the log rate's from 15:25.
    it("takes the incidents on the target at their level in the minutes, from start to last sample, the one there longest first", () => {
        const cpu = ended("T3", "cpu", "24T15:19:00", "24T15:24:00", "24T15:25:00");
        const logRate = ended("T3", "log_rate", "24T15:25:00", "24T15:29:00", "24T15:30:00");
        const blocking = ended("T3", "blocking", "24T15:13:00", "24T15:22:00", "24T15:23:00");
        const families = (from: string, to: string, episodes = [cpu, logRate, blocking]) => incidentsIn(episodes, "T3", at(from), at(to)).map((e) => e.family);
        // The log rate's minutes, as explain_incident gives them: the CPU incident was back under its level at 15:25.
        expect(families("24T15:25:00", "24T15:30:00")).toEqual(["log_rate"]);
        // The CPU incident's last sample, at 15:24, never outranks the log rate's 4 minutes.
        expect(families("24T15:24:00", "24T15:30:00")).toEqual(["log_rate", "cpu"]);
        expect(families("24T15:19:00", "24T15:24:00")).toEqual(["cpu", "blocking"]);
        expect(families("24T15:14:00", "24T15:20:00")).toEqual(["blocking", "cpu"]);
        // Each at its level 3 minutes there: the earliest.
        expect(families("24T15:19:00", "24T15:22:00", [cpu, blocking])).toEqual(["blocking", "cpu"]);
        // Another target's, or one before the minutes, never.
        expect(incidentsIn([ended("T1", "log_rate", "24T15:25:00", "24T15:29:00", "24T15:30:00"), cpu], "T3", at("24T15:25:00"), at("24T15:30:00"))).toEqual([]);
    });
});

describe("explain_queries' answer", () => {
    it("answers T3's plan regression from the sidecar alone, on the envelope, and reads the minutes it says", async () => {
        const { result, asked } = await explain({ target: "T3", rankBy: "cpu" }, fixtureSidecar("t3"), FROM, TO, [episode("T3", "cpu", "20T17:04:00", "20T17:10:00")]);
        expect(asked).toEqual([{ from: "2026-11-20T15:48:00.000Z", to: "2026-11-20T17:25:00.000Z", targets: ["T3"] }]);
        expect(result).toMatchObject({ tool: EXPLAIN_QUERIES, window: { fromUtc: FROM.toISOString(), toUtc: TO.toISOString() }, targets: ["T3"] });
        expect(result.rootCause).toMatchObject({ ruleIds: ["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"], confidence: "high" });
        expect(result.rootCause?.statement).toContain("The CPU rose at 17:04:00 UTC, as the new plan first ran");
        // Without a CPU incident in the minutes, the rise isn't claimed: the window's episodes are what ties it.
        expect((await explain({ target: "T3", rankBy: "cpu" }, fixtureSidecar("t3"))).result.rootCause?.statement).not.toContain("The CPU rose");
        expect(result.details).toMatchObject({ target: "T3", recorded: "yes", rankBy: "cpu" });
        expect(result.details.top[0].queryId).toBe("412");
        expect(result.recommendations.map((r) => r.id)).toContain("CPU-FORCE-PLAN");
        expect(result.details.planChanges[0]).toMatchObject({ queryId: "412", newPlan: { planId: "58" }, before: [expect.objectContaining({ planId: "31" })] });
        expect(result.notCaptured).toContain("T3: the envelope's line.");
        const text = JSON.stringify(result);
        expect(JSON.parse(text)).toMatchObject({ tool: EXPLAIN_QUERIES });
        expect(namesAScenario(text)).toEqual([]);
    });

    // The re-check of 17b36ed1 and R1's final check of 51701f98, by cycle 3's incidents as the detector gives them: its CPU at
    // its level from 15:19 to 15:24, back under at 15:25; its log rate from 15:25 to 15:29, back under at 15:30; and its
    // blocking chain from 15:13 to 15:22. The lookup only reads, and its return caused the CPU alone.
    describe("over cycle 3's incidents: the one there longest, named, and plan 58's return the cause only of minutes it causes every incident of", () => {
        const cpu = ended("T3", "cpu", "24T15:19:00", "24T15:24:00", "24T15:25:00");
        const logRate = ended("T3", "log_rate", "24T15:25:00", "24T15:29:00", "24T15:30:00");
        const blocking = ended("T3", "blocking", "24T15:13:00", "24T15:22:00", "24T15:23:00");
        const minutes = async (from: string, to: string, episodes: Episode[], sidecar = showcaseCycle3()) => (await explain({ target: "T3", rankBy: "cpu" }, sidecar, at(from), at(to), episodes)).result;
        const regressionOf = (r: InvestigationResult) => r.findings.find((f) => f.ruleId === "QS-PLAN-REGRESSION");
        const recommended = (r: InvestigationResult) => r.recommendations.map((x) => x.id);

        it("15:25 to 15:30, the log rate's minutes as explain_incident gives them: its incident alone, and the return a warning", async () => {
            for (const from of ["24T15:25:00", "24T15:26:00"]) {
                const r = await minutes(from, "24T15:30:00", [cpu, logRate]);
                expect(r.rootCause, from).toBeNull();
                expect(regressionOf(r), from).toMatchObject({ severity: "warning", title: "Plan 58 of query 412 came back: 176 ms of CPU an execution, 84 times plan 31's before it" });
                expect(r.findings.map((f) => f.ruleId), from).toContain("QS-PLAN-FORCED");
                expect(recommended(r), from).not.toContain("CPU-FORCE-PLAN");
                expect(r.details, from).toMatchObject({ incident: { key: logRate.key, family: "log_rate", startUtc: "2026-11-24T15:25:00Z", lastUtc: "2026-11-24T15:29:00Z", endUtc: "2026-11-24T15:30:00Z" }, otherIncidents: [] });
                // One incident: no next step about several.
                expect(r.nextSteps.join(" "), from).not.toMatch(/incidents on T3/);
            }
            // QS-WAITS reads the log rate's category: the writer that waited on it is their cause.
            const writer = await minutes("24T15:25:00", "24T15:30:00", [cpu, logRate], showcaseLogWriter(showcaseCycle3()));
            expect(writer.rootCause?.ruleIds).toEqual(["QS-WAITS"]);
            expect(recommended(writer)).toContain("LOG-BATCH");
        });

        it("15:24 to 15:30, with the CPU incident's last sample: still the log rate's, and no rule's cause is the cause of both", async () => {
            const tail = await minutes("24T15:24:00", "24T15:30:00", [cpu, logRate], showcaseLogWriter(showcaseCycle3()));
            expect(tail.rootCause).toBeNull();
            expect(regressionOf(tail)?.severity).toBe("warning");
            expect(tail.findings.map((f) => f.ruleId)).toContain("QS-WAITS");
            expect(recommended(tail)).not.toContain("CPU-FORCE-PLAN");
            expect(tail.details).toMatchObject({ incident: { family: "log_rate" }, otherIncidents: [{ key: cpu.key, family: "cpu", endUtc: "2026-11-24T15:25:00Z" }] });
            expect(tail.nextSteps[0]).toBe(
                `These minutes hold 2 incidents on T3, each with the rules this answer ran for its signal: log_rate from 15:25:00 to 15:29:00 UTC (episodeKey ${logRate.key}): QS-PLAN-REGRESSION and QS-WAITS, of which QS-WAITS found its cause; and cpu from 15:19:00 to 15:24:00 UTC (episodeKey ${cpu.key}): QS-PLAN-REGRESSION, which found its cause. This answer names no root cause: QS-PLAN-REGRESSION and QS-WAITS each found the cause of one or more of them, not of each. To see each one's own cause and evidence, call explain_incident with its episodeKey.`,
            );
        });

        it("a CPU incident with the blocking chain in its minutes: the return doesn't cause the chain, so it's a warning, and the top queries by CPU aren't their cause either", async () => {
            const chain = await minutes("24T15:19:00", "24T15:23:00", [cpu, logRate, blocking]);
            expect(chain.rootCause).toBeNull();
            expect(regressionOf(chain)?.severity).toBe("warning");
            expect(recommended(chain)).not.toContain("CPU-FORCE-PLAN");
            expect(chain.details).toMatchObject({ incident: { family: "cpu" }, otherIncidents: [{ key: blocking.key, family: "blocking" }] });
            // Its lock waits are the chain's own report's: the first next step names both, each with its episodeKey, and the cause
            // found of the CPU incident alone: the regression's, never the top query's beside it (the review of f1b76895).
            expect(chain.nextSteps[0]).toMatch(/^These minutes hold 2 incidents on T3, .* This answer names no root cause: QS-PLAN-REGRESSION found the cause of one or more of them, not of each\. To see each one's own cause and evidence, call explain_incident with its episodeKey\.$/);
            for (const e of [cpu, blocking]) expect(chain.nextSteps[0]).toContain(`(episodeKey ${e.key})`);
        });

        // The review of 8197da54: explain_incident gives the CPU incident's minutes to its end, 15:25, which holds the log rate's
        // first sample too. A null cause there said why only in its details.
        it("15:19 to 15:25, the CPU incident's minutes as explain_incident gives them: no wrong cause, and a first next step that names both incidents with their episodeKeys", async () => {
            const span = await minutes("24T15:19:00", "24T15:25:00", [cpu, logRate]);
            expect(span.details).toMatchObject({ incident: { key: cpu.key, family: "cpu" }, otherIncidents: [{ key: logRate.key, family: "log_rate" }] });
            expect(span.rootCause).toBeNull();
            expect(regressionOf(span)?.severity).toBe("warning");
            expect(recommended(span)).not.toContain("CPU-FORCE-PLAN");
            expect(span.nextSteps[0]).toBe(
                `These minutes hold 2 incidents on T3, each with the rules this answer ran for its signal: cpu from 15:19:00 to 15:24:00 UTC (episodeKey ${cpu.key}): QS-PLAN-REGRESSION and QS-TOP-CPU, of which QS-PLAN-REGRESSION found its cause; and log_rate from 15:25:00 to 15:29:00 UTC (episodeKey ${logRate.key}): QS-PLAN-REGRESSION, which found no cause of it. This answer names no root cause: QS-PLAN-REGRESSION found the cause of one or more of them, not of each. To see each one's own cause and evidence, call explain_incident with its episodeKey.`,
            );
            // The chat says no single cause was found, with the step's reason, and never picks one (the review of 4b35ee1c).
            expect(INVESTIGATION_PLAYBOOK).toContain("When explain_queries gives no rootCause and its first next step names several incidents, say that no single cause was found, with the reason that step gives, never pick one");
            expect(INVESTIGATION_PLAYBOOK).not.toContain("no single cause explains those minutes");
            // With a parallelism incident the lookup waited most in, in its place: the return is the cause of each, as the step says.
            const parallel = ended("T3", "parallelism", "24T15:19:00", "24T15:24:00", "24T15:25:00");
            const waited = showcaseCycle3();
            waited.waits.push(showcaseWait(SHOWCASE.lookup, SHOWCASE.b, "15:15:00", "Parallelism", 9_400));
            const both = await minutes("24T15:19:00", "24T15:25:00", [cpu, parallel], waited);
            expect(both.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
            expect(both.nextSteps[0]).toBe(
                `These minutes hold 2 incidents on T3, each with the rules this answer ran for its signal: cpu from 15:19:00 to 15:24:00 UTC (episodeKey ${cpu.key}): QS-PLAN-REGRESSION and QS-TOP-CPU; and parallelism from 15:19:00 to 15:24:00 UTC (episodeKey ${parallel.key}): QS-PLAN-REGRESSION. This answer's root cause is the cause of each of them. To see each one's own cause and evidence, call explain_incident with its episodeKey.`,
            );
        });

        // The review of 4b35ee1c: the step's "no rule's cause is the cause of each" covered minutes without a root cause for
        // other reasons, and the playbook had the chat say that no single cause explains them, which nothing had shown.
        it("says why there's no root cause as found: Query Store's evidence not in this history, no rule for those signals, or a queryId that narrowed the rules", async () => {
            const step = (r: InvestigationResult) => r.nextSteps[0].replace(/^These minutes hold \d incidents on T\d, each with the rules this answer ran for its signal: .*?\. (?=This answer)/, "");
            const tail = " To see each one's own cause and evidence, call explain_incident with its episodeKey.";
            // Query Store's evidence of the minutes isn't in this history, or its model lacks the tables, or T5 has no Query Store.
            expect(step(await minutes("24T15:24:00", "24T15:30:00", [cpu, logRate], emptySidecar()))).toBe(`This answer names no root cause: this history holds no query from Query Store's evidence of these minutes, as its notCaptured says.${tail}`);
            expect(step(await minutes("24T15:24:00", "24T15:30:00", [cpu, logRate], { ...emptySidecar(), missing: ["RCA Query Stats"] }))).toBe(`This answer names no root cause: this history's model doesn't have Query Store's tables yet, as its notCaptured says.${tail}`);
            const t5 = (await explain({ target: "T5", rankBy: "cpu" }, emptySidecar(), at("24T15:24:00"), at("24T15:30:00"), [ended("T5", "ru", "24T15:24:00", "24T15:28:00", "24T15:29:00"), ended("T5", "throttling", "24T15:25:00", "24T15:27:00", "24T15:28:00")])).result;
            expect(step(t5)).toBe(`This answer names no root cause: Azure Cosmos DB has no Query Store.${tail}`);
            // A blocking chain and a deadlock, whose causes no rule here names, though plan 58's return is in the minutes' reads.
            const locks = await minutes("24T15:26:00", "24T15:30:00", [ended("T3", "blocking", "24T15:26:00", "24T15:29:00", "24T15:30:00"), ended("T3", "deadlock", "24T15:27:00", "24T15:27:00", "24T15:28:00")]);
            expect(regressionOf(locks)?.severity).toBe("warning");
            expect(step(locks)).toBe(`This answer names no root cause: explain_queries' rules name no cause of blocking or deadlock.${tail}`);
            // The CPU and parallelism minutes asked about query 377: without queryId, plan 58's return is the cause of each.
            const parallel = ended("T3", "parallelism", "24T15:19:00", "24T15:24:00", "24T15:25:00");
            const waited = showcaseCycle3();
            waited.waits.push(showcaseWait(SHOWCASE.lookup, SHOWCASE.b, "15:15:00", "Parallelism", 9_400));
            const narrowed = (await explain({ target: "T3", queryId: "377", rankBy: "cpu" }, waited, at("24T15:19:00"), at("24T15:25:00"), [cpu, parallel])).result;
            expect(narrowed.rootCause).toBeNull();
            expect(step(narrowed)).toBe(`This answer names no root cause: with queryId 377, its rules read that query alone and found no cause of them in it; explain_queries without queryId reads all of these minutes' queries, where QS-PLAN-REGRESSION finds their root cause, the cause of each of them.${tail}`);
            expect((await minutes("24T15:19:00", "24T15:25:00", [cpu, parallel], waited)).rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
            // Nothing in them that the rules it ran found: the log rate's first, with no writer, and a blocking chain.
            const quiet = await minutes("24T15:25:00", "24T15:30:00", [logRate, ended("T3", "blocking", "24T15:27:00", "24T15:28:00", "24T15:29:00")]);
            expect(step(quiet)).toBe(`This answer names no root cause: the rules it ran found no cause of any of them in Query Store's evidence of these minutes.${tail}`);
        });

        // The review of f1b76895: the queryId's reason came with any queryId, though QS-WAITS and QS-LOCK-WAITS read every query
        // and QS-TOP-CPU runs only for a first incident of CPU or connections; the top query read as a cause of the CPU incident
        // beside a regression; and one CPU incident asked about another query had no root cause and no reason.
        it("gives the queryId's reason only when it hid a cause, the top query's cause of some only without a regression, and whose the most CPU was", async () => {
            const step = (r: InvestigationResult) => r.nextSteps[0].replace(/^These minutes hold \d incidents on T\d, each with the rules this answer ran for its signal: .*?\. (?=This answer)/, "");
            const tail = " To see each one's own cause and evidence, call explain_incident with its episodeKey.";
            // Cycle 2 with plan B at about plan A's cost: no regression, and the lookup used the most CPU.
            const steady = () => {
                const s = showcaseCycle2();
                s.stats = s.stats.map((r) => (r.planId === SHOWCASE.b ? { ...r, cpuMs: r.executions * 2.5, durationMs: r.executions * 3.1 } : r));
                return s;
            };
            const io = ended("T3", "io", "24T14:34:00", "24T14:54:00", "24T14:55:00");
            const busy = ended("T3", "cpu", "24T14:40:00", "24T14:45:00", "24T14:46:00");
            const blocked = ended("T3", "blocking", "24T14:41:00", "24T14:43:00", "24T14:44:00");
            const ask = async (episodes: Episode[], queryId?: string) => (await explain({ target: "T3", rankBy: "cpu", ...(queryId ? { queryId } : {}) }, steady(), at("24T14:33:30"), at("24T14:56:00"), episodes)).result;
            // Buffer IO's minutes first, with no Buffer IO waiter: the same answer with query 377 or without it.
            const found = `This answer names no root cause: the rules it ran found no cause of any of them in Query Store's evidence of these minutes.${tail}`;
            expect(step(await ask([io, busy], "377"))).toBe(found);
            expect(step(await ask([io, busy]))).toBe(found);
            // The CPU incident first, with a blocking chain: the top query found the cause of the CPU incident alone, with no
            // regression; asked about query 377, that's what the queryId hid, and a next step says whose the most CPU was.
            expect(step(await ask([busy, blocked]))).toBe(`This answer names no root cause: QS-TOP-CPU found the cause of one or more of them, not of each.${tail}`);
            const hid = await ask([busy, blocked], "377");
            expect(step(hid)).toBe(`This answer names no root cause: with queryId 377, its rules read that query alone and found no cause of them in it; explain_queries without queryId reads all of these minutes' queries, where QS-TOP-CPU finds the cause of one or more of them, not of each.${tail}`);
            expect(hid.nextSteps[1]).toMatch(/^Query 377 didn't use the most CPU of the captured top queries in .*, so this answer names no cause from them: query 412 \(\[frontdesk\]\.\[usp_visit_summary\]\) did, \d+ % of the captured top queries' CPU\. explain_queries without queryId reads all of these minutes' queries\.$/);
            // The CPU incident alone, asked about query 377: no root cause, and that next step first.
            const alone = await ask([busy], "377");
            expect(alone.rootCause).toBeNull();
            expect(alone.nextSteps[0]).toMatch(/^Query 377 didn't use the most CPU of the captured top queries in .*: query 412 \(\[frontdesk\]\.\[usp_visit_summary\]\) did, /);
            expect((await ask([busy], "412")).rootCause?.ruleIds).toEqual(["QS-TOP-CPU"]);
        });

        it("keeps the return the cause of the CPU incident's minutes alone, and of minutes with no incident on the target; a blocking chain's alone, a warning", async () => {
            const own = await minutes("24T15:19:00", "24T15:24:00", [cpu, logRate]);
            expect(own.details).toMatchObject({ incident: { family: "cpu" }, otherIncidents: [] });
            expect(own.rootCause).toMatchObject({ ruleIds: ["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"], confidence: "high" });
            expect(own.rootCause?.statement).toContain("The CPU rose at 15:19:00 UTC, as plan 58 came back");
            expect(regressionOf(own)?.severity).toBe("critical");
            // The regression's advice alone: the top queries' is for a cause of theirs.
            expect(recommended(own)).not.toContain("CPU-SARGABLE");
            const none = await minutes("24T15:26:00", "24T15:30:00", [ended("T1", "log_rate", "24T15:25:00", "24T15:29:00", "24T15:30:00")]);
            expect(none.details).toMatchObject({ incident: null, otherIncidents: [] });
            expect(none.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
            const blocked = await minutes("24T15:26:00", "24T15:30:00", [ended("T3", "blocking", "24T15:26:00", "24T15:29:00", "24T15:30:00")]);
            expect(blocked.rootCause).toBeNull();
            expect(regressionOf(blocked)?.severity).toBe("warning");
        });

        // R1's live check of 63f4f9bb, on the deployment's real history: plan 203's return at 22:27:14, after T3's CPU incident's
        // last sample at 22:23:45, was named as a cause of that incident in its blocking chain's minutes. A regression raised an
        // incident only when its change came no later than the incident's onset: its first sample at its level, or the end of
        // the bin that sample averages from its start. Here, plan 58's return at 15:18:30.600.
        /** A CPU incident as Database Hub's bins give it: each a minute, stamped at its start (Episode.sampleMs). */
        const hub = (start: string, last: string, end: string): Episode => ({ ...ended("T3", "cpu", start, last, end), sampleMs: 60_000 });
        /** One as the RCA capture's samples give it, stamped at their end (T3's resource rows). */
        const capture = (start: string, last: string, end: string): Episode => ({ ...ended("T3", "cpu", start, last, end), source: "the RCA capture" });
        const after = ["24T15:24:00", "24T15:25:00"] as const;

        it("a CPU incident that ended before plan 58's return, beside a blocking chain: no cause credit, and the step doesn't name QS-PLAN-REGRESSION", async () => {
            const earlier = hub("24T15:12:00", "24T15:17:00", "24T15:18:00");
            const chain = ended("T3", "blocking", "24T15:14:00", "24T15:25:00", "24T15:26:00");
            const r = await minutes("24T15:14:00", "24T15:26:00", [earlier, chain]);
            expect(r.details).toMatchObject({ incident: { key: chain.key, family: "blocking" }, otherIncidents: [{ key: earlier.key, family: "cpu" }] });
            expect(r.rootCause).toBeNull();
            expect(regressionOf(r)).toMatchObject({ severity: "warning", title: "Plan 58 of query 412 came back: 176 ms of CPU an execution, 84 times plan 31's before it" });
            expect(recommended(r)).not.toContain("CPU-FORCE-PLAN");
            // QS-PLAN-REGRESSION checked the CPU incident and credits it with nothing; no rule here checks a blocking chain.
            expect(r.nextSteps[0]).toContain(`blocking from 15:14:00 to 15:25:00 UTC (episodeKey ${chain.key}): none; and cpu from 15:12:00 to 15:17:00 UTC (episodeKey ${earlier.key}): QS-PLAN-REGRESSION, which found no cause of it.`);
            expect(r.nextSteps[0]).not.toContain("QS-PLAN-REGRESSION found");
            expect(r.nextSteps[0]).toContain("This answer names no root cause: the rules it ran found no cause of any of them in Query Store's evidence of these minutes.");
        });

        it("minutes that hold only an earlier CPU incident's tail: plan 58's return, after its onset, isn't their root cause", async () => {
            const earlier = hub("24T15:12:00", "24T15:17:00", "24T15:18:00");
            const tail = await minutes("24T15:17:00", "24T15:25:00", [earlier]);
            expect(tail.details).toMatchObject({ incident: { key: earlier.key }, otherIncidents: [] });
            expect(tail.rootCause?.ruleIds ?? []).not.toContain("QS-PLAN-REGRESSION");
            expect(regressionOf(tail)?.severity).toBe("warning");
            expect(recommended(tail)).not.toContain("CPU-FORCE-PLAN");
            // The minutes' top query by CPU is their cause, as for a CPU incident without a regression, with its advice (FE2 item 7).
            expect(tail.rootCause).toMatchObject({ ruleIds: ["QS-TOP-CPU"], statement: expect.stringContaining("query 412 ([frontdesk].[usp_visit_summary]) used the most CPU") });
            expect(recommended(tail)).toEqual(expect.arrayContaining(["CPU-SARGABLE", "CPU-MISSING-INDEX"]));
        });

        it("a return after the CPU incident's onset, inside it: a finding, never its cause", async () => {
            for (const inside of [hub("24T15:16:00", ...after), capture("24T15:17:30", ...after)]) {
                const r = await minutes("24T15:16:00", "24T15:25:00", [inside]);
                expect(r.rootCause?.ruleIds, inside.source).toEqual(["QS-TOP-CPU"]);
                expect(regressionOf(r)?.severity, inside.source).toBe("warning");
                expect(recommended(r), inside.source).not.toContain("CPU-FORCE-PLAN");
            }
        });

        it("the boundary: a change no later than the first sample's own time, or than the end of the minute a bin averages from its start", async () => {
            const causeOf = async (e: Episode) => (await minutes("24T15:19:00", "24T15:24:00", [e])).rootCause?.ruleIds[0];
            // Database Hub's bins: the bin from 15:18 averages 15:18 to 15:19, which holds the return; the bin from 15:17 doesn't.
            expect(await causeOf(hub("24T15:18:00", ...after))).toBe("QS-PLAN-REGRESSION");
            expect(await causeOf(hub("24T15:17:00", ...after))).toBe("QS-TOP-CPU");
            // The capture's samples, stamped at their end: the one at 15:18:45 averages time after the return; 15:18:15's doesn't.
            expect(await causeOf(capture("24T15:18:45", ...after))).toBe("QS-PLAN-REGRESSION");
            expect(await causeOf(capture("24T15:18:15", ...after))).toBe("QS-TOP-CPU");
            // To the millisecond: at the onset, the cause; a millisecond after it, never.
            expect(await causeOf(capture("24T15:18:30.600", ...after))).toBe("QS-PLAN-REGRESSION");
            expect(await causeOf(capture("24T15:18:30.599", ...after))).toBe("QS-TOP-CPU");
            expect(await causeOf(hub("24T15:17:30.600", ...after))).toBe("QS-PLAN-REGRESSION");
            expect(await causeOf(hub("24T15:17:30.599", ...after))).toBe("QS-TOP-CPU");
            // Kept: cycle 2's switch at 14:33:00.600, in the bin its CPU incident opened with; and the fixture's plan 58, first run
            // at 17:03:12 and compiled 49 s before its CPU incident's first busy minute, 17:04.
            const cycle2 = (await explain({ target: "T3", rankBy: "cpu" }, showcaseCycle2(), at("24T14:33:00"), at("24T14:56:00"), [{ ...ended("T3", "cpu", "24T14:33:00", "24T14:55:00", "24T14:56:00"), sampleMs: 60_000 }])).result;
            expect(cycle2.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
            const fixture = (await explain({ target: "T3", rankBy: "cpu" }, fixtureSidecar("t3"), FROM, TO, [{ ...ended("T3", "cpu", "20T17:04:00", "20T17:09:00", "20T17:10:00"), sampleMs: 60_000 }])).result;
            expect(fixture.rootCause?.ruleIds).toEqual(["QS-PLAN-REGRESSION", "QS-PLAN-FORCED"]);
        });

        // FE2 item 7: a whole session's window judged each plan's latest change alone, so cycle 3's return of plan 58 hid cycle 2's
        // change to it, which explain_incident credits as cycle 2's CPU incident's cause, and took cycle 2's force by hand for its
        // response; and the several-incidents step said only that it ran the rules for the first one's signal.
        it("a whole session's minutes: each of plan 58's changes judged, each the cause of its own CPU incident, with its own response", async () => {
            const cycle2Cpu = hub("24T14:33:00", "24T14:55:00", "24T14:56:00");
            const session = await minutes("24T14:30:00", "24T15:30:00", [cycle2Cpu, blocking, cpu, logRate]);
            expect(session.details.incident).toMatchObject({ key: cycle2Cpu.key, family: "cpu" });
            const plan58 = session.details.planChanges.filter((c) => c.newPlan.planId === SHOWCASE.b).sort((a, b) => (a.newPlan.firstExecutionUtc ?? "").localeCompare(b.newPlan.firstExecutionUtc ?? ""));
            // Each with its own run: cycle 2's change to 14:55:31, before the plan's return.
            expect(plan58.map((c) => [c.kind, c.regression, c.newPlan.firstExecutionUtc, c.newPlan.lastExecutionUtc, c.newPlan.executions])).toEqual([
                ["new", true, "2026-11-24T14:33:00Z", "2026-11-24T14:55:31Z", 7_500],
                ["came-back", true, "2026-11-24T15:18:30Z", "2026-11-24T15:22:01Z", 900],
            ]);
            const regression = (title: string) => session.findings.find((f) => f.ruleId === "QS-PLAN-REGRESSION" && f.title === title);
            const changed = regression("Plan 58 of query 412: 176 ms of CPU an execution, 84 times its earlier plan's");
            const cameBack = regression("Plan 58 of query 412 came back: 176 ms of CPU an execution, 84 times plan 31's before it");
            expect(session.findings.filter((f) => f.ruleId === "QS-PLAN-REGRESSION")).toHaveLength(2);
            expect([changed?.severity, cameBack?.severity]).toEqual(["warning", "warning"]);
            // Each with its own rise and tuning, and its own response: cycle 2's force by hand, cycle 3's automatic plan correction.
            expect(changed?.detail).toContain("The CPU rose at 14:33:00 UTC, as the new plan first ran.");
            expect(changed?.detail).not.toContain("automatic tuning");
            expect(cameBack?.detail).toContain("The CPU rose at 15:19:00 UTC, as plan 58 came back, and automatic tuning recommended forcing the earlier plan for the same query.");
            const forced = (title: string) => session.findings.find((f) => f.ruleId === "QS-PLAN-FORCED" && f.title === title)?.detail;
            expect(forced("Plan 31 forced by hand (sys.sp_query_store_force_plan)")).toContain("Plan 58 last ran at 14:55:31 UTC.");
            expect(forced("Plan 31 forced by hand (sys.sp_query_store_force_plan)")).not.toContain("automatic tuning's recommendation");
            expect(forced("Plan 31 forced by automatic plan correction")).toContain("(automatic tuning's recommendation: Active at 15:20:30 UTC). It was compiled again at 15:22:01 UTC. Plan 58 last ran at 15:22:01 UTC.");
            expect(session.rootCause).toBeNull();
            expect(session.nextSteps[0]).toBe(
                `These minutes hold 4 incidents on T3, each with the rules this answer ran for its signal: cpu from 14:33:00 to 14:55:00 UTC (episodeKey ${cycle2Cpu.key}): QS-PLAN-REGRESSION and QS-TOP-CPU, of which QS-PLAN-REGRESSION found its cause; blocking from 15:13:00 to 15:22:00 UTC (episodeKey ${blocking.key}): none; cpu from 15:19:00 to 15:24:00 UTC (episodeKey ${cpu.key}): QS-PLAN-REGRESSION and QS-TOP-CPU, of which QS-PLAN-REGRESSION found its cause; and log_rate from 15:25:00 to 15:29:00 UTC (episodeKey ${logRate.key}): QS-PLAN-REGRESSION, which found no cause of it. This answer names no root cause: QS-PLAN-REGRESSION found the cause of one or more of them, not of each. To see each one's own cause and evidence, call explain_incident with its episodeKey.`,
            );
            // One next step compares plan 58 with plan 31 for both changes.
            expect(session.nextSteps.filter((s) => s.startsWith("Compare plan 58 with plan 31 of query 412"))).toHaveLength(1);
            // What explain_incident gives cycle 2's CPU incident from its own minutes: the change of 14:33, its cause.
            const own = await minutes("24T14:32:00", "24T14:56:00", [cycle2Cpu]);
            expect(own.rootCause?.statement).toContain("changed to a new plan: plan 58, compiled at 14:33:00 UTC");
        });
    });

    it("answers about one query when asked, and says when the capture's top lists don't hold it", async () => {
        const one = (await explain({ target: "T3", queryId: "412", rankBy: "cpu" }, fixtureSidecar("t3"))).result;
        expect(one.details.top.map((q) => q.queryId)).toEqual(["412"]);
        expect(one.details.planChanges.map((c) => c.queryId)).toEqual(["412"]);
        expect(one.rootCause?.ruleIds).toContain("QS-PLAN-REGRESSION");

        const absent = (await explain({ target: "T3", queryId: "999", rankBy: "cpu" }, fixtureSidecar("t3"))).result;
        expect(absent.details.top).toEqual([]);
        expect(absent.details.planChanges).toEqual([]);
        expect(absent.notCaptured).toContain("T3: query 999 isn't in Query Store's top lists in these minutes, as the capture read them.");
    });

    it("keeps T4's 64-bit query ID whole", async () => {
        const id = "-6412873301142229951";
        const { result } = await explain({ target: "T4", queryId: id, rankBy: "duration" }, fixtureSidecar("t4"), at("20T17:02:30"), at("20T17:12:20"));
        expect(result.details.top.map((q) => q.queryId)).toEqual([id]);
        expect(JSON.stringify(result)).toContain(`"queryId":"${id}"`);
    });

    it("says what a read at its limit left out, and nothing about one query when the history has no rows to look in", async () => {
        const cut: SidecarEvidence = { ...fixtureSidecar("t3"), cut: [{ table: "RCA Query Stats", until: at("20T17:05:00") }] };
        expect((await explain({ target: "T3", rankBy: "cpu" }, cut)).result.notCaptured).toContain(
            "RCA Query Stats: the window holds more rows than one query returns, so what it holds from 17:05:00 UTC on wasn't read; ask about a narrower window",
        );
        // The plans, read newest first in reads of PLAN_QUERY_IDS queries (the re-check of fc430a78): one line, from the latest stop.
        const plansCut = (...untils: string[]): SidecarEvidence => ({ ...fixtureSidecar("t3"), cut: untils.map((u) => ({ table: "RCA Query Plans", until: at(u), newestFirst: true })) });
        const plansLines = async (s: SidecarEvidence) => (await explain({ target: "T3", rankBy: "cpu" }, s)).result.notCaptured.filter((l) => l.startsWith("RCA Query Plans:"));
        expect(await plansLines(plansCut("20T09:00:00"))).toEqual(["RCA Query Plans: these minutes' queries have more plan rows than one query returns, so the rows read before 2026-11-20 09:00:00 UTC weren't read; ask about a narrower window"]);
        expect(await plansLines(plansCut("20T09:00:00", "20T11:30:00"))).toEqual([
            "RCA Query Plans: these minutes' queries have more plan rows than one query returns, so some of the rows read before 2026-11-20 11:30:00 UTC weren't read; ask about a narrower window",
        ]);
        const older: SidecarEvidence = { ...emptySidecar(), missing: ["RCA Query Coverage", "RCA Query Stats"] };
        const { result } = await explain({ target: "T3", queryId: "412", rankBy: "cpu" }, older);
        expect(result.details.recorded).toBe("model-missing");
        expect(result.rootCause).toBeNull();
        expect(result.notCaptured).toEqual([
            "T3: the envelope's line.",
            "T3: this history's model doesn't have Query Store's tables yet (RCA Query Coverage, RCA Query Stats), so it holds no per-query statistics; ./scripts/deploy.ps1 updates the model.",
        ]);
    });
});
