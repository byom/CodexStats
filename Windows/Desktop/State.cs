using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using CodexStats.Core;
[assembly: InternalsVisibleTo("CodexStats.DesktopTests")]

namespace CodexStats.Desktop;

internal sealed class Preferences
{
    public string? CustomRoot { get; set; }
    public bool Mask { get; set; }
    public bool IncludeArchives { get; set; } = true;
    public SourceScope Scope { get; set; }
    public SpanChoice Period { get; set; } = SpanChoice.Week;
    public string Theme { get; set; } = "system";
    public bool AutoRefresh { get; set; } = true;
    // SHA-256 of the normalized source and session ID; no title, prompt or plaintext ID.
    public HashSet<string> Pins { get; set; } = [];

    public static string DefaultRoot()
    {
        var configured = Environment.GetEnvironmentVariable("CODEX_HOME");
        var profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (!string.IsNullOrWhiteSpace(configured))
        {
            try
            {
                var clean = Environment.ExpandEnvironmentVariables(configured.Trim().Trim('"'));
                if (clean.StartsWith("~/") || clean.StartsWith("~\\")) clean = Path.Combine(profile, clean[2..]);
                return Path.GetFullPath(clean);
            }
            catch (ArgumentException) { }
            catch (NotSupportedException) { }
        }
        return Path.Combine(profile, ".codex");
    }
    public static string Normalize(string location)
    {
        var path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(location));
        var name = Path.GetFileName(path).ToLowerInvariant();
        if (name is "sessions" or "archived_sessions") return Path.GetDirectoryName(path) ?? path;
        if (!Directory.Exists(Path.Combine(path, "sessions")) &&
           !Directory.Exists(Path.Combine(path, "archived_sessions")) &&
           Directory.Exists(Path.Combine(path, ".codex"))) return Path.Combine(path, ".codex");
        return path;
    }
    public static string LocalDir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CodexStats");
    public static Preferences Read(string? folder = null)
    {
        try
        {
            var p = JsonSerializer.Deserialize<Preferences>(File.ReadAllText(Path.Combine(folder ?? LocalDir, "preferences.json")));
            if (p != null && Enum.IsDefined(p.Scope) && Enum.IsDefined(p.Period) && p.Theme is "system" or "dark" or "light")
            {
                if (p.CustomRoot != null && !Path.IsPathFullyQualified(p.CustomRoot)) p.CustomRoot = null;
                p.Pins ??= [];
                return p;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException) { }
        return new();
    }
    public void Save(string? folder = null)
    {
        folder ??= LocalDir;
        Directory.CreateDirectory(folder);
        var location = Path.Combine(folder, "preferences.json");
        var tmp = location + "." + Environment.ProcessId + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this), Encoding.UTF8);
        File.Move(tmp, location, true);
    }
}

