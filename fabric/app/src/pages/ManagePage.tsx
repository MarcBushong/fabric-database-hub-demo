import { useMemo, useState, type ReactNode } from "react";
import { Button, MessageBar, MessageBarBody, MessageBarTitle, Spinner } from "@fluentui/react-components";
import { ArrowCounterclockwise20Regular, Copy16Regular, Flash20Regular, LockClosed16Regular, Open16Regular, Play20Regular, ShieldCheckmark16Regular, Stop20Regular } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { EmptyState } from "@/components/EmptyState";
import { ConfirmDialog, RunState } from "@/components/ManageConfirm";
import { StatusBadge } from "@/components/StatusBadge";
import { TargetChip } from "@/components/TargetChip";
import { VisualCard } from "@/components/VisualCard";
import { newestSessionWindow, toSessions } from "@/data/model";
import { sessionsQuery } from "@/data/queries";
import { useQuery } from "@/data/use-query";
import type { ControlAction, ControlRequest } from "@/lib/control";
import { useControlRun } from "@/lib/control-run";
import { formatAgo, formatDateTimeUtc, formatDuration } from "@/lib/format";
import { profileLabel, SESSION_MINUTES } from "@/lib/scenarios";
import { triageAsk } from "@/rca/entry";
import { PageHeader } from "@/shell/PageHeader";

interface ActionInfo {
    action: ControlAction;
    title: string;
    icon: ReactNode;
    summary: string;
    button: string;
    tone: "primary" | "secondary";
}

const ACTIONS: ActionInfo[] = [
    { action: "session", title: "Start a session", icon: <Play20Regular />, summary: "What Run all does: start every target, run the showcase's incidents and T3's Database Agent beat, and stop everything at its end.", button: "Start a session…", tone: "primary" },
    { action: "run", title: "Run an incident", icon: <Flash20Regular />, summary: "One bounded scenario from the catalog on one target, with the baseline beside it.", button: "Run an incident…", tone: "secondary" },
    { action: "stop", title: "Stop now", icon: <Stop20Regular />, summary: "End the session now, as its end would: save the history and stop what costs money.", button: "Stop now…", tone: "secondary" },
    { action: "reset", title: "Reset", icon: <ArrowCounterclockwise20Regular />, summary: "Return ContosoCare to its seed state on the running targets, and remove what a cut-off RU storm left on T5.", button: "Reset…", tone: "secondary" },
];

const DEFAULTS: Record<ControlAction, ControlRequest> = {
    session: { action: "session", durationMinutes: SESSION_MINUTES.default },
    run: { action: "run", scenario: "cpu-pressure", target: "T3", durationMinutes: 10 },
    stop: { action: "stop" },
    reset: { action: "reset", targets: [] },
};

