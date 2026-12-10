// Made-up rows for Wave 2's tables in the local preview (npm run dev:sample): T2's readiness reads, and Cost Management's
// reads and costs around the sample's session, with a day not read yet and a refused read, as a fresh environment has
// before an Owner's grant. Amounts are illustrative only, in USD; no ID of any kind.

import type { QuerySpec } from "@/data/queries";
import type { Row } from "@/data/query-client";

const DAY = 86_400_000;
/** The sample's newest day (sample-data.ts's SAMPLE_LATEST_DAY), and its session's day. */
const LATEST = Date.UTC(2026, 10, 17);
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 19);
const isoDay = (ms: number) => `${new Date(ms).toISOString().slice(0, 10)}T00:00:00`;
const stamp = (ms: number) => new Date(ms).toISOString().replace(/[-:]/g, "").slice(0, 15) + "Z";

const READINESS: Array<{ at: number; source: string; session: string; assessed: number; db: string }> = [
    { at: LATEST - 7 * DAY + 9 * 3_600_000, source: "deploy", session: "", assessed: LATEST - 8 * DAY + 23 * 3_600_000, db: "Not Ready" },
    { at: LATEST - 4 * DAY + 15 * 3_600_000, source: "session", session: "b7d41e09", assessed: LATEST - 8 * DAY + 23 * 3_600_000, db: "Not Ready" },
    { at: LATEST + 15 * 3_600_000 + 5 * 60_000, source: "session", session: "e2c95f13", assessed: LATEST - DAY + 23 * 3_600_000, db: "Ready" },
];

function readinessRows(): Row[] {
    const rows: Row[] = [];
    for (const r of [...READINESS].reverse()) {
        const base = { ReadId: `${r.source}:${stamp(r.at)}`, Source: r.source, SessionId: r.session, ReadAt: iso(r.at), Resource: "arcsql01", Enabled: true, AssessedAt: iso(r.assessed) };
        rows.push(
            { ...base, TargetType: "azureSqlDatabase", Readiness: r.db, Tier: "General Purpose", VCores: 2 },
            { ...base, TargetType: "azureSqlManagedInstance", Readiness: "Ready", Tier: "General Purpose", VCores: 4 },
            { ...base, TargetType: "azureSqlVirtualMachine", Readiness: "Ready", Tier: "", VCores: null },
        );
    }
    return rows;
}

const DEMO_RG = "rg-dbhub-sample";
const CONTROL_RG = "rg-dbhub-sample-control";
/** The deploy's read, two days before the session, and the session's own read, refused before an Owner's grant. */
const DEPLOY_READ = LATEST - 2 * DAY + 9 * 3_600_000;
const SESSION_READ = LATEST + 15 * 3_600_000 + 5 * 60_000;

/** Each day's illustrative cost per target and resource group: higher on the days with a session. */
function costRows(): Array<{ day: number; rg: string; target: string; cost: number; service: string }> {
    const out: Array<{ day: number; rg: string; target: string; cost: number; service: string }> = [];
    const last = Date.UTC(2026, 10, 15);
    for (let day = Date.UTC(2026, 9, 16); day <= last; day += DAY) {
        const busy = [Date.UTC(2026, 10, 13), Date.UTC(2026, 10, 10), Date.UTC(2026, 10, 6)].includes(day) ? 1 : 0;
        out.push(
            { day, rg: DEMO_RG, target: "T1", cost: 0.62 + busy * 1.9, service: "Virtual Machines" },
            { day, rg: DEMO_RG, target: "T2", cost: 0.71 + busy * 2.4, service: "Virtual Machines" },
            { day, rg: DEMO_RG, target: "T3", cost: 0.48 + busy * 0.9, service: "SQL Database" },
            { day, rg: DEMO_RG, target: "T4", cost: 0.55 + busy * 1.1, service: "Azure Database for PostgreSQL" },
            { day, rg: DEMO_RG, target: "T5", cost: busy * 0.77, service: "Azure Cosmos DB" },
            { day, rg: DEMO_RG, target: "shared", cost: 0.41 + busy * 0.3, service: "Log Analytics" },
            { day, rg: CONTROL_RG, target: "control", cost: 0.04, service: "Automation" },
        );
        if (busy) out.push({ day, rg: DEMO_RG, target: "T4-replica", cost: 0.6, service: "Azure Database for PostgreSQL" }, { day, rg: DEMO_RG, target: "ask", cost: 0.03, service: "Container Apps" });
    }
    return out.filter((r) => r.cost > 0);
}

