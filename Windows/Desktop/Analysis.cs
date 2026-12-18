using CodexStats.Core;
using System.Globalization;

namespace CodexStats.Desktop;

internal enum Screen { Home, Sessions, Projects, Models, Settings, Detail, Timeline, Monitor }
internal enum Metric { Time, Tokens, Cost }
internal enum SpanChoice { Today, Yesterday, Week, Month, All, Custom }
internal enum SourceScope { Main, Child, Everything }
internal enum SortKey { Last, Rounds, Duration, Tokens, Cost }

internal static class Format
{
    internal static string Short(double number, int decimals = 2)
    {
        var magnitude = Math.Abs(number);
        if (magnitude >= 100_000_000)
            return Math.Round((decimal)number / 100_000_000m, 2, MidpointRounding.AwayFromZero)
                .ToString("0.##", CultureInfo.InvariantCulture) + "亿";
        var (div, unit) = magnitude switch
        {
            >= 1e6 => (1e6, "M"),
            >= 1e3 => (1e3, "K"),
            _ => (1d, "")
        };
        if (unit == "M" && Math.Round(magnitude / div, decimals, MidpointRounding.AwayFromZero) >= 100)
            return number < 0 ? ">-1亿" : "<1亿";
        return (number / div).ToString("0." + new string('#', decimals), CultureInfo.InvariantCulture) + unit;
    }
    internal static string Bytes(long size) => size switch
    {
        >= 1_000_000_000_000 => $"{size / 1e12:0.##} TB",
        >= 1_000_000_000 => $"{size / 1e9:0.##} GB",
        >= 1_000_000 => $"{size / 1e6:0.##} MB",
        >= 1_000 => $"{size / 1e3:0.##} KB",
        _ => $"{size} B"
    };
    internal static string Money(double? n) => n switch
    {
        null => "—", > 0 and < .005 => "<$0.01", >= 100_000_000 => "$" + Short(n.Value),
        _ => "$" + n.Value.ToString("N2", CultureInfo.InvariantCulture)
    };
    internal static string Count(long n) => n >= 100_000_000 ? Short(n) : n.ToString("N0", CultureInfo.InvariantCulture);
    internal static string Rate(double? n) => n is null ? "—" : (n * 100)?.ToString("0.#", CultureInfo.InvariantCulture) + "%";
    internal static string Time(long? ms, bool exact = false)
    {
        if (!ms.HasValue) return "—";
        var seconds = (long)Math.Round(ms.Value / 1000d);
        if (ms is > 0 and < 1000) return exact ? $"{ms} ms" : "<1 秒";
        if (seconds >= 3600) return $"{seconds / 3600}时 {seconds % 3600 / 60}分" + (exact ? $" {seconds % 60}秒" : "");
        if (seconds >= 60) return $"{seconds / 60}分 {seconds % 60}秒";
        return exact ? $"{ms / 1000d:0.##} 秒" : $"{seconds}秒";
    }
    internal static string Label(Metric m) => m switch { Metric.Time => "耗时", Metric.Tokens => "Token", _ => "费用" };
    internal static string Axis(Metric m, double x)
    {
        if (x == 0) return "0";
        if (m == Metric.Cost) return x < .001 ? "<$0.001" : "$" + Short(x, x < 1 ? 3 : 1);
        if (m == Metric.Tokens) return Short(x, 1);
        return x switch { >= 3600000 => $"{x / 3600000:0.##}h", >= 60000 => $"{x / 60000:0.##}m", >= 1000 => $"{x / 1000:0.#}s", _ => $"{x:0}ms" };
    }
    internal static string Kind(string k) => k switch { "delegated" => "委派会话", "review" => "自动审查", "child" => "子任务", _ => "用户会话" };
    internal static string State(string s) => s switch { "completed" => "已完成", "interrupted" => "已中断", _ => "未结束" };
    internal static string PathLabel(string value) => LogIndex.NormalizeDirectory(value);
    internal static bool IsWindowsPath(string s) => LogIndex.IsWindowsPath(s);
    internal static string PathKey(string path) => LogIndex.DirectoryKey(path);
    internal static string CsvField(string? value)
    {
        var s = value ?? "";
        var start = s.AsSpan().TrimStart();
        if (start.Length > 0 && "=+-@".Contains(start[0])) s = "'" + s;
        return "\"" + s.Replace("\"", "\"\"") + "\"";
    }
    internal static string CsvLine(IEnumerable<string> cells) => string.Join(',', cells.Select(CsvField));
}

