using CultureInfo = System.Globalization.CultureInfo;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Input;
using Avalonia.Threading;
using Avalonia.VisualTree;
using CodexStats.Core;
using CodexStats.Desktop;

internal static partial class DesktopTest
{
    static readonly DateOnly Day = new(2026, 12, 18);
    static State s = null!;
    static StatsWindow window = null!;
    static string? output;
    static int tests;
    static void Check(bool condition, string description)
    {
        tests++;
        if (!condition) throw new InvalidOperationException(description);
    }

    static Session[] Example()
    {
        string[] projects = [@"C:\工作室\Northwind", @"C:\工作室\新零售", @"\\NAS\共享\移动端", @"C:\工作室\工具箱", @"D:\笔记", @"C:\设计\移动端"];
        string[] names = ["整理交易报表并核对订单金额","设计商品搜索与筛选面板","修复离线模式下的同步冲突","补充导出脚本的边界测试",
            "整理项目文档和变更记录","调整首页卡片在窄屏下的布局","优化场景加载速度","核对分页和筛选结果","排查虚拟列表滚动卡顿","为组件库补充示例",
            "简化数据导入流程","复核订单折扣计算","排查安装包体积异常","汇总上周的开发进展","实现深色模式和主题切换","导出多语言界面截图",
            "设计同步失败重试策略","汇总应用启动时间","验证跨项目搜索","归档已完成的迭代","更新发布清单","编写数据迁移工具","测试本地备份和恢复","整理指标定义"];
        string[] models = ["gpt-6.2-sol", "gpt-5.4", "gpt-5.4-mini", "gpt-5.5", "gpt-5.3-codex"];
        var list = new List<Session>();
        var rand = new Random(524);
        int[] offsets = [0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 2, 2, 2, 3, 3, 4, 4, 4, 5, 6, 6, 6, 6, 7, 8, 10, 10, 11, 13, 13, 16, 27, 32, 44, 52, 60, 67, 90, 98, 104, 119, 200, 235, 274, 298, 300, 314, 336];
        for (int i = 0; i < offsets.Length; i++)
        {
            var items = new List<Turn>();
            int n = i == 0 ? 7 : rand.Next(2, 6);
            var d = Day.AddDays(-offsets[i]);
            var time = new DateTimeOffset(d.ToDateTime(new TimeOnly(i == 0 ? 9 : rand.Next(8, 16), rand.Next(0, 48)), DateTimeKind.Local));
            for (int k = 0; k < n; k++)
            {
                var duration = i == 0 ? new int[] { 1240, 812, 3850, 1212, 2134, 1460, 2521 }[k] : rand.Next(210, 1545);
                var input = rand.Next(75_000, 527_000);
                var cached = (long)(input * rand.Next(51, 94) / 100d);
                var output = rand.Next(8500, 37000);
                var model = models[i % models.Length];
                var t = new Turn
                {
                    Id = $"round-{i}-{k}",
                    Start = time,
                    End = time.AddSeconds(duration),
                    DurationMs = duration * 1000 + 42,
                    FirstTokenMs = rand.Next(300, 6850),
                    Status = (k + i) % 13 == 7 ? "interrupted" : "completed",
                    Calls = rand.Next(8, 79),
                    Model = model,
                    Effort = "high",
                    Buckets = [new Bucket { Model = model, Input = input, Cached = cached, Output = output, Reasoning = output / 3, Total = input + output, Tier = "default", Requests = rand.Next(8, 39) }]
                };
                items.Add(t); time = time.AddSeconds(duration + rand.Next(48, 640));
            }
            list.Add(new($"s-{i}", names[i % names.Length], projects[i % projects.Length], i == 4 ? "delegated" : "user", i % 4 == 2, items));
        }
        list.Add(new("child", "子任务示例", projects[2], "child", false, [new Turn { Id = "in-progress", Start = list[0].Turns[0].Start }]));
        return list.ToArray();
    }

