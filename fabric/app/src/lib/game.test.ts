import { afterEach, describe, expect, it } from "vitest";

import { clearScores, gradeGuesses, guessTime, kindsFor, loadScores, saveScore, type GameFault, type Guess } from "./game";

const at = (hhmm: string) => new Date(`2026-11-17T${hhmm}:00Z`);
const fault = (key: string, target: GameFault["target"], kind: string, start: string, end: string, notInEvidence = false): GameFault => ({ key, target, kind, start: at(start), end: at(end), notInEvidence });
const guess = (id: string, target: Guess["target"], kind: string, time: string): Guess => ({ id, target, kind, at: at(time) });

describe('"Find the fault" (W2-d)', () => {
    const faults = [fault("f1", "T3", "cpu-pressure", "14:00", "14:10"), fault("f2", "T1", "blocking-chain", "14:20", "14:30"), fault("f3", "T4", "idle-in-transaction", "14:40", "14:50", true)];

    it("matches a guess on the fault's target within 5 minutes of its window: 3 points for its kind, 1 for another, each fault once", () => {
        const r = gradeGuesses(
            [
                guess("a", "T3", "cpu-pressure", "13:55"), // 5 minutes before: in
                guess("b", "T3", "cpu-pressure", "14:05"), // the same fault again: a false alarm
                guess("c", "T1", "deadlock-storm", "14:35"), // another kind, 5 minutes after: 1 point
                guess("d", "T2", "blocking-chain", "14:25"), // the wrong target
                guess("e", "T3", "io-pressure", "14:16"), // 6 minutes after f1: out
            ],
            faults,
            2,
        );
        expect(r.matches.map((m) => [m.fault.key, m.guess.id, m.points])).toEqual([
            ["f1", "b", 3],
            ["f2", "c", 1],
        ]);
        expect(r.falseAlarms.map((g) => g.id)).toEqual(["a", "d", "e"]);
        expect(r.misses).toEqual([]);
        // T4's idle-in-transaction isn't in the evidence: never a miss, and not in the most a team can score.
        expect(r.notInEvidence.map((f) => f.key)).toEqual(["f3"]);
        expect([r.points, r.maxPoints, r.hints]).toEqual([2, 6, 2]);
    });

    it("prefers the guess of the fault's own kind when two compete, and counts a fault nobody found as a miss", () => {
        const r = gradeGuesses([guess("x", "T3", "plan-regression", "14:02"), guess("y", "T3", "cpu-pressure", "14:09")], faults, 0);
        expect(r.matches.map((m) => [m.fault.key, m.guess.id, m.sameKind])).toEqual([["f1", "y", true]]);
        expect(r.falseAlarms.map((g) => g.id)).toEqual(["x"]);
        expect(r.misses.map((f) => f.key)).toEqual(["f2"]);
        expect(r.points).toBe(3);
    });

    it("reads a guess's time on the session's day, or the next one for a session past midnight, and offers each target's kinds", () => {
        expect(guessTime("14:05", at("13:30"), at("15:00"))?.toISOString()).toBe("2026-11-17T14:05:00.000Z");
        expect(guessTime("00:20", new Date("2026-11-17T23:30:00Z"), new Date("2026-11-18T01:00:00Z"))?.toISOString()).toBe("2026-11-18T00:20:00.000Z");
        expect(guessTime("25:00", at("13:30"), at("15:00"))).toBeNull();
        expect(kindsFor("T5").map((k) => k.id)).toEqual(["ru-storm"]);
        expect(kindsFor("T4").map((k) => k.id)).toContain("replica-lag");
        expect(kindsFor("T1").map((k) => k.id)).not.toContain("healthy-baseline");
    });
});

describe("the game's scores, in this browser only", () => {
    afterEach(() => localStorage.clear());

    it("keeps each team's latest result per session, best first, and clears one session's", () => {
        saveScore("session:a", { team: "Pine", points: 4, maxPoints: 9, hints: 1, at: "2026-12-09T10:00:00Z" });
        saveScore("session:a", { team: "Brick", points: 7, maxPoints: 9, hints: 0, at: "2026-12-09T10:05:00Z" });
        saveScore("session:a", { team: "Pine", points: 6, maxPoints: 9, hints: 0, at: "2026-12-09T10:10:00Z" });
        saveScore("session:b", { team: "Pine", points: 1, maxPoints: 3, hints: 2, at: "2026-12-09T11:00:00Z" });
        expect(loadScores("session:a").map((s) => [s.team, s.points])).toEqual([
            ["Brick", 7],
            ["Pine", 6],
        ]);
        expect(Object.keys(localStorage)).toEqual(["dbhub-insights.game.v1"]);
        clearScores("session:a");
        expect(loadScores("session:a")).toEqual([]);
        expect(loadScores("session:b").map((s) => s.team)).toEqual(["Pine"]);
    });
});
