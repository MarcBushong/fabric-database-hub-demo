// "Find the fault" (W2-d, ADR 0030's amendment on Wave 2's views): a workshop game. A team picks a saved session, reads
// its evidence blind (the telemetry, Azure Monitor's metrics, and, at a point each, the blind investigation's incidents),
// guesses its faults by target, kind, and time, and only then reveals the answer key. Until the reveal, the page reads
// each session's own row of Scenario Runs and the measured evidence only; the reveal alone reads the session's beats, its
// incident windows, and the Database Agent finding. Scores stay in this browser.

import { useEffect, useMemo, useRef, useState } from "react";
import { Badge, Button, Field, Input, Select } from "@fluentui/react-components";
import { Add16Regular, Delete16Regular, Lightbulb16Regular, Trophy20Regular } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { EmptyState } from "@/components/EmptyState";
import { gameSessionsQuery } from "@/data/game-history";
import { latestCosmosCapture, latestPostgresCapture, POSTGRES_METRICS, toAgentBeats, toBins, toIncidents, toSessions, type Bin, type CosmosCapture, type PostgresCapture } from "@/data/model";
import { agentLoopQuery, cosmosSeriesQuery, incidentSeriesQuery, incidentsQuery, postgresSeriesQuery, sessionsQuery } from "@/data/queries";
import type { Row } from "@/data/query-client";
import { useQuery } from "@/data/use-query";
import { SQL_TARGETS } from "@/lib/dax";
import { formatDayUtc, formatTimeUtc } from "@/lib/format";
import { clearScores, gradeGuesses, guessTime, HINT_COST, kindsFor, kindTitle, loadScores, saveScore, TOLERANCE_MINUTES, type GameFault, type GameResult, type Guess, type TeamScore } from "@/lib/game";
import { causeWindow } from "@/lib/postmortem";
import { scenarioOf, scorePlan, toPlans, type Plan } from "@/lib/scoreboard";
import { FILTER_TARGETS, type FilterTarget } from "@/lib/view-state";
import { useBlindIncidents } from "@/mission/use-executive";
import { useQueryList } from "@/mission/use-mission";
import { PageHeader } from "@/shell/PageHeader";
import { ChartView } from "@/visuals/ChartView";

import "@/styles/wave2.css";

const MIN = 60_000;
const NO_ROWS: readonly Row[] = [];
const TARGET_LABEL: Record<FilterTarget, string> = { T1: "T1 · Billing", T2: "T2 · Front desk", T3: "T3 · Scheduling", T4: "T4 · Reporting, and its read replica", T5: "T5 · Patient events" };

/** The evidence the players read: each signal per target over the session's minutes, from the telemetry and Azure Monitor. */
function evidenceCharts(bins: readonly Bin[], postgres: PostgresCapture | null, cosmos: CosmosCapture | null, from: number, to: number) {
    const inRange = (t: number) => t >= from && t <= to;
    const sql = (read: (b: Bin) => number | null) => bins.filter((b) => inRange(b.at.getTime())).flatMap((b) => (read(b) === null ? [] : [{ at: b.at.toISOString(), target: b.target, value: read(b) as number }]));
    const pg = (metric: string, target: "T4" | "T4-replica") =>
        (postgres?.points ?? []).filter((p) => p.metric === metric && p.target === target && inRange(p.at.getTime())).map((p) => ({ at: p.at.toISOString(), target: p.target, value: p.value }));
    const cosmosSeries = (metric: string) => (cosmos?.points ?? []).filter((p) => p.metric === metric && inRange(p.at.getTime())).map((p) => ({ at: p.at.toISOString(), target: "T5", value: p.value }));
    return [
        { id: "cpu", title: "CPU (%)", unit: "%", rows: [...sql((b) => b.cpu), ...pg(POSTGRES_METRICS.cpu, "T4")] },
        { id: "blocked", title: "Blocked processes, peak", unit: "count", rows: sql((b) => b.blocked) },
        { id: "waits", title: "Wait time (s)", unit: "s", rows: sql((b) => b.waitS) },
        { id: "io", title: "Buffer IO waits (s)", unit: "s", rows: sql((b) => b.bufferIoS) },
        { id: "lograte", title: "Log Rate Governor waits (s)", unit: "s", rows: sql((b) => b.logRateS) },
        { id: "connections", title: "T4's active connections", unit: "count", rows: pg(POSTGRES_METRICS.connections, "T4") },
        { id: "lag", title: "T4's read replica lag (s)", unit: "s", rows: pg(POSTGRES_METRICS.lag, "T4-replica") },
        { id: "ru", title: "T5's normalized RU (%)", unit: "%", rows: cosmosSeries("NormalizedRUConsumption") },
        { id: "throttled", title: "T5's throttled requests (429s)", unit: "count", rows: cosmosSeries("ThrottledRequests") },
    ];
}

