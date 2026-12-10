// The history's reads of T2's migration readiness (item 10), for the migration card and the executive view: every read up
// to the period's last day, the newest first, and the period's own for its trend. A model without the table (a history
// from before 2026-12-09) is said apart from a read that failed, so the views fall back to the verdict saved at deploy.

import { useMemo } from "react";

import { useApp } from "@/app-context";
import type { QuerySpec } from "./queries";
import type { Row } from "./query-client";
import { readinessReadsQuery, toReadinessReads, type ReadinessRead } from "./readiness-history";
import { isMissingInModel } from "./retry";
import { useQuery } from "./use-query";

export interface ReadinessHistory {
    spec: QuerySpec;
    /** Every read up to the period's last day, newest first: the first is the latest verdict. */
    reads: ReadinessRead[];
    /** The reads in the period, newest first: its trend. */
    inPeriod: ReadinessRead[];
    latest: ReadinessRead | null;
    /** The history's model has no Migration Readiness table yet. */
    missing: boolean;
    /** A read that failed for another reason. */
    error: Error | null;
    loading: boolean;
    refetch: () => void;
}

const NO_ROWS: readonly Row[] = [];

export function useReadinessReads(): ReadinessHistory {
    const { filters } = useApp();
    const spec = useMemo(() => readinessReadsQuery(filters.window), [filters.window]);
    const state = useQuery(spec);
    const rows = (state.data ?? state.stale)?.rows ?? NO_ROWS;
    const reads = useMemo(() => toReadinessReads(rows), [rows]);
    const from = filters.window?.from.getTime() ?? null;
    const inPeriod = useMemo(() => (from === null ? reads : reads.filter((r) => r.readAt.getTime() >= from)), [reads, from]);
    const missing = state.error !== undefined && isMissingInModel(state.error);
    return { spec, reads, inPeriod, latest: reads[0] ?? null, missing, error: missing ? null : (state.error ?? null), loading: state.loading, refetch: state.refetch };
}
