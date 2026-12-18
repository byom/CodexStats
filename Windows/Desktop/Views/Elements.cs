using System.Text.Json;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace CodexStats.Desktop;

internal static class Palette
{
    internal static bool Dark;
    static readonly Dictionary<string, IBrush> colors = [];
    public static IBrush Hex(string color) => colors.TryGetValue(color, out var b) ? b : colors[color] = new SolidColorBrush(Color.Parse("#" + color));
    public static IBrush Tone(string normal, string dark) => Hex(Dark ? dark : normal);
    public static IBrush Background => Tone("F6F8FC", "15171F");
    public static IBrush Panel => Tone("FFFFFF", "20232E");
    public static IBrush Rail => Tone("EEF1F8", "191C25");
    public static IBrush Rule => Tone("E3E8F1", "343B49");
    public static IBrush Text => Tone("1A2132", "F5F7FF");
    public static IBrush Muted => Tone("5F6A80", "ADB6CB");
    public static IBrush Wash => Tone("E2E9FF", "303C66");
    public static IBrush Subtle => Tone("F3F6FB", "2A2F3E");
    public static IBrush Blue => Tone("455EE1", "91A5FF");
    public static IBrush Green => Tone("0E9883", "50CFB4");
    public static IBrush Amber => Tone("BC6C0F", "F6B861");
    public static IBrush Gold => Tone("E99832", "FFC361");
    public static IBrush Purple => Tone("8460D6", "B79AFD");
    public static IBrush Warn => Tone("AD462C", "FFA089");
    public static IBrush[] Series => [Blue, Green, Gold, Purple, Tone("D86088", "F998B9"), Tone("5098D9", "72B8EB")];
    public static IBrush For(Metric m) => m switch { Metric.Time => Blue, Metric.Tokens => Green, _ => Amber };
    public static IBrush Fade(IBrush brush, double opacity) => new SolidColorBrush(((ISolidColorBrush)brush).Color, opacity);
}

