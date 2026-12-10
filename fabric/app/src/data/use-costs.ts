// The FinOps lens's data (W2-e), for the Costs page and the executive view: Cost Management's reads, the actual cost per
// day and per service, and the newest estimate at list price, in the period, with the sessions that ran in it. A model
// without the cost tables (a history from before 2026-12-09) is said apart from a read that failed.

import { useCallback, useMemo } from "react";

import { useApp } from "@/app-context";
import { costLens, isoDay, toCostEstimates, toCostReads, toCostRows, toServiceCosts, type CostLens } from "@/lib/finops";
import type { Plan } from "@/lib/scoreboard";
import { costByDayQuery, costByServiceQuery, costEstimatesQuery, costReadsQuery, costReadsSummaryQuery } from "./cost-history";
import type { QuerySpec } from "./queries";
import type { Row } from "./query-client";
import { isMissingInModel } from "./retry";
import { useQuery, type QueryState } from "./use-query";

export interface CostLensState {
    lens: CostLens | null;
    /** The history's model has no cost tables yet. */
    missing: boolean;
    /** The reads that failed for another reason, each named. */
    error: Error | null;
    loading: boolean;
    specs: QuerySpec[];
    refetch: () => void;
}

const NO_ROWS: readonly Row[] = [];
const rowsOf = (s: QueryState) => (s.data ?? s.stale)?.rows ?? NO_ROWS;

/** The lens over the filter's period, with `plans`' sessions on their days. */
export function useCostLens(plans: readonly Plan[]): CostLensState {
    const { filters } = useApp();
    const summarySpec = useMemo(() => costReadsSummaryQuery(), []);
    const readsSpec = useMemo(() => costReadsQuery(filters.window), [filters.window]);
    const daysSpec = useMemo(() => costByDayQuery(filters.window), [filters.window]);
    const servicesSpec = useMemo(() => costByServiceQuery(filters.window), [filters.window]);
    const estimatesSpec = useMemo(() => costEstimatesQuery(), []);
    const summary = useQuery(summarySpec);
    const reads = useQuery(readsSpec);
    const days = useQuery(daysSpec);
    const services = useQuery(servicesSpec);
    const estimates = useQuery(estimatesSpec);
    const states: Array<[QuerySpec, QueryState]> = [
        [summarySpec, summary],
        [readsSpec, reads],
        [daysSpec, days],
        [servicesSpec, services],
        [estimatesSpec, estimates],
    ];
    const missing = [summary, reads, days].some((s) => s.error !== undefined && isMissingInModel(s.error));
    const failed = states.filter(([, s]) => s.error !== undefined && !isMissingInModel(s.error));
    const error = !missing && failed.length > 0 ? new Error(`Some of the costs didn't load: ${failed.map(([spec, s]) => `${spec.title} (${(s.error as Error).message.replace(/\.$/, "")})`).join("; ")}.`) : null;
    const loaded = [summary, reads, days].every((s) => (s.data ?? s.stale) !== undefined);
    const summaryRows = rowsOf(summary);
    const readRows = rowsOf(reads);
    const dayRows = rowsOf(days);
    const serviceRows = rowsOf(services);
    const estimateRows = rowsOf(estimates);
    const window = filters.window;
    const lens = useMemo(() => {
        if (!loaded || missing) return null;
        const allReads = typeof summaryRows[0]?.Reads === "number" ? (summaryRows[0].Reads as number) : 0;
        return costLens({
            period: window ? { from: isoDay(window.from), to: isoDay(window.to) } : null,
            reads: toCostReads(readRows),
            rows: toCostRows(dayRows),
            services: toServiceCosts(serviceRows),
            estimates: toCostEstimates(estimateRows),
            plans,
            allReads,
        });
    }, [loaded, missing, summaryRows, readRows, dayRows, serviceRows, estimateRows, plans, window]);
    const { refetch: retrySummary } = summary;
    const { refetch: retryReads } = reads;
    const { refetch: retryDays } = days;
    const { refetch: retryServices } = services;
    const { refetch: retryEstimates } = estimates;
    const refetch = useCallback(() => {
        retrySummary();
        retryReads();
        retryDays();
        retryServices();
        retryEstimates();
    }, [retrySummary, retryReads, retryDays, retryServices, retryEstimates]);
    return {
        lens,
        missing,
        error,
        loading: states.some(([, s]) => s.loading),
        specs: [summarySpec, readsSpec, daysSpec, servicesSpec, estimatesSpec],
        refetch,
    };
}
