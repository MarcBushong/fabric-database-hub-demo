// The executive view's parts (W2-c), for its page and the kiosk's scene: each service's strip over the session's minutes,
// the incidents in business words, the band graded against the answer key, T2's readiness, and the demo's cost. Color
// is never the only signal: each state has its glyph and its word.

import type { ReactNode } from "react";
import { Badge } from "@fluentui/react-components";

import { TargetChip } from "@/components/TargetChip";
import { newestVerdict, readMark, type ReadinessRead } from "@/data/readiness-history";
import type { CostLensState } from "@/data/use-costs";
import type { ReadinessHistory } from "@/data/use-readiness";
import { investigationNote, shareText, STATE_GLYPH, STATE_WORD, type GradedBand, type IncidentLine, type Investigation, type ServiceHealth } from "@/lib/executive";
import { ACTUAL_COST, costSourceText, FABRIC_EXCLUDED, moneyText, outcomeText, type SessionCost } from "@/lib/finops";
import { clause, formatDateTimeUtc, formatTimeUtc } from "@/lib/format";
import { migrationSentence } from "@/lib/live-findings";
import type { DeployedMigration } from "@/lib/runtime-config";
import { minutesText } from "@/lib/scoreboard";

/** Each service's minutes as a strip: healthy, incident, or no data, from the evidence alone. */
export function ServiceStrips({ services, from, to, sessionEnd }: { services: readonly ServiceHealth[]; from: Date; to: Date; sessionEnd: Date }) {
    const span = Math.max(1, to.getTime() - from.getTime());
    const endAt = Math.min(100, Math.max(0, ((sessionEnd.getTime() - from.getTime()) / span) * 100));
    return (
        <div className="ex-strips">
            <ul aria-label="Each service's minutes, from the evidence alone">
                {services.map((s) => (
                    <li key={s.target} className="ex-strip-row">
                        <span className="ex-strip-name">
                            <TargetChip target={s.target} />
                            <strong>{s.service}</strong>
                        </span>
                        <span className="ex-strip" role="img" aria-label={`${s.service}: ${shareText(s)}. ${s.segments.map((g) => `${STATE_WORD[g.state]} ${formatTimeUtc(g.from)} to ${formatTimeUtc(g.to)} UTC`).join("; ")}.`}>
                            {s.segments.map((g, i) => (
                                <span key={i} className={`ex-seg ex-seg-${g.state}`} style={{ flexGrow: g.minutes }} title={`${STATE_GLYPH[g.state]} ${STATE_WORD[g.state]}, ${formatTimeUtc(g.from)}–${formatTimeUtc(g.to)} UTC`} />
                            ))}
                            {endAt < 100 ? <span className="ex-strip-end" style={{ left: `${endAt}%` }} aria-hidden="true" /> : null}
                        </span>
                        <span className="ex-strip-share">{shareText(s)}</span>
                    </li>
                ))}
            </ul>
            <p className="ex-axis ex-strip-row" aria-hidden="true">
                <span />
                <span className="ex-axis-track">
                    <span>{`${formatTimeUtc(from)} UTC`}</span>
                    {endAt < 100 ? (
                        <span className="ex-axis-end" style={{ left: `${endAt}%` }}>
                            {`session ends ${formatTimeUtc(sessionEnd)}`}
                        </span>
                    ) : null}
                    <span>{`${formatTimeUtc(to)} UTC`}</span>
                </span>
                <span />
            </p>
            <p className="ex-legend">
                {(["healthy", "incident", "nodata"] as const).map((state) => (
                    <span key={state}>
                        <i className={`ex-seg ex-seg-${state}`} aria-hidden="true" />
                        {`${STATE_GLYPH[state]} ${STATE_WORD[state]}`}
                    </span>
                ))}
            </p>
        </div>
    );
}

