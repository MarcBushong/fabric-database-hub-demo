using System.Globalization;
using System.Text;
using System.Text.Json;
using ContosoCare.Workload.Diagnostics;
using ContosoCare.Workload.Rca.Observer;
using ContosoCare.Workload.Rca.Store;

namespace ContosoCare.Workload.Rca.Export;

/// <summary>One document an export made: what the runbook fetches part by part (transport.schema.json, documentRef).</summary>
internal sealed record ExportedDocument(string DocumentId, int Parts, string Sha256);

/// <summary>What <c>rca export</c> prints after <c>DBHUBDEMO-RCA-INDEX</c> (transport.schema.json, exportIndex).</summary>
internal sealed record ExportResult(IReadOnlyList<ExportedDocument> Documents, string Status, string Message)
{
    public string IndexLine()
    {
        using var buffer = new MemoryStream();
        using (var json = new Utf8JsonWriter(buffer))
        {
            json.WriteStartObject();
            json.WriteString("kind", RcaContract.ExportIndexKind);
            json.WriteNumber("version", RcaContract.Version);
            json.WriteStartArray("documents");
            foreach (var document in Documents)
            {
                json.WriteStartObject();
                json.WriteString("documentId", document.DocumentId);
                json.WriteNumber("parts", document.Parts);
                json.WriteString("sha256", document.Sha256);
                json.WriteEndObject();
            }

            json.WriteEndArray();
            json.WriteString("status", Status);
            json.WriteString("message", Message);
            json.WriteEndObject();
        }

        return RcaContract.IndexMarker + " " + Encoding.UTF8.GetString(buffer.ToArray());
    }
}

/// <summary>
/// <c>rca export</c> (rca/README.md, The runner's commands): reduces what the observer captured since the previous
/// export into evidence documents, one per observation span with something new, stores their gzip for <c>rca part</c>,
/// and returns the index. Each target's window starts where its previous one ended, so a host's documents never
/// overlap for a target. The first export that takes from a span binds it to the caller's session, and later exports
/// keep that session for it: the runbook exports what an earlier session's stop left behind with that session's ID.
/// A control session's export starts no target's window before the span's last export with no session (a start's on a
/// VM that ran before it), so what was captured before that isn't the session's, however far a target's watermark lags.
/// A control session's documents share its budget over its exports; a sessionless export (<c>--session none</c>) has
/// the budget to itself. A span that can't be exported is a Warning in the index, and the others still export.
/// With <c>--final</c> it waits a bounded time for the observer to end its spans, so the session's last capture is in.
/// With <c>--end-capture</c> (a session's stop, while the workload runs on), it first records the capture's end, which
/// the observer reads within a second and ends its capture by; a span then closes once the answer key has the fault runs
/// that ended by the end, so that wait sees the spans end with those runs in. A second stop of the same session keeps the
/// end its first recorded. When a span still doesn't end, the index's message says so first
/// (<see cref="StillCapturing"/>), and the runbook names that VM's tail.
/// Every path past the export's lock reaches one commit point (<see cref="Commit"/>): the spans' sidecar rows sealed
/// (<paramref name="sealSidecars"/>), then retention. Sealing prints nothing, so the export's output stays as it was.
/// </summary>
/// <param name="store">The local evidence store.</param>
/// <param name="log">The runner's log.</param>
/// <param name="producerVersion">The runner's version, which each document names.</param>
/// <param name="sealSidecars">Seals every span's new sidecar rows (rca/README.md, The sidecar), or null for none.</param>
internal sealed class Exporter(EvidenceStore store, RunnerLog log, string producerVersion, Action? sealSidecars = null)
{
    /// <summary>A host that observes several targets (T1's VM) aims at 64 KiB a session, one that observes one (T2's guest) at 32 KiB: 96 KiB in all.</summary>
    public const int MultiTargetBudget = 64 * 1024;

    public const int SingleTargetBudget = 32 * 1024;

    /// <summary>What the detection tables leave for the answer key, so their budget never depends on it.</summary>
    public const int AnswerKeyReserve = 6 * 1024;

