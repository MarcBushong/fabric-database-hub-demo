// T2's migration assessment, the "ready to migrate" moment (2026-11-18): live from Database Hub's inventory, which
// carries its readiness for each Azure SQL target; else the newest read outside it: the history's, at each session's
// stop, stop-demo.ps1 -SaveHistory, and each deploy (item 10, ADR 0030's amendment of 2026-12-09), or as Azure had it
// when the app was last deployed (dbhub-app.json's t2Migration, a documented Azure Resource Manager read; R924), with its
// time; else the Azure portal's path. Its trend is one mark per read in the period. Database Hub doesn't raise a ready
// assessment as an issue, so this card is where it shows; it never says otherwise.

import { Badge, Button, MessageBar, MessageBarBody } from "@fluentui/react-components";
import { Open16Regular, Sparkle16Filled } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { useCopilot } from "@/copilot/use-copilot";
import type { ColumnSpec } from "@/data/queries";
import { liveDataOf, liveOffOf, useLiveEstate } from "@/data/live-estate";
import { newestVerdict, readMark } from "@/data/readiness-history";
import { useReadinessReads } from "@/data/use-readiness";
import { buildAskContext } from "@/lib/ask";
import { formatDateTimeUtc, sentence } from "@/lib/format";
import { liveMigrations, migrationSentence, type MigrationTargetRow } from "@/lib/live-findings";
import { ProvenanceBadge } from "./ProvenanceBadge";
import { VisualCard } from "./VisualCard";

import "@/styles/wave2.css";

const COLUMNS: ColumnSpec[] = [
    { key: "azureTarget", label: "Azure SQL target", kind: "text" },
    { key: "readiness", label: "Readiness", kind: "text" },
    { key: "resource", label: "SQL Server instance", kind: "text" },
];
const COLUMNS_WITH_SIZE: ColumnSpec[] = [...COLUMNS.slice(0, 2), { key: "recommended", label: "Recommended tier and size", kind: "text" }, ...COLUMNS.slice(2)];

const ASK = "Which of my servers can move to Azure, and to what?";

const SAVED_TIP =
    "Read from Azure when ./scripts/deploy.ps1 last deployed the app: the migration assessment of T2's SQL Server instance enabled by Azure Arc (properties.migration.assessment, a documented Azure Resource Manager read). The Azure portal has the newest one.";

const historyTip = (by: string) =>
    `Read from Azure at ${by} into the history: the migration assessment of T2's SQL Server instance enabled by Azure Arc (properties.migration.assessment, a documented Azure Resource Manager read). The Azure portal has the newest one.`;

const badgeColor = (readiness: string) => (readiness === "Ready" ? "success" : readiness === "Not ready" ? "warning" : "informative");

