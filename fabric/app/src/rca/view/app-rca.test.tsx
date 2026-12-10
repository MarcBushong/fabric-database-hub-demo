import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import App from "@/App";
import { CopilotProvider } from "@/copilot/CopilotProvider";
import { createSourceClient, describeFailure, QueryFailure, type DataSource } from "@/data/query-client";
import { retryClock } from "@/data/retry";
import { QueryClientContext } from "@/data/use-query";
import { AuthContext, type AuthContextValue } from "@/hooks/auth.context";
import { setIncidentLogApi } from "@/lib/incident-log-client";
import type { AppRuntime } from "@/lib/runtime-config";
import { sampleRows } from "@/preview/sample-data";
import { sampleIncidentLog } from "@/preview/sample-log";
import { sampleRcaRows } from "@/preview/sample-rca";
import { AppThemeProvider } from "@/theme/AppThemeProvider";

// The review of 34a9732's test gap: the whole app, without the Incident RCA's tables and with them (ADR 0031's upgrade
// matrix): the presence check, the navigation, and the Root cause address; and a check that a throttled or failed read
// interrupted.

const ZERO = "00000000-0000-0000-0000-000000000000";
const runtime: AppRuntime = {
    apiUrl: "https://example.invalid/api",
    publishableKey: "pk-sample",
    workspaceId: ZERO,
    itemId: ZERO,
    portalUrl: "https://app.fabric.microsoft.com",
    resourceGroup: "rg-dbhub-sample",
    expectedAccount: "presenter@contoso.example",
    links: {},
} as AppRuntime;

const auth = {
    session: { isAuthenticated: true, user: { email: "presenter@contoso.example" } },
    isAuthenticated: true,
    isLoading: false,
    signIn: () => undefined,
    signOut: () => undefined,
    isSigningIn: false,
    signInError: null,
} as unknown as AuthContextValue;

/** The app on the preview's sample history, with or without the RCA tables in the model, at an address; the presence
 *  check fails with each of `presenceFailures` first, in order. */
function renderApp(hash: string, rcaTables: boolean, presenceFailures: Error[] = []) {
    window.location.hash = hash;
    const fetch = vi.fn<DataSource["fetch"]>(async (spec) => {
        if (spec.id === "rca-presence") {
            const failure = presenceFailures.shift();
            if (failure) throw failure;
            // Without the tables, Execute Queries refuses the presence query (live, 2026-11-21, on a model from before the
            // Incident RCA), as the history source reports it.
            if (!rcaTables) throw new QueryFailure(describeFailure("api", "Query (1, 32) Cannot find table '<oii>RCA Coverage</oii>'."), "api", "400");
        }
        return { rows: (rcaTables ? sampleRcaRows(spec) : null) ?? sampleRows(spec), requestId: "sample" };
    });
    const client = createSourceClient([{ provenance: "sample", answers: () => true, fetch }]);
    render(
        <AppThemeProvider initialChoice="light">
            <AuthContext.Provider value={auth}>
                <QueryClientContext.Provider value={client}>
                    <CopilotProvider>
                        <App runtime={runtime} provenance="sample" />
                    </CopilotProvider>
                </QueryClientContext.Provider>
            </AuthContext.Provider>
        </AppThemeProvider>,
    );
    return fetch;
}

// Power BI's answers to a fast reader (live, 2026-11-21, Final tests on dbhubra at cb224b28), as the history source
// reports them. The retries' waits pass at once here: what they wait for is src/data/retry.test.ts's.
const throttled = () => new QueryFailure(describeFailure("api", "You have exceeded the amount of requests allowed in the current time frame and further requests will fail. Retry in 60 seconds."), "api", "429");
const unavailable = () => new QueryFailure(describeFailure("api", "Service Unavailable"), "api", "503");
const realClock = { ...retryClock };
beforeEach(() => {
    retryClock.sleep = async () => undefined;
});

afterEach(() => {
    cleanup();
    window.location.hash = "";
    Object.assign(retryClock, realClock);
});

