using System.Numerics;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using OptiFin.App.Pages;
using OptiFin.App.Services;
using OptiFin.Core.Api;
using OptiFin.Core.Localization;
using OptiFin.Core.Logging;
using OptiFin.Core.Requests;
using Windows.UI;

namespace OptiFin.App.Controls;

/// <summary>Icônes du greffon (noms Material) dans la police de Windows ; null : bouton sans icône.</summary>
public static class RequestIcons
{
    public static string? Glyph(string? name) => name switch
    {
        "add" or "playlist_add" => "\uE710",
        "check" => "\uE73E",
        "check_circle" => "\uE930",
        "schedule" => "\uE823",
        "play_arrow" or "play_circle" => "\uE768",
        "notifications" => "\uEA8F",
        "refresh" => "\uE72C",
        "block" => "\uE733",
        "download" => "\uE896",
        "error" => "\uE783",
        "close" => "\uE711",
        "info" => "\uE946",
        "search" => "\uE721",
        "delete" => "\uE74D",
        "star" => "\uE735",
        _ => null,
    };

    public static Color ColorOf(RequestTone tone) => tone switch
    {
        RequestTone.Info => Color.FromArgb(255, 0x4D, 0xA3, 0xFF),
        RequestTone.Success => Color.FromArgb(255, 0x34, 0xC7, 0x59),
        RequestTone.Warning => Color.FromArgb(255, 0xFF, 0x9F, 0x0A),
        RequestTone.Danger => Color.FromArgb(255, 0xFF, 0x6B, 0x62),
        _ => Color.FromArgb(255, 0xC7, 0xC7, 0xCC),
    };

    public static SolidColorBrush Brush(RequestTone tone, byte alpha = 255)
    {
        var c = ColorOf(tone);
        c.A = alpha;
        return new SolidColorBrush(c);
    }
}

/// <summary>
/// Dessine une suite de blocs dans un panneau. À chaque mise à jour, un bloc inchangé garde ses éléments
/// (défilement, saisie et focus compris) : seul ce qui a bougé est refait.
/// </summary>
public sealed class RequestBlocksView(StackPanel host, ScrollViewer scroll)
{
    private readonly List<(RequestBlock Block, FrameworkElement Element)> _shown = [];

    public Action<string>? OnSearch { get; init; }
    public Action? OnRetry { get; init; }
    public RequestsPageState State { get; set; } = new();

    public void Clear()
    {
        _shown.Clear();
        host.Children.Clear();
    }

    public void Update(IReadOnlyList<RequestBlock> blocks)
    {
        for (var i = 0; i < blocks.Count; i++)
        {
            var block = blocks[i];
            if (i >= _shown.Count)
            {
                var added = Build(block);
                _shown.Add((block, added));
                host.Children.Add(added);
                continue;
            }
            var (old, element) = _shown[i];
            if (old.GetType() == block.GetType() && old.Raw == block.Raw && block is not MessageBlock) continue;
            if (block is ListBlock list && element is Grid { Children: [RequestList rows] } && rows.Update(list))
            {
                _shown[i] = (block, element);
                continue;
            }
            var replaced = Build(block);
            _shown[i] = (block, replaced);
            host.Children[i] = replaced;
        }
        while (_shown.Count > blocks.Count)
        {
            _shown.RemoveAt(_shown.Count - 1);
            host.Children.RemoveAt(host.Children.Count - 1);
        }
    }

    private FrameworkElement Build(RequestBlock block) => block switch
    {
        SearchBlock b => Search(b),
        HeroBlock b => Hero(b),
        CardsBlock { Grid: true } b => new RequestGrid(b, State, scroll) { Margin = Side },
        CardsBlock b => Row(b),
        HeaderBlock b => Header(b),
        NoticeBlock b => Notice(b),
        TextBlockData b => Texts(b),
        ButtonsBlock b => Buttons(b.Buttons, Side),
        ListBlock b => Capped(new RequestList(b), 900),
        FormBlock b => Capped(new RequestForm(b), 860),
        MessageBlock b => Message(b),
        _ => new Grid(),
    };