const inDays = (spec: QuerySpec, ms: number) => {
    const p = (spec.params ?? {}) as { from?: string | null; to?: string | null };
    const day = new Date(ms).toISOString().slice(0, 10);
    return (!p.from || day >= p.from) && (!p.to || day <= p.to);
};

/** The sample's answer to one of Wave 2's queries, or null for any other query. */
export function sampleWave2Rows(spec: QuerySpec): Row[] | null {
    switch (spec.id) {
        case "migration-readiness":
            return readinessRows();
        case "cost-reads-summary":
            return [{ Reads: 3, Newest: iso(SESSION_READ) }];
        case "cost-reads":
            return [
                { ReadId: `session:${stamp(SESSION_READ)}`, Source: "session", ReadAt: iso(SESSION_READ), ResourceGroup: DEMO_RG, FromDate: isoDay(LATEST - 31 * DAY), ToDate: isoDay(LATEST), Outcome: "NotGranted", CostRows: 0 },
                { ReadId: `deploy:${stamp(DEPLOY_READ)}`, Source: "deploy", ReadAt: iso(DEPLOY_READ), ResourceGroup: CONTROL_RG, FromDate: isoDay(DEPLOY_READ - 31 * DAY), ToDate: isoDay(DEPLOY_READ), Outcome: "Read", CostRows: 31 },
                { ReadId: `deploy:${stamp(DEPLOY_READ)}`, Source: "deploy", ReadAt: iso(DEPLOY_READ), ResourceGroup: DEMO_RG, FromDate: isoDay(DEPLOY_READ - 31 * DAY), ToDate: isoDay(DEPLOY_READ), Outcome: "Read", CostRows: 190 },
            ];
        case "cost-by-day": {
            const rows = costRows().filter((r) => inDays(spec, r.day));
            const byKey = new Map<string, Row>();
            for (const r of rows) {
                const key = `${r.day}|${r.rg}|${r.target}`;
                const row = byKey.get(key) ?? { "Usage Date": isoDay(r.day), "Resource Group": r.rg, "Target Key": r.target, Currency: "USD", Cost: 0 };
                row.Cost = Math.round(((row.Cost as number) + r.cost) * 100) / 100;
                byKey.set(key, row);
            }
            return [...byKey.values()];
        }
        case "cost-by-service": {
            const byService = new Map<string, number>();
            for (const r of costRows().filter((x) => inDays(spec, x.day))) byService.set(r.service, (byService.get(r.service) ?? 0) + r.cost);
            return [...byService]
                .map(([service, cost]) => ({ "Service Name": service, Currency: "USD", Cost: Math.round(cost * 100) / 100 }))
                .sort((a, b) => b.Cost - a.Cost);
        }
        case "cost-estimates":
            return [
                {
                    EstimatedAt: iso(DEPLOY_READ),
                    Profile: "lowest-cost",
                    Region: "westus3",
                    Currency: "USD",
                    PricesOn: isoDay(DEPLOY_READ),
                    SessionHours: 2,
                    SessionCost: 6.1,
                    HourlyRunning: 3.05,
                    IdleMonthly: 58.4,
                    LightUseMonthly: 96.2,
                    MonthlyWorstCase: 171.9,
                    DefenderIncluded: false,
                },
            ];
        default:
            return null;
    }
}
