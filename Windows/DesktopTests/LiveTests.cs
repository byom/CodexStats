using Stopwatch = System.Diagnostics.Stopwatch;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Threading;
using CodexStats.Core;
using CodexStats.Desktop;

internal static partial class DesktopTest
{
    static DateTimeOffset Now => new(Day.ToDateTime(new TimeOnly(18, 42, 06), DateTimeKind.Local));
    static Session[] LiveExamples()
    {
        var all = Example();
        Session Update(int i, string title, int seconds, int sinceLast, long input, long cached, long output, string kind)
        {
            var baseSession = all[i];
            var turn = new Turn
            {
                Id = $"live-{i}", Start = Now.AddSeconds(-seconds), LastActivity = Now.AddSeconds(-sinceLast),
                Model = "gpt-6.2-sol", Calls = 56, FirstTokenMs = 1742, Effort = "high",
                Buckets = [new Bucket
                {
                    Model = "gpt-6.2-sol", Tier = "default", Input = input, Cached = cached, Output = output,
                    Written = input / 30, Total = input + output, Reasoning = output / 3, Requests = 134
                }]
            };
            return baseSession with { Title = title, Kind = kind, Archived = false, Turns = [.. baseSession.Turns, turn] };
        }
        all[0] = Update(0, "核对跨月交易流水与渠道结算金额", 11768, 3, 110_000_000, 86_000_000, 1_456_789, "user");
        all[1] = Update(1, "为搜索索引添加回归测试", 963, 9, 11_200_000, 7_200_000, 800_000, "child");
        all[3] = Update(3, "更新部署脚本中的平台参数", 2305, 1179, 1_200_000, 990_000, 53_000, "delegated");
        return all;
    }

    static void LiveLogic()
    {
        Check(Format.Short(100_000_000) == "1亿" && Format.Short(1_000_000_000) == "10亿", "亿 threshold and billions");
        Check(Format.Short(123_456_789) == "1.23亿" && Format.Short(100_500_000) == "1.01亿", "亿 uses half-up rounding");
        Check(Format.Short(99_999_999) == "<1亿" && Format.Short(99_994_999) == "99.99M", "Do not round to 100M");
        Check(Format.Axis(Metric.Tokens, 123_456_789) == "1.23亿" && Format.Count(100_000_000) == "1亿", "Axis and raw details");
        Check(Format.Count(99_999_999) == "99,999,999" && Format.Bytes(14_000_000_000) == "14 GB", "Exact details and byte units");
        Check(Format.Short(12_345) == "12.35K" && Format.Short(950_000) == "950K", "Preserve K units");
        var local = new State(new Preferences(), Day, time: () => Now);
        var examples = LiveExamples();
        local.Accept(new(examples, new()));
        var a = new LiveSnapshot(local, Now);
        Check(a.Rows.Length == 12 && a.Active.Turns == 2 && a.Active.Total == 123_456_789, "Latest activity plus active usage");
        Check(a.Active.Timed == 0 && a.Active.Time == 0 && a.Active.Cost > 0, "Live usage independently measured");
        Check(a.Rows.Any(x => x.Session.Id == "s-3" && x.Status == "缺少结束") && a.Earliest == examples[0].Turns[^1].Start, "Quiet turn and longest clock");
        var t = examples[0].Turns[^1];
        Check(!LiveActivity.Active(examples[0] with { Archived = true }, t, Now), "Archived open turn must not run");
        Check(!LiveActivity.Active(examples[0] with { Turns = [t, examples[0].Turns[0]] }, t, Now), "Only latest may be active");
        Check(LiveActivity.Active(examples[0], t, t.LastActivity!.Value.AddMinutes(15)) &&
            !LiveActivity.Active(examples[0], t, t.LastActivity.Value.AddMinutes(15).AddMilliseconds(1)), "15 minute boundary");
        Check(LiveActivity.Active(examples[0], t, t.LastActivity.Value.AddSeconds(-60)) &&
            !LiveActivity.Active(examples[0], t, t.LastActivity.Value.AddSeconds(-61)), "Future activity tolerance");
        Check(LiveActivity.Clock(Now.AddDays(-2), Now) == "48:00:00" && LiveActivity.Clock(Now.AddSeconds(10), Now) == "00:00:00", "Clock day boundary and no negative values");
        var old = examples[38];
        local.TogglePin(old.Id);
        var pinned = new LiveSnapshot(local, Now);
        Check(pinned.Rows.Length == 13 && pinned.Rows[0].Session.Id == old.Id && pinned.Rows[1].Running, "Pinned outside recent list");
        var current = new Turn { Id = "live-extra", Start = Now.AddMinutes(-10) };
        var extra = old with { Id = "running", Archived = false, Turns = [current] };
        var ended = Enumerable.Range(0, 14).Select(i => old with { Id = "recent" + i,
            Turns = [new Turn { Id = "end" + i, Start = Now.AddMinutes(-5), Status = "completed" }] }).ToArray();
        local.Accept(new([..ended, extra, old], new()));
        var beyond = new LiveSnapshot(local, Now);
        Check(beyond.Rows.Length == 14 && beyond.Rows[0].Pinned && beyond.Rows[1].Running, "All pins and active conversations survive truncation");
        local.ChangeRoot(Path.GetTempPath());
        Check(!local.Pinned(old.Id), "Pins belong to their sources");
        local.ChangeRoot(null);
        Check(local.Pinned(old.Id), "Pins restored on source return");
        var pricing = new Turn { Id = "ordinary", Start = Now, Model = "gpt-6.2-sol",
            Buckets = [new Bucket { Model = "gpt-6.2-sol", Tier = "priority", Input = 2_000, Written = 100, Cached = 900, Output = 300, Total = 2_300 }] };
        var usage = Amount.Sum(Activity.Of(old with { Turns = [pricing] }));
        Check(usage.Ordinary == 1_000 && usage.Cached == 900 && usage.Written == 100 && usage.Output == 300 &&
            usage.Hit == .45 && usage.Total == 2_300 && Math.Abs(usage.Dollars - .010680) < 1e-10, "Mutually exclusive input components");
        pricing.Buckets[0].Total = 0;
        pricing.Buckets.Add(new Bucket { Model = "missing-price", Tier = "default", Input = 10, Total = 0 });
        var mixed = Amount.Sum(Activity.Of(old with { Turns = [pricing] }));
        Check(mixed.Price.EndsWith('*') && mixed.Total == 0 && mixed.Cost > 0 && mixed.Unpriced == 0, "Explicit zero total does not suppress known prices");
        pricing.Buckets.RemoveAt(0);
        var none = Amount.Sum(Activity.Of(old with { Turns = [pricing] }));
        Check(none.MissingPrice != 0 && none.Price == "—" && none.Cost == null, "All unknown prices with zero totals remain unavailable");
        DaylightChecks();
        GroupChecks();
    }

