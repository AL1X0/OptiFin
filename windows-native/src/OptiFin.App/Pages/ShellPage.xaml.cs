using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using OptiFin.App.Controls;
using OptiFin.App.Services;
using Windows.System;
using OptiFin.Core.Localization;

namespace OptiFin.App.Pages;

/// <summary>
/// Coquille une fois connecté : barre du haut intégrée à la barre de titre (logo et serveur,
/// rubriques Accueil / Bibliothèques / Recherche, menu du profil), transparente sur l'image à la
/// une puis opaque quand la page défile. Raccourcis : Ctrl+F (recherche), Alt+← et bouton
/// « précédent » de la souris.
/// </summary>
public sealed partial class ShellPage : Page
{
    private readonly List<(NavTab Tab, Type Page)> _tabs = [];

    public ShellPage()
    {
        InitializeComponent();
        OptiFin.App.Controls.Ui.Translate(this);
        Nav.ContentFrame = ContentFrame;
        Logo.Source = new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "Logo.png")))
        {
            DecodePixelWidth = 46,
            DecodePixelType = DecodePixelType.Physical,
        };
        if (AppServices.Session is { } session)
        {
            ServerName.Text = session.Server.Name;
            UserName.Text = session.Account.UserName;
            var avatar = session.Account.AvatarTag is null ? null
                : AppServices.Images?.UserAvatar(session.Account.UserId, 32, 2, session.Account.AvatarTag);
            AvatarHost.Child = Ui.Avatar(session.Account.UserName, avatar, 32);
            ToolTipService.SetToolTip(Brand, $"{session.Server.Name} · {session.Server.BaseUrl}");
        }

        AddTab(L.T("Accueil"), "\uE80F", typeof(HomePage));
        AddTab(L.T("Bibliothèques"), "\uE8F1", typeof(LibrariesPage));
        AddTab(L.T("Téléchargements"), "\uE896", typeof(DownloadsPage));
        SetupUpdate();
        ProfileButton.Flyout = ProfileMenu();
        SetupSearch();
        PartyButton.Flyout = new Flyout
        {
            Content = new WatchPartyPanel(),
            Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight,
        };
        WatchParty.Changed += UpdatePartyButton;
        WatchParty.Notice += ShowNotice;
        UpdatePartyButton();
        SetupSelection();

        BackButton.Click += (_, _) => Nav.Back();
        // Nav.Section vide l'historique après la navigation : on remet le bouton à jour ensuite.
        Nav.ContentNavigated += UpdateBackButton;
        Nav.Scrolled += OnScrolled;
        Loaded += (_, _) =>
        {
            // Focus initial sur la page elle-même : pas de cadre de focus au lancement.
            IsTabStop = true;
            UseSystemFocusVisuals = false;
            Focus(FocusState.Programmatic);
            Nav.ContentNavigated -= UpdateBackButton;
            Nav.ContentNavigated += UpdateBackButton;
            Nav.Scrolled -= OnScrolled;
            Nav.Scrolled += OnScrolled;
            StartRequests();
            // La barre du haut sert de barre de titre : seule la zone vide déplace la fenêtre.
            Nav.Window.UseTitleBar(DragArea);
            UpdateCaptionInset();
        };
        Unloaded += (_, _) =>
        {
            Nav.ContentNavigated -= UpdateBackButton;
            Nav.Scrolled -= OnScrolled;
            WatchParty.Changed -= UpdatePartyButton;
            WatchParty.Notice -= ShowNotice;
            MediaActions.Notice -= ShowActionNotice;
            MediaActions.SelectionChanged -= UpdateSelectionBar;
            _requests?.Dispose();
            _requests = null;
            AppUpdater.AvailableChanged -= UpdateUpdateButton;
            MediaActions.EndSelection();
            if (ReferenceEquals(Nav.ContentFrame, ContentFrame)) Nav.Window.UseTitleBar(null);
        };
        ContentFrame.Navigated += (_, e) =>
        {
            UpdateBackButton();
            OnScrolled(0);
            // La sélection ne survit pas au changement de page.
            MediaActions.EndSelection();
            // En quittant la recherche, la barre se vide.
            if (e.SourcePageType != typeof(SearchPage) && SearchInput.Text.Length > 0)
            {
                _leavingSearch = true;
                SearchInput.Text = "";
                _leavingSearch = false;
            }
            // Fiche, bibliothèque… : la rubrique d'origine reste en surbrillance. Les réglages n'en ont pas.
            if (_tabs.Any(t => t.Page == e.SourcePageType) || e.SourcePageType == typeof(SearchPage) || e.SourcePageType == typeof(SettingsPage))
                foreach (var (tab, page) in _tabs) tab.Selected = page == e.SourcePageType;
        };
        SizeChanged += (_, _) => FitBar();
        // Les rubriques et le bouton retour changent de largeur : la barre se réajuste.
        foreach (var part in new FrameworkElement[] { Tabs, Brand, PartyButton, ProfileButton }) part.SizeChanged += (_, _) => FitBar();
        BackButton.RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => FitBar());
        UpdateButton.RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => FitBar());

        // Raccourcis sans info-bulle « Ctrl+F » qui surgissait au survol de la page.
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        KeyboardAccelerators.Add(Accelerator(VirtualKey.F, VirtualKeyModifiers.Control, () => SearchInput.Focus(FocusState.Keyboard)));
        KeyboardAccelerators.Add(Accelerator(VirtualKey.Left, VirtualKeyModifiers.Menu, () => Nav.Back()));
        KeyboardAccelerators.Add(Accelerator(VirtualKey.GoBack, VirtualKeyModifiers.None, () => Nav.Back()));
        // Bouton « précédent » des souris à 5 boutons.
        PointerPressed += (_, e) =>
        {
            if (e.GetCurrentPoint(this).Properties.IsXButton1Pressed && Nav.Back()) e.Handled = true;
        };

        Nav.Section(typeof(HomePage));
    }

    private static KeyboardAccelerator Accelerator(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
    {
        var a = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
        a.Invoked += (_, e) =>
        {
            action();
            e.Handled = true;
        };
        return a;
    }

    private NavTab AddTab(string label, string glyph, Type page, int at = -1)
    {
        var tab = new NavTab(label, glyph);
        tab.Activated += () => Nav.Section(page);
        if (at < 0) at = _tabs.Count;
        Tabs.Children.Insert(at, tab);
        _tabs.Insert(at, (tab, page));
        return tab;
    }

    // ------------------------------------------------------------ Place dans la barre

    private bool _searching;

    /// <summary>
    /// Fenêtre étroite : le nom du serveur, celui du compte et « Soirée » s'effacent, la recherche se resserre,
    /// puis les rubriques se réduisent à leur icône si elles ne tiennent toujours pas.
    /// </summary>
    private void FitBar()
    {
        var width = ActualWidth;
        if (width <= 0) return;
        UpdateCaptionInset();
        var compact = width < 1180;
        ServerName.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        PartyLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        UserName.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        // Place prise par le reste, telle qu'affichée (la barre se réajuste dès que l'un d'eux change de largeur).
        static double Taken(FrameworkElement e) => e.Visibility == Visibility.Visible ? e.ActualWidth + e.Margin.Left + e.Margin.Right + 8 : 0;
        var around = 20 + 24 + Taken(BackButton) + Taken(Brand) + Taken(UpdateButton) + Taken(PartyButton) + Taken(ProfileButton) + CaptionColumn.Width.Value;
        var gaps = 4 * (_tabs.Count - 1);
        // Un peu de vide pour déplacer la fenêtre, et la recherche doit rester lisible.
        var free = width - around - 60 - _tabs.Sum(t => t.Tab.FullWidth) - gaps;
        var room = free < 170;
        foreach (var (tab, _) in _tabs) tab.Compact = room;
        if (room) free = width - around - 60 - _tabs.Sum(t => t.Tab.CompactWidth) - gaps;
        SearchBox.Width = Math.Clamp(free, 170, _searching ? 360 : 290);
        SearchInput.PlaceholderText = SearchBox.Width < 280 ? L.T("Rechercher…") : L.T("Rechercher un titre, une personne…");
    }

    // ------------------------------------------------------------ Demande (greffon AskFin)

    private RequestsService? _requests;
    private NavTab? _requestsTab;

    private void StartRequests()
    {
        if (_requests != null) return;
        _requests = RequestsService.Start();
        SetupRequests();
    }

    private void SetupRequests()
    {
        if (_requests is not { } requests) return;
        requests.Notice += (text, glyph, action) => ShowNotice(text, glyph, action);
        requests.TabChanged += UpdateRequestsTab;
        requests.NewsChanged += UpdateRequestsTab;
    }

    /// <summary>Onglet entre « Bibliothèques » et « Téléchargements », seulement si le serveur a le greffon.</summary>
    private void UpdateRequestsTab()
    {
        if (_requests is not { } requests) return;
        if (_requestsTab != null && (requests.Tab is null || _requestsTab.Label != requests.TabName))
        {
            Tabs.Children.Remove(_requestsTab);
            _tabs.RemoveAll(t => ReferenceEquals(t.Tab, _requestsTab));
            _requestsTab = null;
            if (requests.Tab is null && ContentFrame.Content is RequestsPage) Nav.Section(typeof(HomePage));
        }
        if (requests.Tab is null) return;
        if (_requestsTab is null)
        {
            _requestsTab = AddTab(requests.TabName, "\uE710", typeof(RequestsPage), at: 2);
            _requestsTab.Compact = _compactTabs;
            _requestsTab.Selected = ContentFrame.Content is RequestsPage;
            // Un nom de plus dans la barre : la place est à recompter avec les noms affichés.
            if (_compactTabs)
            {
                _compactTabs = false;
                foreach (var (tab, _) in _tabs) tab.Compact = false;
            }
        }
        _requestsTab.Badge = requests.News;
    }

    // ------------------------------------------------------------ Mise à jour

    private void SetupUpdate()
    {
        AppUpdater.AvailableChanged += UpdateUpdateButton;
        UpdateButton.Click += (_, _) =>
        {
            if (AppUpdater.Available is { } update && XamlRoot is { } root) _ = UpdateDialog.ShowAsync(root, update);
        };
        UpdateUpdateButton();
    }

    private void UpdateUpdateButton()
    {
        UpdateButton.Visibility = AppUpdater.Available is null ? Visibility.Collapsed : Visibility.Visible;
        if (AppUpdater.Available is not { } update) return;
        var text = L.F("Mise à jour {0} disponible", update.Version);
        ToolTipService.SetToolTip(UpdateButton, text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(UpdateButton, text);
    }

    /// <summary>Menu du profil : réglages, autres comptes enregistrés (bascule rapide), ajout, déconnexion.</summary>
    private static MenuFlyout ProfileMenu()
    {
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        menu.Opening += (_, _) => FillProfileMenu(menu);
        return menu;
    }

    private static void FillProfileMenu(MenuFlyout menu)
    {
        menu.Items.Clear();
        var settings = new MenuFlyoutItem { Text = L.T("Réglages"), Icon = new FontIcon { Glyph = "\uE713" } };
        settings.Click += (_, _) => Nav.Go(typeof(SettingsPage));
        menu.Items.Add(settings);
        var current = AppServices.Session?.Account.Id;
        var others = AppServices.Accounts.Accounts().Where(a => a.Id != current).ToList();
        if (others.Count > 0)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            foreach (var account in others)
            {
                var item = new MenuFlyoutItem { Text = $"{account.UserName} · {account.ServerName}", Icon = new FontIcon { Glyph = "\uE77B" } };
                item.Click += (_, _) =>
                {
                    AppServices.SwitchTo(account.Id);
                    // Jeton perdu : reconnexion à ce serveur, identifiant prérempli.
                    if (AppServices.Session?.Account.Id != account.Id)
                        Nav.PushRoot(typeof(LoginPage), new LoginRequest(account.Server, account.UserName));
                };
                menu.Items.Add(item);
            }
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        var add = new MenuFlyoutItem { Text = L.T("Ajouter un compte"), Icon = new FontIcon { Glyph = "\uE8FA" } };
        add.Click += (_, _) => Nav.PushRoot(typeof(ConnectPage));
        var signOut = new MenuFlyoutItem { Text = L.T("Se déconnecter"), Icon = new FontIcon { Glyph = "\uE7E8" } };
        signOut.Click += async (_, _) => await AppServices.SignOutAsync();
        menu.Items.Add(add);
        menu.Items.Add(signOut);
    }

    // ------------------------------------------------------------ Recherche

    private bool _leavingSearch;

    private void SetupSearch()
    {
        SearchInput.TextChanged += (_, _) =>
        {
            var text = SearchInput.Text;
            SearchClear.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (_leavingSearch) return;
            if (ContentFrame.Content is not SearchPage)
            {
                if (text.Trim().Length == 0) return;
                Nav.Go(typeof(SearchPage));
            }
            (ContentFrame.Content as SearchPage)?.SetQuery(text);
        };
        SearchInput.GotFocus += (_, _) => { _searching = true; FitBar(); };
        SearchInput.LostFocus += (_, _) => { _searching = false; FitBar(); };
        SearchInput.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Escape) return;
            SearchInput.Text = "";
            if (ContentFrame.Content is SearchPage) Nav.Back();
            e.Handled = true;
        };
        SearchClear.Click += (_, _) =>
        {
            SearchInput.Text = "";
            SearchInput.Focus(FocusState.Programmatic);
        };
    }

    // ------------------------------------------------------------ Soirée

    private void UpdatePartyButton()
    {
        var group = WatchParty.Group;
        PartyLabel.Text = group is null ? L.T("Soirée") : $"{group.Name} · {group.Participants.Count}";
        PartyIcon.Foreground = Ui.Res(group is null ? "OFTextPrimaryBrush" : "OFAccentBrush");
        PartyButton.BorderBrush = group is null
            ? Ui.TransparentBrush
            : Ui.Res("OFAccentBrush");
    }

    // ------------------------------------------------------------ Sélection multiple

    private void SetupSelection()
    {
        MediaActions.Notice += ShowActionNotice;
        MediaActions.SelectionChanged += UpdateSelectionBar;
        SelectionPlayed.Click += (_, _) => _ = MediaActions.SetPlayedAsync([.. MediaActions.Selected], true);
        SelectionUnplayed.Click += (_, _) => _ = MediaActions.SetPlayedAsync([.. MediaActions.Selected], false);
        SelectionFavorite.Click += (_, _) => _ = MediaActions.SetFavoriteAsync([.. MediaActions.Selected], true);
        var more = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        var unfavorite = new MenuFlyoutItem { Text = L.T("Retirer des favoris"), Icon = new FontIcon { Glyph = "" } };
        unfavorite.Click += (_, _) => _ = MediaActions.SetFavoriteAsync([.. MediaActions.Selected], false);
        var clear = new MenuFlyoutItem { Text = L.T("Tout désélectionner"), Icon = new FontIcon { Glyph = "" } };
        clear.Click += (_, _) => MediaActions.ClearSelection();
        more.Items.Add(unfavorite);
        more.Items.Add(clear);
        SelectionMore.Flyout = more;
        SelectionClose.Click += (_, _) => MediaActions.EndSelection();
        // Échap quitte la sélection (et seulement elle : sinon la touche suit son cours).
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            if (!MediaActions.Selecting) return;
            MediaActions.EndSelection();
            e.Handled = true;
        };
        KeyboardAccelerators.Add(escape);
    }

    private void UpdateSelectionBar()
    {
        var n = MediaActions.Selected.Count;
        SelectionCount.Text = n == 0 ? L.T("Sélectionnez des éléments") : L.Count(n, "{0} sélectionné", "{0} sélectionnés");
        SelectionPlayed.IsEnabled = SelectionUnplayed.IsEnabled = MediaActions.Selected.Any(MediaActions.CanMarkPlayed);
        SelectionFavorite.IsEnabled = SelectionMore.IsEnabled = n > 0;
        if (MediaActions.Selecting) SelectionBar.Visibility = Visibility.Visible;
        SelectionBar.Opacity = MediaActions.Selecting ? 1 : 0;
        // Annonces au-dessus de la barre tant qu'elle est affichée.
        Notices.Margin = new Thickness(0, 0, 24, MediaActions.Selecting ? 96 : 24);
        if (!MediaActions.Selecting)
        {
            Ui.After(TimeSpan.FromMilliseconds(200), () =>
            {
                if (!MediaActions.Selecting) SelectionBar.Visibility = Visibility.Collapsed;
            });
        }
    }

    /// <summary>Petite annonce en bas à droite, effacée après 4 s.</summary>
    private void ShowNotice(string text) => ShowNotice(text, "");

    private void ShowActionNotice(string text) => ShowNotice(text, "");

    private static readonly SolidColorBrush NoticeBg = new(Windows.UI.Color.FromArgb(0xF2, 0x1C, 0x1C, 0x20));
    private static readonly SolidColorBrush NoticeStroke = new(Windows.UI.Color.FromArgb(0x33, 0xFF, 0xFF, 0xFF));

    private void ShowNotice(string text, string glyph) => ShowNotice(text, glyph, null);

    private void ShowNotice(string text, string glyph, Action? action)
    {
        var notice = new Border
        {
            Background = NoticeBg,
            BorderBrush = NoticeStroke,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(14, 10, 16, 10),
            MaxWidth = 440,
            Child = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 10,
                Children =
                {
                    new FontIcon { Glyph = glyph, FontSize = 15, Foreground = Ui.Res("OFAccentBrush") },
                    new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontSize = 14, MaxWidth = 320 },
                },
            },
        };
        if (action != null)
        {
            var see = new HyperlinkButton { Content = L.T("Voir"), Padding = new Thickness(8, 2, 8, 2), Foreground = Ui.Res("OFAccentBrush") };
            see.Click += (_, _) =>
            {
                Notices.Children.Remove(notice);
                action();
            };
            ((StackPanel)notice.Child).Children.Add(see);
        }
        Notices.Children.Add(notice);
        while (Notices.Children.Count > 3) Notices.Children.RemoveAt(0);
        Ui.After(TimeSpan.FromSeconds(action is null ? 4 : 9), () => Notices.Children.Remove(notice));
    }

    private void UpdateBackButton() =>
        BackButton.Visibility = ContentFrame.CanGoBack ? Visibility.Visible : Visibility.Collapsed;

    /// <summary>Barre opaque dès que le contenu défile sous elle.</summary>
    private void OnScrolled(double offset) => SolidBar.Opacity = offset > 24 ? 1 : 0;

    /// <summary>Réserve la place des boutons de la fenêtre (réduire, agrandir, fermer).</summary>
    private void UpdateCaptionInset()
    {
        if (XamlRoot is null) return;
        var inset = Nav.Window.AppWindow.TitleBar.RightInset / XamlRoot.RasterizationScale;
        CaptionColumn.Width = new GridLength(Math.Max(inset, 46) + 16);
    }
}

