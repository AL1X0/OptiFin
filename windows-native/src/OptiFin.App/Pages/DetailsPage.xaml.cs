using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Navigation;
using OptiFin.App.Controls;
using OptiFin.App.Player;
using OptiFin.App.Services;
using OptiFin.Core.Api;
using OptiFin.Core.Logging;
using OptiFin.Core.Media;
using Windows.UI;
using OptiFin.Core.Localization;

namespace OptiFin.App.Pages;

/// <summary>
/// Fiche : image de fond, affiche, logo ou titre, métadonnées, badges qualité, actions (lecture,
/// reprise, depuis le début, vu, favori), synopsis, saisons et épisodes, distribution, similaires.
/// </summary>
public sealed partial class DetailsPage : Page
{
    private const double Gutter = HomePage.Gutter;
    private static readonly SolidColorBrush FavoriteHeartBrush = new(Color.FromArgb(0xFF, 0xFF, 0x45, 0x3A));
    private static readonly SolidColorBrush EpisodePlayBg = new(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF));
    private static readonly SolidColorBrush EpisodeBadgeBg = new(Color.FromArgb(0xCC, 0, 0, 0));

    private MediaItem _item = null!;
    private MediaItem? _nextUp;
    private string? _selectedVersionId;
    private StackPanel? _badgesStrip;
    private ContentControl? _techHost;
    private CancellationTokenSource? _cts;
    private CancellationTokenSource? _episodesCts;

    // Accent du film (comme sur mobile) : couleur vive dominante de son illustration.
    private Color _accent = FilmAccent.Default;
    private Brush _accentBrush = new SolidColorBrush(FilmAccent.Default);
    private readonly LinearGradientBrush _glow = new() { StartPoint = new(0, 0.85), EndPoint = new(0.8, 0) };

    public DetailsPage()
    {
        InitializeComponent();
        OptiFin.App.Controls.Ui.Translate(this);
        Nav.TrackScroll(Scroll);
        // Retour du lecteur : bouton « Reprendre », progression et « vu » à jour.
        void Refresh()
        {
            if (_item != null) _ = LoadAsync();
        }
        Loaded += (_, _) => Player.PlayerLauncher.Closed += Refresh;
        Unloaded += (_, _) => Player.PlayerLauncher.Closed -= Refresh;
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        if (e.Parameter is MediaItem item)
        {
            _item = item;
            _nextUp = null;
            _selectedVersionId = null;
            _ = LoadAsync();
        }
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        _episodesCts?.Cancel();
        _cts?.Cancel();
    }

    private async Task LoadAsync()
    {
        if (AppServices.Media is not { } media) return;
        _episodesCts?.Cancel();
        _cts?.Cancel();
        _cts?.Dispose();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        ErrorText.Visibility = Visibility.Collapsed;
        var started = Environment.TickCount64;
        try
        {
            var accent = FilmAccent.ForAsync(_item);
            var item = _item.Kind == MediaKind.Person ? await media.PersonAsync(_item.Id, ct) : await media.ItemAsync(_item.Id, ct);
            _item = item;
            if (accent.IsCompletedSuccessfully && accent.Result is null && (item.Backdrop != null || item.Primary != null))
                accent = FilmAccent.ForAsync(item);
            // L'accent (image de 24 px) arrive en général avant la fiche ; on l'attend au plus 0,6 s.
            await Task.WhenAny(accent, Task.Delay(600, ct));
            ApplyAccent(accent.IsCompletedSuccessfully ? accent.Result : null);
            if (!accent.IsCompleted) _ = accent.ContinueWith(t =>
            {
                if (!t.IsCompletedSuccessfully) return;
                DispatcherQueue.TryEnqueue(() => ApplyAccent(t.Result));
            }, ct, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
            Render(item);
            _rendered = true;
            Spinner.IsActive = false;
            AppLog.Timing("details", $"Fiche « {item.Name} » affichée", started);
            await LoadExtrasAsync(item, media, ct);
            AppLog.Timing("details", "Fiche complète (saisons, distribution, similaires)", started);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception e)
        {
            Spinner.IsActive = false;
            AppLog.Error("details", "Fiche indisponible", e);
            // Rafraîchissement (retour du lecteur…) en échec : la fiche déjà affichée reste visible.
            if (_rendered) return;
            ErrorText.Text = e is ApiException api ? api.UserMessage : L.T("Cette fiche n’a pas pu être chargée.");
            ErrorText.Visibility = Visibility.Visible;
        }
    }

    // ------------------------------------------------------------ En-tête

    private readonly StackPanel _actions = new() { Orientation = Orientation.Horizontal, Spacing = 12 };
    /// <summary>Panneau qui contient les boutons d'action (gardé ici : en NativeAOT, Parent n'est pas fiable).</summary>
    private Panel? _actionsHost;
    private bool _rendered;
    // Saisons, distribution, similaires : chaque section glisse en place à son arrivée.
    private readonly StackPanel _extras = new() { Spacing = 32, ChildrenTransitions = Ui.Entrance() };

    private void Render(MediaItem item)
    {
        Body.ChildrenTransitions ??= Ui.Entrance(vertical: 50);
        Body.Children.Clear();
        Body.Children.Add(Hero(item));
        var body = new StackPanel { Spacing = 20, Padding = new Thickness(Gutter, 0, Gutter, 0), MaxWidth = 1400, HorizontalAlignment = HorizontalAlignment.Left };
        BuildActions(item);
        // Nouveau rendu (retour du lecteur…) : les boutons quittent l'ancienne mise en page d'abord.
        _actionsHost?.Children.Remove(_actions);
        body.Children.Add(_actions);
        _actionsHost = body;
        if (item.Kind == MediaKind.Person)
        {
            if (item.Overview is { } bio) body.Children.Add(new TextBlock { Text = bio, Style = Ui.StyleOf("OFBody"), MaxWidth = 900 });
        }
        else
        {
            if (item.Tagline is { } tagline)
                body.Children.Add(new TextBlock { Text = tagline, FontSize = 17, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = Ui.Res("OFTextSecondaryBrush") });
            if (item.Overview is { } overview) body.Children.Add(Overview(overview));
            if (item.Kind == MediaKind.Episode && item.SeriesId is { } seriesId)
            {
                var series = Ui.Secondary(L.T("Voir la série"), "\uE7F4");
                series.Click += (_, _) => Nav.Go(typeof(DetailsPage), new MediaItem { Id = seriesId, Name = item.SeriesName ?? "", Kind = MediaKind.Series });
                body.Children.Add(series);
            }
            if (Credits(item) is { } credits) body.Children.Add(credits);
            _techHost = new ContentControl
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Content = TechnicalInfo(item, SelectedVersion(item)?.Id),
            };
            body.Children.Add(_techHost);
        }
        Body.Children.Add(body);
        _extras.Children.Clear();
        Body.Children.Remove(_extras);
        Body.Children.Add(_extras);
    }

    /// <summary>
    /// Teinte la fiche : halo coloré sous l'image de fond, onglets de saison, barres de progression,
    /// bouton « vu » (ressources redéfinies pour cette page uniquement).
    /// </summary>
    private void ApplyAccent(Color? color)
    {
        _accent = color ?? FilmAccent.Default;
        var brush = new SolidColorBrush(_accent);
        _accentBrush = brush;
        var hover = new SolidColorBrush(Color.FromArgb(0xFF, (byte)Math.Min(255, _accent.R + 24), (byte)Math.Min(255, _accent.G + 24), (byte)Math.Min(255, _accent.B + 24)));
        var pressed = new SolidColorBrush(Color.FromArgb(0xFF, (byte)(_accent.R * 0.85), (byte)(_accent.G * 0.85), (byte)(_accent.B * 0.85)));
        Resources["OFAccentBrush"] = brush;
        Resources["AccentFillColorDefaultBrush"] = brush;
        Resources["ProgressBarForeground"] = brush;
        Resources["ToggleButtonBackgroundChecked"] = brush;
        Resources["ToggleButtonBackgroundCheckedPointerOver"] = hover;
        Resources["ToggleButtonBackgroundCheckedPressed"] = pressed;
        Resources["ToggleButtonBorderBrushChecked"] = brush;
        _glow.GradientStops.Clear();
        _glow.GradientStops.Add(new GradientStop { Offset = 0, Color = _accent.WithAlpha(color is null ? (byte)0 : (byte)0x8C) });
        _glow.GradientStops.Add(new GradientStop { Offset = 0.55, Color = _accent.WithAlpha(color is null ? (byte)0 : (byte)0x26) });
        _glow.GradientStops.Add(new GradientStop { Offset = 1, Color = _accent.WithAlpha(0) });
    }

    private Brush AccentBrush => _accentBrush;

    private FrameworkElement Hero(MediaItem item)
    {
        var hero = new Grid { Height = 560 };
        if (AppServices.Images?.Maybe(item.Backdrop, 1920, 1, 80) is { } backdrop)
            hero.Children.Add(Ui.FadeIn(new Image
            {
                Source = new BitmapImage(backdrop) { DecodePixelWidth = 1920, DecodePixelType = DecodePixelType.Physical },
                Stretch = Stretch.UniformToFill,
                VerticalAlignment = VerticalAlignment.Top,
            }, 700));
        // Halo aux couleurs du film, sous les voiles : il se fond dans le noir en bas de l'en-tête.
        hero.Children.Add(new Border { Background = _glow, IsHitTestVisible = false });
        hero.Children.Add(new Border
        {
            Background = Gradient(new(0.5, 0), new(0.5, 1),
                (0, Color.FromArgb(0x40, 0, 0, 0)), (0.45, Color.FromArgb(0x26, 0, 0, 0)), (1, Color.FromArgb(0xFF, 0, 0, 0))),
        });
        hero.Children.Add(new Border
        {
            Background = Gradient(new(0, 0.5), new(1, 0.5), (0, Color.FromArgb(0xB3, 0, 0, 0)), (0.6, Color.FromArgb(0, 0, 0, 0))),
        });

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 32, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(Gutter, 0, Gutter, 28) };
        var posterRef = item.Kind == MediaKind.Episode ? item.Primary : item.Poster ?? item.Primary;
        var posterWidth = item.Kind == MediaKind.Episode ? 320.0 : 200.0;
        var posterHeight = item.Kind == MediaKind.Episode ? 180.0 : 300.0;
        if (AppServices.Images?.Maybe(posterRef, posterWidth, 1.5) is { } poster)
        {
            row.Children.Add(new Border
            {
                Width = posterWidth, Height = posterHeight, CornerRadius = new CornerRadius(12),
                Background = Ui.Res("OFSurfaceBrush"),
                Child = Ui.FadeIn(new Image
                {
                    Source = new BitmapImage(poster) { DecodePixelWidth = (int)(posterWidth * 1.5), DecodePixelType = DecodePixelType.Physical },
                    Stretch = Stretch.UniformToFill,
                }),
            });
        }
        var info = new StackPanel { Spacing = 12, VerticalAlignment = VerticalAlignment.Bottom, MaxWidth = 760 };
        if (item.Kind == MediaKind.Episode && item.SeriesName != null)
            info.Children.Add(new TextBlock { Text = item.SeriesName, FontSize = 18, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = Ui.Res("OFTextSecondaryBrush") });
        if (item.Kind != MediaKind.Episode && AppServices.Images?.Maybe(item.Logo, 460, 1.5) is { } logo)
            info.Children.Add(Ui.FadeIn(new Image
            {
                Source = new BitmapImage(logo) { DecodePixelWidth = 690, DecodePixelType = DecodePixelType.Physical },
                MaxHeight = 140, MaxWidth = 460, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 6),
            }));
        else
            info.Children.Add(new TextBlock { Text = item.Kind == MediaKind.Episode ? $"{item.EpisodeLabel} · {item.Name}" : item.Name, Style = Ui.StyleOf("OFDisplay"), MaxLines = 2 });
        var meta = MediaFormat.MetadataLine(item);
        if (meta.Count > 0) info.Children.Add(new TextBlock { Text = string.Join("  ·  ", meta), FontSize = 15, Foreground = Ui.Res("OFTextSecondaryBrush") });
        _badgesStrip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        UpdateBadges(item);
        info.Children.Add(_badgesStrip);
        row.Children.Add(info);
        hero.Children.Add(row);
        return hero;
    }

    /// <summary>Synopsis : 4 lignes, « Plus » pour tout lire (comme sur mobile).</summary>
    private static FrameworkElement Overview(string text)
    {
        var panel = new StackPanel { Spacing = 4, MaxWidth = 900, HorizontalAlignment = HorizontalAlignment.Left };
        var block = new TextBlock
        {
            Text = text, Style = Ui.StyleOf("OFBody"), FontSize = 16, LineHeight = 24,
            MaxLines = 4, TextTrimming = TextTrimming.WordEllipsis, TextWrapping = TextWrapping.Wrap,
        };
        panel.Children.Add(block);
        if (text.Length > 320)
        {
            var more = new HyperlinkButton { Content = L.T("Plus"), Padding = new Thickness(0), Foreground = Ui.Res("OFTextPrimaryBrush") };
            more.Click += (_, _) =>
            {
                var expanded = block.MaxLines == 0;
                block.MaxLines = expanded ? 4 : 0;
                more.Content = expanded ? L.T("Plus") : L.T("Moins");
            };
            panel.Children.Add(more);
        }
        return panel;
    }

    /// <summary>Informations techniques : vidéo (codec, définition, HDR) et pistes audio.</summary>
    private static FrameworkElement? TechnicalInfo(MediaItem item, string? versionId)
    {
        var streams = item.StreamsFor(versionId);
        var video = streams.FirstOrDefault(s => s.IsVideo);
        var audios = streams.Where(s => !s.IsVideo).ToList();
        if (video is null && audios.Count == 0) return null;
        var grid = new Grid { ColumnSpacing = 16, RowSpacing = 4, Margin = new Thickness(0, 8, 0, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var row = 0;
        void Add(string label, string value)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var l = new TextBlock { Text = label, Style = Ui.StyleOf("OFCaption"), Foreground = Ui.Res("OFTextTertiaryBrush") };
            var v = new TextBlock { Text = value, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap };
            Grid.SetRow(l, row);
            Grid.SetRow(v, row);
            Grid.SetColumn(v, 1);
            grid.Children.Add(l);
            grid.Children.Add(v);
            row++;
        }
        if (video != null)
        {
            Add(L.T("Vidéo"), string.Join(" · ", new[]
            {
                video.Codec.ToUpperInvariant(),
                QualityBadges.ResolutionLabel(video.Width, video.Height),
                video.Width != null && video.Height != null ? $"{video.Width}×{video.Height}" : null,
                video.BitDepth != null ? $"{video.BitDepth} bits" : null,
                video.VideoRange switch
                {
                    VideoRange.DolbyVision => "Dolby Vision",
                    VideoRange.Hdr10Plus => "HDR10+",
                    VideoRange.Hdr10 => "HDR10",
                    VideoRange.Hlg => "HLG",
                    _ => "SDR",
                },
            }.Where(x => !string.IsNullOrEmpty(x))));
        }
        foreach (var (a, i) in audios.Take(6).Select((a, i) => (a, i)))
            Add(i == 0 ? "Audio" : "", a.Title ?? string.Join(" · ", new[] { a.Codec.ToUpperInvariant(), a.Language }.Where(x => !string.IsNullOrEmpty(x))));
        if (audios.Count > 6) Add("", L.F("+ {0} autres pistes", audios.Count - 6));
        var section = new StackPanel { Spacing = 8, Margin = new Thickness(0, 12, 0, 0) };
        section.Children.Add(new TextBlock { Text = L.T("Informations techniques"), Style = Ui.StyleOf("OFTitle2") });
        section.Children.Add(grid);
        return section;
    }

    private static LinearGradientBrush Gradient(Windows.Foundation.Point start, Windows.Foundation.Point end, params (double Offset, Color Color)[] stops)
    {
        var brush = new LinearGradientBrush { StartPoint = start, EndPoint = end };
        foreach (var (offset, color) in stops) brush.GradientStops.Add(new GradientStop { Offset = offset, Color = color });
        return brush;
    }

    // ------------------------------------------------------------ Actions

    private MediaVersion? SelectedVersion(MediaItem item) =>
        item.Versions.Count == 0
            ? null
            : (_selectedVersionId != null ? item.Versions.FirstOrDefault(v => v.Id == _selectedVersionId) : null)
              ?? item.Versions[0];

    private void UpdateBadges(MediaItem item)
    {
        if (_badgesStrip is null) return;
        _badgesStrip.Children.Clear();
        var badges = QualityBadges.For(item.StreamsFor(SelectedVersion(item)?.Id));
        _badgesStrip.Visibility = badges.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var b in badges)
        {
            _badgesStrip.Children.Add(new Border
            {
                BorderBrush = Ui.Res("OFTextTertiaryBrush"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(5),
                Padding = new Thickness(7, 2, 7, 2),
                Child = new TextBlock { Text = b, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = Ui.Res("OFTextSecondaryBrush") },
            });
        }
    }

    private void UpdateVersionUi()
    {
        UpdateBadges(_item);
        if (_techHost != null) _techHost.Content = TechnicalInfo(_item, SelectedVersion(_item)?.Id);
        BuildActions(_item);
    }

    private void BuildActions(MediaItem item)
    {
        _actions.Children.Clear();
        var selectedVersion = SelectedVersion(item);
        if (item.Kind.IsPlayableVideo())
        {
            var resume = item.User.PositionTicks > 0;
            var play = Ui.Primary(resume ? L.T("Reprendre") : L.T("Lecture"), "");
            play.Click += (_, _) => PlayerLauncher.Play(item, mediaSourceId: SelectedVersion(item)?.Id);
            _actions.Children.Add(play);
            if (resume)
            {
                var restart = Ui.Round("", L.T("Lire depuis le début"));
                restart.Click += (_, _) => PlayerLauncher.Play(item, fromStart: true, mediaSourceId: SelectedVersion(item)?.Id);
                _actions.Children.Add(restart);
            }
        }
        else if (item.Kind == MediaKind.Series && _nextUp is { } next)
        {
            var label = next.User.PositionTicks > 0 ? L.T("Reprendre") : L.T("Lecture");
            var play = Ui.Primary($"{label} {next.EpisodeLabel}", "");
            play.Click += (_, _) => PlayerLauncher.Play(next);
            _actions.Children.Add(play);
        }
        if (item.Versions.Count > 1 && selectedVersion != null)
        {
            var versionButton = Ui.Secondary(L.F("Version : {0}", selectedVersion.Label), "\uE8AB");
            var tip = L.T("Choisir la version du fichier");
            ToolTipService.SetToolTip(versionButton, tip);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(versionButton, tip);
            var menu = new MenuFlyout();
            foreach (var v in item.Versions)
            {
                var entry = new ToggleMenuFlyoutItem { Text = v.Label, IsChecked = v.Id == selectedVersion.Id };
                entry.Click += (_, _) =>
                {
                    if (_selectedVersionId == v.Id) return;
                    _selectedVersionId = v.Id;
                    UpdateVersionUi();
                };
                menu.Items.Add(entry);
            }
            versionButton.Click += (_, _) => menu.ShowAt(versionButton);
            _actions.Children.Add(versionButton);
        }
        if (item.Kind is not (MediaKind.Person or MediaKind.BoxSet))
        {
            var played = Ui.Round(item.User.Played ? "" : "", item.User.Played ? L.T("Marquer comme non vu") : L.T("Marquer comme vu"));
            if (item.User.Played) played.Background = AccentBrush;
            played.Click += async (_, _) => await Toggle(() => AppServices.Media!.SetPlayedAsync(item.Id, !_item.User.Played), reloadSeries: true);
            _actions.Children.Add(played);
        }
        if (item.Kind != MediaKind.Person)
        {
            var fav = Ui.Round(item.User.Favorite ? "" : "", item.User.Favorite ? L.T("Retirer des favoris") : L.T("Ajouter aux favoris"));
            if (item.User.Favorite) ((FontIcon)fav.Content).Foreground = FavoriteHeartBrush;
            fav.Click += async (_, _) => await Toggle(() => AppServices.Media!.SetFavoriteAsync(item.Id, !_item.User.Favorite), reloadSeries: false);
            _actions.Children.Add(fav);
        }
        if (item.Kind.IsPlayableVideo()) _actions.Children.Add(DownloadButton(item));
        if (item.Kind is MediaKind.Series or MediaKind.Season) _actions.Children.Add(DownloadManyButton(item));
        if (item.Kind.IsPlayableVideo() || item.Kind == MediaKind.Series)
        {
            var playOn = Ui.Round("", L.T("Lire sur…"));
            playOn.Click += (_, _) => _ = RemoteDialog.ShowMenuAsync(playOn, item);
            _actions.Children.Add(playOn);
        }
        if (item.Trailers.Count > 0)
        {
            var trailer = Ui.Round("\uE8B2", L.T("Bande-annonce"));
            trailer.Click += async (_, _) => await Windows.System.Launcher.LaunchUriAsync(item.Trailers[0].Url);
            _actions.Children.Add(trailer);
        }
        if (item.Kind.IsPlayableVideo() && MediaFormat.Remaining(item) is { } remaining && item.User.Progress is { } progress)
        {
            var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            bar.Children.Add(new ProgressBar { Width = 120, Value = progress * 100, VerticalAlignment = VerticalAlignment.Center, Foreground = AccentBrush });
            bar.Children.Add(new TextBlock { Text = remaining, Style = Ui.StyleOf("OFCaption"), VerticalAlignment = VerticalAlignment.Center });
            _actions.Children.Add(bar);
        }
    }

    private Button DownloadButton(MediaItem item)
    {
        var downloads = AppServices.Downloads;
        var record = downloads.Find(item.Id);
        var button = Ui.Round(record?.Status == OptiFin.Core.Downloads.DownloadStatus.Complete ? "\uE73E" : "\uE896", record is null
            ? L.T("Télécharger pour regarder sans connexion")
            : record.Status == OptiFin.Core.Downloads.DownloadStatus.Complete ? L.T("Téléchargé · voir les téléchargements") : L.T("Téléchargement en cours · voir les téléchargements"));
        button.Click += async (_, _) =>
        {
            if (downloads.Find(item.Id) != null)
            {
                Nav.Section(typeof(DownloadsPage));
                return;
            }
            button.IsEnabled = false;
            try
            {
                var dto = await AppServices.Media!.ItemRawAsync(item.Id);
                downloads.Enqueue(dto, SelectedVersion(item)?.Id);
                _ = SavePosterAsync(item);
                BuildActions(_item);
            }
            catch (OptiFin.Core.Api.ApiException e)
            {
                OptiFin.Core.Logging.AppLog.Warn("downloads", L.F("Téléchargement impossible : {0}", e.UserMessage));
                button.IsEnabled = true;
            }
        };
        return button;
    }

    /// <summary>Saison : tout de suite. Série : choix d'une saison ou de toute la série.</summary>
    private Button DownloadManyButton(MediaItem item)
    {
        var button = Ui.Round("", item.Kind == MediaKind.Season ? L.T("Télécharger la saison") : L.T("Télécharger des épisodes"));
        button.Click += async (_, _) =>
        {
            if (item.Kind == MediaKind.Season && item.SeriesId is { } parent)
            {
                await ConfirmDownloadAsync(parent, item.Id, item.Name);
                return;
            }
            var menu = new MenuFlyout();
            var all = new MenuFlyoutItem { Text = L.T("Toute la série") };
            all.Click += (_, _) => _ = ConfirmDownloadAsync(item.Id, null, item.Name);
            menu.Items.Add(all);
            try
            {
                var seasons = await AppServices.Media!.SeasonsAsync(item.Id);
                if (seasons.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
                foreach (var season in seasons)
                {
                    var entry = new MenuFlyoutItem { Text = season.Name };
                    entry.Click += (_, _) => _ = ConfirmDownloadAsync(item.Id, season.Id, season.Name);
                    menu.Items.Add(entry);
                }
            }
            catch (ApiException e)
            {
                AppLog.Warn("downloads", e.UserMessage);
            }
            if (!IsLoaded || !button.IsLoaded) return;
            menu.ShowAt(button);
        };
        return button;
    }

    /// <summary>Annonce le nombre d'épisodes et la place nécessaire avant de lancer la file.</summary>
    private async Task ConfirmDownloadAsync(string seriesId, string? seasonId, string title)
    {
        var downloads = AppServices.Downloads;
        string? message = null;
        IReadOnlyList<OptiFin.Core.Api.BaseItemDto> episodes = [];
        try
        {
            episodes = [.. (await AppServices.Media!.DownloadableEpisodesAsync(seriesId, seasonId)).Where(e => downloads.Find(e.Id!) is null)];
            if (episodes.Count == 0) message = L.T("Tous les épisodes disponibles sont déjà téléchargés.");
        }
        catch (ApiException e)
        {
            message = e.UserMessage;
        }
        if (!IsLoaded || XamlRoot is null) return;
        var size = episodes.Sum(e => e.MediaSources?.FirstOrDefault()?.Size ?? 0);
        var free = downloads.FreeBytes();
        var enoughSpace = free is not { } f || size < f;
        message ??= enoughSpace
            ? L.F("{0} · {1}", L.Count(episodes.Count, "{0} épisode", "{0} épisodes"), MediaFormat.FileSize(size))
            : L.F("Pas assez de place sur le disque : il faut {0}, il reste {1}.", MediaFormat.FileSize(size), MediaFormat.FileSize(free ?? 0));
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = title,
            Content = message,
            CloseButtonText = L.T("Annuler"),
            RequestedTheme = ElementTheme.Dark,
        };
        if (episodes.Count > 0 && enoughSpace)
        {
            dialog.PrimaryButtonText = L.T("Télécharger");
            dialog.DefaultButton = ContentDialogButton.Primary;
        }
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        foreach (var episode in episodes)
        {
            downloads.Enqueue(episode);
            _ = SavePosterAsync(MediaMapper.FromDto(episode));
        }
        Nav.Section(typeof(DownloadsPage));
    }

    /// <summary>Affiche gardée pour la page Téléchargements, sans connexion (facultatif).</summary>
    private static async Task SavePosterAsync(MediaItem item)
    {
        try
        {
            if (item.Poster is not { } poster || AppServices.Images is not { } images) return;
            var url = images.Image(poster, 128, 2, format: "Jpg");
            var bytes = await JellyfinClient.GetPublicBytesAsync(url, TimeSpan.FromSeconds(10));
            var path = AppServices.Downloads.PosterPathOf(item.Id);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            await File.WriteAllBytesAsync(path, bytes);
        }
        catch (Exception e)
        {
            OptiFin.Core.Logging.AppLog.Debug("downloads", $"Affiche non enregistrée : {e.Message}");
        }
    }

    private async Task Toggle(Func<Task<UserState>> call, bool reloadSeries)
    {
        try
        {
            var state = await call();
            _item = _item with { User = state };
            // Série ou saison marquée vue : les coches de tous ses épisodes changent aussi.
            if (reloadSeries && _item.Kind is MediaKind.Series or MediaKind.Season) await LoadAsync();
            else BuildActions(_item);
        }
        catch (ApiException e)
        {
            AppLog.Warn("details", e.UserMessage);
        }
    }

    private static FrameworkElement? Credits(MediaItem item)
    {
        var lines = new List<(string Label, string Value)>();
        if (item.Genres.Count > 0) lines.Add(("Genres", string.Join(", ", item.Genres.Select(g => g.Name))));
        var directors = item.People.Where(p => p.Kind == PersonKind.Director).Select(p => p.Name).ToList();
        if (directors.Count > 0) lines.Add((L.T("Réalisation"), string.Join(", ", directors)));
        var writers = item.People.Where(p => p.Kind == PersonKind.Writer).Select(p => p.Name).Take(3).ToList();
        if (writers.Count > 0) lines.Add((L.T("Scénario"), string.Join(", ", writers)));
        if (item.Studios.Count > 0) lines.Add(("Studio", string.Join(", ", item.Studios.Take(2).Select(s => s.Name))));
        if (lines.Count == 0) return null;
        var grid = new Grid { ColumnSpacing = 24, RowSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < lines.Count; i++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = new TextBlock { Text = lines[i].Label, Style = Ui.StyleOf("OFCaption") };
            var value = new TextBlock { Text = lines[i].Value, FontSize = 13, TextWrapping = TextWrapping.Wrap, Foreground = Ui.Res("OFTextPrimaryBrush") };
            Grid.SetRow(label, i);
            Grid.SetRow(value, i);
            Grid.SetColumn(value, 1);
            grid.Children.Add(label);
            grid.Children.Add(value);
        }
        return grid;
    }

    // ------------------------------------------------------------ Saisons, épisodes, distribution

    private async Task LoadExtrasAsync(MediaItem item, MediaRepository media, CancellationToken ct)
    {
        switch (item.Kind)
        {
            case MediaKind.Series:
                await SeriesAsync(item, media, ct);
                break;
            case MediaKind.Season when item.SeriesId != null:
                await EpisodesAsync(item.SeriesId, item.Id, media, ct, _extras);
                break;
            case MediaKind.BoxSet or MediaKind.Folder or MediaKind.Playlist:
                AddRow(L.T("Contenu"), await media.ChildrenAsync(item.Id, ct: ct), CardStyle.Poster);
                break;
            case MediaKind.Person:
                AddRow(L.T("Filmographie"), await media.CreditsAsync(item.Id, ct), CardStyle.Poster);
                return;
        }
        var cast = item.People.Where(p => p.Kind is PersonKind.Actor or PersonKind.GuestStar).Take(30).ToList();
        if (cast.Count > 0) _extras.Children.Add(CastRow(cast));
        if (item.Kind is MediaKind.Movie or MediaKind.Series)
        {
            try
            {
                var similar = await media.SimilarAsync(item.Id, ct: ct);
                AddRow(L.T("Titres similaires"), similar, CardStyle.Poster);
            }
            catch (ApiException)
            {
            }
        }
    }

    private void AddRow(string title, IReadOnlyList<MediaItem> items, CardStyle style)
    {
        if (items.Count == 0) return;
        var row = new MediaRow(title, items, style, Gutter);
        row.ItemActivated += HomePage.Open;
        _extras.Children.Add(row);
    }

    private async Task SeriesAsync(MediaItem series, MediaRepository media, CancellationToken ct)
    {
        var seasonsTask = media.SeasonsAsync(series.Id, ct);
        var nextTask = media.NextUpForAsync(series.Id, ct);
        var seasons = await seasonsTask;
        var next = await nextTask;
        if (ct.IsCancellationRequested) return;
        if (_nextUp?.Id != next?.Id || _nextUp?.User.PositionTicks != next?.User.PositionTicks)
        {
            _nextUp = next;
            BuildActions(_item);
        }
        if (seasons.Count == 0) return;

        var section = new StackPanel { Spacing = 16 };
        var tabs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(Gutter, 0, Gutter, 0) };
        var episodes = new StackPanel();
        section.Children.Add(new ScrollViewer
        {
            Content = tabs, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        });
        section.Children.Add(episodes);
        _extras.Children.Add(section);

        var initial = seasons.FirstOrDefault(s => s.Id == next?.SeasonId) ?? seasons[0];
        void Select(MediaItem season)
        {
            foreach (var child in tabs.Children.OfType<ToggleButton>()) child.IsChecked = (string)child.Tag == season.Id;
            _episodesCts?.Cancel();
            _episodesCts?.Dispose();
            _episodesCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            _ = EpisodesAsync(series.Id, season.Id, media, _episodesCts.Token, episodes, replace: true);
        }
        foreach (var season in seasons)
        {
            var tab = new ToggleButton
            {
                Content = season.Name,
                Tag = season.Id,
                CornerRadius = new CornerRadius(18),
                Padding = new Thickness(16, 8, 16, 8),
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            };
            tab.Click += (_, _) => Select(season);
            tabs.Children.Add(tab);
        }
        Select(initial);
    }

    private async Task EpisodesAsync(string seriesId, string seasonId, MediaRepository media, CancellationToken ct, Panel target,
        bool replace = false)
    {
        IReadOnlyList<MediaItem> list;
        try
        {
            list = await media.EpisodesAsync(seriesId, seasonId, ct);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        catch (ApiException e)
        {
            AppLog.Warn("details", $"Épisodes indisponibles : {e.Message}");
            if (ct.IsCancellationRequested) return;
            // Jamais les épisodes d'une autre saison sous l'onglet choisi.
            if (replace) target.Children.Clear();
            var failed = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, Padding = new Thickness(Gutter, 0, Gutter, 0) };
            failed.Children.Add(new TextBlock { Text = e.UserMessage, Style = Ui.StyleOf("OFCaption"), VerticalAlignment = VerticalAlignment.Center });
            var retry = Ui.Secondary(L.T("Réessayer"));
            retry.Click += (_, _) =>
            {
                target.Children.Remove(failed);
                _ = EpisodesAsync(seriesId, seasonId, media, ct, target, replace);
            };
            failed.Children.Add(retry);
            target.Children.Add(failed);
            return;
        }
        if (ct.IsCancellationRequested) return;
        if (replace) target.Children.Clear();
        var column = new StackPanel { Spacing = 8, Padding = new Thickness(Gutter - 12, 0, Gutter, 0), MaxWidth = 1200, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var episode in list) column.Children.Add(EpisodeRow(episode));
        target.Children.Add(column);
    }

    /// <summary>Épisode : vignette (lecture au clic), titre, durée, synopsis, progression.</summary>
    private FrameworkElement EpisodeRow(MediaItem e)
    {
        var row = new HandGrid { Padding = new Thickness(12), CornerRadius = new CornerRadius(14), ColumnSpacing = 20, IsTabStop = true, UseSystemFocusVisuals = true };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(260) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var thumb = new Grid { Height = 146, Width = 260, CornerRadius = new CornerRadius(10), Background = Ui.Res("OFSurfaceBrush") };
        if (AppServices.Images?.Maybe(e.Landscape, 260, 1.5) is { } url)
            thumb.Children.Add(Ui.FadeIn(new Image
            {
                Source = new BitmapImage(url) { DecodePixelWidth = 390, DecodePixelType = DecodePixelType.Physical },
                Stretch = Stretch.UniformToFill,
            }));
        if (e.User.Progress is { } progress)
            thumb.Children.Add(new ProgressBar { Value = progress * 100, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(8, 0, 8, 8), Foreground = AccentBrush });
        var playIcon = new Border
        {
            Width = 44, Height = 44, CornerRadius = new CornerRadius(22), Opacity = 0,
            Background = EpisodePlayBg,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Child = new FontIcon { Glyph = "", FontSize = 16, Foreground = Ui.BlackBrush },
            OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(150) },
        };
        thumb.Children.Add(playIcon);
        // Coche « vu » sur la vignette (comme les cartes et l'appli mobile).
        var badge = new Border
        {
            Width = 24, Height = 24, CornerRadius = new CornerRadius(12), Margin = new Thickness(8),
            Background = EpisodeBadgeBg,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            Child = new FontIcon { Glyph = "", FontSize = 12, Foreground = Ui.WhiteBrush },
        };
        thumb.Children.Add(badge);
        row.Children.Add(thumb);
        var text = new StackPanel { Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var head = $"{e.IndexNumber}. {e.Name}";
        text.Children.Add(new TextBlock { Text = head, FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        var meta = new List<string>();
        if (MediaFormat.Duration(e.Runtime) is { } d) meta.Add(d);
        if (e.PremiereDate is { } date) meta.Add(date.ToString("d MMM yyyy", L.Culture));
        if (meta.Count > 0) text.Children.Add(new TextBlock { Text = string.Join(" · ", meta), Style = Ui.StyleOf("OFCaption") });
        if (e.Overview is { } overview)
            text.Children.Add(new TextBlock { Text = overview, FontSize = 14, MaxLines = 3, TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.WordEllipsis, Foreground = Ui.Res("OFTextSecondaryBrush") });
        Grid.SetColumn(text, 1);
        row.Children.Add(text);

        // Bouton vu / non vu : coche pleine aux couleurs du film quand l'épisode est vu.
        var played = e.User.Played;
        var toggle = Ui.Round("", "", 40);
        toggle.VerticalAlignment = VerticalAlignment.Center;
        var idle = toggle.Background;
        void ShowPlayed()
        {
            badge.Visibility = played ? Visibility.Visible : Visibility.Collapsed;
            toggle.Background = played ? AccentBrush : idle;
            ((FontIcon)toggle.Content).Opacity = played ? 1 : 0.5;
            var tip = played ? L.T("Marquer comme non vu") : L.T("Marquer comme vu");
            ToolTipService.SetToolTip(toggle, tip);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(toggle, tip);
        }
        ShowPlayed();
        toggle.Click += async (_, _) =>
        {
            try
            {
                played = (await AppServices.Media!.SetPlayedAsync(e.Id, !played)).Played;
                ShowPlayed();
            }
            catch (ApiException ex)
            {
                AppLog.Warn("details", ex.UserMessage);
            }
        };
        // Le bouton ne lance pas la lecture de la ligne (Tapped remonte jusqu'à elle).
        toggle.Tapped += (_, args) => args.Handled = true;
        Grid.SetColumn(toggle, 2);
        row.Children.Add(toggle);

        row.Background = Ui.TransparentBrush;
        Ui.Clickable(row, () => PlayerLauncher.Play(e), Ui.TransparentBrush, Ui.Res("OFSurfaceBrush"));
        row.PointerEntered += (_, _) => playIcon.Opacity = 1;
        row.PointerExited += (_, _) => playIcon.Opacity = 0;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row, L.F("Lire {0}", head));
        return row;
    }

    private static FrameworkElement CastRow(IReadOnlyList<PersonCredit> cast)
    {
        var section = new StackPanel { Spacing = 12 };
        section.Children.Add(new TextBlock { Text = L.T("Distribution"), Style = Ui.StyleOf("OFTitle2"), Margin = new Thickness(Gutter, 0, Gutter, 0) });
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 20, Padding = new Thickness(Gutter, 4, Gutter, 4) };
        foreach (var p in cast)
        {
            var cell = new HandGrid { Width = 112, IsTabStop = true, UseSystemFocusVisuals = true, CornerRadius = new CornerRadius(12), Padding = new Thickness(0, 4, 0, 4) };
            var stack = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
            var avatar = Ui.Avatar(p.Name, AppServices.Images?.Maybe(p.Image, 96, 2), 96);
            avatar.HorizontalAlignment = HorizontalAlignment.Center;
            stack.Children.Add(avatar);
            stack.Children.Add(new TextBlock { Text = p.Name, FontSize = 13, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxLines = 2 });
            if (p.Role is { } role)
                stack.Children.Add(new TextBlock { Text = role, Style = Ui.StyleOf("OFCaption"), TextAlignment = TextAlignment.Center, MaxLines = 1 });
            cell.Children.Add(stack);
            cell.Background = Ui.TransparentBrush;
            Ui.Clickable(cell, () => HomePage.Open(new MediaItem { Id = p.Id, Name = p.Name, Kind = MediaKind.Person }), Ui.TransparentBrush, Ui.Res("OFSurfaceBrush"));
            panel.Children.Add(cell);
        }
        section.Children.Add(new ScrollViewer
        {
            Content = panel, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        });
        return section;
    }
}