    /// <summary>The least the detection tables get, even when the session's budget is used up: coverage and capture episodes.</summary>
    public const int MinimumBudget = 2 * 1024;

    public const int MaximumDocuments = 16;

    /// <summary>
    /// The index's note when a final export's wait ran out while the observer still captured: right after the summary, so
    /// it's never cut from the message. The session control's runbook reads it (DbHubControl.Common.ps1).
    /// </summary>
    public const string StillCapturing = "The observer was still capturing here, so what it captured after its last complete time stays for the next export.";

    private const string NothingCaptured = "Nothing to export: the RCA observer hasn't captured anything on this host.";

    /// <param name="endCapture">A session's stop: record the capture's end first (implies <paramref name="final"/>).</param>
    /// <param name="notBefore">
    /// A control session's export (rca export --not-before, 2026-12-09): no window of the session's own starts before it,
    /// the session's start less the runbook's slack, even when this VM's start had no export with no session to set the
    /// span's mark (the start's export failed there), so what was captured before the session isn't its, and its first
    /// document here isn't dropped as captured before it began. Each window starts at the later of the mark and this time.
    /// A span an earlier session holds isn't cut by it.
    /// </param>
    public ExportResult Export(string? sessionId, bool final, TimeSpan finalWait, bool endCapture = false, DateTimeOffset? notBefore = null)
    {
        final |= endCapture;
        if (!endCapture && !Directory.Exists(store.Root))
        {
            // Nothing on this host at all: no span to seal, and nothing to clean up.
            return new ExportResult([], "Not selected", NothingCaptured);
        }

        using var exclusive = store.Lock(TimeSpan.FromSeconds(60));
        var now = store.Time.GetUtcNow();
        var notes = new List<string>();
        var endFailed = endCapture && !EndCapture(now, sessionId);
        if (endFailed)
        {
            notes.Add("The capture's end couldn't be recorded, so the observer may go on capturing until the VM stops.");
        }

        var capturing = final && !store.WaitForSpans(finalWait);
        Commit(store.Time.GetUtcNow());
        if (store.Spans().Count == 0)
        {
            return new ExportResult([], endFailed ? "Warning" : "Not selected", Message(NothingCaptured, notes, []));
        }

        List<string> lead = capturing ? [StillCapturing] : [];

        now = store.Time.GetUtcNow();
        var ledger = store.ReadLedger();
        var documents = new List<ExportedDocument>();
        var failures = new List<string>();
        var warnings = new List<string>();
        var cuts = 0;
        var late = 0;
        var sessionless = 0;
        foreach (var span in store.Spans())
        {
            if (span.Export.Complete)
            {
                continue;
            }

            if (documents.Count >= MaximumDocuments)
            {
                notes.Add("More spans wait for the next export.");
                break;
            }

            try
            {
                if (ExportSpan(span, sessionId, final, now, ledger, sessionless, notBefore) is not { } exported)
                {
                    continue;
                }

                documents.Add(exported.Document);
                sessionless += exported.SessionlessBytes;
                warnings.AddRange(exported.Warnings);
                cuts += exported.Cuts;
                late += exported.LateRows;
            }
            catch (Exception ex) when (ex is not OutOfMemoryException)
            {
                // One span the export can't make a document of never keeps the others from exporting, or from the index.
                failures.Add($"Span {span.Id} couldn't be exported ({ex.Message}); the next export tries it again.");
                log.Warn("rca.export-span-failed", "Couldn't export an observation span; the others still export.", ("span", span.Id), ("error", Redactor.Redact(ex.GetType().Name + ": " + ex.Message)));
                log.Debug("rca.export-span-failed-detail", ex.ToString(), ("span", span.Id));
            }
        }

        if (documents.Count == 0)
        {
            return failures.Count > 0
                ? new ExportResult([], "Fail", Message("No evidence document was exported.", [.. lead, .. failures, .. notes], warnings))
                : new ExportResult([], "Not selected", Message("Nothing new to export: the RCA observer captured nothing since the previous export.", [.. lead, .. notes], warnings));
        }

        try
        {
            store.WriteLedger(ledger);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            failures.Add($"The export's ledger couldn't be saved ({ex.Message}), so the next export may count this session's budget from before this export.");
            log.Warn("rca.ledger-failed", "Couldn't save the RCA export's ledger.", ("error", Redactor.Redact(ex.Message)));
        }

        var summary = string.Create(CultureInfo.InvariantCulture, $"{documents.Count} evidence document{(documents.Count == 1 ? string.Empty : "s")}, {documents.Sum(d => d.Parts)} parts, for {(sessionId is null ? "no control session" : "session " + sessionId)}.");
        if (cuts > 0)
        {
            notes.Add(string.Create(CultureInfo.InvariantCulture, $"{cuts} export budget cut(s), recorded as gaps in RCA Coverage."));
        }

        if (late > 0)
        {
            notes.Add(string.Create(CultureInfo.InvariantCulture, $"{late} row(s) arrived after their window was exported."));
        }

        var status = failures.Count > 0 || warnings.Count > 0 || late > 0 || capturing || endFailed ? "Warning" : "Pass";
        return new ExportResult(documents, status, Message(summary, [.. lead, .. failures, .. notes], warnings));
    }