describe("the app with and without the Incident RCA's tables (ADR 0031)", () => {
    it("without them, asks once, leaves Root cause out of the navigation, and its address says no capture is recorded", async () => {
        const fetch = renderApp("#/rca", false);
        expect(await screen.findByText("No RCA capture is recorded yet", {}, { timeout: 10000 })).toBeInTheDocument();
        expect(fetch.mock.calls.filter(([spec]) => spec.id === "rca-presence")).toHaveLength(1);
        // No RCA table is queried past the presence check.
        expect(fetch.mock.calls.some(([spec]) => /'RCA /.test(spec.dax) && spec.id !== "rca-presence")).toBe(false);
        const nav = screen.getByRole("navigation", { name: "Pages" });
        expect(within(nav).getByRole("button", { name: /Overview/ })).toBeInTheDocument();
        expect(within(nav).queryByRole("button", { name: /Root cause/ })).toBeNull();
    }, 20000);

    it("with them, offers Root cause in the navigation", async () => {
        const fetch = renderApp("#/overview", true);
        const nav = await screen.findByRole("navigation", { name: "Pages" }, { timeout: 10000 });
        expect(await within(nav).findByRole("button", { name: /Root cause/ }, { timeout: 10000 })).toBeInTheDocument();
        await waitFor(() => expect(fetch.mock.calls.filter(([spec]) => spec.id === "rca-presence")).toHaveLength(1));
    }, 20000);

    // Wave 2's views (ADR 0030's amendment of 2026-12-09): the executive summary after Mission Control, Costs after Trends,
    // and the summary's incidents from the blind investigation of its session's minutes, on the preview's sample.
    it("lists the executive summary, the game, and Costs in the navigation, and investigates the session's minutes blind", async () => {
        renderApp("#/executive", true);
        const nav = await screen.findByRole("navigation", { name: "Pages" }, { timeout: 10000 });
        // Each button's name is its label, as text or, with the navigation folded, as its aria-label.
        const names = within(nav)
            .getAllByRole("button")
            .map((b) => b.getAttribute("aria-label") ?? b.textContent ?? "");
        const at = (label: string) => names.findIndex((n) => n.includes(label));
        expect(at("Mission Control")).toBeGreaterThanOrEqual(0);
        expect(at("Executive summary")).toBe(at("Mission Control") + 1);
        expect(at("Find the fault")).toBe(at("Session replay") + 1);
        expect(at("Costs")).toBe(at("Trends") + 1);
        expect(await screen.findByRole("heading", { level: 2, name: /The investigation found (no incident|\d+ incidents?) from the evidence alone/ }, { timeout: 20000 })).toBeInTheDocument();
    }, 30000);

    // Live, 2026-11-21: one throttled check made Root cause say that no RCA capture was recorded, on a model with 643 RCA
    // Sessions rows, until a reload.
    it("waits out a check that a 5xx and then a 429 failed, and shows the incidents, never that no capture is recorded", async () => {
        const fetch = renderApp("#/rca", true, [unavailable(), throttled()]);
        expect(await screen.findByRole("heading", { name: "Incidents the detector found" }, { timeout: 10000 })).toBeInTheDocument();
        expect(fetch.mock.calls.filter(([spec]) => spec.id === "rca-presence")).toHaveLength(3);
        expect(screen.queryByText("No RCA capture is recorded yet")).toBeNull();
        expect(within(screen.getByRole("navigation", { name: "Pages" })).getByRole("button", { name: /Root cause/ })).toBeInTheDocument();
    }, 20000);

    it("says the history couldn't be read when the check stays throttled, keeps Root cause reachable, and finds the tables on Try again", async () => {
        const fetch = renderApp("#/rca", true, [throttled(), throttled()]);
        expect(await screen.findByText("The history couldn't be read", {}, { timeout: 10000 })).toBeInTheDocument();
        expect(screen.getByText(/Retry in 60 seconds\. Try again in a minute: Power BI allows each viewer 120 queries a minute\.$/)).toBeInTheDocument();
        expect(screen.queryByText("No RCA capture is recorded yet")).toBeNull();
        const nav = screen.getByRole("navigation", { name: "Pages" });
        expect(within(nav).getByRole("button", { name: /Root cause/ })).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Try again" }));
        expect(await screen.findByRole("heading", { name: "Incidents the detector found" }, { timeout: 10000 })).toBeInTheDocument();
        expect(fetch.mock.calls.filter(([spec]) => spec.id === "rca-presence")).toHaveLength(3);
        expect(screen.queryByText("The history couldn't be read")).toBeNull();
        expect(within(nav).getByRole("button", { name: /Root cause/ })).toBeInTheDocument();
    }, 20000);
});

// ADR 0032: Log it, for an operator, on an incident the blind detector found, filled in from what it found only; and the
// entry that names it, on the same page.
describe("Root cause and the incident log", () => {
    afterEach(() => setIncidentLogApi(null));

    it("offers an operator Log it on a detected incident, filled in from what the detector found, then says it's in the log", async () => {
        const sample = sampleIncidentLog({ operator: true });
        const api = { ...sample, write: vi.fn(sample.write) };
        setIncidentLogApi(api);
        renderApp("#/rca", true);
        const logIt = await screen.findByRole("button", { name: "Log it" }, { timeout: 40000 });
        const title = screen.getAllByRole("heading", { level: 1 }).map((h) => h.textContent ?? "").find((t) => /^T\d/.test(t));
        expect(title).toMatch(/^T\d(-replica)?: /);
        fireEvent.click(logIt);
        const dialog = await screen.findByRole("dialog", { name: "Log this incident" });
        expect(within(dialog).getByRole("textbox", { name: /Title/ })).toHaveValue(title);
        fireEvent.click(within(dialog).getByRole("button", { name: "Create the entry" }));
        await waitFor(() => expect(api.write).toHaveBeenCalledTimes(1));
        const sent = api.write.mock.calls[0][0];
        // What the detector found, and nothing else: no owner, note, link, or session, and its times to the second.
        expect(Object.keys(sent)).toEqual(["set"]);
        expect(Object.keys(sent.set ?? {}).sort()).toEqual(["endedAt", "rcaKey", "startedAt", "status", "targets", "title"].filter((k) => k !== "endedAt" || sent.set?.endedAt !== undefined).sort());
        expect(sent.set).toMatchObject({ title, status: "open", targets: [title?.split(":")[0]], startedAt: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z$/), rcaKey: expect.stringMatching(/^T\d(-replica)?-[\w-]+-\d{8}T\d{6}Z$/) });
        expect(await screen.findByRole("button", { name: "In the log: Open" }, { timeout: 20000 })).toBeInTheDocument();
        expect(screen.queryByRole("button", { name: "Log it" })).toBeNull();
    }, 90000);

    it("offers a viewer no Log it, and the Incidents page offers it to no one", async () => {
        setIncidentLogApi(sampleIncidentLog({ operator: false }));
        renderApp("#/rca", true);
        expect(await screen.findByRole("heading", { name: "Incidents the detector found" }, { timeout: 40000 })).toBeInTheDocument();
        await waitFor(() => expect(screen.getAllByRole("heading", { level: 1 }).some((h) => /^T\d/.test(h.textContent ?? ""))).toBe(true), { timeout: 10000 });
        expect(screen.queryByRole("button", { name: "Log it" })).toBeNull();
        cleanup();
        setIncidentLogApi(sampleIncidentLog({ operator: true }));
        renderApp("#/incidents", true);
        expect(await screen.findByRole("navigation", { name: "Pages" }, { timeout: 10000 })).toBeInTheDocument();
        await waitFor(() => expect(screen.getAllByRole("heading", { level: 1 }).length).toBeGreaterThan(0));
        expect(screen.queryByRole("button", { name: "Log it" })).toBeNull();
    }, 90000);
});
