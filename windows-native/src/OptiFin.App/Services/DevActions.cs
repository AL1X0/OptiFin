using OptiFin.App.Pages;
using OptiFin.Core.Media;

namespace OptiFin.App.Services;

/// <summary>Actions de l'outil de capture (<c>page:Accueil</c>, <c>fiche:id</c>…), pour la documentation et les tests visuels.</summary>
public static class DevActions
{
    public static async Task RunAsync(string action)
    {
        var (verb, arg) = action.Split(':', 2) is [var v, var a] ? (v, a) : (action, "");
        switch (verb)
        {
            case "page":
                Nav.Section(arg switch
                {
                    "Bibliotheques" => typeof(LibrariesPage),
                    "Recherche" => typeof(SearchPage),
                    "Reglages" => typeof(SettingsPage),
                    _ => typeof(HomePage),
                });
                break;
            case "recherche":
                Nav.Section(typeof(SearchPage));
                if (Nav.ContentFrame?.Content is SearchPage search) search.SetQuery(arg);
                break;
            case "serveur":
                // Écran de connexion d'un serveur (serveur de démonstration local uniquement).
                Nav.PushRoot(typeof(LoginPage), new LoginRequest(await AppServices.Auth.ProbeAsync(arg), null));
                break;
            case "demo":
                // Connexion au serveur de démonstration : tools/OptiFin.DemoServer (accepte tout compte) ou,
                // avec « adresse|utilisateur », un serveur public sans mot de passe (demo.jellyfin.org/stable|demo).
                var (address, account) = arg.Split('|', 2) is [var addr, var name] ? (addr, name) : (arg, "Léa");
                var server = await AppServices.Auth.ProbeAsync(address);
                AppServices.SignIn(await AppServices.Auth.LoginAsync(server, account, ""));
                break;
            case "jellyfin":
                // Serveur Jellyfin de test local : fichier JSON {url, users:[{name,password}]} (hors dépôt).
                using (var doc = System.Text.Json.JsonDocument.Parse(await File.ReadAllTextAsync(arg)))
                {
                    var root = doc.RootElement;
                    var user = root.GetProperty("users")[0];
                    var jf = await AppServices.Auth.ProbeAsync(root.GetProperty("url").GetString()!);
                    AppServices.SignIn(await AppServices.Auth.LoginAsync(jf, user.GetProperty("name").GetString()!, user.GetProperty("password").GetString()!));
                }
                break;
            case "saut":
                Player.PlayerLauncher.Current?.DevSeek(TimeSpan.FromSeconds(double.Parse(arg, System.Globalization.CultureInfo.InvariantCulture)));
                break;
            case "rangee":
                if (Nav.ContentFrame?.Content is HomePage home)
                {
                    var rows = FindRows(home).ToList();
                    foreach (var row in rows) row.Page(1);
                    await Task.Delay(800);
                    OptiFin.Core.Logging.AppLog.Info("dev", "Défilement des rangées : " + string.Join(", ", rows.Select(r => r.Offset.ToString("0"))));
                }
                break;
            case "carte":
                // Clic simulé sur la première carte de l'accueil : « play » au centre (lecture), sinon en haut (fiche).
                if (Nav.ContentFrame?.Content is HomePage h && Find<Controls.MediaCard>(h).FirstOrDefault(c => c.Item.Kind.IsPlayableVideo()) is { } card)
                    card.DevClick(arg == "play");
                break;
            case "menu" when Nav.ContentFrame?.Content is HomePage hm:
                // Menu du clic droit des premières cartes, puis sélection / vu / non vu (arg) sur les deux premières.
                var cards = Find<Controls.MediaCard>(hm).Where(c => c.Item.Kind.IsPlayableVideo()).Take(2).ToList();
                foreach (var c in cards) OptiFin.Core.Logging.AppLog.Info("dev", $"Menu « {c.Item.Name} » : {c.DevMenu()}");
                if (arg is "selection" or "vu" or "nonvu")
                {
                    MediaActions.StartSelection(cards[0].Item);
                    foreach (var c in cards.Skip(1)) MediaActions.Toggle(c.Item);
                    OptiFin.Core.Logging.AppLog.Info("dev", $"Menu groupé : {cards[0].DevMenu()}");
                }
                cards[0].StartBringIntoView();
                if (arg is "vu" or "nonvu") await MediaActions.SetPlayedAsync([.. MediaActions.Selected], arg == "vu");
                break;
            case "survol":
                Player.PlayerLauncher.Current?.DevHover(double.Parse(arg, System.Globalization.CultureInfo.InvariantCulture));
                break;
            case "fermer":
                Player.PlayerLauncher.Current?.DevClose();
                break;
            case "soiree":
                for (var i = 0; i < 50 && WatchParty.Client?.Connected != true; i++) await Task.Delay(100);
                if (arg == "creer") await WatchParty.CreateAsync("Soirée test");
                else if ((await WatchParty.ListAsync()).FirstOrDefault() is { } g) await WatchParty.JoinAsync(g.Id);
                break;
            case "fiche" when AppServices.Media is { } media:
                Nav.Go(typeof(DetailsPage), await media.ItemAsync(arg));
                break;
            case "bibliotheque" when AppServices.Media is { } media:
                var views = await media.UserViewsAsync();
                if (views.FirstOrDefault(v => v.Name == arg) is { } view) Nav.Go(typeof(LibraryPage), view);
                break;
            case "defiler" when Nav.ContentFrame?.Content is Microsoft.UI.Xaml.DependencyObject page:
                // Défile la page affichée (fiche, accueil…) jusqu'à la position donnée, en pixels.
                Find<Microsoft.UI.Xaml.Controls.ScrollViewer>(page).FirstOrDefault()?.ChangeView(null, double.Parse(arg), null, true);
                break;
            case "pleinecran":
                Player.PlayerLauncher.Current?.DevToggleFullscreen();
                break;
            case "surprise" when Nav.ContentFrame?.XamlRoot is { } surpriseRoot:
                _ = Controls.SurpriseDialog.ShowAsync(surpriseRoot);
                break;
            case "flottant":
                Player.PlayerLauncher.Current?.DevToggleFloating();
                break;
            case "telecharger" when AppServices.Media is { } media:
                AppServices.Downloads.Enqueue(await media.ItemRawAsync(arg));
                break;
            case "demande":
                // Onglet « Demande » (greffon simulé par le serveur de démonstration) : page ouverte, ou rubrique sans argument.
                for (var i = 0; i < 50 && RequestsService.Current?.Tab is null; i++) await Task.Delay(100);
                if (RequestsService.Current is { } requests)
                    await requests.RunAsync(new OptiFin.Core.Requests.OpenPageAction(arg.Length > 0 ? arg : requests.Tab?.Pages[0].Page ?? "discover"));
                break;
            case "demanderecherche" when Nav.ContentFrame?.Content is RequestsPage requestsPage:
                requestsPage.DevSearch(arg);
                break;
            case "maj" when Nav.ContentFrame?.XamlRoot is { } updateRoot:
                AppUpdater.DevFound(new AppUpdate("9.9.9", new Uri("https://localhost/x.exe"), 80L << 20, null, AppUpdater.CleanNotes("## 9.9.9\n\n- **Onglet Demande**\n- Bouton de [mise à jour](https://x.fr)")));
                if (arg == "fenetre" && AppUpdater.Available is { } fake) _ = UpdateDialog.ShowAsync(updateRoot, fake);
                break;
            case "telechargements":
                Nav.Section(typeof(DownloadsPage));
                break;
            case "lecturelocale" when AppServices.Downloads.Find(arg) is { } record:
                Player.PlayerLauncher.Play(OptiFin.Core.Downloads.DownloadManager.ItemOf(record));
                break;
            case "lecture" when AppServices.Media is { } media:
                Player.PlayerLauncher.Play(await media.ItemAsync(arg));
                break;
        }
    }

    private static IEnumerable<Controls.MediaRow> FindRows(Microsoft.UI.Xaml.DependencyObject root) => Find<Controls.MediaRow>(root);

    private static IEnumerable<T> Find<T>(Microsoft.UI.Xaml.DependencyObject root) where T : class
    {
        for (var i = 0; i < Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChild(root, i);
            if (child is T match) yield return match;
            else foreach (var r in Find<T>(child)) yield return r;
        }
    }
}
