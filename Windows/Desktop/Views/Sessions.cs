using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using CodexStats.Core;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow
{
    const string SessionLayout = "*,54,160,105,105,24";
    const string TurnLayout = "*,78,151,105,105,24";
    Control Pager(int page, int count, Action<int> pick)
    {
        int pages = (count + PageLength - 1) / PageLength;
        var prev = Button("", "chevron-left", () => pick(page - 1), false, "上一页").Id("page-prev");
        var next = Button("", "chevron-right", () => pick(page + 1), false, "下一页").Id("page-next");
        prev.IsEnabled = page > 0; next.IsEnabled = page + 1 < pages;
        return H(11, Hint($"{page * PageLength + 1} – {Math.Min(count, (page + 1) * PageLength)}  /  {count}"), prev, next)
            .Margin(0, 11, 18, 11).Align(HorizontalAlignment.Right);
    }
    static Control Arrow() => Ui.Icon("chevron-right", Palette.Muted, 14).Align(HorizontalAlignment.Right);
    static Control TableHead(Control content) => Box(content, Palette.Subtle, 8, 16, 8);
    static Control BarCell(Amount stat, double max)
    {
        double part = max > 0 ? stat.Time / max : 0;
        return Cols("*,94", Meter(part, Palette.Blue).Margin(13, 0, 4).Align(HorizontalAlignment.Stretch),
            Num(stat.Duration, 13.5, null, true).Tip(Format.Time(stat.Timed == 0 ? null : stat.Time, true)));
    }
    Control SessionTable(Row[] rows, Control toolbar, bool top)
    {
        var key = top ? SortFor(s.Selected) : s.Order;
        Control Sort(string text, SortKey sort, bool left = false)
        {
            bool active = sort == key;
            string label = text + (active ? (top || s.Descending ? " ↓" : " ↑") : "");
            var t = T(label, 12, active ? Palette.Blue : Palette.Muted, active);
            if (!left) t.TextAlignment = TextAlignment.Right;
            if (top) return t;
            return Click(t, () => Change(() => s.Sort(sort)), text).Id("sort-" + sort);
        }
        var header = TableHead(Cols(SessionLayout, Sort("会话 / 项目", SortKey.Last, true), Sort("轮次", SortKey.Rounds),
            Sort("执行耗时", SortKey.Duration), Sort("Token", SortKey.Tokens), Sort("API 估算", SortKey.Cost), new Border()));
        var table = V(0, toolbar, header);
        if (rows.Length == 0)
        {
            table.Children.Add(Hint("没有与搜索内容匹配的会话。").Align(HorizontalAlignment.Center).Margin(0, 40, 0, 40));
            return Card(table, 0);
        }
        double max = rows.Max(r => r.Stats.Time);
        int start = top ? 0 : s.PageIndex * PageLength;
        foreach (var (r, i) in rows.Skip(start).Take(PageLength).Select((r, i) => (r, i)))
        {
            if (i != 0) table.Children.Add(Line().Margin(16, 0, 16));
            var name = s.Names.Title(r.Session);
            string sub = $"{s.Names.Project(r.Session)}  ·  {r.Last.LocalDateTime:M/d HH:mm}";
            if (!top) sub += "  ·  " + string.Join(" / ", r.Models);
            if (r.Session.Archived) sub += "  ·  已归档";
            Control mark = top ? T($"{i + 1:00}", 13, i == 0 ? Palette.Blue : Palette.Muted, true) : Glyph(r.Session.Archived ? "archive" : "message-square", Palette.Blue, 30);
            var info = Cols(top ? "32,*" : "42,*", mark, V(2, T(name, 14, null, true), Hint(sub))).Tip(name + "\n" + sub);
            var cells = Cols(SessionLayout, info, Num(r.Stats.Turns.ToString(), 13.5), BarCell(r.Stats, max),
                Num(r.Stats.Tokens, 13.5, null, true).Tip(r.Stats.TokenTip), Num(r.Stats.Price, 13.5, null, true), Arrow());
            var line = Click(cells.Margin(16, 0, 16), () => Open(r), name).Size(h: 59).Id("session-" + i);
            table.Children.Add(line);
        }
        if (rows.Length > PageLength) table.Children.Add(Pager(s.PageIndex, rows.Length, p => Change(() => s.PageIndex = p)));
        return Card(table, 0);
    }
    Control Sessions()
    {
        var container = V(14);
        var field = search = new TextBox
        {
            Text = s.Search,
            Watermark = "搜索会话、项目或模型",
            FontSize = 13.5,
            CornerRadius = new(8),
            Background = Palette.Panel,
            BorderBrush = Palette.Rule,
            MinHeight = 35,
            VerticalContentAlignment = VerticalAlignment.Center,
            MaxLength = 300,
            InnerLeftContent = Ui.Icon("search", null, 16).Margin(10, 0, 2)
        }.Id("search");
        var export = Button("导出 CSV", "download", () => _ = Export(), false, "导出当前搜索结果  Ctrl+E").Id("export-sessions");
        var controls = H(10);
        if (s.Filters.Hour is HourSlot time)
            controls.Children.Add(Button(time.Caption, "x", () => Change(() => { s.Filters.Hour = null; s.Recalculate(); }), true, "取消小时筛选").Id("clear-hour"));
        IEnumerable<(string, bool, Action)> Options()
        {
            yield return ("全部模型", s.Filters.Model == null, () => Filter(null));
            foreach (var model in s.Board.ModelKeys) yield return (model, model == s.Filters.Model, () => Filter(model));
        }
        void Filter(string? name) => Change(() => { s.Filters.Model = name; s.Recalculate(); });
        controls.Children.Add(Menu(s.Filters.Model ?? "全部模型", null, Options(), 135).Id("model"));
        controls.Children.Add(export);
        container.Children.Add(Cols("*,auto", field.Margin(0, 0, 14), controls));
        var holder = new Border();
        var notes = new Border();
        void UpdateTable()
        {
            var rows = s.Sessions();
            s.PageIndex = Math.Min(s.PageIndex, Math.Max(0, rows.Length - 1) / PageLength);
            export.IsEnabled = rows.Length > 0;
            var amount = Amount.Sum(rows.SelectMany(r => r.Items));
            notes.Child = rows.Length == 0 ? null : DataNote(amount);
            var summary = Hint($"{amount.Turns:N0} 轮  ·  {amount.Duration}  ·  {amount.Tokens} Token  ·  {amount.Price}").Tip(amount.TokenTip);
            summary.TextAlignment = TextAlignment.Right;
            var strip = Cols("auto,*", Head($"共 {rows.Length:N0} 个会话"), summary).Margin(16, 15, 16, 15);
            holder.Child = SessionTable(rows, strip, false);
        }
        field.TextChanged += (_, _) =>
        {
            if (search != field || s.Page != Screen.Sessions || s.Search == field.Text) return;
            s.Search = field.Text ?? ""; s.PageIndex = 0; UpdateTable();
        };
        refreshSessions = UpdateTable;
        UpdateTable();
        container.Children.Add(holder);
        if (s.Filters.Model != null)
            container.Children.Add(Hint("按模型筛选时，Token 与费用仅统计所选模型，耗时包含涉及这个模型的整轮任务。"));
        container.Children.Add(notes);
        return container;
    }

    Control? expandedPanel, turnTable;
    void RevealTurn()
    {
        var current = expandedPanel;
        Dispatcher.UIThread.Post(() =>
        {
            if (!closed && s.Page == Screen.Detail && current != null && current == expandedPanel) current.BringIntoView();
        }, DispatcherPriority.Loaded);
    }
    void Expand(Activity a, int order, bool force)
    {
        s.Expanded = force || s.Expanded != a.Turn.Id ? a.Turn.Id : null;
        turnsPage = order / PageLength;
        Draw(true);
        if (s.Expanded != null) RevealTurn();
    }
    Control Detail()
    {
        var row = s.Detail();
        if (row == null) return NoMatches();
        expandedPanel = null;
        var list = V(0);
        var filters = s.Monitoring ? null : s.Board.Rows.FirstOrDefault(r => r.Session.Id == row.Session.Id);
        bool subset = filters != null && (filters.Items.Length != row.Session.Turns.Count || filters.Items.Any(a => a.Usage.Count != a.Turn.Buckets.Count));
        var right = H(12);
        if (subset)
        {
            void Switch()
            {
                s.Full = !s.Full; s.Expanded = null; turnsPage = 0; Draw();
            }
            right.Children.Add(Button(s.Full ? "仅看筛选结果" : "完整会话", "filter", Switch, true).Id("toggle-full"));
        }
        right.Children.Add(H(6, Ui.Icon(s.Names.Mask ? "eye-off" : "clock-3", null, 14), Hint(s.Names.Mask ? "摘要已隐藏" : $"{row.Items.Length} 轮任务")));
        list.Children.Add(Cols("*,auto", H(8, Head("逐轮明细"), Hint(subset ? s.Full ? "全部轮次" : "筛选范围内" : "")), right).Margin(16, 13, 16, 13));
        list.Children.Add(TableHead(Cols(TurnLayout, Hint("轮次 / 提问摘要"), Hint("状态"), Num("执行耗时", 12, Palette.Muted),
            Num("Token", 12, Palette.Muted), Num("API 估算", 12, Palette.Muted), new Border())));
        double max = row.Items.Max(a => a.Turn.DurationMs ?? 0);
        if (s.Expanded != null)
        {
            int selected = Array.FindIndex(row.Items, a => a.Turn.Id == s.Expanded);
            if (selected >= 0) turnsPage = selected / PageLength;
        }
        turnsPage = Math.Clamp(turnsPage, 0, (row.Items.Length - 1) / PageLength);
        int start = turnsPage * PageLength;
        foreach (var (a, i) in row.Items.Select((a, i) => (a, i)).Skip(start).Take(PageLength))
        {
            if (i > start) list.Children.Add(Line().Margin(16, 0, 16));
            var t = a.Turn;
            string title = !s.Names.Mask && s.Labels.TryGetValue(t.Id, out var text) ? text : $"第 {a.Number} 轮任务";
            string desc = $"{a.Local:M/d HH:mm:ss}  ·  {string.Join(" / ", a.Models)}";
            if (t.Estimated) desc += "  ·  推算";
            var left = Cols("47,*", T("#" + a.Number, 13, Palette.Blue, true), V(2, T(title, 14, null, true), Hint(desc))).Tip(title + "\n" + desc);
            var live = LiveActivity.Active(row.Session, t, DisplayTime);
            if (t.Status == "open") observed.Add((row.Session, t, live));
            var badge = Badge(live ? "进行中" : t.Status == "open" ? "缺少结束" : Format.State(t.Status),
                live ? Palette.Blue : t.Status switch { "completed" => Palette.Green, "interrupted" => Palette.Amber, _ => Palette.Muted });
            bool active = s.Expanded == t.Id;
            var stats = Amount.Sum([a]);
            var elapsed = live ? LiveClock(t.Start, 14).Align(HorizontalAlignment.Right) : BarCell(stats, max);
            var line = Cols(TurnLayout, left, badge, elapsed, Num(stats.Tokens, 13.5, null, true).Tip(stats.TokenTip), Num(stats.Price, 13.5, null, true),
                Ui.Icon(active ? "chevron-down" : "chevron-right", null, 15).Align(HorizontalAlignment.Right));
            var button = Click(line.Margin(16, 0, 16), () => Expand(a, i, false), title, true, active ? Palette.Wash : Brushes.Transparent)
                .Size(h: 60).Id("turn-" + i);
            if (active)
            {
                expandedPanel = V(0, button, TurnBreakdown(a, stats));
                list.Children.Add(expandedPanel);
            }
            else list.Children.Add(button);
        }
        if (row.Items.Length > PageLength) list.Children.Add(Pager(turnsPage, row.Items.Length, p =>
        {
            turnsPage = p; s.Expanded = null; Draw(true);
            Dispatcher.UIThread.Post(() => { if (!closed) turnTable?.BringIntoView(new Rect(0, 0, 10, 68)); }, DispatcherPriority.Loaded);
        }));
        turnTable = Card(list, 0).Id("turn-table");
        return V(15, Summary(row), Charts(row), turnTable, DataNote(row.Stats));
    }
    static Control Field(string title, string value, IBrush? color = null, string? tip = null) => V(4, Hint(title), T(value, 14, color, true).Tip(tip ?? value));
    static Control TurnBreakdown(Activity a, Amount stats)
    {
        var t = a.Turn;
        string Count(long n) => stats.Measured == 0 ? "—" : Format.Count(n);
        Control Tokens(string name, long n) => Field(name, Count(n), tip: stats.Measured == 0 ? "用量缺失" : $"{n:N0} Token");
        var price = stats.Cost is double usd ? (usd >= 1e8 ? Format.Money(usd) : "$" + usd.ToString("N6")) + (stats.MissingPrice > 0 ? "*" : "") : "—";
        var times = t.End is DateTimeOffset time ? $"{time.LocalDateTime:M/d HH:mm:ss}" : "—";
        var details = V(13,
            Cols("*,*,*,*", Field("模型", string.Join(" / ", a.Models)), Field("推理强度", t.Effort ?? "—"),
                Field("首 Token 等待", Format.Time(t.FirstTokenMs, true)), Field("工具调用", $"{t.Calls} 次")),
            Cols("*,*,*,*", Tokens("普通输入", stats.Ordinary), Tokens("缓存读取", stats.Cached),
                Tokens("模型输出", stats.Output), Tokens("推理 Token", stats.Reasoning)),
            Cols("*,*,*,*", Field("结束时间", times), Field(t.Estimated ? "推算耗时" : "记录耗时", Format.Time(t.DurationMs, true)),
                Tokens("总 Token", stats.Total), Field("API 估算 (USD)", price, tip: stats.Cost is double precise ? "$" + precise.ToString("N6") : null)));
        if (a.Usage.Count > 0)
        {
            string tier = string.Join(" / ", a.Usage.Select(b => b.Tier).Distinct());
            var requests = t.IsFallback ? $"{stats.Fallback} 次快照差量" : $"{stats.Requests} 次模型请求";
            string extra = stats.MissingPrice > 0 ? $"   ·   {Count(stats.Unpriced)} Token 未计价" : "";
            details.Children.Add(T($"{tier}   ·   {requests}   ·   长上下文 {a.Usage.Where(b => b.LongContext).Sum(b => b.Requests)} 次   ·   缓存写入 {Count(stats.Written)} Token{extra}", 12, Palette.Muted, false, true)
                .Tip($"缓存写入 {stats.Written:N0} Token" + (stats.MissingPrice > 0 ? $"  ·  未计价 {stats.Unpriced:N0} Token" : "")));
        }
        else details.Children.Add(Hint("本轮尚无可用的用量记录。"));
        return Box(details, Palette.Subtle, 10, 20, 15);
    }
}