internal sealed class Amount
{
    public int Turns, Timed, Measured, Calls, Estimated, Requests, Fallback, MissingPrice;
    public long Time, Input, Cached, Written, Output, Reasoning, Total, Unpriced;
    public long Ordinary => Input - Cached - Written;
    public double Dollars;
    bool hasPrice;
    public double? Cost => Measured > 0 && hasPrice ? Dollars : null;
    public double? Hit => Input > 0 ? Cached / (double)Input : null;
    public double? Coverage => Total > 0 ? 1 - Unpriced / (double)Total : null;
    public string Price => Format.Money(Cost) + (MissingPrice > 0 && Cost != null ? "*" : "");
    public string Duration => Format.Time(Timed == 0 ? null : Time);
    public string Tokens => Measured == 0 ? "—" : Format.Short(Total);
    public string TokenTip => Measured == 0 ? "用量缺失" : $"{Total:N0} Token";
    public string Display(Metric m) => m == Metric.Time ? Duration : m == Metric.Tokens ? Tokens : Price;
    public double? Value(Metric m) => m switch
    {
        Metric.Time => Timed > 0 ? Time : null,
        Metric.Tokens => Measured > 0 ? Total : null,
        _ => Cost
    };
    public static Amount Sum(IEnumerable<Activity> rows)
    {
        var sum = new Amount();
        foreach (var r in rows) sum.Add(r);
        return sum;
    }
    public void Add(Activity a)
    {
        var t = a.Turn;
        Turns++; Calls += t.Calls;
        if (t.DurationMs is long ms) { Timed++; Time += ms; if (t.Estimated) Estimated++; }
        if (a.Usage.Count > 0) Measured++;
        foreach (var u in a.Usage)
        {
            if (t.IsFallback) Fallback += u.Requests; else Requests += u.Requests;
            Input += u.Input; Cached += u.Cached; Output += u.Output; Written += u.Written;
            Reasoning += u.Reasoning; Total += u.Total;
            if (u.CostUsd is double price) { Dollars += price; hasPrice = true; }
            else { Unpriced += u.Total; MissingPrice++; }
        }
    }
}

internal sealed record Activity(Session Session, Turn Turn, int Number, IReadOnlyList<Bucket> Usage)
{
    public IEnumerable<string> Models => Usage.Count switch
    {
        0 => [Turn.Model],
        1 => [Usage[0].Model],
        _ => Usage.Select(b => b.Model).Distinct()
    };
    public IEnumerable<Activity> ForModel(string? filter)
    {
        if (filter == null) { yield return this; yield break; }
        if (Usage.Count <= 1)
        {
            if ((Usage.Count == 0 ? Turn.Model : Usage[0].Model) == filter) yield return this;
            yield break;
        }
        if (!Usage.Any(b => b.Model == filter)) yield break;
        yield return this with { Usage = Usage.Where(b => b.Model == filter).ToArray() };
    }
    public DateTime Local { get; } = Turn.Start.LocalDateTime;
    public DateOnly Day => DateOnly.FromDateTime(Local);
    public static IEnumerable<Activity> Of(Session s) => s.Turns.Select((t, i) => new Activity(s, t, i + 1, t.Buckets));
}

internal sealed record Row(Session Session, Activity[] Items)
{
    public Amount Stats { get; } = Amount.Sum(Items);
    public DateTimeOffset Last { get; } = Items.Max(i => i.Turn.Start);
    public string[] Models { get; } = Items.SelectMany(i => i.Models).Distinct().Order().ToArray();
    public double? By(SortKey key) => key switch
    {
        SortKey.Last => Last.ToUnixTimeMilliseconds(),
        SortKey.Rounds => Stats.Turns,
        SortKey.Duration => Stats.Value(Metric.Time),
        SortKey.Tokens => Stats.Value(Metric.Tokens),
        _ => Stats.Cost
    };
}

internal sealed record Category(string Key, Activity[] Items)
{
    public Amount Stats { get; } = Amount.Sum(Items);
    public int Sessions { get; } = Items.Select(a => a.Session.Id).Distinct().Count();
}