/** The three longest incidents in business words, then every one with its time to clear. */
export function IncidentSummary({ investigation, lines, longest, actions }: { investigation: Investigation; lines: readonly IncidentLine[]; longest: readonly IncidentLine[]; actions?: ReactNode }) {
    const note = investigationNote(investigation);
    return (
        <div className="ex-incidents">
            {note ? <p className="ex-note">{note}</p> : null}
            {longest.length > 0 ? (
                <ol className="ex-longest" aria-label="The longest incidents">
                    {longest.map((l) => (
                        <li key={l.incident.key}>
                            <strong>{l.headline}</strong>
                            <span>{`${l.evidence}; from ${formatTimeUtc(l.incident.start)} UTC, seen in ${l.incident.source}`}</span>
                        </li>
                    ))}
                </ol>
            ) : null}
            {lines.length > longest.length ? (
                <details className="ex-all">
                    <summary>{`All ${lines.length} incidents`}</summary>
                    <ul>
                        {lines.map((l) => (
                            <li key={l.incident.key}>{`${formatTimeUtc(l.incident.start)} UTC · ${l.headline} (${l.evidence})`}</li>
                        ))}
                    </ul>
                </details>
            ) : null}
            {investigation.state === "done" && investigation.notCaptured.length > 0 ? (
                <p className="ex-note">{`Not captured in these minutes: ${investigation.notCaptured.slice(0, 3).map(clause).join("; ")}${investigation.notCaptured.length > 3 ? `; and ${investigation.notCaptured.length - 3} more, on the Root cause page` : ""}.`}</p>
            ) : null}
            {actions ? <div className="ex-actions">{actions}</div> : null}
        </div>
    );
}

/**
 * The block graded against the answer key, labeled as such: the scoreboard's own scores of the session's faults, its
 * misses, and the faults the evidence can't show, which aren't misses.
 */
export function GradedBandView({ band, loading, scoreError, faults, actions }: { band: GradedBand; loading: boolean; scoreError: Error | null; faults: number; actions?: ReactNode }) {
    const { summary } = band;
    let body: ReactNode;
    if (scoreError) body = <p>{`The telemetry didn't load, so none of the session's ${faults} faults is graded yet: ${scoreError.message}`}</p>;
    else if (faults === 0) body = <p>No fault was recorded for this session, so nothing is graded.</p>;
    else if (summary.faults === 0) body = <p>{loading ? "Grading the session's faults…" : "The session's faults aren't graded yet."}</p>;
    else
        body = (
            <>
                <p className="ex-band-lead">
                    <strong>{`Caught ${summary.visible} of ${band.gradable}`}</strong>
                    {` faults the evidence can show, by when each signal showed in the telemetry: median ${minutesText(summary.ttdMedian)} to show, ${minutesText(summary.ttrMedian)} to recover.`}
                </p>
                {band.misses.length > 0 ? (
                    <>
                        <h4>{`Missed: ${band.misses.length}`}</h4>
                        <ul>
                            {band.misses.map((m) => (
                                <li key={m.key}>{m.text}</li>
                            ))}
                        </ul>
                    </>
                ) : (
                    <p>No miss: every fault the evidence can show, showed.</p>
                )}
                {band.notInEvidence.length > 0 ? (
                    <>
                        <h4>{`Not in the evidence: ${band.notInEvidence.length}, never counted as misses`}</h4>
                        <ul>
                            {band.notInEvidence.map((m) => (
                                <li key={m.key}>{m.text}</li>
                            ))}
                        </ul>
                    </>
                ) : null}
            </>
        );
    return (
        <section className="ex-band" aria-labelledby="ex-band-title">
            <header>
                <Badge appearance="outline" color="informative" className="ex-band-badge">
                    Grading
                </Badge>
                <h3 id="ex-band-title">Graded against the answer key</h3>
            </header>
            <p className="ex-band-sub">What the demo injected, from Scenario Runs, compared with what showed: the scoreboard's own grading. Nothing above this block reads it.</p>
            {body}
            {actions ? <div className="ex-actions">{actions}</div> : null}
        </section>
    );
}