    private static DateTimeOffset? Later(DateTimeOffset? a, DateTimeOffset? b) => a is null ? b : b is null ? a : a > b ? a : b;

    /// <summary>Prints part <paramref name="index"/> of a stored document, or null when the document or part doesn't exist.</summary>
    public string? Part(string documentId, int index)
    {
        var gzip = store.ReadDocument(documentId);
        return gzip is null || index < 1 || index > PartCodec.PartCount(gzip.Length) ? null : PartCodec.Line(documentId, gzip, index);
    }

    /// <summary>Records the capture's end (a session's stop); false, with the reason in the log, when it couldn't be written.</summary>
    private bool EndCapture(DateTimeOffset at, string? sessionId)
    {
        try
        {
            var ended = store.EndCapture(at, sessionId);
            if (ended == at)
            {
                log.Info("rca.end-recorded", "Recorded the capture's end: the observer ends its capture within a second, and captures again once a profile is set after it.", ("endedUtc", ended), ("session", sessionId ?? "none"));
            }
            else
            {
                log.Info("rca.end-kept", "Kept the capture's end that this session's first stop recorded.", ("endedUtc", ended), ("session", sessionId ?? "none"));
            }

            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            log.Warn("rca.end-failed", "Couldn't record the capture's end; the export goes on, and waits for the observer as before.", ("error", Redactor.Redact(ex.Message)));
            return false;
        }
    }