export function MigrationCard({ className = "span-12", resourceName = "arcsql01" }: { className?: string; resourceName?: string }) {
    const { runtime, view } = useApp();
    const copilot = useCopilot();
    const inventory = useLiveEstate("inventory");
    const answer = inventory.answer;
    const all = liveMigrations(liveDataOf(answer));
    const liveM = all.find((x) => x.target === "T2") ?? all[0] ?? null;
    const deployed = runtime.t2Migration;
    // The newest verdict outside Database Hub: the history's latest read, or the one saved at deploy.
    const history = useReadinessReads();
    const verdict = newestVerdict(history.latest, deployed);
    const saved = verdict?.migration ?? null;
    // While Database Hub refuses the app as a whole (R924), the card has no live line, and doesn't wait for a read.
    // That takes every view (cached and shared); inventory alone not answering keeps the card's line.
    const health = useLiveEstate("health");
    const security = useLiveEstate("security");
    const off = !answer && liveOffOf([inventory, health, security]) !== null;
    // The assessment saved at deploy, when Database Hub has none to give: no live answer, or one without T2's results.
    const fromSaved = (!inventory.loading || off) && saved !== null && saved.hasResults && !liveM?.hasResults;
    const m = fromSaved ? saved : liveM;
    const name = m?.resource ?? resourceName;
    const portalUrl = runtime.links.t2MigrationAssessment;
    const path = `In the Azure portal, open ${name}, then, under Migration, select Assessments.`;
    const portal = portalUrl ? (
        <Button as="a" size="small" href={portalUrl} target="_blank" rel="noopener noreferrer" icon={<Open16Regular />} iconPosition="after">
            {`${name} in the Azure portal`}
        </Button>
    ) : null;

    if (!answer && (!inventory.loading || off) && !fromSaved) {
        return (
            <section className={`panel ${className} live-panel`} aria-label="T2's migration assessment">
                <h3>{`T2's migration assessment: ${name}`}</h3>
                {off ? (
                    <p className="muted">{path}</p>
                ) : (
                    <p className="muted live-off">
                        <ProvenanceBadge provenance="live" liveState="unavailable" />
                        {` ${sentence(inventory.unavailable ?? "this app has no live source")} ${path}`}
                    </p>
                )}
                <p className="panel-sub">
                    {`Azure Arc assesses ${name} every week for Azure SQL Managed Instance, SQL Server on Azure Virtual Machines, and Azure SQL Database: its readiness for each, the recommended target and size, and a monthly estimate. The status page's T2.ARC.MIGRATIONASSESSMENT says when it last uploaded.`}
                </p>
                {portal ? <div>{portal}</div> : null}
            </section>
        );
    }

    const live = !fromSaved && answer ? { at: answer.at, source: answer.source, errors: answer.errors } : null;
    const savedAt = fromSaved && verdict ? verdict.atText : null;
    const fromHistory = savedAt !== null && verdict?.origin === "history";
    const rows: MigrationTargetRow[] = m?.rows ?? [];
    const columns = rows.some((row) => row.recommended) ? COLUMNS_WITH_SIZE : COLUMNS;
    const results = m !== null && m.hasResults;
    const askWhy = (row: MigrationTargetRow) =>
        copilot.ask(
            buildAskContext({
                title: `${name}: ${row.azureTarget}`,
                page: view.page,
                visualId: "migration.readiness",
                rows,
                columns,
                prompt: `Why isn't ${name} ready for ${row.azureTarget}, and what would make it ready? Its assessment: ${m ? migrationSentence(m) : ""}`,
                provenance: savedAt ? "history" : "live",
                meta: null,
                ...(savedAt ? { asOf: savedAt } : live ? { asOf: live.at } : {}),
            }),
        );
    const uploaded = m?.uploadedAt ? `; this assessment was uploaded ${formatDateTimeUtc(m.uploadedAt)}` : "";
    const from = savedAt
        ? fromHistory
            ? `Read from Azure at ${verdict?.by}, as of ${formatDateTimeUtc(new Date(savedAt))}.`
            : `Read from Azure when the app was deployed, as of ${formatDateTimeUtc(new Date(savedAt))}.`
        : "From Database Hub's inventory.";
    const trend = [...history.inPeriod].reverse().slice(-12);

    return (
        <VisualCard
            id="migration.readiness"
            className={className}
            title={results && m.ready.length > 0 ? `Ready to migrate: ${name}` : `Migration assessment: ${name}`}
            subtitle={results ? `${m.type} (T2), assessed by Azure Arc every week${uploaded}. ${from}` : `${name}'s readiness for each Azure SQL target, from Database Hub's inventory.`}
            specs={[history.spec]}
            live={live}
            saved={savedAt ? (fromHistory ? { at: savedAt, label: "From the history", tip: historyTip(verdict?.by ?? "a read") } : { at: savedAt, label: "Saved at deploy", tip: SAVED_TIP }) : null}
            loading={inventory.loading}
            empty={!inventory.loading && !results}
            emptyText={
                <div className="migration-empty">
                    <strong>{m && !m.enabled ? `Migration assessment is off for ${name}.` : `No migration assessment for ${name} in Database Hub's inventory yet.`}</strong>
                    <span>{`./scripts/deploy.ps1 turns it on for ${name} and starts its first run; the status page's T2.ARC.MIGRATIONASSESSMENT says when it uploaded. Then Azure Arc runs it every Sunday at 23:00 on ${name}'s clock. ${path}`}</span>
                </div>
            }
            table={{ columns, rows, caption: `${name}: readiness per Azure SQL target` }}
            summary={m ? `${name}: ${migrationSentence(m)}` : `No migration assessment for ${name}.`}
            askPrompt={ASK}
            onRefresh={inventory.refresh}
            toolbar={portal}
        >
            {m ? (
                <div className="migration">
                    {savedAt && !off ? (
                        <p className="muted live-off">
                            <ProvenanceBadge provenance="live" liveState="unavailable" />
                            {` ${answer ? `Database Hub's inventory has no migration assessment for ${name} yet.` : sentence(inventory.unavailable ?? "this app has no live source")} ${fromHistory ? `This is the assessment as Azure had it at ${verdict?.by}` : "This is the assessment as Azure had it when the app was deployed"}; the Azure portal has the newest one.`}
                        </p>
                    ) : null}
                    {/^stale$/i.test(m.dataStatus) ? (
                        <MessageBar intent="warning">
                            <MessageBarBody>{`Database Hub marks this assessment as stale${m.uploadedAt ? `: it was uploaded ${formatDateTimeUtc(m.uploadedAt)}` : ""}. Azure Arc runs a new one every Sunday at 23:00 on ${name}'s clock; Run assessment in the portal starts one now.`}</MessageBarBody>
                        </MessageBar>
                    ) : null}
                    <p className="migration-headline">{migrationSentence(m)}</p>
                    <ul className="migration-targets" aria-label="Readiness per Azure SQL target">
                        {rows.map((row) => (
                            <li key={row.id}>
                                <Badge appearance="tint" color={badgeColor(row.readiness)}>
                                    {row.readiness}
                                </Badge>
                                <span>{row.azureTarget}</span>
                                {row.recommended ? <span className="migration-size">{row.recommended}</span> : null}
                                {row.readiness === "Not ready" ? (
                                    <Button size="small" appearance="transparent" className="ask-why" icon={<Sparkle16Filled />} onClick={() => askWhy(row)}>
                                        Ask why
                                    </Button>
                                ) : null}
                            </li>
                        ))}
                    </ul>
                    <p className="muted">{`A ready assessment isn't an issue, so Database Hub's issue lists don't show it. The details, with the recommended target, its size, and a monthly estimate: ${path.charAt(0).toLowerCase()}${path.slice(1)}`}</p>
                    {trend.length > 0 ? (
                        <>
                            <p className="muted">{`At each read in the history, at a session's stop, stop-demo.ps1 -SaveHistory, and each deploy, oldest first: ${trend.length} read${trend.length === 1 ? "" : "s"} in this period.`}</p>
                            <ol className="ex-trend" aria-label={`${name}'s readiness at each read in the period, oldest first`}>
                                {trend.map((r) => {
                                    const mark = readMark(r);
                                    const glyph = mark.known === 0 ? "○" : mark.ready === mark.known ? "✓" : "▲";
                                    return (
                                        <li key={r.readId} className={mark.known === 0 ? "ex-mark-none" : mark.ready === mark.known ? "ex-mark-all" : "ex-mark-some"}>
                                            <span aria-hidden="true">{glyph}</span>
                                            {`${formatDateTimeUtc(r.readAt)}: ${mark.text}`}
                                        </li>
                                    );
                                })}
                            </ol>
                        </>
                    ) : null}
                </div>
            ) : null}
        </VisualCard>
    );
}
