# How it works

How the demo works, for whoever shows it: a run sheet with one line per step, then how the data travels, in three versions. Each step says what's Database Hub's own and what the demo adds, where its data comes from, how it's queried and moved, where it lands, and how it signs in. The [demo walkthrough](demo-walkthrough.md) has the presenter's scripts, and the [architecture](architecture.md) has every part's details.

> **Preview disclosure:** Database Hub is generally available (2026-11-17). Copilot, Database Agents, alerts, and SQL Server on Azure VM monitoring are previews, as are unified inventory, the Arc SQL monitoring setting, the telemetry endpoint, and Fabric Apps, which the Insights app is built on, so their behavior can change ([what's generally available, and what's a preview](limitations.md#preview-disclosures)).

## The picture

```mermaid
flowchart LR
  T2["T2: on-premises SQL Server<br/>(simulated)"] --> ARC["Azure Arc<br/>SQL Server extension"]
  ARC -->|"telemetry"| TEL["Microsoft's telemetry store<br/>(up to 7 days)"]
  SQL["T1: SQL Server on a VM<br/>T3: Azure SQL Database"] -->|"telemetry"| TEL
  PGC["T4: PostgreSQL<br/>T5: Cosmos DB"] -->|"metrics"| MON["Azure Monitor"]
  TEL --> HUB["Database Hub, live<br/>with Copilot and agents"]
  MON --> HUB
  OBS["RCA observer<br/>on the VMs"] -->|"evidence"| RB["Run all's runbook"]
  MON -->|"T4, T5 metrics"| RB
  RB --> NB["Fabric notebook<br/>at the session's end"]
  TEL -->|"KQL"| NB
  NB --> LAKE["OneLake<br/>Delta tables"]
  LAKE -->|"DAX, as the viewer"| APP["Insights app<br/>and Ask, its Copilot chat"]
```

Database Hub is the live view, over Microsoft's telemetry store and Azure Monitor. Everything from the RCA observer to the Insights app is the demo's own: it keeps each session's history past the telemetry's 7 days, and explains what went wrong.

## The run sheet

**Out of the box** means Database Hub, Azure, or the database engine as shipped. **Added on top** means the demo sets up or drives a built-in feature. **Net new** means the demo built it.

| # | Show | Out of the box, or added | Data: source → query → move → lands | Sign-in and permissions |
|---|---|---|---|---|
| 1 | **Start:** Run all in `NB_DatabaseHub_Control` | **Net new:** the demo's session control (the notebook, an Automation runbook, its webhook, and a Key Vault). Database Hub has nothing like it | The notebook reads the webhook's URL from the control vault → sends the session's request through the webhook → the runbook starts the VMs and T4, creates T4's read replica and T5's container, and sets each target's activity through managed Run Command → the workload runner (on T1 for T1, T3, T4, and T5; in T2's guest for T2) runs the incidents → the session's status lands in a vault secret, which the notebook follows and prints as the presenter's guide | **You:** Contributor on the Fabric workspace, and Key Vault Secrets User on the control vault's three secrets, granted once. **The runbook:** its own managed identity, with custom roles at the demo resource group, its Automation account, and two of the vault's secrets |
| 2 | **Database Hub's Overview:** What needs attention, then Recent signal changes | **Out of the box.** **Added on top:** the five targets, with their monitoring on, and incidents to find | T1's, T2's, and T3's monitoring uploads performance data over HTTPS → Microsoft's managed Azure Data Explorer store, kept up to 7 days; Azure Resource Graph holds the inventory, and Azure Monitor T4's and T5's metrics → Database Hub queries them live, as you → shown in the Fabric portal; nothing lands in your workspace | Your own sign-in: a Fabric Free license, Database Hub's tenant setting, and Reader on the subscription; you see only what your Azure access allows. Database Hub's own views need no Fabric capacity |
| 3 | **T2 through Arc:** `arcsql01` and its migration readiness | **Out of the box:** SQL Server enabled by Azure Arc, its monitoring and migration assessment, and Database Hub's pages. **Added on top:** a simulated on-premises server (a nested Hyper-V guest), onboarded to Arc with monitoring and the assessment turned on automatically | `arcsql01`'s performance data → Arc's SQL Server extension → HTTPS out through the host's NAT to `*.<region>.arcdataservices.com` → Microsoft's telemetry store; the weekly, free migration assessment → `arcsql01`'s SQL Server - Azure Arc resource → Database Hub reads both | Arc onboarding uses your Azure token once (with `assignRoles`, a least-privilege onboarding identity's instead), and the scripts then remove it from the VMs. Viewers who aren't Contributors need Reader, and **Azure Hybrid Database Administrator - Read Only Service Role** for T2's performance data |
| 4 | **Performance** during an incident | **Out of the box:** the charts (T1's monitoring is a preview). **Added on top:** the incidents, from the demo's workload runner, and monitoring turned on: T1's SQL IaaS Agent extension setting and T3's database property | T1's SQL IaaS Agent extension and T3 upload performance data to the telemetry store, as T2's Arc extension does; T4 and T5 report Azure Monitor metrics → Database Hub charts them, queried as you; the telemetry arrives 3 to 15 minutes after the activity | Reader on the subscription. The telemetry store is Microsoft's, outside your subscription and workspace, so there's no Log Analytics workspace to deploy |
| 5 | **Copilot in Database Hub** (preview) | **Out of the box.** **Added on top:** a prompt pack, and Run all's guide, which prints prompts with each session's names and times | The signals Database Hub's pages show → Copilot answers in Database Hub → on screen; the demo feeds it nothing, and you type the prompts | Your own sign-in. It runs on the workspace's Fabric capacity, with Copilot's tenant settings on |
| 6 | **The Database Agent loop on T3** (preview) | **Out of the box:** Database Agents, Copilot, Query Store, and automatic tuning. **Added on top:** the plan regression, automatic tuning held off so the agent sees it, and the response a DBA would make | T3's query regresses to a scanning plan → about 15 minutes later, Database Agents raises an issue in Database Hub → Copilot explains it (**Explain why**, **Analyze slow query**) → at 85% of the beat, Run all's T3 run forces the last good plan through Query Store → T3's CPU falls in the telemetry; its CPU before and after lands in the history as a finding | Selecting T3 for Database Agents needs Azure write access on T3, once. The runner signs in to T3 as T1's managed identity, a member of T3's Microsoft Entra administrators' group |
| 7 | **T5's RU storm** | **Out of the box:** Database Hub's Cosmos DB views. **Added on top:** the storm's workload, and a container that exists only during a session | The runner writes to one hot partition over HTTPS → Cosmos DB throttles it (429) → Azure Monitor records normalized RU, requests, and 429s → Database Hub charts them; at the session's end, Run all saves them to the history | Viewers need Reader. The runner signs in as T1's managed identity, with Cosmos DB Built-in Data Contributor; key authentication is off, so no key exists |
| 8 | **Session end:** the history save | **Net new:** the history. Database Hub's telemetry is kept up to 7 days; to keep it longer, Learn says to export it to your own store | The runbook reads T4's and T5's metrics from Azure Monitor, and exports the RCA evidence from the VMs through managed Run Command → both go into the control vault → the control notebook passes the metrics to `NB_DatabaseHub_LiveActivity` and stages the evidence in the lakehouse as a file → that notebook adds the SQL telemetry with KQL → Delta tables in `LH_DatabaseHub`, in OneLake | **The runbook:** its managed identity. **The notebooks:** as whoever runs Run all, with Fabric's own tokens; no credential is stored |
| 9 | **The Incident RCA's observer** | **Net new:** the demo's code, reading the engines' **out-of-the-box** instruments: DMVs, Extended Events, Query Store, and PostgreSQL's statistics views | On T1 (for T1, T3, T4, and T4's replica) and in T2's guest: counters every 30 seconds, detail every 5 to 15 seconds while it sees a problem, an in-memory Extended Events session, and Query Store every 15 minutes → files on each VM, at most 20 MB per target → step 8's path → 14 RCA tables in OneLake | The runner's existing connections: Windows authentication as the local system account on T1 and T2, and T1's managed identity on T3 and T4. No new login, role, or secret |
| 10 | **Insights app:** Mission Control, the scoreboard, the replay | **Net new:** a Fabric app (preview) that the demo built | The lakehouse's Delta tables → the history model, `SM_DatabaseHub_History` (Direct Lake) → the app runs DAX as the viewer → drawn in the browser; the app stores nothing | Fabric sign-in only. Every query runs as the viewer, who needs the app item, and Read and Build on the history model |
| 11 | **Root cause**, in the Insights app | **Net new** | The RCA tables and the telemetry snapshots → DAX as the viewer → the app's blind detector and rules, in the page → each incident's root cause, evidence, and recommendations on screen; nothing stored | As the viewer. It reads only what the capture, the telemetry, and Azure Monitor recorded, never what the demo injected; only the scoreboard grades against that |
| 12 | **Ask**, the Insights app's Copilot chat | **Net new:** a GitHub Copilot chat in the app, separate from Database Hub's Copilot | The question → the relay, over a WebSocket → the viewer's GitHub Copilot → its tool calls run in the page, such as read-only DAX as the viewer → the results go back through the relay → the answer in the chat; the relay stores nothing | Each viewer's own GitHub sign-in and Copilot plan, once per browser. The relay has no identity, role, or secret |
| 13 | **Manage**, in the Insights app | **Net new** | An operator's confirmed request → the app's function → Fabric's job API runs the control notebook → step 1's path → the run's state back on the page | Operators only: the deployer and the demo's admin group. The function runs as the app's owner, and the runbook checks each request again |

**Before and after:** resuming and pausing the Fabric capacity is Fabric's own, and you do it. The nightly safety stop, which stops whatever is left running, is net new: an Automation runbook with its own managed identity and a custom role at the demo resource group.

**More on each step:** [the DBA moments](demo-walkthrough.md#the-dba-moments-in-a-run-all-session) and [the Insights app](demo-walkthrough.md#demo-it-yourself-the-insights-app) in the walkthrough, every role in [permissions](permissions.md#role-matrix), and every trust boundary in the [security model](security-model.md#trust-boundaries).

## The elevator pitch

**In one line:** Azure Arc lets an on-premises SQL Server report to Azure, so Database Hub in Microsoft Fabric shows it live beside your cloud databases; the demo adds a history in OneLake and an app that finds what went wrong.

**In 30 seconds:** The demo's "on-premises" SQL Server, simulated in Azure, is connected to Azure through Azure Arc. Arc's SQL Server extension sends its health and performance data to Microsoft's monitoring service, and Database Hub in Microsoft Fabric shows it live, in one place, beside SQL Server on a VM, Azure SQL, PostgreSQL, and Cosmos DB. At the end of each demo session, a Fabric notebook saves that data, with the demo's own deeper diagnostics, into OneLake. The Insights app, the demo's own Fabric app, turns that history into trends, a replay, and a root cause for each incident it finds, and its Copilot chat answers questions about it.

## The non-technical version

Think of each database as a patient wearing a health monitor. The demo's database belongs to a clinic, ContosoCare, so the picture fits.

1. **Registering the patient (Azure Arc).** One of the servers lives outside Azure, like a patient at home; here, it's simulated. Arc registers it with Azure, so it can be looked after like the patients in the hospital.
2. **The monitor sends vital signs.** Arc's SQL Server extension is the monitor. It keeps sending the server's vital signs to Microsoft's monitoring service: how busy it is, what it's waiting on, and how hard its disks work.
3. **The nurses' station screen (Database Hub).** Database Hub in Microsoft Fabric is the screen where every patient's vital signs show up live, side by side, whether the patient is at home (on-premises) or in the hospital (Azure). Its Copilot explains what it sees, and its agent raises issues and recommends a fix; a person decides.
4. **Writing the chart (a Fabric notebook).** At the end of each session, a Fabric notebook writes the patient's chart. It saves the readings, plus the demo's own detailed notes on what happened, into OneLake, Fabric's single data lake.
5. **The doctor's review (the Insights app).** The Insights app reads the chart over time. It replays the session, shows trends, and explains what caused each episode, such as who blocked whom or which query slowed down. You can ask its Copilot chat, in plain English, what went wrong and what to do next.

**What to remember:** Database Hub is the live screen. The Insights app is the medical record, and the specialist who reads it.

## The DBA and technical version

The demo has five targets:

- T1: SQL Server on an Azure VM.
- **T2: SQL Server enabled by Azure Arc**, in a nested Hyper-V guest that stands in for an on-premises server.
- T3: Azure SQL Database.
- T4: Azure Database for PostgreSQL flexible server, with a read replica during each session.
- T5: Azure Cosmos DB for NoSQL.

Here's T2's path first, then how the others differ.

### 1. Arc onboarding: an Azure identity for an on-premises server

- `arcsql01` is SQL Server 2022 Standard in a Hyper-V guest nested on the Azure VM `archost01`. The guest can't reach the Azure VM's metadata service or wire server, so it behaves like a server outside Azure.
- The Azure Connected Machine agent (`azcmagent`) in the guest connects it to Azure Arc as a hybrid machine. Onboarding uses your Azure token once, or, with `assignRoles`, a least-privilege onboarding identity's.
- The Azure extension for SQL Server finds the instance and projects it into Azure as a **SQL Server - Azure Arc** resource, with a pay-as-you-go license and a free, weekly migration assessment.
- Performance monitoring is turned on for the instance.

### 2. Telemetry: from the instance to Microsoft's telemetry store

- With monitoring on, the extension uploads the instance's performance data, such as CPU, memory, waits, storage IO, and active sessions, over HTTPS, from the guest through the host's NAT, to Azure Arc's regional endpoint, `*.<region>.arcdataservices.com`.
- Microsoft keeps it in a managed Azure Data Explorer store, outside your subscription and workspace, for up to 7 days. Database Hub reads it, and you can query it yourself with KQL through the telemetry endpoint, which returns only the resources you can read. There's no Log Analytics workspace to deploy.
- **The other targets:**
  - T1 sends the same telemetry through the SQL IaaS Agent extension's monitoring, a preview. It's never Arc-enabled.
  - T3 sends it once a database property turns performance monitoring on.
  - T4 and T5 report through Azure Monitor's metrics, T4 with its enhanced metrics on.

### 3. Database Hub: the live view

- **Estate:** Azure Resource Graph finds every target, the Arc instance included, with the signed-in user's own Azure access.
- **Performance:** the telemetry store for the SQL targets, and Azure Monitor's metrics for PostgreSQL and Cosmos DB. Telemetry arrives 3 to 15 minutes after the activity; after a Run all, which starts the targets first, the first data reaches Database Hub in 10 to 35 minutes.
- **Copilot and Database Agents** (previews) work inside Database Hub. Database Agents covers Azure SQL Database, so the demo's agent loop runs on T3, and every action an agent proposes needs a person's approval.

### 4. Into Fabric: the session's history

- **Run all** in the control notebook runs a whole session through an Azure Automation runbook. The runbook starts the VMs and the workload, follows the session, and stops everything at the end.
- Once the session's telemetry has arrived, about 15 minutes after its end, the live-activity notebook, `NB_DatabaseHub_LiveActivity`, runs in Fabric:
  - it queries the same telemetry store with KQL, with the notebook's own token, so it stores no credential;
  - T4's and T5's Azure Monitor metrics come from the runbook, through the control vault, because a Fabric notebook gets no Azure Resource Manager token.
- It writes Delta tables to the lakehouse `LH_DatabaseHub`, in OneLake: telemetry snapshots, findings, incident windows (requested and detected), and the session's runs.

### 5. The demo's own evidence: the Incident RCA

- Database Hub shows the symptoms; the Incident RCA explains the causes.
- A read-only observer, part of the demo's workload runner, runs on T1 for T1, T3, T4, and T4's replica, and in T2's guest for T2. T5 has none: its 429s and normalized RU are Azure Monitor metrics. It records what a DBA's own tools would show:
  - every 30 seconds, counters such as blocked processes; when one crosses its threshold, detail every 5 to 15 seconds from the DMVs and PostgreSQL's statistics views, such as blocking chains with their head blocker;
  - errors, deadlocks, and lock escalations, from an in-memory Extended Events session;
  - every 15 minutes, Query Store's top queries, their plans, plan changes, and forced plans.
- It uses the runner's existing connections, with no new login, role, or secret.
- That evidence leaves the VMs through managed Run Commands. It travels through the session control's runbook and Key Vault, lands as a file in the lakehouse, and is saved into 14 RCA tables, one of them the answer key, which detection never reads, with every literal in its query text replaced.

### 6. The Insights app: analysis and trends

- A Fabric app (preview) over a Direct Lake semantic model, `SM_DatabaseHub_History`, on those tables. It queries with DAX as the viewer, so everyone sees only what their Fabric permissions allow.
- **What it shows:**
  - Mission Control, a "Did we catch it?" scoreboard, a replay of each session, and trends;
  - **Root cause**, organized by severity, category (blocking, deadlocks, CPU, waits, errors, connections, replica lag, throttling, and IO), and server and database.
- **Ask:** a Copilot chat on each viewer's own GitHub Copilot, through a small relay in the demo's resource group that holds no credential and scales to zero. Its tools only read, and run in the page, never in the relay. They triage a window, find incidents, and explain an incident, its locking, its errors, or a replica's lag.
- **Honest detection:** the root cause comes from the evidence alone, never from what the demo injected. Grading against the demo's answer key is a separate, labeled step, the scoreboard, and it shows misses and false alarms too.

### The short version for DBAs

Arc's agent and SQL Server extension, then performance telemetry, then Microsoft's telemetry store, then Database Hub, live. The same telemetry, with Azure Monitor's metrics and the observer's DMV, Extended Events, and Query Store evidence, goes to a Fabric notebook, then Delta tables in OneLake, then a Direct Lake model, then the Insights app and its Copilot chat.

## Where to read more

- **In this repository:** [Database Hub integration](architecture.md#database-hub-integration), the [role matrix](permissions.md#role-matrix), [the session control](security-model.md#the-session-control), [the Incident RCA's contract](../rca/README.md), and [the Insights app's guide](../fabric/app/README.md).
- **On Microsoft Learn:** [Database Hub](https://learn.microsoft.com/fabric/database/hub/overview), [its SQL telemetry](https://learn.microsoft.com/fabric/database/hub/microsoft-sql-query-performance-monitoring-telemetry), and [Database Agents](https://learn.microsoft.com/fabric/database/hub/database-agents).
