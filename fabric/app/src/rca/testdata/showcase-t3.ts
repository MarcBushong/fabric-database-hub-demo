// T3's showcase regression in Query Store's rows, by the showcase's own timing (scenarios/activity-profiles.json's showcase,
// and its T3 lookup's runs), in a session from 14:00 UTC on 2026-11-24: for the rules' and the investigations' tests (R1, and
// the review of ef670638). The lookup runs only in its own runs, and T3's Query Store intervals are 15 minutes.
//   Cycle 2 (minutes 30 to 60, 6 sessions): plan A from 14:30 to the switch at 14:33, the other sessions quiet from 2 s
//   before it to 5 s after; plan B from 14:33; plan A forced by hand at 85 % of the run, 14:55:30; the run's end at 15:00.
//   Cycle 3 (minutes 75 to 85, 2 sessions): the run unforces plan A at its start, plan A to 35 % of it, plan B back at
//   15:18:30 with cycle 2's plan ID, and automatic plan correction forces plan A again in the same interval.

import { emptySidecar, type QueryEvent, type QueryPlan, type QueryStat, type QueryWait, type SidecarEvidence } from "../sidecar";

/** The lookup's query and its two plans. */
export const SHOWCASE = { lookup: "412", a: "31", b: "58" } as const;

/** A time on the showcase's day, UTC: "14:30:00", or "14:30:00.400". */
export const showcaseAt = (hms: string) => new Date(`2026-11-24T${hms}Z`);

/** "14:30:00" for a time on the showcase's day. */
export const showcaseHms = (d: Date) => d.toISOString().slice(11, 19);

const STEADY_STATEMENT = "SELECT TOP (?) p.patient_id, p.last_name FROM care.patient AS p WHERE p.last_name = ?";

/**
 * One plan's row for Query Store's 15-minute interval from `interval`: executions at `cpuEach` ms of CPU, its first and last
 * execution's ends, read 2 minutes after the interval. The lookup's rows carry its module; another query's, a statement.
 */
export function showcaseStat(planId: string, interval: string, executions: number, cpuEach: number, first: string, last: string, queryId: string = SHOWCASE.lookup, statement = STEADY_STATEMENT): QueryStat {
    const start = showcaseAt(interval);
    return {
        target: "T3",
        capturedAt: new Date(start.getTime() + 17 * 60_000),
        intervalStart: start,
        intervalEnd: new Date(start.getTime() + 15 * 60_000),
        queryId,
        planId,
        ...(queryId === SHOWCASE.lookup ? { module: "[frontdesk].[usp_visit_summary]" } : { statement }),
        executions,
        cpuMs: executions * cpuEach,
        durationMs: executions * cpuEach * 1.25,
        firstExecution: showcaseAt(first),
        lastExecution: showcaseAt(last),
    };
}

/** The baseline's steady query, on its one plan, in every interval from 13:15 to 15:30. */
export function showcaseSteady(): QueryStat[] {
    return Array.from({ length: 9 }, (_, i) => {
        const start = new Date(showcaseAt("13:15:00").getTime() + i * 15 * 60_000);
        return showcaseStat("12", showcaseHms(start), 400, 0.9, showcaseHms(new Date(start.getTime() + 1_000)), showcaseHms(new Date(start.getTime() + 899_000)), "377");
    });
}

/** One of the lookup's plans as a read at `read` saw it. */
export const showcasePlan = (planId: string, read: string, extra: Partial<QueryPlan>): QueryPlan => ({ target: "T3", capturedAt: showcaseAt(read), queryId: SHOWCASE.lookup, planId, module: "[frontdesk].[usp_visit_summary]", ...extra });

/** A Query Store event of the lookup's plan A, seen between `from` and `at`. */
export const showcaseEvent = (kind: QueryEvent["kind"], from: string, at: string, extra: Partial<QueryEvent>): QueryEvent => ({ target: "T3", kind, from: showcaseAt(from), at: showcaseAt(at), queryId: SHOWCASE.lookup, planId: SHOWCASE.a, ...extra });

/** A wait category's total for a plan of a query in Query Store's 15-minute interval from `interval`, read 2 minutes after it. */
export function showcaseWait(queryId: string, planId: string, interval: string, category: string, waitMs: number): QueryWait {
    const start = showcaseAt(interval);
    return { target: "T3", capturedAt: new Date(start.getTime() + 17 * 60_000), intervalStart: start, intervalEnd: new Date(start.getTime() + 15 * 60_000), queryId, planId, category, waitMs };
}

/** Cycle 3's log-rate-pressure run's writer, query 640, with its Log Rate Governor waits, in the interval from 15:15. */
export function showcaseLogWriter(s: SidecarEvidence): SidecarEvidence {
    s.stats.push(showcaseStat("7", "15:15:00", 1_200, 3.5, "15:15:02", "15:29:58", "640", "INSERT INTO care.visit_notes (visit_id, note) VALUES (?, ?)"));
    s.waits.push(showcaseWait("640", "7", "15:15:00", "Log Rate Governor", 48_000));
    return s;
}

/** Cycle 2, with plan A's last execution before the switch ending at `aLast`. */
export function showcaseCycle2(aLast = "14:32:58"): SidecarEvidence {
    const { a, b } = SHOWCASE;
    const s = emptySidecar();
    s.stats = [
        ...showcaseSteady(),
        showcaseStat(a, "14:30:00", 9_000, 2.1, "14:30:00.400", aLast),
        showcaseStat(b, "14:30:00", 3_900, 176, "14:33:00.600", "14:44:59.800"),
        showcaseStat(b, "14:45:00", 3_600, 176, "14:45:00.200", "14:55:31"),
        showcaseStat(a, "14:45:00", 25_000, 2.1, "14:55:30.500", "14:59:59.900"),
    ];
    s.plans = [showcasePlan(a, "14:47:05", { compiled: showcaseAt("14:30:00"), lastCompiled: showcaseAt("14:30:00"), forcingType: "NONE" }), showcasePlan(b, "14:47:05", { compiled: showcaseAt("14:33:00"), lastCompiled: showcaseAt("14:33:00"), forcingType: "NONE", isParallel: true })];
    s.events = [showcaseEvent("forced", "14:55:05", "14:56:05", { forcingType: "MANUAL" })];
    return s;
}

/** Cycle 3, after cycle 2: plan A's row with plan B's return runs past it, since automatic plan correction forced plan A in the same interval. */
export function showcaseCycle3(): SidecarEvidence {
    const { a, b } = SHOWCASE;
    const s = showcaseCycle2();
    s.stats.push(showcaseStat(a, "15:15:00", 4_300, 2.1, "15:15:01", "15:24:59.500"), showcaseStat(b, "15:15:00", 900, 176, "15:18:30.600", "15:22:01"));
    s.plans.push(showcasePlan(a, "15:32:05", { compiled: showcaseAt("14:30:00"), lastCompiled: showcaseAt("15:22:01"), forcingType: "AUTO" }), showcasePlan(b, "15:32:05", { compiled: showcaseAt("14:33:00"), lastCompiled: showcaseAt("15:18:30"), forcingType: "NONE", isParallel: true }));
    s.events.push(showcaseEvent("unforced", "15:14:45", "15:15:45", { forcingType: "MANUAL" }), showcaseEvent("tuning", "15:20:00", "15:20:30", { state: "Active" }), showcaseEvent("forced", "15:21:00", "15:22:00", { forcingType: "AUTO" }));
    return s;
}
