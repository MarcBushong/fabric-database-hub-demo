import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";

import CostsPage from "@/pages/CostsPage";
import ExecutivePage from "@/pages/ExecutivePage";
import GamePage from "@/pages/GamePage";
import type { Row } from "@/data/query-client";
import { FIXTURES, fakeQueryClient, renderWithApp } from "@/test/render";

afterEach(() => cleanup());

const SLOW = 20000;

/** The fixtures' session (r1, 09:00 to 10:30 UTC on 21 Oct) with two more faults: one its telemetry never shows, and one T4's metrics can't. */
const SESSION_RUNS: Row[] = [
    ...FIXTURES["scenario-runs"],
    { RequestId: "r1:02", RequestedAt: "2026-10-21T09:00:01", TargetKey: "T1", Profile: "incident:blocking-chain", DurationMin: 15, Intensity: 5, Concurrency: 2, Dispatch: "session", Status: "Pass", Message: "", WindowStart: "2026-10-21T09:15:00", WindowEnd: "2026-10-21T09:30:00" },
    { RequestId: "r1:03", RequestedAt: "2026-10-21T09:00:01", TargetKey: "T4", Profile: "incident:idle-in-transaction", DurationMin: 15, Intensity: 5, Concurrency: 2, Dispatch: "session", Status: "Pass", Message: "", WindowStart: "2026-10-21T09:40:00", WindowEnd: "2026-10-21T09:55:00" },
];

describe("the executive view (W2-c)", () => {
    it(
        "says the session in words, measures its services from the evidence, and grades in its own labeled band, misses and what the evidence can't show apart",
        async () => {
            renderWithApp(<ExecutivePage />, { client: fakeQueryClient({ "scenario-runs": SESSION_RUNS }), rca: false });
            expect(
                await screen.findByRole("heading", {
                    level: 2,
                    name: "ContosoCare's 6 services ran 1 h 30 min on 21 Oct, from 09:00 UTC. Its incidents aren't investigated: this history's model has no Incident RCA tables yet, and ./scripts/deploy.ps1 adds them.",
                }),
            ).toBeInTheDocument();
            const band = screen.getByRole("region", { name: "Graded against the answer key" });
            expect(within(band).getByText("Grading")).toBeInTheDocument();
            expect(await within(band).findByText("Missed: 1", {}, { timeout: 15000 })).toBeInTheDocument();
            expect(within(band).getByText(/^Deep blocking chain and lock escalation on Billing \(T1\), from 09:15 UTC: /)).toBeInTheDocument();
            expect(within(band).getByText("Not in the evidence: 1, never counted as misses")).toBeInTheDocument();
            expect(within(band).getByText(/^Idle in transaction on Reporting \(T4\), from 09:40 UTC: /)).toBeInTheDocument();
            // Nothing outside the band names what was injected.
            for (const el of screen.queryAllByText(/Deep blocking chain|Idle in transaction|Plan regression/)) expect(band.contains(el), el.textContent ?? "").toBe(true);
            // Each service's strip says its state in words, measured from its telemetry: T1's bins end at 10:00.
            const strips = screen.getByRole("list", { name: "Each service's minutes, from the evidence alone" });
            expect(within(strips).getByRole("img", { name: /^Billing: ✓ 100 % healthy · ○ no data 45 min\. Healthy 09:00 to 10:00 UTC; No data 10:00 to 10:45 UTC\.$/ })).toBeInTheDocument();
        },
        SLOW,
    );

    it(
        "has no band and no summary without a session in the period",
        async () => {
            renderWithApp(<ExecutivePage />, { client: fakeQueryClient({ "scenario-runs": [] }), rca: false });
            expect(await screen.findByText("No session in this period")).toBeInTheDocument();
            expect(screen.queryByRole("region", { name: "Graded against the answer key" })).toBeNull();
        },
        SLOW,
    );
});