export default function GamePage() {
    const { filters, view, setView } = useApp();
    const sessionsSpec = useMemo(() => gameSessionsQuery(filters), [filters]);
    const sessionsState = useQuery(sessionsSpec);
    const sessionRows = (sessionsState.data ?? sessionsState.stale)?.rows ?? NO_ROWS;
    const sessions = useMemo(() => toPlans(toSessions(sessionRows)).filter((p) => p.kind === "session"), [sessionRows]);
    const plan = sessions.find((p) => p.key === view.session) ?? sessions[0] ?? null;

    if (!plan) {
        return (
            <div className="page game-page">
                <PageHeader title="Find the fault" description="A workshop game: read a saved session's evidence, guess its faults, then reveal the answer key." />
                {sessionsState.loading ? (
                    <p className="span-12 muted">Reading the saved sessions…</p>
                ) : (
                    <EmptyState title={sessionsState.error ? "The sessions couldn't load" : "No saved session in this period"}>
                        <p>{sessionsState.error ? sessionsState.error.message : "Run all in NB_DatabaseHub_Control runs one; it's saved when it ends. Or pick All history above."}</p>
                    </EmptyState>
                )}
            </div>
        );
    }
    return <GameBoard key={plan.key} plan={plan} sessions={sessions} onPick={(key) => setView({ session: key, replay: null })} />;
}

