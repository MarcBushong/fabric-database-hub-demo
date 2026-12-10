// The Incident log (ADR 0032, W2-b): what the demo's operators wrote about each incident, beside the evidence: its status,
// owner, targets, times, notes, and links, and every change with who made it and when. Operators write and everyone who
// can open the app reads; the app's incident log functions check both, and keep each change as a new file in the demo's
// lakehouse. People's notes, never evidence: the page has no Ask Copilot or Ask why, so its rows never reach the chat
// unlabeled, and Ask reads the log only through read_incident_log.

import { useCallback, useEffect, useMemo, useState } from "react";
import { Badge, Button, Field, Input, MessageBar, MessageBarActions, MessageBarBody, MessageBarTitle, Select, Spinner, Tab, TabList, Textarea } from "@fluentui/react-components";
import { Add16Regular, ArrowClockwise16Regular, LockClosed16Regular, Notebook20Regular, Open12Regular, ShieldCheckmark16Regular, Warning20Regular } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { EmptyState } from "@/components/EmptyState";
import { NewEntryDialog } from "@/components/IncidentLogDialog";
import { TargetChip } from "@/components/TargetChip";
import { formatDateTimeUtc } from "@/lib/format";
import { incidentLogApi, LOG_VISIBLE, logStateOf, LogUnreachable, STATUS_LABEL, type EntryDetail, type EntryView, type IncidentStatus, type LogChangeRequest, type LogReadAnswer } from "@/lib/incident-log-client";
import { PageHeader } from "@/shell/PageHeader";
import { LIMITS, STATUSES } from "../../rayfin/functions/src/incident-log-core";

import "./incident-log.css";

const statusColor = (s: IncidentStatus) => (s === "resolved" ? "success" : s === "investigating" ? "informative" : "warning");
const when = (iso: string | null) => (iso ? formatDateTimeUtc(new Date(iso)) : "–");
const message = (err: unknown) => (err instanceof Error ? err.message : String(err));

type Filter = "all" | IncidentStatus;
type Read = { key: number; answer?: LogReadAnswer; error?: string; missing?: boolean };
type Detail = { key: string; value?: EntryDetail; error?: string };

/** A link people added, as a link only when it's https, with its host beside it. */
function LogLinkView({ label, url }: { label: string; url: string }) {
    let host = "";
    try {
        const u = new URL(url);
        host = u.protocol === "https:" ? u.host : "";
    } catch {
        host = "";
    }
    if (!host) return <span>{label}</span>;
    return (
        <>
            <a href={url} target="_blank" rel="noopener noreferrer">
                {label}
                <Open12Regular aria-hidden="true" />
            </a>{" "}
            <span className="muted">({host})</span>
        </>
    );
}

