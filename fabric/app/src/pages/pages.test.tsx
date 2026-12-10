import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import EstatePage from "@/pages/EstatePage";
import FindingsPage from "@/pages/FindingsPage";
import IncidentLogPage from "@/pages/IncidentLogPage";
import IncidentsPage from "@/pages/IncidentsPage";
import LinksPage from "@/pages/LinksPage";
import ManagePage from "@/pages/ManagePage";
import OverviewPage from "@/pages/OverviewPage";
import PerformancePage from "@/pages/PerformancePage";
import ReadinessPage from "@/pages/ReadinessPage";
import TrendsPage from "@/pages/TrendsPage";
import type { ManageAccess } from "@/app-context";
import type { Proposal } from "@/copilot/conversation";
import { HOW_AN_OPERATOR_WOULD, ProposalCard } from "@/copilot/ProposalCard";
import { liveDataOf, type EstateAnswer, type EstateReader, type EstateView } from "@/data/live-estate";
import { LOG_MISSING, LogUnreachable, setIncidentLogApi, type IncidentLogApi, type LogReadAnswer } from "@/lib/incident-log-client";
import type { DeployedMigration } from "@/lib/runtime-config";
import { MarkdownView } from "@/mission/parts";
import { sampleIncidentLog } from "@/preview/sample-log";
import { sampleLiveAnswers } from "@/preview/sample-live";
import { FIXTURES, fakeQueryClient, renderWithApp } from "@/test/render";
import { readEstate as readEstateCore } from "../../rayfin/functions/src/estate-core";

/** A storage the test owns: newer Node versions put their own, empty localStorage in front of jsdom's. */
function memoryStorage(): Storage {
    const data = new Map<string, string>();
    return {
        get length() {
            return data.size;
        },
        clear: () => data.clear(),
        getItem: (key: string) => data.get(key) ?? null,
        key: (index: number) => [...data.keys()][index] ?? null,
        removeItem: (key: string) => void data.delete(key),
        setItem: (key: string, value: string) => void data.set(key, String(value)),
    };
}

beforeEach(() => {
    vi.stubGlobal("localStorage", memoryStorage());
});

afterEach(() => {
    vi.unstubAllGlobals();
});

/**
 * The app's own estate function (estate-core's readEstate) against a Database Hub that answers every route with one
 * status: 401 refuses the app's sign-in, with the answer it gave on 2026-11-19 (R924).
 */
function refusingDbHub(status = 401): EstateReader {
    const scope = { subscriptionId: "11111111-2222-3333-4444-555555555555", resourceGroups: ["rg-dbhub-demo"] };
    // Built at run time so secret scanners never see a token-shaped literal.
    const token = ["eyJ", "x".repeat(24)].join("");
    const refuse = () => Promise.resolve(new Response(JSON.stringify({ code: "Unauthorized", subCode: 1, message: "Authentication failed for all authenticators", httpStatusCode: status }), { status }));
    return (view) => readEstateCore(view, scope, token, refuse);
}

/** The sample's answers for every view but one, which the app's own function reads from routes that each answer with one status. */
function oneViewFailing(failing: EstateView, status: number): EstateReader {
    const sample = sampleLiveAnswers("2026-10-21T21:00:00.000Z");
    const dbHub = refusingDbHub(status);
    return (view, options) => (view === failing ? dbHub(view, options) : Promise.resolve(sample[view] as never));
}

/**
 * Security routes with no warnings, and an inventory whose T3 has public network access on: a security issue only the
 * inventory carries. The inventory answers, answers every route with a status, or is still being read.
 */
function onlyInventoryFlagsT3(inventory: "answers" | "reading" | number): EstateReader {
    const sample = sampleLiveAnswers("2026-10-21T21:00:00.000Z");
    const none = { warnings: [], warningCount: 0, complete: true };
    const security: EstateAnswer<"security"> = { ...sample.security, data: { authentication: { scope: "Azure SQL + Arc SQL Server", ...none }, auditing: { scope: "Azure SQL only", ...none }, customerManagedKeys: { scope: "Azure SQL only", ...none } } };
    const data = liveDataOf(sample.inventory);
    if (!data) throw new Error("The sample has an inventory.");
    const flagged: EstateAnswer<"inventory"> = { ...sample.inventory, data: { ...data, resources: data.resources.map((r) => (r.name === "ContosoCare" ? { ...r, issues: { ...r.issues, security: { ...r.issues?.security, hasPublicNetworkAccessIssue: true } } } : r)) } };
    const failing = typeof inventory === "number" ? refusingDbHub(inventory) : null;
    return (view, options) => {
        if (view === "security") return Promise.resolve(security as never);
        if (view !== "inventory") return Promise.resolve(sample[view] as never);
        if (inventory === "reading") return new Promise<never>(() => undefined);
        return failing ? failing(view, options) : Promise.resolve(flagged as never);
    };
}

const T2_SAVED: DeployedMigration = {
    resource: "arcsql01",
    readAt: "2026-11-19T22:10:00Z",
    enabled: true,
    uploadedAt: "2026-11-17T23:05:00Z",
    targets: { azureSqlDatabase: "NotReady", azureSqlManagedInstance: "Ready", azureSqlVirtualMachine: "Ready" },
    recommended: { azureSqlManagedInstance: "General Purpose, 4 vCores" },
};