    /// <summary>Toute la largeur permise, calée à gauche (étiré avec un maximum, un élément se centrerait).</summary>
    private static Grid Capped(FrameworkElement content, double max)
    {
        var grid = new Grid { Margin = Side };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MaxWidth = max });
        grid.Children.Add(content);
        return grid;
    }

    private static Thickness Side => new(HomePage.Gutter, 0, HomePage.Gutter, 0);

    // ------------------------------------------------------------ Boutons

    /// <summary>Bouton du greffon : inactif le temps que son action se termine.</summary>
    public static Button ActionButton(RequestButton b, Func<JsonObject>? values = null, bool small = false)
    {
        var button = b.Primary ? Ui.Primary(b.Label, RequestIcons.Glyph(b.Icon)) : Ui.Secondary(b.Label, RequestIcons.Glyph(b.Icon));
        if (small)
        {
            button.Padding = new Thickness(16, 6, 16, 6);
            button.FontSize = 14;
        }
        button.IsEnabled = !b.Disabled;
        AutomationProperties.SetName(button, b.Label);
        button.Click += async (_, _) =>
        {
            if (RequestsService.Current is not { } service) return;
            button.IsEnabled = false;
            try
            {
                await service.RunAsync(b.Action, values?.Invoke());
            }
            finally
            {
                button.IsEnabled = !b.Disabled;
            }
        };
        return button;
    }

    public static WrapPanel Buttons(IReadOnlyList<RequestButton> buttons, Thickness margin = default, bool small = false)
    {
        var panel = new WrapPanel { Margin = margin };
        foreach (var b in buttons) panel.Children.Add(ActionButton(b, small: small));
        return panel;
    }

    public static Border Badge(RequestBadge badge, bool onImage = false) => new()
    {
        Background = onImage ? new SolidColorBrush(Color.FromArgb(0xE0, 0x10, 0x10, 0x12)) : RequestIcons.Brush(badge.Tone, 0x2E),
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(9, 3, 9, 4),
        HorizontalAlignment = HorizontalAlignment.Left,
        VerticalAlignment = VerticalAlignment.Top,
        Child = new TextBlock
        {
            Text = badge.Text, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = RequestIcons.Brush(badge.Tone), TextTrimming = TextTrimming.CharacterEllipsis,
        },
    };

    // ------------------------------------------------------------ Blocs

    private Grid Search(SearchBlock b)
    {
        var box = new Grid { Height = 44, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Stretch };
        var input = new TextBox
        {
            Text = State.Query, PlaceholderText = b.Placeholder, CornerRadius = new CornerRadius(22), Padding = new Thickness(46, 11, 44, 0),
            FontSize = 15, Height = 44, IsSpellCheckEnabled = false,
        };
        AutomationProperties.SetName(input, b.Placeholder);
        var clear = new Button
        {
            Width = 34, Height = 34, Padding = new Thickness(0), CornerRadius = new CornerRadius(17), Background = Ui.TransparentBrush, BorderThickness = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 5, 0),
            Content = new FontIcon { Glyph = "\uE711", FontSize = 12 },
            Visibility = State.Query.Length > 0 ? Visibility.Visible : Visibility.Collapsed,
        };
        ToolTipService.SetToolTip(clear, L.T("Effacer"));
        AutomationProperties.SetName(clear, L.T("Effacer"));
        var last = input.Text;
        input.TextChanged += (_, _) =>
        {
            if (input.Text == last) return;
            last = input.Text;
            clear.Visibility = last.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            OnSearch?.Invoke(last);
        };
        input.KeyDown += (_, e) =>
        {
            if (e.Key != Windows.System.VirtualKey.Escape || input.Text.Length == 0) return;
            input.Text = "";
            e.Handled = true;
        };
        clear.Click += (_, _) =>
        {
            input.Text = "";
            input.Focus(FocusState.Programmatic);
        };
        box.Children.Add(input);
        box.Children.Add(new FontIcon
        {
            Glyph = "\uE721", FontSize = 15, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(18, 0, 0, 0), IsHitTestVisible = false,
            Foreground = Ui.Res("OFTextSecondaryBrush"),
        });
        box.Children.Add(clear);
        var wrap = new Grid { Margin = Side };
        wrap.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MaxWidth = 720 });
        wrap.Children.Add(box);
        return wrap;
    }

    private static Image Picture(Uri? url, int decodeWidth)
    {
        var image = Ui.FadeIn(new Image { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        if (url != null) image.Source = new BitmapImage(url) { DecodePixelWidth = decodeWidth, DecodePixelType = DecodePixelType.Physical };
        return image;
    }

    private static LinearGradientBrush Fade(Windows.Foundation.Point from, Windows.Foundation.Point to, params (double At, Color Color)[] stops)
    {
        var brush = new LinearGradientBrush { StartPoint = from, EndPoint = to };
        foreach (var (at, color) in stops) brush.GradientStops.Add(new GradientStop { Offset = at, Color = color });
        return brush;
    }

    private static Color Black(byte alpha) => Color.FromArgb(alpha, 0, 0, 0);

    /// <summary>Titre mis en avant, sur son image.</summary>
    private static Border Hero(HeroBlock b)
    {
        var grid = new Grid { Height = 380, Background = Ui.Res("OFSurfaceBrush") };
        grid.Children.Add(Picture(b.Image, 1920));
        grid.Children.Add(new Border { Background = Fade(new(0, 0.5), new(1, 0.5), (0, Black(0xE6)), (0.45, Black(0x99)), (0.85, Black(0))) });
        var texts = new StackPanel { Spacing = 10, MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(36, 32, 36, 32) };
        texts.Children.Add(new TextBlock { Text = b.Title, FontSize = 36, FontWeight = Microsoft.UI.Text.FontWeights.Bold, TextWrapping = TextWrapping.Wrap, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis });
        if (b.Subtitle.Length > 0) texts.Children.Add(new TextBlock { Text = b.Subtitle, Style = Ui.StyleOf("OFCaption"), FontSize = 14 });
        if (b.Text.Length > 0) texts.Children.Add(new TextBlock { Text = b.Text, Style = Ui.StyleOf("OFBody"), MaxLines = 3, TextTrimming = TextTrimming.CharacterEllipsis });
        if (b.Buttons.Count > 0) texts.Children.Add(Buttons(b.Buttons, new Thickness(0, 6, 0, 0)));
        grid.Children.Add(texts);
        return new Border { CornerRadius = new CornerRadius(20), Child = grid, Margin = Side };
    }

    private static FrameworkElement Row(CardsBlock b)
    {
        var row = new MediaRow(b.Title ?? "", HomePage.Gutter, seeAll: b.More is not null);
        if (b.More is { } more) row.SeeAll += () => _ = RequestsService.Current?.RunAsync(new OpenPageAction(more));
        foreach (var card in b.Cards) row.Cards.Children.Add(new RequestCardView(card) { Width = 168 });
        return row;
    }

    /// <summary>En-tête d'une fiche : fond plein cadre sous la barre du haut, affiche, titre et résumé.</summary>
    private static Grid Header(HeaderBlock b)
    {
        var grid = new Grid();
        if (b.Backdrop != null)
        {
            var back = new Grid { Height = 460, VerticalAlignment = VerticalAlignment.Top };
            back.Children.Add(Picture(b.Backdrop, 1920));
            back.Children.Add(new Border { Background = Fade(new(0.5, 0), new(0.5, 1), (0, Black(0x59)), (0.45, Black(0x8C)), (1, Black(0xFF))) });
            grid.Children.Add(back);
        }
        var content = new Grid { ColumnSpacing = 28, Margin = new Thickness(HomePage.Gutter, 130, HomePage.Gutter, 0) };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (b.Image != null)
        {
            var poster = new Grid { Width = 190, Height = 285, Background = Ui.Res("OFSurfaceRaisedBrush") };
            poster.Children.Add(Picture(b.Image, 380));
            content.Children.Add(new Border { CornerRadius = new CornerRadius(14), Child = poster, VerticalAlignment = VerticalAlignment.Top });
        }
        var texts = new StackPanel { Spacing = 10, MaxWidth = 760, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom };
        texts.Children.Add(new TextBlock { Text = b.Title, Style = Ui.StyleOf("OFDisplay") });
        if (b.Subtitle.Length > 0) texts.Children.Add(new TextBlock { Text = b.Subtitle, Style = Ui.StyleOf("OFCaption"), FontSize = 14, TextWrapping = TextWrapping.Wrap });
        if (b.Text.Length > 0) texts.Children.Add(new TextBlock { Text = b.Text, Style = Ui.StyleOf("OFBody"), LineHeight = 22 });
        Grid.SetColumn(texts, 1);
        content.Children.Add(texts);
        grid.Children.Add(content);
        return grid;
    }

    private static Grid Notice(NoticeBlock b)
    {
        var grid = new Grid
        {
            Margin = Side, Padding = new Thickness(16, 12, 16, 12), CornerRadius = new CornerRadius(12), ColumnSpacing = 12,
            Background = RequestIcons.Brush(b.Tone, 0x24), HorizontalAlignment = HorizontalAlignment.Left,
        };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (RequestIcons.Glyph(b.Icon) is { } glyph)
            grid.Children.Add(new FontIcon { Glyph = glyph, FontSize = 17, Foreground = RequestIcons.Brush(b.Tone), VerticalAlignment = VerticalAlignment.Center });
        var text = Ui.Text(b.Text);
        Grid.SetColumn(text, 1);
        grid.Children.Add(text);
        return grid;
    }

    private static StackPanel Texts(TextBlockData b)
    {
        var panel = new StackPanel { Margin = Side, Spacing = 6, MaxWidth = 900, HorizontalAlignment = HorizontalAlignment.Left };
        if (b.Title != null) panel.Children.Add(Ui.Text(b.Title, "OFTitle2"));
        if (b.Text.Length > 0) panel.Children.Add(Ui.Text(b.Text, "OFBody", Ui.Res("OFTextSecondaryBrush")));
        return panel;
    }

    private StackPanel Message(MessageBlock b)
    {
        var panel = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, MaxWidth = 480, Margin = new Thickness(24, 72, 24, 72) };
        panel.Children.Add(new FontIcon { Glyph = b.Error ? "\uE783" : "\uE8FD", FontSize = 34, Foreground = Ui.Res("OFTextTertiaryBrush"), Margin = new Thickness(0, 0, 0, 6) });
        if (b.Title != null) panel.Children.Add(new TextBlock { Text = b.Title, Style = Ui.StyleOf("OFTitle2"), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center });
        if (b.Text.Length > 0) panel.Children.Add(new TextBlock { Text = b.Text, Style = Ui.StyleOf("OFBody"), Foreground = Ui.Res("OFTextSecondaryBrush"), TextAlignment = TextAlignment.Center });
        if (b.Retry)
        {
            var retry = Ui.Secondary(L.T("Réessayer"), "\uE72C");
            retry.HorizontalAlignment = HorizontalAlignment.Center;
            retry.Margin = new Thickness(0, 8, 0, 0);
            retry.Click += (_, _) => OnRetry?.Invoke();
            panel.Children.Add(retry);
        }
        return panel;
    }
}