    /// <summary>
    /// Exports one span's new capture as a document; null when it has nothing new. When it throws, nothing about the span
    /// is marked exported, so the next export takes the same window again.
    /// </summary>
    /// <param name="sessionless">What sessionless documents took of this export's budget so far.</param>
    /// <param name="notBefore">A control session's earliest window start (Export's), besides the span's mark.</param>
    private SpanExported? ExportSpan(SpanInfo span, string? sessionId, bool final, DateTimeOffset now, SessionLedger ledger, int sessionless, DateTimeOffset? notBefore = null)
    {
        var session = span.Export.Bound ? span.Export.SessionId : sessionId;
        // A control session's export starts every target's window at the span's last export with no session at the
        // earliest (the start's, on a VM that ran before it): what was captured before it isn't the session's. Without
        // that, a target whose watermark lags (T3's resource stats, read every 30 minutes) started the document before the
        // session began, and the runbook left the whole document out, the session's other targets with it (fc, 2026-11-23).
        // And at the session's start less the runbook's slack, when the runbook gives it (--not-before, 2026-12-09), for the
        // session's own documents: a start whose export with no session failed here left no mark, and the same document was
        // left out. A span an earlier session holds keeps its own windows: its rows before this session are that session's.
        var boundary = sessionId is null ? null : Later(span.Export.SessionlessUtc, string.Equals(session, sessionId, StringComparison.Ordinal) ? notBefore : null);
        var plan = Read(span, now, boundary);
        if (sessionId is null)
        {
            span.Export.SessionlessUtc = now;
        }

        if (plan.Captures.Count == 0 && plan.AnswerKey.Count == 0)
        {
            if (span.Finished)
            {
                span.Export.Complete = true;
                span.Export.LastExportUtc ??= now;
                EvidenceStore.WriteExport(span);
            }
            else if (sessionId is null)
            {
                EvidenceStore.WriteExport(span);
            }

            return null;
        }

        var captures = plan.Captures.Count > 0 ? plan.Captures : Empty(span, now, boundary);
        var key = session ?? "none";
        if (!ledger.Sessions.TryGetValue(key, out var use))
        {
            ledger.Sessions[key] = use = new SessionUse();
        }

        // A control session's documents share its budget over all of its exports. Outside one (--session none) there's no
        // session to add them up to, so each export has the budget to itself.
        var sessionBudget = span.Span.Targets.Keys.Count(t => t != "T5") > 1 ? MultiTargetBudget : SingleTargetBudget;
        var spent = session is null ? sessionless : use.Bytes;
        var detectionBudget = Math.Max(MinimumBudget, (int)Math.Min(RcaContract.MaximumDocumentBytes, sessionBudget - spent) - AnswerKeyReserve);
        var sequence = use.Sequence + 1;
        var windowStart = captures.Min(c => c.From);
        var windowEnd = captures.Max(c => c.To);
        var documentId = string.Create(CultureInfo.InvariantCulture, $"{EvidenceDocument.Second(windowStart).UtcDateTime:yyyyMMdd'T'HHmmss'Z'}-{store.Host}-{sequence:D4}");
        var header = new DocumentHeader(documentId, session, store.Host, producerVersion, now, sequence, final, windowStart, windowEnd, [.. captures.Select(c => c.Target).Distinct(StringComparer.Ordinal).Order(StringComparer.Ordinal)]);
        var reduced = Reducer.Reduce(captures, tables => PartCodec.Gzip(EvidenceDocument.Write(header, tables, [])).Length, detectionBudget);
        var answerKey = plan.AnswerKey.ToList();
        var gzip = PartCodec.Gzip(EvidenceDocument.Write(header, reduced.Tables, answerKey));
        while (gzip.Length > RcaContract.MaximumDocumentBytes && answerKey.Count > 0)
        {
            // The answer key never shapes the detection tables: when it's over its reserve, it's what gives way.
            var dropped = answerKey.Count - (answerKey.Count / 2);
            answerKey = answerKey.Count > 1 ? answerKey[..(answerKey.Count / 2)] : [];
            log.Warn("rca.answer-key-cut", "The answer key didn't fit its document; part of it was left out.", ("document", documentId), ("rows", dropped));
            gzip = PartCodec.Gzip(EvidenceDocument.Write(header, reduced.Tables, answerKey));
        }

        store.WriteDocument(documentId, gzip);
        var parts = PartCodec.PartCount(gzip.Length);
        var sha256 = PartCodec.Sha256(gzip);
        span.Export.Bound = true;
        span.Export.SessionId = session;
        foreach (var (target, through) in plan.Through)
        {
            if (!span.Export.Targets.TryGetValue(target, out var state))
            {
                span.Export.Targets[target] = state = new TargetExport();
            }

            state.ThroughUtc = through;
            state.ReadBytes = plan.ReadBytes.GetValueOrDefault(target);
        }

        span.Export.AnswerKeyBytes = plan.AnswerKeyEnd;
        span.Export.LastExportUtc = now;
        span.Export.Documents.Add(documentId);
        span.Export.Complete = span.Finished && plan.ConsumedAll;
        EvidenceStore.WriteExport(span);

        // The span is exported from here on: nothing below can fail.
        use.Sequence = sequence;
        use.Bytes += gzip.Length;
        use.Parts += parts;
        use.LastExportUtc = now;
        log.Info("rca.exported", "Exported an evidence document.", ("document", documentId), ("session", key), ("parts", parts), ("bytes", gzip.Length), ("cuts", reduced.Cuts.Count));
        return new SpanExported(new ExportedDocument(documentId, parts, sha256), session is null ? gzip.Length : 0, reduced.Warnings, reduced.Cuts.Count, plan.Captures.Sum(c => c.LateRows));
    }
    private static string Message(string summary, List<string> notes, List<string> warnings)
    {
        var text = new StringBuilder(summary);
        foreach (var note in notes)
        {
            text.Append(' ').Append(note);
        }

        foreach (var warning in warnings.Distinct(StringComparer.Ordinal))
        {
            text.Append(" RCA.CAPTURE Warning: ").Append(warning);
        }

        var message = Redactor.Redact(text.ToString());
        return message.Length <= 500 ? message : message[..497] + "...";
    }

