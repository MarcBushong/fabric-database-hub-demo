# ADR 0030: The Insights app's own look, and what only it can show (Wave 1)

- **Status:** Proposed (2026-11-19). Wave 1 is built and tested in the local preview with sample data, and an independent review's 10 findings are fixed, as are the 3 gaps its re-review found ([Validation](#validation)); the release's final tests see it in a deployed app. The owner chose the palette on 2026-11-20, Microsoft's colors, and on 2026-11-23 earth tones on cream ([the look](#the-look-earth-tones)). The coordinator kept Mission Control's dark default for this release; it and the service names are the owner's to confirm ([below](#open-for-the-owner)).
- **Date:** 2026-11-19
- **Decision source:** User-directed (2026-11-19): "Make sure the Fabric Rayfin app can do things the Database Hub standalone can't and visually different. Brainstorm some cool things to show case the power of Rayfin apps to show a WOW of that with this." The owner chose "Wave 1 now, in this release" (ideas 1 to 6 of the coordinator's brainstorm). The coordinator made the look's calls (ContosoCare's palette, Mission Control dark by default), which the owner can change. On 2026-11-20 the owner chose the palette: a Microsoft palette, pleasing to the eye, that feels elevated and pleasant to look at. On 2026-11-23 the owner asked for earth tones: "For the overall Fabric App, make the color scheme more pleasing to the eye. Instead of white do creams and do more earth tones. There is some stark contrast for both the light and dark themes."
- **Related:** [ADR 0029](0029-insights-app-dba-console.md) (the DBA console; this ADR replaces its Fabric-teal theme), [ADR 0012](0012-validation-model.md) (statuses), [ADR 0026](0026-one-run-all-session.md) (one Run all, which records the session's plan), [ADR 0028](0028-ask-copilot-in-the-insights-app.md) (Ask Copilot), [the app's README](../../fabric/app/README.md)

## Context

- **The app looked like Database Hub:** Fluent 2 cards in Fabric teal. On a shared screen, the two blurred together.
- **Its hero was "Live now" from Database Hub,** which a real deployment can't show when Database Hub refuses the app's token (R924). What only the app knows was two or three clicks deep.
- **What only the app knows:** what the demo injected and when (`Scenario Runs`, the ground truth), every session's telemetry past Database Hub's 7 days, and the Database Agent beat's documented response. Database Hub sees the symptoms; it can't know the cause the demo planted.
- **Where the plan comes from:** `NB_DatabaseHub_Control`'s Run all passes the session's plan to `NB_DatabaseHub_LiveActivity` at the session's end, which records it in `scenario_runs` last: a `session:<id>` row (profile `session`, target `all`) and one `session:<id>:<NN>` row per beat on T1 to T3 (profile `incident:<scenario>`). T4's and T5's beats aren't recorded; their own metrics show them (until 2026-12-09: [Wave 2's data contract](#amendment-2026-12-09-wave-2s-data-contract-feature-enhancements-2) records them). So the history has a session's plan only after it ends.

## Decision

Six additions, frontend and read-only only: no new Azure resource, permission, role, private route, Rayfin service, or query in the deploy-time check.

### 1. Mission Control, the home page

- **The service map:** ContosoCare, with each target as the service it serves, its health from the history, a pulse, and a count of the session's events; a node opens its target's page. **Technical** shows each target's peak signal; **Business impact** the same in ContosoCare's words.
- **The session:** the latest session's plan, or the one picked, "as recorded at its end, as of" the newest capture. It's never presented as live: **Database Hub, live** opens Database Hub, and while Manage's function sees a session running, the page says so and links Database Hub. A session the address asks for that isn't in the period shows as missing, with **Show all history** and **Show the latest session**, never as another session in its place. The pages carry a session to each other only when the viewer picked one (the session picker, or **Link to this moment**); otherwise each follows the latest, so a later visit never opens on a session nobody chose.
- **The ribbon and the numbers:** every injected fault on its target's lane (injected, signal visible, answered, recovered), T4's and T5's measured episodes dotted, and the big numbers: faults injected, signal visible, median times to signal and recover, the Database Agent loop's before and after, and T5's throttled share.
- **Overview stays** as a page, one below it in the navigation.

### 2. "Did we catch it?": the scoreboard

For each fault in `Scenario Runs`: when its signal was visible in the telemetry, when it was answered, and when it recovered, with the times to signal (injected to visible) and recover (injected to recovered), per engine and per fault type across the newest sessions (3, and the one picked).

- **"Signal visible in telemetry,"** never "detected by Database Hub": the app can't read what Database Hub raised, and Database Hub shows telemetry 3 to 15 minutes after its sample time. The time is the first bin's sample time.
- **It says what it verifies (2026-11-20):** it checks each injected fault for that fault's expected signal, in its own window, so it never reads as blind detection. "Did we catch it?" has the subtitle "Verified against the injected faults: each one's expected signal, in its own window"; the column and the count say **Signal seen**, not "Caught"; and the times are **time to signal**, not "time to detect", in the app and its postmortem. The owner can change the words back.
- **Measured per signal, with the analysis notebook's own rules** (`src/lib/scoreboard.ts`): the families each scenario raises (`SCENARIO_SIGNALS`), the episode levels (`EPISODE_RULES`), the CPU correlation's 1.5 times and 10 points, and its 15 minutes of telemetry lag. A bin shows the signal at its episode level, or at 1.5 times its baseline when that's higher (for CPU, at 1.5 times and 10 points above its baseline when that's lower than 80 %), for the rule's bins in a row. The baseline is the median of the target's bins within 2 hours, outside the windows of faults that raise the same signal; with fewer than 5 such bins, the level alone. Each row says how it was measured.
- **Each fault in its own bins' step:** the history mixes bin sizes (the notebook bins a window of 120 minutes or less by the minute, 720 by 5, and longer by 15: a session of about 110 minutes or more, `stop-demo.ps1 -SaveHistory`, and deploy's snapshot), so a fault's step is the median gap between the target's bins in its window (or the hour around it), and its baseline reads bins of that size only, since a wait sums over its bin.
- **Recovered:** the first of 2 bins in a row under the bound, within 30 minutes of the fault's window. When the next fault with the same signal starts first, or the telemetry ends, the row says so instead of a time. A T5 episode recovers only at the notebook's measured recovery (one whose 429s only stopped has no recovery time), and a T4 episode whose metrics break off ends there, with its recovery unknown, never "still at the capture's end".
- **A query that fails** is named on the page with **Retry**, beside what still shows; when the telemetry fails, nothing is scored, rather than every fault "not visible", and the faults injected still count from the plan.
- **Answered:** the Database Agent beat's response (the run forces the last good plan; its documented times), or a reset. Other faults have no response step, and the scoreboard says so rather than inventing one.
- **T4 and T5:** their beats aren't in `Scenario Runs`, so they show as measured episodes in their own metrics (CPU, read replica lag, and, since 2026-11-22, T4's connections at the 35 slots clients can use, `connection-surge`'s signal; normalized RU and 429s), without a time to signal. A T4 connection surge that a plan does record, from an older history, is scored by those connections in its window, and its episode isn't listed again ([F34](#amendment-2026-11-22-f34-the-connection-surge-by-its-connections)).
- **Not visible:** a fault whose signal didn't show is a **Warning** with why (ADR 0012); one with no telemetry for its window is a **Warning** too, unless the notebook's own check of its incident window passed (then it's visible, without times), and a scenario with no signal in the history is **Not supported**.

### 3. The business impact lens

- **One file maps targets to ContosoCare's services** (`src/lib/business.ts`): T1 Billing, T2 Front desk, T3 Scheduling, T4 Reporting and its read replica the reports' DR copy, T5 Patient events. They come from the demo's story (the baseline's front desk, billing, and scheduling workload; T3's visit lookup; T5's `patient-events`); which of T1 and T2 is billing is this file's choice.
- **Impact sits next to the measurement it comes from:** "Patient events: 35 % of requests throttled for 9 min (normalized RU peak 100 %, 429s on …)". Every number is measured; there's no user latency, revenue, or patient count, because the history doesn't measure them.

### 4. The postmortem

- **Write the postmortem** on a session (Mission Control, the scoreboard, the replay): **Download Markdown** writes a deterministic postmortem from the data alone (summary, timeline, impact, cause, response, times to signal and recover, follow-ups, how it was measured, and the queries behind it), so it works without a GitHub sign-in. **Copy** copies it.
- **Draft with Copilot** asks the viewer's own GitHub Copilot through the existing `useCopilot().ask` contract, with the same rows and queries and a structured template (`src/lib/postmortem.ts`); nothing in `src/copilot/` changes. No OneLake storage in Wave 1.
- **It waits for the telemetry:** while the telemetry hasn't loaded, nothing is measured, so **Write the postmortem** says why and waits for **Retry**. What was injected always comes from the plan: a session's faults are never "nothing injected" for want of their scores.

### 5. The cinematic replay

One scrubber drives the service map (its states and a shockwave on each fault), all five engines' charts, and the event ribbon (injected, signal visible, answered, recovered), with "Next: … in N min" from the plan relative to the playhead. **Link to this moment** copies the frame's address with the session and the minute in it (the app's view-in-address mechanism, ADR 0029). Inside Fabric, that address is the app's hosted URL, which opens only from the app's item (the app's README, known limitation), so the toast says so: the browser reopens the app where it was left. The address takes the moment (the minute; the session only when the viewer picked one) once it holds still for a second, on a pause or a seek, never at each step of the playback or a drag: WebKit refuses more than 100 address changes in 10 seconds. A screen reader hears play, pause, and each seek, never each step.

### 6. The kiosk

A chrome-free view (`#/kiosk`) that rotates Mission Control (20 seconds), the scoreboard (20), and the replay (45, playing the session through), for a booth or NOC screen. Space pauses it (WCAG 2.2.2), the arrows change scenes, and Esc leaves for Mission Control. **Full screen** uses the Fullscreen API when the frame allows it; otherwise the kiosk says to press F11. A screen reader hears the scene and whether it's paused, never the countdown. The kiosk keeps showing its last history while a query refreshes or after one fails (the app's queries keep their last result, `useQuery`'s `stale`), and asks again every 30 seconds; once a retry loads, its queries refresh with the cache's 5 minutes again.

### The look: earth tones

The owner's choice (2026-11-23): creams instead of white, earth tones, and softer contrast in light and dark. Until then, Microsoft's colors (2026-11-20), and before them ContosoCare's navy with cyan and magenta.

- **Warm neutrals for Fluent's grays:** every gray Fluent 2 uses becomes a warm one (`WARM_NEUTRALS` in `src/theme/identity.ts`, `warmTheme` in `fluent.ts`), hover, pressed, selected, and disabled states included, so Fluent's own controls, menus, dialogs, and message bars follow without a change to them. Light: ivory cards (`#FCF7EE`) on a sand-cream page (`#F2EADB`), soft taupe borders, and text in a soft espresso (`#3E322A`), 11.6:1 on a card instead of 15.5:1. Dark: espresso a step lighter than Fluent's near-black (a `#221B17` page and `#322924` cards) and cream text (`#F0E9D9`), 11.7:1 on a card instead of 14.5:1. Shadows in a warm brown, a fifth lighter in light.
- **The brand:** terracotta (`TERRACOTTA_BRAND`, `#99512D` at 80) on buttons, links, the current page, and the Copilot mark (terracotta into plum). `APP_BRAND` is the one swap point; Microsoft blue (`MICROSOFT_BRAND`) and Fabric's teal (`FABRIC_BRAND`) stay for a one-line swap back.
- **Statuses in earth tones, with their icons and words:** brick for Fail, ochre for Warning, pine for Pass, and slate for Manual action required (`EARTH_STATUS`), apart by lightness as well as hue, so they stay apart under protanopia, deuteranopia, and tritanopia; Fluent's message bars and badges take the same families (`EARTH_STATUS_FAMILIES`) instead of Fluent's red, orange, and green.
- **Accents, used sparingly:** slate, moss, ochre, and clay mark T1 to T4 (the map's node, the target's chip, its chart series) and the charts' first four categories; plum and verdigris mark T5 and T4's read replica; stone and rose are the charts' last two (`EARTH_ACCENTS`). Never a large fill.
- **Elevated:** a panel a layer above the stage (the app's neutral backgrounds 3, 2, and 1 in dark; 3, 1, and 4 in light), the theme's shadows (`shadow8` under a stage panel, `shadow4` under the app's cards and `shadow8` on a hovered tile), and one restrained sage wash at the stage's top; no grid, and no layout change. The stage's accent is sage, calm (the healthy pulse, the answered incident, the current item), and its alert brick (`src/theme/stage.ts`), apart from the terracotta on buttons and links.
- **High contrast and Windows forced colors stay Fluent's and the system's:** Fluent's `teamsHighContrastTheme`, the contrast tokens, and the system's selection colors on the current page, scene, and incident (F22). One change in high contrast (2026-11-23): on its cyan hover and pressed fill, what the app colors itself (a table row's status, target mark, plain link, and caption, the target filter's marks, the Manage page's target list, a KPI tile's text, Ask's buttons, the top bar's account chips and their captions, and the Copilot account's plan) takes the black Fluent pairs with the fill, as the rest of the row, button, menu item, or list option does; they were 1.03:1 to 1.53:1 there. A disabled button, menu item, or option, which Fluent leaves without a fill, keeps its own colors, and none of it applies under Windows forced colors (`@media (forced-colors: none)`), where the system's colors still do. One change there too (2026-11-23): Fluent fills a hovered menu item with the system's `Highlight` and leaves it unforced (`forced-color-adjust: none`), so the target filter's marks showed the app's colors on it, as low as 1.01:1 on the Night sky theme's and 1.16:1 on Desert's; they take the system's `HighlightText`, as the item's words do (7.96:1 and 7.00:1). Pressed, Fluent paints the item in the theme's own pressed colors instead, unforced, so the marks take its words' color there (10.08:1 to 14.37:1). A list option, which Fluent doesn't fill under forced colors, and a disabled item keep their marks forced to `Canvas`, as every other mark is. A bar chart's hovered category is a band drawn under its bars (2026-11-23), in high contrast a dashed outline in the accessible stroke, as is high contrast's line chart cursor. Under forced colors, the browser leaves a chart's own colors as they are, while the card under it takes the system's palette: on a light palette, high contrast's bars were 1.87:1 and its axis labels 1.00:1, and a dark theme on a light palette, or a light one on a dark palette, was under 3:1 too. So since 2026-12-09 (Feature Enhancements 2, item 8) a chart's plot, and the incident replay's, keeps its own theme's surface there, unforced (`forced-color-adjust: none`), as its colors were made for, with a `CanvasText` focus ring on the card around it; the band and the cursor keep the theme's stroke, where they took the system's `CanvasText` before.
- **Mission Control, the scoreboard, the replay, and the kiosk sit on a dark stage** until the viewer picks a theme; a picked light or high-contrast theme applies to them too.
- **Visualization first:** a full-bleed map and a time ribbon, not a card grid. **Motion with a purpose:** health pulses and an incident shockwave, both off under `prefers-reduced-motion`, which the replay honors too.
- **Accessibility stays:** the contrast tests hold each pair to WCAG 2.2 AA, 4.5:1 for text and 3:1 for marks and controls: the app's status, target, and chart colors, and Fluent's text, brand text, links, strokes, and focus ring, on cards, the navigation, the page, and the stage, and on the fill of a hovered or pressed row, subtle button, button, or menu item; a Fluent Link's pressed or selected color, a transparent button's hovered or pressed text, and a hint on those surfaces at rest, since no Fluent Link sits in a row and hints sit on cards and panels, and a subtle button's hovered or pressed icon at 3:1 on its fill; the plain links in a table or on the Links page, in the theme's link color, at rest and in a hovered or pressed row; the chart's incident band's label with the band over each of those surfaces; and message bars and every badge the app shows, each on its own fill or the surface. In high contrast, the tests hold each place the app colors something on Fluent's cyan hover and pressed fill to the black Fluent pairs with it, outside forced colors and on an enabled control only; under forced colors, the target filter's marks on a hovered item to the system's `HighlightText`, and on a pressed one to its words' color, and no other mark. The tests also hold body text between AAA's 7:1 and 12.5:1, keep the statuses, the targets, and the stage's accent and alert apart under simulated protanopia, deuteranopia, and tritanopia, find no literal color in the app's stylesheets, and pin the brand to terracotta, the targets to the earth accents, and the stage to the app's warm neutrals and shadows; every map node and control is reachable by keyboard, with a label, and every fault is a row in the scoreboard's table; status always has a shape and a word (ADR 0012).
- **The bundle:** the four pages load lazily, so the main chunk stays about where it was (+3.5 KB raw, about +1 KB gzip, from the routes).

### Open for the owner

1. The palette: **decided by the owner:** Microsoft's colors on 2026-11-20, then earth tones on cream on 2026-11-23, app-wide ([the look](#the-look-earth-tones)).
2. Mission Control dark by default (kept by the coordinator for this release), or following the system (`stageTheme`).
3. The service names, T1 Billing and T2 Front desk especially (`SERVICES`).

## Consequences

- **Easier:** the app opens on what only it knows, in a look that's clearly its own, with Database Hub one click away for the live view. The same numbers serve the map, the scoreboard, the replay, the postmortem, and Copilot.
- **Harder:** the scoreboard mirrors the notebook's rules (`SCENARIO_SIGNALS`, `EPISODE_RULES`), so a change there needs the same change in `scoreboard.ts`; the tests pin both sides' numbers on the app's side only.
- **Accepted:** the plan is never live, only "as of" the session's end. T4's and T5's beats have no time to signal until the notebook records them (Wave 2). The scoreboard reads only the catalog's existing queries and the incident waits' queries, so the deploy-time check (`FABRIC.APP.QUERIES`, 21 queries) is unchanged.

## Validation

- **Built and tested (2026-11-19):** `npm run verify`; unit tests that fail without each piece: the scoreboard's detect, response, and recover times, the business map and its wording, and the postmortem's Markdown (`src/lib/mission.test.ts`); the tokens' contrast and the stage's dark default (`src/lib/app.test.ts`); and the pages, the kiosk's rotation, pause, and Esc, and reduced motion (`src/pages/mission.test.tsx`).
- **Reviewed (2026-11-19):** an independent review of 75fa62d found no way for `s` or `r` to reach DAX or the page unescaped, and 10 issues, each fixed with a test that fails without its fix: a fault read at the smallest bin step in the period (High); replay playback that wrote the address at every step, which WebKit stops after 100 in 10 seconds and which took the app down (High in Safari); failed queries shown as measured results; T5 episodes whose 429s only stopped called recovered; a kiosk that blanked when its cache expired and stayed so after a failed refresh; T4 episodes that broke off called ongoing; the postmortem's "every signal showed and recovered" when some hadn't; the DR copy at **Pass** without data; countdowns announced every second; and an unknown session shown as the latest. With them, high contrast's selected and hovered navigation item (white on cyan, 1.46:1) and two layout fixes on the map.
- **Re-reviewed (2026-11-19):** the re-review of b14180f verified 7 of those fixes and found 3 gaps, each fixed with a test that fails without its fix: a query the kiosk's retry ran never refreshed again (`useQuery` read the cache only until a refetch); with the telemetry failed, the postmortem said nothing was injected and the kiosk counted 0 faults; and the pages' buttons took the latest session along as if picked, so a later visit could open on "isn't in this period".
- **Screenshots** from the sample-data preview (Mission Control in dark, light, and high contrast, the business lens, the postmortem, the scoreboard, the replay mid-scrub, and the kiosk's three scenes), with the release's handoff.
- **The earth tones (2026-11-23):** `npm run verify`; tests in `src/lib/app.test.ts` that fail with the earlier palette: every pair at AA on the warm surfaces at rest, Fluent's message bars and badges included; body text between 7:1 and 12.5:1; no Fluent gray left; the statuses at 0.09 or more apart in OKLab under simulated protanopia, deuteranopia, and tritanopia (0.022 to 0.051 before), the targets at 0.07 or more (0.015 to 0.059 before), and the stage's accent and alert at 0.08 or more; the Copilot mark's glyph at 3:1 on its fill; and no literal color in the app's stylesheets. Before-and-after screenshots of Mission Control, Root cause, Estate, and the Copilot dock, in light and dark, from the sample-data preview, with the handoff.
- **Reviewed (2026-11-23):** the independent review of 2b0e46b0 found three contrast failures that it added, each fixed with a test that fails without its fix: in dark, the brand's text and the Fail and Manual statuses on a hovered row or subtle button (4.39:1 to 4.45:1; now the brand's text one ramp step lighter, `#EE8C8B` and `#80ABD8`), and the chart's incident band's label with the band over a card (4.23:1; the band now at 8 % instead of 14 %); and, at Low, Pass, Warning, and captions on a pressed row in light (4.12:1 and more; a pressed fill is now neutral background 4) and a pressed link on a dark card (3.13:1; now the ramp's 110). Testing the hover fills found a fourth: T5's mark in the target filter's menu on a hovered menu item in dark, 2.89:1, so a hovered button or menu item now takes a hovered row's fill. With them, the agent panel's two outline badges, drawn in Fluent's static inverted color for a dark fill and so invisible on a light card since before the earth tones, now take Fluent's informative color, with a test that every badge the app shows is legible. Its re-check found one more in dark: a transparent button's pressed text and a subtle button's pressed icon, still Fluent's (3.13:1 on a card and 2.95:1 on a pressed fill), now the ramp's 110 (5.28:1 and 4.98:1); and, with it, the plain links in tables and on the Links page, in the browser's blue until then, now take the theme's link color.
- **High contrast's hover (2026-11-23):** a test in `src/lib/app.test.ts` that each place the app colors on high contrast's hover and pressed fill (a table row's status, mark, link, and caption, the target filter's marks, the Manage page's target list, a KPI tile's text, Ask's buttons, the account chips and their captions, and the Copilot account's plan) takes the foreground Fluent pairs with the fill, at 4.5:1 for text and 3:1 for a mark, with `!important` where an inline color or Ask's own `!important` needs it, on an enabled control only, and outside Windows forced colors; it fails without the rules, without one of them, without an `!important`, with a rule on a disabled control, or with the rules under forced colors.
- **Forced colors' hovered filter item (2026-11-23):** a test in `src/lib/app.test.ts` that reads the rule's `@media (forced-colors: active)` block: an enabled, hovered item of the target filter gives its marks `HighlightText` with `!important`, over their inline color, a pressed one its words' color (`colorNeutralForeground2Pressed`, 3:1 or more on `colorNeutralBackground1Pressed` in each theme), and no other forced-colors rule touches a mark; it fails without the rule, outside the block, without `!important`, with `Highlight`, with the list options added, or on a disabled item, and without the pressed rule, with `HighlightText` or the hover color in it, without its `!important`, on `:active` alone, or outside the block.
- **A bar chart's hovered bars (2026-11-23):** a test in `src/visuals/ChartView.test.tsx` that the hovered category's band comes before the bars, and one in `src/lib/app.test.ts` that high contrast's band is an outline with no fill, at 3:1 on the chart's black; they fail without the order or the outline. Since 2026-12-09, the same test holds that no forced-colors rule restyles a chart's cursor.
- **Charts under forced colors, and the inactive statuses' marks (2026-12-09, Feature Enhancements 2, item 8):** tests in `src/lib/app.test.ts` that under forced colors a chart's plot and the incident replay's are unforced on the theme's `colorNeutralBackground1`, a surface the app's tokens are held to, with the plot's axis labels and markers at 4.5:1 and its cursor at 3:1 there, and a `CanvasText` focus ring and no shadow; and that each status's chart color (`STATUS_CHART_COLORS`), Readiness's Not supported and Not selected included, reaches 3:1 on every surface and state in each theme, those two 0.1 or more apart in OKLab, and that no page's chart takes Fluent's divider strokes for a series. They fail without the rules, or with the divider strokes, which drew Not supported and Not selected at 1.29:1 to 2.33:1.
- **Pending:** the deployed app in the release's final tests, on a real session's history.

## Amendment 2026-11-22 (F34): the connection surge by its connections

- **Why:** live (2026-11-21), Azure Monitor's `connections_failed` stayed 0 while `connection-surge`'s attempts past the limit were refused, so the business lens's "connection attempts refused", with "failed connections" as its evidence, and the Estate page's **Failed connections** tile at **Pass** described what wasn't measured ([ADR 0019](0019-t4-postgresql-flexible-server.md#2026-11-22-f34-connection-surges-signal-is-connections-at-the-limit-never-failed-connections)). A session's surges weren't on the scoreboard at all, and a recorded one was **Not supported** under "Buffer IO (PAGEIOLATCH) waits": "io" inside "connection" matched the IO family.
- **Decision (the coordinator):** the surge is graded and described by T4's **Connections**, `active_connections`, at 35 or more, the slots clients can use: a T4 measured episode (`postgresEpisodes`), a recorded surge's **Signal seen?** (`scoreConnectionSurge`), the business lens ("Reporting: connections at the server's limit for 10 min (active connections peak 39, at or above the 35 slots clients can use)"), the Estate page's **Connections, peak** tile and its chart's line at 35, and Mission Control's T4 card. Failed connections are shown, never graded, with what they leave out; nothing claims a refusal from them. A keyword matches only at a word's start, as in the notebook.
- **Validation:** `src/lib/mission.test.ts`, `src/lib/insights.test.ts`, and `src/pages/pages.test.tsx` fail without it.

## Amendment 2026-12-09: Wave 2's data contract (Feature Enhancements 2)

- **Why:** Wave 2's views read history the demo doesn't save yet: T4's and T5's faults on the scoreboard (W2-f), T2's migration readiness at every session (item 10), and the demo's own Azure costs for the FinOps lens and the executive view (W2-e). This amendment fixes where each lands and its columns, so the views are built on a contract. Decision source: the owner's request of 2026-12-09 ("Go ahead and do all the suggestions you provided"), and the coordinator's decisions for item 10.
- **What stays:** `NB_DatabaseHub_LiveActivity` writes every table, in the session's one save (`run_id` `session-<id>`; a session is saved once, and a save that a cancel cut off is completed table by table, R907), and `SM_DatabaseHub_History` reads them with Direct Lake. Each new table relates to `Date` through `report_date_utc` and to `Target` through `target`. A history step creates each new table empty when it's missing (`prepare_report_tables`), so the model can always frame it.
- **The honest-detection boundary:** the faults are the answer key. They're kept in `scenario_runs`, as T1 to T3's are, and nothing that detects reads them: the RCA, the chat, and a view's detection work from the evidence alone (T4's from its Azure Monitor metrics and the Incident RCA's replica capture, `rca_replica`; T5's from its normalized RU and 429s), and grading against `scenario_runs` stays a separate, labeled step that shows misses too.

### 1. T4's and T5's faults (W2-f): more rows in `scenario_runs`, no new column

- **What changes:** the session's plan (`SESSION_PLAN`) already carries every beat on T1 to T5, as `NB_DatabaseHub_Control` rebuilds them from the session's status (`status_beats`). The activity notebook now records T4's and T5's beats in `scenario_runs` too; until now it kept only T1 to T3's.
- **One row per beat,** as T1 to T3's:
  - `request_id` `session:<id>:<NN>`: NN numbers all the session's beats by start, then target, as before, so T1 to T3's IDs don't change, and T4's and T5's take the numbers that were already theirs. A session saved before this change has gaps there, and no T4 or T5 row: it isn't saved again.
  - `target` `T4` or `T5`. The replica-lag beat is T4's; its signal is on `T4-replica`.
  - `profile` `incident:<scenario>`. On T4, as the showcase plans them on T4's tier (`scenarios/activity-profiles.json`): `connection-surge`, `cpu-pressure`, `idle-in-transaction`, `locking-blocking`, `io-pressure`, `missing-index`, and `replica-lag`, which runs only in a session with T4's read replica, on General Purpose, in even cycles. On T5: `ru-storm`, two waves per 30-minute cycle, each its own row, and only the waves that end, with their 2 minutes of recovery, before T5's own end.
  - `window_start_utc` and `window_end_utc`: the beat's planned window, from when the runbook set the target's activity (`dispatchUtc`), as for T1 to T3. It's when the fault was injected, never when it was seen.
  - The rest as T1 to T3's: `requested_at_utc` the session's start, `duration_minutes`, `message` (`Session <id8>'s showcase beat.`), `dispatch_mode` `session`, `status` `Pass`.
- **`incident_windows`:** each T4 and T5 beat is a **Recorded request** row with its signal family and a verdict from the Azure Monitor metrics that the same save writes (`POSTGRES_METRICS`, `COSMOS_METRICS`), from the beat's start to 5 minutes after its end, since section 8 checks only T1 to T3's SQL telemetry:
  - `replica-lag`, family `replica_lag`: **Pass** when `T4-replica`'s `physical_replication_delay_in_seconds` reaches 60 s, without its catch-up after a restart.
  - `connection-surge`, family `connections`: T4's `active_connections` reach the 35 slots clients can use (F34).
  - `cpu-pressure`, family `cpu`: T4's `cpu_percent` reaches 80 % in 2 intervals in a row.
  - `ru-storm`, family `throttle`: T5's `ThrottledRequests` (429s) above 0, with its `NormalizedRUConsumption` peak in the evidence.
  - **Warning** when the metrics cover the window and the signal didn't show; **Manual action required** when no capture covers it, as for T1 to T3 without telemetry.
  - T4's `idle-in-transaction`, `locking-blocking`, `io-pressure`, and `missing-index`: **Not supported**, because T4's captured metrics don't hold their signal. The Incident RCA's T4 capture shows them.
- **For the scoreboard:** a T4 or T5 row is a fault like T1 to T3's. Its signal shows in its own metrics, as the measured episodes do today (`postgresEpisodes`, `cosmosEpisodes`), and in `rca_replica` for the replica's lag. A session saved before this change keeps showing T4's and T5's measured episodes without a time to signal.
  - **How the app grades them** (W2-f's app side, 2026-12-09): from T4's and T5's latest Azure Monitor captures, at the notebook's levels, from a beat's start to 5 minutes after its window (`MONITOR_LAG_MINUTES`, as `monitor_beat_verdict`): T4's read replica lag at 60 s, its catch-up after a restart left out; T4's CPU at 80 % for 2 intervals in a row; and T5's 429s. T4's connection surge keeps F34's grading, within its window. T4's idle-in-transaction, locking-blocking, io-pressure, and missing-index beats are **Not supported**, with why, and so is a beat no capture in view covers. A measured episode that a recorded beat of the same target's signal accounts for is scored with that beat, never listed again among the metrics' episodes.

### 2. T2's migration readiness at every session (item 10): `migration_readiness`

- **Who reads it, and when:**
  - **The session control,** at each session's stop (Stop now, the session's end, or an auto-stop), with T4's and T5's metrics. Its runbook reads T2's `Microsoft.AzureArcData/sqlServerInstances` resource, as `Get-DemoT2Migration` does, once the stop's billable work is done: one read of at most 30 seconds, never tried again (`Read-DbHubT2Migration`). It keeps the reading in the session's stopped status (`t2Migration`), and Run all passes it to the activity notebook (`MIGRATION_READINESS`), as does its next Run all when it saves a session that the run ending it didn't.
  - **`deploy.ps1`'s history snapshot** reads it again, as it does for the Insights app, and **`stop-demo.ps1 -SaveHistory`** reads it, both with the person's sign-in, so a session from the PC has one too. Each passes it only to a copy of the notebook that declares `MIGRATION_READINESS`, and only a reading (`Read` or `NoAssessment`).
  - **Permission:** the session control's custom role gets `Microsoft.AzureArcData/sqlServerInstances/read`, read-only, at the demo resource group, where its role is today; `deploy.ps1` updates the role when the deployer may. On a Contributor's environment, until an Owner runs `./scripts/grant-safety-stop.ps1` again, the session's read is refused (`NotGranted`): the app keeps the scripts' readings, `CONTROL.ROLE.DEFINITION` and **DONE**'s first note say so, and a session never fails or warns for it.
- **One row per read and Azure SQL target type:**

  | Column | Type | What it holds |
  |---|---|---|
  | `run_id` | string | The history run that saved it (`session-<id>` for a session) |
  | `read_id` | string | One read: `<source>:<yyyymmddThhmmssZ>`, the same on each of its rows |
  | `source` | string | `session` (the session control's stop), `stop` (`stop-demo.ps1 -SaveHistory`), or `deploy` |
  | `session_id` | string | The session whose stop read it; empty for `stop` and `deploy` |
  | `read_at_utc` | timestamp | When Azure Resource Manager was read |
  | `target` | string | `T2` |
  | `resource_name` | string | The SQL Server instance resource, `arcsql01` |
  | `assessment_enabled` | boolean | `properties.migration.assessment.enabled` |
  | `assessed_at_utc` | timestamp | `assessmentUploadTime`: when Azure Arc last uploaded the assessment (each Sunday at 23:00 on the server's clock, and after each deploy's first run); null until one has |
  | `target_type` | string | Azure's own names: `azureSqlDatabase`, `azureSqlManagedInstance`, or `azureSqlVirtualMachine`; empty on a read without readiness yet |
  | `readiness` | string | Azure's `recommendationStatus`, as Azure gives it (letters and spaces, at most 32); empty on a read without readiness yet |
  | `recommended_tier` | string | `targetSku.category.sqlServiceTier`, with spaces ("General Purpose"); empty when Azure names none |
  | `recommended_vcores` | integer | `targetSku.computeSize`; null when Azure names none |
  | `report_date_utc` | date | The UTC date of `read_at_utc` |

- **Empty states:** a read without readiness yet is one row with `target_type` and `readiness` empty: "Azure hasn't assessed T2 yet", with the read's time. A read that failed writes no row. With no row at all (a history from before 2026-12-09, or a control that can't read it), the app shows `dbhub-app.json`'s verdict from the last deploy, labeled **Saved at deploy**, as today.
- **The trend:** one point per read. The latest is the newest `read_at_utc`; reads between two uploads repeat the same verdict, so a change shows at the read after the upload that made it.

### 3. The demo's Azure costs (W2-e): `azure_costs`, `cost_reads`, and `cost_estimates`

- **Approved 2026-12-09** (the FinOps design's gate), with three conditions that hold for every part:
  - **The stop's cost read never delays the stop's billable work:** the session control reads after the VMs' deallocation, T4's stop, and the replica's delete, and the whole read, its paging and retries included, stops after about 90 seconds. A read that ran out of time is recorded as one that was refused, and the stop goes on.
  - **No subscription or tenant ID** in `azure_costs`, `cost_reads`, `cost_estimates`, or any printed line: Cost Management's `ResourceId` grouping returns full IDs, so only the resource group, name, type, service, and target are kept, and Azure's error text is never printed or saved. Ask's tools can send query results to the viewer's Copilot, and the notebook prints its output.
  - **The currency the query returns stays beside each cost.** The lens labels its figures "actual cost, as Cost Management reports it", and never converts currencies or adds different ones together.
- **Who reads, and where:**
  - **The session control,** at each session's stop, reads the demo resource group, its role's scope, with one read-only action on its role, `Microsoft.CostManagement/query/read`, which an Owner's `./scripts/grant-safety-stop.ps1` adds, as it adds item 10's read. Until then its reads are refused, and the costs come from the scripts' reads.
  - **`deploy.ps1`'s history snapshot and `stop-demo.ps1 -SaveHistory`** read the demo's resource groups, the demo's, `rg-<prefix>-control`, and `rg-<prefix>-golden` when they exist, with the person's own sign-in.
- **Source:** Azure Cost Management's [Query API](https://learn.microsoft.com/rest/api/cost-management/query/usage), `ActualCost`, daily, from midnight UTC 31 days before the read's day until the read, at each resource group, grouped by resource ID and service name (its limit is two groupings). It never covers the Fabric capacity or licenses, which are outside the demo's resource groups; a `Microsoft.Fabric/capacities` resource in them is left out too.
- **`azure_costs`, one row per day, resource, and service, at the latest read:**

  | Column | Type | What it holds |
  |---|---|---|
  | `run_id` | string | The history run that saved it |
  | `read_id` | string | One read: `<source>:<yyyymmddThhmmssZ>`, as in `cost_reads` |
  | `source` | string | `session` (the session control's stop), `stop` (`stop-demo.ps1 -SaveHistory`), or `deploy` (`deploy.ps1`), each with its reader's sign-in |
  | `read_at_utc` | timestamp | When Cost Management was read |
  | `usage_date` | date | The UTC day the cost accrued (`UsageDate`) |
  | `resource_group` | string | Lowercase |
  | `resource_name` | string | The resource's name, lowercase |
  | `resource_type` | string | `<provider>/<type>`, lowercase, for example `microsoft.compute/virtualmachines` |
  | `service_name` | string | Cost Management's `ServiceName`, for example "Virtual Machines" |
  | `target` | string | What the resource serves: `T1` (`sqlvm01` and its disks and network interface), `T2` (`archost01`, its disks, and the Arc resources), `T3`, `T4`, `T4-replica`, `T5`, `ask` (Ask's relay), `shared` (the rest of the demo resource group: the network, Bastion, monitoring), `control` (the session control's group), or `golden` (the T2 golden snapshots' group) |
  | `cost` | double | In the currency the query returned (`Cost`) |
  | `currency` | string | That currency |
  | `cost_usd` | double | `CostUSD` when Cost Management returns it; null otherwise |
  | `report_date_utc` | date | `usage_date` |

- **`cost_reads`, one row per read and resource group,** so a view tells a day that wasn't read from a day with no cost, and says why a read has no rows:

  | Column | Type | What it holds |
  |---|---|---|
  | `run_id` | string | The history run that saved it |
  | `read_id` | string | One read: `<source>:<yyyymmddThhmmssZ>` |
  | `source` | string | `session`, `stop`, or `deploy`, as in `azure_costs` |
  | `read_at_utc` | timestamp | When Cost Management was read |
  | `resource_group` | string | The resource group it asked for, lowercase |
  | `read_from_date` | date | The first UTC day it covered: 31 days before the read's day |
  | `read_to_date` | date | The last UTC day it covered: the read's own day, up to `read_at_utc` |
  | `outcome` | string | `Read` (its rows are in `azure_costs`; none means no cost in its window), `NotGranted` (refused: the session control's role before an Owner's grant), `TimedOut` (the stop's 90 seconds ran out; recorded as a refused read is), `Unsupported` (Cost Management says it has no data for this subscription or offer yet, as for a subscription less than 48 hours old), or `Failed` |
  | `cost_rows` | integer | How many `azure_costs` rows it saved; 0 for a read with no cost, and for any other outcome |
  | `report_date_utc` | date | The UTC date of `read_at_utc` |

  - **Latest read only:** a read covers whole days. Its save replaces a resource group's `azure_costs` rows for each day of its window, unless a newer read of that resource group (a later `read_at_utc`) covered the day already, so a sum counts each cost once, from the latest read of its day. Every read keeps its `cost_reads` row.
  - **Not read, or no cost:** a resource group's day is read when it falls in the window of one of its `Read` rows in `cost_reads`; a read day with no `azure_costs` row had no cost. A day outside every `Read` window wasn't read, and a view says so, never as a zero cost.
  - **Latency:** Cost Management has a day's costs 8 to 24 hours later for Enterprise Agreement and Microsoft Customer Agreement subscriptions, and up to 72 hours for pay-as-you-go, and the current billing period's charges can change until its invoice closes ([understand Cost Management data](https://learn.microsoft.com/azure/cost-management-billing/costs/understand-cost-mgt-data)). A session's own costs land with the next read after that. A view says "as of" the read's time, and labels the last 3 days read as still changing.
  - **By session:** the Query API is daily or monthly, never hourly, so a session's cost is its day's. A view gives a day's cost to the sessions that ran that day (`scenario_runs`, profile `session`), and says so; two sessions on one day share it.
  - **Empty states:** no read yet (no `cost_reads` row); a read refused (`NotGranted` or `TimedOut`); an offer or a subscription Cost Management has no data for (`Unsupported`); a read that failed (`Failed`); or no cost yet (`Read`, with no rows). Each is said in words, never as a zero cost.
- **`cost_estimates`, one row per estimate `deploy.ps1` made** (`Get-DemoCostEstimate`, at list price from the Azure Retail Prices API), for the lens's actual cost next to the repository's estimate: `run_id`, `estimated_at_utc`, `profile`, `region`, `currency` (USD), `prices_on` (the date of the prices), `session_hours`, `session_cost`, `hourly_running`, `idle_monthly`, `light_use_monthly`, `monthly_worst_case`, `defender_included` (boolean), and `report_date_utc`. It's labeled as an estimate at list price, never as a cost.
- **The model's names** (the lake column in title case, `_utc` as UTC, `_id` as ID, and `target` as Target Key; `run_id` and `report_date_utc` hidden, as in the other tables):
  - **Azure Costs:** Usage Date, Read ID, Read At UTC, Source, Resource Group, Resource Name, Resource Type, Service Name, Target Key, Cost, Currency, and Cost USD.
  - **Cost Reads:** Read ID, Source, Read At UTC, Resource Group, Read From Date, Read To Date, Outcome, and Cost Rows.
  - **Cost Estimates:** Estimated At UTC, Profile, Region, Currency, Prices On, Session Hours, Session Cost, Hourly Running, Idle Monthly, Light Use Monthly, Monthly Worst Case, and Defender Included.

### In the history model

- **New tables:** **Migration Readiness**, **Azure Costs**, **Cost Reads**, and **Cost Estimates**. Their columns are the table's, in the model's own words (`Read At UTC`, `Target Type`, `Readiness`, `Usage Date`, `Service Name`, `Cost`, and so on), with `run_id` and `report_date_utc` hidden, as the other tables. **Target** gets four rows for the costs: `ask`, `shared`, `control`, and `golden`.
- **Unchanged:** **Scenario Runs** and **Incident Windows** have the same columns; they only hold T4's and T5's rows now.
- **An older lakehouse:** the model leaves out a table the lakehouse doesn't have yet, and says so, as for the RCA tables (`FABRIC.SEMANTICMODEL.RCA`), until the next history step creates it: `FABRIC.SEMANTICMODEL.HISTORY`, a **Warning** with the RCA tables' fix (since 2026-12-09, for Migration Readiness).

### Validation, when built

- **Unit tests that fail without each part:** T4's and T5's beats in `scenario_runs` with T1 to T3's IDs unchanged, and their `incident_windows` verdicts; the readiness read, its rows, and its empty states; the costs' rows and reads, the latest-read replacement, the Fabric capacity left out, no ID kept or printed, the currency kept, the stop's 90 seconds, and the target mapping; the role's new actions and a Contributor's environment without them.
- **The live proof:** a Run all session whose history has T4's and T5's beats in `scenario_runs`; a `migration_readiness` row from the session's stop; and `cost_reads` and `azure_costs` rows from the session control's read, a day or more after the session.

## Amendment 2026-12-09: Wave 2's views (Feature Enhancements 2)

- **Why:** the owner's request of 2026-12-09 ("Go ahead and do all the suggestions you provided"). The design passed the coordinator's gate the same day ("Go for the Wave 2 views design as written"), with one adjustment for the game, below. The views read the data contract of the amendment above.
- **Where:** three pages, one line each in the navigation: **Executive summary** after Mission Control, **Find the fault** after Session replay, and **Costs** after Trends. The kiosk gets a fourth scene, **Executive summary**, for 20 seconds, after the replay.
- **The honest-detection boundary:** what a view measures comes from the evidence alone: the telemetry, Azure Monitor's metrics, the RCA capture, and the blind investigation's `find_incidents`. Anything compared with what the demo injected sits in its own block, **Graded against the answer key**, outlined in sand with a **Grading** badge, and lists the misses; nothing outside it reads `scenario_runs`' beats, `incident_windows`, or the Database Agent finding. Each Ask on these pages hands the chat measured data only (ADR 0031, decision 7).
- **Who, and what it costs:** every viewer sees all three; they write nothing anywhere but the game's scores in the player's own browser. They're DAX reads on `SM_DatabaseHub_History` as the signed-in viewer: no new Azure or Fabric resource, meter, role, or permission, and nothing to set. `./scripts/deploy.ps1` publishes them with the app. Until the history has a table a view reads, that part says so in words, never as a zero.
- **The look:** the app's own, in light, dark, and high contrast. The band's sand is one token, `--status-grading`, held to 4.5:1 on every surface and state by `app.test.ts`, as the stage's are for the kiosk; every color in `src/styles/wave2.css` is a theme token, which the same test checks.

### The executive view (W2-c)

- **A session in plain words,** the latest by default, with Mission Control's **Session** picker (sessions only, never a lone incident request), and the global filter's period for the cost and readiness:
  - **A headline:** "ContosoCare's 6 services ran 1 h 30 min on 17 Nov, from 13:30 UTC. The investigation found 9 incidents from the evidence alone; the longest, Scheduling's, cleared in 23 min."
  - **Each service's health:** its strip over the session's minutes and the telemetry's 15 minutes after them (`causeWindow`), minute by minute: **Incident** where the blind investigation found one (from its first sample at its level to its first sample back under; without an end, only while its data lasts), **Healthy** where the telemetry or Azure Monitor has a sample (T1 to T3's bins over their own step, T4's and T5's points over their own span), and **No data** elsewhere, each with its glyph and word. Its share is of the measured minutes only, so a stretch without data counts as neither.
  - **Incidents, found and cleared:** the investigation's incidents on the filter's targets, the three longest in business words with their time to clear, then all of them, and what wasn't captured, in the investigation's own words. Without the RCA tables, the view says the incidents aren't investigated, and why.
  - **The band:** the scoreboard's own scores of the session's faults (`gradedBand`): caught *x* of the faults the evidence can show, with the median times to signal and to recover; every miss in words; and the faults the scoreboard marks **Not supported** listed apart, never as misses.
  - **T2's readiness** and **the demo's cost:** below.
- **The kiosk's scene:** the headline, the strips, the band with its label, the readiness, and the cost, in large type on the stage.

### T2's readiness at every session (item 10's app side)

- **The newest verdict,** in the migration card (Estate's T2 and Findings' optimization) and the executive view: Database Hub's live inventory when the app reads it; else the newer of the history's latest read (`Migration Readiness`, up to the period's last day, so it can be from before the period), labeled **From the history**, and the verdict saved at deploy, labeled **Saved at deploy**, as before.
- **Its trend:** one mark per read in the period, oldest first: "Ready for 2 of 3", or "Not assessed yet" for a read before Azure assessed T2, with a glyph and the read's time.
- **A model without the table** keeps the saved verdict, and the executive view says the reads aren't in the history yet.

### The FinOps lens (W2-e), "Costs"

- **Its heading, once:** "Actual cost, as Cost Management reports it", as of the newest read with costs and who read it, then "The Fabric capacity and licenses aren't included". The executive view says both the same way.
- **What it shows, from section 3's rules:**
  - **Tiles:** the period's total, a session day on average, the month to date, and the newest estimate for a session at list price, labeled an estimate. Each amount is in its own currency, side by side, never two added together.
  - **Cost by day:** one column per UTC day, stacked by what each resource serves. A day no `Read` window of `Cost Reads` covered is a hatched gap labeled **Not read**, never a zero, and a read day with no `Azure Costs` row had no cost. A day some resource groups' reads covered and others' didn't is **Partly read**, naming the groups. The last 3 days of each resource group's newest read are lighter, **Still changing**. With two currencies, a chart each.
  - **Cost by service:** Cost Management's service names over the period's read days.
  - **Sessions:** each session's day (`scenario_runs`, profile `session`, its own row only) with that day's actual cost, labeled the day's, shared when two sessions ran that day, beside the estimate.
- **Empty states, in words:**
  - a model without the cost tables: `./scripts/deploy.ps1` updates it;
  - no `Cost Reads` row: no read yet;
  - only refused reads (`NotGranted`, `TimedOut`): an Owner's `./scripts/grant-safety-stop.ps1`;
  - `Unsupported` or `Failed`;
  - `Read` with no rows: no cost yet;
  - no read covering the period;
  - a newer read refused beside an older one with costs, which shows the costs and names the refusal.

### "Find the fault", a workshop game (W2-d)

- **The game:** a player picks a saved session (its own `scenario_runs` row only) and reads its evidence blind: the telemetry per target, T4's and T5's captures, and a replay of the service map from the telemetry alone. On request, **hints** show the blind investigation's incidents, a point each.
- **Guesses:** a team names any number of faults, each by target, kind, and time.
- **The reveal** ("Reveal: graded against the answer key") is the only step that reads the session's beats:
  - a guess matches a fault on the same target whose window, widened by 5 minutes at each end, holds its time: 3 points with the same kind, 1 with another, each fault matched once;
  - a fault the scoreboard marks **Not supported** (T4's idle-in-transaction, locking-blocking, io-pressure, and missing-index, for example) is listed as "not in the evidence", never as the players' miss (the coordinator's adjustment, 2026-12-09);
  - the reveal lists every fault with its window and matching guess, every miss, and every false alarm, minus the hints used.
- **Scores:** in the player's own browser's local storage, per session and team, as a leaderboard on the screen with **Clear scores**. Nothing is shared or sent (the coordinator's decision, 2026-12-09).
- **As built:** the evidence is nine charts over the session's minutes and the 15 either side, one per signal with a line per target: CPU (T1 to T4), blocked processes, wait time, Buffer IO waits, and Log Rate Governor waits (T1 to T3), T4's active connections and its read replica's lag, and T5's normalized RU and 429s. They come from T1 to T3's bins and T4's and T5's measured captures (`postgres-series-measured`, `cosmos-series-measured`). The hints are the investigation's incidents in time order. The session list is its own query (`game-sessions`), filtered to each session's own row. The reveal alone reads `Scenario Runs`, `Incident Windows`, and the Database Agent finding, and takes **Not supported** from the scoreboard's own `scorePlan` on the same evidence.

### Validation

- **Unit tests that fail without each part:**
  - **The executive view:** each service's minutes and share; an incident without an end; the headline's wording; the band's misses and the faults not in the evidence; the band labeled and absent without a session; nothing outside the band naming a fault; and its Asks blind (`executive.test.ts`, `wave2.test.tsx`, `ask-blind.test.tsx`).
  - **The lens:** a day no read covered never a zero; partly read days; the last 3 days still changing; currencies apart; a day shared between its sessions; the month to date; each empty state; and no resource group that isn't a bare name (`finops.test.ts`, `wave2.test.tsx`).
  - **The game:** the time tolerance, one guess per fault, the kind's points, the same kind preferred, misses, false alarms, hints, the faults not in the evidence never a miss, a guess's time past midnight, and the scores per session and team in local storage (`game.test.ts`); no beat, incident window, or agent finding read until the reveal, and the reveal's grading (`wave2.test.tsx`).
  - **The readiness:** the reads, their marks, and the newest verdict between the history and the deploy's (`readiness-history.test.ts`).
  - **The rest:** the kiosk's fourth scene, the navigation's places, and the band's sand at 4.5:1 (`mission.test.tsx`, `app-rca.test.tsx`, `app.test.ts`).
- **The live proof,** in the Final tests session, at the final SHA:
  - the executive view and its kiosk scene on a net-new environment's session;
  - the lens on the owner's environment first, where the update reads its 31 days, and then on the net-new environment a day after its session, when Cost Management has its costs;
  - one round of the game on that session, with its reveal;
  - each in light, dark, and high contrast.

## Sources

Checked 2026-11-19.

- [Fabric Apps overview](https://learn.microsoft.com/fabric/apps/overview), [hosting](https://learn.microsoft.com/fabric/apps/hosting), [connectors](https://learn.microsoft.com/fabric/apps/connectors)
- [Database Hub overview](https://learn.microsoft.com/fabric/database/hub/overview)
- [Fullscreen API](https://developer.mozilla.org/docs/Web/API/Fullscreen_API) and [`prefers-reduced-motion`](https://developer.mozilla.org/docs/Web/CSS/@media/prefers-reduced-motion) (MDN)
- [WCAG 2.2: Pause, Stop, Hide](https://www.w3.org/WAI/WCAG22/Understanding/pause-stop-hide.html), [Contrast (Minimum)](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html), [Non-text Contrast](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html), and [Use of Color](https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html) (checked 2026-11-23)
- [Fluent UI React v9: theming](https://storybooks.fluentui.dev/react/?path=/docs/concepts-developer-theming--docs) (checked 2026-11-23)
- Machado, Oliveira, and Fernandes, [A Physiologically-based Model for Simulation of Color Vision Deficiency](https://www.inf.ufrgs.br/~oliveira/pubs_files/CVD_Simulation/CVD_Simulation.html) (IEEE TVCG, 2009), and Ottosson, [A perceptual color space for image processing](https://bottosson.github.io/posts/oklab/) (OKLab, 2020), for the color-vision checks (checked 2026-11-23)