/// <summary>Affiche d'un titre à demander : même allure que les cartes de l'accueil, avec son état.</summary>
public sealed partial class RequestCardView : Grid
{
    private static readonly SolidColorBrush Stroke = new(Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF));
    private static readonly SolidColorBrush HoverStroke = new(Color.FromArgb(0x8C, 0xFF, 0xFF, 0xFF));

    private readonly RequestCard _card;
    private readonly Image _image;
    private readonly Border _frame;

    public RequestCardView(RequestCard card)
    {
        _card = card;
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var art = new RatioBox { Background = Ui.Res("OFSurfaceBrush") };
        var fallback = new TextBlock
        {
            Text = card.Title, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxLines = 4,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12),
        };
        art.Children.Add(fallback);
        _image = Ui.FadeIn(new Image { Stretch = Stretch.UniformToFill });
        _image.ImageOpened += (_, _) => fallback.Visibility = Visibility.Collapsed;
        art.Children.Add(_image);
        if (card.Badge is { } badge)
        {
            var chip = RequestBlocksView.Badge(badge, onImage: true);
            chip.Margin = new Thickness(8);
            art.Children.Add(chip);
        }
        _frame = new Border { CornerRadius = new CornerRadius(12), Child = art, BorderThickness = new Thickness(1), BorderBrush = Stroke };
        Children.Add(_frame);
        var texts = new StackPanel { Margin = new Thickness(2, 8, 2, 0), Spacing = 1 };
        texts.Children.Add(new TextBlock { Text = card.Title, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, MaxLines = 1 });
        if (card.Subtitle.Length > 0) texts.Children.Add(new TextBlock { Text = card.Subtitle, Style = Ui.StyleOf("OFCaption"), MaxLines = 1 });
        SetRow(texts, 1);
        Children.Add(texts);
        AutomationProperties.SetName(this, string.Join(", ", new[] { card.Title, card.Subtitle, card.Badge?.Text ?? "" }.Where(t => t.Length > 0)));

        if (card.Image != null)
        {
            EffectiveViewportChanged += OnNear;
            Unloaded += (_, _) => EffectiveViewportChanged -= OnNear;
        }
        if (card.Action is null) return;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        Background = Ui.TransparentBrush;
        CornerRadius = new CornerRadius(12);
        ProtectedCursor = Ui.HandCursor;
        ScaleTransition = new Vector3Transition { Duration = TimeSpan.FromMilliseconds(200) };
        SizeChanged += (_, e) => CenterPoint = new Vector3((float)e.NewSize.Width / 2, (float)e.NewSize.Width * 0.75f, 0);
        PointerEntered += (_, _) => Hover(true);
        PointerExited += (_, _) => Hover(false);
        PointerCanceled += (_, _) => Hover(false);
        GotFocus += (_, _) => Hover(true);
        LostFocus += (_, _) => Hover(false);
        Tapped += (_, _) => Open();
        KeyDown += (_, e) =>
        {
            if (e.Key is not (Windows.System.VirtualKey.Enter or Windows.System.VirtualKey.Space)) return;
            Open();
            e.Handled = true;
        };
    }

    private void Open()
    {
        if (_card.Action is { } action) _ = RequestsService.Current?.RunAsync(action);
    }

    private void Hover(bool on)
    {
        Scale = on ? new Vector3(1.05f, 1.05f, 1) : Vector3.One;
        _frame.BorderBrush = on ? HoverStroke : Stroke;
    }

    /// <summary>Image chargée à l'approche de l'écran seulement.</summary>
    private void OnNear(FrameworkElement sender, EffectiveViewportChangedEventArgs e)
    {
        if (e.BringIntoViewDistanceX > 1600 || e.BringIntoViewDistanceY > 900) return;
        EffectiveViewportChanged -= OnNear;
        var width = ActualWidth > 0 ? ActualWidth : 168;
        _image.Source = new BitmapImage(_card.Image) { DecodePixelWidth = (int)Math.Ceiling(width * (XamlRoot?.RasterizationScale ?? 1.5)), DecodePixelType = DecodePixelType.Physical };
    }
}

