// Manage's confirmation, shared by the Manage page and Ask's proposal cards (ADR 0029, ADR 0032): the request's form,
// the dialog that says what it does and what bounds it and sends it only on Confirm, and the run's real state after.
// A proposal from Ask opens the same dialog, labeled, and sends through the same function: nothing else sends.

import { useState } from "react";
import {
    Button,
    Dialog,
    DialogActions,
    DialogBody,
    DialogContent,
    DialogSurface,
    DialogTitle,
    Dropdown,
    Field,
    MessageBar,
    MessageBarBody,
    MessageBarTitle,
    Option,
    SpinButton,
    Spinner,
    Tooltip,
} from "@fluentui/react-components";
import { Copy16Regular, LockClosed16Regular, Sparkle16Regular } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { TargetChip } from "@/components/TargetChip";
import { copyText } from "@/lib/clipboard";
import { describeRequest, runMinutes, validateRequest, type ControlRequest } from "@/lib/control";
import { clause, formatDateTimeUtc } from "@/lib/format";
import { parameterCellText, sentParameterLines, type ManageJobAnswer, type ManageOrigin } from "@/lib/manage-client";
import { SCENARIOS, SESSION_MINUTES } from "@/lib/scenarios";
import type { FilterTarget } from "@/lib/view-state";

export function RequestForm({ request, onChange }: { request: ControlRequest; onChange: (next: ControlRequest) => void }) {
    const { manage } = useApp();
    // The control's own targets when the Manage function says (T5 only while it's on); else the catalog's.
    const allowed = (targets: readonly FilterTarget[]) => targets.filter((t) => manage.mode !== "run" || !manage.targets || manage.targets.includes(t));
    if (request.action === "session") {
        return (
            <Field label="Duration (minutes)" hint={`${SESSION_MINUTES.min} to ${SESSION_MINUTES.max}`}>
                <SpinButton min={SESSION_MINUTES.min} max={SESSION_MINUTES.max} step={10} value={request.durationMinutes ?? SESSION_MINUTES.default} onChange={(_, d) => onChange({ ...request, durationMinutes: Number(d.value ?? d.displayValue) })} />
            </Field>
        );
    }
    if (request.action === "run") {
        const choices = SCENARIOS.filter((s) => allowed(s.targets).length > 0);
        const scenario = choices.find((s) => s.id === request.scenario) ?? choices[0] ?? SCENARIOS[0];
        const targets = allowed(scenario.targets);
        const minutes = runMinutes(scenario);
        return (
            <div className="form-grid">
                <Field label="Scenario">
                    <Dropdown
                        value={scenario.title}
                        selectedOptions={[scenario.id]}
                        onOptionSelect={(_, d) => {
                            const next = choices.find((s) => s.id === d.optionValue) ?? scenario;
                            const nextTargets = allowed(next.targets);
                            onChange({ ...request, scenario: next.id, target: nextTargets.includes(request.target ?? "T1") ? request.target : nextTargets[0], durationMinutes: runMinutes(next).default });
                        }}
                    >
                        {choices.map((s) => (
                            <Option key={s.id} value={s.id} text={s.title}>
                                {s.title}
                            </Option>
                        ))}
                    </Dropdown>
                </Field>
                <Field label="Target">
                    <Dropdown value={request.target ?? ""} selectedOptions={request.target ? [request.target] : []} onOptionSelect={(_, d) => onChange({ ...request, target: d.optionValue as FilterTarget })}>
                        {targets.map((t) => (
                            <Option key={t} value={t} text={t}>
                                <TargetChip target={t} full />
                            </Option>
                        ))}
                    </Dropdown>
                </Field>
                <Field label="Duration (minutes)" hint={`${minutes.min} to ${minutes.max}`}>
                    <SpinButton min={minutes.min} max={minutes.max} value={request.durationMinutes ?? minutes.default} onChange={(_, d) => onChange({ ...request, durationMinutes: Number(d.value ?? d.displayValue) })} />
                </Field>
                <Field label="Intensity" hint="1 to 10; empty is the scenario's default">
                    <SpinButton min={1} max={10} value={request.intensity ?? null} onChange={(_, d) => onChange({ ...request, intensity: d.value === null || d.value === undefined ? undefined : Number(d.value) })} />
                </Field>
            </div>
        );
    }
    return null;
}

export interface ConfirmDialogProps {
    request: ControlRequest | null;
    onClose: () => void;
    onStarted: (run: { id: string; title: string; requestedBy: string }) => void;
    /** Where the request came from: Manage's own action, or a proposal Copilot made in Ask (ADR 0032), a label the control records. */
    origin?: ManageOrigin;
    /** The function answered that it didn't send it, with why, and Run all can't help either. */
    onNotSent?: (reason: string) => void;
}

