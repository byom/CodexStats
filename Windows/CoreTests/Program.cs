using System.Text;
using System.Text.Json;
using CodexStats.Core;
using Microsoft.Data.Sqlite;
using ZstdSharp;

// No Codex installation, network access or personal log files are needed.
internal static partial class Program
{
    private static readonly string Sandbox = Path.Combine(Path.GetTempPath(), "统计 tests " + Guid.NewGuid().ToString("N"));
    private static readonly string Cache = Path.Combine(Sandbox, "cache");
    private static readonly DateTimeOffset Epoch = DateTimeOffset.Parse("2026-08-02T20:30:01.111+08:00");
    private static int assertions;

    private static async Task Main()
    {
        try
        {
            await SharedWindowsCodexFixture();
            await NativeFormat();
            await LiveFile();
            await SharedActivity();
            await ActivityOwnership();
            await LatePrompts();
            await UpgradeCache();
            await SourceMetadata();
            await MergeAndInheritance();
            await IndependentChildRequests();
            await LegacyFormat();
            await Recovery();
            await Boundaries();
            await LegacyMetadata();
            await InvalidCache();
            await ManualCacheRebuild();
            ProjectPaths();
            Rates();
            SharedPricingChecks();
            Console.WriteLine($"CodexStats.Core: {assertions} checks passed.");
        }
        finally
        {
            if (Directory.Exists(Sandbox)) Directory.Delete(Sandbox, recursive: true);
        }
    }

    private static void Check(bool ok, string subject)
    {
        if (!ok) throw new InvalidOperationException($"Check failed: {subject}");
        assertions++;
    }

    private static void Near(double? actual, double expected, string subject) =>
        Check(actual is { } number && Math.Abs(number - expected) < 1e-10, subject);

    private static string Root(string name)
    {
        var root = Path.Combine(Sandbox, name);
        Directory.CreateDirectory(Path.Combine(root, "sessions"));
        return root;
    }

