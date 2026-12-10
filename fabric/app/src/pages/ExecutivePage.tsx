// The executive view (W2-c, ADR 0030's amendment of 2026-12-09, Wave 2's views): one plain-language page about a session,
// the latest by default, with Mission Control's session picker. ContosoCare's services and their incidents come from the
// evidence alone: the telemetry, Azure Monitor's metrics, and the blind investigation's incidents. The band graded against
// the answer key is its own labeled block. T2's readiness and the demo's cost cover the period.

import { useMemo } from "react";
import { Button } from "@fluentui/react-components";
import { Money20Regular, TextBulletListTree20Regular, Trophy20Regular, Tv20Regular } from "@fluentui/react-icons";

import { useApp } from "@/app-context";
import { EmptyState } from "@/components/EmptyState";
import { VisualCard } from "@/components/VisualCard";
import type { ColumnSpec } from "@/data/queries";
import { readSourceText } from "@/data/readiness-history";
import { moneyText } from "@/lib/finops";
import { shareText } from "@/lib/executive";
import { formatDateTimeUtc, formatDayUtc, formatTimeUtc } from "@/lib/format";
import { CostSummary, GradedBandView, IncidentSummary, ReadinessSummary, ServiceStrips } from "@/mission/ExecutiveParts";
import { enterFullscreen } from "@/mission/kiosk";
import { LoadNotice, MissingSession, PlanPicker } from "@/mission/parts";
import { useExecutive } from "@/mission/use-executive";
import { useMission } from "@/mission/use-mission";
import { PageHeader } from "@/shell/PageHeader";

import "@/mission/mission.css";
import "@/styles/wave2.css";

const SERVICE_COLUMNS: ColumnSpec[] = [
    { key: "service", label: "ContosoCare service", kind: "text" },
    { key: "target", label: "Target", kind: "text" },
    { key: "health", label: "Its minutes, from the evidence", kind: "text" },
    { key: "healthyMin", label: "Healthy (min)", kind: "int" },
    { key: "incidentMin", label: "In an incident (min)", kind: "int" },
    { key: "noDataMin", label: "No data (min)", kind: "int" },
];

const INCIDENT_COLUMNS: ColumnSpec[] = [
    { key: "start", label: "From (UTC)", kind: "datetime" },
    { key: "target", label: "Target", kind: "text" },
    { key: "what", label: "In business words", kind: "text" },
    { key: "evidence", label: "Measured signal", kind: "text" },
    { key: "cleared", label: "Time to clear (min)", kind: "minutes" },
    { key: "source", label: "Seen in", kind: "text" },
];

const READ_COLUMNS: ColumnSpec[] = [
    { key: "readAt", label: "Read at (UTC)", kind: "datetime" },
    { key: "by", label: "Read by", kind: "text" },
    { key: "ready", label: "Ready for", kind: "text" },
    { key: "notReady", label: "Not ready for", kind: "text" },
];

const COST_COLUMNS: ColumnSpec[] = [
    { key: "what", label: "What", kind: "text" },
    { key: "cost", label: "Actual cost, as Cost Management reports it", kind: "text" },
    { key: "status", label: "Read", kind: "text" },
];