/// <summary>Rubrique de la barre du haut : pastille au survol, soulignée d'un trait d'accent une fois choisie.</summary>
public sealed partial class NavTab : Grid
{
    private static readonly SolidColorBrush PillIdle = new(Windows.UI.Color.FromArgb(0, 0xFF, 0xFF, 0xFF));
    private static readonly SolidColorBrush PillHover = new(Windows.UI.Color.FromArgb(0x1F, 0xFF, 0xFF, 0xFF));

    private readonly TextBlock _label;
    private readonly FontIcon _icon;
    private readonly Border _indicator;
    private readonly Border _pill;
    private bool _selected;
    private bool _hovered;

    public event Action? Activated;

    public string Label { get; }

    private readonly Border _badge;
    private readonly TextBlock _badgeText;

    /// <param name="large">Rubrique au sein d'une page : nom plus grand.</param>
    public NavTab(string label, string glyph, bool large = false)
    {
        Label = label;
        Height = large ? 48 : 40;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        CornerRadius = new CornerRadius(20);
        ProtectedCursor = Ui.HandCursor;
        _pill = new Border
        {
            CornerRadius = new CornerRadius(20),
            Background = PillIdle,
            BackgroundTransition = new BrushTransition { Duration = TimeSpan.FromMilliseconds(150) },
        };
        Children.Add(_pill);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 16, 0) };
        _icon = new FontIcon { Glyph = glyph, FontSize = 15, Visibility = Visibility.Collapsed };
        _label = new TextBlock { Text = label, FontSize = large ? 20 : 15, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(_icon);
        row.Children.Add(_label);
        _badgeText = new TextBlock { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = Ui.BlackBrush, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        _badge = new Border
        {
            MinWidth = 18, Height = 18, CornerRadius = new CornerRadius(9), Padding = new Thickness(5, 0, 5, 1), Background = Ui.Res("OFAccentBrush"),
            VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed, Child = _badgeText,
        };
        row.Children.Add(_badge);
        Children.Add(row);
        _indicator = new Border
        {
            Height = 3, Width = 18, CornerRadius = new CornerRadius(2), Background = Ui.Res("OFAccentBrush"),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 2),
            Opacity = 0, OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(200) },
            ScaleTransition = new Vector3Transition { Duration = TimeSpan.FromMilliseconds(250) },
            CenterPoint = new System.Numerics.Vector3(9, 1.5f, 0),
        };
        Children.Add(_indicator);
        ToolTipService.SetToolTip(this, label);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this, label);
        PointerEntered += (_, _) => { _hovered = true; Refresh(); };
        PointerExited += (_, _) => { _hovered = false; Refresh(); };
        Tapped += (_, _) => Activated?.Invoke();
        KeyDown += (_, e) =>
        {
            if (e.Key is VirtualKey.Enter or VirtualKey.Space)
            {
                Activated?.Invoke();
                e.Handled = true;
            }
        };
        Refresh();
    }

    public bool Selected
    {
        get => _selected;
        set
        {
            _selected = value;
            Refresh();
        }
    }

    /// <summary>Nombre de nouveautés, effacé à zéro.</summary>
    public int Badge
    {
        set
        {
            _badge.Visibility = value > 0 ? Visibility.Visible : Visibility.Collapsed;
            _badgeText.Text = value > 99 ? "99+" : value.ToString();
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this,
                value > 0 ? $"{Label}, {L.Count(value, "{0} nouveauté", "{0} nouveautés")}" : Label);
        }
    }

    private double _labelWidth;

    /// <summary>Largeur avec le nom (en gras, comme une fois choisie), même quand seule l'icône est affichée.</summary>
    public double FullWidth
    {
        get
        {
            if (_labelWidth == 0)
            {
                var probe = new TextBlock { Text = Label, FontSize = _label.FontSize, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
                probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
                _labelWidth = probe.DesiredSize.Width;
            }
            return _labelWidth + 32 + BadgeWidth;
        }
    }

    public double CompactWidth => 15 + 32 + BadgeWidth;

    private double BadgeWidth => _badge.Visibility == Visibility.Visible ? 30 : 0;

    public bool Compact
    {
        set
        {
            _label.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
            _icon.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        }
    }

    private void Refresh()
    {
        _pill.Background = _hovered ? PillHover : PillIdle;
        var brush = Ui.Res(_selected || _hovered ? "OFTextPrimaryBrush" : "OFTextSecondaryBrush");
        _label.Foreground = brush;
        _icon.Foreground = brush;
        _label.FontWeight = _selected ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal;
        _indicator.Opacity = _selected ? 1 : 0;
        _indicator.Scale = _selected ? System.Numerics.Vector3.One : new System.Numerics.Vector3(0.2f, 1, 1);
    }
}
