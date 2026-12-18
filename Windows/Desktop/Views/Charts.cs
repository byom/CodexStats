using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using static CodexStats.Desktop.Ui;

namespace CodexStats.Desktop;

internal sealed class Spark(double[] values, IBrush brush) : Control
{
    public override void Render(DrawingContext context)
    {
        if (values.Length == 0) return;
        var max = values.Max();
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 2 || h < 2 || max <= 0) return;
        var step = w / Math.Max(1, values.Length - 1);
        var points = values.Select((x, i) => new Point(i * step, h - 2 - x / max * (h - 4))).ToArray();
        var pen = new Pen(brush, 1.65, lineCap: PenLineCap.Round);
        var area = new StreamGeometry();
        using (var path = area.Open())
        {
            path.BeginFigure(new Point(0, h), true);
            foreach (var p in points) path.LineTo(p);
            path.LineTo(new Point(w, h)); path.EndFigure(true);
        }
        context.DrawGeometry(Palette.Fade(brush, .09), null, area);
        for (int i = 1; i < points.Length; i++) context.DrawLine(pen, points[i - 1], points[i]);
    }
}

internal sealed class Ring(double[] values, IBrush[] brushes) : Control
{
    public override void Render(DrawingContext d)
    {
        var center = new Point(Bounds.Width / 2, Bounds.Height / 2);
        double size = Math.Min(Bounds.Width, Bounds.Height);
        var radius = size * .436; var width = size * .114;
        if (radius <= 1) return;
        var sum = values.Sum();
        if (sum == 0) { d.DrawEllipse(null, new Pen(Palette.Rule, width), center, radius, radius); return; }
        double a = -Math.PI / 2;
        for (int i = 0; i < values.Length; i++)
        {
            if (values[i] <= 0) continue;
            var delta = values[i] / sum * 2 * Math.PI;
            var gap = Math.Min(.017, delta * .08);
            Point Pos(double angle) => new(center.X + radius * Math.Cos(angle), center.Y + radius * Math.Sin(angle));
            var path = new StreamGeometry();
            using (var stream = path.Open())
            {
                stream.BeginFigure(Pos(a + gap), false);
                stream.ArcTo(Pos(a + delta - gap), new Size(radius, radius), 0, delta - 2 * gap > Math.PI, SweepDirection.Clockwise);
                stream.EndFigure(false);
            }
            d.DrawGeometry(null, new Pen(brushes[i % brushes.Length], width), path);
            a += delta;
        }
    }
}