describe("Overview", () => {
    it("says what needs attention: the tiles, each target's health, the incidents, and the findings", async () => {
        const { client } = renderWithApp(<OverviewPage />);
        expect(await screen.findByRole("heading", { level: 1, name: "Overview" })).toBeInTheDocument();
        const glance = screen.getByRole("region", { name: "At a glance" });
        expect(await within(glance).findByText("Targets needing attention")).toBeInTheDocument();
        expect(within(glance).getByText("Incident windows")).toBeInTheDocument();
        await waitFor(() => expect(screen.getByRole("button", { name: /^T3 · Azure SQL Database, Warning: open its details/ })).toBeInTheDocument());
        expect(screen.getByRole("button", { name: /^T4 · Azure Database for PostgreSQL, Warning: open its details/ })).toBeInTheDocument();
        expect(await screen.findByText("Buffer IO waits rose sharply")).toBeInTheDocument();
        expect(client.ran).toEqual(expect.arrayContaining(["estate-targets", "signals-per-bin", "findings-latest", "incident-windows", "readiness-summary", "scenario-runs", "postgres-series"]));
    });

    it("drills from a target's tile into the Estate page", async () => {
        const { navigate } = renderWithApp(<OverviewPage />);
        fireEvent.click(await screen.findByRole("button", { name: /^T3 · Azure SQL Database, Warning: open its details/ }));
        expect(navigate).toHaveBeenCalledWith("estate", { target: "T3" });
    });

    it("asks Copilot which databases need attention, with the rows and the DAX behind them", async () => {
        const { copilot } = renderWithApp(<OverviewPage />);
        // Every target's tile before asking, since Copilot gets the rows the tiles show: T5's comes with its own queries, which
        // can answer after T3's on a loaded machine (the flake of 2026-12-10).
        for (const target of ["T1", "T2", "T3", "T4", "T5"]) await screen.findByRole("button", { name: new RegExp(`^${target} · .+: open its details$`) });
        fireEvent.click(screen.getByRole("button", { name: "Which databases need attention this week, and why?" }));
        expect(copilot.ask).toHaveBeenCalledTimes(1);
        const ctx = vi.mocked(copilot.ask).mock.calls[0][0];
        expect(ctx).toMatchObject({ prompt: "Which databases need attention this week, and why?", page: "overview", visualId: "overview.attention", source: "history" });
        expect(ctx.rows?.map((r) => r.target)).toEqual(["T1", "T2", "T3", "T4", "T5"]);
        expect(ctx.dax).toMatch(/^\/\/ Estate: key signals per target\nEVALUATE/);
        expect(ctx.asOf).toBe("2026-10-21T20:30:00.000Z");
    });

    it("shows what Database Hub says right now, live, and opens its security checks", async () => {
        const { navigate } = renderWithApp(<OverviewPage />, { live: "sample" });
        const live = await screen.findByRole("region", { name: "Live now" });
        await waitFor(() => expect(within(live).getByRole("button", { name: /^Resources in Database Hub: 6\./ })).toBeInTheDocument());
        expect(within(live).getByText("Live · as of 21 Oct 21:00 UTC")).toBeInTheDocument();
        expect(within(live).getByRole("button", { name: /^Cosmos DB, last 24 hours: 100(\.0)? ?%\./ })).toBeInTheDocument();
        fireEvent.click(within(live).getByRole("button", { name: /^Security warnings: 2\./ }));
        expect(navigate).toHaveBeenCalledWith("findings", { category: "security" });
    });

    it("writes Live now's Cosmos DB peak and lowest availability just under 100 % as they are, beside its Pass (2026-11-21)", async () => {
        const sample = sampleLiveAnswers("2026-10-21T21:00:00.000Z");
        const data = liveDataOf(sample.health);
        if (!data?.cosmosDb) throw new Error("The sample has Cosmos DB's health.");
        const health = { ...sample.health, data: { ...data, cosmosDb: { ...data.cosmosDb, maximumNormalizedRu: 99.96, minimumServiceAvailability: 99.996 } } };
        renderWithApp(<OverviewPage />, { live: (view) => Promise.resolve((view === "health" ? health : sample[view]) as never) });
        const live = await screen.findByRole("region", { name: "Live now" });
        await waitFor(() => expect(within(live).getByRole("button", { name: /^Cosmos DB, last 24 hours: 99\.96 %\./ })).toBeInTheDocument());
        expect(within(live).getByText("peak normalized RU · lowest availability 99.996 %")).toBeInTheDocument();
    });

    it("says in one line when nothing is read live, with a neutral badge and one period per sentence", async () => {
        renderWithApp(<OverviewPage />);
        const line = await screen.findByText(/^The live estate function isn't deployed in this app\. Every page shows the history; Database Hub has the live view\.$/);
        expect(line.textContent).not.toMatch(/\.\./);
        expect(within(line).getByText("Live · unavailable")).toHaveClass("provenance-off");
        expect(screen.queryByText(/^Live$/)).not.toBeInTheDocument();
    });

    it("hides the live section when the function has no scope, and Live views names the fix, never a route's reason", async () => {
        const reason = "The estate function has no scope: deploy the app with scripts/configure-fabric-app.ps1.";
        const noScope: EstateReader = (view) => Promise.resolve({ view, source: [], scope: { subscriptionId: "", resourceGroups: [] }, data: {}, errors: ["a route's own reason, for the log"], at: "2026-10-21T21:00:00.000Z", unavailable: reason });
        renderWithApp(<OverviewPage />, { live: noScope });
        expect(await screen.findByRole("region", { name: "At a glance" })).toBeInTheDocument();
        await waitFor(() => expect(screen.queryByRole("region", { name: "Live now" })).not.toBeInTheDocument());
        expect(screen.queryByText(/Live · unavailable/)).not.toBeInTheDocument();
        cleanup();
        renderWithApp(<LinksPage />, { live: noScope });
        expect(await screen.findByText("The estate function has no scope: deploy the app with scripts/configure-fabric-app.ps1. The app shows the history.")).toBeInTheDocument();
        expect(document.body.textContent).not.toContain("for the log");
    });

    it("hides the live section while Database Hub refuses the app, from the first render once that's known, and brings it back by itself (R924)", async () => {
        const reading: EstateReader = () => new Promise<never>(() => undefined);
        renderWithApp(<OverviewPage />, { live: refusingDbHub() });
        expect(await screen.findByRole("region", { name: "At a glance" })).toBeInTheDocument();
        // The first read in this browser: Live now reads, then goes when Database Hub refuses the app. The history stays.
        await waitFor(() => expect(screen.queryByRole("region", { name: "Live now" })).not.toBeInTheDocument());
        expect(screen.queryByText(/Live · unavailable/)).not.toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/401|Unauthorized|authenticators|HTTP|isn't available/);
        cleanup();
        // The next open hides it from the first render, while its read still runs: no live section that reads, then goes.
        renderWithApp(<OverviewPage />, { live: reading });
        expect(await screen.findByRole("region", { name: "At a glance" })).toBeInTheDocument();
        expect(screen.queryByRole("region", { name: "Live now" })).not.toBeInTheDocument();
        cleanup();
        // Database Hub answers the app again: Live now is back by itself, and the next open reads it as before.
        renderWithApp(<OverviewPage />, { live: "sample" });
        const live = await screen.findByRole("region", { name: "Live now" });
        await waitFor(() => expect(within(live).getByRole("button", { name: /^Resources in Database Hub: 6\./ })).toBeInTheDocument());
        cleanup();
        renderWithApp(<OverviewPage />, { live: reading });
        expect(await screen.findByRole("region", { name: "Live now" })).toBeInTheDocument();
    });

    it("says in plain words when Database Hub didn't answer just now, never the error (R924)", async () => {
        renderWithApp(<OverviewPage />, { live: refusingDbHub(503) });
        const line = await screen.findByText(/^Database Hub's live view didn't answer the app just now\. Every page shows the history; Database Hub has the live view\.$/);
        expect(within(line).getByText("Live · unavailable")).toHaveClass("provenance-off");
        expect(document.body.textContent).not.toMatch(/503|Unauthorized|HTTP/);
        cleanup();
        // One view refused, the others not answering just now: Database Hub doesn't refuse the app as a whole, so the line stays.
        const mixed = refusingDbHub(503);
        const refusedSecurity = refusingDbHub(403);
        renderWithApp(<OverviewPage />, { live: (view, options) => (view === "security" ? refusedSecurity(view, options) : mixed(view, options)) });
        expect(await screen.findByText(/^Database Hub's live view didn't answer the app just now\. Every page shows the history/)).toBeInTheDocument();
    });

    it("shows a view that came back without data as not read, never as zero, and counts its routes as partial, in both directions (R924)", async () => {
        const { copilot } = renderWithApp(<OverviewPage />, { live: oneViewFailing("security", 403) });
        const live = await screen.findByRole("region", { name: "Live now" });
        const tile = within(live).getByRole("button", { name: /^Security warnings: \u2013\./ });
        await waitFor(() => expect(within(tile).getByText("Not available to the app")).toBeInTheDocument());
        expect(tile.closest(".kpi")).not.toHaveClass("kpi-pass");
        expect(within(live).queryByText("Authentication, auditing, and keys pass")).not.toBeInTheDocument();
        expect(within(live).getByText("Partial: 3 of 7 Database Hub calls didn't answer")).toBeInTheDocument();
        await waitFor(() => expect(within(live).getByRole("button", { name: /^Resources in Database Hub: 6\./ })).toBeInTheDocument());
        fireEvent.click(within(live).getByRole("button", { name: "Ask Copilot" }));
        const rows = vi.mocked(copilot.ask).mock.calls[0][0].rows ?? [];
        expect(rows.find((r) => r.signal === "Security warnings")).toEqual({ signal: "Security warnings", value: null, detail: "Not available to the app" });
        cleanup();
        // The other way: inventory doesn't answer while security does. Its tile says so instead of reading forever.
        renderWithApp(<OverviewPage />, { live: oneViewFailing("inventory", 503) });
        const again = await screen.findByRole("region", { name: "Live now" });
        const resources = within(again).getByRole("button", { name: /^Resources in Database Hub: \u2013\./ });
        await waitFor(() => expect(within(resources).getByText("Didn't answer just now")).toBeInTheDocument());
        expect(within(again).getByText("Partial: 1 of 7 Database Hub calls didn't answer")).toBeInTheDocument();
        expect(within(again).getByRole("button", { name: /^Security warnings: 2\./ })).toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/HTTP|503|403|Unauthorized/);
    });

    it("counts the resources' own security issues with the warnings, and calls the count partial until the inventory answers, on both pages (R924)", async () => {
        // Both answer: T3's public network access, which only the inventory carries, makes the count 1.
        renderWithApp(<OverviewPage />, { live: onlyInventoryFlagsT3("answers") });
        const live = await screen.findByRole("region", { name: "Live now" });
        await waitFor(() => expect(within(live).getByRole("button", { name: /^Security warnings: 1\./ })).toBeInTheDocument());
        cleanup();
        // The inventory doesn't answer: the warnings' zero isn't a pass, and Copilot gets no total.
        const { copilot } = renderWithApp(<OverviewPage />, { live: onlyInventoryFlagsT3(503) });
        const again = await screen.findByRole("region", { name: "Live now" });
        const tile = await within(again).findByRole("button", { name: /^Security warnings: 0\./ });
        await waitFor(() => expect(within(tile).getByText("Partial: the resources' own security checks didn't answer")).toBeInTheDocument());
        expect(tile.closest(".kpi")).not.toHaveClass("kpi-pass");
        expect(within(again).queryByText("Authentication, auditing, and keys pass")).not.toBeInTheDocument();
        fireEvent.click(within(again).getByRole("button", { name: "Ask Copilot" }));
        expect(vi.mocked(copilot.ask).mock.calls[0][0].rows?.find((r) => r.signal === "Security warnings")).toEqual({ signal: "Security warnings", value: null, detail: "Partial: the resources' own security checks didn't answer; 0 from the authentication, auditing, and key checks" });
        cleanup();
        // A cold open where the warnings answer first: partial while the inventory is still being read, on both pages.
        renderWithApp(<OverviewPage />, { live: onlyInventoryFlagsT3("reading") });
        const cold = await screen.findByRole("region", { name: "Live now" });
        const coldTile = await within(cold).findByRole("button", { name: /^Security warnings: 0\./ });
        expect(within(coldTile).getByText("Partial: the resources' own security checks are still being read")).toBeInTheDocument();
        expect(coldTile.closest(".kpi")).not.toHaveClass("kpi-pass");
        cleanup();
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: onlyInventoryFlagsT3("reading") });
        const kpi = await screen.findByRole("button", { name: /^Security · live: 0\./ });
        expect(within(kpi).getByText(/; partial: part of Database Hub is still being read$/)).toBeInTheDocument();
        expect(kpi.closest(".kpi")).not.toHaveClass("kpi-pass");
    });

    it("reads health as the function passes it: a count it leaves out is zero, and Cosmos DB shows without an account count", async () => {
        const sample = sampleLiveAnswers("2026-10-21T21:00:00.000Z");
        const health = liveDataOf(sample.health);
        if (!health?.microsoftSql || !health.postgreSql) throw new Error("The sample has SQL and PostgreSQL health.");
        const partial: EstateAnswer<"health"> = {
            ...sample.health,
            data: { ...health, microsoftSql: { ...health.microsoftSql, highUsage: { cpu: 2 } }, postgreSql: { ...health.postgreSql, highUsage: {} }, cosmosDb: { ...health.cosmosDb, totalAccounts: null } },
        };
        const reader: EstateReader = (view) => Promise.resolve((view === "health" ? partial : sample[view]) as never);
        renderWithApp(<OverviewPage />, { live: reader });
        const live = await screen.findByRole("region", { name: "Live now" });
        const high = await within(live).findByRole("button", { name: /^High usage, last 24 hours: 2\./ });
        expect(within(high).getByText("SQL: CPU 2")).toBeInTheDocument();
        expect(within(live).getByRole("button", { name: /^Cosmos DB, last 24 hours: 100(\.0)? ?%\./ })).toBeInTheDocument();
    });

    it("on the first run, says the one action that fills it: Run all in NB_DatabaseHub_Control", async () => {
        renderWithApp(<OverviewPage />, { client: fakeQueryClient({ "history-meta": [] }), metaEmpty: true });
        expect(await screen.findByText("No history yet")).toBeInTheDocument();
        expect(screen.getByText(/Run all in/)).toHaveTextContent("Run all in NB_DatabaseHub_Control fills it");
        expect(screen.queryByRole("region", { name: "At a glance" })).not.toBeInTheDocument();
    });
});

