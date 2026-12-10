# Architecture decision records

This folder holds the architecture decision records (ADRs) for the Fabric Database Hub hybrid SQL demo. Each ADR records one decision, the options considered, and the evidence behind it.

The ADRs follow the approved implementation plan, including **Revision 2** (plan §9: Contributor-minimum permissions, one-click deployment, the live-activity notebook, and cost and GitHub optimizations). Where Revision 2 conflicts with earlier plan sections, Revision 2 wins, and the ADRs reflect it.

## Conventions

- **Numbering:** four digits, never reused. A changed decision gets a new ADR that supersedes the old one.
- **Status:** `Proposed` → `Accepted` → (`Superseded by ADR-nnnn` | `Deprecated`). An ADR is accepted when the pull request that adds it merges.
- **Decision source:**
  - **User-directed:** decided by the repo owner (plan §5 questions Q0–Q8, and the Revision 2 request in plan §9). These aren't reopened without the owner.
  - **Engineering:** decided by the implementer within the approved plan. A later ADR can supersede it.
- **Validation pending:** some decisions rest on behavior the docs don't cover, such as Arc on a nested Hyper-V guest. Those ADRs name the live check that proves or disproves them and the phase that runs it. Until that check passes, the capability is reported as preview or **Manual action required**, never as **Pass**.
- **Sources:** every factual claim cites official documentation with the date it was checked. Previews change, so re-check a cited page before you implement against it.

## Index

