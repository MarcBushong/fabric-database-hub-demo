// What the app's first load needs of Copilot's proposals (ADR 0032): the viewer's access, and what each tool reads. The
// tool's checks (actions.ts) load with the chat's other modules, and the card with Manage's dialog when one is on screen.

/** A card stays confirmable for this long, while it's the conversation's latest, in the page where it appeared. */
export const PROPOSAL_TTL_MS = 15 * 60_000;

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

/** Labels for what a tool reads, for the card's "what Copilot read in this answer before proposing it". */
export function readLabelOf(tool: string): string | null {
    if (tool === "run_dax") return "query results from the history";
    if (tool === "estate_overview") return "Database Hub's live view (resource names and findings)";
    if (tool === "read_incident_log") return "the incident log (people's notes)";
    if (/^(find_incidents|triage_window|explain_)/.test(tool)) return "the root-cause evidence (statement text, error messages, and application, host, and login names)";
    return null;
}