internal sealed class Plot : Control
{
    internal readonly PointData[] Data;
    readonly Metric metric;
    readonly Action<int> action;
    readonly int selected;
    readonly double maximum;
    readonly double[] numbers;
    int hot = -1;
    const double Left = 57, Right = 7, Top = 13, Bottom = 28;
    double Step => Math.Max(0, Bounds.Width - Left - Right) / Math.Max(1, Data.Length);
    public Plot(PointData[] data, Metric metric, Action<int> activate, int selected = -1)
    {
        Data = data; this.metric = metric; action = activate; this.selected = selected;
        Focusable = true;
        numbers = data.Select(s => s.Stats.Value(metric) ?? 0).ToArray();
        maximum = Nice(numbers.DefaultIfEmpty().Max());
        Cursor = new Cursor(StandardCursorType.Hand);
    }
    double Nice(double max)
    {
        if (max <= 0) return 4;
        double scale = metric == Metric.Time ? max switch { >= 14400000 => 3600000, >= 240000 => 60000, >= 4000 => 1000, _ => 1 } : 1;
        double step = max / 4 / scale;
        double power = Math.Pow(10, Math.Floor(Math.Log10(step)));
        return new[] { 1, 1.25, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10, 12 }.First(n => n * power >= step) * power * scale * 4;
    }
    private int Hit(Point p) => p.X < Left || p.X >= Bounds.Width - Right || p.Y < 0 || p.Y >= Bounds.Height || Step == 0 ? -1 : Math.Clamp((int)((p.X - Left) / Step), 0, Data.Length - 1);
    protected override void OnPointerMoved(PointerEventArgs e)
    {
        var i = Data.Length > 0 ? Hit(e.GetPosition(this)) : -1;
        if (i != hot) { hot = i; InvalidateVisual(); }
    }
    protected override void OnPointerExited(PointerEventArgs e) { hot = -1; InvalidateVisual(); }
    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        if (Data.Length == 0 || !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        var i = Hit(e.GetPosition(this));
        if (i >= 0 && Data[i].Items.Length > 0) { e.Handled = true; action(i); }
    }
    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (Data.Length == 0) return;
        if (e.Key is Key.Left or Key.Right)
        { hot = Math.Clamp(hot + (e.Key == Key.Left ? -1 : 1), 0, Data.Length - 1); InvalidateVisual(); e.Handled = true; }
        if (e.Key == Key.Enter && hot >= 0 && Data[hot].Items.Length > 0) { action(hot); e.Handled = true; }
    }
    static FormattedText Text(string text, IBrush color, double size = 11.5, bool bold = false) => new(text,
        CultureInfo.CurrentCulture, FlowDirection.LeftToRight, new Typeface(Ui.Font, FontStyle.Normal, bold ? FontWeight.SemiBold : FontWeight.Normal), size, color);
    public override void Render(DrawingContext d)
    {
        if (Data.Length == 0 || Step <= 0) return;
        var w = Bounds.Width; var h = Bounds.Height;
        if (h < 65) return;
        d.FillRectangle(Brushes.Transparent, new Rect(Bounds.Size));
        var plot = h - Bottom - Top;
        var pen = new Pen(Palette.Rule, 1, new DashStyle([3, 3], 0));
        for (var i = 0; i <= 4; i++)
        {
            var y = Top + plot * i / 4;
            d.DrawLine(pen, new Point(Left, y), new Point(w - Right, y));
            var label = Text(Format.Axis(metric, maximum * (4 - i) / 4), Palette.Muted);
            d.DrawText(label, new Point(Math.Max(0, Left - label.Width - 10), y - label.Height / 2));
        }
        var every = Math.Max(1, (int)Math.Ceiling(48 / Step));
        var bar = Math.Max(1, Math.Min(46, Step * (Data.Length > 14 ? .7 : .54)));
        int highlight = hot >= 0 ? hot : selected;
        for (int i = 0; i < Data.Length; i++)
        {
            var x = Left + Step * (i + .5);
            var height = plot * numbers[i] / maximum;
            if (height > 0)
            {
                height = Math.Max(2, height);
                var color = Palette.For(metric);
                var rect = new Rect(x - bar / 2, h - Bottom - height, bar, height);
                var r = Math.Min(Math.Min(5, bar * .22), height / 2);
                d.DrawRectangle(highlight < 0 || i == highlight ? color : Palette.Fade(color, .38), null,
                    new RoundedRect(rect, r, r, 0, 0));
            }
            if (i % every == 0)
            {
                var label = Text(Data[i].Label, Palette.Muted);
                d.DrawText(label, new Point(Math.Min(x - label.Width / 2, w - label.Width - 1), h - 20));
            }
        }
        if (hot >= 0 && hot < Data.Length)
        {
            var item = Data[hot];
            var caption = Text(item.Caption, Palette.Muted, 11.5);
            var value = item.Items.Length == 0 ? "无任务" : item.Stats.Display(metric);
            if (metric == Metric.Tokens && item.Stats.Measured != 0)
                value = item.Stats.Total >= 1000 ? $"{value}  ·  {item.Stats.TokenTip}" : item.Stats.TokenTip;
            var amount = Text(value, Palette.Text, 14, true);
            var box = Math.Max(115, Math.Max(caption.Width, amount.Width) + 26);
            var x = Math.Min(w - box - 3, Math.Max(3, Left + (hot + .5) * Step - box / 2));
            d.DrawRectangle(Palette.Panel, new Pen(Palette.Rule, 1), new Rect(x, 3, box, 53), 8, 8);
            d.DrawText(caption, new Point(x + 12, 9)); d.DrawText(amount, new Point(x + 12, 26));
        }
    }
}
