using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Avalonia.Threading;
using CodexStats.Core;
using System.Globalization;
using System.Diagnostics;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed partial class StatsWindow : Window
{
    const int PageLength = 40;
    readonly State s;
    readonly LayoutTransformControl surface = new();
    readonly bool testing, persist, scheduled;
    readonly CancellationTokenSource lifetime = new();
    CancellationTokenSource? summaries;
    bool repeatSummaries;
    LogIndex? index;
    TextBlock? status;
    ScrollViewer? scroll;
    TextBox? search;
    bool closed, dialogOpen, redrawing;
    int turnsPage;
    double listPosition;
    string? offline;
    static readonly (Screen screen, string name, string icon)[] destinations = [
        (Screen.Home,"用量概览","layout-grid"),(Screen.Sessions,"会话记录","messages-square"),
        (Screen.Projects,"项目统计","folder"),(Screen.Models,"模型用量","cpu"),
        (Screen.Settings,"数据与计价","sliders-horizontal"), (Screen.Monitor,"实时监控","activity")];
    public StatsWindow(State state, bool testing = false, bool persist = true, bool scheduled = true)
    {
        s = state; this.testing = testing; this.persist = persist; this.scheduled = scheduled;
        Title = "Codex Stats";
        MinWidth = 760; MinHeight = 445;
        var screen = Screens.Primary;
        Width = screen == null ? 1260 : Math.Clamp(screen.WorkingArea.Width / screen.Scaling - 40, MinWidth, 1260);
        Height = screen == null ? 865 : Math.Clamp(screen.WorkingArea.Height / screen.Scaling - 60, MinHeight, 865);
        Content = surface;
        SizeChanged += (_, e) => ScaleToFit(e.NewSize);
        ScaleToFit(new Size(Width, Height));
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        {
            using var stream = typeof(Ui).Assembly.GetManifestResourceStream("CodexStats.Desktop.Assets.App.ico");
            if (stream != null) Icon = new WindowIcon(stream);
        }
        FontFamily = Ui.Font;
        Opened += (_, _) => { Draw(); if (!testing) _ = Refresh(); };
        pulse.Tick += Pulse;
        Activated += (_, _) => StartWatching();
        Deactivated += (_, _) => StopWatching();
        PropertyChanged += (_, e) =>
        {
            if (e.Property != WindowStateProperty) return;
            if (WindowState == WindowState.Minimized) StopWatching();
            else StartWatching();
        };
        Closing += (_, _) => { closed = true; StopWatching(); lifetime.Cancel(); CancelSummaries(); };
        ActualThemeVariantChanged += (_, _) => { if (IsVisible && !redrawing) Dispatcher.UIThread.Post(() => Draw(true)); };
        KeyDown += OnShortcut;
    }

    void ScaleToFit(Size size)
    {
        // Windows reports logical dimensions after per-monitor DPI scaling.
        if (size.Width <= 0 || size.Height <= 0) return;
        var scale = Math.Min(1, Math.Min(size.Width / 990, size.Height / 585));
        surface.LayoutTransform = scale < 1 ? new ScaleTransform(scale, scale) : null;
    }
    private void OnShortcut(object? sender, KeyEventArgs e)
    {
        if (dialogOpen) return;
        if (e.Key == Key.F1 && e.KeyModifiers == KeyModifiers.None) OpenGuide();
        else if (e.KeyModifiers == KeyModifiers.Control)
        {
            if (e.Key >= Key.D1 && e.Key <= Key.D6) Go(destinations[e.Key - Key.D1].screen);
            else if (e.Key == Key.R) _ = Refresh();
            else if (e.Key == Key.O) _ = PickFolder();
            else if (e.Key == Key.F) { if (s.Page != Screen.Sessions) Go(Screen.Sessions); FocusSearch(); }
            else if (e.Key == Key.E && s.Page is Screen.Sessions or Screen.Detail) _ = Export();
            else return;
        }
        else if (e.KeyModifiers == (KeyModifiers.Control | KeyModifiers.Shift) && e.Key == Key.P) Privacy();
        else if ((e.Key == Key.Escape || (e.Key == Key.Left && e.KeyModifiers == KeyModifiers.Alt)) && s.Page is Screen.Detail or Screen.Timeline) Back();
        else if (e.Key == Key.Escape && s.Page == Screen.Sessions && search != null) search.Text = "";
        else return;
        e.Handled = true;
    }
    static string Guide => Path.Combine(AppContext.BaseDirectory, "使用指南.html");
    void OpenGuide()
    {
        try
        {
            if (!File.Exists(Guide)) throw new FileNotFoundException();
            if (!testing && persist) System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Guide) { UseShellExecute = true });
        }
        catch (Exception) { Message("无法打开离线指南，请在解压目录中打开「使用指南.html」。", true); }
    }
    void FocusSearch()
    {
        if (search == null) return;
        var field = search;
        Dispatcher.UIThread.Post(() => { if (field == search && !closed) { field.Focus(); field.SelectAll(); } }, DispatcherPriority.Loaded);
    }
    void Save()
    {
        if (testing || !persist) return;
        try { s.Preferences.Save(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        { s.Alert = true; s.Notice = "无法保存本地偏好，当前设置仅在本次运行中有效。"; }
    }
    void Change(Action change, bool save = false, bool preserve = false)
    {
        s.Notice = null; change();
        if (save) Save();
        if (s.Page != Screen.Detail && summaries != null) CancelSummaries();
        Draw(preserve);
    }
    void Go(Screen screen)
    {
        CancelSummaries();
        s.Navigate(screen); Draw();
    }
    void Rank(string? project = null, string? model = null, PointData? span = null)
    {
        s.Rank(project, model, span); Draw();
    }
    void Open(Row row, string? turn = null)
    {
        listPosition = scroll?.Offset.Y ?? 0;
        s.Open(row, turn);
        turnsPage = turn == null ? 0 : Math.Max(0, Array.FindIndex(row.Items, a => a.Turn.Id == turn)) / PageLength;
        Draw();
        if (turn != null) RevealTurn();
        _ = ReadSummaries();
    }
    void Back()
    {
        CancelSummaries();
        bool wasDetail = s.Page == Screen.Detail;
        s.Back(); Draw();
        if (wasDetail) Restore(listPosition);
    }
    void Privacy()
    {
        CancelSummaries();
        Change(s.TogglePrivacy, true, true);
        if (!s.Names.Mask) _ = ReadSummaries();
    }
    void CancelSummaries()
    {
        summaries?.Cancel(); summaries?.Dispose(); summaries = null; repeatSummaries = false; s.Labels.Clear();
    }
    async Task ReadSummaries(bool preserve = false)
    {
        if (testing || closed || index == null || s.SelectedId is not string id || s.Names.Mask || s.Page != Screen.Detail) return;
        if (preserve && summaries != null) { repeatSummaries = true; return; }
        if (!preserve) CancelSummaries();
        var pending = summaries = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        try
        {
            var labels = await index.ReadLabelsAsync(id, pending.Token);
            if (pending != summaries || closed || s.Page != Screen.Detail || s.SelectedId != id || s.Names.Mask) return;
            if (preserve && labels.Count == s.Labels.Count && labels.All(p => s.Labels.GetValueOrDefault(p.Key) == p.Value)) return;
            s.Labels = labels; Draw(true);
        }
        catch (OperationCanceledException) { }
        catch (Exception) { if (!closed && pending == summaries) Message("提问摘要不可用，仍可查看逐轮统计。", true); }
        finally
        {
            if (summaries == pending)
            {
                summaries = null;
                pending.Dispose();
                var onceMore = repeatSummaries;
                repeatSummaries = false;
                if (onceMore) _ = ReadSummaries(true);
            }
        }
    }
    void Message(string value, bool alert = false)
    {
        s.Notice = value; s.Alert = alert; Draw(true);
    }
    internal Task Refresh(bool force = false) => Load(s.Preferences.CustomRoot, force, false);
    internal Task SwitchSource(string? root)
    {
        if (root != null && string.Equals(root, s.DefaultDirectory, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal)) root = null;
        return Load(root, false, true);
    }
    async Task Load(string? root, bool force, bool select, bool quiet = false,
        SourceStamp? stamp = null, CancellationToken token = default)
    {
        if (s.Busy || closed || testing) return;
        var changing = select && root != s.Preferences.CustomRoot;
        var committed = false;
        var updateLabels = !quiet;
        if (!quiet)
        {
            StopWatching();
            s.Busy = true; s.Notice = null;
            if (s.Result == null && !changing) offline = null;
            Draw(true);
            token = lifetime.Token;
        }
        lastScan = Stopwatch.GetTimestamp();
        void Activate(LogIndex? candidate)
        {
            if (changing)
            {
                CancelSummaries();
                s.ChangeRoot(root);
                lastStamp = null;
                retryAfter = null;
                Save();
            }
            else if (select) s.Navigate(Screen.Home);
            index = candidate;
        }
        try
        {
            var candidate = changing || index == null ? new LogIndex(root ?? s.DefaultDirectory, s.CacheDirectory) : index;
            var progress = quiet ? null : new Progress<ScanProgress>(p =>
            {
                if (!closed && s.Busy && status != null) status.Text = $"读取中  {p.Done} / {p.Total}";
            });
            if (!quiet) stamp = await Task.Run(() => SourceStamp.Read(root ?? s.DefaultDirectory, token), token);
            var data = await candidate.ScanAsync(force, progress, token);
            if (closed || token.IsCancellationRequested || (quiet && !MayRefresh)) return;
            var failedAll = data.Report.Files > 0 && data.Report.Failures == data.Report.Files;
            if (failedAll || (root != null && !data.Sessions.Any(a => a.Turns.Count > 0)))
            {
                committed = true;
                var issue = data.Report.Files == 0 ? "目录内没有 .jsonl 或 .jsonl.zst 文件。" :
                    failedAll ? "所有日志均未能读取，请检查文件权限和完整性。" : "未发现任务记录，请检查备份内容。";
                if (changing && root != null) { s.Notice = issue + " 已保留原来的统计范围。"; s.Alert = true; }
                else
                {
                    if (changing) Activate(null);
                    offline = issue;
                    lastStamp = stamp;
                    retryAfter = s.Now.AddSeconds(30);
                }
                return;
            }
            var day = s.Today;
            var settings = s.Filters with { };
            var prepared = changing || select ? null : await Task.Run(() => new Board(data.Sessions, settings, day), token);
            if (closed || token.IsCancellationRequested || (quiet && !MayRefresh)) return;
            committed = true;
            var previous = s.Page == Screen.Detail && !s.Names.Mask ? s.Detail()?.Session : null;
            Activate(candidate);
            offline = null;
            lastStamp = stamp;
            retryAfter = data.Report.Failures > 0 ? s.Now.AddSeconds(30) : null;
            displayedDay = day;
            s.Accept(data, settings == s.Filters ? prepared : null);
            if (s.Page != Screen.Detail) CancelSummaries();
            else if (quiet && previous != null && s.Detail()?.Session is { } latest)
            {
                // A user_message can arrive in a later flush than task_started. Re-read labels only
                // when a message appeared/disappeared, never on every usage/heartbeat update.
                static IEnumerable<string> Prompts(Session session) =>
                    session.Turns.Where(t => t.HasUserMessage).Select(t => t.Id);
                updateLabels = !Prompts(previous).SequenceEqual(Prompts(latest));
            }
            if (force) { s.Alert = false; s.Notice = $"已重建索引，共检查 {data.Report.Files:N0} 个文件。"; }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (closed || token.IsCancellationRequested || (quiet && !MayRefresh)) return;
            committed = true;
            var issue = ex switch
            {
                DirectoryNotFoundException => "未找到日志目录。请选择包含 sessions 或 archived_sessions 的文件夹。",
                UnauthorizedAccessException => "日志目录或缓存目录无法访问，请检查本机读写权限。",
                IOException => "读取遇到问题。请确认日志目录可用，并检查本机磁盘空间。",
                _ => "未能读取统计数据。请检查所选目录，或在「数据与计价」重建索引。"
            };
            if (changing && root != null) { s.Notice = issue + " 已保留原来的统计范围。"; s.Alert = true; }
            else
            {
                // A disconnected backup must never prevent a return to a fresh local profile.
                if (changing) Activate(null);
                offline = issue;
                lastStamp = stamp;
                retryAfter = s.Now.AddSeconds(30);
            }
        }
        finally
        {
            if (!quiet) s.Busy = false;
            if (!closed && (committed || !quiet))
            {
                if (quiet) RefreshVisiblePage();
                else Draw(!select || s.Notice != null);
                if (s.Page == Screen.Detail && updateLabels) _ = ReadSummaries(quiet);
            }
            if (!quiet) StartWatching();
        }
    }
    async Task PickFolder()
    {
        if (testing || !persist || s.Busy || dialogOpen) return;
        dialogOpen = true;
        try
        {
            var pick = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
            {
                Title = "选择 Codex 主目录，或 sessions / archived_sessions 所在目录",
                AllowMultiple = false
            });
            if (pick.Count == 0) return;
            using var folder = pick[0];
            var path = folder.TryGetLocalPath();
            if (path == null) { Message("请选择可直接访问的本地文件夹。", true); return; }
            var root = await Task.Run(() => Preferences.Normalize(path));
            if (!await Task.Run(() => Directory.Exists(Path.Combine(root, "sessions")) || Directory.Exists(Path.Combine(root, "archived_sessions"))))
            { Message("该文件夹没有会话记录。请选择 .codex 或 sessions 目录。", true); return; }
            await SwitchSource(root);
        }
        catch (Exception) { Message("无法打开所选文件夹，请确认该目录仍可访问。", true); }
        finally { dialogOpen = false; }
    }
    async Task Export()
    {
        if (testing || !persist || dialogOpen || s.Result == null || s.Page is not (Screen.Detail or Screen.Sessions)) return;
        if (s.Page == Screen.Sessions && s.Sessions().Length == 0) return;
        dialogOpen = true;
        try
        {
            var text = Csv.Render(s);
            var name = s.Page == Screen.Detail ? "turns" : "sessions";
            using var file = await StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
            {
                Title = "导出当前结果",
                SuggestedFileName = $"Codex-{name}-{DateTime.Today:yyyy-MM-dd}.csv",
                DefaultExtension = "csv",
                FileTypeChoices = [new FilePickerFileType("CSV") { Patterns = ["*.csv"] }],
                ShowOverwritePrompt = true
            });
            if (file == null) return;
            await using (var stream = await file.OpenWriteAsync())
            {
                await Csv.WriteAsync(stream, text);
            }
            Message(s.Names.Mask ? "已导出匿名 CSV。" : "已导出 CSV。");
        }
        catch (Exception) { Message("无法保存 CSV。请关闭占用文件的应用或选择其他位置。", true); }
        finally { dialogOpen = false; }
    }
    Border? sidePanel, topPanel;
    StackPanel? notices;
    Action? refreshSessions;
    void RefreshNotices()
    {
        if (notices == null) return;
        notices.Children.Clear();
        if (offline != null && s.Result != null)
            notices.Children.Add(Notice(offline + "  当前显示上次成功读取的快照。", true, false));
        else if (s.Result?.Report.Failures is > 0)
            notices.Children.Add(Notice($"有 {s.Result.Report.Failures:N0} 个文件未能读取，统计可能不完整。"
                + (s.Preferences.AutoRefresh ? "前台会自动重试。" : "可手动刷新重试。"), true, false));
        if (s.Notice != null) notices.Children.Add(Notice(s.Notice, s.Alert, true));
        notices.IsVisible = notices.Children.Count != 0;
    }
    // Keep the original TextBox attached. Replacing it ends an IME composition, even if text
    // and the selection are restored afterwards.
    void RefreshVisiblePage()
    {
        if (s.Page == Screen.Sessions && search?.IsKeyboardFocusWithin == true && refreshSessions != null
            && topPanel != null && sidePanel != null)
        {
            refreshSessions();
            RefreshNotices();
            topPanel.Child = Header();
            sidePanel.Child = Sidebar();
            return;
        }
        Draw(true);
    }
    internal void Draw(bool preserve = false)
    {
        if (closed || redrawing) return;
        redrawing = true;
        try
        {
            var y = preserve ? scroll?.Offset.Y ?? 0 : 0;
            var focused = preserve && search?.IsKeyboardFocusWithin == true;
            var selectionStart = search?.SelectionStart ?? 0;
            var selectionEnd = search?.SelectionEnd ?? 0;
            Palette.Dark = ActualThemeVariant == ThemeVariant.Dark;
            Background = Palette.Background;
            Foreground = Palette.Text;
            search = null;
            refreshSessions = null;
            clocks.Clear();
            observed.Clear();
            // Release text controls holding per-turn summaries when leaving a detail page.
            turnTable = expandedPanel = null;
            sidePanel = new Border { Child = Sidebar() };
            notices = V(16);
            RefreshNotices();
            var content = V(16, notices);
            if (s.Page == Screen.Settings) content.Children.Add(Settings());
            else if (s.Result == null || !s.Result.Sessions.Any(a => a.Turns.Count > 0)) content.Children.Add(GetStarted());
            else if (s.Page == Screen.Monitor) content.Children.Add(MonitorView());
            else if (s.Board.Rows.Length == 0 && s.Page != Screen.Detail) content.Children.Add(NoMatches());
            else content.Children.Add(s.Page switch
            {
                Screen.Sessions => Sessions(),
                Screen.Projects => Breakdown(true),
                Screen.Models => Breakdown(false),
                Screen.Detail => Detail(),
                Screen.Timeline => Timeline(),
                _ => Home()
            });
            scroll = Scroll(content.Margin(24, 0, 24, 24)).Id("scroll");
            topPanel = new Border { Child = Header(), Margin = new Thickness(24, 21, 24, 17) };
            surface.Child = Cols("188,1,*", sidePanel, Line(true), Rows("auto,*", topPanel, scroll));
            if (focused && search is { } next)
            {
                Dispatcher.UIThread.Post(() =>
                {
                    if (closed || search != next) return;
                    next.Focus();
                    next.SelectionStart = selectionStart; next.SelectionEnd = selectionEnd;
                }, DispatcherPriority.Loaded);
            }
            if (y > 0) Restore(y);
        }
        finally { redrawing = false; }
    }
    void Restore(double y)
    {
        var current = scroll;
        Dispatcher.UIThread.Post(() =>
        {
            if (!closed && current != null && scroll == current) current.Offset = new Vector(0, y);
        }, DispatcherPriority.Loaded);
    }
    Control Notice(string msg, bool error, bool dismiss)
    {
        var tint = error ? Palette.Warn : Palette.Green;
        return Box(Cols("25,*,auto", Ui.Icon(error ? "circle-alert" : "circle-check", tint, 17),
            T(msg, 13, tint, false, true), dismiss ? Click(Ui.Icon("x", tint, 15), () => Change(() => { }, preserve: true), "关闭提示", false).Size(24, 24) : new Border()),
            Palette.Fade(tint, .08), 10, 14, 9);
    }
    Control Sidebar()
    {
        var mark = H(3, Bar(9), Bar(19), Bar(14)).Align(HorizontalAlignment.Center);
        static Border Bar(int height) => new() { Width = 4, Height = height, Background = Brushes.White, CornerRadius = new(2) };
        var logo = Cols("43,*", Box(mark, Palette.Hex("5269EB"), 10).Size(34, 34).Align(), T("Codex Stats", 18, null, true)).Margin(9, 8, 2, 26);
        var nav = V(5);
        var active = s.Monitoring ? Screen.Monitor : s.Page == Screen.Detail ? Screen.Sessions : s.Page == Screen.Timeline ? Screen.Home : s.Page;
        Button Destination((Screen screen, string name, string icon) d)
        {
            bool on = d.screen == active; var color = on ? Palette.Blue : Palette.Text;
            var b = Click(H(13, Ui.Icon(d.icon, color, 18), T(d.name, 14, color, on)).Margin(13, 0, 0, 0), () => Go(d.screen), d.name, true, on ? Palette.Wash : Brushes.Transparent, 9);
            return b.Size(h: 43).Id("nav-" + d.screen);
        }
        foreach (var i in new[] { 0, 5, 1, 2, 3 }) nav.Children.Add(Destination(destinations[i]));
        string[] scopes = ["主会话", "子任务与审查", "全部类型"];
        var scope = Menu(scopes[(int)s.Filters.Scope], "inbox", Enum.GetValues<SourceScope>().Select(f => (
            scopes[(int)f], s.Filters.Scope == f, (Action)(() => Change(() => s.SetScope(f), true))))).Id("scope");
        scope.HorizontalAlignment = HorizontalAlignment.Stretch;
        var check = Box(s.Filters.Archive ? Ui.Icon("check", Brushes.White, 12) : new Border(), s.Filters.Archive ? Palette.Hex("5067EB") : Palette.Panel, 4, 0, 0, s.Filters.Archive ? null : Palette.Muted).Size(15, 15);
        var archive = Click(H(8, check, T("包含已归档会话", 12.5, Palette.Muted)), () => Change(() => s.SetArchive(!s.Filters.Archive), true), "包含已归档会话", false).Size(h: 25).Id("archive");
        string source = s.Preferences.CustomRoot == null ? "本机" : "自选目录";
        status = Hint(s.Busy ? "正在扫描…" : offline != null ? "目录不可用" : s.LastScan is DateTimeOffset t ?
            $"{source}  ·  {t.LocalDateTime:HH:mm:ss} {(s.Preferences.AutoRefresh ? "更新" : "已暂停")}" : source + "  ·  等待读取");
        var bottom = s.Monitoring
            ? V(8, Hint("监控范围"), T("全部会话", 14, null, true), Hint("含子任务与归档")).Margin(8, 0, 8, 18)
            : V(10, Hint("统计范围"), scope, archive).Margin(8, 0, 8, 18);
        return Box(Rows("auto,auto,*,auto,auto,auto,auto", logo, nav, new Border(), bottom, Line().Margin(8, 0, 8, 9), Destination(destinations[4]),
            Cols("15,*", Dot(offline != null ? Palette.Warn : s.Busy || !s.Preferences.AutoRefresh ? Palette.Gold : Palette.Green, 7).Align(), status).Margin(9, 10, 0, 4)),
            Palette.Rail, 0, 12, 17);
    }
    Control Header()
    {
        var right = H(8);
        var mask = Button("", s.Names.Mask ? "eye-off" : "eye", Privacy, s.Names.Mask, s.Names.Mask ? "显示标题和项目  Ctrl+Shift+P" : "隐藏标题和项目  Ctrl+Shift+P").Id("mask");
        var refresh = Button("", "refresh-cw", () => _ = Refresh(), false, "刷新  Ctrl+R").Id("refresh");
        refresh.IsEnabled = !s.Busy;
        if (s.Page == Screen.Settings) right.Children.Add(Button("使用指南", "circle-help", OpenGuide, false, "打开本地指南  F1").Id("guide"));
        if (s.Page == Screen.Detail && s.Detail() is Row row)
        {
            right.Children.Add(PinButton(row.Session.Id, "pin-detail"));
            right.Children.Add(mask);
            right.Children.Add(Button("导出明细", "download", () => _ = Export(), false, "导出当前逐轮明细  Ctrl+E").Id("export-turns"));
            return V(10, Cols("auto,*,auto", Button(destinations.FirstOrDefault(d => d.screen == s.Origin).name ?? "返回", "chevron-left", Back).Id("back"),
                Hint("  /   " + s.Names.Project(row.Session)).Margin(7), right),
                T(s.Names.Title(row.Session), 23, null, true).Tip(s.Names.Title(row.Session)));
        }
        if (s.Page == Screen.Timeline)
        {
            if (s.Timeline.Count > 0)
            {
                void Set(int n) => Change(() => s.TimelineIndex = Math.Clamp(n, 0, s.Timeline.Count - 1));
                var dates = s.Timeline.Keys.ToArray();
                string Caption(DateOnly d) => d.ToString("yyyy 年 M 月 d 日 ddd", CultureInfo.GetCultureInfo("zh-CN"));
                var prev = Button("", "chevron-left", () => Set(s.TimelineIndex - 1), false, "上一天").Id("previous-day");
                var next = Button("", "chevron-right", () => Set(s.TimelineIndex + 1), false, "下一天").Id("next-day");
                prev.IsEnabled = s.TimelineIndex > 0; next.IsEnabled = s.TimelineIndex < dates.Length - 1;
                right.Children.Add(prev);
                right.Children.Add(Menu(Caption(dates[s.TimelineIndex]), null, dates.Select((d, i) => (Caption(d), i == s.TimelineIndex, (Action)(() => Set(i)))), 195));
                right.Children.Add(next);
            }
            right.Children.Add(mask); right.Children.Add(Button("返回", "arrow-left", Back).Id("back"));
        }
        else
        {
            if (s.Page == Screen.Monitor) right.Children.Add(RefreshControl());
            else if (s.Page != Screen.Settings)
            {
                var projects = s.Board.ProjectKeys.OrderBy(s.Names.Project).Select(k => (s.Names.Project(k), k == s.Filters.Project, (Action)(() => Project(k)))).ToList();
                projects.Insert(0, ("全部项目", s.Filters.Project == null, () => Project(null)));
                right.Children.Add(Menu(s.Filters.Project == null ? "全部项目" : s.Names.Project(s.Filters.Project), "folder", projects, 121).Id("project"));
                string[] ranges = ["今天", "昨天", "最近 7 天", "最近 30 天", "全部时间", "自定义日期"];
                void Date(SpanChoice v) { if (v == SpanChoice.Custom) _ = CustomDates(); else Change(() => s.SetDate(v), true); }
                right.Children.Add(Menu(ranges[(int)s.Filters.Period], "calendar", Enum.GetValues<SpanChoice>().Select(
                    v => (ranges[(int)v], v == s.Filters.Period, (Action)(() => Date(v))))).Id("date"));
            }
            right.Children.Add(mask); right.Children.Add(refresh);
        }
        var subtitle = s.Page switch
        {
            Screen.Settings => "本地日志、显示选项与估算规则",
            Screen.Timeline => "按本地时间切分跨日任务",
            Screen.Monitor => offline != null ? "目录不可用，当前显示上次成功读取的快照" :
                s.Preferences.AutoRefresh ? "前台每 5 秒检查日志变化  ·  计时按秒更新" : $"自动刷新已暂停  ·  计时停在 {DisplayTime.LocalDateTime:HH:mm:ss}",
            _ => s.Board.Range + (s.Filters.Hour is HourSlot h ? $"  ·  {h.Caption}" : "")
        };
        return Cols("*,auto", V(3, T(s.Title, 24, null, true), Hint(subtitle)), right);
    }
    void Project(string? key) => Change(() => { s.Filters.Project = key; s.Recalculate(); });
    async Task CustomDates()
    {
        if (dialogOpen) return;
        dialogOpen = true;
        try
        {
            var dialog = new Window
            {
                Title = "自定义日期",
                Width = 445,
                Height = 236,
                CanResize = false,
                ShowInTaskbar = false,
                Background = Palette.Panel,
                FontFamily = Ui.Font,
                WindowStartupLocation = WindowStartupLocation.CenterOwner
            };
            CalendarDatePicker DatePicker(DateOnly day) => new() { SelectedDate = day.ToDateTime(TimeOnly.MinValue), SelectedDateFormat = CalendarDatePickerFormat.Custom, CustomDateFormatString = "yyyy-MM-dd", HorizontalAlignment = HorizontalAlignment.Stretch };
            var start = DatePicker(s.Board.Start); var end = DatePicker(s.Board.End);
            var notice = T("包含开始与结束日期，按轮次开始时间筛选。", 12, Palette.Muted);
            void Submit()
            {
                if (start.SelectedDate is not DateTime a || end.SelectedDate is not DateTime b || a > b)
                { notice.Foreground = Palette.Warn; notice.Text = "请填写两个有效日期，结束日期须晚于或等于开始日期。"; return; }
                s.Filters.Start = DateOnly.FromDateTime(a); s.Filters.End = DateOnly.FromDateTime(b);
                dialog.Close(true);
            }
            dialog.Content = V(16, T("选择日期范围", 18, null, true), Cols("*,16,*", V(5, Hint("开始日期"), start), new Border(), V(5, Hint("结束日期"), end)),
                notice, H(8, Button("取消", "", () => dialog.Close(false)), Button("应用", "check", Submit, true)).Align(HorizontalAlignment.Right)).Margin(22, 18, 22, 18);
            dialog.KeyDown += (_, e) => { if (e.Key == Key.Escape) dialog.Close(false); };
            if (await dialog.ShowDialog<bool>(this)) Change(() => s.SetDate(SpanChoice.Custom), true);
        }
        finally { dialogOpen = false; }
    }
    Control GetStarted()
    {
        if (s.Busy)
            return Card(V(16, Glyph("database", Palette.Blue, 50).Align(HorizontalAlignment.Center),
                T("正在读取本地会话", 20, null, true).Align(HorizontalAlignment.Center),
                Hint("首次扫描需要一些时间，之后只更新变化的日志。").Align(HorizontalAlignment.Center),
                new ProgressBar { IsIndeterminate = true, Width = 280, Height = 4 }).Margin(0, 64, 0, 62));
        var title = offline != null ? "找不到可用的 Codex 日志" : "还没有可统计的任务";
        var intro = offline ?? "在 Codex 中完成一轮对话后刷新，或打开另一份会话备份。";
        var actions = H(10, Button("选择日志目录", "folder-open", () => _ = PickFolder(), true).Id("choose-folder"),
            Button("重试", "refresh-cw", () => _ = Refresh()), Button("数据与计价", "sliders-horizontal", () => Go(Screen.Settings)));
        if (s.Preferences.CustomRoot != null) actions.Children.Add(Button("切回本机", "laptop", () => _ = SwitchSource(null)));
        return Card(V(15, Glyph("folder-open", Palette.Blue, 52).Align(HorizontalAlignment.Center),
            T(title, 21, null, true).Align(HorizontalAlignment.Center), T(intro, 14, Palette.Muted, false, true).Align(HorizontalAlignment.Center),
            Box(T(s.Names.Mask ? "目录已隐藏" : s.Source, 13, Palette.Muted), Palette.Subtle, 7, 12, 8).Align(HorizontalAlignment.Center),
            actions.Align(HorizontalAlignment.Center).Margin(0, 8, 0, 0),
            Hint("只读取日志和统计字段，无需登录或填写 API Key。").Align(HorizontalAlignment.Center)).Margin(0, 55, 0, 55));
    }
    Control NoMatches() => Card(V(14, Glyph("calendar", Palette.Blue, 42).Align(HorizontalAlignment.Center),
        T("当前筛选下没有任务", 19, null, true).Align(HorizontalAlignment.Center),
        Hint("可调整日期、项目和会话类型，或查看全部记录。").Align(HorizontalAlignment.Center),
        Button("查看全部记录", "filter", () => Change(s.ShowAll, true), true).Id("show-all").Align(HorizontalAlignment.Center)).Margin(0, 52, 0, 52));
}