/// <summary>Grille d'affiches qui s'allonge en approchant du bas.</summary>
public sealed partial class RequestGrid : StackPanel
{
    private readonly CardGrid _grid = new();
    private readonly HashSet<string> _known = [];
    private readonly Grid _foot = new() { Height = 56, Visibility = Visibility.Collapsed };
    private readonly RequestsPageState _state;
    private readonly ScrollViewer _scroll;
    private readonly string? _first;
    private string? _more;
    private bool _loading;
    private bool _failed;

    public RequestGrid(CardsBlock block, RequestsPageState state, ScrollViewer scroll)
    {
        _state = state;
        _scroll = scroll;
        _more = _first = block.More;
        Spacing = 16;
        if (block.Title is { } title) Children.Add(Ui.Text(title, "OFTitle2"));
        Children.Add(_grid);
        Children.Add(_foot);
        Append(block.Cards);
        // Revenue de l'historique : la suite déjà chargée revient aussitôt.
        if (_first != null && state.Grids.TryGetValue(_first, out var known))
        {
            Append(known.Cards);
            _more = known.More;
        }
        if (_first is null) return;
        Loaded += (_, _) =>
        {
            _scroll.ViewChanged += OnScrolled;
            DispatcherQueue.TryEnqueue(Check);
        };
        Unloaded += (_, _) => _scroll.ViewChanged -= OnScrolled;
    }