internal sealed class State
{
    public readonly Preferences Preferences;
    public Filters Filters { get; private set; }
    Filters localFilters;
    public readonly string CacheDirectory;
    public readonly string DefaultDirectory;
    public readonly Names Names = new();
    public Screen Page = Screen.Home, Origin = Screen.Home;
    public Screen TimelineOrigin = Screen.Home;
    public Metric Selected = Metric.Time, DetailMetric = Metric.Time;
    public string Search = "";
    public bool Full, Descending = true;
    public string? SelectedId, Expanded;
    public bool Busy;
    public string? Notice;
    public bool Alert;
    public int PageIndex, TimelineIndex;
    public readonly DateOnly? Fixed;
    readonly Func<DateTimeOffset> clock;
    public DateTimeOffset Now => clock();
    public DateOnly Today => Fixed ?? DateOnly.FromDateTime(Now.LocalDateTime);
    public DateTimeOffset DisplayTime => PausedAt ?? Now;
    public DateTimeOffset? PausedAt { get; private set; }
    public bool Monitoring => Page == Screen.Monitor || (Page == Screen.Detail && Origin == Screen.Monitor);
    readonly Dictionary<string,string> pinKeys = [];
    Row? whole;
    public SortKey Order = SortKey.Last;
    public DateTimeOffset? LastScan;
    public Dictionary<string, string> Labels = [];
    public ScanResult? Result;
    public Board Board;
    public SortedDictionary<DateOnly, List<Interval>> Timeline = [];
    public State(Preferences settings, DateOnly? today = null, string? cacheDirectory = null, string? defaultDirectory = null,
        Func<DateTimeOffset>? time = null)
    {
        Preferences = settings;
        clock = time ?? (() => DateTimeOffset.Now);
        if (!settings.AutoRefresh) PausedAt = Now;
        Names.Mask = settings.Mask;
        Fixed = today;
        CacheDirectory = cacheDirectory ?? Preferences.LocalDir;
        DefaultDirectory = defaultDirectory ?? Preferences.DefaultRoot();
        localFilters = new() { Period = settings.Period == SpanChoice.Custom ? SpanChoice.Week : settings.Period, Archive = settings.IncludeArchives, Scope = settings.Scope };
        Filters = settings.CustomRoot == null ? localFilters : new Filters { Period = SpanChoice.All };
        Board = new([], Filters, Today);
    }
    public string Source => Preferences.CustomRoot ?? DefaultDirectory;
    public void ToggleRefresh()
    {
        Preferences.AutoRefresh = !Preferences.AutoRefresh;
        PausedAt = Preferences.AutoRefresh ? null : Now;
    }
    string PinKey(string id)
    {
        if (pinKeys.TryGetValue(id, out var key)) return key;
        var source = Path.TrimEndingDirectorySeparator(Source);
        if (OperatingSystem.IsWindows()) source = source.ToUpperInvariant();
        return pinKeys[id] = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(source + "\0" + id)));
    }
    public bool Pinned(string id) => Preferences.Pins.Count > 0 && Preferences.Pins.Contains(PinKey(id));
    public void TogglePin(string id)
    {
        var key = PinKey(id);
        if (!Preferences.Pins.Remove(key)) Preferences.Pins.Add(key);
    }
    public void ChangeRoot(string? root)
    {
        ResetSelection();
        if (Preferences.CustomRoot == null) localFilters = Filters;
        Preferences.CustomRoot = root;
        Result = null; LastScan = null;
        Names.Clear(); pinKeys.Clear(); Timeline = []; TimelineIndex = 0;
        Filters = root == null ? localFilters : new Filters { Period = SpanChoice.All };
        Order = SortKey.Last; Descending = true;
        Navigate(Screen.Home);
    }
    public void Accept(ScanResult data, Board? prepared = null)
    {
        if (Result == null && Preferences.CustomRoot != null && !data.Sessions.Any(a => a.Kind is "user" or "delegated" && a.Turns.Count > 0))
        {
            Filters.Scope = SourceScope.Everything;
            prepared = null;
        }
        Result = data; LastScan = Now; whole = null;
        if (!Preferences.AutoRefresh) PausedAt = LastScan;
        Names.Update(data.Sessions);
        Install(prepared ?? new(data.Sessions, Filters, Today));
    }
    public void Recalculate()
    {
        PageIndex = 0;
        Install(new(Result?.Sessions ?? [], Filters, Today));
    }
    public void UpdateCalendar(Board board) => Install(board);
    void Install(Board board)
    {
        Board = board;
        if (SelectedId != null)
        {
            var selected = Detail();
            if (selected == null) Back();
            else if (Expanded != null && !selected.Items.Any(a => a.Turn.Id == Expanded)) Expanded = null;
        }
        else if (Page == Screen.Timeline) UpdateTimeline(true);
    }
    public Row[] Sessions()
    {
        var rows = Board.Rows.AsEnumerable();
        var q = Search.Trim();
        if (q.Length > 0) rows = rows.Where(r => Names.Title(r.Session).Contains(q, StringComparison.OrdinalIgnoreCase) ||
            Names.Project(r.Session).Contains(q, StringComparison.OrdinalIgnoreCase) ||
            r.Models.Any(m => m.Contains(q, StringComparison.OrdinalIgnoreCase)));
        var knownFirst = rows.OrderBy(r => r.By(Order) == null);
        return (Descending ? knownFirst.ThenByDescending(r => r.By(Order)) : knownFirst.ThenBy(r => r.By(Order)))
            .ThenByDescending(r => r.Last).ToArray();
    }
    public void Sort(SortKey key)
    {
        Descending = key != Order || !Descending;
        Order = key; PageIndex = 0;
    }
    public void ResetSelection()
    {
        SelectedId = null; Expanded = null; Full = false; whole = null; Labels.Clear();
    }
    void SelectPage(Screen page)
    {
        ResetSelection(); Notice = null; Page = page; Search = ""; PageIndex = 0;
        if (page == Screen.Monitor) return;
        Filters.Hour = null;
        if (Page != Screen.Sessions) Filters.Model = null;
    }
    public void Navigate(Screen page)
    {
        var before = Filters with { };
        SelectPage(page);
        if (before != Filters || Result == null) Recalculate();
    }
    public void Rank(string? project = null, string? model = null, PointData? span = null)
    {
        SelectPage(Screen.Sessions);
        if (project != null) Filters.Project = project;
        Filters.Model = model;
        if (span != null) Filters.Drill(span);
        Order = Selected switch { Metric.Time => SortKey.Duration, Metric.Tokens => SortKey.Tokens, _ => SortKey.Cost };
        Descending = true; Recalculate();
    }
    public void Open(Row row, string? turn = null)
    {
        ResetSelection(); SelectedId = row.Session.Id; Expanded = turn;
        Origin = Page; Page = Screen.Detail; Notice = null;
        if (Origin == Screen.Monitor) { Full = true; whole = row; }
        DetailMetric = Order switch { SortKey.Cost when Origin == Screen.Sessions => Metric.Cost, SortKey.Tokens when Origin == Screen.Sessions => Metric.Tokens, _ => Selected };
    }
    public Row? Detail()
    {
        if (SelectedId == null) return null;
        if (Full)
        {
            if (whole != null) return whole;
            var session = Result?.Sessions.FirstOrDefault(x => x.Id == SelectedId && x.Turns.Count > 0);
            return session == null ? null : whole = new Row(session, Activity.Of(session).ToArray());
        }
        var match = Board.Rows.FirstOrDefault(r => r.Session.Id == SelectedId);
        return match;
    }
    public void Back()
    {
        if (Page == Screen.Detail) { ResetSelection(); Page = Origin; if (Page == Screen.Timeline) UpdateTimeline(true); }
        else if (Page == Screen.Timeline) Page = TimelineOrigin;
        else Navigate(Screen.Home);
        Notice = null;
    }
    public void SetTimeline()
    {
        if (Page != Screen.Timeline) TimelineOrigin = Page;
        Page = Screen.Timeline;
        UpdateTimeline(false);
    }
    private void UpdateTimeline(bool preserveDay)
    {
        DateOnly? day = preserveDay && TimelineIndex >= 0 && TimelineIndex < Timeline.Count ? Timeline.Keys.ElementAt(TimelineIndex) : null;
        Timeline = Interval.Days(Board.Visible);
        TimelineIndex = 0;
        if (Timeline.Count == 0) return;
        var target = day is DateOnly selected ? Timeline.Keys.MinBy(d => Math.Abs(d.DayNumber - selected.DayNumber)) :
            Timeline.MaxBy(k => k.Value.Sum(i => i.Length)).Key;
        TimelineIndex = Timeline.Keys.ToList().IndexOf(target);
    }
    public void SetDate(SpanChoice p)
    {
        Filters.Hour = null; Filters.Period = p;
        if (Preferences.CustomRoot == null) Preferences.Period = p == SpanChoice.Custom ? SpanChoice.Week : p;
        Recalculate();
    }
    public void TogglePrivacy()
    {
        PageIndex = 0;
        Names.Mask = !Names.Mask; Preferences.Mask = Names.Mask; Search = ""; Labels.Clear();
    }
    public void SetScope(SourceScope scope)
    {
        Filters.Scope = scope;
        if (Preferences.CustomRoot == null) Preferences.Scope = scope;
        Filters.Model = null; Filters.Project = null;
        Recalculate();
    }
    public void SetArchive(bool show)
    {
        Filters.Archive = show;
        if (Preferences.CustomRoot == null) Preferences.IncludeArchives = show;
        Recalculate();
    }
    public void ShowAll()
    {
        Search = ""; Filters.Model = Filters.Project = null; Filters.Hour = null;
        Filters.Archive = true;
        Filters.Scope = SourceScope.Everything;
        if (Preferences.CustomRoot == null) { Preferences.IncludeArchives = true; Preferences.Scope = SourceScope.Everything; }
        SetDate(SpanChoice.All);
    }
    public string Title => Page switch
    {
        Screen.Monitor => "实时监控",
        Screen.Sessions => "会话记录",
        Screen.Projects => "项目统计",
        Screen.Models => "模型用量",
        Screen.Settings => "数据与计价",
        Screen.Timeline => "执行时间线",
        Screen.Detail => "逐轮明细",
        _ => "用量概览"
    };
}

