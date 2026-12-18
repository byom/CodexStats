using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Themes.Fluent;
using Avalonia.Styling;
using System.Globalization;

namespace CodexStats.Desktop;

internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("zh-CN");
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("zh-CN");
        return AppBuilder.Configure<StatsApp>().UsePlatformDetect().StartWithClassicDesktopLifetime(args);
    }
}

public sealed class StatsApp : Application
{
    public override void Initialize() => Styles.Add(new FluentTheme());
    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            if (desktop.Args is ["--self-test"])
            {
                SmokeCheck.Start(desktop);
                base.OnFrameworkInitializationCompleted();
                return;
            }
            var state = new State(Preferences.Read());
            ApplyTheme(state.Preferences.Theme);
            desktop.MainWindow = new StatsWindow(state);
        }
        base.OnFrameworkInitializationCompleted();
    }
    internal static void ApplyTheme(string theme)
    {
        if (Current != null) Current.RequestedThemeVariant = theme switch { "dark" => ThemeVariant.Dark, "light" => ThemeVariant.Light, _ => ThemeVariant.Default };
    }
}
