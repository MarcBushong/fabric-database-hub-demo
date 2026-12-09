using ContosoCare.Workload.Rca.Observer;

namespace ContosoCare.Workload.Rca.Store;

/// <summary>
/// Writes one observation span: a JSON-lines file per target, appended and flushed line by line so the export (another
/// process) reads complete lines while the observer writes, at most <see cref="EvidenceStore.TargetCap"/> bytes per
/// target; span.json with the targets' intervals and watermarks; and the span's answer key.
/// </summary>
internal sealed class SpanWriter : ICaptureSpan
{
    private static readonly TimeSpan PersistEvery = TimeSpan.FromSeconds(5);

    /// <summary>How long a watermark's write of span.json may keep failing before the observer's tick says so.</summary>
    internal static readonly TimeSpan WatermarkDeferLimit = TimeSpan.FromMinutes(1);

    private readonly EvidenceStore store;
    private readonly SpanFile span;
    private readonly Lock gate = new();
    private readonly Dictionary<string, TargetFile> files = new(StringComparer.Ordinal);
    private DateTimeOffset lastPersist = DateTimeOffset.MinValue;
    private DateTimeOffset? watermarkDeferredSince;
    private bool closed;
    private bool closeWritten;

    public SpanWriter(EvidenceStore store, string directory, SpanFile span)
    {
        this.store = store;
        this.span = span;
        Directory = directory;
    }

    public string Directory { get; }

    public string Id => span.SpanId;

    public static string FileFor(string directory, string target) => Path.Combine(directory, target + ".jsonl");

    public void Write(CaptureRow row)
    {
        var line = StoredLines.Row(row);
        lock (gate)
        {
            Append(row.Target, line, note: false);
        }
    }

    public void Note(CaptureNote note)
    {
        var line = StoredLines.Note(note);
        lock (gate)
        {
            Append(note.Target, line, note: true);
        }
    }

    public void Watermark(string target, DateTimeOffset complete)
    {
        lock (gate)
        {
            var state = Target(target);
            if (state.WatermarkUtc is null || complete > state.WatermarkUtc)
            {
                state.WatermarkUtc = complete;
            }

            PersistWatermark();
        }
    }

    public void Began(string target, DateTimeOffset at)
    {
        lock (gate)
        {
            var known = span.Targets.ContainsKey(target);
            var state = Target(target);
            var interval = new SpanInterval { From = at };
            state.Intervals.Add(interval);
            try
            {
                Persist(force: true);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Taken back, so the lane's next try begins it once (the re-check of 60aacd7b): an interval left open here
                // would never end, since only a target's last one does.
                state.Intervals.Remove(interval);
                if (!known)
                {
                    span.Targets.Remove(target);
                }

                throw;
            }
        }
    }

    public void Ended(string target, DateTimeOffset at)
    {
        lock (gate)
        {
            var state = Target(target);
            if (state.Intervals.LastOrDefault() is { To: null } open)
            {
                open.To = at;
            }

            if (state.WatermarkUtc is null || at > state.WatermarkUtc)
            {
                state.WatermarkUtc = at;
            }

            Persist(force: true);
        }
    }

    public void Close(DateTimeOffset at)
    {
        lock (gate)
        {
            if (closeWritten)
            {
                return;
            }

            if (!closed)
            {
                foreach (var state in span.Targets.Values)
                {
                    if (state.Intervals.LastOrDefault() is { To: null } open)
                    {
                        open.To = at;
                    }
                }

                span.ClosedUtc = at;
                foreach (var file in files.Values)
                {
                    file.Stream.Dispose();
                }

                files.Clear();
                closed = true;
            }

            // A close whose write of span.json failed writes it when called again (the re-check of 9440acf2): the observer
            // lane tries a held span's close again each second.
            Persist(force: true);
            closeWritten = true;
        }

        store.Closed(this);
    }

