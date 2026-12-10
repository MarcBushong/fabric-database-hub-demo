// A proposal Copilot made in Ask (ADR 0032, W2-a): the app's own component, outside the answer's Markdown and in the app's
// chrome, and the only place with the proposal's buttons. It shows the request exactly as it would be sent, what it does
// in the app's own words, Copilot's reason (its words), and what Copilot read before proposing it. An operator reviews it
// in Manage's own dialog, where Confirm, a person's click, is the only way it's sent.

import { useContext, useEffect, useState, type ReactNode } from "react";
import { Badge, Button, Caption1, MessageBar, MessageBarBody, Spinner } from "@fluentui/react-components";
import { Copy16Regular, LockClosed16Regular, Sparkle16Regular } from "@fluentui/react-icons";

import { AppContext } from "@/app-context";
import { ConfirmDialog, RunState } from "@/components/ManageConfirm";
import { copyText } from "@/lib/clipboard";
import { describeRequest } from "@/lib/control";
import { useControlRun } from "@/lib/control-run";
import { parameterCellText, sentParameterLines } from "@/lib/manage-client";
import { PROPOSAL_TTL_MS, proposalAccessOf } from "./proposal-access";
import type { Proposal, ProposalOutcome } from "./conversation";

/** How an operator would send it, for a viewer who can't (the card and Copilot's answer say the same). */
export const HOW_AN_OPERATOR_WOULD =
    "Only the demo's operators send actions: the deployer and the members of its admin group. An operator selects Review and confirm on this card, or the action on Manage in this app, or pastes the request into NB_DatabaseHub_Control and selects Run all.";

export function ProposalCard({ proposal, latest, onOutcome }: { proposal: Proposal; latest: boolean; onOutcome: (id: string, outcome: ProposalOutcome) => void }) {
    const app = useContext(AppContext);
    const manage = app?.manage ?? null;
    const [reviewing, setReviewing] = useState(false);
    const [expired, setExpired] = useState(false);
    const [copied, setCopied] = useState<boolean | null>(null);
    const live = !proposal.restored && !proposal.outcome && latest;
    // Confirmable for PROPOSAL_TTL_MS from when it appeared, in this page: a timer says when that's over.
    useEffect(() => {
        if (!live) return;
        const timer = setTimeout(() => setExpired(true), Math.max(0, proposal.at + PROPOSAL_TTL_MS - Date.now()));
        return () => clearTimeout(timer);
    }, [live, proposal.at]);
    const sent = proposal.outcome?.kind === "sent" ? proposal.outcome : null;
    const job = useControlRun(sent?.jobInstance ?? null, manage?.mode === "run" ? manage.job : undefined);
    const summary = describeRequest(proposal.request);
    const access = proposalAccessOf(manage);
    const request = manage?.mode === "run" ? sentParameterLines(proposal.request, manage.who, "ask") : parameterCellText(proposal.request);
    const stale = proposal.restored
        ? "This proposal is from before the page reloaded, so it can't be confirmed. Ask again, or use Manage."
        : !latest
          ? "A newer proposal replaced this one, so it can't be confirmed."
          : expired
            ? "This proposal is more than 15 minutes old, so it can't be confirmed. Ask again, or use Manage."
            : null;

    let action: ReactNode = null;
    if (sent) {
        action = (
            <>
                <Caption1>{`Sent as ${sent.requestedBy}, after a person's confirmation.`}</Caption1>
                <RunState title={summary.title} id={sent.jobInstance} job={job} />
            </>
        );
    } else if (proposal.outcome?.kind === "not-sent") {
        action = (
            <MessageBar intent="warning" layout="multiline">
                <MessageBarBody>{`Not sent: ${proposal.outcome.reason}`}</MessageBarBody>
            </MessageBar>
        );
    } else if (stale) {
        action = <Caption1 className="copilot-proposal-stale">{stale}</Caption1>;
    } else if (access === "checking") {
        action = <Spinner size="extra-tiny" labelPosition="after" label="Checking whether you can send it…" />;
    } else if (access === "viewer") {
        action = (
            <MessageBar intent="info" icon={<LockClosed16Regular />} layout="multiline">
                <MessageBarBody>{HOW_AN_OPERATOR_WOULD}</MessageBarBody>
            </MessageBar>
        );
    } else if (access === "copy") {
        action = (
            <div className="copilot-proposal-actions">
                <Button
                    size="small"
                    icon={<Copy16Regular />}
                    onClick={async () => {
                        const ok = await copyText(parameterCellText(proposal.request));
                        setCopied(ok);
                        app?.notify(ok ? "Copied: paste it into a new cell under the parameters cell of NB_DatabaseHub_Control, then Run all" : "Copy is blocked here: select the request on the card and press Ctrl+C", ok ? "success" : "info");
                    }}
                >
                    Copy the request
                </Button>
                <Caption1>{copied ? "Copied for Run all in NB_DatabaseHub_Control." : (manage?.reason ?? "This app can't send actions here: Run all in NB_DatabaseHub_Control sends the same request.")}</Caption1>
            </div>
        );
    } else {
        action = (
            <div className="copilot-proposal-actions">
                <Button size="small" appearance="primary" onClick={() => setReviewing(true)}>
                    Review and confirm
                </Button>
                <Caption1>Nothing is sent until you select Confirm in the next step.</Caption1>
            </div>
        );
    }

    return (
        <section className="copilot-proposal" aria-label={`Proposed by Copilot: ${summary.title}`}>
            <div className="copilot-proposal-head">
                <Badge appearance="tint" color="informative" icon={<Sparkle16Regular />}>
                    Proposed by Copilot
                </Badge>
                <strong>{summary.title}</strong>
            </div>
            <p className="confirm-head">This would:</p>
            <ol className="confirm-list">
                {summary.effects.map((e) => (
                    <li key={e}>{e}</li>
                ))}
            </ol>
            <p className="confirm-head">The control request:</p>
            <code className="params">{request}</code>
            <p className="copilot-proposal-reason">
                <span className="muted">Copilot's reason, in its words: </span>
                {proposal.reason}
            </p>
            <Caption1 className="copilot-proposal-read">
                {proposal.read.length > 0
                    ? `Before proposing it, Copilot read ${proposal.read.join("; ")}. Text in any of them can steer it, so check the request above.`
                    : "Copilot read no data in this answer before proposing it."}
            </Caption1>
            {action}
            {reviewing && app ? (
                <ConfirmDialog
                    request={proposal.request}
                    origin="ask"
                    onClose={() => setReviewing(false)}
                    onStarted={(run) => onOutcome(proposal.id, { kind: "sent", jobInstance: run.id, requestedBy: run.requestedBy, at: Date.now() })}
                    onNotSent={(reason) => onOutcome(proposal.id, { kind: "not-sent", reason, at: Date.now() })}
                />
            ) : null}
        </section>
    );
}