/** An operator's changes to one entry: its status and owner, a note, and a link. The function checks each one. */
function EntryControls({ entry, onKept }: { entry: EntryDetail; onKept: (what: string) => void }) {
    const [status, setStatus] = useState<IncidentStatus>(entry.status);
    const [owner, setOwner] = useState(entry.owner);
    const [note, setNote] = useState("");
    const [label, setLabel] = useState("");
    const [url, setUrl] = useState("");
    const [busy, setBusy] = useState(false);
    const [problem, setProblem] = useState<{ text: string; conflict: boolean } | null>(null);

    const send = async (change: Omit<LogChangeRequest, "entryId" | "baseSeq">, what: string, done: () => void) => {
        const api = incidentLogApi();
        if (!api) return;
        setBusy(true);
        setProblem(null);
        try {
            const answer = await api.write({ entryId: entry.id, baseSeq: entry.seq, ...change });
            if (answer.ok) {
                done();
                onKept(what);
            } else setProblem({ text: answer.reason || "The incident log didn't keep the change.", conflict: !!answer.conflict });
        } catch (err) {
            setProblem({ text: err instanceof LogUnreachable ? err.message : "The incident log didn't answer just now.", conflict: false });
        } finally {
            setBusy(false);
        }
    };
    const linkOk = label.trim().length > 0 && /^https:\/\/\S+$/i.test(url.trim());

    return (
        <section className="log-controls" aria-label="Change this entry">
            <div className="log-form-row">
                <Field label="Status">
                    <Select value={status} disabled={busy} onChange={(_, d) => setStatus(d.value as IncidentStatus)}>
                        {STATUSES.map((s) => (
                            <option key={s} value={s}>
                                {STATUS_LABEL[s]}
                            </option>
                        ))}
                    </Select>
                </Field>
                <Button disabled={busy || status === entry.status} onClick={() => void send({ set: { status } }, `status: ${STATUS_LABEL[status]}`, () => undefined)}>
                    Set status
                </Button>
                <Field label="Owner" hint="A person or a team.">
                    <Input value={owner} maxLength={LIMITS.owner} disabled={busy} onChange={(_, d) => setOwner(d.value)} />
                </Field>
                <Button disabled={busy || owner.trim() === entry.owner} onClick={() => void send({ set: { owner: owner.trim() } }, owner.trim() ? `owner: ${owner.trim()}` : "owner cleared", () => undefined)}>
                    Set owner
                </Button>
            </div>
            <Field label="Add a note" hint={LOG_VISIBLE}>
                <Textarea value={note} maxLength={LIMITS.note} resize="vertical" disabled={busy} onChange={(_, d) => setNote(d.value)} />
            </Field>
            <div className="log-form-row">
                <Button disabled={busy || !note.trim()} onClick={() => void send({ note: note.trim() }, "a note", () => setNote(""))}>
                    Add the note
                </Button>
            </div>
            <div className="log-form-row">
                <Field label="Link label" hint="The postmortem, a ticket.">
                    <Input value={label} maxLength={LIMITS.linkLabel} disabled={busy} onChange={(_, d) => setLabel(d.value)} />
                </Field>
                <Field label="Address" hint="https:// only.">
                    <Input value={url} maxLength={LIMITS.url} type="url" disabled={busy} onChange={(_, d) => setUrl(d.value)} />
                </Field>
                <Button
                    disabled={busy || !linkOk}
                    onClick={() =>
                        void send({ link: { label: label.trim(), url: url.trim() } }, `a link: ${label.trim()}`, () => {
                            setLabel("");
                            setUrl("");
                        })
                    }
                >
                    Add the link
                </Button>
            </div>
            {busy ? <Spinner size="tiny" label="Keeping the change…" /> : null}
            {problem ? (
                <MessageBar intent={problem.conflict ? "warning" : "error"} layout="multiline">
                    <MessageBarBody>{problem.text}</MessageBarBody>
                    {problem.conflict ? (
                        <MessageBarActions>
                            <Button size="small" icon={<ArrowClockwise16Regular />} onClick={() => onKept("")}>
                                Read it again
                            </Button>
                        </MessageBarActions>
                    ) : null}
                </MessageBar>
            ) : null}
        </section>
    );
}

