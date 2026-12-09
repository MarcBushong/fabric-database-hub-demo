// One of the session control's runs, followed to its end (ADR 0029): the Manage page and Ask's proposal cards (ADR 0032)
// show its real state, a failure included.

import { useEffect, useState } from "react";

import type { ManageJobAnswer } from "./manage-client";

/** Polls one of the control's runs until it ends (every 10 seconds, then every 30 after two minutes), for its real state. */
export function useControlRun(id: string | null, read: ((jobInstance: string) => Promise<ManageJobAnswer>) | undefined): ManageJobAnswer | null {
    const [state, setState] = useState<{ id: string; answer: ManageJobAnswer } | null>(null);
    useEffect(() => {
        if (!id || !read) return;
        let alive = true;
        let polls = 0;
        let timer: ReturnType<typeof setTimeout> | undefined;
        const next = () => {
            polls += 1;
            if (alive && polls < 240) timer = setTimeout(poll, polls < 12 ? 10_000 : 30_000);
        };
        const poll = () => {
            read(id).then(
                (answer) => {
                    if (!alive) return;
                    setState({ id, answer });
                    if (answer.status === "NotStarted" || answer.status === "InProgress" || answer.status === "Unknown") next();
                },
                () => next(),
            );
        };
        poll();
        return () => {
            alive = false;
            if (timer) clearTimeout(timer);
        };
    }, [id, read]);
    return state && state.id === id ? state.answer : null;
}
