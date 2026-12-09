// The incident log's functions (ADR 0032, W2-b): incidentLogRead lists the entries for a caller tied to this app,
// incidentLogEntry reads one with every change, and incidentLogWrite keeps a change for an operator. The checks and the
// storage are in incident-log-core.ts, the deploy-time settings in incident-log.generated.ts and manage.generated.ts (the
// app's binding and its operators). The caller comes only from the Rayfin runtime (ctx.accessToken, verified again with
// the app's own keys), and the files are read and written with the Storage token the runtime mints for the function
// (ctx.Tokens.Storage), the app identity's: OneLake files in the demo's lakehouse.
// https://learn.microsoft.com/fabric/apps/functions-connect-external-resources
// Each handler spells out RayfinContext<...>: the runtime finds the context parameter by that annotation's text.
import { AudienceType, type RayfinContext, type UserDataFunctions } from "@microsoft/fabric-user-data-functions";

import { answerEntry, answerRead, answerWrite, type LogCall, type LogDeps } from "./incident-log-core.js";
import { INCIDENT_LOG_SETTINGS } from "./incident-log.generated.js";
import { MANAGE_SETTINGS } from "./manage.generated.js";

const deps: LogDeps = { fetch: (url, init) => fetch(url, init) };

function callOf(ctx: RayfinContext<Record<string, never>, AudienceType.Storage>): LogCall {
    return { token: ctx.accessToken, publishableKey: ctx.publishableKey, storageToken: () => ctx.Tokens.Storage };
}

export function registerIncidentLog(udf: UserDataFunctions): void {
    udf.func(
        "incidentLogRead",
        async (ctx: RayfinContext<Record<string, never>, AudienceType.Storage>) => {
            const answer = await answerRead(callOf(ctx), MANAGE_SETTINGS, INCIDENT_LOG_SETTINGS, deps);
            console.log(`incidentLogRead: ${answer.configured ? `${answer.entries.length} entries${answer.canWrite ? ", operator" : ""}${answer.reason ? "; with a reason" : ""}` : "not set up"}`);
            return answer;
        },
        [],
    );
    udf.func(
        "incidentLogEntry",
        async (entryId: string, ctx: RayfinContext<Record<string, never>, AudienceType.Storage>) => answerEntry(entryId, callOf(ctx), MANAGE_SETTINGS, INCIDENT_LOG_SETTINGS, deps),
        [],
    );
    udf.func(
        "incidentLogWrite",
        async (change: unknown, ctx: RayfinContext<Record<string, never>, AudienceType.Storage>) => {
            // The audit line: the verified caller's object ID, the entry, the change's number, and its hash; never text.
            let audit = "";
            const answer = await answerWrite(change, callOf(ctx), MANAGE_SETTINGS, INCIDENT_LOG_SETTINGS, { ...deps, audit: (line) => (audit = line) });
            console.log(`incidentLogWrite: ${answer.ok ? "kept" : "not kept"}${audit ? `; ${audit}` : ""}`);
            return answer;
        },
        [],
    );
}
