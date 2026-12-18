using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using CodexStats.Core;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow
{
    Control Breakdown(bool projects)
    {
        var board = s.Board;
        var rows = (projects ? board.Projects : board.Models).OrderByDescending(c => c.Stats.Value(s.Selected)).ThenByDescending(c => c.Stats.Turns).ToArray();
        var palette = Palette.Series;
        var metric = s.Selected;
        var title = projects ? "项目" : "模型";
        string Name(Category row) => projects ? s.Names.Project(row.Key) : row.Key;
        double Value(Category row) => row.Stats.Value(metric) ?? 0;
        var total = rows.Sum(Value);
        var max = rows.Max(Value);
        var values = rows.Take(5).Select(Value).ToList();
        if (rows.Length > 5) values.Add(rows.Skip(5).Sum(Value));
        var center = V(0, T(rows.Length.ToString(), 24, null, true).Align(HorizontalAlignment.Center), Hint("个" + title).Align(HorizontalAlignment.Center));
        var ring = Center(center, new Ring(values.ToArray(), palette)).Size(152, 152).Align(HorizontalAlignment.Center);
        var legend = V(10);
        void Drill(Category row) { if (projects) Rank(project: row.Key); else Rank(model: row.Key); }
        for (int i = 0; i < values.Count; i++)
        {
            var column = i;
            var c = rows[i];
            var n = i == 5 ? "其他 " + (rows.Length - 5) + " 个" + title : Name(c);
            var stats = i < 5 ? c.Stats : Amount.Sum(rows.Skip(5).SelectMany(v => v.Items));
            var label = Cols("19,*,105,66", Dot(palette[i]).Align(), T(n, 13.5, null, true).Tip(n),
                Num(stats.Display(metric), 13, null, true).Tip(metric == Metric.Tokens ? stats.TokenTip : null),
                Num(Format.Rate(total > 0 ? values[i] / total : null), 12.5, Palette.Muted));
            legend.Children.Add(column < 5 ? Click(label, () => Drill(c), n).Id("legend-" + i) : label);
        }
        var graph = Card(V(12, Cols("*,auto", Head(title + "分布"), Segment(metric, m => Change(() => { s.Selected = m; s.PageIndex = 0; }))),
            Cols("0.9*,2.2*", ring, legend.Margin(14, 0, 12).Align(HorizontalAlignment.Stretch))));
        var titleCell = Cols("*,auto", Head($"{title}明细"), Hint("点击任意一行查看相关会话")).Margin(16, 16, 16, 14);
        const string columns = "*,60,65,118,110,98,95,22";
        Control Header(string n, Metric m) => Num(n + (m == metric ? " ↓" : ""), 12, m == metric ? Palette.Blue : Palette.Muted, m == metric);
        var grid = V(0, titleCell, TableHead(Cols(columns, Hint(title), Num("会话", 12, Palette.Muted), Num("轮次", 12, Palette.Muted),
            Header("执行耗时", Metric.Time), Header("Token", Metric.Tokens), Num("缓存命中", 12, Palette.Muted), Header("API 估算", Metric.Cost), new Border())));
        s.PageIndex = Math.Min(s.PageIndex, (rows.Length - 1) / PageLength);
        int start = s.PageIndex * PageLength;
        foreach (var (row, i) in rows.Select((r, i) => (r, i)).Skip(start).Take(PageLength))
        {
            var c = palette[Math.Min(i, 5)];
            var m = row.Stats;
            var name = Name(row);
            string tip = projects && !s.Names.Mask ? row.Items[0].Session.Directory : name;
            if (i > start) grid.Children.Add(Line().Margin(16, 0, 16));
            var info = V(7, T(name, 14, null, true), Meter(max > 0 ? Value(row) / max : 0, c, 4)).Tip(tip);
            var line = Cols(columns, info.Margin(0, 0, 14), Num(row.Sessions.ToString()), Num(row.Stats.Turns.ToString()),
                Num(m.Duration, 13.5, null, true), Num(m.Tokens, 13.5, null, true).Tip(m.TokenTip), Num(Format.Rate(m.Hit), 13), Num(m.Price, 13.5, null, true), Arrow());
            grid.Children.Add(Click(line.Margin(16, 0, 16), () => Drill(row), name).Size(h: 58).Id("category-" + i));
        }
        if (rows.Length > PageLength) grid.Children.Add(Pager(s.PageIndex, rows.Length, p => Change(() => s.PageIndex = p)));
        var note = projects ? "按完整目录分组。同名项目会补充上级目录。" : "同一轮涉及多个模型时，用量按模型拆分，耗时和轮次会出现在每个相关模型下。";
        return V(15, graph, Card(grid, 0), T(note, 12, Palette.Muted, false, true), DataNote(board.Stats));
    }

    Control Timeline()
    {
        if (s.Timeline.Count == 0) return NoMatches();
        var day = s.Timeline.ElementAt(s.TimelineIndex);
        var spans = day.Value;
        long total = spans.Sum(i => i.Length);
        var (occupied, peak) = Interval.Merge(spans);
        var start = Interval.Midnight(day.Key);
        var end = day.Key == DateOnly.MaxValue ? start + 86400000 : Interval.Midnight(day.Key.AddDays(1));
        var width = Math.Max(1, end - start);
        Control Value(string text, string n, IBrush brush) => V(4, Hint(text), T(n, 22, brush, true)).Tip(n);
        var summary = Card(Four(Value("当天累计执行", Format.Time(total), Palette.Blue), Value("去重用时", Format.Time(occupied), Palette.Green),
            Value("重叠用时", Format.Time(total - occupied), Palette.Purple), Value("并行峰值", $"{peak:N0} 轮", Palette.Text)).Margin(0, 16, 0, 16), 0);
        var sessions = spans.GroupBy(i => i.Activity.Session.Id).OrderByDescending(g => g.Sum(i => i.Length)).ToArray();
        const string columns = "190,*,115";
        string Clock(long ms) => ms == end ? "24:00:00" : DateTimeOffset.FromUnixTimeMilliseconds(ms).LocalDateTime.ToString("HH:mm:ss");
        Control Tick(int i) => Hint(Clock(start + width * i / 4)[..5]).Align(i == 0 ? HorizontalAlignment.Left : i == 4 ? HorizontalAlignment.Right : HorizontalAlignment.Center);
        var ruler = Cols("*,2*,2*,2*,*", Tick(0), Tick(1), Tick(2), Tick(3), Tick(4));
        var table = V(0, TableHead(Cols(columns, Hint($"会话  ·  {sessions.Length}"), ruler, Num("累计耗时", 12, Palette.Muted))));
        int number = 0;
        var rowsById = s.Board.Rows.ToDictionary(r => r.Session.Id);
        foreach (var group in sessions)
        {
            if (!rowsById.TryGetValue(group.Key, out var row)) continue;
            var title = s.Names.Title(row.Session);
            var name = V(1, T(title, 14, null, true), Hint(s.Names.Project(row.Session))).Margin(0, 0, 14);
            var label = Click(name, () => Open(row), title).Tip(title).Id("timeline-row-" + number);
            var lane = Cols("1,*,1,*,1,*,1,*,1", Line(true), new Border(), Line(true), new Border(), Line(true), new Border(), Line(true), new Border(), Line(true));
            var layer = new Grid { ClipToBounds = true };
            layer.Children.Add(lane);
            int part = 0;
            foreach (var span in group.OrderByDescending(i => i.Length))
            {
                var a = span.Activity;
                IBrush color = a.Turn.Status == "interrupted" ? Palette.Gold : Palette.Blue;
                string info = $"#{a.Number}   {Clock(span.Start)} – {Clock(span.End)}   ·   {Format.Time(span.Length, true)}";
                var bar = Click(new Border { Background = color, CornerRadius = new(4) }, () => Open(row, a.Turn.Id), info, true, color, 4)
                    .Tip(info).Size(h: 21).Id($"interval-{number}-{part++}");
                bar.VerticalAlignment = VerticalAlignment.Center;
                var pos = new Grid
                {
                    ColumnDefinitions ={
                    new ColumnDefinition(Math.Max(0,(double)(span.Start-start)/width),GridUnitType.Star),
                    new ColumnDefinition((double)span.Length/width,GridUnitType.Star){MinWidth=4},
                    new ColumnDefinition(Math.Max(0,(double)(end-span.End)/width),GridUnitType.Star)}
                };
                Grid.SetColumn(bar, 1); pos.Children.Add(bar); layer.Children.Add(pos);
            }
            if (number != 0) table.Children.Add(Line());
            var sum = group.Sum(i => i.Length);
            table.Children.Add(Cols(columns, label, layer, Num(Format.Time(sum), 13.5, null, true).Tip(Format.Time(sum, true))).Margin(16, 0, 16).Size(h: 56));
            number++;
        }
        table.Children.Add(Box(Cols("auto,*", H(8, Dot(Palette.Blue), Hint("已完成"), Dot(Palette.Gold), Hint("已中断")),
            Num("悬停查看时间，点击色条展开对应轮次", 12, Palette.Muted)), Palette.Subtle, 8, 16, 12));
        return V(15, summary, Card(table, 0), T("按本地午夜切分有耗时的任务。去重用时只计算至少有一轮在执行的时间，重叠用时为累计执行减去去重用时。", 12, Palette.Muted, false, true));
    }
    Control Settings()
    {
        var report = s.Result?.Report;
        var choose = Button("选择日志目录", "folder-open", () => _ = PickFolder(), true, "选择 Codex 主目录或备份  Ctrl+O").Id("choose-folder");
        var force = Button("重建索引", "database", () => _ = Refresh(true)).Id("rebuild");
        var reset = Button("切回本机", "laptop", () => _ = SwitchSource(null)).Id("reset-source");
        force.IsEnabled = choose.IsEnabled = reset.IsEnabled = !s.Busy;
        var actions = H(8, choose);
        if (s.Preferences.CustomRoot != null) actions.Children.Add(reset);
        actions.Children.Add(force);
        var source = s.Names.Mask ? "目录已隐藏" : s.Source;
        var disk = V(13, Cols("*,auto", H(9, Ui.Icon("hard-drive", Palette.Blue, 18), Head("日志来源")), actions),
            Cols("92,*", Badge(s.Preferences.CustomRoot == null ? "本机目录" : "自选目录", Palette.Blue), T(source, 14, null, true).Tip(source)),
            T("支持 .codex、sessions、archived_sessions 及其所在目录。仅在本机读取 JSONL、Zstandard 压缩日志和会话索引，切换目录后分开统计。", 13, Palette.Muted, false, true));
        if (offline != null && s.Result == null) disk.Children.Add(T(offline, 13, Palette.Warn, false, true));
        if (report != null)
        {
            var m = Amount.Sum(s.Result!.Sessions.SelectMany(Activity.Of));
            disk.Children.Add(Line());
            disk.Children.Add(Cols("*,*,*,*", Field("日志文件", $"{report.Files:N0} 份 · {Format.Bytes(report.Bytes)}"), Field("压缩文件", report.Compressed.ToString("N0")),
                Field("复用索引", report.Cached.ToString("N0")), Field("增量续读", report.Resumed.ToString("N0"))));
            disk.Children.Add(Cols("*,*,*,*", Field("全部轮次", m.Turns.ToString("N0")), Field("缺少耗时", (m.Turns - m.Timed).ToString("N0")),
                Field("缺少用量", (m.Turns - m.Measured).ToString("N0")), Field("未计价 Token", Format.Short(m.Unpriced), tip: $"{m.Unpriced:N0} Token")));
            disk.Children.Add(T($"扫描全部目录，含归档与子任务。读取失败 {report.Failures} 份，跳过异常记录 {report.Skipped} 条，孤立结束事件 {report.OrphanEnds} 条，重复轮次 {report.Duplicates} 条，排除继承记录 {report.Inherited} 条。", 12, Palette.Muted, false, true));
        }
        var modes = H(7);
        foreach (var (key, name, glyph) in new[] { ("system", "跟随系统", "laptop"), ("light", "浅色", "sun"), ("dark", "深色", "moon") })
            modes.Children.Add(Button(name, glyph, () => Change(() => { s.Preferences.Theme = key; StatsApp.ApplyTheme(key); }, true, true), s.Preferences.Theme == key).Id("theme-" + key));
        var prefs = Card(V(12, Cols("*,auto", Head("外观"), modes), Line(),
            Cols("*,auto", V(4, T("自动刷新", 14, null, true), T("前台每 5 秒检查一次，日志有变化时增量读取。暂停后仍可手动刷新。", 12, Palette.Muted, false, true)), RefreshControl()),
            Cols("*,auto", V(4, T("隐私模式", 14, null, true), T("在界面与会话 CSV 中隐藏标题和目录，停止加载提问摘要。", 12, Palette.Muted, false, true)),
                Button(s.Names.Mask ? "已开启" : "已关闭", s.Names.Mask ? "eye-off" : "eye", Privacy, s.Names.Mask).Id("privacy")),
            T("统计索引与偏好保存在 %LOCALAPPDATA%\\CodexStats。索引记录路径、标识、时间与用量，不保存提问正文和标题。置顶标记按日志目录独立保存。", 12, Palette.Muted, false, true)));
        Control Note(string title, string text) => Cols("104,*", T(title, 13, Palette.Text, true).Align(), T(text, 13, Palette.Muted, false, true));
        var details = Card(V(15, Cols("*,auto", Head("统计与计价规则"), Badge($"价格快照  {Pricing.Effective}", Palette.Green)),
            Note("任务耗时", "优先使用日志记录的执行时长，缺失时按开始与结束时间推算。未结束的轮次不计耗时。累计执行包含工具与等待时间，重叠区间分别累加。"),
            Note("Token", "优先按请求统计，旧日志取累计快照差值。缓存读写已计入输入，推理已计入输出。达到 1 亿时以亿显示，悬停可查看原值。"),
            Note("API 估算", "按模型、档位、上下文长度与缓存类型折算美元，缓存写入按 30 分钟档估算。未包含工具、图片和音视频等其他收费。订阅、积分与实际费用请查账单。"),
            Note("缺失数据", "缺少记录或无法匹配价格时显示「—」。费用旁的 * 表示只对部分 Token 计价。"),
            Note("价格来源", Pricing.Source)));
        var version = typeof(StatsWindow).Assembly.GetName().Version?.ToString(3);
        return V(15, Card(disk), prefs, details, Hint($"Codex Stats {version}   ·   独立的本地统计工具").Align(HorizontalAlignment.Center));
    }
}
