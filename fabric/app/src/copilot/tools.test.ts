import { describe, expect, it, vi } from "vitest";

import { ALLOWED_ROUTES, readEstate, type EstateScope, type EstateView } from "../../rayfin/functions/src/estate-core";
import { catalogForCheck } from "@/data/queries";
import type { EntryView, LogReadAnswer } from "@/lib/incident-log-client";
import { parameterCellText } from "@/lib/manage-client";
import { SCENARIOS } from "@/lib/scenarios";
import { INVESTIGATION_TOOL_NAMES } from "@/rca/tools";
import { checkProposal, INCIDENT_NOT_NAMED, NO_REASON, ONE_PER_ANSWER, PROPOSAL_REFUSED, PROPOSE_ACTION, PROPOSE_ACTION_SPEC, proposalAccessOf, proposalAnswer, TOO_MANY_CALLS, UNKNOWN_FIELD } from "./actions";
import { foldNames, wholeModelRefusal } from "./answer-key";
import { checkDax, createToolRunner, daxCode, ESTATE_VIEWS, LIVE_NO_ANSWER, LIVE_UNAVAILABLE, LOG_NO_ANSWER, LOG_SOURCE, normalizeDax, plainCodeRefusal, READ_INCIDENT_LOG, resultForModel, stripDaxComments, toolSpecs, type DaxRun } from "./tools";

// Every route path the estate function can call, as text Copilot must never get (R925 review).
const ROUTE_TEXT = new RegExp(ALLOWED_ROUTES.map((r) => r.split(" ")[1].replace(/[/.]/g, "\\$&")).join("|"));

/** ASCII text in its fullwidth forms (U+FF01 to U+FF5E), spaces kept: what a lookalike name looks like. */
const fullwidth = (text: string) => text.replace(/[!-~]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 0xfee0));

const rows = [
    { "Bucket UTC": "2026-11-17T10:00:00.000Z", "Target Key": "T1", CpuPct: 41.23456 },
    { "Bucket UTC": "2026-11-17T10:05:00.000Z", "Target Key": "T1", CpuPct: 88.2 },
    { "Bucket UTC": "2026-11-17T10:00:00.000Z", "Target Key": "T3", CpuPct: 12 },
];

