using System.Text;
using System.Text.Json;
using System.Diagnostics;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Interactivity;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Avalonia.VisualTree;
using ZstdSharp;

namespace CodexStats.Desktop;

/// <summary>
/// A packaged build can exercise the real platform backend without access to a user's Codex profile.
/// Only synthetic events, preferences and temporary indices are used. No screenshots are saved.
/// </summary>
internal sealed class SmokeCheck : IDisposable
{
    readonly DirectoryInfo sandbox = Directory.CreateTempSubdirectory("CodexStats-");
    readonly string local, backup, empty;
    internal readonly State State;
    internal readonly StatsWindow Window;
    private string FileFor(string path, bool archived) =>
        Path.Combine(path, archived ? "archived_sessions" : "sessions", archived ? "example.jsonl.zst" : "example.jsonl");
    public SmokeCheck()
    {
        local = Path.Combine(sandbox.FullName, "本机", ".codex");
        backup = Path.Combine(sandbox.FullName, "Windows 日志", ".codex");
        empty = Path.Combine(sandbox.FullName, "empty");
        Directory.CreateDirectory(Path.Combine(empty, "sessions"));
        WriteLog(local, false);
        WriteLog(backup, true);
        var previous = Environment.GetEnvironmentVariable("CODEX_HOME");
        try
        {
            Environment.SetEnvironmentVariable("CODEX_HOME", null);
            Require(SamePath(Preferences.DefaultRoot(), Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex")), "default source");
            Environment.SetEnvironmentVariable("CODEX_HOME", local);
            State = new State(new Preferences { IncludeArchives = false, Period = SpanChoice.Month },
                cacheDirectory: Path.Combine(sandbox.FullName, "cache"));
            Require(SamePath(State.DefaultDirectory, local), "process CODEX_HOME");
        }
        finally { Environment.SetEnvironmentVariable("CODEX_HOME", previous); }
        Window = new StatsWindow(State, persist: false, scheduled: false) { Title = "Codex Stats · 本地自检", ShowInTaskbar = false, ShowActivated = false };
    }
    void WriteLog(string root, bool archived)
    {
        var file = FileFor(root, archived);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        string Event(string type, object payload) => JsonSerializer.Serialize(new { timestamp = DateTimeOffset.Now.AddDays(archived ? -65 : 0).ToString("O"), type, payload });
        var rows = new[]{
            Event("session_meta",new{id="example",cwd=@"\\?\c:\工作室\演示"}),
            Event("event_msg",new{type="task_started",turn_id="round"}),
            Event("turn_context",new{turn_id="round",model="gpt-5.4"}),
            Event("event_msg",new{type="user_message",message="核对示例用量"}),
            Event("token_usage_record",new{turn_id="round",usage=new{input_tokens=archived?200:100,cached_input_tokens=50,output_tokens=25}}),
            Event("event_msg",new{type="task_complete",turn_id="round",duration_ms=11000,time_to_first_token_ms=343})
        };
        var bytes = Encoding.UTF8.GetBytes(string.Join("\r\n", rows) + "\r\n");
        if (archived)
        {
            using var compressor = new Compressor();
            File.WriteAllBytes(file, compressor.Wrap(bytes).ToArray());
        }
        else File.WriteAllBytes(file, bytes);
        File.WriteAllText(Path.Combine(root, "session_index.jsonl"), JsonSerializer.Serialize(new { id = "example", thread_name = "合成会话" }));
    }
    static void Require(bool ok, string step)
    {
        if (!ok) throw new InvalidOperationException("Self-check failed: " + step);
    }
    static bool SamePath(string left, string right) => string.Equals(
        Path.TrimEndingDirectorySeparator(Path.GetFullPath(left)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(right)),
        OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);
    public async Task Verify()
    {
        var watch = Stopwatch.StartNew();
        async Task WaitUntil(Func<bool> isReady)
        {
            while (!isReady())
            {
                if (watch.Elapsed > TimeSpan.FromSeconds(25)) throw new TimeoutException("Self-check timed out.");
                await Task.Delay(30);
            }
        }
        void Press(string id)
        {
            Window.UpdateLayout();
            var button = Window.GetVisualDescendants().OfType<Button>().First(b => AutomationProperties.GetAutomationId(b) == id);
            button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        }
        var s = State;
        await WaitUntil(() => !s.Busy);
        await Dispatcher.UIThread.InvokeAsync(() => Window.UpdateLayout(), DispatcherPriority.Loaded);
        Require(s.Board.Stats.Total == 125 && s.Board.Stats.Time == 11000, "initial read, SQLite and Chinese path");
        Require(s.Names.Title(s.Board.Rows.Single().Session) == "合成会话", "session index");
        Require(Window.GetVisualDescendants().OfType<Plot>().Any(p => p.Bounds.Width > 100), "chart layout");
        using (var render = new RenderTargetBitmap(new PixelSize(480, 300)))
            render.Render((Control)Window.Content!);
        Press("session-0");
        await WaitUntil(() => s.Labels.Count != 0);
        Require(s.Labels["round"] == "核对示例用量", "prompt lookup");
        Press("turn-0");
        Require(s.Expanded == "round" && !Csv.Render(s).Contains("核对示例用量"), "detail export");
        Press("mask");
        Press("back");
        Require(s.Labels.Count == 0 && !Csv.Render(s).Contains("演示") && !Csv.Render(s).Contains("合成会话"), "privacy");
        await Window.Refresh();
        Require(s.Result?.Report.Cached == 1, "incremental cache");
        void Append(string type, object payload) => File.AppendAllText(FileFor(local, false),
            JsonSerializer.Serialize(new { timestamp = DateTimeOffset.Now.ToString("O"), type, payload }) + "\r\n");
        var snapshot = s.Result;
        await Window.CheckForChanges();
        Require(ReferenceEquals(s.Result, snapshot), "unchanged logs skip scan");
        Press("nav-Monitor");
        Press("monitor-pin-0");
        Press("toggle-auto");
        Append("event_msg", new { type = "task_started", turn_id = "extra" });
        await Window.CheckForChanges();
        Require(s.Board.Stats.Turns == 1 && !s.Preferences.AutoRefresh, "paused live monitoring");
        s.Preferences.Save(s.CacheDirectory);
        var restored = new State(Preferences.Read(s.CacheDirectory), cacheDirectory: s.CacheDirectory, defaultDirectory: local);
        Require(restored.Pinned("example") && restored.Names.Mask && !restored.Preferences.AutoRefresh, "isolated preferences round trip");
        Press("toggle-auto");
        await Window.CheckForChanges();
        Require(s.Board.Stats.Turns == 2 && s.Board.Stats.Timed == 1, "appended unfinished turn");
        Require(new LiveSnapshot(s, s.Now).Active.Turns == 1, "active turn");
        Press("monitor-row-0");
        Require(s.Page == Screen.Detail && s.Expanded == "extra" && s.Full, "open monitored turn");
        Press("back");
        Require(s.Page == Screen.Monitor, "return to monitoring");
        await Window.SwitchSource(empty);
        Require(SamePath(s.Source, local) && s.Board.Stats.Total == 125 && s.Alert, "reject empty backup");
        Require(SamePath(Preferences.Normalize(Path.GetDirectoryName(backup)!), backup), "parent folder selection");
        Require(SamePath(Preferences.Normalize(Path.Combine(backup, "archived_sessions")), backup), "archive folder selection");
        await Window.SwitchSource(backup);
        Require(s.Board.Stats.Total == 225 && s.Board.Rows.Length == 1 && s.Board.Rows[0].Session.Archived, "archive-only zstd backup");
        Require(s.Filters.Period == SpanChoice.All && s.Names.Mask && !s.Pinned("example"), "independent backup filters and pins");
        Directory.Move(backup, backup + ".offline");
        await Window.Refresh();
        Require(s.Board.Stats.Total == 225, "disconnected backup preserves last snapshot");
        await Window.SwitchSource(null);
        Require(s.Board.Stats.Total == 125 && !s.Filters.Archive && s.Filters.Period == SpanChoice.Month, "local filter restoration");
        await Window.Refresh(true);
        Require(s.Result?.Report.Cached == 0 && s.Board.Stats.Total == 125, "rebuild");
        Press("nav-Monitor");
        Append("token_usage_record", new { turn_id = "extra", usage = new { input_tokens = 100_000_000, output_tokens = 23_456_789 } });
        await Window.CheckForChanges();
        var live = new LiveSnapshot(s, s.Now);
        Require(s.Pinned("example") && live.Active.Tokens == "1.23亿" && Format.Short(live.Active.Input) == "1亿", "compact count display");
        Press("monitor-row-0");
        var export = Csv.Render(s);
        Require(export.Contains("\"123456789\"") && export.Contains("\"100000000\"") && !export.Contains("亿")
            && !export.Contains("合成会话") && !export.Contains("核对示例"), "exact anonymous CSV");
        Append("event_msg", new { type = "task_complete", turn_id = "extra", duration_ms = 3_000 });
        await Window.CheckForChanges();
        Require(s.Page == Screen.Detail && s.Expanded == "extra" && s.Board.Stats.Time == 14_000 &&
            new LiveSnapshot(s, s.Now).Active.Turns == 0, "completion stored once and expanded detail retained");
    }
    public void Dispose()
    {
        try { sandbox.Delete(true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
    internal static void Start(IClassicDesktopStyleApplicationLifetime app)
    {
        var smoke = new SmokeCheck();
        app.MainWindow = smoke.Window;
        app.ShutdownMode = ShutdownMode.OnExplicitShutdown;
        app.Exit += (_, _) => smoke.Dispose();
        smoke.Window.Opened += async (_, _) =>
        {
            int exitCode = 0;
            try { await smoke.Verify(); }
            catch (Exception ex) { Console.Error.WriteLine(ex); exitCode = 1; }
            app.Shutdown(exitCode);
        };
    }
}
