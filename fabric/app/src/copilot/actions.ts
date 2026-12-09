// Copilot proposes one of the session control's actions, and an operator confirms it (ADR 0032, W2-a): the tool's page
// side. Its spec, its checks, the request it builds from checked values only, and what it tells Copilot. Nothing here
// sends: the only path to Manage's send is the confirmation dialog's Confirm, a person's click (src/components/ManageConfirm.tsx).
// Blind (ADR 0031): the spec lists no incident, every refusal of a run is fixed text, and a run needs the incident named in
// the viewer's own words this turn, so Copilot never learns the catalog from the tool, and text in a tool's result never
// picks an incident.

import { runMinutes, validateRequest, type ControlAction, type ControlRequest } from "@/lib/control";
import { SCENARIOS, SESSION_MINUTES, type ScenarioInfo } from "@/lib/scenarios";
import type { FilterTarget } from "@/lib/view-state";
import type { ToolSpec } from "./relay";

export const PROPOSE_ACTION = "propose_action";
/** At most this many calls of the tool in one answer, and one card. */
export const MAX_PROPOSAL_CALLS = 3;
/** A card stays confirmable for this long, while it's the conversation's latest, in the page where it appeared. */
export const PROPOSAL_TTL_MS = 15 * 60_000;
const REASON_MAX = 300;
const SCENARIO_MAX = 80;
const ACTIONS: readonly ControlAction[] = ["session", "run", "reset", "stop"];
const TARGETS: readonly FilterTarget[] = ["T1", "T2", "T3", "T4", "T5"];
const FIELDS = new Set(["action", "durationMinutes", "scenario", "target", "intensity", "targets", "reason"]);

export const PROPOSE_ACTION_SPEC: ToolSpec = {
    name: PROPOSE_ACTION,
    description:
        "Puts ONE of the demo's session-control actions on screen, for the viewer to review: start a session, run an incident on a target, reset targets, or stop now. " +
        "It sends nothing: only one of the demo's operators can confirm it, in the app's own dialog. " +
        "Propose one only when the viewer asks for an action, or when one plainly answers their question; at most one per answer. " +
        "To run an incident, pass the incident's name as the viewer said it; never guess a name. " +
        "Then say in your answer what the action does; never say it was sent, started, or done.",
    parameters: {
        type: "object",
        properties: {
            action: { type: "string", enum: [...ACTIONS], description: "session: start a session; run: run an incident on a target; reset: reset targets; stop: stop now." },
            durationMinutes: { type: "integer", description: "For a session or a run: its minutes. Optional." },
            scenario: { type: "string", maxLength: SCENARIO_MAX, description: "For run: the incident's name, in the viewer's own words." },
            target: { type: "string", enum: [...TARGETS], description: "For run: the target." },
            intensity: { type: "integer", minimum: 1, maximum: 10, description: "For run: optional." },
            targets: { type: "array", items: { type: "string", enum: [...TARGETS] }, description: "For reset: the targets; every running target when omitted." },
            reason: { type: "string", maxLength: REASON_MAX, description: "One sentence for the viewer: why this action." },
        },
        required: ["action", "reason"],
        additionalProperties: false,
    },
};

/** Whether this viewer can confirm a proposal here, from Manage's answer about them. */
export type ProposalAccess = "operator" | "viewer" | "copy" | "checking";

/** What the dock knows of Manage when Copilot proposes: the viewer's access, and the control's targets (T5 only while it's on). */
export interface ActionAccess {
    access: ProposalAccess;
    targets?: readonly string[];
}

/** The viewer's access, from the app's Manage state; without the app's shell (no Manage at all), copy mode. */
export function proposalAccessOf(manage: { mode: "run" | "copy"; canRun: boolean; checking?: boolean } | null | undefined): ProposalAccess {
    if (!manage) return "copy";
    if (manage.checking) return "checking";
    if (manage.mode === "copy") return "copy";
    return manage.canRun ? "operator" : "viewer";
}

// What the tool tells Copilot: fixed sentences, which name no incident, no target list, and no limit of an incident.
export const PROPOSAL_REFUSED = "Nothing is on screen: the session control can't take that as asked. Tell the viewer they can set it up on Manage, in this app.";
export const INCIDENT_NOT_NAMED =
    "Nothing is on screen: an incident runs only when the viewer names it in their own question. Ask them which incident to run, in their own words; don't suggest names.";
export const ONE_PER_ANSWER = "Nothing more is on screen: one proposal per answer, and this answer has one.";
export const TOO_MANY_CALLS = "Nothing is on screen: propose_action was called too often in this answer. Write your answer without another proposal.";
export const UNKNOWN_FIELD = "Nothing is on screen: propose_action takes only action, durationMinutes, scenario, target, intensity, targets, and reason.";
export const NO_REASON = "Nothing is on screen: give reason, one sentence for the viewer saying why this action.";

/** What Copilot is told once the card is on screen, by the viewer's access. It never names the viewer. */
export function proposalAnswer(access: ProposalAccess): string {
    const nothing = "Nothing has been sent; don't say it was sent, started, or done.";
    switch (access) {
        case "operator":
            return `The proposal is on screen. This viewer is one of the demo's operators: they review it, and select Confirm in the app's own dialog if they want it. ${nothing}`;
        case "viewer":
            return `The proposal is on screen, but this viewer isn't one of the demo's operators, so they can't send it. In your answer, tell them how an operator would: Review and confirm on this card, or Manage in this app, or the request pasted into NB_DatabaseHub_Control and Run all. ${nothing}`;
        case "copy":
            return `The proposal is on screen. This app can't send actions here, so the card copies the request for NB_DatabaseHub_Control, where an operator selects Run all. ${nothing}`;
        default:
            return `The proposal is on screen; the app is still checking whether this viewer can send it. ${nothing}`;
    }
}