describe('"Find the fault" (W2-d)', () => {
    afterEach(() => localStorage.clear());

    it(
        "reads no beat, incident window, or agent finding until the reveal, which grades the guesses and lists what the evidence can't show apart",
        async () => {
            const client = fakeQueryClient({ "game-sessions": SESSION_RUNS.filter((r) => r.Profile === "showcase"), "scenario-runs": SESSION_RUNS });
            renderWithApp(<GamePage />, { client, rca: false });
            expect(await screen.findByRole("heading", { name: "How to play" }, { timeout: 15000 })).toBeInTheDocument();
            await waitFor(() => expect(screen.getByText("CPU (%)")).toBeInTheDocument());
            const answerKey = ["scenario-runs", "incident-windows", "agent-loop"];
            expect(client.ran.filter((id) => answerKey.includes(id))).toEqual([]);
            // The guess: T1's blocking chain at 09:20.
            fireEvent.change(screen.getByRole("combobox", { name: "Target" }), { target: { value: "T1" } });
            fireEvent.change(screen.getByRole("combobox", { name: "Kind" }), { target: { value: "blocking-chain" } });
            fireEvent.change(screen.getByLabelText("Time (UTC)"), { target: { value: "09:20" } });
            fireEvent.click(screen.getByRole("button", { name: "Add guess" }));
            expect(screen.getByText("09:20 UTC · T1 · Deep blocking chain and lock escalation")).toBeInTheDocument();
            expect(client.ran.filter((id) => answerKey.includes(id))).toEqual([]);
            fireEvent.click(screen.getByRole("button", { name: "Reveal: graded against the answer key" }));
            const reveal = await screen.findByRole("region", { name: "Reveal: graded against the answer key" });
            expect(await within(reveal).findByText("Team: 3 points", {}, { timeout: 15000 })).toBeInTheDocument();
            expect(client.ran).toContain("scenario-runs");
            expect(within(reveal).getByText(/^Deep blocking chain and lock escalation on T1, 09:15–09:30 UTC: your Deep blocking chain and lock escalation at 09:20, 3 points$/)).toBeInTheDocument();
            expect(within(reveal).getByText("Missed: 1")).toBeInTheDocument();
            expect(within(reveal).getByText("Not in the evidence: 1, never counted as misses")).toBeInTheDocument();
            expect(within(reveal).getByText(/^Idle in transaction on T4, 09:40–09:55 UTC: /)).toBeInTheDocument();
            expect(await within(reveal).findByText("Team: 3 of 6")).toBeInTheDocument();
        },
        SLOW,
    );
});

const DEMO = "rg-dbhub-test";
const CONTROL = "rg-dbhub-test-control";
const READS: Row[] = [
    { ReadId: "session:20261021T150000Z", Source: "session", ReadAt: "2026-10-21T15:00:00", ResourceGroup: DEMO, FromDate: "2026-09-20T00:00:00", ToDate: "2026-10-21T00:00:00", Outcome: "NotGranted", CostRows: 0 },
    { ReadId: "deploy:20261021T090000Z", Source: "deploy", ReadAt: "2026-10-21T09:00:00", ResourceGroup: CONTROL, FromDate: "2026-10-15T00:00:00", ToDate: "2026-10-21T00:00:00", Outcome: "Read", CostRows: 1 },
    { ReadId: "deploy:20261010T090000Z", Source: "deploy", ReadAt: "2026-10-10T09:00:00", ResourceGroup: DEMO, FromDate: "2026-10-01T00:00:00", ToDate: "2026-10-10T00:00:00", Outcome: "Read", CostRows: 3 },
];
const COSTS: Row[] = [
    { "Usage Date": "2026-10-09T00:00:00", "Resource Group": DEMO, "Target Key": "T1", Currency: "USD", Cost: 1.5 },
    { "Usage Date": "2026-10-10T00:00:00", "Resource Group": DEMO, "Target Key": "T3", Currency: "USD", Cost: 0.5 },
    { "Usage Date": "2026-10-10T00:00:00", "Resource Group": DEMO, "Target Key": "T5", Currency: "EUR", Cost: 0.25 },
    { "Usage Date": "2026-10-20T00:00:00", "Resource Group": CONTROL, "Target Key": "control", Currency: "USD", Cost: 0.25 },
];
const costClient = (over: Record<string, Row[] | Error> = {}) =>
    fakeQueryClient({
        "cost-reads-summary": [{ Reads: 3, Newest: "2026-10-21T15:00:00" }],
        "cost-reads": READS,
        "cost-by-day": COSTS,
        "cost-by-service": [
            { "Service Name": "Virtual Machines", Currency: "USD", Cost: 1.5 },
            { "Service Name": "Azure Cosmos DB", Currency: "EUR", Cost: 0.25 },
        ],
        "cost-estimates": [{ EstimatedAt: "2026-10-10T09:00:00", Profile: "lowest-cost", Region: "westus3", Currency: "USD", PricesOn: "2026-10-10T00:00:00", SessionHours: 2, SessionCost: 6.1, HourlyRunning: 3.05, IdleMonthly: 58.4, LightUseMonthly: 96.2, MonthlyWorstCase: 171.9, DefenderIncluded: false }],
        ...over,
    });