    /// <summary>
    /// Answer-key rows (rca_answer_key): the workload's own runs and their events, kept apart from the capture. A run's rows
    /// go in one write, so an export, which reads whole lines, never takes a run's row without its events, or an event
    /// without its run (the review of 7bc10e89: a split read left a run-end with no run in a session's key).
    /// </summary>
    public void AppendAnswerKey(IReadOnlyList<CaptureRow> rows)
    {
        ArgumentNullException.ThrowIfNull(rows);
        var lines = new List<byte>();
        foreach (var row in rows)
        {
            if (!string.Equals(row.Table, "rca_answer_key", StringComparison.Ordinal))
            {
                throw new InvalidOperationException("Only answer-key rows go into the answer key.");
            }

            lines.AddRange(StoredLines.Row(row));
        }

        if (lines.Count == 0)
        {
            return;
        }

        var bytes = lines.ToArray();
        lock (gate)
        {
            using var stream = new FileStream(Path.Combine(Directory, EvidenceStore.AnswerKeyFile), FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
            stream.Write(bytes);
        }
    }

    /// <summary>One row of the answer key: see <see cref="AppendAnswerKey(IReadOnlyList{CaptureRow})"/>.</summary>
    public void AppendAnswerKey(CaptureRow row) => AppendAnswerKey([row]);

    /// <summary>Writes span.json now, or at most every 5 seconds for a watermark. Call under the lock.</summary>
    internal void Persist(bool force, bool retry = true)
    {
        var now = store.Time.GetUtcNow();
        if (!force && now - lastPersist < PersistEvery)
        {
            return;
        }

        EvidenceStore.WriteJson(Path.Combine(Directory, "span.json"), span, RcaStoreJsonContext.Default.SpanFile, retry);
        lastPersist = now;
    }

    /// <summary>
    /// A watermark's write of span.json, at most every 5 seconds: one try, with no wait, and a write that fails is tried
    /// again at the next tick, the watermark kept meanwhile. Windows refuses to replace a file that another handle has
    /// open, whatever its share mode: an export reading span.json, or a scanner. Live, 2026-12-08 (dbhubdu): the replace's
    /// 3 seconds of tries ran out while a CPU-bound incident loaded T2's guest and that session's export ran there, and the observer's
    /// tick failed with "Access to the path is denied", .NET's message for a refused replace. Only a write that keeps failing
    /// for <see cref="WatermarkDeferLimit"/> throws, at most once a minute, so the lane still says so. Call under the lock.
    /// </summary>
    private void PersistWatermark()
    {
        var now = store.Time.GetUtcNow();
        if (now - lastPersist < PersistEvery)
        {
            return;
        }

        try
        {
            Persist(force: true, retry: false);
            watermarkDeferredSince = null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            watermarkDeferredSince ??= now;
            if (now - watermarkDeferredSince.Value < WatermarkDeferLimit)
            {
                return;
            }

            watermarkDeferredSince = now;
            throw;
        }
    }

    private SpanTarget Target(string target)
    {
        if (!span.Targets.TryGetValue(target, out var state))
        {
            span.Targets[target] = state = new SpanTarget();
        }

        return state;
    }

    private void Append(string target, byte[] line, bool note)
    {
        if (closed)
        {
            return;
        }

        if (!files.TryGetValue(target, out var file))
        {
            var path = FileFor(Directory, target);
            var stream = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
            files[target] = file = new TargetFile(stream, stream.Length);
        }

        if (file.Bytes + line.Length > store.TargetCap)
        {
            if (file.Capped)
            {
                return;
            }

            // One note past the cap says why the rest is missing.
            file.Capped = true;
            line = StoredLines.Note(new CaptureNote(NoteKind.Gap, target, store.Time.GetUtcNow(), $"The observer's store reached its {store.TargetCap / (1024 * 1024)} MB for {target}; nothing after this was captured for it in this span."));
        }
        else if (file.Capped && !note)
        {
            return;
        }

        file.Stream.Write(line);
        file.Stream.Flush();
        file.Bytes += line.Length;
    }

    private sealed class TargetFile(FileStream stream, long bytes)
    {
        public FileStream Stream { get; } = stream;

        public long Bytes { get; set; } = bytes;

        public bool Capped { get; set; }
    }
}