/** Plain text from Copilot: one line, no control characters, at most `max` characters. */
function plain(value: unknown, max: number): string {
    if (typeof value !== "string") return "";
    return value
        .replace(/[\p{Cc}\p{Cf}]/gu, " ")
        .replace(/\s+/g, " ")
        .trim()
        .slice(0, max);
}

const SMALL_WORDS = new Set(["a", "an", "and", "the", "of", "to", "in", "on", "too"]);

/** A word as both sides are compared: lowercase letters and digits, accents dropped, a plural's s dropped. */
function stem(word: string): string {
    return word.length > 3 && word.endsWith("s") && !word.endsWith("ss") ? word.slice(0, -1) : word;
}

function wordsOf(text: string): string[] {
    return text
        .normalize("NFKD")
        .replace(/\p{M}/gu, "")
        .toLowerCase()
        .split(/[^a-z0-9]+/)
        .filter(Boolean)
        .map(stem);
}

/**
 * The incidents the viewer's own words name: every word of an incident's ID, or of its title (its small words aside), or
 * "baseline" for the healthy baseline. Only the viewer's text counts, never a tool's result or Copilot's text.
 */
export function incidentsNamed(viewerText: string): ScenarioInfo[] {
    const said = new Set(wordsOf(viewerText));
    const all = (words: string[]) => words.length > 0 && words.every((w) => said.has(w));
    return SCENARIOS.filter((s) => all(wordsOf(s.id)) || all(wordsOf(s.title).filter((w) => !SMALL_WORDS.has(w))) || (s.id === "healthy-baseline" && said.has("baseline")));
}

/** The incident a run proposes: the one the viewer named, or, when they named several, the one of them Copilot's name picks. */
function incidentFor(viewerText: string, scenario: string): ScenarioInfo | null {
    const named = incidentsNamed(viewerText);
    if (named.length === 1) return named[0];
    if (named.length === 0 || !scenario) return null;
    const picked = new Set(wordsOf(scenario));
    const chosen = named.filter((s) => wordsOf(s.id).every((w) => picked.has(w)));
    return chosen.length === 1 ? chosen[0] : null;
}

const isInt = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v);

export type ProposalCheck = { ok: true; request: ControlRequest; reason: string } | { ok: false; text: string };

/**
 * Checks a propose_action call and builds the request from checked values only: the action, the catalog's own ID for an
 * incident (never Copilot's text), a target from the list, and whole numbers, with every default filled in, so the card
 * shows exactly what would be sent. Copilot's reason never enters the request.
 */
export function checkProposal(input: unknown, ctx: { viewerText: string; targets?: readonly string[] }): ProposalCheck {
    if (!input || typeof input !== "object" || Array.isArray(input)) return { ok: false, text: PROPOSAL_REFUSED };
    const r = input as Record<string, unknown>;
    if (Object.keys(r).some((k) => !FIELDS.has(k))) return { ok: false, text: UNKNOWN_FIELD };
    const action = r.action as ControlAction;
    if (!ACTIONS.includes(action)) return { ok: false, text: PROPOSAL_REFUSED };
    const reason = plain(r.reason, REASON_MAX);
    if (!reason) return { ok: false, text: NO_REASON };
    const minutes = r.durationMinutes;
    if (minutes !== undefined && !isInt(minutes)) return { ok: false, text: PROPOSAL_REFUSED };
    let request: ControlRequest;
    switch (action) {
        case "session":
            request = { action, durationMinutes: (minutes as number | undefined) ?? SESSION_MINUTES.default };
            break;
        case "run": {
            const scenario = incidentFor(ctx.viewerText, plain(r.scenario, SCENARIO_MAX));
            if (!scenario) return { ok: false, text: INCIDENT_NOT_NAMED };
            const target = TARGETS.find((t) => t === r.target);
            if (!target) return { ok: false, text: PROPOSAL_REFUSED };
            if (r.intensity !== undefined && (!isInt(r.intensity) || r.intensity < 1 || r.intensity > 10)) return { ok: false, text: PROPOSAL_REFUSED };
            request = { action, scenario: scenario.id, target, durationMinutes: (minutes as number | undefined) ?? runMinutes(scenario).default, ...(r.intensity !== undefined ? { intensity: r.intensity as number } : {}) };
            // An incident's own limits would describe the catalog: a run that's out of them gets the fixed refusal.
            return validateRequest(request, ctx.targets) ? { ok: false, text: PROPOSAL_REFUSED } : { ok: true, request, reason };
        }
        case "reset": {
            const targets = r.targets ?? [];
            if (!Array.isArray(targets) || targets.some((t) => !TARGETS.includes(t as FilterTarget))) return { ok: false, text: PROPOSAL_REFUSED };
            request = { action, targets: [...new Set(targets as FilterTarget[])] };
            break;
        }
        default:
            request = { action: "stop" };
    }
    // A session's minutes and a reset's targets aren't the catalog: their reasons can go back as they are.
    const problem = validateRequest(request, ctx.targets);
    return problem ? { ok: false, text: `Nothing is on screen: ${problem}` } : { ok: true, request, reason };
}

/** Labels for what a tool reads, for the card's "what Copilot read in this answer before proposing it". */
export function readLabelOf(tool: string): string | null {
    if (tool === "run_dax") return "query results from the history";
    if (tool === "estate_overview") return "Database Hub's live view (resource names and findings)";
    if (tool === "read_incident_log") return "the incident log (people's notes)";
    if (/^(find_incidents|triage_window|explain_)/.test(tool)) return "the root-cause evidence (statement text, error messages, and application, host, and login names)";
    return null;
}
