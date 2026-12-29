using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace OptiFin.App.Controls;

/// <summary>Éléments côte à côte, à la ligne quand la place manque ; centrés en hauteur sur leur ligne.</summary>
public sealed partial class WrapPanel : Panel
{
    public double Gap { get; set; } = 10;

    protected override Size MeasureOverride(Size available) => Place(available, arrange: false);

    protected override Size ArrangeOverride(Size final)
    {
        Place(final, arrange: true);
        return final;
    }

    private Size Place(Size size, bool arrange)
    {
        double x = 0, y = 0, line = 0, widest = 0;
        var row = new List<(UIElement Child, double X)>();
        void EndLine()
        {
            if (arrange) foreach (var (c, cx) in row) c.Arrange(new Rect(cx, y + (line - c.DesiredSize.Height) / 2, c.DesiredSize.Width, c.DesiredSize.Height));
            row.Clear();
        }
        foreach (var child in Children)
        {
            if (!arrange) child.Measure(new Size(size.Width, double.PositiveInfinity));
            var desired = child.DesiredSize;
            if (desired.Width == 0) continue;
            if (x > 0 && x + desired.Width > size.Width + 0.5)
            {
                EndLine();
                y += line + Gap;
                x = line = 0;
            }
            row.Add((child, x));
            x += desired.Width + Gap;
            line = Math.Max(line, desired.Height);
            widest = Math.Max(widest, x - Gap);
        }
        EndLine();
        return new Size(widest, y + line);
    }
}

/// <summary>Grille d'affiches : autant de colonnes que possible, étirées pour remplir toute la largeur.</summary>
public sealed partial class CardGrid : Panel
{
    public double MinItemWidth { get; set; } = 156;
    public double Gap { get; set; } = 16;
    public double RowGap { get; set; } = 20;

    private (int Columns, double Width) Layout(double width)
    {
        if (double.IsInfinity(width)) width = 1200;
        var columns = Math.Max(1, (int)((width + Gap) / (MinItemWidth + Gap)));
        return (columns, Math.Max(1, (width - (columns - 1) * Gap) / columns));
    }

    protected override Size MeasureOverride(Size available)
    {
        var (columns, width) = Layout(available.Width);
        double total = 0, line = 0;
        for (var i = 0; i < Children.Count; i++)
        {
            Children[i].Measure(new Size(width, double.PositiveInfinity));
            line = Math.Max(line, Children[i].DesiredSize.Height);
            if ((i + 1) % columns != 0 && i != Children.Count - 1) continue;
            total += line + (total > 0 ? RowGap : 0);
            line = 0;
        }
        return new Size(columns * width + (columns - 1) * Gap, total);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var (columns, width) = Layout(final.Width);
        double y = 0;
        for (var start = 0; start < Children.Count; start += columns)
        {
            var end = Math.Min(start + columns, Children.Count);
            double line = 0;
            for (var i = start; i < end; i++) line = Math.Max(line, Children[i].DesiredSize.Height);
            for (var i = start; i < end; i++) Children[i].Arrange(new Rect((i - start) * (width + Gap), y, width, line));
            y += line + RowGap;
        }
        return final;
    }
}

/// <summary>Zone dont la hauteur suit la largeur (affiche 2:3).</summary>
public sealed partial class RatioBox : Panel
{
    public double Ratio { get; set; } = 1.5;

    protected override Size MeasureOverride(Size available)
    {
        var width = double.IsInfinity(available.Width) ? 168 : available.Width;
        var size = new Size(width, width * Ratio);
        foreach (var child in Children) child.Measure(size);
        return size;
    }

    protected override Size ArrangeOverride(Size final)
    {
        foreach (var child in Children) child.Arrange(new Rect(0, 0, final.Width, final.Height));
        return final;
    }
}