    private void Append(IReadOnlyList<RequestCard> cards)
    {
        foreach (var card in cards)
            if (_known.Add(card.Key)) _grid.Children.Add(new RequestCardView(card));
    }

    private void OnScrolled(object? sender, ScrollViewerViewChangedEventArgs e) => Check();

    private void Check()
    {
        if (!_failed && !_loading && _more != null && ActualHeight > 0 && _scroll.ScrollableHeight - _scroll.VerticalOffset < 900) _ = MoreAsync();
    }

    private async Task MoreAsync()
    {
        if (_more is not { } page || RequestsService.Current is not { } service) return;
        _loading = true;
        _failed = false;
        Foot(new ProgressRing { Width = 28, Height = 28, IsActive = true });
        try
        {
            var next = (await service.Api.PageAsync(page)).Blocks.OfType<CardsBlock>().FirstOrDefault();
            var cards = next?.Cards ?? [];
            var before = _known.Count;
            Append(cards);
            // Rien de neuf : inutile d'insister.
            _more = next?.More == page || _known.Count == before ? null : next?.More;
            var kept = _state.Grids.TryGetValue(_first!, out var old) ? old.Cards : [];
            kept.AddRange(cards);
            _state.Grids[_first!] = (kept, _more);
            Foot(null);
        }
        catch (Exception e)
        {
            AppLog.Warn("requests", $"Suite « {page} » : {e.Message}");
            _failed = true;
            var retry = Ui.Secondary(L.T("Réessayer"), "\uE72C");
            retry.Click += (_, _) => _ = MoreAsync();
            Foot(retry);
        }
        finally
        {
            _loading = false;
        }
        if (IsLoaded && !_failed) DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Check);
    }

    private void Foot(FrameworkElement? content)
    {
        _foot.Children.Clear();
        _foot.Visibility = content is null ? Visibility.Collapsed : Visibility.Visible;
        if (content is null) return;
        content.HorizontalAlignment = HorizontalAlignment.Center;
        content.VerticalAlignment = VerticalAlignment.Center;
        _foot.Children.Add(content);
    }
}

/// <summary>Les demandes : état, étapes, avancement et boutons. L'avancement bouge sans refaire les lignes.</summary>
public sealed partial class RequestList : StackPanel
{
    private readonly List<(RequestEntry Entry, ProgressBar? Bar, TextBlock? Text)> _rows = [];
    private readonly int _head;
    private readonly string? _title;

    public RequestList(ListBlock block)
    {
        Spacing = 12;
        _title = block.Title;
        if (_title != null)
        {
            Children.Add(Ui.Text(_title, "OFTitle2"));
            _head = 1;
        }
        foreach (var entry in block.Entries)
        {
            var (row, bar, text) = Build(entry);
            Children.Add(row);
            _rows.Add((entry, bar, text));
        }
    }

