using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OptiFin.App.Controls;
using OptiFin.App.Services;
using OptiFin.Core.Logging;
using OptiFin.Core.Settings;
using OptiFin.Core.Localization;

namespace OptiFin.App.Pages;

/// <summary>Réglages : compte, lecture et sous-titres, avancé (debug, journaux), à propos et mises à jour.</summary>
public sealed partial class SettingsPage : Page
{
    private AppSettings S => AppServices.Settings;

    public SettingsPage()
    {
        InitializeComponent();
        OptiFin.App.Controls.Ui.Translate(this);
        Nav.TrackScroll(Scroll);
        BuildAccount();
        BuildPlayback();
        BuildAdvanced();
        BuildAbout();
    }

    private void Save() => AppServices.SaveSettings();

    private static Grid Row(string label, string? detail, FrameworkElement control)
    {
        var grid = new Grid { Padding = new Thickness(16, 12, 16, 12), CornerRadius = new CornerRadius(12), Background = Ui.Res("OFSurfaceBrush"), ColumnSpacing = 24 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        texts.Children.Add(new TextBlock { Text = label, FontSize = 15 });
        if (detail != null) texts.Children.Add(new TextBlock { Text = detail, Style = Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.None });
        grid.Children.Add(texts);
        control.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return grid;
    }

    private static ComboBox Choice(IEnumerable<string> labels, int selected, Action<int> changed)
    {
        var box = new ComboBox { MinWidth = 220 };
        foreach (var l in labels) box.Items.Add(l);
        box.SelectedIndex = Math.Max(0, selected);
        box.SelectionChanged += (_, _) => changed(box.SelectedIndex);
        return box;
    }

    private static ToggleSwitch Toggle(bool value, Action<bool> changed)
    {
        var t = new ToggleSwitch { IsOn = value, OnContent = "", OffContent = "", MinWidth = 0 };
        t.Toggled += (_, _) => changed(t.IsOn);
        return t;
    }

    // ------------------------------------------------------------ Compte

    private void BuildAccount()
    {
        Panel.Children.Add(Ui.Section(L.T("Compte")));
        if (AppServices.Session is { } s)
        {
            var avatar = Ui.Avatar(s.Account.UserName,
                s.Account.AvatarTag is null ? null : AppServices.Images?.UserAvatar(s.Account.UserId, 48, 2, s.Account.AvatarTag), 48);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var change = Ui.Secondary(L.T("Changer de compte"));
            change.Click += (_, _) => Nav.PushRoot(typeof(ConnectPage));
            var signOut = Ui.Secondary(L.T("Se déconnecter"));
            signOut.Click += async (_, _) => await AppServices.SignOutAsync();
            buttons.Children.Add(change);
            buttons.Children.Add(signOut);
            var row = Row(s.Account.UserName, $"{s.Server.Name} · {s.Server.BaseUrl}", buttons);
            var left = (StackPanel)row.Children[0];
            row.Children.Remove(left);
            var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
            head.Children.Add(avatar);
            head.Children.Add(left);
            row.Children.Insert(0, head);
            Panel.Children.Add(row);
        }
    }

    // ------------------------------------------------------------ Lecture

    private void BuildPlayback()
    {
        Panel.Children.Add(Ui.Section(L.T("Lecture ").Trim()));
        var languages = AppSettings.Languages;
        var languageLabels = new[] { L.T("Automatique") }.Concat(languages.Select(l => l.Name)).ToList();
        int IndexOf(string? code) => code is null ? 0 : languages.ToList().FindIndex(l => l.Code == code) + 1;

        Panel.Children.Add(Row(L.T("Langue audio"), L.T("Piste choisie si elle existe (sinon celle du serveur)."),
            Choice(languageLabels, IndexOf(S.AudioLanguage), i => { S.AudioLanguage = i == 0 ? null : languages[i - 1].Code; Save(); })));
        Panel.Children.Add(Row(L.T("Sous-titres"), null,
            Choice(Enum.GetValues<SubtitleMode>().Select(AppSettings.Label), (int)S.SubtitleMode, i => { S.SubtitleMode = (SubtitleMode)i; Save(); })));
        Panel.Children.Add(Row(L.T("Langue des sous-titres"), null,
            Choice(languageLabels, IndexOf(S.SubtitleLanguage), i => { S.SubtitleLanguage = i == 0 ? null : languages[i - 1].Code; Save(); })));

        var size = new Slider { Minimum = 60, Maximum = 200, StepFrequency = 10, Value = S.SubtitleScale * 100, Width = 220 };
        size.ValueChanged += (_, e) => { S.SubtitleScale = e.NewValue / 100; Save(); };
        Panel.Children.Add(Row(L.T("Taille des sous-titres"), null, size));
        Panel.Children.Add(Row(L.T("Fond des sous-titres"), null,
            Choice([L.T("Contour"), L.T("Ombre"), L.T("Bandeau")], (int)S.SubtitleBackground, i => { S.SubtitleBackground = (SubtitleBackground)i; Save(); })));

        var bitrates = AppSettings.Bitrates;
        Panel.Children.Add(Row(L.T("Débit maximal"), L.T("Au-delà, le serveur adapte la vidéo (utile hors de chez soi)."),
            Choice(bitrates.Select(b => b.Label), bitrates.ToList().FindIndex(b => b.Bitrate == S.MaxBitrate), i => { S.MaxBitrate = bitrates[i].Bitrate; Save(); })));
        Panel.Children.Add(Row(L.T("Passer l’intro automatiquement"), L.T("Intro, récapitulatif et publicité, quand le serveur les connaît."),
            Toggle(S.AutoSkipSegments, v => { S.AutoSkipSegments = v; Save(); })));
        Panel.Children.Add(Row(L.T("Épisode suivant automatique"), L.T("Enchaîne l’épisode suivant à la fin du générique."),
            Toggle(S.AutoPlayNext, v => { S.AutoPlayNext = v; Save(); })));
        Panel.Children.Add(Row(L.T("Passthrough audio"), L.T("Envoie le son Dolby et DTS tel quel à l’ampli ou à la barre de son (Atmos, DTS:X). Le volume se règle alors sur l’ampli. S’applique à la prochaine lecture."),
            Toggle(S.AudioPassthrough, v => { S.AudioPassthrough = v; Save(); })));
    }

    // ------------------------------------------------------------ Avancé

    private void BuildAdvanced()
    {
        Panel.Children.Add(Ui.Section(L.T("Avancé")));
        Panel.Children.Add(Row(L.T("Mode debug"), L.T("Infos de lecture affichées dès le lancement d’une vidéo (aussi via le bouton ⓘ ou la touche I du lecteur), journaux détaillés."),
            Toggle(S.DebugMode, v => { S.DebugMode = v; AppLog.Verbose = v; Save(); })));
        var logs = Ui.Secondary(L.T("Ouvrir"));
        logs.Click += (_, _) => Nav.Go(typeof(LogsPage));
        Panel.Children.Add(Row(L.T("Journaux"), L.T("Pour diagnostiquer un problème (les secrets sont masqués)."), logs));

        var clear = Ui.Secondary(L.T("Vider"));
        var cacheStatus = new TextBlock { Style = Ui.StyleOf("OFCaption"), VerticalAlignment = VerticalAlignment.Center };
        var cacheRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        cacheRow.Children.Add(cacheStatus);
        cacheRow.Children.Add(clear);
        clear.Click += (_, _) =>
        {
            var freed = ClearCache();
            cacheStatus.Text = freed > 0 ? L.F("{0:0.#} Mo libérés", freed / 1024.0 / 1024.0) : L.T("Cache vidé");
        };
        Panel.Children.Add(Row(L.T("Vider le cache"), L.T("Accueil enregistré pour l’affichage instantané et couleurs des films (recalculés au besoin)."), cacheRow));

        Panel.Children.Add(Row(L.T("Capacités de l’appareil"), DeviceSummary(), new Border()));
    }

    /// <summary>Supprime le cache disque (accueil) et vide les couleurs mémorisées ; renvoie les octets libérés.</summary>
    private static long ClearCache()
    {
        long freed = 0;
        var dir = Path.Combine(AppLog.Directory, "cache");
        try
        {
            if (Directory.Exists(dir))
            {
                foreach (var file in Directory.EnumerateFiles(dir))
                {
                    freed += new FileInfo(file).Length;
                    File.Delete(file);
                }
            }
        }
        catch (IOException)
        {
        }
        catch (UnauthorizedAccessException)
        {
        }
        FilmAccent.Clear();
        AppServices.Home?.ClearCache();
        AppLog.Info("app", $"Cache vidé ({freed} octets)");
        return freed;
    }

    private static string DeviceSummary()
    {
        var os = Environment.OSVersion.Version;
        var windows = os.Build >= 22000 ? "Windows 11" : "Windows 10";
        var memory = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / 1024.0 / 1024 / 1024;
        return L.F("{0} (build {1}) · {2} cœurs · {3} Go de mémoire · lecture mpv (gpu-next, Direct3D 11, décodage matériel, HDR transmis à l’écran quand Windows l’active)",
            windows, os.Build, Environment.ProcessorCount, memory.ToString("0", L.Culture));
    }

    // ------------------------------------------------------------ À propos

    private void BuildAbout()
    {
        Panel.Children.Add(Ui.Section(L.T("À propos")));
        var check = Ui.Secondary(L.T("Rechercher"));
        var status = new TextBlock { Style = Ui.StyleOf("OFCaption"), VerticalAlignment = VerticalAlignment.Center };
        if (AppUpdater.Available is { } known) status.Text = L.F("Version {0} disponible.", known.Version);
        var stack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        stack.Children.Add(status);
        stack.Children.Add(check);
        check.Click += async (_, _) =>
        {
            check.IsEnabled = false;
            try
            {
                status.Text = L.T("Recherche…");
                var update = await AppUpdater.CheckAsync(required: true);
                if (update is null)
                {
                    status.Text = L.T("OptiFin est à jour.");
                    return;
                }
                status.Text = L.F("Version {0} disponible.", update.Version);
                if (XamlRoot != null) await UpdateDialog.ShowAsync(XamlRoot, update);
            }
            catch (Exception)
            {
                status.Text = L.T("Impossible de vérifier : connexion à GitHub indisponible.");
            }
            finally
            {
                check.IsEnabled = true;
            }
        };
        Panel.Children.Add(AppUpdater.ByStore
            ? Row($"OptiFin {AppServices.Version}", L.T("Lecteur Jellyfin pour Windows · mises à jour par le Microsoft Store."), new TextBlock())
            : Row($"OptiFin {AppServices.Version}", L.T("Lecteur Jellyfin pour Windows · mises à jour automatiques."), stack));
        var licences = Ui.Secondary(L.T("Afficher"));
        licences.Click += async (_, _) => await ShowLicencesAsync();
        Panel.Children.Add(Row(L.T("Licences"), L.T("Composants libres utilisés par OptiFin."), licences));
    }

    private async Task ShowLicencesAsync()
    {
        var list = new StackPanel { Spacing = 10 };
        foreach (var (name, licence) in new[]
        {
            ("mpv / libmpv (mpv.io, build shinchiro)", L.T("GPL v2 ou ultérieure / LGPL v2.1 ou ultérieure selon la compilation ; inclut FFmpeg (LGPL / GPL)")),
            ("Windows App SDK et WinUI 3 (Microsoft)", L.T("Licence MIT")),
            (".NET (Microsoft)", L.T("Licence MIT")),
            ("Inno Setup (installateur)", L.T("Licence Inno Setup")),
            ("Jellyfin (serveur, API)", L.T("GPL v2 ; OptiFin est un client indépendant")),
        })
        {
            var item = new StackPanel { Spacing = 2 };
            item.Children.Add(new TextBlock { Text = name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            item.Children.Add(Ui.Text(licence, "OFCaption"));
            list.Children.Add(item);
        }
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = L.T("Licences"),
            CloseButtonText = L.T("Fermer"),
            RequestedTheme = ElementTheme.Dark,
            Content = new ScrollViewer { Content = list, MaxHeight = 420, Width = 480 },
        };
        await dialog.ShowAsync();
    }
}