function GameBoard({ plan, sessions, onPick }: { plan: Plan; sessions: readonly Plan[]; onPick: (key: string) => void }) {
    const { filters } = useApp();
    const from = plan.start.getTime() - 15 * MIN;
    const to = plan.end.getTime() + 15 * MIN;
    // The evidence: T1 to T3's bins over the session's minutes, and T4's and T5's measured captures.
    const binSpecs = useMemo(() => SQL_TARGETS.map((target) => incidentSeriesQuery({ target, start: new Date(from), end: new Date(to) })), [from, to]);
    const binList = useQueryList(binSpecs);
    const pgSpec = useMemo(() => postgresSeriesQuery({ measured: true }), []);
    const cosmosSpec = useMemo(() => cosmosSeriesQuery({ measured: true }), []);
    const pgState = useQuery(pgSpec);
    const cosmosState = useQuery(cosmosSpec);
    const bins = useMemo(() => SQL_TARGETS.flatMap((target, i) => toBins(binList.results[i]?.rows ?? NO_ROWS, target)), [binList.results]);
    const postgres = useMemo(() => latestPostgresCapture((pgState.data ?? pgState.stale)?.rows ?? NO_ROWS), [pgState.data, pgState.stale]);
    const cosmos = useMemo(() => latestCosmosCapture((cosmosState.data ?? cosmosState.stale)?.rows ?? NO_ROWS), [cosmosState.data, cosmosState.stale]);
    const charts = useMemo(() => evidenceCharts(bins, postgres, cosmos, from, to), [bins, postgres, cosmos, from, to]);
    const loading = binList.loading || pgState.loading || cosmosState.loading;
    const noEvidence = !loading && charts.every((c) => c.rows.length === 0);
    // The hints: the blind investigation's incidents, a point each.
    const window = useMemo(() => causeWindow(plan), [plan]);
    const { investigation } = useBlindIncidents(window);
    const hintList = investigation.state === "done" ? investigation.incidents : [];
    const [hints, setHints] = useState(0);
    const [team, setTeam] = useState("");
    const [guesses, setGuesses] = useState<Guess[]>([]);
    const [target, setTarget] = useState<FilterTarget>("T1");
    const [kind, setKind] = useState(kindsFor("T1")[0].id);
    const [time, setTime] = useState("");
    const [revealed, setRevealed] = useState(false);
    const nextId = useRef(1);
    const at = guessTime(time, plan.start, plan.end);
    const addGuess = () => {
        if (!at) return;
        setGuesses((list) => [...list, { id: `g${nextId.current++}`, target, kind, at }]);
        setTime("");
    };
    const restart = () => {
        setGuesses([]);
        setHints(0);
        setRevealed(false);
    };

    return (
        <div className="page game-page">
            <PageHeader
                title="Find the fault"
                description="A workshop game: read a saved session's evidence, guess its faults, then reveal the answer key. Scores stay in this browser."
                actions={
                    <span className="mc-picker">
                        <label htmlFor="game-session">Session</label>
                        <Select id="game-session" size="small" value={plan.key} onChange={(_, d) => onPick(d.value)}>
                            {sessions.map((p, i) => (
                                <option key={p.key} value={p.key}>{`${p.label} · ${formatDayUtc(p.start)} ${formatTimeUtc(p.start)}–${formatTimeUtc(p.end)} UTC${i === 0 ? " (latest)" : ""}`}</option>
                            ))}
                        </Select>
                    </span>
                }
            />

            <section className="span-12 panel game-how" aria-label="How to play">
                <h3>How to play</h3>
                <ol>
                    <li>Read the session's evidence below: its telemetry and Azure Monitor's metrics, with no plan and no fault marked.</li>
                    <li>{`Guess each fault by its target, its kind, and a time in its minutes: ${TOLERANCE_MINUTES} minutes either side still counts. A hint shows one incident the blind investigation found, for ${HINT_COST} point.`}</li>
                    <li>Reveal: 3 points for the right kind, 1 for another kind at the right place and time; each fault counts once.</li>
                </ol>
            </section>

            {noEvidence ? (
                <EmptyState title="No telemetry for this session in the history">
                    <p>There's nothing to read for its minutes, so the game can't be played on it: pick another session.</p>
                </EmptyState>
            ) : (
                <div className="span-12 game-evidence" aria-label="The evidence" aria-busy={loading}>
                    {charts.map((c) => (
                        <div key={c.id} className="panel game-chart">
                            {c.rows.length > 0 ? (
                                <ChartView height={150} spec={{ kind: "line", title: c.title, rows: c.rows, x: "at", y: "value", series: "target", unit: c.unit }} />
                            ) : (
                                <p className="muted">{`${c.title}: ${loading ? "reading…" : "no sample in these minutes"}`}</p>
                            )}
                        </div>
                    ))}
                </div>
            )}

            <section className="span-6 panel game-hints" aria-label="Hints">
                <h3>{`Hints: ${hints} used`}</h3>
                {investigation.state === "done" ? (
                    <>
                        <ul>
                            {hintList.slice(0, hints).map((e) => (
                                <li key={e.key}>{`${e.target}: ${e.signal}, from ${formatTimeUtc(e.start)}${e.end ? ` to ${formatTimeUtc(e.end)}` : ""} UTC, peak ${e.peak}`}</li>
                            ))}
                        </ul>
                        <Button size="small" icon={<Lightbulb16Regular />} disabled={revealed || hints >= hintList.length} onClick={() => setHints((n) => n + 1)}>
                            {hints >= hintList.length ? "No more hints" : `Show a hint (−${HINT_COST} point)`}
                        </Button>
                    </>
                ) : (
                    <p className="muted">{investigation.state === "loading" ? "Preparing the hints…" : `No hints: ${investigation.reason}`}</p>
                )}
            </section>

            <section className="span-6 panel game-guesses" aria-label="Your guesses">
                <h3>Your guesses</h3>
                <Field label="Team">
                    <Input value={team} disabled={revealed} onChange={(_, d) => setTeam(d.value.slice(0, 40))} placeholder="Your team's name" />
                </Field>
                <div className="game-form">
                    <Field label="Target">
                        <Select
                            value={target}
                            disabled={revealed}
                            onChange={(_, d) => {
                                const next = d.value as FilterTarget;
                                setTarget(next);
                                setKind(kindsFor(next)[0]?.id ?? "");
                            }}
                        >
                            {FILTER_TARGETS.map((t) => (
                                <option key={t} value={t}>
                                    {TARGET_LABEL[t]}
                                </option>
                            ))}
                        </Select>
                    </Field>
                    <Field label="Kind">
                        <Select value={kind} disabled={revealed} onChange={(_, d) => setKind(d.value)}>
                            {kindsFor(target).map((k) => (
                                <option key={k.id} value={k.id}>
                                    {k.title}
                                </option>
                            ))}
                        </Select>
                    </Field>
                    <Field label="Time (UTC)" validationMessage={time && !at ? "A time such as 14:05" : undefined}>
                        <Input type="time" value={time} disabled={revealed} onChange={(_, d) => setTime(d.value)} />
                    </Field>
                    <Button icon={<Add16Regular />} disabled={revealed || !at} onClick={addGuess}>
                        Add guess
                    </Button>
                </div>
                {guesses.length > 0 ? (
                    <ul className="game-guess-list">
                        {guesses.map((g) => (
                            <li key={g.id}>
                                {`${formatTimeUtc(g.at)} UTC · ${g.target} · ${kindTitle(g.kind)}`}
                                {!revealed ? <Button size="small" appearance="subtle" icon={<Delete16Regular />} aria-label={`Remove the guess at ${formatTimeUtc(g.at)} on ${g.target}`} onClick={() => setGuesses((list) => list.filter((x) => x.id !== g.id))} /> : null}
                            </li>
                        ))}
                    </ul>
                ) : (
                    <p className="muted">No guess yet.</p>
                )}
                {!revealed ? (
                    <Button appearance="primary" icon={<Trophy20Regular />} disabled={noEvidence} onClick={() => setRevealed(true)}>
                        Reveal: graded against the answer key
                    </Button>
                ) : (
                    <Button onClick={restart}>Play again</Button>
                )}
            </section>

            {revealed ? <GameReveal plan={plan} team={team.trim() || "Team"} guesses={guesses} hints={hints} evidence={{ bins, postgres, cosmos }} window={filters.window} /> : null}
        </div>
    );
}

