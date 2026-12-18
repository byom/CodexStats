namespace CodexStats.Desktop;

// Metadata only. Capture this *before* a scan so writes racing the scan get a new probe.
internal sealed class SourceStamp
{
    readonly record struct Entry(string Path, long Length, long Modified, long Created);
    readonly List<Entry> entries = [];
    public bool SameAs(SourceStamp? other) => other != null && entries.SequenceEqual(other.entries);
    internal static readonly string[] Sources = ["sessions", "archived_sessions"];
    private static readonly EnumerationOptions Options = new()
    {
        RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint, IgnoreInaccessible = false
    };
    internal static bool IsLog(string name) => name.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)
        || name.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase);
    internal static bool IsIndex(string name) => name.Equals("session_index.jsonl", StringComparison.OrdinalIgnoreCase)
        || (name.StartsWith("state_", StringComparison.OrdinalIgnoreCase) &&
            (name.EndsWith(".sqlite", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".sqlite-wal", StringComparison.OrdinalIgnoreCase)));
    public static SourceStamp? Read(string root, CancellationToken token)
    {
        var stamp = new SourceStamp();
        void Add(FileInfo file)
        {
            if (!file.Attributes.HasFlag(FileAttributes.ReparsePoint))
                stamp.entries.Add(new(file.FullName, file.Length, file.LastWriteTimeUtc.Ticks, file.CreationTimeUtc.Ticks));
        }
        try
        {
            foreach (var source in Sources)
            {
                token.ThrowIfCancellationRequested();
                var dir = new DirectoryInfo(Path.Combine(root, source));
                if (!dir.Exists) continue;
                stamp.entries.Add(new(dir.FullName, 0, 0, 0));
                foreach (var file in dir.EnumerateFiles("*", Options))
                {
                    token.ThrowIfCancellationRequested();
                    if (IsLog(file.Name)) Add(file);
                }
            }
            foreach (var file in new DirectoryInfo(root).EnumerateFiles())
            {
                token.ThrowIfCancellationRequested();
                if (IsIndex(file.Name)) Add(file);
            }
            stamp.entries.Sort((a,b) => StringComparer.Ordinal.Compare(a.Path, b.Path));
            return stamp;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or System.Security.SecurityException)
        { return null; }
    }
}

// FileSystemWatcher only hints at activity. Lost events, renames, offline shares and unsupported
// providers are covered by the metadata poll. Never watch unrelated subtrees of CODEX_HOME.
internal sealed class SourceWatch : IDisposable
{
    readonly List<FileSystemWatcher> watchers = [];
    int dirty;
    internal bool Changed => Volatile.Read(ref dirty) != 0;
    public void Reset() => Interlocked.Exchange(ref dirty, 0);
    public SourceWatch(string root)
    {
        Watch(root, false);
        foreach (var dir in SourceStamp.Sources) Watch(Path.Combine(root, dir), true);
    }
    void Watch(string folder, bool logs)
    {
        try
        {
            if (!Directory.Exists(folder)) return;
            var watcher = new FileSystemWatcher(folder)
            {
                IncludeSubdirectories = logs,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size
            };
            watchers.Add(watcher);
            void Changed(object _, FileSystemEventArgs e)
            {
                var name = e.Name ?? "";
                if (logs || SourceStamp.IsIndex(name) || SourceStamp.Sources.Contains(name, StringComparer.OrdinalIgnoreCase)
                    || e is RenamedEventArgs) Interlocked.Exchange(ref dirty, 1);
            }
            watcher.Changed += Changed;
            watcher.Created += Changed;
            watcher.Deleted += Changed;
            watcher.Renamed += Changed;
            watcher.Error += (_, _) => Interlocked.Exchange(ref dirty, 1);
            watcher.EnableRaisingEvents = true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException
            or System.ComponentModel.Win32Exception or System.Security.SecurityException)
        { /* Polling remains available. */ }
    }
    public void Dispose()
    {
        foreach (var watcher in watchers) watcher.Dispose();
        watchers.Clear();
    }
}