    /// <summary>
    /// The export's one commit point, which every path past the lock reaches: the spans' new sidecar rows sealed first, then
    /// retention, which never deletes a span whose sidecar rows wait unsealed (EvidenceStore.Cleanup). Sealing prints
    /// nothing, so the export's output stays as it was; a sealing that fails is logged, and its rows wait for the next.
    /// </summary>
    private void Commit(DateTimeOffset now)
    {
        if (sealSidecars is not null)
        {
            try
            {
                sealSidecars();
            }
            catch (Exception ex) when (ex is not OutOfMemoryException)
            {
                log.Warn("rca.sidecar-seal-failed", "Couldn't seal the spans' sidecar rows at this export; they wait for the next sealing, and their spans stay.", ("error", Redactor.Redact(ex.GetType().Name + ": " + ex.Message)));
                log.Debug("rca.sidecar-seal-failed-detail", ex.ToString());
            }
        }

        store.Cleanup(now, log);
    }

    /// <summary>A zero-length window for each of the span's targets: a document for answer-key rows that came after the capture.</summary>
    private static List<TargetCapture> Empty(SpanInfo span, DateTimeOffset now, DateTimeOffset? boundary) =>
        [.. span.Span.Targets.Keys.Order(StringComparer.Ordinal).Select(t =>
        {
            var through = span.Export.Targets.TryGetValue(t, out var state) && state.ThroughUtc is { } exported ? exported : now;
            var at = boundary is { } cut && cut > through ? cut : through;
            return new TargetCapture(t, at, at, [], [], [], 0, t == "T5");
        })];