/** The reveal: the only part that reads the session's beats, its incident windows, and the Database Agent finding. */
function GameReveal({ plan, team, guesses, hints, evidence, window }: { plan: Plan; team: string; guesses: readonly Guess[]; hints: number; evidence: { bins: readonly Bin[]; postgres: PostgresCapture | null; cosmos: CosmosCapture | null }; window: { from: Date; to: Date } | null }) {
    const all = useMemo(() => ({ targets: [...SQL_TARGETS], window }), [window]);
    const runsSpec = useMemo(() => sessionsQuery(all), [all]);
    const incidentsSpec = useMemo(() => incidentsQuery(all), [all]);
    const beatsSpec = useMemo(() => agentLoopQuery(all), [all]);
    const runsState = useQuery(runsSpec);
    const incidentsState = useQuery(incidentsSpec);
    const beatsState = useQuery(beatsSpec);
    const runRows = (runsState.data ?? runsState.stale)?.rows;
    const ready = runRows !== undefined && !incidentsState.loading && !beatsState.loading;
    const result = useMemo((): { faults: GameFault[]; result: GameResult } | null => {
        if (!ready || !runRows) return null;
        const runs = toSessions(runRows);
        const full = toPlans(runs).find((p) => p.key === plan.key);
        if (!full) return { faults: [], result: gradeGuesses(guesses, [], hints) };
        const scores = scorePlan(full, {
            bins: evidence.bins,
            beats: toAgentBeats((beatsState.data ?? beatsState.stale)?.rows ?? NO_ROWS),
            runs,
            incidents: toIncidents((incidentsState.data ?? incidentsState.stale)?.rows ?? NO_ROWS),
            postgres: evidence.postgres,
            cosmos: evidence.cosmos,
        });
        const faults: GameFault[] = full.faults
            .filter((f): f is typeof f & { target: FilterTarget } => (FILTER_TARGETS as readonly string[]).includes(f.target))
            .map((f) => {
                const score = scores.find((s) => s.key === f.requestId);
                const notInEvidence = score?.status === "Not supported";
                return { key: f.requestId, target: f.target, kind: scenarioOf(f), start: f.windowStart as Date, end: f.windowEnd as Date, notInEvidence, ...(notInEvidence && score ? { note: score.note } : {}) };
            });
        return { faults, result: gradeGuesses(guesses, faults, hints) };
    }, [ready, runRows, plan.key, guesses, hints, evidence, beatsState.data, beatsState.stale, incidentsState.data, incidentsState.stale]);
    const [board, setBoard] = useState<TeamScore[]>(() => loadScores(plan.key));
    const saved = useRef(false);
    useEffect(() => {
        if (!result || saved.current) return;
        saved.current = true;
        setBoard(saveScore(plan.key, { team, points: result.result.points, maxPoints: result.result.maxPoints, hints, at: new Date().toISOString() }));
    }, [result, plan.key, team, hints]);
    const failed = runsState.error ?? incidentsState.error ?? beatsState.error;
    const r = result?.result;

    return (
        <section className="span-12 ex-band game-reveal" aria-labelledby="game-reveal-title">
            <header>
                <Badge appearance="outline" color="informative" className="ex-band-badge">
                    Grading
                </Badge>
                <h3 id="game-reveal-title">Reveal: graded against the answer key</h3>
            </header>
            {failed && !result ? <p>{`The answer key didn't load: ${failed.message}`}</p> : null}
            {!result && !failed ? <p>Reading the session's answer key…</p> : null}
            {result && r ? (
                <>
                    <p className="ex-band-lead">
                        <strong>{`${team}: ${r.points < 0 ? "−" : ""}${Math.abs(r.points)} point${Math.abs(r.points) === 1 ? "" : "s"}`}</strong>
                        {` of ${r.maxPoints}: ${r.matches.length} fault${r.matches.length === 1 ? "" : "s"} found, ${r.misses.length} missed, ${r.falseAlarms.length} false alarm${r.falseAlarms.length === 1 ? "" : "s"}, and ${r.hints} hint${r.hints === 1 ? "" : "s"} used (−${r.hints * HINT_COST}).`}
                    </p>
                    {result.faults.length === 0 ? <p>No fault was recorded for this session.</p> : null}
                    {r.matches.length > 0 ? (
                        <>
                            <h4>Found</h4>
                            <ul>
                                {r.matches.map((m) => (
                                    <li key={m.fault.key}>{`${kindTitle(m.fault.kind)} on ${m.fault.target}, ${formatTimeUtc(m.fault.start)}–${formatTimeUtc(m.fault.end)} UTC: your ${kindTitle(m.guess.kind)} at ${formatTimeUtc(m.guess.at)}, ${m.points} point${m.points === 1 ? "" : "s"}${m.sameKind ? "" : " (another kind)"}`}</li>
                                ))}
                            </ul>
                        </>
                    ) : null}
                    {r.misses.length > 0 ? (
                        <>
                            <h4>{`Missed: ${r.misses.length}`}</h4>
                            <ul>
                                {r.misses.map((f) => (
                                    <li key={f.key}>{`${kindTitle(f.kind)} on ${f.target}, ${formatTimeUtc(f.start)}–${formatTimeUtc(f.end)} UTC`}</li>
                                ))}
                            </ul>
                        </>
                    ) : null}
                    {r.notInEvidence.length > 0 ? (
                        <>
                            <h4>{`Not in the evidence: ${r.notInEvidence.length}, never counted as misses`}</h4>
                            <ul>
                                {r.notInEvidence.map((f) => (
                                    <li key={f.key}>{`${kindTitle(f.kind)} on ${f.target}, ${formatTimeUtc(f.start)}–${formatTimeUtc(f.end)} UTC${f.note ? `: ${f.note}` : ""}`}</li>
                                ))}
                            </ul>
                        </>
                    ) : null}
                    {r.falseAlarms.length > 0 ? (
                        <>
                            <h4>{`False alarms: ${r.falseAlarms.length}`}</h4>
                            <ul>
                                {r.falseAlarms.map((g) => (
                                    <li key={g.id}>{`${kindTitle(g.kind)} on ${g.target} at ${formatTimeUtc(g.at)} UTC`}</li>
                                ))}
                            </ul>
                        </>
                    ) : null}
                </>
            ) : null}
            <h4>Leaderboard for this session, in this browser</h4>
            {board.length > 0 ? (
                <ol className="game-board">
                    {board.map((s) => (
                        <li key={s.team}>{`${s.team}: ${s.points} of ${s.maxPoints}${s.hints ? `, ${s.hints} hint${s.hints === 1 ? "" : "s"}` : ""}`}</li>
                    ))}
                </ol>
            ) : (
                <p>No score yet.</p>
            )}
            <div className="ex-actions">
                <Button
                    size="small"
                    onClick={() => {
                        clearScores(plan.key);
                        setBoard([]);
                    }}
                >
                    Clear scores
                </Button>
            </div>
        </section>
    );
}