export default function ManagePage() {
    const { filters, manage, runtime, rca } = useApp();
    const [pending, setPending] = useState<ControlRequest | null>(null);
    // The run this page follows: the one it just started, else the control's run in progress.
    const [started, setStarted] = useState<{ id: string; title: string } | null>(null);
    const followed = started ?? (manage.mode === "run" && manage.running ? { id: manage.running.id, title: "The control's run" } : null);
    const job = useControlRun(followed?.id ?? null, manage.mode === "run" ? manage.job : undefined);
    const sessionsSpec = useMemo(() => sessionsQuery(filters), [filters]);
    const sessionsState = useQuery(sessionsSpec);
    const sessions = useMemo(() => toSessions(sessionsState.data?.rows ?? []), [sessionsState.data]);
    const sessionWindow = useMemo(() => newestSessionWindow(sessions), [sessions]);
    const last = sessions[0] ?? null;
    // Each action reads the control's run in progress again first: the state read when the page opened may be old.
    const openAction = (action: ControlAction) => {
        setPending(DEFAULTS[action]);
        void manage.refresh?.();
    };

    return (
        <div className="page">
            <PageHeader
                title="Manage"
                description="Bounded, confirmed actions through the demo's own session control. Each one says what it does before anything runs."
                filter={false}
                actions={
                    runtime.links.controlNotebook ? (
                        <Button as="a" href={runtime.links.controlNotebook} target="_blank" rel="noopener noreferrer" icon={<Open16Regular />} iconPosition="after">
                            Open NB_DatabaseHub_Control
                        </Button>
                    ) : null
                }
            />

            {manage.checking ? (
                <MessageBar intent="info" icon={<Spinner size="extra-tiny" />}>
                    <MessageBarBody>{manage.reason}</MessageBarBody>
                </MessageBar>
            ) : manage.mode === "copy" ? (
                <MessageBar intent="info" icon={<Copy16Regular />}>
                    <MessageBarBody>
                        <MessageBarTitle>Each action copies its request for the control notebook.</MessageBarTitle>
                        {manage.reason}
                    </MessageBarBody>
                </MessageBar>
            ) : (
                <MessageBar intent={manage.canRun ? "success" : "info"} icon={manage.canRun ? <ShieldCheckmark16Regular /> : <LockClosed16Regular />}>
                    <MessageBarBody>
                        <MessageBarTitle>{manage.canRun ? `You can run these actions${manage.who ? `, as ${manage.who}` : ""}.` : "Read-only for you."}</MessageBarTitle>
                        {manage.canRun ? "Every action asks for confirmation first. The control's allow-lists and caps apply to each request, and it records who sent it." : manage.reason}
                    </MessageBarBody>
                </MessageBar>
            )}
            {followed ? <RunState title={followed.title} id={followed.id} job={job} /> : null}

            <section className="actions-grid span-12" aria-label="Actions">
                {ACTIONS.map((a) => (
                    <article key={a.action} className="action-card">
                        <h3>
                            <span aria-hidden="true">{a.icon}</span>
                            {a.title}
                        </h3>
                        <p>{a.summary}</p>
                        <div className="action-foot">
                            <Button appearance={a.tone === "primary" ? "primary" : "secondary"} onClick={() => openAction(a.action)}>
                                {a.button}
                            </Button>
                            {manage.mode === "run" && !manage.canRun && !manage.checking ? (
                                <span className="muted">
                                    <LockClosed16Regular aria-hidden={true} /> Read-only
                                </span>
                            ) : null}
                        </div>
                    </article>
                ))}
            </section>

            <VisualCard
                id="manage.sessions"
                className="span-12"
                title="What the control ran"
                subtitle="Every session plan and activity request the notebooks recorded in the period, newest first."
                specs={[sessionsSpec]}
                loading={sessionsState.loading}
                error={sessionsState.error}
                empty={!sessionsState.loading && sessions.length === 0}
                emptyText={<EmptyState compact title="No session yet">Run all in NB_DatabaseHub_Control starts one; it shows here when it ends.</EmptyState>}
                table={sessionsState.data ? { columns: sessionsSpec.columns, rows: sessionsState.data.rows, caption: "Sessions and activity requests" } : null}
                summary={last ? `The last request was ${formatAgo(last.requestedAt)}.` : "No session yet."}
                askPrompt="Summarize what the session control ran recently and whether anything failed."
                // What the control ran is the demo's plan, the answer key: with the RCA tables, the chat triages the newest session's
                // minutes blind; without them, no Ask (ADR 0031).
                ask={rca === true && sessionWindow ? triageAsk({ title: "The newest session's minutes", ...sessionWindow }) : false}
            >
                <ol className="feed">
                    {sessions.slice(0, 12).map((s) => (
                        <li key={s.requestId || `${s.requestedAt?.getTime()}-${s.target}`}>
                            <TargetChip target={s.target || "all"} />
                            <StatusBadge status={s.status} short />
                            <span className="feed-text">
                                <strong>{profileLabel(s.profile)}</strong> <span>{s.message || s.status}</span>
                                {s.durationMin !== null ? <span className="muted">{` · ${formatDuration(s.durationMin)}`}</span> : null}
                            </span>
                            <time>{formatDateTimeUtc(s.requestedAt)}</time>
                        </li>
                    ))}
                </ol>
            </VisualCard>

            <section className="panel span-12" aria-labelledby="safety-title">
                <h3 id="safety-title">How the app's actions stay safe</h3>
                <ul className="confirm-list">
                    <li>Run all in NB_DatabaseHub_Control stays the demo's one action; these come in addition to it and do the same things.</li>
                    <li>No secret reaches the browser: the control's webhook URL stays in Key Vault, read by the control notebook.</li>
                    <li>From the app, only operators send: the app's function verifies who you are from your sign-in, never from what the browser sends, and checks the operators list deploy.ps1 writes (the deployer and the demo's admin group; a redeploy refreshes it).</li>
                    <li>Every request goes through the control's allow-lists and caps, and the runbook checks it again: the targets, the catalog's scenarios, and their maximum durations. The control records who sent it.</li>
                    <li>The workload acts only inside ContosoCare, on sessions tagged ContosoCare.Demo/.</li>
                    <li>Without the app's function, or when it can't confirm who you are or start the run, each action copies its request for the control notebook instead; viewers who aren't operators see this page read-only, with the reason.</li>
                </ul>
            </section>

            <ConfirmDialog request={pending} onClose={() => setPending(null)} onStarted={setStarted} />
        </div>
    );
}