export function ConfirmDialog({ request, onClose, onStarted, origin = "manage", onNotSent }: ConfirmDialogProps) {
    const { manage, notify, runtime } = useApp();
    const [draft, setDraft] = useState<ControlRequest | null>(request);
    const [prev, setPrev] = useState<ControlRequest | null>(request);
    const [sending, setSending] = useState(false);
    const [notice, setNotice] = useState<{ title: string; text: string } | null>(null);
    if (request !== prev) {
        setPrev(request);
        setDraft(request);
        setNotice(null);
    }
    if (!draft) return null;
    const summary = describeRequest(draft);
    // The control takes one request at a time: while one of its runs is in progress, only Stop now goes (the function refuses
    // the others too). The page reads that run again when an action opens, so Confirm waits for that read.
    const checking = manage.mode === "run" && manage.refreshing === true;
    const running = manage.mode === "run" ? (manage.running ?? null) : null;
    const runningText = running ? `A run of NB_DatabaseHub_Control is ${running.status === "NotStarted" ? "queued" : "in progress"}${running.startedAt ? `, since ${formatDateTimeUtc(new Date(running.startedAt))}` : ""}` : "";
    const busy = running && draft.action !== "stop" ? `${runningText}, and the control takes one request at a time: wait for it to end. Stop now ends whatever it runs, as a session's end would, its history saved.` : null;
    const problem = validateRequest(draft, manage.mode === "run" ? manage.targets : undefined) ?? busy;

    const copyAndOpen = async () => {
        const copied = await copyText(parameterCellText(draft));
        if (runtime.links.controlNotebook) window.open(runtime.links.controlNotebook, "_blank", "noopener,noreferrer");
        notify(copied ? "Copied: paste it into a new cell under the parameters cell of NB_DatabaseHub_Control, then Run all" : "Copy is blocked here: select the request under The control request and press Ctrl+C", copied ? "success" : "info");
        onClose();
    };

    const send = async () => {
        if (!manage.send || problem || checking) return;
        setSending(true);
        try {
            const answer = await manage.send(draft, origin);
            if (answer.started) {
                const cancelled = answer.cancelled?.length ? ", after cancelling the run in progress" : "";
                notify(`${summary.title}: NB_DatabaseHub_Control started as ${answer.requestedBy}${answer.jobInstance ? ` (run ${answer.jobInstance.slice(0, 8)})` : ""}${cancelled}`, "success");
                if (answer.jobInstance) onStarted({ id: answer.jobInstance, title: summary.title, requestedBy: answer.requestedBy });
                void manage.refresh?.();
                onClose();
            } else if (answer.copy && manage.fallBack) {
                // The function couldn't send it, but Run all can: this dialog and the page now copy the request instead.
                setNotice({ title: answer.cancelled?.length ? "Stop now cancelled the control's run, but the stop didn't start." : "The app couldn't send it.", text: answer.reason });
                manage.fallBack(answer.reason);
            } else {
                notify(`${summary.title} wasn't sent: ${answer.reason}`, "error");
                onNotSent?.(answer.reason);
                // A run that started meanwhile shows on the page.
                void manage.refresh?.();
                onClose();
            }
        } catch (error) {
            const reason = `The app couldn't reach its Manage function (${clause(error instanceof Error ? error.message : String(error))}), so each action copies its request for NB_DatabaseHub_Control, where Run all sends it.`;
            if (manage.fallBack) {
                setNotice({ title: "The app couldn't send it.", text: reason });
                manage.fallBack(reason);
            } else {
                notify(`${summary.title} wasn't sent: ${reason}`, "error");
                onNotSent?.(reason);
                onClose();
            }
        } finally {
            setSending(false);
        }
    };

    return (
        <Dialog open={request !== null} onOpenChange={(_, d) => !d.open && onClose()}>
            <DialogSurface>
                <DialogBody>
                    <DialogTitle>{summary.title}</DialogTitle>
                    <DialogContent>
                        {origin === "ask" ? (
                            <MessageBar intent="info" icon={<Sparkle16Regular />}>
                                <MessageBarBody>
                                    <MessageBarTitle>Proposed by Copilot in Ask: check it before you confirm.</MessageBarTitle>
                                    Everything below is the app's own description of the request. Nothing is sent until you select Confirm.
                                </MessageBarBody>
                            </MessageBar>
                        ) : null}
                        {notice ? (
                            <MessageBar intent="warning">
                                <MessageBarBody>
                                    <MessageBarTitle>{notice.title}</MessageBarTitle>
                                    {notice.text} Copy it below instead.
                                </MessageBarBody>
                            </MessageBar>
                        ) : null}
                        <RequestForm request={draft} onChange={setDraft} />
                        {checking ? <Spinner size="extra-tiny" labelPosition="after" label="Checking NB_DatabaseHub_Control's runs…" /> : null}
                        {running && draft.action === "stop" ? (
                            <MessageBar intent="warning">
                                <MessageBarBody>
                                    <MessageBarTitle>Stop now cancels the control's run first.</MessageBarTitle>
                                    {`${runningText}. On a small capacity, Stop now couldn't start until it ended, so it's cancelled first, and Stop now waits for it to end. If that run was ending a session, Stop now saves the session's history itself; either way, the session ends as its end would.`}
                                </MessageBarBody>
                            </MessageBar>
                        ) : null}
                        <p className="confirm-head">This will:</p>
                        <ol className="confirm-list">
                            {summary.effects.map((e) => (
                                <li key={e}>{e}</li>
                            ))}
                        </ol>
                        <p className="confirm-head">Whatever happens:</p>
                        <ul className="confirm-list">
                            {summary.bounds.map((b) => (
                                <li key={b}>{b}</li>
                            ))}
                        </ul>
                        <details className="confirm-details" open={manage.mode === "copy" || origin === "ask"}>
                            <summary>The control request</summary>
                            <p className="muted">
                                {manage.mode === "copy" ? "Paste it into a new cell under NB_DatabaseHub_Control's parameters cell, then Run all; the notebook checks it and sends it. No credential is in it." : "NB_DatabaseHub_Control runs with these parameters; no credential is in them or in this app."}
                            </p>
                            <code className="params">{manage.mode === "copy" ? parameterCellText(draft) : sentParameterLines(draft, manage.who, origin)}</code>
                        </details>
                        {problem ? (
                            <MessageBar intent="error">
                                <MessageBarBody>{problem}</MessageBarBody>
                            </MessageBar>
                        ) : null}
                        {manage.mode === "run" && !manage.canRun ? (
                            <MessageBar intent="info" icon={<LockClosed16Regular />}>
                                <MessageBarBody>{manage.reason}</MessageBarBody>
                            </MessageBar>
                        ) : null}
                    </DialogContent>
                    <DialogActions>
                        <Button appearance="secondary" onClick={onClose}>
                            Cancel
                        </Button>
                        {manage.mode === "copy" ? (
                            <Button appearance="primary" icon={<Copy16Regular />} disabledFocusable={problem !== null} onClick={() => void copyAndOpen()}>
                                {runtime.links.controlNotebook ? "Copy and open the notebook" : "Copy the request"}
                            </Button>
                        ) : (
                            <Tooltip content={manage.canRun ? "Send it to the session control" : manage.reason} relationship="description">
                                <Button appearance="primary" disabledFocusable={!manage.canRun || problem !== null || sending || checking} icon={sending ? <Spinner size="tiny" /> : undefined} onClick={() => void send()}>
                                    {sending ? "Sending…" : "Confirm"}
                                </Button>
                            </Tooltip>
                        )}
                    </DialogActions>
                </DialogBody>
            </DialogSurface>
        </Dialog>
    );
}