// Keep the absolute interval when drilling into a repeated local hour.
internal sealed record HourSlot(DateTimeOffset Start, DateTimeOffset Until, bool Ambiguous)
{
    public string Label => Start.ToString("HH:mm", CultureInfo.InvariantCulture);
    public string Caption => Ambiguous ? $"{Label} UTC{Start:zzz}" : Label;
    public bool Contains(DateTimeOffset instant) => instant >= Start && instant < Until;

    public static DateTimeOffset Midnight(DateOnly day, TimeZoneInfo zone)
    {
        var local = day.ToDateTime(TimeOnly.MinValue, DateTimeKind.Unspecified);
        // Some civil clocks advance or repeat at midnight.
        while (zone.IsInvalidTime(local) && local < DateTime.MaxValue.AddMinutes(-1)) local = local.AddMinutes(1);
        var offset = zone.IsAmbiguousTime(local) ? zone.GetAmbiguousTimeOffsets(local).Max() : zone.GetUtcOffset(local);
        if (local.Ticks < offset.Ticks) return DateTimeOffset.MinValue;
        return new DateTimeOffset(local, offset);
    }
    public static HourSlot[] ForDay(DateOnly day, TimeZoneInfo zone)
    {
        var first = Midnight(day, zone);
        var end = day == DateOnly.MaxValue ? DateTimeOffset.MaxValue : Midnight(day.AddDays(1), zone);
        var list = new List<HourSlot>(25);
        for (var cursor = first.ToUniversalTime(); cursor < end;)
        {
            var start = TimeZoneInfo.ConvertTime(cursor, zone);
            var next = end - cursor <= TimeSpan.FromHours(1) ? end : cursor.AddHours(1);
            list.Add(new(start, next, zone.IsAmbiguousTime(start)));
            cursor = next;
        }
        return list.ToArray();
    }
}

internal sealed record PointData(string Label, string Caption, Activity[] Items, DateOnly First, DateOnly Last, HourSlot? Hour)
{
    public Amount Stats { get; } = Amount.Sum(Items);
    public int Sessions { get; } = Items.Select(a => a.Session.Id).Distinct().Count();
}

internal sealed record Interval(long Start, long End, Activity Activity)
{
    public long Length => End - Start;
    public static IEnumerable<Interval> Measured(IEnumerable<Activity> rows)
    {
        foreach (var a in rows)
            if (a.Turn.DurationMs is long value && value > 0)
            {
                long from = a.Turn.Start.ToUnixTimeMilliseconds();
                yield return new Interval(from, from + value, a);
            }
    }
    public static (long Occupied, int Peak) Merge(IEnumerable<Interval> spans)
    {
        long last = 0, total = 0;
        int peak = 0, active = 0;
        foreach (var (at, delta) in spans.SelectMany(i => new[] { (i.Start, 1), (i.End, -1) }).OrderBy(t => t.Item1).ThenBy(t => t.Item2))
        {
            if (active > 0) total += at - last;
            last = at;
            active += delta; peak = Math.Max(peak, active);
        }
        return (total, peak);
    }
    public static long Midnight(DateOnly d) => HourSlot.Midnight(d, TimeZoneInfo.Local).ToUnixTimeMilliseconds();
    public static SortedDictionary<DateOnly, List<Interval>> Days(IEnumerable<Activity> items)
    {
        var map = new SortedDictionary<DateOnly, List<Interval>>();
        foreach (var i in Measured(items))
        {
            var from = i.Start;
            while (from < i.End)
            {
                var d = DateOnly.FromDateTime(DateTimeOffset.FromUnixTimeMilliseconds(from).LocalDateTime);
                var stop = d == DateOnly.MaxValue ? i.End : Math.Min(i.End, Midnight(d.AddDays(1)));
                if (stop <= from) break;
                if (!map.TryGetValue(d, out var list)) map[d] = list = [];
                list.Add(i with { Start = from, End = stop });
                from = stop;
            }
        }
        return map;
    }
}