export default function ExecutivePage() {
    const { view, setView, navigate, runtime, rca } = useApp();
    const data = useMission(0, { sessionsOnly: true });
    const ex = useExecutive(data);
    const { plan } = data;
    const windowText = plan ? `${formatDayUtc(plan.start)} ${formatTimeUtc(plan.start)}–${formatTimeUtc(plan.end)} UTC` : "";
    const serviceRows = useMemo(
        () => ex.services.map((s) => ({ service: s.service, target: s.target, health: shareText(s), healthyMin: s.healthyMin, incidentMin: s.incidentMin, noDataMin: s.noDataMin })),
        [ex.services],
    );
    const incidentRows = useMemo(
        () => ex.lines.map((l) => ({ start: l.incident.start.toISOString(), target: l.incident.target, what: l.headline, evidence: l.evidence, cleared: l.clearedMin, source: l.incident.source })),
        [ex.lines],
    );
    const readRows = useMemo(
        () =>
            ex.readiness.inPeriod.map((r) => {
                const ready = Object.entries(r.targets).filter(([, v]) => v === "Ready").map(([k]) => k);
                const notReady = Object.entries(r.targets).filter(([, v]) => v !== "Ready").map(([k]) => k);
                return { readAt: r.readAt.toISOString(), by: readSourceText(r.source), ready: ready.join(", "), notReady: notReady.join(", ") };
            }),
        [ex.readiness.inPeriod],
    );
    const lens = ex.costs.lens;
    const costRows = lens
        ? [
              ...(ex.sessionCost ? [{ what: `${ex.sessionCost.label}'s day`, cost: ex.sessionCost.status === "notread" ? "Not read" : moneyText(ex.sessionCost.total), status: ex.sessionCost.status }] : []),
              { what: "The period", cost: moneyText(lens.total), status: `${lens.days.filter((d) => d.status !== "notread").length} of ${lens.days.length} days read` },
          ]
        : [];
    const goKiosk = () => {
        enterFullscreen(document.documentElement);
        navigate("kiosk", { session: view.session });
    };

    return (
        <div className="page ex-page">
            <PageHeader
                title="Executive summary"
                description={plan ? `${plan.label} · ${windowText}` : "A session in plain words: ContosoCare's services, its incidents, T2's readiness, and the demo's cost."}
                actions={
                    <>
                        <PlanPicker id="ex-plan" plans={data.plans} value={plan?.key ?? null} onChange={(key) => setView({ session: key, replay: null })} />
                        <Button size="small" icon={<Tv20Regular />} onClick={goKiosk}>
                            Kiosk
                        </Button>
                    </>
                }
            />
            <LoadNotice error={data.loadError} onRetry={data.refetch} />
            {plan && ex.window ? (
                <>
                    <section className="span-12 panel ex-headline" aria-label="The session in a sentence">
                        <p className="ex-kicker">ContosoCare · Executive summary</p>
                        <h2>{ex.headline}</h2>
                        <p className="ex-note">{`From the history as of ${formatDateTimeUtc(plan.end)} and after: a session's plan reaches it at its end. The services and their incidents are measured from the evidence alone; the grading below is labeled.`}</p>
                    </section>

                    <VisualCard
                        id="executive.services"
                        className="span-12"
                        title="Each service's health"
                        subtitle={`Each ContosoCare service over the session's minutes and the ${Math.round((ex.window.to.getTime() - plan.end.getTime()) / 60000)} after it, from its telemetry and Azure Monitor's metrics, with the blind investigation's incidents: its share of the measured minutes without one.`}
                        specs={data.askSpecs}
                        loading={data.loading && ex.services.every((s) => s.healthyShare === null)}
                        table={{ columns: SERVICE_COLUMNS, rows: serviceRows, caption: "Each service's minutes" }}
                        summary={ex.services.map((s) => `${s.service}: ${shareText(s)}`).join(". ")}
                        askPrompt="How did ContosoCare's services do in this session, from their measurements, and which needs attention first?"
                    >
                        <ServiceStrips services={ex.services} from={ex.window.from} to={ex.window.to} sessionEnd={plan.end} />
                    </VisualCard>

                    <VisualCard
                        id="executive.incidents"
                        className="span-12"
                        title="Incidents, found and cleared"
                        subtitle="The blind investigation's incidents in the session's minutes, as the postmortem's Cause reads them: the three longest in business words, each with its time to clear, from its first sample at its level to its first sample back under."
                        specs={ex.rcaQueries}
                        loading={ex.investigation.state === "loading"}
                        table={{ columns: INCIDENT_COLUMNS, rows: incidentRows, caption: "The investigation's incidents" }}
                        summary={ex.longest.map((l) => l.headline).join(". ") || "No incident listed."}
                        askPrompt="Which of these incidents hurt ContosoCare most, and what caused them?"
                        ask={{ specs: [], table: { columns: INCIDENT_COLUMNS, rows: incidentRows, caption: "The investigation's incidents" } }}
                    >
                        <IncidentSummary
                            investigation={ex.investigation}
                            lines={ex.lines}
                            longest={ex.longest}
                            actions={
                                rca === true ? (
                                    <Button size="small" icon={<TextBulletListTree20Regular />} onClick={() => navigate("rca")}>
                                        Root cause
                                    </Button>
                                ) : null
                            }
                        />
                    </VisualCard>

                    {ex.band ? (
                        <div className="span-12">
                            <GradedBandView
                                band={ex.band}
                                loading={data.loading}
                                scoreError={data.scoreError}
                                faults={plan.faults.length}
                                actions={
                                    <Button size="small" icon={<Trophy20Regular />} onClick={() => navigate("scoreboard", { session: view.session })}>
                                        Scoreboard
                                    </Button>
                                }
                            />
                        </div>
                    ) : null}

                    <VisualCard
                        id="executive.readiness"
                        className="span-6"
                        title="T2's migration readiness"
                        subtitle="The latest read of T2's assessment by Azure Arc, at a session's stop or a deploy, and one mark per read in the period."
                        specs={[ex.readiness.spec]}
                        loading={ex.readiness.loading && ex.readiness.reads.length === 0}
                        table={{ columns: READ_COLUMNS, rows: readRows, caption: "T2's readiness reads" }}
                        summary={ex.readiness.latest ? `T2's readiness read ${formatDateTimeUtc(ex.readiness.latest.readAt)}.` : "No readiness read in the history."}
                        askPrompt="Is T2 ready to migrate to Azure SQL, and has that changed?"
                    >
                        <ReadinessSummary readiness={ex.readiness} saved={runtime.t2Migration} />
                    </VisualCard>

                    <VisualCard
                        id="executive.cost"
                        className="span-6"
                        title="The demo's Azure cost"
                        subtitle="The session's day and the period, as Cost Management reports them. A session's cost is its day's: the Query API is daily."
                        specs={ex.costs.specs}
                        loading={ex.costs.loading && !lens}
                        table={{ columns: COST_COLUMNS, rows: costRows, caption: "The demo's actual cost" }}
                        summary={costRows.map((r) => `${r.what}: ${r.cost}`).join(". ") || "No cost read."}
                        askPrompt="What did the demo cost in this period, and what drove it?"
                    >
                        <CostSummary
                            costs={ex.costs}
                            session={ex.sessionCost}
                            actions={
                                <Button size="small" icon={<Money20Regular />} onClick={() => navigate("costs")}>
                                    Costs
                                </Button>
                            }
                        />
                    </VisualCard>
                </>
            ) : data.missingSession ? (
                <MissingSession session={data.missingSession} onAllHistory={() => setView({ window: "all" })} onLatest={() => setView({ session: null, replay: null })} />
            ) : !data.loading ? (
                <EmptyState title={data.error ? "The sessions couldn't load" : "No session in this period"}>
                    <p>{data.error ? data.error.message : "Run all in NB_DatabaseHub_Control runs a session; it's summarized here when it ends. Or pick All history above."}</p>
                </EmptyState>
            ) : null}
        </div>
    );
}