    static void Pump()
    {
        Dispatcher.UIThread.RunJobs();
        window.UpdateLayout();
        AvaloniaHeadlessPlatform.ForceRenderTimerTick(1);
        Dispatcher.UIThread.RunJobs();
        window.UpdateLayout();
    }
    static void Shot(string name)
    {
        Pump();
        using var image = window.CaptureRenderedFrame() ?? throw new Exception("No rendered frame");
        Check(image.PixelSize.Width >= 760 && image.PixelSize.Height >= 445, "Image size " + name + " " + image.PixelSize);
        if (output != null) image.Save(Path.Combine(output, name + ".png"));
    }
    static IEnumerable<Control> Controls => window.GetVisualDescendants().OfType<Control>();
    static T Find<T>(string id) where T : Control => Controls.OfType<T>().FirstOrDefault(c => AutomationProperties.GetAutomationId(c) == id)
        ?? throw new Exception($"Missing {id} in {s.Page}");
    static void Mouse(Visual c, Point offset)
    {
        var p = c.TranslatePoint(offset, window)!.Value;
        window.MouseMove(p, RawInputModifiers.None);
        window.MouseDown(p, MouseButton.Left, RawInputModifiers.None);
        window.MouseUp(p, MouseButton.Left, RawInputModifiers.None);
        window.MouseMove(new Point(1, 1), RawInputModifiers.None);
        Pump();
    }
    static void Click(string id)
    {
        var b = Find<Button>(id);
        Check(b.IsEnabled, "Disabled " + id);
        b.BringIntoView(); Pump();
        var center = new Point(b.Bounds.Width / 2, b.Bounds.Height / 2);
        Mouse(b, center);
    }
    static void Press(PhysicalKey key, RawInputModifiers mods = RawInputModifiers.Control)
    {
        window.KeyPressQwerty(key, mods);
        window.KeyReleaseQwerty(key, mods);
        Pump();
    }
    static void Draw() { window.Draw(); Pump(); }
    static void Setup()
    {
        s = new State(new Preferences { Theme = "light" }, Day);
        s.Accept(new ScanResult(Example(), new ScanReport()));
        s.LastScan = DateTime.SpecifyKind(new DateTime(2026, 12, 18, 18, 42, 06), DateTimeKind.Local);
        StatsApp.ApplyTheme("light");
        window = new StatsWindow(s, true) { Width = 1260, Height = 940 };
        window.Show();
        Pump();
    }
    static void DesktopChecks()
    {
        Shot("overview");
        Check(s.Board.Rows.Length == 24, "Recent week");
        Press(PhysicalKey.F);
        Check(s.Page == Screen.Sessions && Find<TextBox>("search").IsFocused, "Ctrl+F places focus in search");
        Click("nav-Home");
        Click("metric-Tokens");
        Check(s.Selected == Metric.Tokens, "Metric");
        Click("metric-Cost");
        Check(s.Selected == Metric.Cost, "Cost");
        Click("metric-Time");
        Click("timeline");
        Check(s.Page == Screen.Timeline && s.Timeline.Count == 7, "7 day timeline");
        Shot("timeline");
        Click("interval-0-0");
        Check(s.Page == Screen.Detail && s.Expanded != null, "Timeline to turn");
        var day = s.Timeline.Keys.ElementAt(s.TimelineIndex);
        Check(s.Timeline[day].Any(t => t.Activity.Session.Archived), "Archived timeline fixture");
        Click("archive");
        Click("back"); Check(s.Page == Screen.Timeline, "Timeline return");
        Check(s.Timeline.Keys.ElementAt(s.TimelineIndex) == day && s.Timeline.Values.SelectMany(v => v).All(i => !i.Activity.Session.Archived), "Refresh timeline on return");
        Click("archive");
        Click("back"); Check(s.Page == Screen.Home, "Return home");
        Click("session-0"); Check(s.Page == Screen.Detail && s.SelectedId == "s-0", "Select top session");
        s.Labels = new() { { "round-0-0", "合并销售数据并核查汇总金额" }, { "round-0-1", "按渠道对账并检查异常订单" }, { "round-0-2", "补齐未付款订单的测试用例" } };
        Draw();
        Click("turn-0");
        Check(s.Expanded == "round-0-0", "First turn details");
        Shot("turns");
        Check(Csv.Render(s).Contains("round-") == false && !Csv.Render(s).Contains("汇总金额"), "Promptless export");
        Click("mask");
        Check(s.Names.Mask && s.Labels.Count == 0, "Privacy clears labels");
        Check(!Controls.OfType<TextBlock>().Any(x => x.Text?.Contains("Northwind") == true || x.Text?.Contains("汇总金额") == true), "UI anonymized");
        Press(PhysicalKey.Escape, RawInputModifiers.None);
        Check(s.Page == Screen.Home, "Escape");
        Click("all-sessions");
        Check(s.Page == Screen.Sessions && s.Order == SortKey.Duration, "Full sessions");
        var csv = Csv.Render(s);
        using var buffer = new MemoryStream();
        buffer.Write(new byte[32_000]);
        Csv.WriteAsync(buffer, csv).GetAwaiter().GetResult();
        var bytes = buffer.ToArray();
        Check(bytes.AsSpan().StartsWith(System.Text.Encoding.UTF8.Preamble), "CSV BOM");
        Check(System.Text.Encoding.UTF8.GetString(bytes.AsSpan(3)) == csv, "Exact CSV on overwrite");
        Check(!csv.Contains(@"C:\") && !csv.Contains("Northwind") && !csv.Contains("整理交易") && csv.Split("\r\n", StringSplitOptions.RemoveEmptyEntries).Length == 25, "Masking export");
        Click("mask"); Click("sort-Tokens");
        Check(s.Order == SortKey.Tokens && s.Descending, "Token sort");
        Click("sort-Tokens");
        Check(!s.Descending, "Token ascending");
        var field = Find<TextBox>("search");
        field.Text = "订单"; Pump();
        Check(s.Sessions().Length == 2 && Csv.Render(s).Split("\r\n", StringSplitOptions.RemoveEmptyEntries).Length == 3, "Search and export");
        Shot("search");
        field.Text = "no matches"; Pump();
        Check(!Find<Button>("export-sessions").IsEnabled, "Disable empty export");
        field.Text = ""; Pump();
        Click("archive"); Check(s.Board.Rows.Length == 18, "Hide archive"); Click("archive");
        Click("nav-Projects"); Shot("projects");
        Click("category-0");
        Check(s.Filters.Project != null && s.Page == Screen.Sessions && s.Board.Projects.Length == 1, "Project selection");
        s.Filters.Project = null; s.Recalculate(); Draw();
        Click("nav-Models"); Shot("models");
        Click("category-1");
        Check(s.Filters.Model != null && s.Page == Screen.Sessions && s.Board.Models.Length == 1, "Model selection");
        Click("nav-Home");
        var plot = Find<Plot>("plot");
        Mouse(plot, new Point(plot.Bounds.Width - 11, 90));
        Check(s.Filters.Period == SpanChoice.Custom && s.Board.Days == 1 && s.Page == Screen.Sessions, "Day drill-down");
        Click("nav-Home");
        var hours = Find<Plot>("plot");
        var hour = Array.FindIndex(hours.Data, d => d.Items.Length > 0);
        Mouse(hours, new Point(57 + (hours.Bounds.Width - 64) * (hour + .5) / hours.Data.Length, 80));
        Check(s.Filters.Hour == hours.Data[hour].Hour && s.Page == Screen.Sessions, "Hour drill-down");
        Click("session-0");
        Check(s.Detail()!.Items.Length < s.Detail()!.Session.Turns.Count, "Subselection");
        Click("toggle-full"); Check(s.Full && s.Detail()!.Items.Length == s.Detail()!.Session.Turns.Count, "Complete session"); Click("back");
        Click("clear-hour"); Check(s.Filters.Hour == null, "Clear hour");
        s.SetDate(SpanChoice.All); Draw(); Click("page-next");
        Check(s.PageIndex == 1, "Pagination");
        Click("page-prev"); Check(s.PageIndex == 0, "Prev page");
        s.SetDate(SpanChoice.Week);
        Click("nav-Settings");
        Click("mask"); Shot("settings");
        Click("theme-dark"); Click("nav-Home"); Shot("dark");
        Check(Palette.Dark, "Theme");
        window.Width = 990; window.Height = 625; Pump(); Shot("compact");
        Click("nav-Models"); Shot("compact-models");
        window.Width = 790; window.Height = 468; Pump();
        Click("nav-Home"); Shot("scaled");
        Check(Find<Plot>("plot").Bounds.Width > 395, "Small screen layout");
        Click("nav-Settings"); Click("theme-light"); Click("nav-Home");
        window.Width = 990; window.Height = 625; Pump();
        s.SetScope(SourceScope.Child); Draw();
        Check(s.Board.Stats.Timed == 0 && s.Board.Stats.Cost == null && s.Board.Stats.Tokens == "—", "Missing data");
        Shot("missing");
        var token = new Bucket { Model = "missing-price", Tier = "unknown", Input = 1, Total = 1 };
        var unpriced = s.Board.Visible.Single().Turn;
        unpriced.Buckets.Add(token);
        s.Recalculate(); Draw();
        Check(Controls.OfType<TextBlock>().Any(b => b.Text == "计价不全"), "Do not compare pricing across partially priced data");
        unpriced.Buckets.Clear();
        s.Filters.Project = "no-match"; s.Recalculate(); Draw(); Click("show-all");
        Check(s.Board.Rows.Length == 50, "Reset filters");
        s.Accept(new ScanResult([], new ScanReport())); Draw(); Shot("empty");
        Check(Find<Button>("choose-folder").IsEnabled, "Empty screen folder");
    }

    static void Logic()
    {
        Check(Format.PathKey(@"\\?\d:\代码\APP\") == Format.PathKey("D:/代码/app"), "Drive path grouping");
        Check(Format.PathKey(@"\\?\UNC\NAS\团队\APP") == Format.PathKey(@"\\nas\团队\app"), "UNC path grouping");
        Check(Format.PathKey(@"\\wsl.localhost\Debian\work\A") != Format.PathKey(@"\\wsl.localhost\Debian\work\a"), "Preserve WSL path case");
        Check(Format.CsvField(" =2,3").StartsWith("\"'"), "Spreadsheet formula escaping");
        var example = Example()[0];
        var t = example.Turns[0];

        var mixed = new Bucket { Tier = "unknown", Model = "unpriced-test", Input = 100, Total = 100 };
        t.Buckets.Add(mixed);
        var a = Activity.Of(example).First();
        var m = Amount.Sum([a]);
        Check(m.Cost != null && m.Price.EndsWith('*') && m.Unpriced == 100, "Partial pricing");
        Check(Amount.Sum(a.ForModel("unpriced-test")).Cost == null, "Unsupported model");
        var board = new Board([example], new Filters(), Day);
        Check(board.Models.Length == 2 && board.Models.Sum(x => x.Stats.Total) == board.Stats.Total, "Mixed model");
        var combined = Interval.Merge([new(10, 30, a), new(20, 40, a), new(40, 60, a)]);
        Check(combined == (50L, 2), "Merge overlapping and touching intervals");
        t.Start = new DateTimeOffset(Day.ToDateTime(new TimeOnly(23, 45), DateTimeKind.Local)); t.DurationMs = 1800000;
        var days = Interval.Days([a]);
        Check(days.Count == 2 && days[Day][0].Length == 900000 && days[Day.AddDays(1)][0].Length == 900000, "Midnight split");
        Check(new Board([], new Filters(), Day).Rows.Length == 0, "Empty dashboard");
    }
    [STAThread]
    public static int Main(string[] args)
    {
        CultureInfo.CurrentCulture = CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("zh-CN");
        if (args.FirstOrDefault(a => !a.StartsWith("--")) is string destination) { output = Path.GetFullPath(destination); Directory.CreateDirectory(output); }
        Logic();
        LiveLogic();
        WatchChecks();
        if (args.Contains("--benchmark")) Timings();
        AppBuilder.Configure<StatsApp>().UseSkia().UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false }).SetupWithoutStarting();
        Setup();
        try { DesktopChecks(); }
        finally { window.Close(); }
        MonitorChecks();
        RetryChecks();
        AutomaticRefreshChecks();
        using (var smoke = new SmokeCheck())
        {
            window = smoke.Window;
            window.Show();
            var check = smoke.Verify();
            while (!check.IsCompleted) { Pump(); Thread.Sleep(10); }
            check.GetAwaiter().GetResult();
            window.Close();
        }
        Console.WriteLine("Startup, live scan, labels, privacy, backup switch, offline restore, forced refresh passed");
        Console.WriteLine($"Desktop: {tests} checks passed");
        return 0;
    }
}