internal sealed record Filters
{
    public SpanChoice Period = SpanChoice.Week;
    public DateOnly Start = DateOnly.FromDateTime(DateTime.Today.AddDays(-6));
    public DateOnly End = DateOnly.FromDateTime(DateTime.Today);
    public HourSlot? Hour;
    public string? Project, Model;
    public SourceScope Scope = SourceScope.Main;
    public bool Archive = true;
    public bool Includes(Session s)
    {
        var main = s.Kind is "user" or "delegated";
        return (Archive || !s.Archived) && (Scope == SourceScope.Everything || (Scope == SourceScope.Main) == main);
    }
    public (DateOnly, DateOnly) Dates(DateOnly today, DateOnly? earliest)
    {
        return Period switch
        {
            SpanChoice.Today => (today, today),
            SpanChoice.Yesterday => (today.AddDays(-1), today.AddDays(-1)),
            SpanChoice.Week => (today.AddDays(-6), today),
            SpanChoice.Month => (today.AddDays(-29), today),
            SpanChoice.All => (earliest is DateOnly e && e < today ? e : today, today),
            _ => (Start, End)
        };
    }
    public void Drill(PointData p)
    {
        Start = p.First; End = p.Last; Period = SpanChoice.Custom;
        Hour = p.Hour;
    }
}

internal sealed class Board
{
    public DateOnly Start, End;
    public int Days => End.DayNumber - Start.DayNumber + 1;
    public string Range => Days == 1 ? Start.ToString("yyyy 年 M 月 d 日 ddd", CultureInfo.GetCultureInfo("zh-CN"))
       : $"{Start:yyyy 年 M 月 d 日} – " + (End.Year == Start.Year ? End.ToString("M 月 d 日") : End.ToString("yyyy 年 M 月 d 日"));
    public Row[] Rows;
    public Activity[] Visible;
    public Amount Stats, Prior;
    public int PriorCount;
    public PointData[] Points;
    public Category[] Projects, Models;
    public string[] ProjectKeys, ModelKeys;
    public long Occupied;
    public int Peak;
    public Board(IReadOnlyList<Session> sessions, Filters q, DateOnly today)
    {
        var included = sessions.Where(q.Includes).ToArray();
        var keys = included.Select(s => s.Directory).Distinct().ToDictionary(d => d, Format.PathKey);
        ProjectKeys = keys.Values.Distinct().Order().ToArray();
        var source = included.Where(s => q.Project == null || keys[s.Directory] == q.Project)
            .SelectMany(Activity.Of).ToArray();
        (Start, End) = q.Dates(today, q.Period == SpanChoice.All ? source.Min(a => (DateOnly?)a.Day) : null);
        var current = source.Where(a => a.Day >= Start && a.Day <= End && (q.Hour == null || q.Hour.Contains(a.Turn.Start))).ToArray();
        ModelKeys = current.SelectMany(i => i.Models).Distinct().Order().ToArray();
        Visible = q.Model == null ? current : current.SelectMany(a => a.ForModel(q.Model)).ToArray();
        var prior = source.Where(a => a.Day < Start && a.Day.DayNumber >= Start.DayNumber - Days && (q.Hour == null || a.Local.Hour == q.Hour.Start.Hour))
            .SelectMany(a => a.ForModel(q.Model)).ToArray();
        Stats = Amount.Sum(Visible);
        Prior = Amount.Sum(prior);
        PriorCount = prior.Select(i => i.Session.Id).Distinct().Count();
        Rows = Visible.GroupBy(i => i.Session.Id).Select(g => new Row(g.First().Session, g.OrderBy(t => t.Turn.Start).ToArray())).OrderByDescending(x => x.Last).ToArray();
        Projects = Visible.GroupBy(a => keys[a.Session.Directory]).Select(g => new Category(g.Key, g.ToArray())).ToArray();
        var byModel = new Dictionary<string,List<Activity>>();
        void Record(string model, Activity item)
        {
            if (!byModel.TryGetValue(model, out var list)) byModel[model] = list = [];
            list.Add(item);
        }
        foreach (var activity in Visible)
        {
            if (activity.Usage.Count <= 1)
                Record(activity.Usage.Count == 0 ? activity.Turn.Model : activity.Usage[0].Model, activity);
            else foreach (var group in activity.Usage.GroupBy(b => b.Model))
                Record(group.Key, activity with { Usage = group.ToArray() });
        }
        Models = byModel.Select(g => new Category(g.Key, g.Value.ToArray())).ToArray();
        Points = Series().ToArray();
        (Occupied, Peak) = Interval.Merge(Interval.Measured(Visible));
    }
    private IEnumerable<PointData> Series()
    {
        if (Days == 1)
        {
            var hours = HourSlot.ForDay(Start, TimeZoneInfo.Local);
            if (hours.Length == 0) yield break;
            var byHour = Visible.ToLookup(a => (int)((a.Turn.Start - hours[0].Start).Ticks / TimeSpan.TicksPerHour));
            for (int i = 0; i < hours.Length; ++i)
                yield return new(hours[i].Label, $"{Start:M/d}  {hours[i].Caption}", byHour[i].ToArray(), Start, End, hours[i]);
            yield break;
        }
        var step = Days <= 62 ? 1 : Days <= 280 ? 7 : 30;
        if (Days > 1800) step = Math.Max(30, Days / 60);
        int Group(DateOnly date) => step == 30 ? date.Year * 12 + date.Month : (date.DayNumber - Start.DayNumber) / step;
        var grouped = Visible.ToLookup(a => Group(a.Day));
        for (var d = Start; d <= End;)
        {
            DateOnly stop;
            if (step == 30) stop = new DateOnly(d.Year, d.Month, DateTime.DaysInMonth(d.Year, d.Month));
            else stop = d.AddDays(Math.Min(End.DayNumber - d.DayNumber, step - 1));
            if (stop > End) stop = End;
            yield return new(step == 30 ? $"{d:yy/M}" : $"{d:M/d}", stop == d ? $"{d:M 月 d 日}" : $"{d:M/d} – {stop:M/d}",
                grouped[Group(d)].ToArray(), d, stop, null);
            if (stop == End) break;
            d = stop.AddDays(1);
        }
    }
}

