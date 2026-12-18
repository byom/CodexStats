using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow
{
    Button PinButton(string id, string control, bool compact = false)
    {
        bool pinned = s.Pinned(id);
        string action = pinned ? "取消置顶" : "置顶到实时监控";
        void Toggle() => Change(() => s.TogglePin(id), true, true);
        if (!compact)
            return Button(pinned ? "已置顶" : "置顶", "pin", Toggle, pinned, action).Id(control);
        return Click(Ui.Icon("pin", pinned ? Palette.Blue : Palette.Muted, 16), Toggle, action, false,
            pinned ? Palette.Wash : Brushes.Transparent).Size(29, 29).Align().Tip(action).Id(control);
    }

    TextBlock LiveClock(DateTimeOffset start, int size)
    {
        var clock = T(LiveActivity.Clock(start, DisplayTime), size, Palette.Blue, true)
            .Tip($"本轮开始于 {start.LocalDateTime:yyyy/M/d HH:mm:ss}。按时钟推算，未计入累计执行。");
        clocks.Add((clock, start));
        return clock;
    }

    Control MonitorView()
    {
        var now = DisplayTime;
        var feed = new LiveSnapshot(s, now);
        var stats = feed.Active;
        var heading = Cols("*,auto", H(9, Head("进行中的任务"), Badge(stats.Turns > 0 ? $"{stats.Turns} 轮" : "暂无进行中", stats.Turns > 0 ? Palette.Green : Palette.Muted)),
            Hint("仅合计下方进行中轮次的已记录用量"));
        var summary = V(14, heading);
        if (feed.Earliest is DateTimeOffset earliest)
        {
            Control Cell(string title, Control value, string? note = null) => V(3, Hint(title), value).Tip(note);
            var values = Four(Cell("最长进行时间", LiveClock(earliest, 26).Id("monitor-clock")),
                Cell("已记录 Token", T(stats.Tokens, 25, null, true).Id("monitor-total").Tip(stats.TokenTip)),
                Cell("缓存命中率", T(Format.Rate(stats.Hit), 25, null, true), "缓存读取占全部输入的比例"),
                Cell("API 估算", T(stats.Price, 25, Palette.Amber, true).Id("monitor-price"),
                    "按 API 单价折算，实际消费以账单为准。"));
            summary.Children.Add(values.Margin(-16, 0, -16));
            if (stats.Input + stats.Output > 0) summary.Children.Add(LiveMix(stats));
            if (stats.Measured != stats.Turns || stats.MissingPrice > 0)
            {
                var missing = stats.MissingPrice == 0 ? "" : $"  ·  {Format.Short(stats.Unpriced)} Token 未计价";
                summary.Children.Add(T($"已记录用量 {stats.Measured} / {stats.Turns} 轮{missing}", 12, Palette.Amber)
                    .Tip(stats.MissingPrice > 0 ? $"{stats.Unpriced:N0} Token 未计价" : null));
            }
        }
        else
        {
            summary.Children.Add(Cols("49,*", Glyph("activity", Palette.Blue, 37),
                V(4, T("当前没有检测到进行中的任务", 15, null, true).Id("monitor-idle"),
                    Hint("已结束的任务可在下方查看。置顶后，下一轮开始时会自动更新。"))));
        }
        var list = V(0, Cols("*,auto", Head("最近活动"), Hint($"最近 {LiveSnapshot.RecentLimit} 个会话，另含全部置顶和进行中会话"))
            .Margin(18, 15, 18, 14));
        const string columns = "38,*,81,94,92,97,100,21";
        Control Column(string title) => Num(title, 12, Palette.Muted);
        list.Children.Add(TableHead(Cols(columns, new Border(), Hint("会话 / 最新一轮"), Hint("状态"), Column("本轮耗时"),
            Column("Token"), Column("API 估算"), Column("最后活动"), new Border())));
        for (var i = 0; i < feed.Rows.Length; ++i)
        {
            var item = feed.Rows[i];
            var session = item.Session;
            var turn = item.Turn;
            if (turn.Status == "open") observed.Add((session, turn, item.Running));
            var m = Amount.Sum([item.Activity]);
            if (i > 0) list.Children.Add(Line().Margin(16, 0, 16));
            var title = s.Names.Title(session);
            var suffix = session.Archived ? "  ·  已归档" : "";
            var sub = $"第 {session.Turns.Count} 轮  ·  {Format.Kind(session.Kind)}  ·  {s.Names.Project(session)}{suffix}";
            var caption = V(2, T(title, 14, null, true), Hint(sub)).Margin(0, 0, 12).Tip(title + "\n" + sub);
            var tint = item.Running ? Palette.Green : turn.Status switch
            {
                "interrupted" => Palette.Amber, "open" => Palette.Warn, _ => Palette.Muted
            };
            var state = Badge(item.Status, tint).Tip(item.Running ? "按最近日志活动推断，可能包含等待时间。"
                : turn.Status == "open" ? "未检测到结束记录，暂停推算耗时。" : null);
            var elapsed = item.Running ? LiveClock(turn.Start, 15).Align(HorizontalAlignment.Right)
                : Num((turn.Estimated ? "约 " : "") + m.Duration, 13.5, null, true).Tip(Format.Time(turn.DurationMs, true));
            var seen = item.Observed.LocalDateTime;
            var last = DateOnly.FromDateTime(seen) == s.Today ? seen.ToString("HH:mm:ss") : seen.ToString("M/d HH:mm");
            var fields = Cols("*,81,94,92,97,100,21", caption, state, elapsed, Num(m.Tokens, 13.5, null, true).Tip(m.TokenTip),
                Num(m.Price, 13.5, null, true).Tip(m.MissingPrice > 0 ? $"{m.Unpriced:N0} Token 未计价" : null),
                Num(last, 12.5, Palette.Muted).Tip(seen.ToString("yyyy/M/d HH:mm:ss")), Arrow());
            var open = Click(fields, () => Open(new Row(session, Activity.Of(session).ToArray()), turn.Id),
                title + " · 查看最新一轮").Size(h: 61).Id("monitor-row-" + i);
            list.Children.Add(Cols("38,*", PinButton(session.Id, "monitor-pin-" + i, true), open).Margin(16, 0, 16));
        }
        var help = T($"进行中按最近 {LiveActivity.Minutes} 分钟的日志活动推测。超时或已归档且无结束记录时显示「缺少结束」。实时计时不计入历史耗时，费用为 API 估算。", 12, Palette.Muted, false, true);
        return V(15, Card(summary), Card(list, 0), help);
    }

    static Control LiveMix(Amount stats)
    {
        (string name, long value, IBrush color)[] parts = [
            ("缓存读取", stats.Cached, Palette.Green), ("普通输入", stats.Ordinary, Palette.Blue),
            ("模型输出", stats.Output, Palette.Gold), ("缓存写入", stats.Written, Palette.Purple)];
        var bar = new Grid { Height = 9 };
        var labels = H(22);
        foreach (var (name, value, color) in parts.Where(p => p.value > 0))
        {
            var tip = $"{name}  {value:N0} Token  ·  {Format.Rate(value / (double)(stats.Input + stats.Output))}";
            var part = new Border { Background = color }.Tip(tip);
            Grid.SetColumn(part, bar.ColumnDefinitions.Count);
            bar.ColumnDefinitions.Add(new ColumnDefinition(value, GridUnitType.Star));
            bar.Children.Add(part);
            labels.Children.Add(H(6, Dot(color), Hint(name), T(Format.Short(value), 12.5, null, true)).Tip(tip));
        }
        return V(9, new Border { Child = bar, CornerRadius = new(4), ClipToBounds = true }, labels);
    }
}
