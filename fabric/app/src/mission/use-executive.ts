// The executive view's data (W2-c), for its page and the kiosk's scene: the blind investigation of the session's minutes
// (find_incidents, as the postmortem's Cause reads them), each service's minutes from its telemetry and metrics, the band
// graded against the answer key from the scoreboard's own scores, T2's readiness, and the demo's cost.

import { useContext, useEffect, useMemo, useState } from "react";

import { useApp } from "@/app-context";
import type { QuerySpec } from "@/data/queries";
import { useCostLens, type CostLensState } from "@/data/use-costs";
import { QueryClientContext } from "@/data/use-query";
import { useReadinessReads, type ReadinessHistory } from "@/data/use-readiness";
import { filterTargetOf } from "@/lib/estate";
import {
    coverageOf,
    gradedBand,
    headlineOf,
    incidentLines,
    longestIncidents,
    serviceHealth,
    toBlindIncidents,
    type GradedBand,
    type IncidentLine,
    type Investigation,
    type ServiceHealth,
} from "@/lib/executive";
import type { SessionCost } from "@/lib/finops";
import { causeWindow, nextSessionStart } from "@/lib/postmortem";
import { ESTATE_TARGETS } from "@/lib/view-state";
import { createRcaClient } from "@/rca/client";
import { emptyListText } from "@/rca/view/facts";
import type { MissionData } from "./use-mission";

const message = (err: unknown) => (err instanceof Error ? err.message : String(err)).replace(/\.$/, "");

interface Investigated {
    key: string;
    value: Investigation;
    queries: QuerySpec[];
}

/** find_incidents over the minutes, once per window; nothing without the RCA tables, which the view says. */
export function useBlindIncidents(window: { from: Date; to: Date } | null): { investigation: Investigation; queries: QuerySpec[] } {
    const { rca, rcaError } = useApp();
    const queryClient = useContext(QueryClientContext);
    const key = window ? `${window.from.toISOString()}|${window.to.toISOString()}` : "";
    const [done, setDone] = useState<Investigated | null>(null);
    useEffect(() => {
        if (!window || rca !== true || !queryClient) return;
        let alive = true;
        const asked = `${window.from.toISOString()}|${window.to.toISOString()}`;
        const client = createRcaClient(queryClient, { timeZone: "UTC" });
        const run = async (): Promise<Investigation> => {
            try {
                const tools = await client.tools();
                const found = await tools.investigate("find_incidents", { from: window.from.toISOString(), to: window.to.toISOString() });
                if (typeof found === "string") return { state: "error", reason: found };
                const none = found.episodes.length === 0 ? emptyListText(found, (at) => `${at.toISOString().slice(11, 16)} UTC`) : undefined;
                return { state: "done", incidents: toBlindIncidents(found), ...(none ? { none } : {}), notCaptured: [...new Set(found.notCaptured)] };
            } catch (err) {
                return { state: "error", reason: `${message(err)}.` };
            }
        };
        void run().then((value) => {
            if (!alive) return;
            const seen = new Set<string>();
            const queries = client
                .drainLogs()
                .filter((log) => !seen.has(log.query) && Boolean(seen.add(log.query)))
                .map((log, i): QuerySpec => ({ id: `rca-${i}`, title: `Incident RCA: ${log.table}`, dax: log.query, rowLimit: 0, columns: [] }));
            setDone({ key: asked, value, queries });
        });
        return () => {
            alive = false;
        };
        // `key` stands for the window.
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [key, rca, queryClient]);
    if (!window) return { investigation: { state: "off", reason: "there's no session in view." }, queries: [] };
    if (rca === false) return { investigation: { state: "off", reason: "this history's model has no Incident RCA tables yet, and ./scripts/deploy.ps1 adds them." }, queries: [] };
    if (rca !== true) return { investigation: rcaError ? { state: "error", reason: `the check of the Incident RCA's tables failed: ${message(rcaError)}.` } : { state: "loading" }, queries: [] };
    return done && done.key === key ? { investigation: done.value, queries: done.queries } : { investigation: { state: "loading" }, queries: [] };
}

export interface ExecutiveData {
    /** The minutes investigated: the session's, and its telemetry's lag after it. */
    window: { from: Date; to: Date } | null;
    headline: string;
    investigation: Investigation;
    /** The investigation's own queries, for Show DAX. */
    rcaQueries: QuerySpec[];
    lines: IncidentLine[];
    longest: IncidentLine[];
    services: ServiceHealth[];
    /** Graded against the answer key: null without a session. */
    band: GradedBand | null;
    readiness: ReadinessHistory;
    costs: CostLensState;
    /** The session's days' actual cost. */
    sessionCost: SessionCost | null;
}

export function useExecutive(data: MissionData): ExecutiveData {
    const { view } = useApp();
    const { plan, plans } = data;
    const window = useMemo(() => (plan ? causeWindow(plan, nextSessionStart(data.allPlans, plan)) : null), [plan, data.allPlans]);
    const { investigation, queries } = useBlindIncidents(window);
    const targets = useMemo(() => ESTATE_TARGETS.filter((t) => view.targets.includes(filterTargetOf(t))), [view.targets]);
    const incidents = useMemo(() => (investigation.state === "done" ? investigation.incidents.filter((e) => targets.includes(e.target)) : []), [investigation, targets]);
    const coverage = useMemo(() => (window ? coverageOf({ bins: data.bins, postgres: data.postgres, cosmos: data.cosmos }, window.from, window.to) : []), [window, data.bins, data.postgres, data.cosmos]);
    const services = useMemo(() => (window ? serviceHealth(targets, incidents, coverage, window.from, window.to) : []), [window, targets, incidents, coverage]);
    const lines = useMemo(() => (window ? incidentLines(incidents, window.to) : []), [incidents, window]);
    const longest = useMemo(() => longestIncidents(lines, 3), [lines]);
    const shown: Investigation = investigation.state === "done" ? { ...investigation, incidents } : investigation;
    const headline = plan && window ? headlineOf({ services: services.length, start: plan.start, end: plan.end, investigation: shown, readTo: window.to }) : "";
    // The only part that reads the answer key: the scoreboard's own scores of the session's faults, in its labeled band.
    const band = useMemo(() => (plan ? gradedBand(data.scores) : null), [plan, data.scores]);
    const readiness = useReadinessReads();
    const costs = useCostLens(plans);
    const sessionCost = plan ? (costs.lens?.sessions.find((s) => s.key === plan.key) ?? null) : null;
    return { window, headline, investigation: shown, rcaQueries: queries, lines, longest, services, band, readiness, costs, sessionCost };
}