/** T2's readiness: the newest verdict, from the history or saved at deploy, and one mark per read in the period. */
export function ReadinessSummary({ readiness, saved, compact = false }: { readiness: ReadinessHistory; saved: DeployedMigration | undefined; compact?: boolean }) {
    const verdict = newestVerdict(readiness.latest, saved);
    const trend = [...readiness.inPeriod].reverse().slice(-12);
    if (readiness.loading && !verdict && readiness.reads.length === 0) return <p className="ex-note">Reading T2's migration readiness…</p>;
    return (
        <div className="ex-readiness">
            {verdict ? (
                <>
                    <p className="ex-readiness-head">
                        <strong>{verdict.migration.hasResults ? migrationSentence(verdict.migration) : `Azure hasn't assessed ${verdict.migration.resource} yet.`}</strong>
                        {verdict.origin === "deploy" ? (
                            <Badge appearance="tint" color="informative" className="ex-saved">
                                Saved at deploy
                            </Badge>
                        ) : null}
                    </p>
                    <p className="ex-note">
                        {`${verdict.migration.resource}, T2's SQL Server instance enabled by Azure Arc: read ${formatDateTimeUtc(verdict.at)} by ${verdict.by}${verdict.migration.uploadedAt ? `; Azure Arc uploaded this assessment ${formatDateTimeUtc(verdict.migration.uploadedAt)}` : ""}.`}
                    </p>
                </>
            ) : (
                <p className="ex-note">No read of T2's migration readiness yet: each session's stop and each deploy reads it, and Azure Arc assesses T2 every Sunday at 23:00 on its clock.</p>
            )}
            {!compact && trend.length > 0 ? (
                <ol className="ex-trend" aria-label="T2's readiness at each read in the period, oldest first">
                    {trend.map((r: ReadinessRead) => {
                        const mark = readMark(r);
                        return (
                            <li key={r.readId} className={mark.known === 0 ? "ex-mark-none" : mark.ready === mark.known ? "ex-mark-all" : "ex-mark-some"} title={`${formatDateTimeUtc(r.readAt)}, ${mark.text}`}>
                                <span aria-hidden="true">{mark.known === 0 ? "○" : mark.ready === mark.known ? "✓" : "▲"}</span>
                                {`${formatDateTimeUtc(r.readAt)}: ${mark.text}`}
                            </li>
                        );
                    })}
                </ol>
            ) : null}
            {readiness.missing ? <p className="ex-note">This history's model doesn't have T2's readiness reads yet: ./scripts/deploy.ps1 updates it.</p> : null}
            {readiness.error ? <p className="ex-note">{`T2's readiness reads didn't load: ${readiness.error.message}`}</p> : null}
        </div>
    );
}

/** The demo's actual cost for the session's day and the period, as Cost Management reports it, or why there's none. */
export function CostSummary({ costs, session, actions }: { costs: CostLensState; session: SessionCost | null; actions?: ReactNode }) {
    const { lens } = costs;
    let body: ReactNode;
    if (costs.missing) body = <p className="ex-note">This history's model doesn't have the cost tables yet: ./scripts/deploy.ps1 updates it.</p>;
    else if (costs.error && !lens) body = <p className="ex-note">{costs.error.message}</p>;
    else if (!lens) body = <p className="ex-note">Reading the demo's costs…</p>;
    else if (lens.state === "noread") body = <p className="ex-note">No read of the demo's costs yet: each deploy reads them, and so does a session's stop once an Owner runs ./scripts/grant-safety-stop.ps1.</p>;
    else if (lens.state === "refused" || lens.state === "unsupported" || lens.state === "failed") body = <p className="ex-note">{lens.newestAttempt ? outcomeText(lens.newestAttempt.outcome) : outcomeText(lens.state === "unsupported" ? "Unsupported" : lens.state === "failed" ? "Failed" : "NotGranted")}</p>;
    else
        body = (
            <>
                <div className="ex-costs">
                    <div>
                        <span className="ex-cost-label">The session's day</span>
                        <span className="ex-cost-value">{session ? (session.status === "notread" ? "Not read yet" : moneyText(session.total)) : "–"}</span>
                        <span className="ex-cost-sub">
                            {session
                                ? session.status === "notread"
                                    ? "no read has covered it yet: Cost Management has a day's costs 8 to 72 hours later"
                                    : [
                                          session.status === "partly" ? "partly read" : "",
                                          session.stillChanging ? "still changing" : "",
                                          session.sharedWith > 0 ? `shared with ${session.sharedWith} other session${session.sharedWith === 1 ? "" : "s"} that day` : "the day's whole cost",
                                      ]
                                          .filter(Boolean)
                                          .join(" · ")
                                : "no session in view"}
                        </span>
                    </div>
                    <div>
                        <span className="ex-cost-label">The period</span>
                        <span className="ex-cost-value">{lens.days.some((d) => d.status !== "notread") ? moneyText(lens.total) : "Not read"}</span>
                        <span className="ex-cost-sub">{`${lens.days.filter((d) => d.status !== "notread").length} of ${lens.days.length} days read`}</span>
                    </div>
                </div>
                {lens.state === "nocost" ? <p className="ex-note">Read, with no cost reported for these days yet.</p> : null}
            </>
        );
    return (
        <div className="ex-cost">
            <p className="ex-cost-head">
                <strong>{ACTUAL_COST}</strong>
                {lens?.asOf ? `, as of ${formatDateTimeUtc(lens.asOf.readAt)} (${costSourceText(lens.asOf.source)}).` : "."}
                {` ${FABRIC_EXCLUDED}`}
            </p>
            {body}
            {actions ? <div className="ex-actions">{actions}</div> : null}
        </div>
    );
}