internal static class Csv
{
    const string Metrics = "轮次,已计时轮次,耗时毫秒,有用量轮次,输入含缓存,缓存输入,写入,输出,推理,总 Token,未计价 Token,API 估算 USD";
    static string[] Values(Amount m)
    {
        string Count(long value) => m.Measured == 0 ? "" : value.ToString(CultureInfo.InvariantCulture);
        return [m.Turns.ToString(),m.Timed.ToString(),m.Timed==0?"":m.Time.ToString(),m.Measured.ToString(),
            Count(m.Input),Count(m.Cached),Count(m.Written),Count(m.Output),Count(m.Reasoning),Count(m.Total),Count(m.Unpriced),
            m.Cost?.ToString("0.00000000",CultureInfo.InvariantCulture)??""];
    }
    internal static async Task WriteAsync(Stream stream, string text)
    {
        if (stream.CanSeek) { stream.Position = 0; stream.SetLength(0); }
        await using var writer = new StreamWriter(stream, new UTF8Encoding(true), leaveOpen: true);
        await writer.WriteAsync(text);
    }
    public static string Render(State state)
    {
        var lines = new List<string>();
        if (state.Page == Screen.Detail && state.Detail() is Row row)
        {
            lines.Add("序号,开始时间,结束时间,状态,模型,推理强度,首 Token 毫秒,工具调用,时间来源," + Metrics);
            foreach (var a in row.Items)
            {
                var t = a.Turn;
                string[] detail = [a.Number.ToString(),a.Local.ToString("yyyy-MM-dd HH:mm:ss"),t.End?.LocalDateTime.ToString("yyyy-MM-dd HH:mm:ss")??"",
                    Format.State(t.Status),string.Join(" / ",a.Models),t.Effort??"",t.FirstTokenMs?.ToString()??"",t.Calls.ToString(),
                    t.DurationMs==null?"":t.Estimated?"推算":"日志"];
                lines.Add(Format.CsvLine(detail.Concat(Values(Amount.Sum([a])))));
            }
        }
        else
        {
            lines.Add("会话,项目,会话类型,归档,最近一轮,模型," + Metrics);
            foreach (var session in state.Sessions())
            {
                var s = session.Session;
                string[] cells = [state.Names.Title(s),state.Names.Mask?state.Names.Project(s):s.Directory,
                    Format.Kind(s.Kind),s.Archived?"是":"否",session.Last.LocalDateTime.ToString("yyyy-MM-dd HH:mm:ss"),string.Join(" / ",session.Models)];
                lines.Add(Format.CsvLine(cells.Concat(Values(session.Stats))));
            }
        }
        return string.Join("\r\n", lines) + "\r\n";
    }
}