describe("Estate", () => {
    it("lists every target with its engine, and opens one from the inventory", async () => {
        const { navigate } = renderWithApp(<EstatePage />);
        const grid = await screen.findByRole("table", { name: "Estate inventory" });
        await waitFor(() => expect(within(grid).getAllByRole("row").length).toBeGreaterThan(3));
        expect(within(grid).getByText("Azure SQL Database")).toBeInTheDocument();
        expect(within(grid).getByText("azuresql01-test01/ContosoCare")).toBeInTheDocument();
        expect(within(grid).getByText("pgreplica01-test01")).toBeInTheDocument();
        fireEvent.click(within(grid).getByRole("row", { name: "Open T3" }));
        expect(navigate).toHaveBeenCalledWith("estate", { target: "T3" });
    });

    it("drills into a SQL target: its numbers, its CPU with incident bands, and Ask why on the peak", async () => {
        const { copilot } = renderWithApp(<EstatePage />, { view: { page: "estate", target: "T3" } });
        expect(await screen.findByRole("heading", { level: 1, name: "T3 · Azure SQL Database" })).toBeInTheDocument();
        expect(screen.getByRole("navigation", { name: "Where you are" })).toHaveTextContent("Estate");
        const cpu = await screen.findByRole("region", { name: "CPU" });
        await waitFor(() => expect(cpu.querySelector("path.chart-line")?.getAttribute("d") ?? "").toMatch(/^M[\d.]+,[\d.]+/));
        fireEvent.click(await screen.findByRole("button", { name: "Ask why" }));
        const ctx = vi.mocked(copilot.ask).mock.calls[0][0];
        expect(ctx.prompt).toMatch(/^Why did T3's CPU reach 120\.0 % at 21 Oct 10:00 UTC when its median/);
        expect(ctx.anomaly).toMatchObject({ metric: "CPU", target: "T3", unit: "%" });
    });

    it("shows on T2's page whether it's ready to migrate, live; other targets have no migration card", async () => {
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T2" }, live: "sample" });
        const card = await screen.findByRole("region", { name: "Ready to migrate: arcsql01" });
        expect(within(card).getByText(/^Ready for Azure SQL Managed Instance and SQL Server on Azure Virtual Machines; not ready for Azure SQL Database\.$/)).toBeInTheDocument();
        cleanup();
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T1" }, live: "sample" });
        expect(await screen.findByRole("heading", { level: 1, name: /^T1 · / })).toBeInTheDocument();
        expect(screen.queryByRole("region", { name: /migrat/i })).not.toBeInTheDocument();
    });

    it("shows T4 and its read replica from the latest PostgreSQL capture", async () => {
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T4" } });
        expect(await screen.findByRole("heading", { level: 1, name: "T4 · Azure Database for PostgreSQL" })).toBeInTheDocument();
        const glance = await screen.findByRole("region", { name: "T4 at a glance" });
        await waitFor(() => expect(within(glance).getByText("241 s")).toBeInTheDocument());
        expect(within(glance).getByText("pgreplica01-test01")).toBeInTheDocument();
        expect(within(glance).getAllByText("Standard_D4ds_v5")).toHaveLength(2);
        const found = screen.getByRole("region", { name: "What the notebook found" });
        expect(within(found).getAllByRole("listitem")).toHaveLength(4);
    });

    it("grades T4's connections against the slots clients can use, and says what its failed connections leave out (F34)", async () => {
        // As live (2026-11-21): the surge's connections at 37, at the limit, and Azure Monitor's failed connections at 0.
        const pg = FIXTURES["postgres-series"].map((r) => (r.Metric === "active_connections" && r.TargetKey === "T4" && r.Value === 34 ? { ...r, Value: 37 } : r.Metric === "connections_failed" ? { ...r, Value: 0 } : r));
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T4" }, client: fakeQueryClient({ "postgres-series": pg }) });
        const glance = await screen.findByRole("region", { name: "T4 at a glance" });
        await waitFor(() => expect(within(glance).getByText("37")).toBeInTheDocument());
        expect(within(glance).getByText("37").closest(".kpi")).toHaveClass("kpi-warning");
        expect(within(glance).getByText("Connections, peak")).toBeInTheDocument();
        // No tile grades failed connections: at 0, it read as a Pass while every attempt past the limit was refused.
        expect(within(glance).queryByText("Failed connections")).not.toBeInTheDocument();
        const chart = screen.getByRole("region", { name: "Connections" });
        expect(within(chart).getByText(/^T4's active connections peaked at 37 at .+, at or above the 35 slots clients can use\. Azure Monitor counted 0 failed connections on T4, which leave out a client refused at the connection limit\.$/)).toBeInTheDocument();
        expect(within(chart).getByText(/35 or more on T4 is a warning: the 35 slots clients can use \(max_connections 50, less 15 reserved\)\. At the limit, PostgreSQL refuses a new client \(too many connections\), and Azure Monitor's failed connections don't count that refusal\.$/)).toBeInTheDocument();
        await waitFor(() => expect(within(chart).getByText("35: the slots clients can use")).toBeInTheDocument());
    });

    it("shows T5's normalized RU with its throttling episode, its 429s, and its recovery, and asks why it hit 100 %", async () => {
        const { copilot, client } = renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" } });
        expect(await screen.findByRole("heading", { level: 1, name: "T5 · Azure Cosmos DB" })).toBeInTheDocument();
        const glance = await screen.findByRole("region", { name: "T5 at a glance" });
        await waitFor(() => expect(within(glance).getByText("cosmos01-test01")).toBeInTheDocument());
        expect(within(glance).getByText("1,560")).toBeInTheDocument();
        expect(within(glance).getByText(/^20\.2 % of 7,710 requests$/)).toBeInTheDocument();
        expect(within(glance).getByText("Recovered")).toBeInTheDocument();
        expect(within(glance).getByText(/400 RU\/s provisioned/)).toBeInTheDocument();
        const chart = screen.getByRole("region", { name: "Normalized RU, and when it throttled" });
        await waitFor(() => expect(chart.querySelectorAll(".chart-band rect")).toHaveLength(1));
        fireEvent.click(within(glance).getByRole("button", { name: "Ask why" }));
        expect(vi.mocked(copilot.ask).mock.calls[0][0].anomaly).toMatchObject({ metric: "Normalized RU consumption", target: "T5", value: 100, unit: "%" });
        expect(client.ran).toEqual(expect.arrayContaining(["cosmos-series", "cosmos-findings"]));
    });

    it("says when T5's window holds saves at different intervals, and shows its totals per minute (F35)", async () => {
        const save = (capturedAt: string, windowStart: string, windowEnd: string) => (bucket: string, metric: string, value: number) => ({
            Bucket: `2026-11-21T${bucket}:00`,
            TargetKey: "T5",
            ResourceName: "cosmos01-test01",
            Metric: metric,
            Value: value,
            WindowStart: windowStart,
            WindowEnd: windowEnd,
            CapturedAt: capturedAt,
        });
        const day = save("2026-11-21T21:33:44", "2026-11-20T21:26:00", "2026-11-21T21:26:00");
        const session = save("2026-11-21T17:09:30", "2026-11-21T15:15:00", "2026-11-21T15:17:00");
        const rows = [
            ...["11:30", "11:45"].flatMap((b) => [day(b, "NormalizedRUConsumption", 11), day(b, "TotalRequests", 300), day(b, "ThrottledRequests", 0)]),
            ...["15:15", "15:16"].flatMap((b) => [session(b, "NormalizedRUConsumption", 4), session(b, "TotalRequests", 60), session(b, "ThrottledRequests", 0)]),
        ];
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" }, client: fakeQueryClient({ "cosmos-series": rows }) });
        await waitFor(() => expect(screen.getByText(/in 1- to 15-minute intervals, the latest capture's window, captured .+, with each interval from the finest save that has it\.$/)).toBeInTheDocument());
        const chart = screen.getByRole("region", { name: "Requests and 429s" });
        expect(within(chart).getByText(/The saves here have different intervals, so totals show per minute\.$/)).toBeInTheDocument();
    });

    it("never writes T5's throttled share as 0.0 % when a request was throttled", async () => {
        // 3 of the capture's 7,710 requests answered 429: 0.04 %, which one decimal alone writes as 0.0 %.
        const rows = FIXTURES["cosmos-series"].map((r) => (r.Metric === "ThrottledRequests" ? { ...r, Value: r.Bucket === "2026-11-13T17:02:00" ? 3 : 0 } : r));
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" }, client: fakeQueryClient({ "cosmos-series": rows }) });
        const glance = await screen.findByRole("region", { name: "T5 at a glance" });
        await waitFor(() => expect(within(glance).getByText("less than 0.1 % of 7,710 requests")).toBeInTheDocument());
    });

    it("writes T5's normalized RU peak just under 100 % as it is: the tile beside its Pass, the summary, and the chart's marker (2026-11-21)", async () => {
        // A peak of 99.96 % with no 429s, which one decimal alone writes as 100.0 %, the throttling line.
        const rows = FIXTURES["cosmos-series"].map((r) => (r.Metric === "NormalizedRUConsumption" ? { ...r, Value: Math.min(Number(r.Value), 99.96) } : r.Metric === "ThrottledRequests" ? { ...r, Value: 0 } : r));
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" }, client: fakeQueryClient({ "cosmos-series": rows }) });
        const glance = await screen.findByRole("region", { name: "T5 at a glance" });
        await waitFor(() => expect(within(glance).getByText("99.96 %")).toBeInTheDocument());
        const chart = screen.getByRole("region", { name: "Normalized RU, and when it throttled" });
        expect(within(chart).getByText(/^Normalized RU peaked at 99\.96 %;/)).toBeInTheDocument();
        await waitFor(() => expect(within(chart).getByText("peak 99.96 %")).toBeInTheDocument());
    });

    it("writes T5's lowest availability just under its 99.99 % line as it is, beside its Warning (2026-11-21)", async () => {
        // Two decimals alone write 99.989 % as 99.99 %, the line under which the tile warns.
        const rows = FIXTURES["cosmos-series"].map((r) => (r.Metric === "ServiceAvailability" ? { ...r, Value: 99.989 } : r));
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" }, client: fakeQueryClient({ "cosmos-series": rows }) });
        const glance = await screen.findByRole("region", { name: "T5 at a glance" });
        await waitFor(() => expect(within(glance).getByText("99.989 %")).toBeInTheDocument());
        expect(within(glance).getByText("99.989 %").closest(".kpi")).toHaveClass("kpi-warning");
    });

    it("writes a chart's peak just under its warning line as it is: the SQL and T4 CPU at 80 %, the replica's lag at 60 s (2026-11-21)", async () => {
        // One decimal alone writes 79.996 % as 80.0 % and 59.96 s as 60.0 s, the lines the charts draw.
        const sqlBins = FIXTURES["signals-per-bin"].map((r) => (r["Target Key"] === "T3" && r.Cpu === 120 ? { ...r, Cpu: 79.996 } : r));
        const { unmount } = renderWithApp(<EstatePage />, { view: { page: "estate", target: "T3" }, client: fakeQueryClient({ "signals-per-bin": sqlBins }) });
        const sqlCpu = await screen.findByRole("region", { name: "CPU" });
        expect(within(sqlCpu).getByText("CPU on T3; peak 79.996 %.")).toBeInTheDocument();
        await waitFor(() => expect(within(sqlCpu).getByText("peak 79.996 %")).toBeInTheDocument());
        unmount();
        const pg = FIXTURES["postgres-series"].map((r) => (r.Value === 241.4 ? { ...r, Value: 59.96 } : r.TargetKey === "T4" && r.Value === 91.3 ? { ...r, Value: 79.996 } : r));
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T4" }, client: fakeQueryClient({ "postgres-series": pg }) });
        const lag = await screen.findByRole("region", { name: "Read replica lag" });
        await waitFor(() => expect(within(lag).getByText("peak 59.96 s")).toBeInTheDocument());
        expect(within(screen.getByRole("region", { name: "CPU" })).getByText("T4's CPU peaked at 79.996 %.")).toBeInTheDocument();
    });

    it("explains T5's page without a capture, and leaves T5 out of the inventory when it has no history", async () => {
        const empty = { "cosmos-series": [], "cosmos-findings": [] };
        const { unmount } = renderWithApp(<EstatePage />, { view: { page: "estate", target: "T5" }, client: fakeQueryClient(empty) });
        expect(await screen.findByText("No Cosmos DB history yet")).toBeInTheDocument();
        unmount();
        renderWithApp(<EstatePage />, { client: fakeQueryClient(empty) });
        expect(await screen.findByText("No T5 history yet")).toBeInTheDocument();
        expect(screen.queryByRole("button", { name: /^T5 · Azure Cosmos DB/ })).not.toBeInTheDocument();
    });
    it("explains a PostgreSQL page without a capture yet", async () => {
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T4" }, client: fakeQueryClient({ "postgres-series": [], "postgres-findings": [] }) });
        expect(await screen.findByText("No PostgreSQL history yet")).toBeInTheDocument();
        expect(screen.getByText(/A session's end saves T4's and its read replica's Azure Monitor metrics/)).toBeInTheDocument();
    });
});

describe("Incidents", () => {
    it("selects the newest incident, compares it with its baseline, replays it, and shows the loop from signal to fix", async () => {
        const { client } = renderWithApp(<IncidentsPage />);
        expect(await screen.findByRole("heading", { name: "Replay: T3 IO pressure" })).toBeInTheDocument();
        expect(await screen.findByRole("button", { name: "Play" })).toBeInTheDocument();
        const loop = await screen.findByRole("list", { name: "The Database Agent loop" });
        expect(await within(loop).findByText("The plan regressed at 10:03 UTC; the run forced the last good plan through Query Store at 10:26 UTC, the documented response.")).toBeInTheDocument();
        expect(within(loop).getByText(/^T3's CPU fell from 84(\.0)? ?% before the response to 22(\.0)? ?% after it\.$/)).toBeInTheDocument();
        expect(within(loop).getByRole("link", { name: "The agent's issue in Database Hub" })).toHaveAttribute("target", "_blank");
        await waitFor(() => expect(client.ran).toEqual(expect.arrayContaining(["incident-windows", "replay-T3", "spotlight-T3", "scenario-runs", "agent-loop"])));
    });

    it("falls back to the session's message for the response before a beat's finding exists", async () => {
        renderWithApp(<IncidentsPage />, { client: fakeQueryClient({ "agent-loop": [] }) });
        const loop = await screen.findByRole("list", { name: "The Database Agent loop" });
        expect(await within(loop).findByText(/^Session abcd1234's Database Agent beat: the plan regresses at 10:03 UTC; the run's response forces the last good plan at 10:26 UTC\.$/)).toBeInTheDocument();
    });

    it("selects another incident from the timeline", async () => {
        const { setView } = renderWithApp(<IncidentsPage />);
        fireEvent.click(await screen.findByRole("button", { name: /^T2 IO pressure, 20 Oct 20:00 UTC/ }));
        expect(setView).toHaveBeenCalledWith({ incident: "detected:T2:io:1", replay: null });
    });

    it("says so when there is no incident", async () => {
        renderWithApp(<IncidentsPage />, { client: fakeQueryClient({ "incident-windows": [] }) });
        expect(await screen.findByText("No incident window in this period")).toBeInTheDocument();
    });
});

describe("Database Agent prompts", () => {
    const writeText = vi.fn(async (text: string) => {
        void text;
    });

    beforeEach(() => {
        writeText.mockClear();
        vi.stubGlobal("isSecureContext", true);
        Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    });

    afterEach(() => {
        Reflect.deleteProperty(navigator, "clipboard");
    });

    it("builds the selected window's prompts from its numbers, copies one, and opens Database Hub in a new tab", async () => {
        const { notify } = renderWithApp(<IncidentsPage />);
        const card = await screen.findByRole("region", { name: "Investigate with the Database Agent" });
        expect(
            await within(card).findByText(
                /^On T3 \(Azure SQL Database azuresql01-test01\/ContosoCare\) between 10:00 and 11:00 UTC on 2026-10-21, Buffer IO \(PAGEIOLATCH\) waits peaked at 60\.0 s per 15-minute bin and averaged about 6 times the baseline/,
            ),
        ).toBeInTheDocument();
        expect(within(card).getByText("Preview")).toBeInTheDocument();
        expect(within(card).getByText(/The agent proposes; you decide the response/)).toBeInTheDocument();
        expect(within(card).getByText(/Investigation only: this app never runs anything/)).toBeInTheDocument();

        fireEvent.click(within(card).getByRole("button", { name: "Copy prompt 1: What caused it" }));
        await waitFor(() => expect(notify).toHaveBeenCalledWith("Prompt copied: paste it into the Database Agent", "success"));
        expect(writeText).toHaveBeenCalledWith(expect.stringMatching(/^On T3 .+ Don't apply anything; propose only\.$/));
        for (const a of within(card).getAllByRole("link", { name: /open Database Hub/i })) {
            expect(a).toHaveAttribute("href", "https://app.fabric.microsoft.com/workloads/fdh/databaseHub");
            expect(a).toHaveAttribute("target", "_blank");
            expect(a).toHaveAttribute("rel", "noopener noreferrer");
        }
    });

    it("asks the in-app Copilot instead, with the prompt", async () => {
        const { copilot } = renderWithApp(<IncidentsPage />);
        const card = await screen.findByRole("region", { name: "Investigate with the Database Agent" });
        fireEvent.click(await within(card).findByRole("button", { name: "Ask Copilot prompt 1: What caused it" }));
        expect(vi.mocked(copilot.ask).mock.calls[0][0]).toMatchObject({ title: "What caused it", visualId: "incidents.agent", prompt: expect.stringMatching(/^On T3 /) });
    });

    it("switches to the Copilot CLI and VS Code fallback and remembers the choice", async () => {
        renderWithApp(<IncidentsPage />);
        const card = await screen.findByRole("region", { name: "Investigate with the Database Agent" });
        fireEvent.click(within(card).getByRole("button", { name: "Copilot CLI · VS Code" }));
        expect(await within(card).findByText(/^Using the telemetry agent instructions, write a KQL query on SqlServerStorageIO/)).toBeInTheDocument();
        expect(window.localStorage.getItem("dbhub-insights.agent-surface.v1")).toBe("skills");
    });
});

describe("Performance", () => {
    it("charts the chosen signal per target, the waits, the distribution, and the hours", async () => {
        renderWithApp(<PerformancePage />);
        expect(await screen.findByRole("heading", { name: "CPU per target" })).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Wait time" }));
        expect(await screen.findByRole("heading", { name: "Wait time per target" })).toBeInTheDocument();
        expect(screen.getByRole("table", { name: "Wait time by UTC hour of day and target" })).toBeInTheDocument();
        expect(await screen.findByRole("table", { name: "Wait time: distribution per target" })).toBeInTheDocument();
    });
});

describe("Findings", () => {
    it("files each finding under its category, and opens a category in the address", async () => {
        const { setView } = renderWithApp(<FindingsPage />);
        const grid = await screen.findByRole("table", { name: "Findings" });
        await waitFor(() => expect(within(grid).getByText("Auditing is off on arcsql01")).toBeInTheDocument());
        fireEvent.click(screen.getByRole("tab", { name: /^Security \(1\)/ }));
        expect(setView).toHaveBeenCalledWith({ category: "security" });
    });

    it("says why security isn't read live, links to Database Hub, and keeps the history's findings", async () => {
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" } });
        expect(await screen.findByText(/^The live estate function isn't deployed in this app\. The table below is the history's own findings\.$/)).toBeInTheDocument();
        const panel = screen.getByRole("region", { name: "Security posture, live from Database Hub" });
        expect(within(panel).getByRole("link", { name: "Open Database Hub, then Security" })).toHaveAttribute("target", "_blank");
        await waitFor(() => expect(within(screen.getByRole("table", { name: "Findings" })).getAllByRole("row")).toHaveLength(2));
    });

    it("reads security live: the Hub's warnings first, then its recommendations, without repeating a warning", async () => {
        const { copilot } = renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: "sample" });
        const grid = await screen.findByRole("table", { name: "Live security checks" });
        await waitFor(() => expect(within(grid).getAllByRole("row")).toHaveLength(6));
        const checks = within(grid).getAllByRole("row").slice(1).map((r) => r.textContent ?? "");
        expect(checks[0]).toMatch(/^Needs attention.*azuresql01-sample\/ContosoCare.*Auditing is disabled$/);
        expect(checks[1]).toMatch(/^Needs attention.*Customer-managed keys.*CMK is not configured for TDE protector$/);
        expect(checks.filter((c) => /ContosoCare.*No customer-managed key/.test(c))).toHaveLength(0);
        expect(checks.filter((c) => /^Recommended/.test(c))).toHaveLength(3);
        expect(screen.getByText("Live · as of 21 Oct 21:00 UTC")).toBeInTheDocument();
        expect(screen.getByRole("button", { name: /^Security · live: 2\./ })).toBeInTheDocument();
        fireEvent.click(within(screen.getByRole("region", { name: "Security posture, live from Database Hub" })).getByRole("button", { name: "Ask Copilot" }));
        const ctx = vi.mocked(copilot.ask).mock.calls[0][0];
        expect(ctx).toMatchObject({ source: "live", asOf: "2026-10-21T21:00:00.000Z", visualId: "findings.live.security", totalRows: 5 });
        expect(ctx.dax).toBeUndefined();
    });

    it("shows T2 ready to migrate, live, with its readiness per Azure SQL target, and never as a Database Hub issue (2026-11-18)", async () => {
        const { copilot } = renderWithApp(<FindingsPage />, { view: { page: "findings", category: "optimization" }, live: "sample" });
        const card = await screen.findByRole("region", { name: "Ready to migrate: arcsql01" });
        expect(within(card).getByText("Ready for Azure SQL Managed Instance and SQL Server on Azure Virtual Machines; not ready for Azure SQL Database.")).toBeInTheDocument();
        expect(within(card).getByRole("list", { name: "Readiness per Azure SQL target" }).textContent).toBe("ReadyAzure SQL Managed InstanceReadySQL Server on Azure Virtual MachinesNot readyAzure SQL DatabaseAsk why");
        expect(within(card).getByText(/assessed by Azure Arc every week; this assessment was uploaded 21 Oct 18:00 UTC/)).toBeInTheDocument();
        expect(within(card).getByText(/^A ready assessment isn't an issue, so Database Hub's issue lists don't show it\./)).toBeInTheDocument();
        expect(within(card).getByRole("link", { name: "arcsql01 in the Azure portal" })).toHaveAttribute("href", expect.stringMatching(/^https:\/\/portal\.azure\.com\/#@0{8}-0{4}-0{4}-0{4}-0{12}\/resource\/subscriptions\/.+\/sqlServerInstances\/arcsql01$/));
        fireEvent.click(within(card).getByRole("button", { name: "Ask Copilot" }));
        expect(vi.mocked(copilot.ask).mock.calls[0][0]).toMatchObject({ prompt: "Which of my servers can move to Azure, and to what?", source: "live", visualId: "migration.readiness", totalRows: 3 });
        fireEvent.click(within(card).getByRole("button", { name: "Ask why" }));
        expect(vi.mocked(copilot.ask).mock.calls[1][0].prompt).toMatch(/^Why isn't arcsql01 ready for Azure SQL Database, and what would make it ready\?/);
        // The optimization checks Database Hub raises: none on this estate, as live.
        expect(await screen.findByText("Database Hub flags nothing here")).toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/Optimization (view|issues?) (shows|lists) (T2|arcsql01)|migration assessment ready/i);
    });

    it("links T2's migration assessment in the Azure portal when Database Hub isn't read live, and names the path", async () => {
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "optimization" } });
        const panel = await screen.findByRole("region", { name: "T2's migration assessment" });
        expect(within(panel).getByText(/In the Azure portal, open arcsql01, then, under Migration, select Assessments\.$/)).toBeInTheDocument();
        expect(within(panel).getByText("Live · unavailable")).toHaveClass("provenance-off");
        expect(within(panel).getByRole("link", { name: "arcsql01 in the Azure portal" })).toHaveAttribute("rel", "noopener noreferrer");
        expect(screen.getByText(/^From the history, beside Database Hub's live view/)).toBeInTheDocument();
    });

    it("shows T2 ready to migrate from the assessment saved at deploy while Database Hub refuses the app, with its time and the portal, and no live line (R924)", async () => {
        const { copilot } = renderWithApp(<FindingsPage />, { view: { page: "findings", category: "optimization" }, live: refusingDbHub(), runtime: { t2Migration: T2_SAVED } });
        const card = await screen.findByRole("region", { name: "Ready to migrate: arcsql01" });
        expect(within(card).getByText("Ready for Azure SQL Managed Instance and SQL Server on Azure Virtual Machines; not ready for Azure SQL Database.")).toBeInTheDocument();
        expect(within(card).getByText(/^Arc-enabled SQL Server \(T2\), assessed by Azure Arc every week; this assessment was uploaded 17 Nov 23:05 UTC\. Read from Azure when the app was deployed, as of 19 Nov 22:10 UTC\.$/)).toBeInTheDocument();
        expect(within(card).getByRole("list", { name: "Readiness per Azure SQL target" }).textContent).toBe("ReadyAzure SQL Managed InstanceGeneral Purpose, 4 vCoresReadySQL Server on Azure Virtual MachinesNot readyAzure SQL DatabaseAsk why");
        expect(within(card).getByText(/^Saved at deploy/)).toBeInTheDocument();
        expect(within(card).getByRole("link", { name: "arcsql01 in the Azure portal" })).toHaveAttribute("target", "_blank");
        // No live line and no live section: the optimization checks' panel goes once Database Hub refuses the app.
        await waitFor(() => expect(screen.queryByRole("region", { name: "Optimization, live from Database Hub" })).not.toBeInTheDocument());
        expect(within(card).queryByText(/Live · unavailable|isn't available/)).not.toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/401|Unauthorized|authenticators|HTTP|Live · unavailable/);
        fireEvent.click(within(card).getByRole("button", { name: "Ask Copilot" }));
        expect(vi.mocked(copilot.ask).mock.calls[0][0]).toMatchObject({ source: "history", asOf: "2026-11-19T22:10:00Z", visualId: "migration.readiness", totalRows: 3 });
        fireEvent.click(within(card).getByRole("button", { name: "Ask why" }));
        expect(vi.mocked(copilot.ask).mock.calls[1][0]).toMatchObject({ source: "history", asOf: "2026-11-19T22:10:00Z" });
        cleanup();
        // Once that's known, the next open shows the saved readiness at once, while its read still runs.
        renderWithApp(<EstatePage />, { view: { page: "estate", target: "T2" }, live: () => new Promise<never>(() => undefined), runtime: { t2Migration: T2_SAVED } });
        expect(await screen.findByRole("region", { name: "Ready to migrate: arcsql01" })).toBeInTheDocument();
    });

    it("hides the live sections while Database Hub refuses the app, keeps the history's findings, and names T2's portal path without a live line (R924)", async () => {
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: refusingDbHub() });
        await waitFor(() => expect(within(screen.getByRole("table", { name: "Findings" })).getAllByRole("row")).toHaveLength(2));
        await waitFor(() => expect(screen.queryByRole("region", { name: "Security posture, live from Database Hub" })).not.toBeInTheDocument());
        expect(screen.getByText("The latest capture of each finding in the period. Sort, filter, and export.")).toBeInTheDocument();
        expect(screen.queryByText(/Live · unavailable|beside Database Hub's live view/)).not.toBeInTheDocument();
        cleanup();
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "optimization" }, live: refusingDbHub() });
        const panel = await screen.findByRole("region", { name: "T2's migration assessment" });
        expect(within(panel).getByText("In the Azure portal, open arcsql01, then, under Migration, select Assessments.")).toBeInTheDocument();
        expect(within(panel).getByRole("link", { name: "arcsql01 in the Azure portal" })).toHaveAttribute("rel", "noopener noreferrer");
        expect(screen.queryByRole("region", { name: "Optimization, live from Database Hub" })).not.toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/Live · unavailable|isn't available/);
    });

    it("names a partial live answer's routes that didn't answer, never their errors (R924)", async () => {
        const sample = sampleLiveAnswers("2026-10-21T21:00:00.000Z");
        const partial: EstateAnswer<"security"> = { ...sample.security, errors: ['GET /cmk/warnings: HTTP 401 {"code":"Unauthorized","message":"Authentication failed for all authenticators"}'] };
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: (view) => Promise.resolve((view === "security" ? partial : sample[view]) as never) });
        expect(await screen.findByText("Partial answer: GET /cmk/warnings didn't answer. What the other routes read is below.")).toBeInTheDocument();
        expect(screen.getByText(/^Partial: 1 of \d Database Hub calls didn't answer$/)).toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/401|Unauthorized|authenticators/);
    });

    it("shows the security checks that answered with a partial bar naming the routes that didn't, in both directions, never a clean zero (R924)", async () => {
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: oneViewFailing("security", 503) });
        const panel = await screen.findByRole("region", { name: "Security posture, live from Database Hub" });
        expect(await within(panel).findByText("Partial answer: GET /auth/warnings, GET /auditing/warnings, GET /cmk/warnings didn't answer. What the other routes read is below.")).toBeInTheDocument();
        const kpi = screen.getByRole("button", { name: /^Security · live: 0\./ });
        expect(within(kpi).getByText(/; partial: part of Database Hub didn't answer$/)).toBeInTheDocument();
        expect(kpi.closest(".kpi")).not.toHaveClass("kpi-pass");
        cleanup();
        // The other way: the resources' checks don't answer (Database Hub refuses only them), the warnings do. Not hidden.
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "security" }, live: oneViewFailing("inventory", 403) });
        const again = await screen.findByRole("region", { name: "Security posture, live from Database Hub" });
        expect(await within(again).findByText("Partial answer: POST /savedView/resources/list didn't answer. What the other routes read is below.")).toBeInTheDocument();
        expect(screen.getByText(/^From the history, beside Database Hub's live view/)).toBeInTheDocument();
        expect(document.body.textContent).not.toMatch(/HTTP|503|403|Unauthorized/);
        cleanup();
        // T2's card keeps its line then: the inventory, which carries the assessment, didn't answer, but the app isn't refused.
        renderWithApp(<FindingsPage />, { view: { page: "findings", category: "optimization" }, live: oneViewFailing("inventory", 403), runtime: { t2Migration: T2_SAVED } });
        const card = await screen.findByRole("region", { name: "Ready to migrate: arcsql01" });
        expect(await within(card).findByText(/^Database Hub's live view isn't available to the app: Database Hub refuses the app's own sign-in\. This is the assessment as Azure had it when the app was deployed/)).toBeInTheDocument();
    });
});
describe("Readiness", () => {
    it("shows the open checks worst first with their next steps", async () => {
        renderWithApp(<ReadinessPage />);
        const grid = await screen.findByRole("table", { name: "Validation checks" });
        await waitFor(() => expect(within(grid).getByText("Ask a Fabric admin.")).toBeInTheDocument());
        expect(within(grid).getAllByRole("row").slice(1).map((r) => r.querySelector("code")?.textContent)).toEqual(["fabric-hub-setting", "t1-telemetry"]);
        fireEvent.click(screen.getByRole("tab", { name: /^All/ }));
        expect(within(screen.getByRole("table", { name: "Validation checks" })).getByText("t3-telemetry")).toBeInTheDocument();
    });

    it("says what fills readiness before any validation run: Run all in NB_DatabaseHub_Control, or the validator by hand", async () => {
        renderWithApp(<ReadinessPage />, { client: fakeQueryClient(NO_VALIDATION_RUN) });
        expect(await screen.findByText("No validation run in the history yet")).toBeInTheDocument();
        expect(screen.getByText(/fills this: once its session runs/)).toHaveTextContent("Run all in NB_DatabaseHub_Control fills this: once its session runs, it runs NB_DatabaseHub_Deployment's read-only checks, which save here.");
        expect(screen.getByText("Or run NB_DatabaseHub_Deployment yourself, in the demo workspace.")).toBeInTheDocument();
    });

    it("keeps Overview's readiness tile blank, with what fills it, while the summary is a row of zeros", async () => {
        renderWithApp(<OverviewPage />, { client: fakeQueryClient(NO_VALIDATION_RUN) });
        expect(await screen.findByRole("button", { name: "Demo readiness: –. Open readiness" })).toBeInTheDocument();
        expect(screen.getByText("Run all in NB_DatabaseHub_Control fills this")).toBeInTheDocument();
        expect(screen.queryByText(/0 failed · 0 manual · 0 warnings/)).not.toBeInTheDocument();
    });

    it("never writes readiness as 100 % until every check passes: the Ready tile and Overview's tile (2026-11-21)", async () => {
        // 249 of 250 checks pass: 99.6 %, which a whole percent alone writes as 100 %.
        const nearlyAll = { "readiness-summary": [{ Checks: 250, Failed: 0, Manual: 0, Warnings: 1, Passed: 249, NotSupported: 0, NotSelected: 0, Readiness: 0.996, RunLabel: "Run 20261121T090000Z" }] };
        const { unmount } = renderWithApp(<ReadinessPage />, { client: fakeQueryClient(nearlyAll) });
        const glance = await screen.findByRole("region", { name: "Readiness at a glance" });
        await waitFor(() => expect(within(glance).getByText("more than 99 %")).toBeInTheDocument());
        unmount();
        renderWithApp(<OverviewPage />, { client: fakeQueryClient(nearlyAll) });
        expect(await screen.findByRole("button", { name: "Demo readiness: more than 99 %. Open readiness" })).toBeInTheDocument();
    });
});

// What a new environment's model answers before any validation run (dbhubc5, 2026-11-18): no checks, and a summary row of zeros.
const NO_VALIDATION_RUN = { "readiness-checks": [], "readiness-summary": [{ Checks: 0, Failed: 0, Manual: 0, Warnings: 0, Passed: 0, NotSupported: 0, NotSelected: 0, Readiness: null, RunLabel: null }] };

describe("Trends", () => {
    it("compares the newest week with the week before, per target", async () => {
        renderWithApp(<TrendsPage />, { view: { window: "30d" } });
        const grid = await screen.findByRole("table", { name: "Week over week" });
        await waitFor(() => expect(within(grid).getAllByRole("row")).toHaveLength(3));
        expect(within(grid).getByText("T3 · Azure SQL Database")).toBeInTheDocument();
    });
});

describe("Manage", () => {
    const writeText = vi.fn(async (text: string) => {
        void text;
    });

    beforeEach(() => {
        writeText.mockClear();
        vi.stubGlobal("isSecureContext", true);
        Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    });

    afterEach(() => {
        Reflect.deleteProperty(navigator, "clipboard");
    });

    it("without the Manage function, copies each request for Run all in the control notebook and opens it", async () => {
        const open = vi.spyOn(window, "open").mockImplementation(() => null);
        const { notify } = renderWithApp(<ManagePage />);
        expect(await screen.findByText("Each action copies its request for the control notebook.")).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Start a session…" }));
        const dialog = await screen.findByRole("dialog", { name: "Start a 90-minute session" });
        expect(within(dialog).getByText(/Ends after 90 minutes: saves T4's metrics, and T5's when it's deployed, deletes the read replica/)).toBeInTheDocument();
        fireEvent.click(within(dialog).getByRole("button", { name: "Copy and open the notebook" }));
        await waitFor(() => expect(writeText).toHaveBeenCalledWith(expect.stringMatching(/\nMODE = "session"\nDURATION_MINUTES = 90\nWAIT_FOR_END = True$/)));
        expect(open).toHaveBeenCalledWith(expect.stringMatching(/^https:\/\//), "_blank", "noopener,noreferrer");
        expect(notify).toHaveBeenCalledWith(expect.stringMatching(/^Copied: paste it into a new cell under the parameters cell/), "success");
        open.mockRestore();
    });

    it("is read-only with the reason for a viewer who isn't an operator", async () => {
        renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: false, reason: "Only the demo's operators send actions from the app.", running: null } });
        expect(await screen.findByText("Read-only for you.")).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Stop now…" }));
        const dialog = await screen.findByRole("dialog", { name: "Stop now" });
        expect(within(dialog).getByRole("button", { name: "Confirm" })).toHaveAttribute("aria-disabled", "true");
        expect(within(dialog).getByText("Only the demo's operators send actions from the app.")).toBeInTheDocument();
    });

    it("lets an operator send a bounded action, then follows its run to how it ended", async () => {
        const send = vi.fn(async () => ({ started: true, jobInstance: "00000000-0000-0000-0000-000000000000", reason: "", requestedBy: "app/ops@contoso.example", copy: false, cancelled: [] }));
        const job = vi.fn(async () => ({ status: "Failed", startedAt: "2026-10-21T20:00:00Z", endedAt: "2026-10-21T20:01:00Z", failureReason: "NotebookFailed: The webhook refused it." }));
        const { notify } = renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: true, reason: "", who: "ops@contoso.example", running: null, send, job } });
        expect(await screen.findByText("You can run these actions, as ops@contoso.example.")).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Start a session…" }));
        const dialog = await screen.findByRole("dialog", { name: "Start a 90-minute session" });
        // The dialog shows exactly what's sent: the parameters and REQUESTED_BY as the function builds it (ADR 0032).
        expect(within(dialog).getByText(/REQUESTED_BY = "app\/ops@contoso\.example"/)).toBeInTheDocument();
        fireEvent.click(within(dialog).getByRole("button", { name: "Confirm" }));
        await waitFor(() => expect(send).toHaveBeenCalledWith({ action: "session", durationMinutes: 90 }, "manage"));
        expect(notify).toHaveBeenCalledWith("Start a 90-minute session: NB_DatabaseHub_Control started as app/ops@contoso.example (run 00000000)", "success");
        expect(await screen.findByText(/^Start a 90-minute session: run 00000000 failed at .+: NotebookFailed: The webhook refused it\. Its output is in the notebook's run history\.$/)).toBeInTheDocument();
        expect(job).toHaveBeenCalledWith("00000000-0000-0000-0000-000000000000");
    });

    const running = { id: "00000000-0000-0000-0000-000000000000", status: "InProgress", startedAt: "2026-10-21T20:00:00Z" };
    const inProgress = async () => ({ status: "InProgress", startedAt: "2026-10-21T20:00:00Z", endedAt: null, failureReason: null });

    it("takes one request at a time while the control runs one, and shows that run", async () => {
        const send = vi.fn();
        renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: true, reason: "", who: "ops@contoso.example", running, send, job: vi.fn(inProgress) } });
        expect(await screen.findByText(/^The control's run: run 00000000 is in progress, since /)).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Start a session…" }));
        const dialog = await screen.findByRole("dialog", { name: "Start a 90-minute session" });
        expect(within(dialog).getByText(/^A run of NB_DatabaseHub_Control is in progress, since .+, and the control takes one request at a time: wait for it to end\. Stop now ends whatever it runs, as a session's end would, its history saved\.$/)).toBeInTheDocument();
        expect(within(dialog).getByRole("button", { name: "Confirm" })).toHaveAttribute("aria-disabled", "true");
        expect(send).not.toHaveBeenCalled();
    });

    it("reads the control's run in progress again when an action opens, waits for that read, and reads it again after a start", async () => {
        const send = vi.fn(async () => ({ started: true, jobInstance: "00000000-0000-0000-0000-000000000000", reason: "", requestedBy: "app/ops@contoso.example", copy: false, cancelled: [] }));
        const refresh = vi.fn(async () => undefined);
        const manage = { mode: "run" as const, canRun: true, reason: "", who: "ops@contoso.example", running: null, send, job: vi.fn(inProgress), refresh, refreshing: true };
        const { unmount } = renderWithApp(<ManagePage />, { manage });
        fireEvent.click(await screen.findByRole("button", { name: "Run an incident…" }));
        expect(refresh).toHaveBeenCalledTimes(1);
        const reading = await screen.findByRole("dialog", { name: /^Run / });
        expect(within(reading).getByText("Checking NB_DatabaseHub_Control's runs…")).toBeInTheDocument();
        expect(within(reading).getByRole("button", { name: "Confirm" })).toHaveAttribute("aria-disabled", "true");
        unmount();
        renderWithApp(<ManagePage />, { manage: { ...manage, refreshing: false } });
        fireEvent.click(await screen.findByRole("button", { name: "Run an incident…" }));
        const dialog = await screen.findByRole("dialog", { name: /^Run / });
        fireEvent.click(within(dialog).getByRole("button", { name: "Confirm" }));
        await waitFor(() => expect(send).toHaveBeenCalledTimes(1));
        await waitFor(() => expect(refresh).toHaveBeenCalledTimes(3));
    });

    it("says Stop now cancels the control's run in progress first", async () => {
        renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: true, reason: "", who: "ops@contoso.example", running, send: vi.fn(), job: vi.fn(inProgress) } });
        fireEvent.click(await screen.findByRole("button", { name: "Stop now…" }));
        const dialog = await screen.findByRole("dialog", { name: "Stop now" });
        expect(within(dialog).getByText("Stop now cancels the control's run first.")).toBeInTheDocument();
        expect(within(dialog).getByText(/If that run was ending a session, Stop now saves the session's history itself/)).toBeInTheDocument();
        expect(within(dialog).getByRole("button", { name: "Confirm" })).not.toHaveAttribute("aria-disabled", "true");
    });

    it("says when Stop now cancelled the control's run but the stop didn't start, and copies the request", async () => {
        const reason = "Stop now cancelled NB_DatabaseHub_Control's run 55555555, but Fabric didn't start the stop (HTTP 430, TooManyRequestsForCapacity). Nothing is stopping the session now: Run all in the notebook sends the same request, or ./scripts/stop-demo.ps1 -SaveHistory stops it from a PC. Its auto-stop still stops everything at its end, and the next Run all saves its history.";
        const send = vi.fn(async () => ({ started: false, jobInstance: "", reason, requestedBy: "app/ops@contoso.example", copy: true, cancelled: ["55555555-5555-5555-5555-555555555555"] }));
        const fallBack = vi.fn();
        renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: true, reason: "", who: "ops@contoso.example", running, send, job: vi.fn(inProgress), fallBack } });
        fireEvent.click(await screen.findByRole("button", { name: "Stop now…" }));
        const dialog = await screen.findByRole("dialog", { name: "Stop now" });
        fireEvent.click(within(dialog).getByRole("button", { name: "Confirm" }));
        await waitFor(() => expect(fallBack).toHaveBeenCalledWith(reason));
        expect(await within(dialog).findByText("Stop now cancelled the control's run, but the stop didn't start.")).toBeInTheDocument();
        expect(within(dialog).getByText(`${reason} Copy it below instead.`)).toBeInTheDocument();
    });

    it("hands a request the function couldn't send over to copy mode, with the reason", async () => {
        const reason = "Fabric didn't start NB_DatabaseHub_Control (HTTP 403, InsufficientPrivileges). Run all in the notebook sends the same request.";
        const send = vi.fn(async () => ({ started: false, jobInstance: "", reason, requestedBy: "app/ops@contoso.example", copy: true, cancelled: [] }));
        const fallBack = vi.fn();
        const { notify } = renderWithApp(<ManagePage />, { manage: { mode: "run", canRun: true, reason: "", who: "ops@contoso.example", running: null, send, fallBack } });
        fireEvent.click(await screen.findByRole("button", { name: "Reset…" }));
        const dialog = await screen.findByRole("dialog", { name: "Reset every running target" });
        fireEvent.click(within(dialog).getByRole("button", { name: "Confirm" }));
        await waitFor(() => expect(fallBack).toHaveBeenCalledWith(reason));
        expect(await within(dialog).findByText("The app couldn't send it.")).toBeInTheDocument();
        expect(within(dialog).getByText(`${reason} Copy it below instead.`)).toBeInTheDocument();
        expect(notify).not.toHaveBeenCalledWith(expect.stringMatching(/wasn't sent/), "error");
    });

    it("lists what the control ran", async () => {
        renderWithApp(<ManagePage />);
        expect(await screen.findByText(/^Session abcd1234's Database Agent beat: the plan regresses at 10:03 UTC/)).toBeInTheDocument();
    });
});

// ADR 0032 (W2-a): Copilot's proposal is sent only from Manage's own dialog, on an operator's Confirm.
describe("Ask's proposal card", () => {
    const proposal = (extra: Partial<Proposal> = {}): Proposal => ({ id: "p1", request: { action: "run", scenario: "blocking-chain", target: "T1", durationMinutes: 5 }, reason: "It shows the head blocker.", read: ["query results from the history"], at: Date.now(), ...extra });
    const started = { started: true, jobInstance: "00000000-0000-0000-0000-000000000000", reason: "", requestedBy: "app/ask/ops@contoso.example", copy: false, cancelled: [] };
    const operator = (send: ManageAccess["send"]) => ({ mode: "run" as const, canRun: true, reason: "", who: "ops@contoso.example", running: null, send, job: vi.fn(async () => ({ status: "InProgress", startedAt: null, endedAt: null, failureReason: null })) });

    it("sends only on an operator's Confirm in Manage's own dialog, labeled as Ask's, and records the run", async () => {
        const send = vi.fn(async () => started);
        const onOutcome = vi.fn();
        renderWithApp(<ProposalCard proposal={proposal()} latest onOutcome={onOutcome} />, { manage: operator(send) });
        const card = screen.getByRole("region", { name: "Proposed by Copilot: Run Deep blocking chain and lock escalation on T1" });
        expect(within(card).getByText(/REQUESTED_BY = "app\/ask\/ops@contoso\.example"/)).toBeInTheDocument();
        fireEvent.click(within(card).getByRole("button", { name: "Review and confirm" }));
        const dialog = await screen.findByRole("dialog", { name: "Run Deep blocking chain and lock escalation on T1" });
        expect(within(dialog).getByText("Proposed by Copilot in Ask: check it before you confirm.")).toBeInTheDocument();
        // Copilot's words stay on the card: the dialog is the app's own.
        expect(within(dialog).queryByText("It shows the head blocker.")).not.toBeInTheDocument();
        expect(send).not.toHaveBeenCalled();
        fireEvent.click(within(dialog).getByRole("button", { name: "Confirm" }));
        await waitFor(() => expect(send).toHaveBeenCalledTimes(1));
        expect(send).toHaveBeenCalledWith({ action: "run", scenario: "blocking-chain", target: "T1", durationMinutes: 5 }, "ask");
        expect(onOutcome).toHaveBeenCalledWith("p1", expect.objectContaining({ kind: "sent", jobInstance: started.jobInstance, requestedBy: "app/ask/ops@contoso.example" }));
    });

    it("says how an operator would do it for a viewer who isn't one, with no button", () => {
        renderWithApp(<ProposalCard proposal={proposal()} latest onOutcome={vi.fn()} />, { manage: { mode: "run", canRun: false, reason: "Only the demo's operators send actions from the app.", running: null } });
        expect(screen.getByText(HOW_AN_OPERATOR_WOULD)).toBeInTheDocument();
        expect(screen.queryByRole("button")).not.toBeInTheDocument();
    });

    it("copies the request for Run all in copy mode, and is inert once replaced, restored, or old", async () => {
        const writeText = vi.fn(async (text: string) => {
            void text;
        });
        vi.stubGlobal("isSecureContext", true);
        Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
        const { unmount } = renderWithApp(<ProposalCard proposal={proposal()} latest onOutcome={vi.fn()} />);
        fireEvent.click(screen.getByRole("button", { name: "Copy the request" }));
        await waitFor(() => expect(writeText).toHaveBeenCalledWith(expect.stringMatching(/\nMODE = "activities"\nACTIVITIES = \[\{"target":"T1","scenario":"blocking-chain"\}\]/)));
        expect(String(writeText.mock.calls[0]?.[0])).not.toContain("head blocker");
        Reflect.deleteProperty(navigator, "clipboard");
        unmount();
        const send = vi.fn(async () => started);
        for (const [props, words] of [
            [{ proposal: proposal(), latest: false }, "A newer proposal replaced this one, so it can't be confirmed."],
            [{ proposal: proposal({ restored: true }), latest: true }, "This proposal is from before the page reloaded, so it can't be confirmed. Ask again, or use Manage."],
            [{ proposal: proposal({ at: Date.now() - 16 * 60_000 }), latest: true }, "This proposal is more than 15 minutes old, so it can't be confirmed. Ask again, or use Manage."],
        ] as const) {
            const view = renderWithApp(<ProposalCard {...props} onOutcome={vi.fn()} />, { manage: operator(send) });
            expect(await screen.findByText(words)).toBeInTheDocument();
            expect(screen.queryByRole("button", { name: "Review and confirm" })).not.toBeInTheDocument();
            view.unmount();
        }
        expect(send).not.toHaveBeenCalled();
    });
});
// ADR 0032 (W2-b): the log's page reads for everyone, writes for operators through the log's function, and says each state
// in plain words. People's notes: no Ask Copilot or Ask why on it.
describe("Incident log", () => {
    const NOW = Date.UTC(2026, 11, 9, 22, 0);
    const operatorLog = () => {
        const sample = sampleIncidentLog({ operator: true, who: "presenter@contoso.example", now: () => NOW });
        const api = { ...sample, read: vi.fn(sample.read), write: vi.fn(sample.write) };
        setIncidentLogApi(api);
        return api;
    };
    const unread = (answer: Partial<LogReadAnswer>): IncidentLogApi => ({
        read: vi.fn(async () => ({ configured: true, canWrite: false, who: "", reason: "", entries: [], truncated: false, at: new Date(NOW).toISOString(), ...answer })),
        entry: vi.fn(),
        write: vi.fn(),
    });
    afterEach(() => setIncidentLogApi(null));

    it("shows an operator the entries, one entry's notes, links, and changes with who and when, and keeps each change through the log's function", async () => {
        const api = operatorLog();
        const { notify } = renderWithApp(<IncidentLogPage />, { rca: true });
        expect(await screen.findByText("You can write in the incident log, as presenter@contoso.example.")).toBeInTheDocument();
        const list = screen.getByRole("complementary", { name: "Entries" });
        expect(within(list).getAllByRole("button", { name: /T3: CPU|T5: throttling/ }).map((b) => within(b).getByText(/^T\d: /).textContent)).toEqual(["T3: CPU", "T5: throttling (429s)"]);
        const detail = await screen.findByRole("region", { name: "T3: CPU" });
        expect(within(detail).getByText("dba@contoso.example, 9 Dec 21:15 UTC")).toBeInTheDocument();
        expect(within(detail).getByText("Appointments are slow. The plan for the booking search changed; checking Query Store.")).toBeInTheDocument();
        expect(within(detail).getByText("status: investigating; owner: DBA on call; a note")).toBeInTheDocument();
        // People's notes never reach the chat from this page.
        expect(screen.queryByRole("button", { name: /Ask Copilot|Ask why|Explain/ })).not.toBeInTheDocument();

        fireEvent.change(within(detail).getByRole("combobox", { name: "Status" }), { target: { value: "resolved" } });
        fireEvent.click(within(detail).getByRole("button", { name: "Set status" }));
        await waitFor(() => expect(notify).toHaveBeenCalledWith("Kept in the incident log: status: Resolved", "success"));
        expect(api.write).toHaveBeenCalledWith({ entryId: "00000000-0000-4000-8000-000000000001", baseSeq: 2, set: { status: "resolved" } });
        // The entry is read again, and its controls start over from the new view: wait for it before the next change.
        expect(await screen.findByText("status: resolved", {}, { timeout: 5000 })).toBeInTheDocument();
        const refreshed = screen.getByRole("region", { name: "T3: CPU" });
        fireEvent.change(within(refreshed).getByRole("textbox", { name: "Link label" }), { target: { value: "Ticket" } });
        fireEvent.change(within(refreshed).getByRole("textbox", { name: "Address" }), { target: { value: "https://tickets.contoso.example/42" } });
        fireEvent.click(within(refreshed).getByRole("button", { name: "Add the link" }));
        const link = await screen.findByRole("link", { name: "Ticket" }, { timeout: 5000 });
        expect(link).toHaveAttribute("href", "https://tickets.contoso.example/42");
        expect(link).toHaveAttribute("rel", "noopener noreferrer");
        expect(link.parentElement).toHaveTextContent("(tickets.contoso.example)");
        expect(api.write).toHaveBeenLastCalledWith({ entryId: "00000000-0000-4000-8000-000000000001", baseSeq: 3, link: { label: "Ticket", url: "https://tickets.contoso.example/42" } });
        // A refusal is said as the function said it, and a change from an older view offers to read the entry again.
        api.write.mockResolvedValueOnce({ ok: false, reason: "dba@contoso.example changed this entry at 2026-12-09T21:59:00.000Z, after the view this change was made from. Read it again, then make the change.", conflict: { by: "dba@contoso.example", at: "2026-12-09T21:59:00.000Z" } });
        expect(await screen.findByText("a link: Ticket", {}, { timeout: 5000 })).toBeInTheDocument();
        const latest = screen.getByRole("region", { name: "T3: CPU" });
        fireEvent.change(within(latest).getByRole("textbox", { name: "Owner" }), { target: { value: "Platform team" } });
        fireEvent.click(within(latest).getByRole("button", { name: "Set owner" }));
        expect(await screen.findByText(/changed this entry at 2026-12-09T21:59:00.000Z/, {}, { timeout: 5000 })).toBeInTheDocument();
        expect(screen.getByRole("button", { name: "Read it again" })).toBeInTheDocument();
    });

    it("starts a new entry with only the fields it has, and opens it", async () => {
        const api = operatorLog();
        const { notify, setView } = renderWithApp(<IncidentLogPage />);
        fireEvent.click(await screen.findByRole("button", { name: "New entry" }));
        const dialog = await screen.findByRole("dialog", { name: "New entry in the incident log" });
        expect(within(dialog).getByText(/Every viewer of the app reads the incident log, and Copilot can in their Ask: leave credentials out\./)).toBeInTheDocument();
        expect(within(dialog).getByRole("button", { name: "Create the entry" })).toBeDisabled();
        fireEvent.change(within(dialog).getByRole("textbox", { name: /Title/ }), { target: { value: "T1: blocked processes" } });
        fireEvent.click(within(dialog).getByRole("checkbox", { name: "T1" }));
        fireEvent.click(within(dialog).getByRole("button", { name: "Create the entry" }));
        await waitFor(() => expect(notify).toHaveBeenCalledWith("Logged: T1: blocked processes", "success"));
        expect(api.write).toHaveBeenCalledWith({ set: { title: "T1: blocked processes", status: "open", targets: ["T1"] } });
        expect(setView).toHaveBeenCalledWith({ incident: "00000000-0000-4000-8000-000000000003" });
    });

    it("is read-only for a viewer who isn't an operator, with who wrote each note", async () => {
        setIncidentLogApi(sampleIncidentLog({ operator: false, who: "viewer@contoso.example", now: () => NOW }));
        renderWithApp(<IncidentLogPage />, { view: { page: "log", incident: "00000000-0000-4000-8000-000000000002" } });
        expect(await screen.findByText("Read-only for you.")).toBeInTheDocument();
        const detail = await screen.findByRole("region", { name: "T5: throttling (429s)" });
        expect(within(detail).getByText("platform@contoso.example, 9 Dec 17:25 UTC")).toBeInTheDocument();
        expect(within(detail).getByRole("link", { name: "Postmortem" })).toHaveAttribute("href", "https://contoso.example/postmortems/patient-events");
        expect(screen.queryByRole("button", { name: /New entry|Set status|Set owner|Add the note|Add the link/ })).not.toBeInTheDocument();
    });

    it("says each state in plain words: not set up, unavailable, empty, unreachable, and not in this app", async () => {
        setIncidentLogApi(unread({ configured: false, reason: "This deployment's incident log isn't set up: the demo's lakehouse wasn't found when the app was deployed. Run ./scripts/deploy.ps1." }));
        renderWithApp(<IncidentLogPage />);
        expect(await screen.findByText("The incident log isn't set up in this deployment")).toBeInTheDocument();
        expect(screen.getByText(/the demo's lakehouse wasn't found when the app was deployed/)).toBeInTheDocument();
        expect(screen.getByText("FABRIC.APP.INCIDENTLOG, in the deployment's results, says what it needs.")).toBeInTheDocument();
        cleanup();

        setIncidentLogApi(unread({ reason: "The app couldn't confirm who you are (its sign-in has no object ID), so the incident log can't be read or written now." }));
        renderWithApp(<IncidentLogPage />);
        expect(await screen.findByText("The incident log can't be read now")).toBeInTheDocument();
        cleanup();

        setIncidentLogApi(unread({ who: "presenter@contoso.example", canWrite: true }));
        renderWithApp(<IncidentLogPage />);
        expect(await screen.findByText("No incident is logged yet")).toBeInTheDocument();
        expect(screen.getByText("An operator logs one from Root cause, with Log it on an incident the detector found, or with New entry.")).toBeInTheDocument();
        expect(screen.getByRole("button", { name: "New entry" })).toBeInTheDocument();
        cleanup();

        const flaky = unread({ who: "viewer@contoso.example" });
        vi.mocked(flaky.read).mockRejectedValueOnce(new LogUnreachable("The incident log didn't answer just now (timed out).", false));
        setIncidentLogApi(flaky);
        renderWithApp(<IncidentLogPage />);
        expect(await screen.findByText("The incident log couldn't be reached")).toBeInTheDocument();
        fireEvent.click(screen.getByRole("button", { name: "Try again" }));
        expect(await screen.findByText("No incident is logged yet")).toBeInTheDocument();
        cleanup();

        const missing = unread({});
        vi.mocked(missing.read).mockRejectedValueOnce(new LogUnreachable(LOG_MISSING, true));
        setIncidentLogApi(missing);
        renderWithApp(<IncidentLogPage />);
        expect(await screen.findByText(LOG_MISSING)).toBeInTheDocument();
        cleanup();

        setIncidentLogApi(null);
        renderWithApp(<IncidentLogPage />);
        expect(screen.getByText("The incident log isn't in this app")).toBeInTheDocument();
    });

    it("shows the postmortem's escaped words as the words themselves", () => {
        renderWithApp(<MarkdownView markdown={"- **T3 \\*slow\\* \\[booking\\]**: owner DBA\\_on\\_call; see `https://contoso.example/a` and &lt;b&gt; \\:warning:"} />);
        expect(screen.getByText("T3 *slow* [booking]").tagName).toBe("STRONG");
        expect(screen.getByText("https://contoso.example/a").tagName).toBe("CODE");
        expect(screen.getByRole("listitem")).toHaveTextContent(": owner DBA_on_call; see https://contoso.example/a and <b> :warning:");
    });
});

describe("Live views", () => {
    it("passes the connector check and opens every link in a new tab", async () => {
        renderWithApp(<LinksPage />);
        expect(await screen.findByTestId("probe-ok")).toHaveTextContent("✓ Connector check passed: 12 validation checks, 2,293 telemetry rows, and 4 incident windows");
        for (const a of screen.getAllByRole("link", { name: /open in a new tab/i })) {
            expect(a).toHaveAttribute("target", "_blank");
            expect(a).toHaveAttribute("rel", "noopener noreferrer");
        }
        expect(screen.getByRole("link", { name: "Open in Fabric" })).toHaveAttribute("href", expect.stringMatching(/\/groups\/[0-9a-f-]+\/appbackends\/[0-9a-f-]+$/));
        expect(FIXTURES["connector-check"]).toHaveLength(1);
        // Without the app's function, the pages say so themselves: no line here.
        expect(screen.queryByText(/isn't available to Fabric apps/)).not.toBeInTheDocument();
    });

    it("says in one quiet line that Database Hub's live data isn't available to Fabric apps yet, until it answers the app again (R924)", async () => {
        renderWithApp(<LinksPage />, { live: refusingDbHub() });
        const line = await screen.findByText("Database Hub's live data isn't available to Fabric apps yet, and the app shows the history.");
        expect(line.textContent).not.toMatch(/401|HTTP|sign-in/);
        expect(screen.getByRole("link", { name: "Database Hub: open in a new tab" })).toHaveAttribute("target", "_blank");
        cleanup();
        renderWithApp(<LinksPage />, { live: "sample" });
        expect(await screen.findByTestId("probe-ok")).toBeInTheDocument();
        await waitFor(() => expect(screen.queryByText(/isn't available to Fabric apps/)).not.toBeInTheDocument());
        cleanup();
        // Database Hub refuses one view only: not the app as a whole, so no line.
        renderWithApp(<LinksPage />, { live: oneViewFailing("inventory", 403) });
        await waitFor(() => expect(JSON.parse(window.localStorage.getItem("dbhub-insights.live-off.v1") ?? "{}")).toHaveProperty("inventory"));
        expect(screen.queryByText(/isn't available to Fabric apps/)).not.toBeInTheDocument();
    });
});