    /// <summary>Faux si la liste n'est plus la même : à refaire en entier.</summary>
    public bool Update(ListBlock block)
    {
        if (block.Title != _title || !block.Entries.Select(e => e.Id).SequenceEqual(_rows.Select(r => r.Entry.Id))) return false;
        for (var i = 0; i < _rows.Count; i++)
        {
            var entry = block.Entries[i];
            var (old, bar, text) = _rows[i];
            if (entry.Shape == old.Shape)
            {
                if (bar != null) bar.Value = entry.Percent ?? 0;
                if (text != null) text.Text = Progress(entry);
                _rows[i] = (entry, bar, text);
                continue;
            }
            var (row, newBar, newText) = Build(entry);
            Children[_head + i] = row;
            _rows[i] = (entry, newBar, newText);
        }
        return true;
    }

    private static string Progress(RequestEntry e) =>
        string.Join(" · ", new[] { L.F("{0} %", e.Percent), e.ProgressText }.Where(t => t.Length > 0));

    private static (Grid Row, ProgressBar? Bar, TextBlock? Text) Build(RequestEntry e)
    {
        var row = new Grid
        {
            ColumnSpacing = 18, Padding = new Thickness(14), CornerRadius = new CornerRadius(14), Background = Ui.Res("OFSurfaceBrush"), Opacity = e.Dimmed ? 0.6 : 1,
        };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        // La ligne prend toute la largeur, quelle que soit la longueur de ses textes.
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 200 });
        var poster = new Grid { Width = 76, Height = 114, Background = Ui.Res("OFSurfaceRaisedBrush") };
        if (e.Image != null)
            poster.Children.Add(Ui.FadeIn(new Image { Stretch = Stretch.UniformToFill, Source = new BitmapImage(e.Image) { DecodePixelWidth = 152, DecodePixelType = DecodePixelType.Physical } }));
        row.Children.Add(new Border { CornerRadius = new CornerRadius(8), Child = poster, VerticalAlignment = VerticalAlignment.Top });

        var body = new StackPanel { Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        var head = new Grid { ColumnSpacing = 12 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(new TextBlock { Text = e.Title, FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        if (e.Badge is { } badge)
        {
            var chip = RequestBlocksView.Badge(badge);
            Grid.SetColumn(chip, 1);
            head.Children.Add(chip);
        }
        body.Children.Add(head);
        if (e.Subtitle.Length > 0) body.Children.Add(new TextBlock { Text = e.Subtitle, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap });
        if (e.Text.Length > 0) body.Children.Add(new TextBlock { Text = e.Text, Style = Ui.StyleOf("OFBody"), FontSize = 14 });
        if (e.Steps.Count > 0) body.Children.Add(Steps(e));
        ProgressBar? bar = null;
        TextBlock? text = null;
        if (e.Percent is { } percent)
        {
            bar = new ProgressBar { Maximum = 100, Value = percent, Margin = new Thickness(0, 8, 0, 0) };
            text = new TextBlock { Text = Progress(e), Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap };
            body.Children.Add(bar);
            body.Children.Add(text);
        }
        if (e.Buttons.Count > 0) body.Children.Add(RequestBlocksView.Buttons(e.Buttons, new Thickness(0, 8, 0, 0), small: true));
        Grid.SetColumn(body, 1);
        row.Children.Add(body);
        return (row, bar, text);
    }

    /// <summary>Étapes franchies en couleur, étape en cours en gras.</summary>
    private static Grid Steps(RequestEntry e)
    {
        var now = Math.Clamp(e.CurrentStep, 0, e.Steps.Count - 1);
        var grid = new Grid { ColumnSpacing = 6, Margin = new Thickness(0, 8, 0, 0) };
        for (var i = 0; i < e.Steps.Count; i++)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var step = new StackPanel { Spacing = 5 };
            step.Children.Add(new Border { Height = 4, CornerRadius = new CornerRadius(2), Background = i <= now ? Ui.Res("OFAccentBrush") : new SolidColorBrush(Color.FromArgb(0x26, 0xFF, 0xFF, 0xFF)) });
            step.Children.Add(new TextBlock
            {
                Text = e.Steps[i], FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = Ui.Res(i == now ? "OFTextPrimaryBrush" : "OFTextTertiaryBrush"),
                FontWeight = i == now ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
            });
            Grid.SetColumn(step, i);
            grid.Children.Add(step);
        }
        AutomationProperties.SetName(grid, L.F("Étape {0} sur {1} : {2}", now + 1, e.Steps.Count, e.Steps[now]));
        return grid;
    }
}

/// <summary>Formulaire décrit par le greffon : l'appli tient les réponses, le greffon décide des questions.</summary>
public sealed partial class RequestForm : StackPanel
{
    /// <summary>Attente après un choix, avant de redemander les options qui en dépendent.</summary>
    private static readonly TimeSpan Settle = TimeSpan.FromMilliseconds(700);

    private readonly FormBlock _form;
    private readonly RequestAnswers _answers;
    private readonly Dictionary<string, IReadOnlyList<RequestOption>> _found = [];
    private readonly HashSet<string> _loading = [];
    private readonly Dictionary<string, int> _asked = [];
    private readonly Dictionary<string, StackPanel> _hosts = [];
    private bool _gone;

    public RequestForm(FormBlock form)
    {
        _form = form;
        _answers = new RequestAnswers(form.Fields);
        Unloaded += (_, _) => _gone = true;
        Loaded += (_, _) => _gone = false;
        if (form.Collapsed is { } label)
        {
            var open = Ui.Secondary(label, "\uE710");
            open.Click += (_, _) => Open();
            Children.Add(open);
        }
        else Open();
    }

    private void Open()
    {
        Children.Clear();
        var card = new StackPanel { Spacing = 18, Padding = new Thickness(24), CornerRadius = new CornerRadius(16), Background = Ui.Res("OFSurfaceBrush") };
        var head = new StackPanel { Spacing = 4 };
        if (_form.Title != null) head.Children.Add(Ui.Text(_form.Title, "OFTitle2"));
        if (_form.Text != null) head.Children.Add(Ui.Text(_form.Text, "OFBody", Ui.Res("OFTextSecondaryBrush")));
        if (head.Children.Count > 0) card.Children.Add(head);
        foreach (var field in _form.Fields)
        {
            var host = new StackPanel { Spacing = 8 };
            _hosts[field.Id] = host;
            card.Children.Add(host);
        }
        foreach (var field in _form.Fields) Draw(field);
        if (_form.Help != null) card.Children.Add(new TextBlock { Text = _form.Help, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap });
        var submit = RequestBlocksView.ActionButton(_form.Submit, _answers.ToJson);
        submit.HorizontalAlignment = HorizontalAlignment.Left;
        card.Children.Add(submit);
        Children.Add(card);
        foreach (var field in _form.Fields.Where(f => f.Source != null)) _ = AskAsync(field, TimeSpan.Zero);
    }

    private IReadOnlyList<RequestOption> OptionsOf(RequestField f) => _found.GetValueOrDefault(f.Id, f.Options);

    private void Changed(RequestField field)
    {
        foreach (var f in _form.Fields)
        {
            if (f.WhenField == field.Id) Draw(f);
            if (f.Source != null && f.DependsOn.Contains(field.Id)) _ = AskAsync(f, Settle);
        }
    }

    /// <summary>Options calculées par le serveur ; pendant ce temps, on peut déjà envoyer.</summary>
    private async Task AskAsync(RequestField field, TimeSpan wait)
    {
        var turn = _asked[field.Id] = _asked.GetValueOrDefault(field.Id) + 1;
        _loading.Add(field.Id);
        Draw(field);
        await Task.Delay(wait);
        if (_gone && wait > TimeSpan.Zero || _asked[field.Id] != turn || RequestsService.Current is not { } service) return;
        IReadOnlyList<RequestOption> options = [];
        try
        {
            options = await service.Api.OptionsAsync(field.Source!, _answers.ToJson());
        }
        catch (Exception e)
        {
            // Sans les sources, on peut quand même demander : les options d'origine restent.
            AppLog.Debug("requests", $"Options « {field.Id} » : {e.Message}");
        }
        if (_asked[field.Id] != turn) return;
        _loading.Remove(field.Id);
        if (options.Count == 0) _found.Remove(field.Id);
        else _found[field.Id] = options;
        var now = OptionsOf(field);
        if (field.Kind == RequestFieldKind.Choice && now.All(o => o.Value != _answers[field.Id])) _answers[field.Id] = now.Count > 0 ? now[0].Value : "";
        Draw(field);
    }

    private void Draw(RequestField field)
    {
        var host = _hosts[field.Id];
        host.Visibility = _answers.Visible(field) ? Visibility.Visible : Visibility.Collapsed;
        // Champ de texte : gardé tel quel, avec ce qui est en train d'être écrit.
        if (field.Kind == RequestFieldKind.Text && host.Children.Count > 0) return;
        var refocus = host.Children.Count > 0 && XamlRoot != null && Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(XamlRoot) is ComboBox { Tag: string tag } && tag == field.Id;
        host.Children.Clear();
        if (field.Label.Length > 0) host.Children.Add(new TextBlock { Text = field.Label, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        switch (field.Kind)
        {
            case RequestFieldKind.Text:
                host.Children.Add(TextField(field));
                break;
            case RequestFieldKind.Choice when field.Menu:
                var menu = Menu(field);
                host.Children.Add(menu);
                if (refocus) menu.Loaded += (_, _) => menu.Focus(FocusState.Programmatic);
                Note(field, host);
                break;
            default:
                var choices = new WrapPanel { Gap = 8 };
                foreach (var option in OptionsOf(field)) choices.Children.Add(Choice(field, option));
                host.Children.Add(choices);
                if (field.Kind == RequestFieldKind.Choice) Note(field, host);
                break;
        }
    }

    private void Note(RequestField field, StackPanel host)
    {
        var loading = _loading.Contains(field.Id);
        var note = loading ? field.Loading : OptionsOf(field).FirstOrDefault(o => o.Value == _answers[field.Id])?.Help;
        if (note is null) return;
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (loading) line.Children.Add(new ProgressRing { Width = 14, Height = 14, IsActive = true });
        line.Children.Add(new TextBlock { Text = note, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap, MaxWidth = 760 });
        host.Children.Add(line);
    }

    private TextBox TextField(RequestField field)
    {
        var box = new TextBox
        {
            Text = _answers[field.Id], MaxLength = field.Max, AcceptsReturn = field.Lines > 1, TextWrapping = TextWrapping.Wrap,
            MinHeight = 24 + 20 * field.Lines, CornerRadius = new CornerRadius(10),
        };
        AutomationProperties.SetName(box, field.Label);
        box.TextChanged += (_, _) => _answers[field.Id] = box.Text;
        return box;
    }

    private ComboBox Menu(RequestField field)
    {
        var options = OptionsOf(field);
        var box = new ComboBox { MinWidth = 320, CornerRadius = new CornerRadius(10), Tag = field.Id };
        AutomationProperties.SetName(box, field.Label);
        foreach (var o in options)
            box.Items.Add(new ComboBoxItem { Content = o.Hint is null ? o.Label : $"{o.Label}  ·  {o.Hint}", IsEnabled = !o.Disabled });
        box.SelectedIndex = options.ToList().FindIndex(o => o.Value == _answers[field.Id]);
        box.SelectionChanged += (_, _) =>
        {
            if (box.SelectedIndex < 0 || box.SelectedIndex >= options.Count || options[box.SelectedIndex].Value == _answers[field.Id]) return;
            _answers[field.Id] = options[box.SelectedIndex].Value;
            var host = _hosts[field.Id];
            while (host.Children.Count > 0 && !ReferenceEquals(host.Children[^1], box)) host.Children.RemoveAt(host.Children.Count - 1);
            Note(field, host);
            Changed(field);
        };
        return box;
    }

    /// <summary>Réponse à cocher : une seule, ou plusieurs.</summary>
    private Button Choice(RequestField field, RequestOption option)
    {
        var many = field.Kind == RequestFieldKind.Multi;
        var icon = new FontIcon { FontSize = 15 };
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        line.Children.Add(icon);
        line.Children.Add(new TextBlock { Text = option.Label, FontSize = 14 });
        if (option.Hint != null) line.Children.Add(new TextBlock { Text = option.Hint, Style = Ui.StyleOf("OFCaption"), VerticalAlignment = VerticalAlignment.Center });
        var button = new Button
        {
            Content = line, Padding = new Thickness(14, 9, 16, 10), CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1.5), IsEnabled = !option.Disabled,
        };
        void Paint()
        {
            var on = many ? _answers.Has(field.Id, option.Value) : _answers[field.Id] == option.Value;
            button.Background = on ? RequestIcons.Brush(RequestTone.Info, 0x33) : Ui.Res("OFSurfaceRaisedBrush");
            button.BorderBrush = on ? Ui.Res("OFAccentBrush") : Ui.TransparentBrush;
            icon.Glyph = many ? on ? "\uE73A" : "\uE739" : on ? "\uECCB" : "\uECCA";
            icon.Foreground = Ui.Res(on ? "OFAccentBrush" : "OFTextTertiaryBrush");
            AutomationProperties.SetName(button, on ? L.F("{0}, choisi", option.Label) : option.Label);
        }
        button.Click += (_, _) =>
        {
            if (many) _answers.Toggle(field.Id, option.Value);
            else if (_answers[field.Id] == option.Value) return;
            else _answers[field.Id] = option.Value;
            foreach (var repaint in _repaint.GetValueOrDefault(field.Id, [])) repaint();
            Changed(field);
        };
        if (!_repaint.TryGetValue(field.Id, out var all) || ReferenceEquals(option, OptionsOf(field)[0])) _repaint[field.Id] = all = [];
        all.Add(Paint);
        Paint();
        return button;
    }

    private readonly Dictionary<string, List<Action>> _repaint = [];
}