/** A run's real state, as the Fabric job API has it, failures included. */
export function RunState({ title, id, job }: { title: string; id: string; job: ManageJobAnswer | null }) {
    const run = `run ${id.slice(0, 8)}`;
    const at = (value: string | null | undefined) => (value ? formatDateTimeUtc(new Date(value)) : "");
    const bar = (intent: "info" | "success" | "warning" | "error", text: string, busy = false) => (
        <MessageBar intent={intent} icon={busy ? <Spinner size="extra-tiny" /> : undefined} aria-live="polite">
            <MessageBarBody>{text}</MessageBarBody>
        </MessageBar>
    );
    if (!job) return bar("info", `${title}: reading ${run}…`, true);
    switch (job.status) {
        case "NotStarted":
            return bar("info", `${title}: ${run} is queued. On a small capacity (F2 or F4), it waits for the capacity's Spark session.`, true);
        case "InProgress":
            return bar("info", `${title}: ${run} is in progress${job.startedAt ? `, since ${at(job.startedAt)}` : ""}.`, true);
        case "Completed":
            return bar("success", `${title}: ${run} completed${job.endedAt ? ` at ${at(job.endedAt)}` : ""}.`);
        case "Failed":
            return bar("error", `${title}: ${run} failed${job.endedAt ? ` at ${at(job.endedAt)}` : ""}: ${clause(job.failureReason || "Fabric gave no reason")}. Its output is in the notebook's run history.`);
        case "Cancelled":
            return bar("warning", `${title}: ${run} was cancelled.`);
        case "Deduped":
            return bar("info", `${title}: Fabric merged ${run} with a run already queued.`);
        default:
            return bar("warning", `${title}: ${run}'s state couldn't be read (${clause(job.failureReason || "no answer")}).`);
    }
}
