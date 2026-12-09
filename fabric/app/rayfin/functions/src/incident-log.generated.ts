// The incident log's settings (ADR 0032). scripts/configure-fabric-app.ps1 writes the real ones into the deploy stage
// (out/fabric-app): the demo's Fabric workspace and its lakehouse, never a secret. Git holds this empty placeholder, so the
// log says it isn't set up.
import type { IncidentLogSettings } from "./incident-log-core.js";

export const INCIDENT_LOG_SETTINGS: IncidentLogSettings = {
    workspaceId: "",
    lakehouseId: "",
};
