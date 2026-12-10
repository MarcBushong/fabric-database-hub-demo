// "Find the fault" (W2-d, ADR 0030's amendment on Wave 2's views): a workshop game. A team reads a saved session's
// evidence blind, guesses its faults, and only then reveals the answer key. This is its scoring: a guess matches a fault
// on the same target whose window, widened by 5 minutes at each end, holds the guess's time, for 3 points with the same
// kind and 1 with another; each fault matches one guess at most; each hint used costs a point. A fault the scoreboard marks
// Not supported isn't in the evidence, so it never counts as the team's miss. Scores stay in the player's own browser.

import { SCENARIOS } from "./scenarios";
import type { FilterTarget } from "./view-state";

const MIN = 60_000;
/** How far outside a fault's window a guess still matches it. */
export const TOLERANCE_MINUTES = 5;
export const SAME_KIND_POINTS = 3;
export const OTHER_KIND_POINTS = 1;
export const HINT_COST = 1;

/** The kinds a guess can name on a target: the catalog's, less the healthy baseline. */
export function kindsFor(target: FilterTarget): Array<{ id: string; title: string }> {
    return SCENARIOS.filter((s) => s.id !== "healthy-baseline" && s.targets.includes(target)).map((s) => ({ id: s.id, title: s.title }));
}

export function kindTitle(kind: string): string {
    return SCENARIOS.find((s) => s.id === kind)?.title ?? kind;
}

export interface Guess {
    id: string;
    target: FilterTarget;
    kind: string;
    at: Date;
}

/** A fault of the session, from the answer key, read only at the reveal. */
export interface GameFault {
    key: string;
    target: FilterTarget;
    kind: string;
    start: Date;
    end: Date;
    /** The scoreboard marks it Not supported: the evidence can't show it. */
    notInEvidence: boolean;
    /** Why, when it isn't in the evidence. */
    note?: string;
}

export interface GameMatch {
    fault: GameFault;
    guess: Guess;
    points: number;
    sameKind: boolean;
}

export interface GameResult {
    matches: GameMatch[];
    /** Faults the evidence can show that no guess matched. */
    misses: GameFault[];
    /** Faults the evidence can't show that no guess matched: never misses. */
    notInEvidence: GameFault[];
    /** Guesses that matched no fault. */
    falseAlarms: Guess[];
    hints: number;
    /** The matches' points, less a point per hint. */
    points: number;
    /** The most a team can score: 3 points for each fault the evidence can show. */
    maxPoints: number;
}

/** How far a guess's time is from a fault's window, in minutes: 0 inside it. */
const distance = (g: Guess, f: GameFault) => Math.max(0, f.start.getTime() - g.at.getTime(), g.at.getTime() - f.end.getTime()) / MIN;

/** Whether a guess can match a fault: the same target, at a time in its window widened by the tolerance. */
export function canMatch(g: Guess, f: GameFault): boolean {
    return g.target === f.target && distance(g, f) <= TOLERANCE_MINUTES;
}

/**
 * The team's result: each fault matched once at most, the same kind before another, then the nearer time; the guesses
 * left over are false alarms; the faults left over are misses, unless the evidence can't show them.
 */
export function gradeGuesses(guesses: readonly Guess[], faults: readonly GameFault[], hints: number): GameResult {
    const pairs: Array<{ g: Guess; f: GameFault; points: number; d: number }> = [];
    for (const f of faults) {
        for (const g of guesses) {
            if (!canMatch(g, f)) continue;
            pairs.push({ g, f, points: g.kind === f.kind ? SAME_KIND_POINTS : OTHER_KIND_POINTS, d: distance(g, f) });
        }
    }
    pairs.sort((a, b) => b.points - a.points || a.d - b.d || a.f.start.getTime() - b.f.start.getTime());
    const usedGuesses = new Set<string>();
    const usedFaults = new Set<string>();
    const matches: GameMatch[] = [];
    for (const p of pairs) {
        if (usedGuesses.has(p.g.id) || usedFaults.has(p.f.key)) continue;
        usedGuesses.add(p.g.id);
        usedFaults.add(p.f.key);
        matches.push({ fault: p.f, guess: p.g, points: p.points, sameKind: p.points === SAME_KIND_POINTS });
    }
    matches.sort((a, b) => a.fault.start.getTime() - b.fault.start.getTime());
    const left = faults.filter((f) => !usedFaults.has(f.key));
    const gradable = faults.filter((f) => !f.notInEvidence).length;
    return {
        matches,
        misses: left.filter((f) => !f.notInEvidence),
        notInEvidence: left.filter((f) => f.notInEvidence),
        falseAlarms: guesses.filter((g) => !usedGuesses.has(g.id)),
        hints,
        points: matches.reduce((a, m) => a + m.points, 0) - hints * HINT_COST,
        maxPoints: gradable * SAME_KIND_POINTS,
    };
}