export default function IncidentLogPage() {
    const { view, setView, navigate, notify, rca } = useApp();
    const api = incidentLogApi();
    const [readNo, setReadNo] = useState(0);
    const [read, setRead] = useState<Read | null>(null);
    const [filter, setFilter] = useState<Filter>("all");
    const [creating, setCreating] = useState(0);
    const [detailNo, setDetailNo] = useState(0);
    const [detail, setDetail] = useState<Detail | null>(null);

    useEffect(() => {
        if (!api) return;
        let alive = true;
        api.read({ fresh: readNo > 0 }).then(
            (answer) => alive && setRead({ key: readNo, answer }),
            (err: unknown) => alive && setRead({ key: readNo, error: message(err), missing: err instanceof LogUnreachable && err.missing }),
        );
        return () => {
            alive = false;
        };
    }, [api, readNo]);
    // A refresh keeps what the page shows until its answer comes.
    const shown = read;
    const answer = shown?.answer ?? null;
    const state = answer ? logStateOf(answer) : null;
    const entries = useMemo(() => (answer && state === "ready" ? answer.entries : []), [answer, state]);
    const visible = useMemo(() => (filter === "all" ? entries : entries.filter((e) => e.status === filter)), [entries, filter]);
    const selectedId = view.incident && entries.some((e) => e.id === view.incident) ? view.incident : (visible[0]?.id ?? null);
    const canWrite = !!answer && state === "ready" && answer.canWrite;

    const detailKey = selectedId ? `${selectedId}#${detailNo}` : null;
    useEffect(() => {
        if (!api || !selectedId || !detailKey) return;
        let alive = true;
        api.entry(selectedId).then(
            (a) => alive && setDetail(a.ok && a.entry ? { key: detailKey, value: a.entry } : { key: detailKey, error: a.reason || "That entry couldn't be read just now." }),
            (err: unknown) => alive && setDetail({ key: detailKey, error: message(err) }),
        );
        return () => {
            alive = false;
        };
    }, [api, selectedId, detailKey]);
    // The entry stays on screen while it's read again after a change.
    const opened = detail && selectedId && detail.key.startsWith(`${selectedId}#`) ? detail : null;

    const refresh = useCallback(() => {
        setReadNo((n) => n + 1);
        setDetailNo((n) => n + 1);
    }, []);
    const kept = useCallback(
        (what: string) => {
            if (what) notify(`Kept in the incident log: ${what}`, "success");
            refresh();
        },
        [notify, refresh],
    );
    const created = useCallback(
        (entry: EntryView) => {
            setCreating(0);
            notify(`Logged: ${entry.title}`, "success");
            setView({ incident: entry.id });
            refresh();
        },
        [notify, refresh, setView],
    );

    const counts = useMemo(() => Object.fromEntries(STATUSES.map((s) => [s, entries.filter((e) => e.status === s).length])) as Record<IncidentStatus, number>, [entries]);
    const tryAgain = (
        <Button appearance="primary" icon={<ArrowClockwise16Regular />} onClick={refresh}>
            Try again
        </Button>
    );
    const newEntry = canWrite ? (
        <Button appearance="primary" icon={<Add16Regular />} onClick={() => setCreating((n) => n + 1)}>
            New entry
        </Button>
    ) : null;

    let body;
    if (!api) {
        body = (
            <EmptyState icon={<Notebook20Regular />} title="The incident log isn't in this app">
                <p>This view of the app has no incident log.</p>
            </EmptyState>
        );
    } else if (!shown) {
        body = (
            <div className="page-loading">
                <Spinner size="small" label="Reading the incident log" />
            </div>
        );
    } else if (shown.error !== undefined) {
        body = shown.missing ? (
            <EmptyState icon={<Notebook20Regular />} title="The incident log isn't set up in this deployment">
                <p>{shown.error}</p>
            </EmptyState>
        ) : (
            <EmptyState icon={<Warning20Regular />} title="The incident log couldn't be reached" actions={tryAgain}>
                <p>{shown.error}</p>
            </EmptyState>
        );
    } else if (answer && state === "not-set-up") {
        body = (
            <EmptyState icon={<Notebook20Regular />} title="The incident log isn't set up in this deployment">
                <p>{answer.reason}</p>
                <p>FABRIC.APP.INCIDENTLOG, in the deployment's results, says what it needs.</p>
            </EmptyState>
        );
    } else if (answer && state === "unavailable") {
        body = (
            <EmptyState icon={<LockClosed16Regular />} title="The incident log can't be read now" actions={tryAgain}>
                <p>{answer.reason}</p>
            </EmptyState>
        );
    } else if (entries.length === 0) {
        body = (
            <EmptyState icon={<Notebook20Regular />} title="No incident is logged yet" actions={newEntry}>
                <p>An operator logs one from Root cause, with Log it on an incident the detector found, or with New entry.</p>
            </EmptyState>
        );
    } else {
        const entry = opened?.value && opened.value.id === selectedId ? opened.value : null;
        body = (
            <div className="log-layout">
                <aside className="panel log-list" aria-labelledby="log-list-title">
                    <h2 id="log-list-title">Entries</h2>
                    <TabList size="small" selectedValue={filter} onTabSelect={(_, d) => setFilter(d.value as Filter)} aria-label="Show entries by status">
                        <Tab value="all">{`All (${entries.length})`}</Tab>
                        {STATUSES.map((s) => (
                            <Tab key={s} value={s}>{`${STATUS_LABEL[s]} (${counts[s]})`}</Tab>
                        ))}
                    </TabList>
                    {visible.length === 0 ? (
                        <p className="muted">No entry has this status.</p>
                    ) : (
                        <ul className="log-items">
                            {visible.map((e) => {
                                const latest = e.notes[e.notes.length - 1];
                                return (
                                    <li key={e.id}>
                                        <button type="button" className={`log-item${e.id === selectedId ? " selected" : ""}`} aria-current={e.id === selectedId ? "true" : undefined} onClick={() => setView({ incident: e.id })}>
                                            <span className="log-item-head">
                                                <Badge appearance="tint" color={statusColor(e.status)}>
                                                    {STATUS_LABEL[e.status]}
                                                </Badge>
                                                <strong>{e.title}</strong>
                                            </span>
                                            <span className="log-item-meta muted">
                                                {[e.owner ? `Owner: ${e.owner}` : "No owner", e.targets.join(", "), e.startedAt ? `${when(e.startedAt)} to ${e.endedAt ? when(e.endedAt) : "not ended"}` : ""].filter(Boolean).join(" · ")}
                                            </span>
                                            {latest ? <span className="log-item-note">{latest.text}</span> : null}
                                        </button>
                                    </li>
                                );
                            })}
                        </ul>
                    )}
                    {answer?.truncated ? <p className="muted">{`The log has more than ${LIMITS.entries} entries: the ${LIMITS.entries} changed most recently show here.`}</p> : null}
                </aside>
                <section className="panel log-detail" aria-labelledby="log-detail-title">
                    {entry ? (
                        <>
                            <h2 id="log-detail-title">{entry.title}</h2>
                            <dl className="log-facts">
                                <dt>Status</dt>
                                <dd>
                                    <Badge appearance="tint" color={statusColor(entry.status)}>
                                        {STATUS_LABEL[entry.status]}
                                    </Badge>
                                </dd>
                                <dt>Owner</dt>
                                <dd>{entry.owner || "No owner"}</dd>
                                <dt>Targets</dt>
                                <dd>{entry.targets.length > 0 ? entry.targets.map((t) => <TargetChip key={t} target={t} />) : "None named"}</dd>
                                <dt>Started</dt>
                                <dd>{when(entry.startedAt)}</dd>
                                <dt>Ended</dt>
                                <dd>{entry.startedAt && !entry.endedAt ? "Not ended" : when(entry.endedAt)}</dd>
                                {entry.rcaKey ? (
                                    <>
                                        <dt>Detected incident</dt>
                                        <dd>
                                            <code>{entry.rcaKey}</code>
                                            {rca === true ? (
                                                <Button size="small" appearance="transparent" onClick={() => navigate("rca", { incident: entry.rcaKey })}>
                                                    Open on Root cause
                                                </Button>
                                            ) : null}
                                        </dd>
                                    </>
                                ) : null}
                                {entry.sessionId ? (
                                    <>
                                        <dt>Session</dt>
                                        <dd>
                                            <code>{entry.sessionId}</code>
                                        </dd>
                                    </>
                                ) : null}
                                <dt>Logged</dt>
                                <dd>{`${when(entry.createdAt)} by ${entry.createdBy}`}</dd>
                            </dl>
                            {entry.tampered ? (
                                <MessageBar intent="warning" layout="multiline">
                                    <MessageBarBody>
                                        <MessageBarTitle>Its files don't agree</MessageBarTitle>
                                        {entry.tampered}
                                    </MessageBarBody>
                                </MessageBar>
                            ) : null}
                            {canWrite ? <EntryControls key={`${entry.id}#${entry.seq}`} entry={entry} onKept={kept} /> : null}
                            <h3>{`Notes (${entry.notes.length})`}</h3>
                            {entry.notes.length === 0 ? (
                                <p className="muted">No note yet.</p>
                            ) : (
                                <ol className="log-notes">
                                    {[...entry.notes].reverse().map((n, i) => (
                                        <li key={`${n.at}-${i}`}>
                                            <p className="log-note-by muted">{`${n.by}, ${when(n.at)}`}</p>
                                            <p className="log-note-text">{n.text}</p>
                                        </li>
                                    ))}
                                </ol>
                            )}
                            <h3>{`Links (${entry.links.length})`}</h3>
                            {entry.links.length === 0 ? (
                                <p className="muted">No link yet: the postmortem, a ticket.</p>
                            ) : (
                                <ul className="log-links">
                                    {entry.links.map((l, i) => (
                                        <li key={`${l.at}-${i}`}>
                                            <LogLinkView label={l.label} url={l.url} />
                                            <span className="muted">{` · ${l.by}, ${when(l.at)}`}</span>
                                        </li>
                                    ))}
                                </ul>
                            )}
                            <h3>Changes</h3>
                            <ol className="log-changes">
                                {[...entry.changes].reverse().map((c) => (
                                    <li key={c.seq}>
                                        <span className="muted">{`${when(c.at)} · ${c.by}: `}</span>
                                        {c.what.join("; ")}
                                    </li>
                                ))}
                            </ol>
                        </>
                    ) : opened?.error ? (
                        <EmptyState
                            title="This entry couldn't be read"
                            actions={
                                <Button appearance="primary" onClick={() => setDetailNo((n) => n + 1)}>
                                    Try again
                                </Button>
                            }
                        >
                            <p>{opened.error}</p>
                        </EmptyState>
                    ) : (
                        <div className="page-loading">
                            <Spinner size="small" label="Reading the entry" />
                        </div>
                    )}
                </section>
            </div>
        );
    }

    return (
        <div className="page log-page">
            <PageHeader
                title="Incident log"
                description="What the team wrote about each incident, beside the evidence: its status, owner, notes, and links. People's notes, not evidence."
                filter={false}
                actions={entries.length > 0 ? newEntry : null}
            />
            {answer && state === "ready" ? (
                canWrite ? (
                    <MessageBar intent="success" icon={<ShieldCheckmark16Regular />}>
                        <MessageBarBody>
                            <MessageBarTitle>{`You can write in the incident log${answer.who ? `, as ${answer.who}` : ""}.`}</MessageBarTitle>
                            {`${LOG_VISIBLE} Nothing is deleted through the app.`}
                        </MessageBarBody>
                    </MessageBar>
                ) : (
                    <MessageBar intent="info" icon={<LockClosed16Regular />}>
                        <MessageBarBody>
                            <MessageBarTitle>Read-only for you.</MessageBarTitle>
                            Only the demo's operators write in the incident log: the deployer and the members of its admin group. Everyone who can open the app reads it.
                        </MessageBarBody>
                    </MessageBar>
                )
            ) : null}
            {answer && state === "ready" && answer.reason ? (
                <MessageBar intent="warning">
                    <MessageBarBody>{answer.reason}</MessageBarBody>
                </MessageBar>
            ) : null}
            {body}
            {creating > 0 ? <NewEntryDialog key={creating} open draft={null} onClose={() => setCreating(0)} onCreated={created} /> : null}
        </div>
    );
}