| ADR | Title | Source | Status |
|---|---|---|---|
| [0001](0001-iac-bicep-avm-compiled-arm.md) | Infrastructure as code with Bicep, Azure Verified Modules, and a compiled `azuredeploy.json` | Engineering | Accepted |
| [0002](0002-resource-group-topology.md) | One demo resource group plus a control resource group | Engineering (Q4c, §9.1) | Accepted |
| [0003](0003-t2-host-size-security-type-bootstrap.md) | T2 host size, security type, and bootstrap state machine | Engineering | Accepted; validated live, except the Trusted Launch host test; Phase 28 amendment (chunk hygiene that doesn't stall) unit-tested |
| [0004](0004-guest-imds-isolation.md) | Isolating the nested guest from IMDS and the wire server | User-directed (Q5b) | Accepted; validated live, except the port-ACL-only test |
| [0005](0005-arc-onboarding-authentication.md) | Arc onboarding authentication | Engineering (§9.1) | Accepted; validated live with the operator's token |
| [0006](0006-sql-editions-and-licensing.md) | SQL Server editions, guest OS, and licensing | User-directed (Q1, Q2, §9.2; the guided stop, 2026-10-29) | Accepted; Phase 28 amendment (one command, one guided stop) not yet run live |
| [0007](0007-networking-modes-and-egress.md) | Networking modes and egress strictness | User-directed (Q4b, Q5) | Accepted |
| [0008](0008-identity-rbac-abac.md) | Identity and permissions: the Contributor-only model | User-directed (§9.1, Q4d; the nightly safety stop's exception, 2026-11-05) | Accepted; amended 2026-11-05 ([ADR 0024](0024-nightly-safety-stop.md)) |
| [0009](0009-secrets-handling.md) | Secrets handling | Engineering (§9.1); the guest's one automatic sign-in, owner-approved 2026-10-29 | Accepted; Phase 28 amendment not yet run live |
| [0010](0010-workload-generator-technology.md) | Workload generator technology and delivery | Engineering | Accepted; amended 2026-11-20 (the Incident RCA observer's event session, [ADR 0031](0031-incident-rca.md)) |
| [0011](0011-control-surface-priority.md) | One orchestrator and the demo control surface | Engineering (§9.2) | Accepted |
| [0012](0012-validation-model.md) | Validation model and status taxonomy | Engineering | Accepted |
| [0013](0013-agent-experience.md) | Agent experience: in-Hub Database Agent first, skills as fallback | User-directed (Q3) | Accepted, validation pending (the owner's rehearsal) |
| [0014](0014-notebook-role-and-capacity.md) | Notebooks, their roles, and the Fabric capacity dependency | User-directed (Q0, Q7, §9.3) | Accepted |
| [0015](0015-mirroring-deferral.md) | Fabric mirroring deferred from v1 | User-directed (Q2c) | Accepted |
| [0016](0016-cost-profiles.md) | Cost profiles, ceilings, and guardrails | User-directed (Q6, §9.4) | Accepted |
| [0017](0017-outbound-access.md) | Outbound internet access for the VM subnets | Engineering (Phase 5) | Accepted |
| [0018](0018-fast-redeploy-parallel-tracks-golden-snapshot.md) | Fast redeploy: parallel tracks and a T2 golden snapshot | User-directed (2026-10-21, 2026-10-29), with the coordinator's guardrails | Accepted; Phase 28 amendment (one command, the clock with T4) not yet run live |
| [0019](0019-t4-postgresql-flexible-server.md) | T4, an Azure Database for PostgreSQL flexible server | User-directed (2026-10-23), with the coordinator's decisions; the General Purpose fallback, the owner's decision (2026-11-02) | Accepted; validated live on 2026-10-26; Phase 28's Burstable fallback and its General Purpose follow-up not yet run live |
| [0020](0020-on-demand-activity-control.md) | On-demand activity control from a Fabric notebook | User-directed (2026-10-23, 2026-10-26) | Accepted, validation pending (the live setup and test) |
| [0021](0021-fabric-resources-by-name.md) | Fabric resources by name, resolved at run time, and created when missing | User-directed (2026-10-26), with the coordinator's decisions | Accepted; the create path's live check runs after the merge |
| [0022](0022-public-repository-and-github-actions-hardening.md) | A public repository, and GitHub Actions hardened for it | User-directed (2026-10-26, 2026-10-27), with the coordinator's decisions | Accepted; the GitHub settings and a live Actions run pending until the public repository exists |
| [0023](0023-first-run-automation.md) | First-run automation: `init.ps1`, the P6 group, the Rayfin sign-in, and opt-in capacity and history steps | User-directed (2026-10-26, 2026-10-27, 2026-11-09), with the coordinator's decisions | Accepted; live check of `init.ps1` read-only, the rest pending; Phase 28: `deploy.ps1` runs the first run; 2026-11-09: the Rayfin CLI deploys with the Azure CLI's tokens, its own sign-in only as the fallback |
| [0024](0024-nightly-safety-stop.md) | The nightly safety stop: every database stopped or checked each night, with a stop-only role | User-directed (2026-11-05, 2026-11-09), with engineering detail; an owner-approved exception to ADR 0008 | Accepted; ran live from 2026-11-06; amended 2026-11-09 (each link's scope read by its ID, and T4 stopped at the T3 check), unit-tested |
| [0025](0025-t4-read-replica.md) | T4's read replica, created for each session | User-directed (2026-11-13, "Postgres HA/DR"), with the lifecycle chosen from a live probe and approved within the owner's delegated scope | Accepted; probe live on 2026-11-13; live deployment results in the ADR |
| [0026](0026-one-run-all-session.md) | One Run all for a whole demo session | User-directed (2026-11-14: one notebook, one thing to run; no GitHub Actions for a demo), with the design and the control identity's grant approved for the user by the coordinator | Accepted; live validation in the ADR |
| [0027](0027-t5-cosmos-db.md) | T5, an Azure Cosmos DB for NoSQL account | User-directed (2026-11-18: Database Hub GA's Cosmos DB coverage, one click and repeatable), with the coordinator's decisions (a private endpoint in both modes, since 2026-11-21 only when something needs it; the free tier when it's free) | Accepted; live validation in the ADR |
| [0028](0028-ask-copilot-in-the-insights-app.md) | Ask: GitHub Copilot chat in the Insights app, on each viewer's own Copilot | User-directed (2026-11-17 and 18: the in-app chat "is a must and a gamechanger", one click and repeatable), with the coordinator's decisions on sign-in, the image, the live estate, and user steps | Accepted; Phase 0 live evidence in the ADR; the in-browser check waits for the owner's rehearsal |
| [0029](0029-insights-app-dba-console.md) | The Insights app as a DBA console: Fluent 2, the DBA's information architecture, history and live, and bounded Manage actions | User-directed (2026-11-18: "a DBA's dream app", the in-app Copilot, demo it yourself); Manage's write path decided for the user by the coordinator (A, with C as the fallback) | Proposed; Manage's sending mode is built, and confirmed live after the identity proof |
| [0030](0030-insights-app-mission-control.md) | The Insights app's own look, and what only it can show: Mission Control, the "Did we catch it?" scoreboard, the business lens, the postmortem, the replay, and the kiosk | User-directed (2026-11-19: "things the Database Hub standalone can't and visually different", Wave 1 now); the palette is the owner's (earth tones on cream, 2026-11-23), and the dark default the coordinator's call, for the owner to confirm | Proposed; built and tested in the preview, seen deployed in the release's final tests |
| [0031](0031-incident-rca.md) | Incident RCA from saved history, blind, with the chat as the first-line investigator | User-directed (2026-11-20: the blocking chain "and what was the first one", the chat as "the first base investigation and extended DBA assistant", and a real DBA's view: blind detection), with the coordinator's recorded decisions | Proposed; Phase 1 building against the evidence contract in `rca/` |
| [0032](0032-copilot-actions-and-incident-log.md) | Ask proposes one of the session control's actions and an operator confirms it; and the incident log, in the demo's lakehouse | User-directed (2026-12-09: "do all the suggestions", Feature Enhancements 2's W2-a and W2-b), with the coordinator's decisions at its design gate | Accepted; built and tested, and proven live once the owner's browser run shows it |

## Template

Copy this when you add an ADR.

```markdown
# ADR nnnn: Title

- **Status:** Proposed
- **Date:** YYYY-MM-DD
- **Decision source:** User-directed (Qn) | Engineering
- **Related:** ADR-nnnn, docs/...

## Context

The forces at play, with citations.

## Decision drivers

The criteria used to compare the options.

## Considered options

1. Option A
2. Option B

## Decision

The option chosen, stated so someone can implement it.

## Consequences

What gets easier, what gets harder, and which risks are accepted.

## Validation

How we'll know the decision works, and which phase checks it.

## Sources

Official documentation only, with the date you checked it.
```
