using CodexStats.Core;
using Microsoft.Data.Sqlite;

internal static partial class Program
{
    private static async Task SharedActivity()
    {
        var root = Root("实时监控");
        var fixture = Path.Combine(AppContext.BaseDirectory, "Fixtures", "WindowsCodex", "activity.ndjson");
        var path = Write(root, "live.jsonl", File.ReadAllText(fixture).TrimEnd() + "\r\n");
        var index = new LogIndex(root, Cache);
        var first = await index.ScanAsync();
        var session = first.Sessions.Single();
        Check(session.Kind == "delegated" && session.Turns.Count == 2, "delegated alias and live turns");
        var past = session.Turns[0];
        Check(past.Start.ToUnixTimeMilliseconds() == 1_796_119_200_125
            && past.LastActivity?.ToUnixTimeMilliseconds() == 1_796_119_201_359
            && past.Estimated && past.DurationMs == 1234, "numeric timestamp without ISO counterpart");
        var job = session.Turns[1];
        Check(job.Start.ToUnixTimeMilliseconds() == 1_796_119_202_125 && job.LastActivity?.ToUnixTimeMilliseconds() == 1_796_120_940_222,
            "last activity is from matching tool event, not an older delayed request or foreign turn");
        Check(job.Calls == 1 && job.DurationMs == null && job.Status == "open"
            && session.Turns.Sum(t => t.DurationMs ?? 0) == 1234, "running time never finalizes the duration");
        var tokens = job.Buckets.Single();
        Check(Total(job) == 100_000_400 && tokens.Input - tokens.Cached - tokens.Written == 99_999_200,
            "100 million usage split");

        File.AppendAllText(path, """{"timestamp":1796121000123,"type":"response_item","payload":{"type":"local_shell_call","turn_id":"job","arguments":""");
        var partial = await index.ScanAsync();
        Check(partial.Report.Resumed == 1 && partial.Report.Skipped == 0 && Summary(partial) == Summary(first),
            "partial tool input cannot advance the monitor");
        File.AppendAllText(path, "\"done\"}}");
        var valid = await index.ScanAsync();
        var active = valid.Sessions.Single().Turns.Last();
        Check(valid.Report.Resumed == 0 && active.Calls == 2 && active.LastActivity?.ToUnixTimeMilliseconds() == 1_796_121_000_123,
            "complete tool input without newline updates activity");
        File.AppendAllText(path, "\r\n");
        var newline = await index.ScanAsync();
        Check(Summary(valid) == Summary(newline), "newline after unterminated tool cannot double count it");
        File.AppendAllText(path, """
            {"timestamp":"2026-12-01T10:31:00.000Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"job","duration_ms":382}}
            """ + "\r\n");
        var ended = await index.ScanAsync();
        var done = ended.Sessions.Single().Turns.Last();
        Check(ended.Report.Resumed == 1 && done is { DurationMs: 382, Status: "interrupted", Calls: 2 }
            && done.LastActivity?.ToUnixTimeMilliseconds() == 1_796_121_060_000 && Total(done) == Total(job),
            "interrupted final duration and activity are independent");
        var rebuilt = await index.ScanAsync(force: true);
        var cached = await index.ScanAsync();
        Check(cached.Report.Cached == 1 && Summary(rebuilt) == Summary(cached) && Summary(cached) == Summary(ended),
            "live activity survives rebuild and cache reuse");
    }

    private static async Task ActivityOwnership()
    {
        var root = Root("活动分配");
        var index = new LogIndex(root, Cache);
        foreach (var name in new[] { "child", "review", "delegated" })
            Write(root, name + ".jsonl", Line("session_meta", new { id = name, source = name }) + Begin(name));
        Write(root, "main.jsonl.zst", """
            {"timestamp":1796119200000,"type":"session_meta","payload":{"id":"main"}}
            {"timestamp":1796119200123,"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
            {"timestamp":1796119201,"type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}
            {"timestamp":1796119202000,"type":"response_item","payload":{"type":"function_call","turn_id":"a"}}
            {"timestamp":1796119203000,"type":"event_msg","payload":{"type":"agent_message","turn_id":"a"}}
            {"timestamp":1796119204000,"type":"event_msg","payload":{"type":"turn_completed","turn_id":"a"}}
            {"timestamp":1796119205000,"type":"event_msg","payload":{"type":"token_count","info":null}}
            {"timestamp":1796119206000,"type":"event_msg","payload":{"type":"item_completed","thread_id":"foreign","turn_id":"b"}}
            {"timestamp":1796119207000,"type":"event_msg","payload":{"type":"task_complete","turn_id":"ghost"}}
            {"timestamp":1796119208000,"type":"world_state","payload":{"turn_id":"b"}}
            """);
        var result = await index.ScanAsync();
        Check(result.Sessions.Count == 4 && result.Sessions.Where(s => s.Id != "main").All(s => s.Kind == s.Id), "source aliases");
        var turns = result.Sessions.Single(s => s.Id == "main").Turns;
        Check(turns[0].LastActivity?.ToUnixTimeMilliseconds() == 1_796_119_204_000 && turns[0].DurationMs == 3877
            && turns[0].Calls == 1, "named events from another turn do not update the active one");
        Check(turns[1].LastActivity?.ToUnixTimeMilliseconds() == 1_796_119_205_000 && turns[1].DurationMs == null
            && turns[1].Calls == 0 && result.Report.OrphanEnds == 1, "orphan end, world state and other thread ignored");
        Write(root, "count.jsonl", Meta("merged") + Begin("job") + Record("merged", "job", 40, Usage(40)));
        Write(root, "ending.jsonl", Meta("merged") + Begin("job") + Event(new { type = "agent_message", turn_id = "job" }, 899000)
            + """{"type":"event_msg","payload":{"type":"task_complete","turn_id":"job"}}""");
        var merged = (await index.ScanAsync()).Sessions.Single(s => s.Id == "merged").Turns.Single();
        Check(merged is { Status:"completed", DurationMs:null } && Total(merged) == 40
            && merged.LastActivity == merged.Start.AddSeconds(899), "merged untimed terminal event and live activity");
    }