internal static class Ui
{
    public static FontFamily Font => OperatingSystem.IsWindows()
        ? new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI, Microsoft YaHei, Segoe UI")
        : OperatingSystem.IsMacOS() ? new FontFamily("PingFang SC, Helvetica Neue") : FontFamily.Default;
    internal static TextBlock T(string text, double size = 14, IBrush? color = null, bool bold = false, bool wrap = false)
        => new()
        {
            Text = text,
            FontSize = size,
            Foreground = color ?? Palette.Text,
            FontWeight = bold ? FontWeight.SemiBold : FontWeight.Normal,
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = wrap ? 0 : 1,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis
        };
    internal static TextBlock Hint(string text) => T(text, 12, Palette.Muted);
    internal static TextBlock Num(string text, double size = 14, IBrush? color = null, bool bold = false)
    {
        var b = T(text, size, color, bold);
        b.TextAlignment = TextAlignment.Right;
        return b;
    }
    internal static T Id<T>(this T c, string id) where T : Control
    {
        AutomationProperties.SetAutomationId(c, id); return c;
    }
    internal static T Tip<T>(this T c, string? text) where T : Control
    {
        if (!string.IsNullOrWhiteSpace(text)) ToolTip.SetTip(c, text);
        return c;
    }
    internal static T Align<T>(this T c, HorizontalAlignment h = HorizontalAlignment.Left) where T : Control
    { c.HorizontalAlignment = h; c.VerticalAlignment = VerticalAlignment.Center; return c; }
    internal static T Size<T>(this T c, double? w = null, double? h = null) where T : Control
    { if (w.HasValue) c.Width = w.Value; if (h.HasValue) c.Height = h.Value; return c; }
    internal static T Margin<T>(this T c, double left, double top = 0, double right = 0, double bottom = 0) where T : Control
    { c.Margin = new Thickness(left, top, right, bottom); return c; }
    internal static Grid Cols(string spec, params Control[] children)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions(spec) };
        for (int i = 0; i < children.Length; i++) { Grid.SetColumn(children[i], i); g.Children.Add(children[i]); }
        return g;
    }
    internal static Grid Rows(string spec, params Control[] children)
    {
        var g = new Grid { RowDefinitions = new RowDefinitions(spec) };
        for (int i = 0; i < children.Length; i++) { Grid.SetRow(children[i], i); g.Children.Add(children[i]); }
        return g;
    }
    internal static StackPanel Stack(bool horiz, double spacing, params Control[] children)
    {
        var p = new StackPanel { Orientation = horiz ? Orientation.Horizontal : Orientation.Vertical, Spacing = spacing };
        if (horiz) p.VerticalAlignment = VerticalAlignment.Center;
        foreach (var c in children) p.Children.Add(c); return p;
    }
    internal static StackPanel V(double space, params Control[] c) => Stack(false, space, c);
    internal static StackPanel H(double space, params Control[] c) => Stack(true, space, c);
    internal static Border Box(Control c, IBrush? bg = null, double r = 0, double px = 0, double? py = null, IBrush? border = null)
        => new()
        {
            Child = c,
            Background = bg,
            CornerRadius = new CornerRadius(r),
            Padding = new Thickness(px, py ?? px),
            BorderBrush = border,
            BorderThickness = new Thickness(border == null ? 0 : 1)
        };
    internal static Border Card(Control c, double pad = 18) => Box(c, Palette.Panel, 14, pad, pad, Palette.Rule);
    internal static Border Line(bool vertical = false) => new()
    { Width = vertical ? 1 : double.NaN, Height = vertical ? double.NaN : 1, Background = Palette.Rule };
    internal static Border Dot(IBrush c, double size = 8) => new() { Width = size, Height = size, CornerRadius = new(size), Background = c, VerticalAlignment = VerticalAlignment.Center };
    public static ScrollViewer Scroll(Control c) => new()
    {
        Content = c,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        AllowAutoHide = true
    };
    static readonly Lazy<Dictionary<string, string[]>> shapes = new(() =>
    {
        using var data = typeof(Ui).Assembly.GetManifestResourceStream("CodexStats.Desktop.Assets.Icons.json")!;
        return JsonSerializer.Deserialize<Dictionary<string, string[]>>(data)!;
    });
    internal static Control Icon(string name, IBrush? color = null, double size = 17)
    {
        var canvas = new Canvas { Width = 24, Height = 24 };
        foreach (var path in shapes.Value[name])
            canvas.Children.Add(new Avalonia.Controls.Shapes.Path
            { Data = Geometry.Parse(path), Stroke = color ?? Palette.Muted, StrokeThickness = 1.95, StrokeLineCap = PenLineCap.Round, StrokeJoin = PenLineJoin.Round });
        return new Viewbox { Width = size, Height = size, Child = canvas, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
    }
    internal static Control Glyph(string icon, IBrush color, double size = 32)
        => Box(Icon(icon, color, size * .53), Palette.Fade(color, .1), 9).Size(size, size).Align();
    internal static Control Badge(string label, IBrush color) => Box(T(label, 11.5, color, true), Palette.Fade(color, .11), 6, 8, 3).Align();
    internal static Button Click(Control child, Action action, string? label = null, bool full = true, IBrush? bg = null, int radius = 7)
    {
        var b = new Button
        {
            Content = child,
            Padding = new(0),
            Margin = new(0),
            HorizontalAlignment = full ? HorizontalAlignment.Stretch : HorizontalAlignment.Left,
            HorizontalContentAlignment = full ? HorizontalAlignment.Stretch : HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Background = bg ?? Brushes.Transparent,
            BorderThickness = new Thickness(0),
            BorderBrush = Brushes.Transparent,
            MinHeight = 0,
            MinWidth = 0,
            CornerRadius = new(radius),
            Cursor = new Cursor(StandardCursorType.Hand)
        };
        if (!string.IsNullOrEmpty(label)) AutomationProperties.SetName(b, label);
        b.Click += (_, _) => action();
        return b;
    }
    internal static Button Button(string name, string icon, Action action, bool selected = false, string? tooltip = null)
    {
        IBrush c = selected ? Palette.Blue : Palette.Text;
        var controls = new List<Control>();
        if (icon.Length > 0) controls.Add(Icon(icon, c, 16));
        if (name.Length > 0) controls.Add(T(name, 13, c, true));
        var b = Click(H(7, controls.ToArray()), action, tooltip ?? name, false, selected ? Palette.Wash : Palette.Panel, 8);
        b.Padding = new Thickness(11, 0); b.Height = 35; b.BorderThickness = new Thickness(1); b.BorderBrush = Palette.Rule;
        b.VerticalAlignment = VerticalAlignment.Center;
        return b.Tip(tooltip);
    }
    internal static Button Link(string text, Action click, string? icon = null)
    {
        var content = icon == null ? (Control)T(text, 13, Palette.Blue, true) : H(5, Icon(icon, Palette.Blue, 15), T(text, 13, Palette.Blue, true));
        return Click(content, click, text, false).Size(h: 28).Align();
    }
    internal static bool MenuOpen { get; private set; }
    internal static Button Menu(string text, string? icon, IEnumerable<(string label, bool selected, Action choose)> rows, double maxWidth = 170)
    {
        var title = T(text, 13, Palette.Text, true);
        title.MaxWidth = maxWidth;
        var content = icon == null ? H(9, title, Icon("chevron-down", null, 14)) : H(8, Icon(icon, Palette.Text, 16), title, Icon("chevron-down", null, 14));
        var result = Click(content, () => { }, text, false, Palette.Panel, 8);
        result.Height = 35; result.VerticalAlignment = VerticalAlignment.Center; result.Padding = new(11, 0); result.BorderThickness = new(1); result.BorderBrush = Palette.Rule;
        // Construct the menu on demand, so large project lists do not slow down every redraw.
        result.Click += (_, _) =>
        {
            var panel = new StackPanel { Spacing = 2 };
            var scroll = Scroll(panel).Size(w: 245);
            scroll.MaxHeight = 344;
            var popup = new Flyout { Placement = PlacementMode.BottomEdgeAlignedRight, Content = scroll };
            foreach (var (caption, chosen, choose) in rows)
            {
                var item = Cols("*,20", T(caption, 13, chosen ? Palette.Blue : Palette.Text, chosen), chosen ? Icon("check", Palette.Blue, 16) : new Border());
                var button = Click(item, () => { popup.Hide(); choose(); }, caption, true, chosen ? Palette.Wash : Brushes.Transparent);
                button.Padding = new(10, 8); button.Tip(caption); panel.Children.Add(button);
            }
            popup.Opened += (_, _) => MenuOpen = true;
            popup.Closed += (_, _) => MenuOpen = false;
            popup.ShowAt(result);
        };
        return result;
    }
    internal static Control Segment(Metric picked, Action<Metric> change)
    {
        var panel = H(3);
        foreach (var metric in Enum.GetValues<Metric>())
        {
            var active = metric == picked;
            var b = Click(T(Format.Label(metric), 12.5, active ? Palette.Text : Palette.Muted, active), () => change(metric),
                Format.Label(metric), false, active ? Palette.Panel : Brushes.Transparent, 6).Size(w: 55, h: 28);
            b.Id("metric-" + metric); panel.Children.Add(b);
        }
        return Box(panel, Palette.Subtle, 9, 3).Align(HorizontalAlignment.Right);
    }
    internal static Control Meter(double fraction, IBrush tint, double h = 5)
    {
        double f = double.IsNaN(fraction) ? 0 : Math.Clamp(fraction, 0, 1);
        var fill = new Border { Background = tint, CornerRadius = new(h / 2), Height = h };
        var grid = new Grid { ColumnDefinitions = { new ColumnDefinition(f, GridUnitType.Star), new ColumnDefinition(1 - f, GridUnitType.Star) } };
        grid.Children.Add(fill);
        return Box(grid, Palette.Fade(tint, .12), h / 2).Size(h: h);
    }
}