internal sealed class Names
{
    readonly Dictionary<string, int> ids = [], dirs = [];
    readonly Dictionary<string, string> display = [];
    public bool Mask;
    public void Clear() { ids.Clear(); dirs.Clear(); display.Clear(); }
    public void Update(IEnumerable<Session> sessions)
    {
        // Keep anonymous numbers across refreshes. Only current projects need disambiguation.
        var originals = new Dictionary<string, string>();
        foreach (var s in sessions)
        {
            ids.TryAdd(s.Id, ids.Count + 1);
            var k = Format.PathKey(s.Directory);
            dirs.TryAdd(k, dirs.Count + 1);
            var path = Format.PathLabel(s.Directory);
            if (!originals.TryGetValue(k, out var previous) || string.CompareOrdinal(path, previous) < 0) originals[k] = path;
        }
        display.Clear();
        var paths = originals.Select(pair =>
        {
            var separator = Format.IsWindowsPath(pair.Value) ? @"\" : "/";
            var parts = pair.Value.Split(separator, StringSplitOptions.RemoveEmptyEntries);
            return (pair.Key, pair.Value, separator, parts);
        }).ToArray();

        // Compare from the leaf. The longest common suffix can then be found among adjacent entries.
        static int Shared(string[] a, string[] b)
        {
            var n = 0;
            while (n < a.Length && n < b.Length && a[^(n + 1)] == b[^(n + 1)]) n++;
            return n;
        }
        Array.Sort(paths, (a, b) =>
        {
            var n = Shared(a.parts, b.parts);
            return n == a.parts.Length || n == b.parts.Length ? a.parts.Length.CompareTo(b.parts.Length)
                : string.CompareOrdinal(a.parts[^(n + 1)], b.parts[^(n + 1)]);
        });
        for (var i = 0; i < paths.Length; i++)
        {
            var (key, original, separator, parts) = paths[i];
            if (original == "") { display[key] = "未指定项目"; continue; }
            var depth = 1 + Math.Max(i > 0 ? Shared(parts, paths[i - 1].parts) : 0,
                i + 1 < paths.Length ? Shared(parts, paths[i + 1].parts) : 0);
            display[key] = depth > parts.Length || (separator == @"\" && depth == parts.Length)
                ? original : string.Join(separator, parts, parts.Length - depth, depth);
        }
    }
    public string Title(Session s) => Mask ? $"{Format.Kind(s.Kind)} {ids.GetValueOrDefault(s.Id):000}" : s.Title;
    public string Project(string k) => Mask ? $"项目 {dirs.GetValueOrDefault(k):00}" : display.GetValueOrDefault(k, "未指定项目");
    public string Project(Session s) => Project(Format.PathKey(s.Directory));
}
