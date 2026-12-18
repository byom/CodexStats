using System.Security.Cryptography;
using System.Text;
using ZstdSharp;

namespace CodexStats.Core;

internal sealed record ReadResult(LogFile File, Fragment? Part, bool Cached = false, bool Resumed = false,
    bool Complete = false, string Signature = "");

/// <summary>Local, read-only Codex input. The supplied cache directory belongs to the statistics application.</summary>
public sealed class LogIndex
{
    private readonly string root;
    private readonly string cacheFile;
    private readonly SemaphoreSlim gate = new(1, 1);
    private sealed record LabelSource(LogFile[] Files, HashSet<string> Turns);
    private volatile Dictionary<string, LabelSource> sources = [];

    public LogIndex(string root, string cacheDirectory)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(root);
        ArgumentException.ThrowIfNullOrWhiteSpace(cacheDirectory);
        this.root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        var namespaceKey = OperatingSystem.IsWindows() ? this.root.ToUpperInvariant() : this.root;
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(namespaceKey));
        var folder = Path.GetFullPath(cacheDirectory);
        var relative = Path.GetRelativePath(this.root, folder);
        if (relative.Split(Path.DirectorySeparatorChar)[0].ToLowerInvariant() is "." or "sessions" or "archived_sessions")
            throw new ArgumentException("统计索引必须存放在 Codex 日志及会话元数据目录之外。", nameof(cacheDirectory));
        cacheFile = Path.Combine(folder, $"index-v1-{Convert.ToHexString(hash.AsSpan(0, 12))}.sqlite");
    }

    public async Task<ScanResult> ScanAsync(bool force = false, IProgress<ScanProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            return await Task.Run(() => Scan(force, progress, cancellationToken), cancellationToken).ConfigureAwait(false);
        }
        finally { gate.Release(); }
    }

    public Task<Dictionary<string, string>> ReadLabelsAsync(string sessionId, CancellationToken cancellationToken = default) =>
        Task.Run(() =>
        {
            var labels = new Dictionary<string, string>();
            if (string.IsNullOrEmpty(sessionId) || !sources.TryGetValue(sessionId, out var source)) return labels;
            foreach (var file in source.Files)
            {
                cancellationToken.ThrowIfCancellationRequested();
                try
                {
                    if (File.GetAttributes(file.Path).HasFlag(FileAttributes.ReparsePoint)) continue;
                    using var input = LogReader.Open(file.Path);
                    var part = new Fragment();
                    var found = new Dictionary<string, string>();
                    var parser = new Parser(part, found, sessionId);
                    LogReader.Read(input, 0, file.Length, file.Compressed, parser.ParseLine, cancellationToken);
                    if ((part.Id == "" ? file.NameId : part.Id) != sessionId) continue;
                    foreach (var (id, value) in found)
                        if (source.Turns.Contains(id)) labels.TryAdd(id, value);
                }
                catch (Exception e) when (SkipFile(e)) { }
            }
            return labels;
        }, cancellationToken);

    private static bool SkipFile(Exception e) => e is IOException or UnauthorizedAccessException or InvalidDataException or ZstdException;

    private static ReadResult Read(LogFile f, CachedFile? old, CancellationToken token)
    {
        if (old != null && f.Created == old.Created && f.Length == old.Size && f.Modified == old.Modified)
            return new(f, old.Part, Cached: true);
        try
        {
            using var stream = LogReader.Open(f.Path);
            var resume = old is { Complete: true, Size: > 0, Signature.Length: > 0 } && !f.Compressed &&
                f.Created == old.Created && f.Length > old.Size && LogReader.Signature(stream, old.Size) == old.Signature;
            var part = resume ? old!.Part : new Fragment();
            var parser = new Parser(part, expectedId:f.NameId);
            var complete = LogReader.Read(stream, resume ? old!.Size : 0, f.Length, f.Compressed, parser.ParseLine, token);
            if (part.Id == "") part.Id = f.NameId;
            if (part.Id == "") return new(f, null);
            var signature = !f.Compressed && complete ? LogReader.Signature(stream, f.Length) : "";
            return new(f, part, Resumed: resume, Complete: complete, Signature: signature);
        }
        catch (Exception e) when (SkipFile(e)) { return new(f, null); }
    }

    private ScanResult Scan(bool force, IProgress<ScanProgress>? progress, CancellationToken token)
    {
        var files = LogFile.Discover(root, token);
        var names = SessionDirectory.Load(root, token);
        using var store = force ? null : new IndexStorage(cacheFile);
        var cached = store?.Load(token) ?? [];
        var results = new ReadResult[files.Count];
        var parallel = new ParallelOptions
        {
            CancellationToken = token,
            MaxDegreeOfParallelism = Math.Clamp(Environment.ProcessorCount - 1, 1, 3)
        };
        int done = 0;
        progress?.Report(new(0, files.Count));
        var sync = new object();
        Parallel.For(0, files.Count, parallel, i =>
        {
            var f = files[i];
            results[i] = Read(f, cached.GetValueOrDefault(f.Key), token);
            lock (sync)
            {
                ++done;
                if (done % 3 == 0 || done == files.Count) progress?.Report(new(done, files.Count));
            }
        });
        token.ThrowIfCancellationRequested();
        if (force)
        {
            if (files.Count == 0 || results.Any(r => r.Part != null))
                IndexStorage.Rebuild(cacheFile, files, results, token);
        }
        else store!.Save(files, results, token);

        var report = new ScanReport
        {
            Files = files.Count,
            Compressed = files.Count(f => f.Compressed),
            Bytes = files.Sum(f => f.Length),
            Failures = results.Count(r => r.Part is null),
            Cached = results.Count(r => r.Cached),
            Resumed = results.Count(r => r.Resumed)
        };
        var sessions = new List<Session>();
        var fileMap = new Dictionary<string, LogFile[]>();
        var firstDates = new Dictionary<string, DateTimeOffset>();
        foreach (var group in results.Where(r => r.Part != null).GroupBy(r => r.Part!.Id))
        {
            token.ThrowIfCancellationRequested();
            var recent = group.First();
            var id = group.Key;
            var meta = names.GetValueOrDefault(id);
            var kind = meta?.Kind ?? recent.Part!.Kind;
            var name = string.IsNullOrEmpty(meta?.Title) ? $"{Kinds.Display(kind)} · {id[Math.Max(0, id.Length - 6)..]}" : meta.Title;
            var cwd = string.IsNullOrEmpty(meta?.Directory) ? recent.Part!.Directory : meta.Directory;
            var archived = meta?.Archived ?? recent.File.Archived;
            var turns = Merge(group.Select(r => r.Part!), report);
            sessions.Add(new(id, name, NormalizeDirectory(cwd), kind, archived, turns));
            fileMap[id] = group.Select(r => r.File).ToArray();
            firstDates[id] = group.Min(r => r.Part!.FirstDate ?? DateTimeOffset.MaxValue);
        }
        RemoveInherited(sessions, firstDates, report);
        sources = sessions.ToDictionary(s => s.Id, s => new LabelSource(fileMap[s.Id], s.Turns.Select(t => t.Id).ToHashSet()));
        return new(sessions.OrderByDescending(s => s.Turns.LastOrDefault()?.Start).ThenBy(s => s.Id, StringComparer.Ordinal).ToList(), report);
    }

    private static bool HasRequestUsage(Turn t) => !t.IsFallback && t.Buckets.Count > 0;

    private static List<Turn> Merge(IEnumerable<Fragment> fragments, ScanReport report)
    {
        var turns = new Dictionary<string, Turn>();
        foreach (var part in fragments)
        {
            report.Skipped += part.Skipped;
            report.OrphanEnds += part.OrphanEnds;
            report.DetailedRecords += part.RecordCount;
            var firstRequest = part.Turns.FindIndex(HasRequestUsage);
            for (var i = 0; i < part.Turns.Count; i++)
            {
                var turn = part.Turns[i];
                // A cancelled fork can echo a parent's last token snapshot. Preserve
                // legacy completed turns dating from before request records existed.
                if (part.RecordCount > 0 && turn.IsFallback && !(i < firstRequest && turn.Status == "completed"))
                {
                    turn.Buckets.Clear();
                    turn.IsFallback = false;
                }
                if (!turns.TryGetValue(turn.Id, out var prior)) { turns.Add(turn.Id, turn); continue; }
                report.Duplicates++;
                // A snapshot can be larger because it carries a parent's usage.
                var preferNew = HasRequestUsage(turn) != HasRequestUsage(prior)
                    ? HasRequestUsage(turn) : turn.Buckets.Sum(b => b.Total) > prior.Buckets.Sum(b => b.Total);
                var best = preferNew ? turn : prior;
                var other = preferNew ? prior : turn;
                best.HasUserMessage |= other.HasUserMessage;
                if (other.LastActivity is { } recent && recent > (best.LastActivity ?? best.Start))
                    best.LastActivity = recent;
                // A terminal event can legitimately have no usable duration.
                if (best.DurationMs == null && (other.DurationMs != null ||
                    (best.Status == "open" && other.Status != "open")))
                {
                    best.DurationMs = other.DurationMs;
                    best.End = other.End;
                    best.Status = other.Status;
                    best.FirstTokenMs = other.FirstTokenMs;
                    best.Estimated = other.Estimated;
                }
                turns[turn.Id] = best;
            }
        }
        return turns.Values.OrderBy(t => t.Start).ThenBy(t => t.Id, StringComparer.Ordinal).ToList();
    }

    private static void RemoveInherited(List<Session> sessions, Dictionary<string, DateTimeOffset> date, ScanReport report)
    {
        var all = sessions.SelectMany(s => s.Turns.Select(t => (Session: s, Turn: t))).GroupBy(x => x.Turn.Id);
        var removed = new HashSet<Turn>();
        foreach (var group in all.Where(g => g.Count() > 1))
        {
            // Parser's legacy-* keys are timestamp + local ordinal, never global identifiers.
            if (group.Key.Length == 0 || group.Key.StartsWith("legacy-", StringComparison.Ordinal)) continue;
            // Forks can replay complete parent turns including token_count snapshots.
            // Keep every independent request, then prefer the parent over inherited copies.
            var ranked = group.OrderByDescending(x => HasRequestUsage(x.Turn))
                .ThenByDescending(x => x.Session.Kind is "user" or "delegated")
                .ThenByDescending(x => x.Turn.IsFallback)
                .ThenBy(x => date[x.Session.Id]).ThenBy(x => x.Session.Id, StringComparer.Ordinal);
            foreach (var (session, turn) in ranked.Skip(1))
                if (session.Kind == "child" && !HasRequestUsage(turn)) removed.Add(turn);
        }
        if (removed.Count == 0) return;
        for (int i = 0; i < sessions.Count; ++i)
        {
            var s = sessions[i];
            if (s.Kind == "child") sessions[i] = s with { Turns = s.Turns.Where(t => !removed.Contains(t)).ToList() };
        }
        report.Inherited = removed.Count;
    }

    // Project metadata can refer to a different OS. Never look these paths up on this machine.
    public static bool IsWindowsPath(string path) =>
        path.StartsWith(@"\\", StringComparison.Ordinal) || path.StartsWith("//", StringComparison.Ordinal) ||
        path.StartsWith(@"\??\", StringComparison.Ordinal) ||
        (path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/');

    public static string NormalizeDirectory(string path)
    {
        if (!IsWindowsPath(path)) return path;
        var raw = path.Replace('/', '\\');
        if (raw.StartsWith(@"\\?\", StringComparison.Ordinal) || raw.StartsWith(@"\\.\", StringComparison.Ordinal)
            || raw.StartsWith(@"\??\", StringComparison.Ordinal))
        {
            raw = raw[4..];
            if (raw.StartsWith(@"UNC\", StringComparison.OrdinalIgnoreCase)) raw = @"\\" + raw[4..];
        }
        var unc = raw.StartsWith(@"\\", StringComparison.Ordinal);
        var parts = raw.Split('\\', StringSplitOptions.RemoveEmptyEntries);
        var count = 0;
        foreach (var part in parts)
        {
            if (part == ".") continue;
            if (part == "..")
            {
                // Keep the drive or the server/share pair when traversing parents.
                if (count > (unc ? 2 : 1)) count--;
                continue;
            }
            parts[count++] = part;
        }
        if (count == 0) return path;
        if (!unc && parts[0].EndsWith(':'))
        {
            parts[0] = parts[0].ToUpperInvariant();
            if (count == 1) return parts[0] + @"\";
        }
        return (unc ? @"\\" : "") + string.Join(@"\", parts, 0, count);
    }

    public static string DirectoryKey(string path)
    {
        var normalized = NormalizeDirectory(path);
        if (!IsWindowsPath(normalized) || normalized.StartsWith(@"\\wsl.localhost\", StringComparison.OrdinalIgnoreCase)
            || normalized.StartsWith(@"\\wsl$\", StringComparison.OrdinalIgnoreCase)) return normalized;
        return normalized.ToLowerInvariant();
    }
}
