// The incident log's New entry dialog (ADR 0032): the Incident log page's New entry, and Root cause's Log it, which fills
// it in from the incident the blind detector found. The log's function checks the change and who sends it; this only
// gathers it. Times are UTC.

import { useState } from "react";
import { Button, Checkbox, Dialog, DialogActions, DialogBody, DialogContent, DialogSurface, DialogTitle, Field, Input, MessageBar, MessageBarBody, Select, Spinner, Textarea } from "@fluentui/react-components";

import { incidentLogApi, LOG_VISIBLE, LogUnreachable, STATUS_LABEL, type EntryView, type IncidentStatus, type LogChangeRequest } from "@/lib/incident-log-client";
import { LIMITS, LOG_TARGETS, STATUSES } from "../../rayfin/functions/src/incident-log-core";

import "./incident-log-dialog.css";

/** An ISO time as a datetime-local input's value, in UTC ("2026-12-09T20:45"). */
const inputTime = (iso: string | null | undefined) => (iso ? iso.slice(0, 16) : "");
/** A datetime-local input's value ("2026-12-09T20:45", or with seconds), read as UTC; null when it's empty. */
const utcOf = (value: string) => (value ? `${value}${value.length === 16 ? ":00" : ""}Z` : null);

interface Form {
    title: string;
    status: IncidentStatus;
    owner: string;
    targets: string[];
    startedAt: string;
    endedAt: string;
    note: string;
}

function formOf(draft: LogChangeRequest | null): Form {
    const set = draft?.set ?? {};
    return {
        title: set.title ?? "",
        status: set.status ?? "open",
        owner: set.owner ?? "",
        targets: set.targets ? [...set.targets] : [],
        startedAt: inputTime(set.startedAt),
        endedAt: inputTime(set.endedAt),
        note: draft?.note ?? "",
    };
}

/**
 * The change a new entry sends: only the fields with a value, and the detected incident's key when Log it filled it in. A
 * time the operator didn't change keeps the detector's own, to the second; a changed one is the minute they chose.
 */
function changeOf(form: Form, draft: LogChangeRequest | null): LogChangeRequest {
    const given = draft?.set ?? {};
    const set: NonNullable<LogChangeRequest["set"]> = { title: form.title.trim(), status: form.status };
    if (form.owner.trim()) set.owner = form.owner.trim();
    if (form.targets.length > 0) set.targets = LOG_TARGETS.filter((t) => form.targets.includes(t));
    const started = given.startedAt && form.startedAt === inputTime(given.startedAt) ? given.startedAt : utcOf(form.startedAt);
    const ended = given.endedAt && form.endedAt === inputTime(given.endedAt) ? given.endedAt : utcOf(form.endedAt);
    if (started) set.startedAt = started;
    if (ended) set.endedAt = ended;
    if (given.rcaKey) set.rcaKey = given.rcaKey;
    return { set, ...(form.note.trim() ? { note: form.note.trim() } : {}) };
}

/** Open while `open`; `draft` is what Log it filled in, or null for an empty entry. */
export function NewEntryDialog({ open, draft, onClose, onCreated }: { open: boolean; draft: LogChangeRequest | null; onClose: () => void; onCreated: (entry: EntryView) => void }) {
    // The form starts again from the draft each time the dialog opens (its key, in the caller, changes).
    const [form, setForm] = useState<Form>(() => formOf(draft));
    const [busy, setBusy] = useState(false);
    const [problem, setProblem] = useState<string | null>(null);
    const rcaKey = draft?.set?.rcaKey ?? null;
    const patch = (p: Partial<Form>) => setForm((f) => ({ ...f, ...p }));
    const titleOk = form.title.trim().length > 0 && form.title.trim().length <= LIMITS.title;

    const create = async () => {
        const api = incidentLogApi();
        if (!api || !titleOk) return;
        setBusy(true);
        setProblem(null);
        try {
            const answer = await api.write(changeOf(form, draft));
            if (answer.ok && answer.entry) onCreated(answer.entry);
            else setProblem(answer.reason || "The incident log didn't keep the entry.");
        } catch (err) {
            setProblem(err instanceof LogUnreachable ? err.message : "The incident log didn't answer just now.");
        } finally {
            setBusy(false);
        }
    };

    return (
        <Dialog open={open} onOpenChange={(_, data) => (data.open ? undefined : onClose())}>
            <DialogSurface aria-describedby="log-new-hint">
                <DialogBody>
                    <DialogTitle>{rcaKey ? "Log this incident" : "New entry in the incident log"}</DialogTitle>
                    <DialogContent className="log-form">
                        <p id="log-new-hint" className="muted">
                            {rcaKey ? `From the incident the detector found (${rcaKey}): its signal, target, and times, which you can change. ` : ""}
                            {LOG_VISIBLE}
                        </p>
                        <Field label="Title" required validationMessage={form.title.length > LIMITS.title ? `At most ${LIMITS.title} characters.` : undefined}>
                            <Input value={form.title} maxLength={LIMITS.title} onChange={(_, d) => patch({ title: d.value })} />
                        </Field>
                        <div className="log-form-row">
                            <Field label="Status">
                                <Select value={form.status} onChange={(_, d) => patch({ status: d.value as IncidentStatus })}>
                                    {STATUSES.map((s) => (
                                        <option key={s} value={s}>
                                            {STATUS_LABEL[s]}
                                        </option>
                                    ))}
                                </Select>
                            </Field>
                            <Field label="Owner" hint="A person or a team.">
                                <Input value={form.owner} maxLength={LIMITS.owner} onChange={(_, d) => patch({ owner: d.value })} />
                            </Field>
                        </div>
                        <fieldset className="log-targets">
                            <legend>Targets</legend>
                            {LOG_TARGETS.map((t) => (
                                <Checkbox
                                    key={t}
                                    label={t}
                                    checked={form.targets.includes(t)}
                                    onChange={(_, d) => patch({ targets: d.checked ? [...form.targets, t] : form.targets.filter((x) => x !== t) })}
                                />
                            ))}
                        </fieldset>
                        <div className="log-form-row">
                            <Field label="Started (UTC)">
                                <Input type="datetime-local" value={form.startedAt} onChange={(_, d) => patch({ startedAt: d.value })} />
                            </Field>
                            <Field label="Ended (UTC)" hint="Empty while it goes on.">
                                <Input type="datetime-local" value={form.endedAt} onChange={(_, d) => patch({ endedAt: d.value })} />
                            </Field>
                        </div>
                        <Field label="First note" hint={`Optional, at most ${LIMITS.note.toLocaleString("en-US")} characters.`}>
                            <Textarea value={form.note} maxLength={LIMITS.note} resize="vertical" onChange={(_, d) => patch({ note: d.value })} />
                        </Field>
                        {problem ? (
                            <MessageBar intent="error" layout="multiline">
                                <MessageBarBody>{problem}</MessageBarBody>
                            </MessageBar>
                        ) : null}
                    </DialogContent>
                    <DialogActions>
                        <Button appearance="primary" disabled={!titleOk || busy} icon={busy ? <Spinner size="tiny" /> : undefined} onClick={() => void create()}>
                            {busy ? "Keeping it…" : "Create the entry"}
                        </Button>
                        <Button onClick={onClose}>Cancel</Button>
                    </DialogActions>
                </DialogBody>
            </DialogSurface>
        </Dialog>
    );
}
