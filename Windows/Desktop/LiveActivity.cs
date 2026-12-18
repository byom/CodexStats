using CodexStats.Core;
using System.Globalization;

namespace CodexStats.Desktop;

// A live clock is an observation of the latest open turn, never a recorded duration.
internal sealed record LiveActivity(Session Session, Turn Turn, DateTimeOffset Observed, bool Running, bool Pinned)
{
    public const int Minutes = 15;
    static readonly TimeSpan QuietLimit = TimeSpan.FromMinutes(Minutes);
    static readonly TimeSpan FutureTolerance = TimeSpan.FromSeconds(60);
    public string Status => Running ? "进行中" : Turn.Status == "open" ? "缺少结束" : Format.State(Turn.Status);
    public Activity Activity => new(Session, Turn, Session.Turns.Count, Turn.Buckets);
    public static DateTimeOffset LastEvent(Turn turn) => turn.LastActivity ?? turn.End ?? turn.Start;
    public static bool Active(Session session, Turn turn, DateTimeOffset now)
    {
        if (session.Archived || turn.Status != "open" || turn.End != null || turn.DurationMs != null ||
            session.Turns.Count == 0 || turn.Id != session.Turns[^1].Id) return false;
        var elapsed = now - LastEvent(turn);
        return elapsed >= -FutureTolerance && elapsed <= QuietLimit && now - turn.Start >= -FutureTolerance;
    }
    public static string Clock(DateTimeOffset start, DateTimeOffset now)
    {
        var span = now > start ? now - start : TimeSpan.Zero;
        return string.Create(CultureInfo.InvariantCulture, $"{(long)span.TotalHours:00}:{span.Minutes:00}:{span.Seconds:00}");
    }
}

internal sealed class LiveSnapshot
{
    public const int RecentLimit = 12;
    public readonly LiveActivity[] Rows;
    public readonly Amount Active;
    public readonly DateTimeOffset? Earliest;
    public LiveSnapshot(State state, DateTimeOffset at)
    {
        var all = (state.Result?.Sessions ?? []).Where(s => s.Turns.Count > 0).Select(session =>
        {
            var turn = session.Turns[^1];
            return new LiveActivity(session, turn, LiveActivity.LastEvent(turn),
                LiveActivity.Active(session, turn, at), state.Pinned(session.Id));
        }).OrderByDescending(x => x.Observed).ThenBy(x => x.Session.Id, StringComparer.Ordinal);
        Rows = all.Where((item, i) => i < RecentLimit || item.Running || item.Pinned)
            .OrderByDescending(x => x.Pinned).ThenByDescending(x => x.Running).ToArray();
        var running = Rows.Where(x => x.Running);
        Active = Amount.Sum(running.Select(x => x.Activity));
        Earliest = running.Min(x => (DateTimeOffset?)x.Turn.Start);
    }
}