/**
 * A guess's time: "HH:MM" UTC on the session's day, or on the next day when that puts it in the session (one that ran
 * past midnight UTC); null when the text isn't a time.
 */
export function guessTime(text: string, sessionStart: Date, sessionEnd: Date): Date | null {
    const m = /^(\d{1,2}):(\d{2})$/.exec(text.trim());
    if (!m || Number(m[1]) > 23 || Number(m[2]) > 59) return null;
    const day = Date.UTC(sessionStart.getUTCFullYear(), sessionStart.getUTCMonth(), sessionStart.getUTCDate());
    const at = day + (Number(m[1]) * 60 + Number(m[2])) * MIN;
    const next = at + 24 * 60 * MIN;
    return new Date(at < sessionStart.getTime() - 60 * MIN && next <= sessionEnd.getTime() + 60 * MIN ? next : at);
}

// ---------- Scores, in this browser only ----------

export interface TeamScore {
    team: string;
    points: number;
    maxPoints: number;
    hints: number;
    /** When it was revealed, ISO. */
    at: string;
}

const SCORES_KEY = "dbhub-insights.game.v1";

/** This browser's local storage, or none where a locked-down frame refuses it. */
function browserStorage(): Storage | undefined {
    try {
        return globalThis.localStorage;
    } catch {
        return undefined;
    }
}
type ScoreStore = Record<string, TeamScore[]>;

function readAll(storage: Pick<Storage, "getItem"> | undefined): ScoreStore {
    try {
        const raw = storage?.getItem(SCORES_KEY);
        const parsed: unknown = raw ? JSON.parse(raw) : {};
        return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? (parsed as ScoreStore) : {};
    } catch {
        return {};
    }
}

const isScore = (s: unknown): s is TeamScore =>
    !!s && typeof s === "object" && typeof (s as TeamScore).team === "string" && typeof (s as TeamScore).points === "number" && typeof (s as TeamScore).maxPoints === "number" && typeof (s as TeamScore).hints === "number" && typeof (s as TeamScore).at === "string";

/** A session's leaderboard in this browser, best first. */
export function loadScores(session: string, storage: Pick<Storage, "getItem"> | undefined = browserStorage()): TeamScore[] {
    const list = readAll(storage)[session];
    return (Array.isArray(list) ? list.filter(isScore) : []).sort((a, b) => b.points - a.points || a.at.localeCompare(b.at));
}

/** Keeps a team's latest result for a session in this browser; nothing is sent anywhere. */
export function saveScore(session: string, score: TeamScore, storage: Pick<Storage, "getItem" | "setItem"> | undefined = browserStorage()): TeamScore[] {
    const all = readAll(storage);
    const list = (Array.isArray(all[session]) ? all[session].filter(isScore) : []).filter((s) => s.team !== score.team);
    all[session] = [...list, score].slice(-50);
    try {
        storage?.setItem(SCORES_KEY, JSON.stringify(all));
    } catch {
        // Storage can be unavailable in a locked-down frame: the score shows, but isn't kept.
    }
    return loadScores(session, storage);
}

/** Clears a session's leaderboard in this browser. */
export function clearScores(session: string, storage: Pick<Storage, "getItem" | "setItem"> | undefined = browserStorage()): void {
    const all = readAll(storage);
    delete all[session];
    try {
        storage?.setItem(SCORES_KEY, JSON.stringify(all));
    } catch {
        // As above.
    }
}