    /// <summary>
    /// What a span has for this export: each target's window and rows, the new answer-key rows, and how far each file was
    /// read. No window starts before <paramref name="boundary"/>: rows before it are left out, and not counted as late.
    /// Nor does the answer key take a run that began before it (<see cref="BeforeBoundary"/>).
    /// </summary>
    private static SpanPlan Read(SpanInfo span, DateTimeOffset now, DateTimeOffset? boundary)
    {
        var plan = new SpanPlan();
        var targets = span.Span.Targets.Keys
            .Concat(Directory.GetFiles(span.Directory, "*.jsonl").Select(Path.GetFileNameWithoutExtension).Where(n => n is not null && n != Path.GetFileNameWithoutExtension(EvidenceStore.AnswerKeyFile)).Select(n => n!))
            .Distinct(StringComparer.Ordinal)
            .Order(StringComparer.Ordinal);
        plan.ConsumedAll = true;
        foreach (var target in targets)
        {
            var state = span.Span.Targets.GetValueOrDefault(target) ?? new SpanTarget();
            var exported = span.Export.Targets.GetValueOrDefault(target);
            var lines = new List<(object Item, long Start, long End)>();
            long read = 0;
            foreach (var (line, start, end) in StoredLines.ReadLines(SpanWriter.FileFor(span.Directory, target)))
            {
                read = end;
                if (StoredLines.Parse(line, target) is { } item)
                {
                    lines.Add((item, start, end));
                }
            }

            static DateTimeOffset At(object item) => item is CaptureRow row ? row.At : ((CaptureNote)item).At;
            var through = exported?.ThroughUtc ?? state.Intervals.FirstOrDefault()?.From ?? span.Span.StartedUtc;
            var from = boundary is { } cut && cut > through ? cut : through;
            var lastAt = lines.Count == 0 ? (DateTimeOffset?)null : lines.Max(l => At(l.Item));
            DateTimeOffset to;
            if (span.Finished)
            {
                var end = state.Intervals.LastOrDefault()?.To ?? state.WatermarkUtc ?? span.Span.ClosedUtc ?? from;
                to = lastAt is { } last && last >= end ? last.AddMilliseconds(1) : end;
            }
            else
            {
                to = state.WatermarkUtc is { } watermark && watermark < now ? watermark : state.WatermarkUtc is null ? from : now;
            }

            var lateRows = lines.Count(l => exported is not null && l.Start >= exported.ReadBytes && At(l.Item) < through);
            var inWindow = lines.Where(l => At(l.Item) >= from && At(l.Item) < to).Select(l => l.Item).ToList();
            if (lines.Any(l => At(l.Item) >= to))
            {
                plan.ConsumedAll = false;
            }

            if (to <= from && inWindow.Count == 0)
            {
                continue;
            }

            var observed = state.Intervals.Select(i => (i.From, i.To ?? to)).ToList();
            plan.Captures.Add(new TargetCapture(target, from, to, [.. inWindow.OfType<CaptureRow>()], [.. inWindow.OfType<CaptureNote>()], observed, lateRows, target == "T5"));
            plan.Through[target] = to;
            plan.ReadBytes[target] = read;
        }

        var answerKeyPath = Path.Combine(span.Directory, EvidenceStore.AnswerKeyFile);
        plan.AnswerKeyEnd = span.Export.AnswerKeyBytes;
        foreach (var (line, _, end) in StoredLines.ReadLines(answerKeyPath, span.Export.AnswerKeyBytes))
        {
            plan.AnswerKeyEnd = end;
            if (StoredLines.Parse(line, "answer-key") is CaptureRow row)
            {
                plan.AnswerKey.Add(row);
            }
        }

        if (boundary is { } mark)
        {
            BeforeBoundary(plan.AnswerKey, mark);
        }

        return plan;
    }

    /// <summary>
    /// Leaves out of a control session's answer key the runs that began before its boundary, with their events: the recorder
    /// writes a run when it ends, timed at its start (AnswerKeyRecorder), so a run the session's start found running, such as
    /// deploy.ps1's activity profile until the session's activity replaced it, comes after the boundary, and the scoreboard
    /// would grade it as the session's. A row goes by its run's start when its run's row is in this read, otherwise by its own
    /// time.
    /// </summary>
    private static void BeforeBoundary(List<CaptureRow> answerKey, DateTimeOffset cut)
    {
        var started = new Dictionary<string, DateTimeOffset>(StringComparer.Ordinal);
        foreach (var row in answerKey)
        {
            if (row.Get("kind") is "run" && row.Get("scenario_run_id") is string run)
            {
                started.TryAdd(run, row.At);
            }
        }

        answerKey.RemoveAll(row => (row.Get("scenario_run_id") is string run && started.TryGetValue(run, out var at) ? at : row.At) < cut);
    }

    /// <summary>What one span's export made: its document, what it took of a sessionless budget, and what the index's message counts.</summary>
    private sealed record SpanExported(ExportedDocument Document, int SessionlessBytes, IReadOnlyList<string> Warnings, int Cuts, int LateRows);
    private sealed class SpanPlan
    {
        public List<TargetCapture> Captures { get; } = [];

        public List<CaptureRow> AnswerKey { get; } = [];

        public Dictionary<string, DateTimeOffset> Through { get; } = new(StringComparer.Ordinal);

        public Dictionary<string, long> ReadBytes { get; } = new(StringComparer.Ordinal);

        public long AnswerKeyEnd { get; set; }

        public bool ConsumedAll { get; set; }
    }
}