    private static async Task UpgradeCache()
    {
        var root = Root("upgrade-activity");
        var cache = Path.Combine(Sandbox, "upgrade-cache");
        var path = Write(root, "live.jsonl", Meta("upgrade") + Begin("job"));
        var index = new LogIndex(root, cache);
        var original = await index.ScanAsync();
        var file = Directory.EnumerateFiles(cache, "*.sqlite").Single();
        using (var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = file, Pooling = false }.ConnectionString))
        {
            db.Open();
            using var cmd = db.CreateCommand();
            cmd.CommandText = "PRAGMA user_version=0";
            cmd.ExecuteNonQuery();
        }
        var fresh = await index.ScanAsync();
        var warm = await index.ScanAsync();
        Check(fresh.Report.Cached == 0 && warm.Report.Cached == 1 && Summary(original) == Summary(warm),
            "legacy cache invalidated once without losing activity data");
        File.WriteAllText(path, "corrupt log");
        File.WriteAllText(file, "corrupt index");
        var broken = await index.ScanAsync(force:true);
        Check(broken.Report.Failures == 1 && File.ReadAllText(file) == "corrupt index"
            && !Directory.EnumerateFiles(cache,"*.corrupt-*").Any(), "quarantine requires a usable source");
    }

    private static async Task LatePrompts()
    {
        var root = Root("late-prompts");
        var folder = Path.Combine(Sandbox,"late-prompts-cache");
        var foreign = """
            {"type":"session_meta","payload":{"id":"local"}}
            {"timestamp":1796119200000,"type":"event_msg","payload":{"type":"task_started","turn_id":"job"}}
            {"type":"event_msg","payload":{"thread_id":"foreign","type":"user_message","turn_id":"job","message":"incorrect"}}
            {"type":"event_msg","payload":{"thread_id":"foreign","type":"item_completed","turn_id":"job","item":{"type":"UserMessage","content":[{"text":"wrong"}]}}}
            {"type":"event_msg","payload":{"type":"user_message","turn_id":"unknown","message":"unowned"}}
            """ + "\r\n";
        var path = Write(root, "live.jsonl", foreign);
        var scanner = new LogIndex(root, folder);
        var first = await scanner.ScanAsync();
        Check(!first.Sessions.Single().Turns.Single().HasUserMessage && (await scanner.ReadLabelsAsync("local")).Count == 0,
            "foreign thread and unknown turn must not provide labels");
        var events = """
            {"type":"event_msg","payload":{"type":"user_message","thread_id":"local","turn_id":"job","message":"late message"}}
            {"timestamp":1796119201000,"type":"event_msg","payload":{"type":"task_started","turn_id":"two"}}
            {"type":"event_msg","payload":{"type":"item_completed","turn_id":"two","item":{"type":"UserMessage","content":[{"text":"late item"}]}}}
            {"timestamp":1796119202000,"type":"event_msg","payload":{"type":"task_started","turn_id":"three"}}
            {"type": "event_msg","payload":{"type": "user_message","message":"plain layout"}}
            """ + "\r\n";
        File.AppendAllText(path, events);
        var next = await scanner.ScanAsync();
        var labels = await scanner.ReadLabelsAsync("local");
        Check(next.Report.Resumed == 1 && next.Report.Skipped == 0 &&
            next.Sessions.Single().Turns.All(t => t.HasUserMessage), "late prompt event flags without timestamp");
        Check(labels.Count == 3 && labels["job"] == "late message" && labels["two"] == "late item"
            && labels["three"] == "plain layout", "labels only for owned turns");
        var restart = await new LogIndex(root, folder).ScanAsync();
        Check(restart.Report.Cached == 1 && restart.Sessions.Single().Turns.All(t => t.HasUserMessage),
            "label flags survive cache reuse");
        var raw = System.Text.Encoding.UTF8.GetString(File.ReadAllBytes(Directory.EnumerateFiles(folder,"*.sqlite").Single()));
        Check(!new[] { "incorrect", "wrong", "unowned", "late message", "late item", "plain layout" }.Any(raw.Contains),
            "label flags do not persist prompt content");
        File.WriteAllText(path, (foreign + events).Replace("local","other"));
        Check((await scanner.ReadLabelsAsync("local")).Count == 0, "replaced logs cannot supply labels");
        Write(root, "usage.jsonl", Meta("merged") + Begin("job") + Record("merged","job",110, Usage(110)) + End("job"));
        Write(root, "copy.jsonl", Meta("merged") + Begin("job") + Event(new { type = "user_message", message = "example" }));
        var merged = (await scanner.ScanAsync()).Sessions.Single(s => s.Id == "merged").Turns.Single();
        Check(merged.HasUserMessage && Total(merged) == 110 && (await scanner.ReadLabelsAsync("merged"))["job"] == "example",
            "copy contributes an available prompt independent of usage");
    }
}