describe("checkDax", () => {
    it("accepts EVALUATE and DEFINE queries, comments first", () => {
        expect(checkDax("EVALUATE ROW(\"a\", 1)")).toBeNull();
        expect(checkDax("// why\n-- note\n/* block */ DEFINE VAR x = 1 EVALUATE ROW(\"a\", x)")).toBeNull();
        expect(stripDaxComments("/* a */ EVALUATE // b")).toBe("EVALUATE");
    });

    it("refuses anything that isn't a DAX query", () => {
        expect(checkDax("")).toMatch(/empty/);
        expect(checkDax("SELECT * FROM t")).toMatch(/EVALUATE/);
        expect(checkDax("DEFINE VAR x = 1")).toMatch(/no EVALUATE/);
        expect(checkDax(`EVALUATE ${"x".repeat(20_001)}`)).toMatch(/longer/);
    });

    // ADR 0031: the chat can't read the demo's answer key, even by writing DAX, nor through a measure that reads it.
    it("refuses the answer key's tables and the measures that read them, in plain words", () => {
        expect(checkDax("EVALUATE TOPN ( 20, 'Incident Windows' )")).toMatch(/^Incident Windows holds the demo's answer key/);
        expect(checkDax("EVALUATE FILTER ( 'analysis   findings', TRUE () )")).toMatch(/^Analysis Findings holds/);
        expect(checkDax("EVALUATE Scenario Runs")).toMatch(/^Scenario Runs holds/);
        expect(checkDax('EVALUATE ROW ( "n", [Incidents] )')).toMatch(/^\[Incidents\] reads the demo's answer key/);
        expect(checkDax("EVALUATE SUMMARIZECOLUMNS ( 'Telemetry Snapshots'[Bucket UTC], \"c\", [cpu in incident window] )")).toMatch(/^\[CPU In Incident Window\] reads/);
        expect(checkDax("EVALUATE SUMMARIZECOLUMNS ( 'Telemetry Snapshots'[Bucket UTC], \"CpuPct\", [CPU (%)], \"Blocked\", [Blocked Processes (peak)] )")).toBeNull();
    });

    // The review of 34a9732: a comment marker inside a string hid the rest of the query from the check, which then ran it.
    it("refuses the answer key behind a string that holds a comment marker", () => {
        for (const query of [
            `EVALUATE VAR s = "--" RETURN 'Scenario Runs'`,
            `EVALUATE VAR s = "a//" RETURN 'Scenario Runs'`,
            `EVALUATE VAR s = "/*"\nRETURN 'Scenario Runs'\n// */`,
            `EVALUATE VAR s = "--" RETURN ROW ( "n", [Injected Faults] )`,
            `EVALUATE VAR s = 'a--b' RETURN 'Incident Windows'`,
        ]) {
            expect(checkDax(query), query).toMatch(/answer key/);
        }
    });

    // The re-review of 817b81c: functions that read the whole model reached the answer key without naming it. COLUMNSTATISTICS
    // returned every column's range (the scenario IDs, the first and last injection, the number of faults), and
    // INFO.VIEW.MEASURES the descriptions that named scenarios.
    it("refuses the functions that read the whole model, however they're written", () => {
        for (const [query, refusal] of [
            ["EVALUATE COLUMNSTATISTICS ()", /^COLUMNSTATISTICS returns/],
            [`EVALUATE FILTER ( COLUMNSTATISTICS (), [Table Name] = "Scenario" & " Runs" )`, /^COLUMNSTATISTICS returns/],
            ["evaluate columnstatistics()", /^COLUMNSTATISTICS returns/],
            ["EVALUATE INFO.VIEW.MEASURES ()", /^INFO functions return/],
            [`EVALUATE SELECTCOLUMNS ( INFO.VIEW.MEASURES (), "d", [Description] )`, /^INFO functions return/],
            ["EVALUATE INFO.TABLES ()", /^INFO functions return/],
            ["EVALUATE info.view.columns()", /^INFO functions return/],
            ["EVALUATE INFO /* x */ . VIEW.TABLES ()", /^INFO functions return/],
            ["DEFINE VAR t = INFO.MEASURES () EVALUATE t", /^INFO functions return/],
            ["EVALUATE CALENDARAUTO ()", /^CALENDARAUTO reads/],
            ["EVALUATE CALENDARAUTO ( 6 )", /^CALENDARAUTO reads/],
            [`EVALUATE ROW ( "n", EXTERNALMEASURE ( "Injected" & " Faults", INTEGER ) )`, /^EXTERNALMEASURE names/],
        ] as const) {
            expect(checkDax(query), query).toMatch(refusal);
        }
    });

    it("refuses an answer-key measure however it's spaced, and a whole-model function's name anywhere, as a key table's", () => {
        expect(checkDax('EVALUATE ROW ( "n", [ Injected Faults ] )')).toMatch(/^\[Injected Faults\] reads/);
        expect(checkDax("EVALUATE ROW ( \"n\", [Injected\n    Faults] )")).toMatch(/^\[Injected Faults\] reads/);
        // TABLEOF reaches a table only through a column or measure it names, and every measure an answer-key table hosts is refused.
        expect(checkDax("EVALUATE FILTER ( TABLEOF ( [Scenario Requests] ), TRUE () )")).toMatch(/^\[Scenario Requests\] reads/);
        expect(checkDax("EVALUATE TOPN ( 5, TABLEOF ( 'Telemetry Snapshots'[Metric] ) )")).toBeNull();
        // The review of bfbbe2a: like a key table's name, a whole-model function's is refused in a string or a comment too, so
        // no misreading of where one ends can hide a call. Until then, these ran.
        for (const [query, refusal] of [
            [`EVALUATE ROW ( "note", "INFO.VIEW and COLUMNSTATISTICS () aren't run" )`, /^COLUMNSTATISTICS returns/],
            ['EVALUATE ROW ( "a", 1 ) // INFO.VIEW.TABLES ()', /^INFO functions return/],
            ['EVALUATE ROW ( "a", 1 ) /* CALENDARAUTO () */', /^CALENDARAUTO reads/],
            ["EVALUATE TOPN ( 1, 'EXTERNALMEASURE' )", /^EXTERNALMEASURE names/],
        ] as const) {
            expect(checkDax(query), query).toMatch(refusal);
            expect(checkDax(query), query).toMatch(/Leave its name out of the query's strings, comments, and names too\.$/);
        }
        expect(checkDax("EVALUATE SUMMARIZECOLUMNS ( 'Telemetry Snapshots'[Metric], \"Info\", [Wait Time (s)] )")).toBeNull();
    });

    // The coordinator's hardening of 9f3d35f: a key name spelled with lookalike or invisible characters passed the name
    // check, and the engine may compare names with a collation that doesn't tell them apart (width, a long s, a sharp s,
    // accents, or characters it gives no weight).
    it("refuses a key table or measure spelled with lookalike or invisible characters", () => {
        for (const [what, query, refusal] of [
            ["fullwidth", `EVALUATE TOPN ( 1, '${fullwidth("Incident Windows")}' )`, /^Incident Windows holds/],
            ["long s", "EVALUATE TOPN ( 1, 'Analy\u017Fis Findings' )", /^Analysis Findings holds/],
            ["zero-width joiner", "EVALUATE TOPN ( 1, 'Inci\u200Ddent Windows' )", /^Incident Windows holds/],
            ["soft hyphen", "EVALUATE TOPN ( 1, 'Scena\u00ADrio Runs' )", /^Scenario Runs holds/],
            ["an accent", "EVALUATE TOPN ( 1, 'Inc\u00EDdent Windows' )", /^Incident Windows holds/],
            ["a control inside", "EVALUATE TOPN ( 1, 'Incident\u0000 Windows' )", /^Incident Windows holds/],
            ["fullwidth measure", `EVALUATE ROW ( "n", [${fullwidth("Injected Faults")}] )`, /^\[Injected Faults\] reads/],
            ["long s measure", 'EVALUATE ROW ( "n", [Scenario Reque\u017Fts] )', /^\[Scenario Requests\] reads/],
            ["zero-width joiner measure", 'EVALUATE ROW ( "n", [Injec\u200Dted Faults] )', /^\[Injected Faults\] reads/],
            ["soft hyphen measure", 'EVALUATE ROW ( "n", [Injected Fa\u00ADults] )', /^\[Injected Faults\] reads/],
            ["sharp s measure", 'EVALUATE ROW ( "n", [History Freshne\u00DF Label] )', /^\[History Freshness Label\] reads/],
        ] as const) {
            expect(checkDax(query), what).toMatch(refusal);
        }
        // A whole-model function's name, too, folded before that check.
        expect(checkDax(`EVALUATE ${fullwidth("COLUMNSTATISTICS")} ()`)).toMatch(/^COLUMNSTATISTICS returns/);
        expect(checkDax("EVALUATE COLUMN\u200BSTATISTICS ()")).toMatch(/^COLUMNSTATISTICS returns/);
        expect(checkDax("EVALUATE INFO.VIEW.MEA\u00ADSURES ()")).toMatch(/^INFO functions return/);
    });

    // Every name in the model is plain ASCII (guide.test.ts), so the fold needn't know every character a collation ignores.
    it("refuses any other character outside plain ASCII in a query's code, and lets strings and comments hold any text", () => {
        for (const [what, query, char] of [
            ["a zero-width joiner for the space", "EVALUATE TOPN ( 1, 'Incident\u200DWindows' )", "U+200D"],
            ["an emoji, which an older collation may give no weight", "EVALUATE TOPN ( 1, 'Incident \u{1F600}Windows' )", "U+1F600 (\u{1F600})"],
            ["a Cyrillic I", "EVALUATE TOPN ( 1, '\u0406ncident Windows' )", "U+0406 (\u0406)"],
            ["a no-break space", "EVALUATE TOPN ( 1, 'Telemetry\u00A0Snapshots' )", "U+00A0"],
            ["a bell", "EVALUATE TOPN ( 1, 'Telemetry\u0007 Snapshots' )", "U+0007"],
            ["curly quotes", "EVALUATE TOPN ( 1, \u2018Telemetry Snapshots\u2019 )", "U+2018 (\u2018)"],
            ["an em dash for a minus", 'EVALUATE ROW ( "n", [CPU (%)] \u2014 1 )', "U+2014 (\u2014)"],
            // A column the query names itself, too: the rule can't tell it from the model's names, and says to rename it.
            ["a column the query names", "EVALUATE SUMMARIZECOLUMNS ( 'Target'[Target Key], \"\u0394 CPU\", [CPU (%)] ) ORDER BY [\u0394 CPU]", "U+0394 (\u0394)"],
        ] as const) {
            expect(checkDax(query), what).toMatch(/^The query has the character U\+[0-9A-F]{4,5}\b.*plain ASCII/);
            expect(checkDax(query), what).toContain(`the character ${char} outside a string`);
        }
        for (const query of [
            'EVALUATE ROW ( "Note", "Caf\u00E9 \u00B7 12 \u00B0C \u2014 \u{1F600}\u200B" )',
            "// R\u00E9sum\u00E9 \u2014 CPU per target\r\nEVALUATE SUMMARIZECOLUMNS ( 'Target'[Target Key], \"\u0394 CPU\", [CPU (%)] )",
            '/* \u00A0\u200B\u2028 */ EVALUATE ROW ( "a", 1 ) -- fin \u2713',
        ]) {
            expect(checkDax(query), query).toBeNull();
        }
    });

    // The review of bfbbe2a: a lone CR ended a line comment here, and CR was allowed in code, so if the engine ends a comment
    // only at a line feed, a quote, an apostrophe, or a block comment after the CR hid the next line from the check, and the
    // engine ran it. Before fb964e7, the opposite guess was the hole. run_dax now reads, and sends, each CR and form feed as a
    // line feed, so the check never guesses where the engine ends a comment.
    it("reads each CR and form feed as a line feed, as run_dax sends the query, so it never guesses where a comment ends", () => {
        for (const query of [
            'EVALUATE // x\r"\nCOLUMNSTATISTICS () // "',
            "EVALUATE -- x\r'\nINFO.VIEW.MEASURES () -- '",
            "EVALUATE // x\r/*\nCOLUMNSTATISTICS () // */",
        ]) {
            expect(checkDax(query), JSON.stringify(query)).toMatch(/^(COLUMNSTATISTICS returns|INFO functions return)/);
        }
        expect(normalizeDax("a\r\nb\rc\fd\ne\r\n\r\nf")).toBe("a\nb\nc\nd\ne\n\nf");
        expect(stripDaxComments('EVALUATE ROW ( "a", 1 ) // note\r\nEVALUATE ROW ( "b", 2 )')).toBe('EVALUATE ROW ( "a", 1 ) \nEVALUATE ROW ( "b", 2 )');
        // A CR or form feed between tokens is whitespace, as a line feed is: the query runs (a form feed was refused until then).
        expect(checkDax('EVALUATE\fROW ( "a", 1 )')).toBeNull();
        expect(checkDax('EVALUATE\rROW ( "a", 1 )\r\n')).toBeNull();
        // After a comment, either one ends it, as a line feed does.
        expect(checkDax('EVALUATE ROW ( "a", 1 ) // note\rEVALUATE COLUMNSTATISTICS ()')).toMatch(/^COLUMNSTATISTICS returns/);
        expect(checkDax('EVALUATE ROW ( "a", 1 ) -- note\fEVALUATE INFO /* x */ .VIEW.MEASURES ()')).toMatch(/^INFO functions return/);
    });

    // The same review: a vertical tab didn't end a line comment here, though Unicode makes it a line break, as it does U+0085,
    // U+2028, and U+2029. Each now ends one, and is then refused as code, so the query is refused whatever the engine does.
    it("ends a line comment at a vertical tab, U+0085, U+2028, or U+2029, and refuses each there as code", () => {
        for (const [name, lineBreak, code] of [["VT", "\v", "U+000B"], ["NEL", "\u0085", "U+0085"], ["LS", "\u2028", "U+2028"], ["PS", "\u2029", "U+2029"]] as const) {
            expect(checkDax(`EVALUATE ROW ( "a", 1 ) // note${lineBreak}EVALUATE COLUMNSTATISTICS ()`), name).toMatch(/^COLUMNSTATISTICS returns/);
            // A name split by a comment, which only the code check finds, so this case needs the comment to end.
            expect(checkDax(`EVALUATE ROW ( "a", 1 ) -- note${lineBreak}EVALUATE INFO /* x */ .VIEW.MEASURES ()`), name).toMatch(/^INFO functions return/);
            expect(checkDax(`EVALUATE ROW ( "a", 1 ) // note${lineBreak}more note`), name).toContain(`the character ${code} outside a string`);
            // In a string or a block comment, it's text.
            expect(checkDax(`EVALUATE ROW ( "a", "x${lineBreak}y" ) /* ${lineBreak} */`), name).toBeNull();
        }
    });

    it("refuses none of the app's own queries for a character or a whole-model function's name, anywhere in them", () => {
        const catalog = catalogForCheck(new Date(Date.UTC(2026, 10, 17)));
        expect(catalog.length).toBeGreaterThan(15);
        for (const spec of catalog) {
            expect(plainCodeRefusal(spec.dax), spec.id).toBeNull();
            expect(wholeModelRefusal(foldNames(spec.dax)), spec.id).toBeNull();
        }
    });

    it("reads strings and names whole when it strips comments, with their doubled quotes", () => {
        expect(stripDaxComments(`EVALUATE ROW ( "a", "--x" ) // tail`)).toBe(`EVALUATE ROW ( "a", "--x" )`);
        expect(stripDaxComments(`EVALUATE ROW ( "a", "say ""//"" here" ) -- tail`)).toBe(`EVALUATE ROW ( "a", "say ""//"" here" )`);
        expect(stripDaxComments(`EVALUATE 'a--b'[c /* d ]]] -- e`)).toBe(`EVALUATE 'a--b'[c /* d ]]]`);
        expect(stripDaxComments(`EVALUATE /* "a */ ROW ( "b", 1 )`)).toBe(`EVALUATE   ROW ( "b", 1 )`);
        expect(daxCode(`EVALUATE ROW ( "a", "INFO.X ()" ) // COLUMNSTATISTICS ()\n'b--c'[d /* e ]]] -- f`)).toBe(`EVALUATE ROW ( "", "" ) \n''[] `);
        // Naming a table in a comment is refused with it: the query runs as written.
        expect(checkDax(`EVALUATE ROW ( "a", 1 ) // not 'Scenario Runs'`)).toMatch(/^Scenario Runs holds/);
    });
});

describe("the tool runner", () => {
    it("runs DAX through the connector and answers with compact rows the chart can use", async () => {
        const runDax = vi.fn().mockResolvedValue(rows);
        const onDax = vi.fn();
        const runner = createToolRunner({ runDax, onDax });
        const out = await runner.run("run_dax", { query: "EVALUATE 'Telemetry Snapshots'", purpose: "CPU per bin" });
        expect(out.ok).toBe(true);
        const parsed = JSON.parse(out.text);
        expect(parsed).toMatchObject({ resultId: "r1", rowCount: 3, columns: ["Bucket UTC", "Target Key", "CpuPct"] });
        expect(parsed.rows[0]).toEqual(["2026-11-17T10:00:00Z", "T1", 41.2346]);
        expect(runDax).toHaveBeenCalledWith("EVALUATE 'Telemetry Snapshots'", 2000);
        expect(onDax.mock.calls[0][0]).toMatchObject({ id: "r1", purpose: "CPU per bin", rowCount: 3 });
    });

    it("reports a refused or failed query to Copilot and the viewer, without throwing", async () => {
        const onDax = vi.fn();
        const runner = createToolRunner({ runDax: vi.fn().mockRejectedValue(new Error("The model rejected the query: bad column")), onDax });
        expect(await runner.run("run_dax", { query: "DROP TABLE x", purpose: "p" })).toMatchObject({ ok: false, text: expect.stringMatching(/^Not run/) });
        expect(await runner.run("run_dax", { query: "EVALUATE x", purpose: "p" })).toMatchObject({ ok: false, text: expect.stringMatching(/bad column/) });
        expect(onDax).toHaveBeenCalledTimes(2);
        expect(onDax.mock.calls[1][0].error).toMatch(/bad column/);
    });

    // The review of bfbbe2a: the engine never reads a CR or a form feed, and "Show the sources" shows the query as it was sent.
    it("sends the query with a line feed for each CR and form feed, the text it checked, and shows that text", async () => {
        const runDax = vi.fn().mockResolvedValue(rows);
        const onDax = vi.fn();
        const runner = createToolRunner({ runDax, onDax });
        // The second hides, behind a CR, a key name that no fold matches and no raw check finds. Sent with the CR, it ran if the
        // engine ends a comment only at a line feed. With a line feed for the CR, the check and the engine both read the quote
        // after the comment as a string's start, so the name inside is text for both, and the engine refuses the query.
        const accepted = ['// CPU per target\r\nEVALUATE\fROW ( "a", 1 )\r', "EVALUATE // x\r\"\nTOPN ( 1, 'Incident \u{1F600}Windows' ) // \""];
        for (const query of accepted) expect(await runner.run("run_dax", { query, purpose: "p" }), JSON.stringify(query)).toMatchObject({ ok: true });
        const sent = runDax.mock.calls.map(([query]) => query as string);
        expect(sent).toEqual(['// CPU per target\nEVALUATE\nROW ( "a", 1 )', "EVALUATE // x\n\"\nTOPN ( 1, 'Incident \u{1F600}Windows' ) // \""]);
        expect(onDax.mock.calls.map(([run]) => run.query)).toEqual(sent);
        // A refused query isn't sent, and the viewer sees it as it was checked.
        const refused = 'EVALUATE // x\r"\nCOLUMNSTATISTICS () // "';
        expect(await runner.run("run_dax", { query: refused, purpose: "p" })).toMatchObject({ ok: false, text: expect.stringMatching(/^Not run: COLUMNSTATISTICS returns/) });
        expect(runDax).toHaveBeenCalledTimes(2);
        expect(onDax.mock.calls[2][0]).toMatchObject({ query: normalizeDax(refused), error: expect.stringMatching(/^COLUMNSTATISTICS returns/) });
        for (const run of onDax.mock.calls.map(([r]) => r as DaxRun)) expect(run.query).not.toMatch(/[\r\f]/);
    });

    it("draws a validated chart from a result, and refuses unknown columns or results", async () => {
        const onChart = vi.fn();
        const runner = createToolRunner({ runDax: vi.fn().mockResolvedValue(rows), onChart });
        await runner.run("run_dax", { query: "EVALUATE x", purpose: "p" });
        const ok = await runner.run("show_chart", { resultId: "r1", kind: "line", title: "T1 peaked at 88 %", x: "Bucket UTC", y: ["CpuPct"], series: "Target Key", unit: "percent" });
        expect(ok.ok).toBe(true);
        expect(onChart.mock.calls[0][0]).toMatchObject({ kind: "line", x: "Bucket UTC", y: "CpuPct", series: "Target Key", unit: "%", rows });
        expect(await runner.run("show_chart", { resultId: "r9", kind: "line", title: "t", x: "a", y: ["b"] })).toMatchObject({ ok: false });
        expect((await runner.run("show_chart", { resultId: "r1", kind: "bar", title: "t", x: "Nope", y: ["CpuPct"] })).text).toMatch(/Unknown column/);
        expect((await runner.run("show_chart", { resultId: "r1", kind: "line", title: "t", x: "Bucket UTC", y: ["CpuPct", "CpuPct"], series: "Target Key" })).text).toMatch(/one field/);
        expect((await runner.run("show_chart", { resultId: "r1", kind: "line", title: "t", x: "Bucket UTC", y: ["CpuPct"], unit: "constructor" })).ok).toBe(true);
    });

    it("shows follow-ups and says when the live estate isn't deployed", async () => {
        const onFollowups = vi.fn();
        const runner = createToolRunner({ runDax: vi.fn(), onFollowups });
        expect(await runner.run("suggest_followups", { questions: ["Why T1?", " ", "What next?"] })).toMatchObject({ ok: true });
        expect(onFollowups).toHaveBeenCalledWith(["Why T1?", "What next?"]);
        expect((await runner.run("estate_overview", { view: "health" })).text).toMatch(/isn't available/);
        expect((await runner.run("shell", {})).text).toMatch(/no tool named/);
    });

    it("shows the routes that answered in the dock's row, and gives Copilot the data without them", async () => {
        const onEstate = vi.fn();
        const estate = vi.fn().mockResolvedValue({ source: ["POST /savedView/resources/list"], data: { totalDatabases: 3 }, errors: [] });
        const runner = createToolRunner({ runDax: vi.fn(), estate, onEstate });
        const out = await runner.run("estate_overview", { view: "nonsense" });
        expect(estate).toHaveBeenCalledWith("inventory");
        expect(out.ok).toBe(true);
        expect(JSON.parse(out.text)).toMatchObject({ view: "inventory", data: { totalDatabases: 3 } });
        expect(JSON.parse(out.text).source).toBeUndefined();
        expect(out.text).not.toMatch(ROUTE_TEXT);
        expect(onEstate.mock.calls[0][0]).toMatchObject({ source: ["POST /savedView/resources/list"], result: { totalDatabases: 3 } });
    });

    // R925: Copilot repeated "401" from the route errors it was given. It gets plain words now; the routes stay in the function's log.
    it("gives Copilot one plain sentence when the live view isn't available, and doesn't call the function again", async () => {
        let off: string | null = null;
        const onEstate = vi.fn();
        // As the function answers: it lists each route it called in source, the failed ones too.
        const estate = vi.fn().mockResolvedValue({
            source: ["POST /health/v2/filtered-summary", "POST /cosmosDb/health/summary"],
            data: {},
            errors: ["POST /health/v2/filtered-summary: HTTP 401 Unauthorized", "POST /cosmosDb/health/summary: HTTP 401 Unauthorized"],
            unavailable: "Database Hub's live view isn't available to the app",
        });
        const runner = createToolRunner({ runDax: vi.fn(), estate, onEstate, liveOff: () => off, onLiveUnavailable: (r) => (off = r) });
        const first = await runner.run("estate_overview", { view: "health" });
        expect(first.ok).toBe(false);
        expect(first.text).toMatch(/^Database Hub's live view isn't available to the app\. Don't call estate_overview again/);
        expect(first.text).not.toMatch(/HTTP|401|\/health|cosmosDb/);
        expect(off).toBe("Database Hub's live view isn't available to the app.");
        expect(onEstate.mock.calls[0][0]).toMatchObject({ view: "health", source: [], error: "Database Hub's live view isn't available to the app." });
        const second = await runner.run("estate_overview", { view: "security" });
        expect(second).toMatchObject({ ok: false });
        expect(estate).toHaveBeenCalledTimes(1);
        // A sentence that carries a code or a route is replaced by the dock's own.
        const noisy = createToolRunner({ runDax: vi.fn(), estate: vi.fn().mockResolvedValue({ source: [], data: {}, unavailable: "HTTP 401 from /auth/warnings" }) });
        expect((await noisy.run("estate_overview", { view: "security" })).text).toMatch(new RegExp(`^${LIVE_UNAVAILABLE.replace(/\./g, "\\.")}`));
    });

    it("says in plain words when no route answered for another reason, without making it last the conversation", async () => {
        const onLiveUnavailable = vi.fn();
        const onEstate = vi.fn();
        // Every route failed: the function lists each one it called in source, with its reason in errors, and zeros in data.
        const routes = ["GET /auth/warnings", "GET /auditing/warnings", "GET /cmk/warnings"];
        const estate = vi.fn().mockResolvedValue({
            source: routes,
            data: { authentication: { warnings: [], warningCount: 0, complete: false }, auditing: { warnings: [], warningCount: 0, complete: false }, customerManagedKeys: { warnings: [], warningCount: 0, complete: false } },
            errors: routes.map((r) => `${r}: HTTP 503 Service Unavailable`),
        });
        const runner = createToolRunner({ runDax: vi.fn(), estate, onLiveUnavailable, onEstate });
        const out = await runner.run("estate_overview", { view: "security" });
        expect(out).toMatchObject({ ok: false });
        expect(out.text).toContain(LIVE_NO_ANSWER);
        expect(out.text).not.toMatch(/HTTP|503|warningCount/);
        expect(out.text).not.toMatch(ROUTE_TEXT);
        expect(onEstate.mock.calls[0][0]).toMatchObject({ view: "security", source: [], error: LIVE_NO_ANSWER });
        expect(onEstate.mock.calls[0][0].result).toBeUndefined();
        expect(onLiveUnavailable).not.toHaveBeenCalled();
        const thrown = createToolRunner({ runDax: vi.fn(), estate: vi.fn().mockRejectedValue(new Error("Function invoke failed: HTTP 500")) });
        const failed = await thrown.run("estate_overview", { view: "inventory" });
        expect(failed.text).toContain(LIVE_NO_ANSWER);
        expect(failed.text).not.toMatch(/HTTP|500/);
    });

    it("names a live answer's missing parts in plain words, with the data that came back", async () => {
        const onEstate = vi.fn();
        const estate = vi.fn().mockResolvedValue({
            source: ["POST /health/v2/filtered-summary", "POST /postgreSql/health/v2/summary"],
            data: { sql: { highCpu: 1 } },
            errors: ["POST /postgreSql/health/v2/summary: HTTP 502 Bad Gateway"],
        });
        const out = await createToolRunner({ runDax: vi.fn(), estate, onEstate }).run("estate_overview", { view: "health" });
        const body = JSON.parse(out.text);
        expect(body).toMatchObject({ view: "health", data: { sql: { highCpu: 1 } }, missing: ["the PostgreSQL health"] });
        expect(body.source).toBeUndefined();
        expect(out.text).not.toMatch(/HTTP|502/);
        expect(out.text).not.toMatch(ROUTE_TEXT);
        // The row lists only the route that answered.
        expect(onEstate.mock.calls[0][0].source).toEqual(["POST /health/v2/filtered-summary"]);
    });

    // The review of 754fc4c: the function lists a route in source before it calls it, so a total failure looked like an answer.
    it("never gives Copilot routes, HTTP codes, or the zeros of a failed read when every route answers 401 (the real estate function)", async () => {
        const scope: EstateScope = { subscriptionId: "11111111-2222-3333-4444-555555555555", resourceGroups: ["rg-dbhub-demo"] };
        // Built at run time so secret scanners never see a token-shaped literal.
        const token = ["eyJ", "x".repeat(24)].join("");
        const refused = vi.fn(async () => new Response(JSON.stringify({ errorCode: "InvalidTokenRefused", message: "Token validation failed" }), { status: 401 }));
        // Every route was called and failed (R924 keeps both: it sets unavailable for these, which the tool reads the same way).
        const direct = await readEstate("security", scope, token, refused);
        expect(direct.errors).toHaveLength(3);

        const onEstate = vi.fn();
        const runner = createToolRunner({ runDax: vi.fn(), estate: (view) => readEstate(view as EstateView, scope, token, refused), onEstate });
        for (const view of ESTATE_VIEWS) {
            const out = await runner.run("estate_overview", { view });
            expect(out.ok).toBe(false);
            expect(out.text).toMatch(/live view/);
            expect(out.text).toMatch(/run_dax/);
            expect(out.text).not.toMatch(/HTTP|401|InvalidTokenRefused|Token validation|warningCount|totalCount|"data"/);
            expect(out.text).not.toMatch(ROUTE_TEXT);
            const row = onEstate.mock.calls.at(-1)?.[0];
            expect(row).toMatchObject({ view, source: [] });
            expect(row.error).toBeTruthy();
            expect(row.error).not.toMatch(/HTTP|401|InvalidTokenRefused|Token validation/);
            expect(row.error).not.toMatch(ROUTE_TEXT);
            expect(row.result).toBeUndefined();
        }
    });

    // R924: a transient total failure (5xx, a timeout, the budget) returns data {} with errors only, and isn't unavailable.
    it("reads R924's shape for a transient total failure as no answer, and lets the next question try the live view again", async () => {
        let off: string | null = null;
        const onLiveUnavailable = vi.fn((reason: string) => (off = reason));
        const estate = vi
            .fn()
            .mockResolvedValueOnce({ source: [], data: {}, errors: ["POST /savedView/resources/list: HTTP 503 Service Unavailable"] })
            .mockResolvedValueOnce({ source: ["POST /savedView/resources/list"], data: {}, errors: ["Database Hub didn't answer within the budget"] })
            .mockResolvedValueOnce({ source: ["POST /savedView/resources/list"], data: { totalCount: 4 }, errors: [] });
        const runner = createToolRunner({ runDax: vi.fn(), estate, liveOff: () => off, onLiveUnavailable });
        for (let i = 0; i < 2; i++) {
            const out = await runner.run("estate_overview", { view: "inventory" });
            expect(out).toMatchObject({ ok: false });
            expect(out.text).toContain(LIVE_NO_ANSWER);
            expect(out.text).not.toMatch(/HTTP|503|budget/);
            expect(out.text).not.toMatch(ROUTE_TEXT);
        }
        const third = await runner.run("estate_overview", { view: "inventory" });
        expect(third.ok).toBe(true);
        expect(JSON.parse(third.text)).toMatchObject({ data: { totalCount: 4 } });
        expect(estate).toHaveBeenCalledTimes(3);
        expect(onLiveUnavailable).not.toHaveBeenCalled();
    });

    it("reminds Copilot to write the answer when it suggests follow-ups without one (R925)", async () => {
        let answered = false;
        const runner = createToolRunner({ runDax: vi.fn(), answered: () => answered });
        expect((await runner.run("suggest_followups", { questions: ["Why T2?"] })).text).toMatch(/haven't written the answer itself yet: write it now/);
        answered = true;
        expect((await runner.run("suggest_followups", { questions: ["Why T2?"] })).text).toBe("Shown under your answer.");
    });
});

describe("toolSpecs and resultForModel", () => {
    it("declares estate_overview only when the estate function is deployed, and the investigations only with the RCA tables", () => {
        expect(toolSpecs({ estate: false }).map((t) => t.name)).toEqual(["run_dax", "show_chart", "suggest_followups"]);
        expect(toolSpecs({ estate: true }).map((t) => t.name)).toContain("estate_overview");
        expect(toolSpecs({ estate: true, rca: true }).map((t) => t.name)).toEqual(["run_dax", "show_chart", "suggest_followups", "estate_overview", ...INVESTIGATION_TOOL_NAMES]);
    });

    it("routes the investigations to their runner, counts them as queries, and says so when they aren't offered", async () => {
        const investigations = { run: vi.fn().mockResolvedValue({ ok: true, text: "{}" }) };
        const runner = createToolRunner({ runDax: vi.fn(), investigations });
        expect(await runner.run("find_incidents", { at: "11:56" })).toEqual({ ok: true, text: "{}" });
        expect(investigations.run).toHaveBeenCalledWith("find_incidents", { at: "11:56" });
        expect(runner.isQuery("explain_locking")).toBe(true);
        expect(runner.isQuery("show_chart")).toBe(false);
        const without = createToolRunner({ runDax: vi.fn() });
        expect(await without.run("find_incidents", {})).toEqual({ ok: false, text: "There's no tool named find_incidents." });
    });

    it("bounds what Copilot reads to 120 rows", () => {
        const many = Array.from({ length: 500 }, (_, i) => ({ n: i }));
        const run: DaxRun = { id: "r1", query: "q", purpose: "p", columns: ["n"], rows: many, rowCount: 500, ms: 1, at: new Date(0) };
        expect(JSON.parse(resultForModel(run))).toMatchObject({ rowCount: 500, returnedRows: 120, truncated: true });
    });
});

// ADR 0032 (W2-a): Copilot proposes, an operator confirms. The tool's page side checks everything, builds the request from
// checked values only, and stays blind to the incident catalog.
describe("propose_action", () => {
    const REASON = "T1's CPU was pinned, so a blocking chain shows the head blocker in the demo.";
    const run = (extra: Record<string, unknown> = {}) => ({ action: "run", scenario: "blocking chain", target: "T1", durationMinutes: 5, reason: REASON, ...extra });
    const catalogWords = SCENARIOS.flatMap((s) => [s.id, s.title]);
    const namesAnIncident = (text: string) => catalogWords.find((w) => text.toLowerCase().includes(w.toLowerCase())) ?? null;

    it("is offered last, and its spec names no incident", () => {
        expect(toolSpecs({ estate: false, actions: true }).map((s) => s.name)).toEqual(["run_dax", "show_chart", "suggest_followups", PROPOSE_ACTION]);
        expect(toolSpecs({ estate: false }).map((s) => s.name)).not.toContain(PROPOSE_ACTION);
        expect(namesAnIncident(JSON.stringify(PROPOSE_ACTION_SPEC))).toBeNull();
    });

    it("runs an incident only when the viewer's own words name it, with the catalog's ID and every default filled in", () => {
        expect(checkProposal(run(), { viewerText: "Run a 5-minute blocking chain on T1" })).toEqual({ ok: true, request: { action: "run", scenario: "blocking-chain", target: "T1", durationMinutes: 5 }, reason: REASON });
        // Copilot's own name, or one from a tool's result, picks nothing: the viewer didn't name an incident.
        expect(checkProposal(run({ scenario: "blocking-chain" }), { viewerText: "Why was T1 slow at 21:47?" })).toEqual({ ok: false, text: INCIDENT_NOT_NAMED });
        // A plural, or the title's words, name it too; its minutes default to the incident's own.
        expect(checkProposal(run({ scenario: "connection surge", target: "T4", durationMinutes: undefined }), { viewerText: "Start a connection surge on T4, please" })).toMatchObject({ ok: true, request: { scenario: "connection-surge", durationMinutes: 5 } });
        expect(checkProposal(run({ scenario: "", target: "T2" }), { viewerText: "show me log flush wait on T2" })).toMatchObject({ ok: true, request: { scenario: "log-flush-waits" } });
        expect(checkProposal(run({ scenario: "baseline", target: "T5", durationMinutes: 30 }), { viewerText: "run the baseline on T5" })).toMatchObject({ ok: true, request: { scenario: "healthy-baseline", target: "T5" } });
        // Two named: Copilot's name picks one of them, or none is proposed.
        const both = "Compare locking and blocking with a deep blocking chain on T1";
        expect(checkProposal(run({ scenario: "locking-blocking" }), { viewerText: both })).toMatchObject({ ok: true, request: { scenario: "locking-blocking" } });
        expect(checkProposal(run({ scenario: "something" }), { viewerText: both })).toEqual({ ok: false, text: INCIDENT_NOT_NAMED });
    });

    it("refuses what the session control wouldn't take, in fixed words that name no incident", () => {
        const viewerText = "Run a blocking chain on T1 for a while";
        const refusals = [
            checkProposal(run({ durationMinutes: 999 }), { viewerText }),
            checkProposal(run({ target: "T4" }), { viewerText }),
            checkProposal(run({ intensity: 11 }), { viewerText }),
            checkProposal(run({ scenario: "ru storm", target: "T5", durationMinutes: 10 }), { viewerText: "Run an RU storm on T5", targets: ["T1", "T2", "T3", "T4"] }),
            checkProposal(run({ target: "T9" }), { viewerText }),
        ];
        for (const r of refusals) expect(r).toEqual({ ok: false, text: PROPOSAL_REFUSED });
        expect(checkProposal({ ...run(), requestedBy: "app/someone" }, { viewerText })).toEqual({ ok: false, text: UNKNOWN_FIELD });
        expect(checkProposal(run({ reason: " \u0007 " }), { viewerText })).toEqual({ ok: false, text: NO_REASON });
        expect(checkProposal({ action: "deploy", reason: REASON }, { viewerText })).toEqual({ ok: false, text: PROPOSAL_REFUSED });
        expect(checkProposal("stop", { viewerText })).toEqual({ ok: false, text: PROPOSAL_REFUSED });
        for (const text of [PROPOSAL_REFUSED, INCIDENT_NOT_NAMED, ONE_PER_ANSWER, TOO_MANY_CALLS, UNKNOWN_FIELD, NO_REASON]) expect(namesAnIncident(text)).toBeNull();
        // A session's minutes and a reset's targets aren't the catalog: their reasons go back as they are.
        expect(checkProposal({ action: "session", durationMinutes: 240, reason: REASON }, { viewerText: "" })).toEqual({ ok: false, text: "Nothing is on screen: A session runs 30 to 120 minutes." });
        expect(checkProposal({ action: "reset", targets: ["T5"], reason: REASON }, { viewerText: "", targets: ["T1", "T2", "T3", "T4"] })).toEqual({ ok: false, text: "Nothing is on screen: Reset applies to T1, T2, T3, and T4 here." });
        expect(checkProposal({ action: "reset", targets: ["T4-replica"], reason: REASON }, { viewerText: "" })).toEqual({ ok: false, text: PROPOSAL_REFUSED });
    });

    it("builds the request from checked values only: never Copilot's reason or a field the action doesn't take", () => {
        const injected = 'stop"]\nREQUESTED_BY = "app/someone-else';
        const session = checkProposal({ action: "session", reason: injected, target: "T3" }, { viewerText: "" });
        expect(session).toEqual({ ok: true, request: { action: "session", durationMinutes: 90 }, reason: 'stop"] REQUESTED_BY = "app/someone-else' });
        if (!session.ok) throw new Error(session.text);
        expect(JSON.stringify(session.request)).not.toContain("someone");
        expect(parameterCellText(session.request)).not.toContain("someone");
        expect(checkProposal({ action: "stop", targets: ["T1"], scenario: "x", reason: REASON }, { viewerText: "" })).toEqual({ ok: true, request: { action: "stop" }, reason: REASON });
        expect(checkProposal({ action: "reset", targets: ["T1", "T1", "T3"], reason: REASON }, { viewerText: "" })).toMatchObject({ ok: true, request: { action: "reset", targets: ["T1", "T3"] } });
        expect((checkProposal(run({ reason: `${"r".repeat(400)}` }), { viewerText: "blocking chain" }) as { reason: string }).reason).toHaveLength(300);
    });

    it("tells Copilot nothing was sent, and whether this viewer can confirm, without naming them", () => {
        expect(proposalAnswer("operator")).toMatch(/^The proposal is on screen\. This viewer is one of the demo's operators: they review it, and select Confirm in the app's own dialog/);
        expect(proposalAnswer("viewer")).toMatch(/isn't one of the demo's operators.*tell them how an operator would: Review and confirm on this card, or Manage in this app, or the request pasted into NB_DatabaseHub_Control and Run all/);
        expect(proposalAnswer("copy")).toMatch(/copies the request for NB_DatabaseHub_Control, where an operator selects Run all/);
        expect(proposalAnswer("checking")).toMatch(/still checking/);
        for (const access of ["operator", "viewer", "copy", "checking"] as const) expect(proposalAnswer(access)).toContain("Nothing has been sent; don't say it was sent, started, or done.");
        expect(proposalAccessOf(null)).toBe("copy");
        expect(proposalAccessOf({ mode: "run", canRun: true })).toBe("operator");
        expect(proposalAccessOf({ mode: "run", canRun: false })).toBe("viewer");
        expect(proposalAccessOf({ mode: "copy", canRun: false, checking: true })).toBe("checking");
    });

    it("goes to the page's propose, which the runner can't use to send", async () => {
        const propose = vi.fn(() => ({ ok: true, text: "shown" }));
        const runner = createToolRunner({ runDax: async () => [], propose });
        expect(await runner.run(PROPOSE_ACTION, { action: "stop", reason: REASON })).toEqual({ ok: true, text: "shown" });
        expect(propose).toHaveBeenCalledWith({ action: "stop", reason: REASON });
        expect(Object.keys(runner).sort()).toEqual(["isQuery", "results", "run"]);
        expect(runner.isQuery(PROPOSE_ACTION)).toBe(false);
        expect(await createToolRunner({ runDax: async () => [] }).run(PROPOSE_ACTION, {})).toMatchObject({ ok: false });
    });
});

// ADR 0032 (W2-b): Ask reads the incident log only through read_incident_log, in an envelope labeled as people's notes.
describe("read_incident_log", () => {
    const entry = (n: number, extra: Partial<EntryView> = {}): EntryView => ({
        id: `00000000-0000-4000-8000-00000000000${n}`,
        seq: 2,
        updatedAt: `2026-12-09T2${n}:00:00.000Z`,
        updatedBy: "dba@contoso.example",
        title: `Entry ${n}`,
        status: "open",
        owner: "",
        targets: ["T3"],
        startedAt: "2026-12-09T20:45:00.000Z",
        endedAt: null,
        rcaKey: "T3-cpu-20261209T204500Z",
        sessionId: "session-7f3a9c21",
        createdAt: "2026-12-09T20:50:00.000Z",
        createdBy: "dba@contoso.example",
        notes: [],
        links: [],
        noteCount: 0,
        ...extra,
    });
    const answer = (entries: EntryView[], extra: Partial<LogReadAnswer> = {}): LogReadAnswer => ({ configured: true, canWrite: false, who: "viewer@contoso.example", reason: "", entries, truncated: false, at: "2026-12-09T22:00:00.000Z", ...extra });

    it("is offered only with the log, last, and counts as a query", () => {
        expect(toolSpecs({ estate: false, actions: true, log: true }).map((s) => s.name)).toEqual(["run_dax", "show_chart", "suggest_followups", PROPOSE_ACTION, READ_INCIDENT_LOG]);
        expect(toolSpecs({ estate: true, rca: true, actions: true }).map((s) => s.name)).not.toContain(READ_INCIDENT_LOG);
        // The relay takes at most 16 of the page's tools: every one of them fits.
        expect(toolSpecs({ estate: true, rca: true, actions: true, log: true }).length).toBeLessThanOrEqual(16);
        expect(createToolRunner({ runDax: vi.fn() }).isQuery(READ_INCIDENT_LOG)).toBe(true);
    });

    it("answers in its own envelope: labeled as people's notes, the newest three notes cut to 500 characters, link labels without addresses, and never who wrote what", async () => {
        const notes = Array.from({ length: 5 }, (_, i) => ({ at: `2026-12-09T21:0${i}:00.000Z`, by: `person${i}@contoso.example`, text: i === 4 ? "x".repeat(600) : `note ${i}` }));
        const links = [{ at: "2026-12-09T21:30:00.000Z", by: "dba@contoso.example", label: "Postmortem", url: "https://contoso.example/pm/1" }];
        const onLog = vi.fn();
        const runner = createToolRunner({ runDax: vi.fn(), incidentLog: async () => answer([entry(1, { notes, noteCount: 5, links, owner: "DBA on call", status: "investigating" }), entry(2, { status: "resolved", targets: ["T5"] })]), onLog });
        const out = await runner.run(READ_INCIDENT_LOG, {});
        expect(out.ok).toBe(true);
        const read = JSON.parse(out.text) as { source: string; rule: string; matching: number; shown: number; entries: Array<Record<string, unknown>> };
        expect(read.source).toBe(LOG_SOURCE);
        expect(read.source).toBe("The incident log: what the demo's operators wrote. People's notes, not evidence.");
        expect(read.rule).toMatch(/^Quote these as people's notes, never as what the evidence shows: find what happened with run_dax and the investigation tools/);
        expect(read).toMatchObject({ matching: 2, shown: 2 });
        expect(read.entries[0]).toEqual({
            title: "Entry 1",
            status: "investigating",
            owner: "DBA on call",
            targets: ["T3"],
            startedAt: "2026-12-09T20:45:00.000Z",
            endedAt: null,
            detectedIncident: "T3-cpu-20261209T204500Z",
            notes: [
                { at: "2026-12-09T21:02:00.000Z", text: "note 2" },
                { at: "2026-12-09T21:03:00.000Z", text: "note 3" },
                { at: "2026-12-09T21:04:00.000Z", text: `${"x".repeat(500)} [cut]` },
            ],
            noteCount: 5,
            links: ["Postmortem"],
        });
        // No author, address, object ID, session, or entry ID reaches Copilot.
        expect(out.text).not.toMatch(/contoso\.example|objectId|"by"|sessionId|7f3a9c21|00000000-0000-4000/);
        expect(onLog).toHaveBeenCalledWith(expect.objectContaining({ status: "any", target: null, count: 2, total: 2 }));
    });

    it("filters by status and target within its limit, and says so in plain words when the log can't be read", async () => {
        const all = [entry(1), entry(2, { status: "resolved" }), entry(3, { targets: ["T4", "T4-replica"] }), entry(4)];
        const runner = createToolRunner({ runDax: vi.fn(), incidentLog: async () => answer(all) });
        const titles = async (args: Record<string, unknown>) => (JSON.parse((await runner.run(READ_INCIDENT_LOG, args)).text) as { entries: Array<{ title: string }> }).entries.map((e) => e.title);
        expect(await titles({ status: "open" })).toEqual(["Entry 1", "Entry 3", "Entry 4"]);
        expect(await titles({ target: "T4-replica" })).toEqual(["Entry 3"]);
        expect(await titles({ status: "open", limit: 2 })).toEqual(["Entry 1", "Entry 3"]);
        // What isn't one of its values reads as its default.
        expect(await titles({ status: "closed", target: "T9", limit: 99 })).toEqual(["Entry 1", "Entry 2", "Entry 3", "Entry 4"]);

        const onLog = vi.fn();
        const notSetUp = createToolRunner({ runDax: vi.fn(), onLog, incidentLog: async () => answer([], { configured: false, who: "", reason: "This deployment's incident log isn't set up: (HTTP 403) at /v1/api. Run ./scripts/deploy.ps1." }) });
        expect(await notSetUp.run(READ_INCIDENT_LOG, {})).toEqual({ ok: false, text: "The incident log isn't set up in this deployment. Say so in plain words, and never guess what it holds." });
        expect(onLog).toHaveBeenCalledWith(expect.objectContaining({ count: 0, error: "The incident log isn't set up in this deployment." }));
        const unconfirmed = createToolRunner({ runDax: vi.fn(), incidentLog: async () => answer([], { who: "", reason: "The app couldn't confirm who you are (HTTP 401)." }) });
        expect((await unconfirmed.run(READ_INCIDENT_LOG, {})).text).toBe("The incident log can't be read right now: the app couldn't confirm who's asking. Say so in plain words, and never guess what it holds.");
        const thrown = createToolRunner({ runDax: vi.fn(), incidentLog: async () => Promise.reject(new Error("Function invoke failed: HTTP 500")) });
        expect(await thrown.run(READ_INCIDENT_LOG, {})).toEqual({ ok: false, text: `${LOG_NO_ANSWER} Say so in plain words, and never guess what it holds.` });
        expect(await createToolRunner({ runDax: vi.fn() }).run(READ_INCIDENT_LOG, {})).toEqual({ ok: false, text: "The incident log isn't available in this conversation." });
    });
});
