using Avalonia.Controls;
using Avalonia.Threading;
using CodexStats.Core;
using System.Diagnostics;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow
{
    readonly DispatcherTimer pulse = new() { Interval = TimeSpan.FromSeconds(1) };
    SourceWatch? watch;
    CancellationTokenSource? watching;
    SourceStamp? lastStamp;
    long lastProbe, lastScan;
    DateOnly? displayedDay;
    DateTimeOffset? retryAfter;
    bool probing;
    readonly List<(TextBlock block, DateTimeOffset start)> clocks = [];
    readonly List<(Session session, Turn turn, bool running)> observed = [];
    DateTimeOffset DisplayTime => offline != null && s.LastScan.HasValue ? s.LastScan.Value : s.DisplayTime;

    // Background scans never dismiss a menu, discard an IME composition or interfere with a dialog.
    bool MayRefresh => !closed && !testing && s.Preferences.AutoRefresh && !s.Busy && !dialogOpen
        && !Ui.MenuOpen && (!scheduled || (IsActive && IsVisible && WindowState != WindowState.Minimized));
    internal bool IsWatching => watching != null && pulse.IsEnabled;

    void StopWatching()
    {
        pulse.Stop();
        watching?.Cancel(); watching?.Dispose(); watching = null;
        watch?.Dispose(); watch = null;
    }
    async void StartWatching()
    {
        if (testing || !scheduled || closed || !IsVisible || !IsActive || WindowState == WindowState.Minimized ||
            !s.Preferences.AutoRefresh || s.Busy || watching != null) return;
        var source = s.Source;
        watching = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        var token = watching.Token;
        lastProbe = 0;
        pulse.Start();
        var created = await Task.Run(() => new SourceWatch(source));
        if (token.IsCancellationRequested) created.Dispose(); else watch = created;
    }
    void ToggleAutomatic()
    {
        s.ToggleRefresh();
        if (s.Preferences.AutoRefresh) StartWatching(); else StopWatching();
        Save(); Draw(true);
    }
    Button RefreshControl() => Button(s.Preferences.AutoRefresh ? "暂停刷新" : "恢复刷新",
        s.Preferences.AutoRefresh ? "pause" : "activity", ToggleAutomatic, !s.Preferences.AutoRefresh,
        s.Preferences.AutoRefresh ? "暂停前台自动刷新和计时显示" : "恢复前台自动刷新和计时显示").Id("toggle-auto");

    internal void UpdateClocks()
    {
        if (closed || !s.Preferences.AutoRefresh) return;
        var now = DisplayTime;
        // Only transitions across the activity threshold need a new badge and sorting.
        if (observed.Any(x => x.running != LiveActivity.Active(x.session, x.turn, now)))
        {
            if (!Ui.MenuOpen && !dialogOpen) Draw(true);
            return;
        }
        foreach (var (block, start) in clocks) block.Text = LiveActivity.Clock(start, now);
    }
    async void Pulse(object? sender, EventArgs args)
    {
        if (watching == null || !IsActive || !IsVisible || WindowState == WindowState.Minimized) return;
        UpdateClocks();
        if (probing || !MayRefresh) return;
        // An event after an idle period prompts a fast check. Continuous writes are coalesced
        // into one scan per five seconds. A periodic metadata check also catches missed events.
        if (lastProbe != 0 && Stopwatch.GetElapsedTime(lastProbe).TotalSeconds < 4.90 &&
            (watch?.Changed != true || Stopwatch.GetElapsedTime(lastScan).TotalSeconds < 4.90)) return;
        await CheckForChanges(watching.Token);
    }
    internal async Task CheckForChanges(CancellationToken token = default)
    {
        if (probing || !MayRefresh) return;
        probing = true;
        lastProbe = Stopwatch.GetTimestamp();
        watch?.Reset();
        var source = s.Source;
        try
        {
            var stamp = await Task.Run(() => SourceStamp.Read(source, token), token);
            if (token.IsCancellationRequested || !MayRefresh || s.Source != source) return;
            var same = stamp == null ? lastStamp == null : stamp.SameAs(lastStamp);
            if (same && retryAfter is DateTimeOffset retry && s.Now < retry && retry - s.Now <= TimeSpan.FromSeconds(30))
                return;
            if (same && retryAfter == null && stamp != null && offline == null)
            {
                if (displayedDay != s.Today && s.Result != null)
                {
                    var day = s.Today;
                    var settings = s.Filters with { };
                    var sessions = s.Result.Sessions;
                    var board = await Task.Run(() => new Board(sessions, settings, day), token);
                    if (token.IsCancellationRequested || !MayRefresh || settings != s.Filters) return;
                    s.UpdateCalendar(board);
                    displayedDay = day;
                    RefreshVisiblePage();
                }
                return;
            }
            await Load(s.Preferences.CustomRoot, false, false, true, stamp, token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally { probing = false; }
    }
}