    static void DaylightChecks()
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById(OperatingSystem.IsWindows() ? "Eastern Standard Time" : "America/New_York");
        var shortDay = HourSlot.ForDay(new(2026, 3, 8), zone);
        var longDay = HourSlot.ForDay(new(2026, 11, 1), zone);
        Check(shortDay.Length == 23 && !shortDay.Any(x => x.Label == "02:00"), "Spring DST has 23 hours");
        var repeated = longDay.Where(x => x.Label == "01:00").ToArray();
        Check(longDay.Length == 25 && repeated.Length == 2 && repeated[0].Caption != repeated[1].Caption, "Fall DST disambiguation");
        Check(repeated[0].Contains(repeated[0].Start.AddMinutes(59)) && !repeated[0].Contains(repeated[1].Start)
            && repeated[1].Contains(repeated[1].Start), "Repeated hour absolute drill-down");
        var brazil = TimeZoneInfo.FindSystemTimeZoneById(OperatingSystem.IsWindows() ? "E. South America Standard Time" : "America/Sao_Paulo");
        var midnight = HourSlot.ForDay(new(2018, 11, 4), brazil);
        Check(midnight.Length == 23 && midnight[0].Start.Hour == 1 && midnight[^1].Until.Hour == 0 &&
            !midnight[^1].Contains(midnight[^1].Until.AddMinutes(15)), "Midnight DST advance");
        if (TimeZoneInfo.Local.Id == zone.Id)
        {
            var sessions = new[] { new Session("dst", "DST", "", "user", false, repeated.Select((x, i) =>
                new Turn { Id = "dst-" + i, Start = x.Start.AddMinutes(13), DurationMs = (i + 1) * 1000, Status = "completed" }).ToArray()) };
            var day = new DateOnly(2026, 11, 1);
            var filters = new Filters { Period = SpanChoice.Today };
            var board = new Board(sessions, filters, day);
            Check(board.Points.Length == 25 && board.Points[1].Stats.Time == 1_000 && board.Points[2].Stats.Time == 2_000, "Independent DST columns");
            filters.Drill(board.Points[2]);
            Check(new Board(sessions, filters, day).Visible.Single().Turn.Id == "dst-1", "Fall DST filtered turn");
        }
    }

    static void GroupChecks()
    {
        var entries = Example();
        foreach (int n in new[] { 1, 2, 30, 62, 63, 280, 281, 400, 2600 })
        {
            var board = new Board(entries, new Filters { Period = SpanChoice.Custom, Start = Day.AddDays(1 - n), End = Day }, Day);
            Check(board.Stats.Total == board.Points.Sum(p => p.Stats.Total) &&
                board.Stats.Time == board.Points.Sum(p => p.Stats.Time) &&
                board.Stats.Turns == board.Points.Sum(p => p.Stats.Turns) &&
                board.Points.All(p => p.Items.All(a => a.Day >= p.First && a.Day <= p.Last)), $"Bucket parity for {n} days");
        }
    }

    static void MonitorChecks()
    {
        var now = Now;
        var cases = LiveExamples();
        s = new State(new Preferences { Theme = "light" }, Day, time: () => now);
        s.Accept(new(cases, new()));
        s.TogglePin("s-0");
        StatsApp.ApplyTheme("light");
        window = new StatsWindow(s, true) { Width = 1260, Height = 940 };
        window.Show();
        Pump();
        try
        {
            Press(PhysicalKey.Digit6);
            Check(s.Page == Screen.Monitor && Find<TextBlock>("monitor-total").Text == "1.23亿", "Ctrl+6 and active aggregate");
            Check(Find<TextBlock>("monitor-clock").Text == "03:16:08", "Clock initial value");
            Shot("monitor");
            var last = Find<TextBlock>("monitor-clock");
            now = now.AddSeconds(4);
            window.UpdateClocks(); Pump();
            Check(ReferenceEquals(last, Find<TextBlock>("monitor-clock")) && last.Text == "03:16:12", "Clock updates in-place");
            Click("toggle-auto");
            now = now.AddSeconds(38);
            window.UpdateClocks(); Pump();
            Check(Find<TextBlock>("monitor-clock").Text == "03:16:12" && !s.Preferences.AutoRefresh, "Clock freezes while paused");
            Click("toggle-auto");
            Check(Find<TextBlock>("monitor-clock").Text == "03:16:50", "Clock catches up on resume");
            Click("monitor-row-0");
            Check(s.Page == Screen.Detail && s.Full && s.Expanded == "live-0" && Csv.Render(s).Contains("\"111456789\"") && !Csv.Render(s).Contains("亿"), "Full detail and exact CSV");
            Shot("monitor-turn");
            Click("pin-detail");
            Check(!s.Pinned("s-0"), "Unpin in details");
            Click("back"); Click("monitor-pin-0");
            Check(s.Pinned("s-0"), "Pin in monitor");
            Click("mask");
            Check(!Controls.OfType<TextBlock>().Any(b => b.Text?.Contains("交易流水") == true || b.Text?.Contains("Northwind") == true), "Monitor privacy");
            StatsApp.ApplyTheme("dark"); Pump();
            Shot("monitor-dark");
            window.Width = 790; window.Height = 468; Pump();
            Shot("monitor-compact");
            Click("mask");
            StatsApp.ApplyTheme("light"); Pump();
            window.Width = 1260; window.Height = 940; Pump();
            s.Filters.Project = "missing"; s.Recalculate(); Draw();
            Click("monitor-row-1");
            Check(s.Board.Visible.Length == 0 && s.Detail()?.Session.Id == "s-1" && s.Expanded == "live-1", "Monitor ignores project, scope and date filters");
            var scroll = Find<ScrollViewer>("scroll");
            scroll.Offset = new Vector(0, 130); Pump();
            s.Accept(new(cases, new()));
            window.Draw(true); Pump();
            Check(s.Expanded == "live-1" && Find<ScrollViewer>("scroll").Offset.Y > 80, "Expanded turn and scroll survive refresh");
            Click("back");
            Check(s.Page == Screen.Monitor && s.Filters.Project == "missing", "Back preserves independent filters");
            now = Now.AddMinutes(16);
            window.UpdateClocks(); Pump();
            Check(Find<TextBlock>("monitor-idle").Text != null && !Controls.OfType<TextBlock>().Any(b => b.Text == "进行中"), "Clock expires without a log change");
            Shot("monitor-idle");
            s.ShowAll();
            Press(PhysicalKey.Digit2);
            Click("page-next");
            s.Accept(new(cases, new()));
            window.Draw(true); Pump();
            Check(s.PageIndex == 1 && s.Page == Screen.Sessions && Find<Button>("page-prev").IsEnabled, "Session page preserved");
            Click("page-prev");
            Press(PhysicalKey.F);
            var field = Find<TextBox>("search");
            field.Text = "交易"; field.SelectionStart = 1; field.SelectionEnd = 2; Pump();
            s.Accept(new(cases, new()));
            window.Draw(true); Pump();
            field = Find<TextBox>("search");
            Check(s.Search == "交易" && field.IsFocused && field.SelectionStart == 1 && field.SelectionEnd == 2,
                $"Search selection and focus survive refresh: {s.Search} {field.IsFocused} {field.SelectionStart} {field.SelectionEnd}");
            Press(PhysicalKey.Digit5);
            Check(s.Page == Screen.Settings, "Ctrl+5 preserved");
            Press(PhysicalKey.Digit1);
            Check(s.Page == Screen.Home && s.Board.Stats.Tokens.Contains("亿"), "Dashboard 亿 format");
            Shot("overview-large");
        }
        finally { window.Close(); }
    }

    static void WatchChecks()
    {
        var sandbox = Directory.CreateTempSubdirectory("CodexStats-Watcher-");
        try
        {
            var source = Path.Combine(sandbox.FullName, "中文目录");
            var logs = Path.Combine(source, "sessions");
            Directory.CreateDirectory(logs);
            var path = Path.Combine(logs, "synthetic.jsonl");
            var stamp = SourceStamp.Read(source, default)!;
            File.WriteAllText(Path.Combine(source, "config.toml"), "");
            File.WriteAllText(Path.Combine(source, "state_0.sqlite-shm"), "");
            File.WriteAllText(Path.Combine(logs, "unrelated.txt"), "");
            Check(stamp.SameAs(SourceStamp.Read(source, default)), "Unrelated files and SQLite SHM ignored");
            using var watcher = new SourceWatch(source);
            File.WriteAllText(path, "{}\n");
            var detected = SpinWait.SpinUntil(() => watcher.Changed, TimeSpan.FromSeconds(2));
            var after = SourceStamp.Read(source, default)!;
            Check(!after.SameAs(stamp), "Detect new JSONL");
            Console.WriteLine("Filesystem hints: " + (detected ? "received" : "unavailable; metadata fallback passed"));
            File.AppendAllText(path, "{}\n");
            Check(!after.SameAs(SourceStamp.Read(source, default)), "Detect appended JSONL");
            File.Delete(path);
            Check(stamp.SameAs(SourceStamp.Read(source, default)), "Detect removed JSONL");
            foreach (var file in new[] { "session_index.jsonl", "state_5.sqlite", "state_5.sqlite-wal", "archived_sessions/test.jsonl.zst" })
            {
                var destination = Path.Combine(source, file.Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                var latest = SourceStamp.Read(source, default)!;
                File.WriteAllText(destination, "");
                Check(!latest.SameAs(SourceStamp.Read(source, default)), "Detect " + file);
            }
        }
        finally { sandbox.Delete(true); }
    }

    static void RetryChecks()
    {
        var sandbox = Directory.CreateTempSubdirectory("CodexStats-Retry-");
        var source = Path.Combine(sandbox.FullName, "来源");
        var logs = Path.Combine(source, "sessions");
        Directory.CreateDirectory(logs);
        var one = Path.Combine(logs, "one.jsonl");
        var two = Path.Combine(logs, "two.jsonl");
        var now = Now;
        void Create(string path, string id)
        {
            string Line(string type, object payload) => System.Text.Json.JsonSerializer.Serialize(new { timestamp = now, type, payload }) + "\n";
            File.WriteAllText(path, Line("session_meta", new { id }) + Line("event_msg", new { type = "task_started", turn_id = id + "-start" }));
        }
        Create(one, "one");
        s = new State(new Preferences(), cacheDirectory: Path.Combine(sandbox.FullName, "cache"), defaultDirectory: source, time: () => now);
        window = new StatsWindow(s, persist: false, scheduled: false);
        void Probe()
        {
            var task = window.CheckForChanges();
            var clock = Stopwatch.StartNew();
            while (!task.IsCompleted && clock.Elapsed.TotalSeconds < 10) { Pump(); Thread.Sleep(5); }
            if (!task.IsCompleted) throw new TimeoutException("Retry test timed out");
            task.GetAwaiter().GetResult();
            Pump();
        }
        try
        {
            window.Show();
            var watch = Stopwatch.StartNew();
            while (s.Busy && watch.Elapsed.TotalSeconds < 10) { Pump(); Thread.Sleep(5); }
            var original = s.Result;
            Check(s.Board.Stats.Turns == 1, "Retry test initial state");
            File.AppendAllText(one, "\n");
            using (var locked = File.Open(one, FileMode.Open, FileAccess.Read, FileShare.None))
            {
                Probe();
                Check(ReferenceEquals(original, s.Result) && Controls.OfType<TextBlock>().Any(b => b.Text?.Contains("上次成功") == true), "All locked files preserve previous snapshot");
                Click("nav-Settings"); Click("mask");
                Check(s.Names.Mask && Controls.OfType<TextBlock>().Any(b => b.Text == "目录已隐藏") &&
                    !Controls.Any(c => (c is TextBlock t && t.Text?.Contains(sandbox.Name) == true) ||
                    ToolTip.GetTip(c)?.ToString()?.Contains(sandbox.Name) == true), "Error banners, labels and tooltips mask unavailable source");
                Click("nav-Home");
            }
            now = now.AddSeconds(29); Probe();
            Check(ReferenceEquals(original, s.Result), "Locked source retry throttling");
            now = now.AddSeconds(1); Probe();
            Check(!ReferenceEquals(original, s.Result) && s.Result?.Report.Failures == 0, "Retry identical metadata after unlocking");
            Create(two, "two");
            using (var locked = File.Open(two, FileMode.Open, FileAccess.Read, FileShare.None)) Probe();
            Check(s.Result?.Report.Failures == 1 && s.Board.Stats.Turns == 1 && Controls.OfType<TextBlock>().Any(b => b.Text?.Contains("统计可能不完整") == true), "Partial lock reports incomplete scan");
            now = now.AddSeconds(15); Probe();
            Check(s.Result?.Report.Failures == 1, "Partial read retry throttling");
            now = now.AddSeconds(15); Probe();
            Check(s.Result?.Report.Failures == 0 && s.Board.Stats.Turns == 2 && !Controls.OfType<TextBlock>().Any(b => b.Text?.Contains("统计可能不完整") == true), "Partial lock automatic recovery");
            now = now.AddDays(1); Probe();
            Check(s.Board.End == Day.AddDays(1), "Midnight advances range with unchanged files");
        }
        finally { window.Close(); sandbox.Delete(true); }
    }

    static void AutomaticRefreshChecks()
    {
        var sandbox = Directory.CreateTempSubdirectory("CodexStats-Auto-");
        var source = Path.Combine(sandbox.FullName, "日志");
        var logs = Path.Combine(source, "sessions");
        Directory.CreateDirectory(logs);
        var path = Path.Combine(logs, "live.jsonl");
        void Append(string type, object payload) => File.AppendAllText(path,
            System.Text.Json.JsonSerializer.Serialize(new { timestamp = DateTimeOffset.Now.ToString("O"), type, payload }) + "\n");
        Append("session_meta", new { id = "live", cwd = @"C:\研发\测试" });
        Append("event_msg", new { type = "task_started", turn_id = "started" });
        Append("turn_context", new { turn_id = "started", model = "gpt-5.4" });
        s = new State(new Preferences(), cacheDirectory: Path.Combine(sandbox.FullName, "cache"), defaultDirectory: source);
        window = new StatsWindow(s, persist: false);
        void WaitFor(Func<bool> ready, string note)
        {
            if (!ready())
            {
                using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(12));
                using var check = DispatcherTimer.Run(() =>
                {
                    if (!ready()) return true;
                    deadline.Cancel();
                    return false;
                }, TimeSpan.FromMilliseconds(35));
                Dispatcher.UIThread.MainLoop(deadline.Token);
            }
            Pump();
            Check(ready(), $"{note}, active={window.IsActive} watching={window.IsWatching} visible={window.IsVisible} total={s.Board.Stats.Total} busy={s.Busy} notice={s.Notice}");
        }
        try
        {
            window.Show();
            window.Activate();
            WaitFor(() => s.Result != null && !s.Busy && window.IsWatching, "Start foreground timer");
            Press(PhysicalKey.F);
            var box = Find<TextBox>("search");
            box.Text = "测试"; box.SelectionStart = 0; box.SelectionEnd = 1; Pump();
            Append("token_usage_record", new { turn_id = "started", usage = new { input_tokens = 123_456_789, output_tokens = 45 } });
            WaitFor(() => s.Board.Stats.Total == 123_456_834, "Real timer picks up appended usage");
            Check(s.Result!.Report.Resumed == 1 && s.Board.Stats.Timed == 0 && s.Board.Stats.Tokens == "1.23亿", "Foreground incremental scan");
            Check(ReferenceEquals(box, Find<TextBox>("search")) && box.IsFocused && box.SelectionEnd == 1 && s.Search == "测试",
                "Foreground scan preserves focused search without replacing the control");
            Press(PhysicalKey.Digit6);
            var clock = Find<TextBlock>("monitor-clock");
            var before = clock.Text;
            WaitFor(() => clock.Text != before, "Timer advances in place");
            Check(ReferenceEquals(clock, Find<TextBlock>("monitor-clock")), "No redraw on clock tick or unchanged scan");
            Click("monitor-row-0");
            Append("event_msg", new { type = "user_message", turn_id = "started", message = "补充延后到达的测试摘要" });
            WaitFor(() => s.Labels.GetValueOrDefault("started") == "补充延后到达的测试摘要", "Late user message joins the expanded turn");
            Check(s.Page == Screen.Detail && s.Expanded == "started", "Late summary retains the open turn");
            Click("mask");
            Check(s.Labels.Count == 0 && !Controls.OfType<TextBlock>().Any(b => b.Text?.Contains("延后") == true), "Private summaries evicted");
            Click("back");
            window.WindowState = WindowState.Minimized; Pump();
            Check(!window.IsWatching, "Stop watching when minimized");
            Append("event_msg", new { type = "task_complete", turn_id = "started", duration_ms = 23_456 });
            var pending = window.CheckForChanges();
            WaitFor(() => pending.IsCompleted, "Background guard");
            pending.GetAwaiter().GetResult();
            Check(s.Board.Stats.Timed == 0, "No scans while minimized");
            window.WindowState = WindowState.Normal; window.Activate(); Pump();
            WaitFor(() => s.Board.Stats.Time == 23_456 && window.IsWatching, "Foreground resumes after minimize");
            Check(Find<TextBlock>("monitor-idle").Text != null, "Completed turn no longer live");
            Click("toggle-auto");
            Check(!window.IsWatching, "Pause detaches timer and file subscriptions");
            Click("toggle-auto");
            Check(window.IsWatching, "Resume reinstalls automatic updater");
        }
        finally { window.Close(); sandbox.Delete(true); }
        Check(!window.IsWatching, "Close detaches timer and file subscriptions");
    }

    static void Timings()
    {
        const int perSession = 100;
        foreach (int count in new[] { 3_000, 10_000, 100_000 })
        {
            var sessions = Enumerable.Range(0, count / perSession).Select(i => new Session($"s-{i}", "benchmark",
                @"C:\work\" + (i % 19), "user", false, Enumerable.Range(0, perSession).Select(j =>
                new Turn { Id = $"{i}-{j}", Start = Now.AddMinutes(-((i * perSession + j) % 41000)), DurationMs = 10_000,
                    Status = "completed", Buckets = [new Bucket { Model = "gpt-5.4", Input = 100, Output = 10, Total = 110, Tier = "default", Requests = 1 }] }).ToArray())).ToArray();
            var samples = new List<double>();
            for (int iteration = 0; iteration < 8; ++iteration)
            {
                var watch = Stopwatch.StartNew();
                var board = new Board(sessions, new Filters { Period = SpanChoice.Month }, Day);
                watch.Stop();
                if (iteration > 0) samples.Add(watch.Elapsed.TotalMilliseconds);
                Check(board.Stats.Turns == count && board.Points.Sum(p => p.Stats.Total) == count * 110 && board.Models.Length == 1,
                    "Synthetic dashboard totals");
            }
            Console.WriteLine($"Board benchmark: {count:N0} turns, median {samples.Order().ElementAt(3):N2} ms");
        }
    }
}