    private static string Write(string root, string file, string body, bool archived = false)
    {
        var folder = Path.Combine(root, archived ? "archived_sessions" : "sessions", "2026", "08", "02");
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, file);
        if (file.EndsWith(".zst", StringComparison.OrdinalIgnoreCase))
        {
            using var compressor = new Compressor();
            File.WriteAllBytes(path, compressor.Wrap(Encoding.UTF8.GetBytes(body)).ToArray());
        }
        else File.WriteAllText(path, body);
        return path;
    }

    private static string Line(string type, object payload, int ms = 0) =>
        JsonSerializer.Serialize(new { timestamp = Epoch.AddMilliseconds(ms), type, payload }) + "\r\n";
    private static string Event(object payload, int ms = 0) => Line("event_msg", payload, ms);
    private static string Meta(string id, string source = "user", string cwd = @"\\?\c:\项目\Codex\") =>
        Line("session_meta", new { id, cwd, thread_source = source });
    private static string Begin(string id, int ms = 0) =>
        Event(new { type = "task_started", turn_id = id, started_at = Epoch.AddMilliseconds(ms).ToUnixTimeSeconds() }, ms);
    private static string End(string id, long duration = 1234) => Event(new
    {
        type = "task_complete",
        turn_id = id,
        duration_ms = duration,
        time_to_first_token_ms = 120
    }, 2400);
    private static object Usage(long input, long output = 0, long cached = 0, long written = 0) => new
    {
        input_tokens = input,
        output_tokens = output,
        cached_input_tokens = cached,
        cache_write_input_tokens = written,
        reasoning_output_tokens = output / 2,
        total_tokens = input + output
    };
    private static string Record(string thread, string turn, long mark, object usage) =>
        Line("token_usage_record", new
        {
            thread_id = thread,
            turn_id = turn,
            usage,
            thread_token_usage = new { total_tokens = mark }
        });
    private static string Snapshot(object total, object? last = null) =>
        Event(new { type = "token_count", info = new { total_token_usage = total, last_token_usage = last } });
    private static long Total(Turn t) => t.Buckets.Sum(b => b.Total);
    private static string Summary(ScanResult scan) => JsonSerializer.Serialize(scan.Sessions);

    private static async Task NativeFormat()
    {
        var root = Root("原始日志");
        var log = "\uFEFF" + Meta("native") + Begin("a")
            + Event(new { type = "user_message", message = "  test-private-message\t  ok " })
            + Event(new { type = "thread_settings_applied", thread_settings = new { model = "gpt-6.2-sol", service_tier = "priority" } })
            + Line("turn_context", new { turn_id = "a", effort = "high" })
            + Line("response_item", new { type = "function_call" })
            + Line("response_item", new { type = "custom_tool_call" })
            + Line("response_item", new { type = "function_call_output" })
            + Snapshot(Usage(100, 20))
            + Record("native", "a", 120, Usage(100, 20, 25, 5))
            + Snapshot(Usage(100, 20))
            + Record("native", "a", 120, Usage(100, 20))
            + Record("other-thread", "a", 900, Usage(900))
            + Record("native", "a", 300130, Usage(300000, 10))
            + End("a") + End("a", 9999);
        Write(root, "会话.JSONL", log);
        Write(root, "stale.tmp", log);
        var index = new LogIndex(root, Cache);
        var progress = new ProgressLog();
        var scan = await index.ScanAsync(progress: progress);
        Check(progress.Values.SequenceEqual(new ScanProgress[] { new(0, 1), new(1, 1) }), "progress and filename filter");
        var s = scan.Sessions.Single();
        var t = s.Turns.Single();
        Check(s.Directory == @"C:\项目\Codex" && s.Kind == "user" && !s.Archived, "Unicode drive path, extended prefix, BOM, CRLF");
        Check(t.Status == "completed" && t.Start == Epoch && t.DurationMs == 1234 && t.End == Epoch.AddMilliseconds(1234)
            && !t.Estimated && t.FirstTokenMs == 120, "timestamps and duration take precedence over event timestamps");
        Check(t.Calls == 2 && t.Model == "gpt-6.2-sol" && t.Effort == "high" && t.Tier == "priority", "context and tool calls");
        Check(t.Buckets.Count == 2 && Total(t) == 300130 && !t.IsFallback && scan.Report.DetailedRecords == 2,
            "request records take precedence over mirrors, checkpoints and other threads");
        var shortBucket = t.Buckets.Single(b => !b.LongContext);
        Check(shortBucket.Cached == 25 && shortBucket.Written == 5 && shortBucket.Reasoning == 10, "cache and reasoning counters");
        Near(shortBucket.CostUsd, (70 * 2 + 25 * .1 + 5 * 2.5 + 20 * 10) * 2 / 1e6, "priority cost");
        Near(t.Buckets.Single(b => b.LongContext).CostUsd, (300000 * 4 + 10 * 15) * 2 / 1e6, "long context per request");
        Check(!Summary(scan).Contains("test-private-message") && !Summary(scan).Contains("JSONL"), "no logs or prompts in summary");
        Check((await index.ReadLabelsAsync("native"))["a"] == "test-private-message ok", "on-demand label");
        Check((await index.ReadLabelsAsync("..\\unknown")).Count == 0, "unknown session");
        var again = await new LogIndex(root, Cache).ScanAsync();
        Check(again.Report.Cached == 1 && Summary(again) == Summary(scan), "cache round trip");
        Check((await index.ScanAsync(force: true)).Report.Cached == 0, "forced rescan");
    }

    private static async Task LiveFile()
    {
        var root = Root("增量");
        var file = Write(root, "live.jsonl", Meta("live") + Begin("t") + Snapshot(Usage(100)));
        var index = new LogIndex(root, Cache);
        using var writer = new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
        var initial = await index.ScanAsync();
        Check(initial.Sessions.Single().Turns.Single().Status == "open", "concurrent writer");
        void Append(string text) { writer.Write(Encoding.UTF8.GetBytes(text)); writer.Flush(); }
        Append(Snapshot(Usage(150)) + End("t"));
        var next = await index.ScanAsync();
        Check(next.Report.Resumed == 1 && Total(next.Sessions.Single().Turns.Single()) == 150,
            "resume from persisted cumulative counter");
        Check(Summary(next) == Summary(await index.ScanAsync(force: true)), "incremental scan matches full");
        Append(Begin("new", 2000) + "{\"type\":");
        var partial = await index.ScanAsync();
        Check(partial.Report.Skipped == 0 && partial.Sessions.Single().Turns.Count == 2, "partial JSON line");
        Append("\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"new\",\"duration_ms\":12}}");
        var complete = await index.ScanAsync();
        Check(complete.Report.Resumed == 0 && complete.Sessions.Single().Turns.Last().DurationMs == 12,
            "unterminated line is reread and valid EOF is accepted");
        writer.Dispose();
        File.WriteAllText(file, Meta("replacement") + Begin("r") + End("r") + new string('\n', 6000));
        Check((await index.ScanAsync()).Sessions.Single().Id == "replacement", "file replaced by a larger log");
        File.Delete(file);
        Check((await index.ScanAsync()).Sessions.Count == 0, "deleted log pruned");
    }

    private static async Task SourceMetadata()
    {
        var root = Root("元数据 # %25");
        var path = Write(root, "archived.jsonl.ZST", Meta("archived") + Begin("a") +
            Event(new { type = "item_completed", turn_id = "a", item = new { type = "UserMessage", content = new[] { new { text = "private-content" } } } }) +
            End("a"), archived: true);
        File.WriteAllText(Path.Combine(root, "session_index.jsonl"), "{}\nmalformed\n" +
            JsonSerializer.Serialize(new { id = "archived", thread_name = "private-index-name" }));
        var index = new LogIndex(root, Cache);
        var first = await index.ScanAsync();
        Check(first.Report.Compressed == 1 && first.Sessions.Single() is { Title: "private-index-name", Archived: true },
            "compressed archive with optional JSON title");
        Check((await index.ReadLabelsAsync("archived"))["a"] == "private-content", "compressed item labels");
        var dbPath = Path.Combine(root, "state_14.sqlite");
        using (var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = dbPath, Pooling = false }.ConnectionString))
        {
            db.Open();
            using var cmd = db.CreateCommand();
            cmd.CommandText = """
                PRAGMA journal_mode=WAL;
                CREATE TABLE threads(id TEXT, name TEXT, cwd TEXT, thread_source TEXT, archived INTEGER);
                INSERT INTO threads VALUES('archived','private-title','\\?\UNC\server\share\repo\','guardian_review',0);
                """;
            cmd.ExecuteNonQuery();
        }
        var filesBefore = Directory.EnumerateFiles(root).Order().ToArray();
        var originalDb = File.ReadAllBytes(dbPath);
        var originalLog = File.ReadAllBytes(path);
        var second = await index.ScanAsync();
        Check(second.Report.Cached == 1 && second.Sessions.Single() is { Title: "private-title", Archived: false, Kind: "review", Directory: @"\\server\share\repo" },
            "SQLite titles refreshed independently from log cache and UNC normalization");
        Check(originalDb.SequenceEqual(File.ReadAllBytes(dbPath)) && originalLog.SequenceEqual(File.ReadAllBytes(path)), "sources unchanged");
        Check(Directory.EnumerateFiles(Cache).All(file =>
            !Encoding.UTF8.GetString(File.ReadAllBytes(file)).Contains("private-")), "cache excludes titles and messages");
        Check(Directory.EnumerateFiles(root).Order().SequenceEqual(filesBefore), "no WAL/SHM sidecars created");
        using (var writer = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = dbPath, Pooling = false }.ConnectionString))
        {
            writer.Open();
            using var cmd = writer.CreateCommand();
            cmd.CommandText = "UPDATE threads SET name='private-wal-title'";
            cmd.ExecuteNonQuery();
            Check((await index.ScanAsync()).Sessions.Single().Title == "private-wal-title", "live WAL titles");
        }
        File.Delete(path);
        Check((await index.ReadLabelsAsync("archived")).Count == 0, "archive moved after discovery");
    }

    private static async Task MergeAndInheritance()
    {
        var root = Root("合并");
        Write(root, "parent.jsonl", Meta("parent") + Begin("start") + End("start"));
        Write(root, "copy.jsonl.zst", Meta("parent") + Begin("start") + Record("parent", "start", 12, Usage(12)), archived: true);
        Write(root, "child.jsonl", Line("session_meta", new { id = "child", source = new { subagent = new { } } }) +
            Begin("start") + Snapshot(Usage(12)) + End("start") + Begin("own", 1000) + Record("child", "own", 15, Usage(15)) + End("own"));
        Write(root, "delegated.jsonl", Meta("delegated", "agent_created_thread") + Begin("job") + End("job"));
        var index = new LogIndex(root, Cache);
        var scan = await index.ScanAsync();
        Check(scan.Report.Duplicates == 1 && scan.Report.Inherited == 1 && scan.Sessions.Count == 3, "duplicate and inherited turns");
        var parent = scan.Sessions.Single(s => s.Id == "parent").Turns.Single();
        Check(parent.DurationMs == 1234 && Total(parent) == 12, "merge usage and duration across copies");
        Check(scan.Sessions.Single(s => s.Kind == "child").Turns.Single().Id == "own", "child keeps own work only");
        Check(scan.Sessions.Single(s => s.Id == "delegated").Kind == "delegated", "delegated kind");
        Check(Summary(scan) == Summary(await index.ScanAsync()), "merging never alters persisted input");
    }

    private static async Task IndependentChildRequests()
    {
        var root = Root("子任务归属");
        Write(root, "parent.jsonl", Meta("parent") + Begin("same") + Record("parent", "same", 41, Usage(41)) + End("same")
            + Begin("empty") + End("empty"));
        Write(root, "child.jsonl", Meta("child", "subagent") + Begin("unique") + Snapshot(Usage(14)) + End("unique")
            + Begin("empty") + Snapshot(Usage(29)) + End("empty")
            + Begin("same") + Record("child", "same", 20, Usage(20)) + End("same"));
        // Older archive has only a larger snapshot. It cannot replace this child's detailed records.
        Write(root, "child-copy.jsonl", Meta("child", "subagent") + Begin("same") + Snapshot(Usage(999)) + End("same"), archived: true);
        Write(root, "sibling.jsonl", Meta("sibling", "subagent") + Begin("same") + End("same") +
            Begin("empty") + End("empty"));
        var index = new LogIndex(root, Cache);
        var scan = await index.ScanAsync();
        var child = scan.Sessions.Single(s => s.Id == "child");
        Check(scan.Report.Inherited == 3 && scan.Sessions.Single(s => s.Id == "sibling").Turns.Count == 0,
            "parent wins against child snapshots and empty inherited turns");
        Check(child.Turns.Count == 2 && Total(child.Turns.Single(t => t.Id == "same")) == 20,
            "keep a genuine child request even if a parent has the same turn ID");
        Check(Total(child.Turns.Single(t => t.Id == "unique")) == 14, "keep unique completed legacy child work");
        Check(Summary(scan) == Summary(await index.ScanAsync()), "ownership stable across cache hits");

        // Without a real turn_id, simultaneous legacy starts can synthesize identical local IDs.
        var legacy = Root("missing turn ids");
        foreach (var source in new[] { "user", "subagent" })
            Write(legacy, source + ".jsonl", Meta(source, source) + Event(new { type = "task_started" }) +
                Snapshot(Usage(source == "user" ? 14 : 20)) + Event(new { type = "task_complete", duration_ms = 500 }));
        var separate = await new LogIndex(legacy, Cache).ScanAsync();
        Check(separate.Report.Inherited == 0 && separate.Sessions.SelectMany(s => s.Turns).Sum(Total) == 34,
            "legacy IDs generated independently cannot prove shared ownership");
    }

    private static async Task LegacyFormat()
    {
        var root = Root("旧格式");
        Write(root, "legacy.jsonl", Meta("legacy") + Begin("first") + Snapshot(Usage(30)) + Snapshot(Usage(30))
            + Snapshot(Usage(40)) + Snapshot(Usage(12), Usage(2)) + Event(new { type = "turn_completed" }, 902)
            + Begin("second", 1000) + Record("legacy", "second", 101, Usage(101)) + End("second")
            + Begin("stop", 3000) + Snapshot(Usage(101)) + Event(new { type = "turn_aborted", turn_id = "stop" }, 3411)
            + End("orphan"));
        var scan = await new LogIndex(root, Cache).ScanAsync();
        var turns = scan.Sessions.Single().Turns;
        Check(turns[0].IsFallback && Total(turns[0]) == 42 && turns[0].Buckets.Single().Requests == 3,
            "legacy cumulative deltas, reset and repeated snapshots");
        Check(turns[0].Estimated && turns[0].DurationMs == 902, "estimate from timestamps");
        Check(turns[2].Status == "interrupted" && turns[2].DurationMs == 411 && turns[2].Buckets.Count == 0,
            "aborted turn has no stale usage");
        Check(scan.Report.OrphanEnds == 1, "orphan completion");
    }

    private static async Task Recovery()
    {
        var root = Root("异常");
        Write(root, "recovery.jsonl", Meta("ok") + Begin("one") + "??\r\n" +
            new string('x', 8 * 1024 * 1024 + 1) + "\n" + End("one"));
        Write(root, "broken.jsonl", "[]\n");
        File.WriteAllText(Path.Combine(root, "sessions", "bad.jsonl.zst"), "not compressed");
        var zst = Write(root, "truncated.jsonl.zst", Meta("truncated") + Begin("bad"));
        using (var stream = File.OpenWrite(zst)) stream.SetLength(stream.Length - 3);
        var result = await new LogIndex(root, Cache).ScanAsync();
        Check(result.Report.Files == 4 && result.Report.Failures == 3 && result.Report.Skipped == 2, "bad JSON, oversized line and broken compressed files");
        Check(result.Sessions.Single().Turns.Single().DurationMs == 1234, "recovery on next line");
    }

    private static async Task Boundaries()
    {
        var a = Root("不同数据源 1");
        var b = Root("不同数据源 2");
        Write(a, "name.jsonl", Meta("one") + Begin("a") + End("a"));
        Write(b, "name.jsonl", Meta("two") + Begin("a") + End("a"));
        var index = new LogIndex(a, Cache);
        var multi = await Task.WhenAll(index.ScanAsync(), index.ScanAsync(), new LogIndex(b, Cache).ScanAsync());
        Check(multi[0].Sessions.Single().Id == "one" && multi[1].Report.Cached == 1 &&
            multi[2].Sessions.Single().Id == "two" && multi[2].Report.Cached == 0, "root isolation and serialized refresh");
        try
        {
            await index.ScanAsync(cancellationToken: new CancellationToken(canceled: true));
            Check(false, "expected cancellation");
        }
        catch (OperationCanceledException) { Check(true, "cancel"); }
        try
        {
            await new LogIndex(Sandbox, Cache).ScanAsync();
            Check(false, "expected missing sessions");
        }
        catch (DirectoryNotFoundException) { Check(true, "missing source"); }
    }

    private static async Task LegacyMetadata()
    {
        var root = Root("legacy metadata");
        const string id = "dec0de00-0000-4000-8000-0123456789ab";
        Write(root, $"rollout-2026-08-02T20-30-01-{id}.jsonl", Begin("r") + End("r"));
        var sub = Line("session_meta", new { id = "agent", source = new { subagent = "review" } })
            + Meta("copied-parent") + Begin("sub") + End("sub");
        Write(root, "agent.jsonl", sub);
        Write(root, "clamped.jsonl", Meta("clamped") + Begin("low") +
            Record("clamped", "low", 10, Usage(10, 0, 15, 100)) + End("low"));
        var result = await new LogIndex(root, Cache).ScanAsync();
        Check(result.Sessions.Single(s => s.Id == id).Turns.Single().DurationMs == 1234, "standard rollout filename fallback");
        Check(result.Sessions.Single(s => s.Id == "agent").Kind == "child", "legacy source and copied metadata");
        var usage = result.Sessions.Single(s => s.Id == "clamped").Turns.Single().Buckets.Single();
        Check(usage.Cached == 10 && usage.Written == 0, "overlapping cached and written counts clamped");
    }

    private static async Task InvalidCache()
    {
        var root = Root("broken cache");
        var folder = Path.Combine(Sandbox, "broken-cache");
        Write(root, "safe.jsonl", Meta("valid") + Begin("a") + End("a"));
        var index = new LogIndex(root, folder);
        var expected = Summary(await index.ScanAsync());
        var path = Directory.EnumerateFiles(folder, "*.sqlite").Single();
        foreach (var bad in new[] { "not json", """{"Id":"valid","Turns":[null]}""",
            """{"Id":"valid","Turns":[{"Id":"stale","Start":"2026-12-01T10:00:00Z"}]}""" })
        {
            using (var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ConnectionString))
            {
                db.Open();
                using var cmd = db.CreateCommand();
                cmd.CommandText = "UPDATE summaries SET fragment=$bad";
                cmd.Parameters.AddWithValue("$bad", Encoding.UTF8.GetBytes(bad));
                cmd.ExecuteNonQuery();
            }
            var actual = await index.ScanAsync();
            Check(actual.Report.Cached == 0 && Summary(actual) == expected, "invalid cache entry recovered");
        }
    }

    private static async Task ManualCacheRebuild()
    {
        var root = Root("索引修复");
        var cache = Path.Combine(Sandbox, "manual-rebuild");
        var log = Write(root, "safe.jsonl", Meta("valid") + Begin("a") + End("a"));
        var logContents = File.ReadAllBytes(log);
        var state = Path.Combine(root, "state_5.sqlite");
        File.WriteAllText(state, "source metadata");
        var index = new LogIndex(root, cache);
        var expected = Summary(await index.ScanAsync());
        var path = Directory.EnumerateFiles(cache, "index-v1-*.sqlite").Single();
        var other = Path.Combine(cache, "index-v1-unrelated.sqlite");
        File.WriteAllText(other, "unrelated");
        string[] Backups() => Directory.GetFiles(cache, Path.GetFileName(path) + ".corrupt-*");

        foreach (var code in new[] { 26, 11 })
        {
            var broken = File.ReadAllBytes(path);
            // Invalid header (NOTADB), then invalid root b-tree page type (CORRUPT).
            if (code == 26) broken[0] = 0;
            else broken[100] = 0;
            File.WriteAllBytes(path, broken);
            if (code == 26)
            {
                File.WriteAllText(path + "-wal", "old-wal");
                File.WriteAllText(path + "-shm", "old-shm");
                File.WriteAllText(path + "-journal", "old-journal");
            }
            var before = Backups();
            try
            {
                await index.ScanAsync();
                Check(false, "ordinary refresh should surface a damaged database");
            }
            catch (SqliteException ex) { Check(ex.SqliteErrorCode == code, "detected damaged cache"); }
            Check(Backups().Length == before.Length && File.ReadAllBytes(path).SequenceEqual(broken),
                "ordinary refresh does not move the cache");
            var actual = await index.ScanAsync(force: true);
            var saved = Backups().Except(before).Single(f => File.ReadAllBytes(f).SequenceEqual(broken));
            Check(File.Exists(saved) && actual.Report.Cached == 0 && Summary(actual) == expected,
                "manual rebuild quarantines only the corrupted index and recreates its statistics");
            if (code == 26)
                // SQLite can update the shared-memory lock table even for read-only connections.
                Check(File.ReadAllText(saved + "-wal") == "old-wal" && File.Exists(saved + "-shm")
                    && File.ReadAllText(saved + "-journal") == "old-journal",
                    "old WAL, rollback journal and shared memory accompany the damaged index");
            Check((await index.ScanAsync()).Report.Cached == 1, "rebuilt database can be reused");
        }

        var backups = Backups().Length;
        using (var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ConnectionString))
        {
            db.Open();
            using var cmd = db.CreateCommand();
            cmd.CommandText = "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE;";
            cmd.ExecuteNonQuery();
            try
            {
                await index.ScanAsync(force: true);
                Check(false, "locked cache must not be replaced");
            }
            catch (SqliteException ex) { Check(ex.SqliteErrorCode is 5 or 6, "locked cache reported as busy"); }
            finally { cmd.CommandText = "ROLLBACK"; cmd.ExecuteNonQuery(); }
        }
        Check(Backups().Length == backups && (await index.ScanAsync()).Report.Cached == 1, "busy cache kept intact");
        foreach (var protectedFolder in new[] { root, Path.Combine(root, "sessions"), Path.Combine(root, "archived_sessions", "nested") })
        {
            try
            {
                await new LogIndex(root, protectedFolder).ScanAsync(force: true);
                Check(false, "cache may not overlap source metadata or logs");
            }
            catch (ArgumentException) { Check(true, "overlapping source rejected"); }
        }
        if (!OperatingSystem.IsWindows())
        {
            // Creating a Windows symlink can require elevation or developer mode.
            File.Delete(path);
            File.CreateSymbolicLink(path, state);
            try
            {
                await index.ScanAsync(force: true);
                Check(false, "linked cache rejected");
            }
            catch (IOException) { }
        }
        Check(Backups().Length == backups, "never quarantine unowned files");
        Check(File.ReadAllText(state) == "source metadata" && File.ReadAllBytes(log).SequenceEqual(logContents)
            && File.ReadAllText(other) == "unrelated", "source files and other indexes untouched");
    }

    private static void ProjectPaths()
    {
        static string Key(string path) => LogIndex.DirectoryKey(path);
        static string Label(string path) => LogIndex.NormalizeDirectory(path);
        Check(Label(@"\\?\c:\work\a\..\项目\.") == @"C:\work\项目" && Label("d:/../") == @"D:\",
            "drive root, extended prefix and relative components");
        Check(Label(@"\??\d:\work\\test") == @"D:\work\test" && Key(@"\\.\d:\WORK\Test\") == Key("D:/work/test"),
            "NT prefixes and case-insensitive drive grouping");
        Check(Label("//?/UNC/Host/Share/../../repo") == @"\\Host\Share\repo" &&
            Key(@"\\?\UNC\NAS\团队\Repo\") == Key("//nas/团队/repo"), "UNC share boundary and grouping");
        Check(Key(@"\\wsl.localhost\Ubuntu\home\Repo") != Key("//wsl.localhost/Ubuntu/home/repo") &&
            Key(@"\\?\UNC\WSL$\Ubuntu\A") != Key(@"\\WSL$\Ubuntu\a"), "case-sensitive WSL projects");
        Check(Key("/home/me/Repo") != Key("/home/me/repo") && Label(@"/home/foo\bar") == @"/home/foo\bar" &&
            Key("/tmp/x ") != Key("/tmp/x") && !LogIndex.IsWindowsPath("a:relative"), "preserve POSIX spelling");
    }

    private static void Rates()
    {
        static double? Cost(string model, string tier = "default", bool longer = false) =>
            new Bucket { Model = model, Tier = tier, Input = 1000000, LongContext = longer }.CostUsd;
        Check(Cost("unknown") == null && Cost("gpt-5.4", "custom") == null, "unsupported pricing has no estimate");
        Check(Cost("gpt-5.5", "priority", true) == null && Cost("gpt-6.2-astra", "flex") == null, "undefined plan combinations");
        Near(Cost("gpt-5.4-2026-03-05"), 2.5, "model snapshot");
        Near(Cost("gpt-5.5", "priority"), 12.5, "priority multiplier");
        Near(Cost("gpt-4o-mini", "priority"), .25, "model specific priority rate");
        Near(Cost("gpt-6.2-sol", "ultrafast"), 6, "ultrafast rate");
        Near(Cost("gpt-6.2-sol", "batch"), 1, "batch rate");
    }

    private sealed class ProgressLog : IProgress<ScanProgress>
    {
        public readonly List<ScanProgress> Values = [];
        public void Report(ScanProgress value) => Values.Add(value);
    }
}