describe("the FinOps lens (W2-e)", () => {
    it(
        "never shows a day no read covered as a zero, labels the days still changing, keeps currencies apart, and says the Fabric exclusion once",
        async () => {
            renderWithApp(<CostsPage />, { client: costClient() });
            expect(await screen.findByText("Not read: 11 Oct–14 Oct. No read of Cost Management covered these days yet.", {}, { timeout: 15000 })).toBeInTheDocument();
            expect(screen.getByText("Still changing: 8 Oct–10 Oct, 19 Oct–21 Oct, the last 3 days of the newest read, which Cost Management can still update.")).toBeInTheDocument();
            const usd = screen.getByRole("img", { name: /^Actual cost per day in USD: / });
            expect(usd.getAttribute("aria-label")).toContain("11 Oct: not read;");
            expect(usd.getAttribute("aria-label")).not.toMatch(/1[1-4] Oct: \$/);
            // Two currencies: a chart each, and totals side by side, never added together.
            expect(screen.getByRole("heading", { name: "In EUR" })).toBeInTheDocument();
            expect(screen.getByRole("heading", { name: "In USD" })).toBeInTheDocument();
            expect(within(screen.getByText("The period").parentElement as HTMLElement).getByText("€0.25 EUR · $2.25 USD")).toBeInTheDocument();
            expect(screen.getAllByText(/The Fabric capacity and licenses aren't included/)).toHaveLength(1);
            expect(screen.getByText(/^Actual cost, as Cost Management reports it$/)).toBeInTheDocument();
            // The newest read was refused: the costs show, and the refusal is named.
            expect(screen.getByText(/^The newest read, 21 Oct 15:00 UTC by a session's stop, has no costs: Cost Management refused the session control's read/)).toBeInTheDocument();
            expect(screen.getByText(/^2\.0 h, lowest-cost in westus3, prices on 2026-10-10: an estimate, not a cost$/)).toBeInTheDocument();
        },
        SLOW,
    );

    it(
        "gives each empty state in words: a model without the tables, no read yet, a refused read, and a throttled one",
        async () => {
            const missing = new Error("Query (1, 36) Cannot find table 'Cost Reads'.");
            renderWithApp(<CostsPage />, { client: costClient({ "cost-reads-summary": missing, "cost-reads": missing, "cost-by-day": new Error("Query (1, 40) Cannot find table 'Azure Costs'.") }) });
            expect(await screen.findByText("This history's model doesn't have the cost tables yet", {}, { timeout: 15000 })).toBeInTheDocument();
            cleanup();
            renderWithApp(<CostsPage />, { client: costClient({ "cost-reads-summary": [{ Reads: 0, Newest: null }], "cost-reads": [], "cost-by-day": [] }) });
            expect(await screen.findByText("No read of the demo's costs yet", {}, { timeout: 15000 })).toBeInTheDocument();
            cleanup();
            renderWithApp(<CostsPage />, { client: costClient({ "cost-reads-summary": [{ Reads: 1, Newest: "2026-10-21T15:00:00" }], "cost-reads": [READS[0]], "cost-by-day": [] }) });
            expect(await screen.findByText("Cost Management refused the reads", {}, { timeout: 15000 })).toBeInTheDocument();
            await waitFor(() => expect(screen.queryByText(/\$0\.00/)).toBeNull());
            cleanup();
            // A read Cost Management throttled (S2's rehearsal, 2026-12-10) says so, and never asks an Owner for the grant.
            renderWithApp(<CostsPage />, { client: costClient({ "cost-reads-summary": [{ Reads: 1, Newest: "2026-10-21T15:00:00" }], "cost-reads": [{ ...READS[0], Outcome: "Throttled" }], "cost-by-day": [] }) });
            expect(await screen.findByText("Cost Management throttled the newest read", {}, { timeout: 15000 })).toBeInTheDocument();
            expect(screen.getByText(/^Cost Management throttled the read \(HTTP 429\) and asked to wait longer than the read could/)).toBeInTheDocument();
            expect(screen.queryByText(/grant-safety-stop/)).toBeNull();
        },
        SLOW,
    );
});
