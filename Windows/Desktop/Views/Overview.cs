using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using CodexStats.Core;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow
{
    static TextBlock Head(string title) => T(title, 16, null, true);
    static Control Labelled(string title, string help) => H(7, Head(title), Ui.Icon("circle-help", Palette.Muted, 14).Tip(help)).Tip(help);
    static Control Center(Control inner, Control outside)
    {
        var g = new Grid();
        g.Children.Add(outside);
        g.Children.Add(inner.Align(HorizontalAlignment.Center));
        return g;
    }
    static Control Four(params Control[] cells)
    {
        var children = new List<Control>();
        for (int i = 0; i < cells.Length; i++)
        {
            if (i > 0) children.Add(Line(true).Margin(0, 7, 0, 7));
            children.Add(cells[i].Margin(16, 0, 16));
        }
        return Cols("*,1,*,1,*,1,*", children.ToArray());
    }
    Control Summary(Row? row = null)
    {
        var board = s.Board;
        var m = row?.Stats ?? board.Stats;
        var old = s.Board.Prior;
        bool detail = row != null;
        Control Cell(string title, string icon, string number, IBrush color, double? current, double? prior, Func<PointData, double> point, string help, bool incomplete = false)
        {
            if (detail) return Cols("42,*", Glyph(icon, color, 34), V(3, Hint(title), T(number, 20, null, true).Tip(help))).Tip(help);
            bool showChange = !incomplete && s.Filters.Period != SpanChoice.All && prior > 0 && current != null;
            var ratio = prior > 0 ? current / prior - 1 : null;
            var delta = showChange ? (ratio > 99.99 ? ">9999%" : (ratio > 0 ? "+" : "") + Format.Rate(ratio)) : "";
            var helpText = incomplete ? "计价不全" : s.Filters.Period == SpanChoice.All ? "全部时间" : showChange ? "较上期" : current == null ? "本期无记录" : "上期无记录";
            var spark = new Spark(board.Points.Select(point).ToArray(), color) { Height = 27, MinWidth = 0, MaxWidth = 94, HorizontalAlignment = HorizontalAlignment.Stretch };
            return V(5, H(7, Ui.Icon(icon, color, 17), T(title, 13, Palette.Muted, true)),
                T(number, number.Length > 10 ? 22 : 26, null, true).Tip(help), Cols("auto,*", H(4, T(delta, 11.5, color, true), T(helpText, 11.5, Palette.Muted)).Margin(0, 0, 6), spark)).Tip(help);
        }
        var cells = Four(
            Cell(detail ? "执行耗时" : "累计执行", "clock-3", m.Duration, Palette.Blue, m.Value(Metric.Time), old.Value(Metric.Time), d => d.Stats.Time,
                $"{Format.Time(m.Value(Metric.Time) == null ? null : m.Time, true)}  ·  已计时 {m.Timed:N0} / {m.Turns:N0} 轮，含 {m.Estimated} 轮推算。并行任务分别累加。"),
            Cell(detail ? "任务轮次" : "会话数", "messages-square", (detail ? m.Turns : board.Rows.Length).ToString("N0"), Palette.Purple, board.Rows.Length, board.PriorCount, d => d.Sessions,
                $"{m.Turns:N0} 轮任务，共 {m.Calls:N0} 次工具调用。"),
            Cell("总 Token", "layers", m.Tokens, Palette.Green, m.Value(Metric.Tokens), old.Value(Metric.Tokens), d => d.Stats.Total,
                $"记录总量 {m.Total:N0} Token  ·  已记录 {m.Measured:N0} / {m.Turns:N0} 轮"),
            Cell("API 估算", "dollar-sign", m.Price, Palette.Amber, m.Cost, old.Cost, d => d.Stats.Cost ?? 0,
                $"按 API 单价估算美元费用，计价覆盖 {Format.Rate(m.Coverage)}。不反映实际订阅账单。", m.MissingPrice > 0 || old.MissingPrice > 0));
        var body = V(14, cells);
        if (row != null)
        {
            var start = row.Items.Min(a => a.Local);
            var main = H(9, Ui.Icon("calendar", null, 15), Hint($"{start:yyyy/M/d HH:mm} 起"), Hint($"已计时 {m.Timed} / {m.Turns} 轮"));
            var end = H(12, Hint($"{m.Calls:N0} 次工具调用"), Badge(Format.Kind(row.Session.Kind), Palette.Blue));
            if (row.Session.Archived) end.Children.Add(Badge("已归档", Palette.Muted));
            body.Children.Add(Line().Margin(16, 0, 16));
            body.Children.Add(Cols("*,auto", main, end).Margin(16, 0, 16));
        }
        return Card(body.Margin(0, 16, 0, 14), 0);
    }
    Control TokenMix(Amount m)
    {
        var total = m.Input + m.Output;
        var categories = new[] { "缓存读取", "普通输入", "模型输出" };
        var values = new List<long> { m.Cached, m.Ordinary, m.Output };
        var colors = new List<IBrush> { Palette.Green, Palette.Blue, Palette.Gold };
        if (m.Written > 0) { categories = [.. categories, "缓存写入"]; values.Add(m.Written); colors.Add(Palette.Purple); }
        var fields = V(5);
        for (int i = 0; i < values.Count; i++)
        {
            var caption = H(7, Dot(colors[i]), T(categories[i], 12.5, Palette.Muted));
            fields.Children.Add(Cols("*,69,55", caption, Num(m.Measured == 0 ? "—" : Format.Short(values[i]), 12.5, null, true).Tip(values[i].ToString("N0")),
                Num(Format.Rate(total > 0 ? values[i] / (double)total : null), 12, Palette.Muted)));
        }
        var legend = V(0, T(Format.Rate(m.Hit), 21, null, true).Align(HorizontalAlignment.Center), Hint("缓存命中率").Align(HorizontalAlignment.Center));
        var ring = Center(legend, new Ring(values.Select(n => (double)n).ToArray(), colors.ToArray())).Size(h: values.Count == 4 ? 110 : 126).Align(HorizontalAlignment.Stretch);
        var title = Cols("*,auto", Labelled("Token 构成", "命中率为缓存读取占全部输入的比例。各项占比按输入与输出的合计计算，推理已含在输出中。"), Num(m.Tokens, 13, Palette.Muted, true).Tip(m.TokenTip));
        return Card(Rows("auto,*,auto", title.Size(h: 33), ring.Margin(0, 5, 0, 6), fields));
    }
    Control Charts(Row? row = null)
    {
        bool detail = row != null;
        var board = s.Board;
        var metric = detail ? s.DetailMetric : s.Selected;
        var stats = row?.Stats ?? board.Stats;
        var data = row?.Items.Select(a => new PointData($"#{a.Number}", $"第 {a.Number} 轮  ·  {a.Local:HH:mm}", [a], a.Day, a.Day, null)).ToArray() ?? board.Points;
        var selected = row == null ? -1 : Array.FindIndex(row.Items, a => a.Turn.Id == s.Expanded);
        void Select(int i)
        {
            if (row != null) Expand(row.Items[i], i, true);
            else Rank(span: data[i]);
        }
        var plot = new Plot(data, metric, Select, selected) { Height = 178 };
        Control chart = plot.Id("plot");
        if (stats.Value(metric) == null)
            chart = Box(T(metric == Metric.Cost ? "当前记录没有适用的 API 单价" : "当前记录缺少" + Format.Label(metric) + "数据", 14, Palette.Muted).Align(HorizontalAlignment.Center)).Size(h: 178);
        var title = detail ? "各轮用量" : "用量趋势";
        var heading = Cols("*,auto", Labelled(title, detail ? "点击柱形展开对应轮次。" : "点击柱形筛选对应日期或时段的会话。悬停查看数值。"),
            Segment(metric, m => Change(() => { if (detail) s.DetailMetric = m; else s.Selected = m; }, preserve: true)));
        Control foot;
        if (detail)
        {
            var dataCoverage = $"已计时 {stats.Timed} 轮   ·   有用量 {stats.Measured} 轮";
            foot = Cols("*,auto", Hint(dataCoverage), Hint("点击柱形查看明细"));
        }
        else if (metric == Metric.Time)
        {
            var timeline = Link("时间线", () => Change(s.SetTimeline), "chart-gantt").Id("timeline");
            timeline.IsEnabled = board.Occupied > 0;
            foot = Cols("*,auto,*,auto", H(6, Ui.Icon("square-square", null, 14), Hint("去重用时 " + Format.Time(stats.Timed == 0 ? null : board.Occupied))),
                Hint($"最多 {board.Peak} 轮并行"), new Border(), timeline);
        }
        else if (metric == Metric.Tokens)
            foot = Cols("*,auto", Hint($"有用量 {stats.Measured:N0} / {stats.Turns:N0} 轮"), Hint($"推理 {Format.Short(stats.Reasoning)} Token").Tip($"{stats.Reasoning:N0} Token"));
        else foot = Cols("*,auto", Hint("按 API 公开单价换算，实际费用以账单为准"), Hint($"覆盖 {Format.Rate(stats.Coverage)}"));
        var trend = Card(V(6, heading, chart, foot.Size(h: 27)));
        return Cols("1.92*,15,*", trend, new Border(), TokenMix(stats));
    }
    static Control DataNote(Amount stats)
    {
        var notes = new List<string>();
        if (stats.Timed < stats.Turns) notes.Add($"{stats.Turns - stats.Timed} 轮缺少耗时");
        if (stats.Measured < stats.Turns) notes.Add($"{stats.Turns - stats.Measured} 轮缺少用量");
        if (stats.MissingPrice > 0) notes.Add($"* {Format.Short(stats.Unpriced)} Token 未计价");
        if (stats.Total != stats.Input + stats.Output) notes.Add("记录总数与分项合计不同，沿用原始总数");
        var message = string.Join("  ·  ", notes);
        if (message.Length > 0) message += "  ·  ";
        return T(message + "费用按 API 公开单价估算，实际消费以账单为准。", 12, Palette.Muted, false, true)
            .Tip(stats.MissingPrice > 0 ? $"{stats.Unpriced:N0} Token 未计价" : null);
    }
    static SortKey SortFor(Metric m) => m switch { Metric.Time => SortKey.Duration, Metric.Tokens => SortKey.Tokens, _ => SortKey.Cost };
    Control Home()
    {
        string heading = s.Selected switch { Metric.Time => "耗时最长的会话", Metric.Tokens => "Token 用量最高的会话", _ => "估算费用最高的会话" };
        var rows = s.Board.Rows.OrderByDescending(r => r.Stats.Value(s.Selected)).ThenByDescending(r => r.Last).Take(5).ToArray();
        var toolbar = Cols("*,auto", Head(heading), Link($"全部 {s.Board.Rows.Length} 个会话  →", () => Rank()).Id("all-sessions")).Margin(18, 13, 18, 12);
        return V(15, Summary(), Charts(), SessionTable(rows, toolbar, true), DataNote(s.Board.Stats));
    }
}
