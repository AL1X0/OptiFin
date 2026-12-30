using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OptiFin.App.Controls;
using OptiFin.App.Pages;
using OptiFin.Core.Api;
using OptiFin.Core.Localization;
using OptiFin.Core.Logging;
using OptiFin.Core.Requests;

namespace OptiFin.App.Services;

/// <summary>Ce qui reste d'une page de l'onglet quand on la quitte : le retour l'affiche aussitôt, au même endroit.</summary>
public sealed class RequestsPageState
{
    public RequestsPageData? Data { get; set; }
    public string Query { get; set; } = "";
    public RequestsPageData? Results { get; set; }
    public double Offset { get; set; }

    /// <summary>Suites déjà chargées des grilles sans fin, par première page « suite ».</summary>
    public Dictionary<string, (List<RequestCard> Cards, string? More)> Grids { get; } = [];
}

/// <summary>
/// Onglet « Demande » (greffon AskFin) du serveur connecté : existe-t-il, quoi de neuf, et ses actions.
/// Vit le temps d'une session ; tout se passe sur le fil d'interface.
/// </summary>
public sealed class RequestsService : IDisposable
{
    private static readonly TimeSpan[] Retries = [TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(20), TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(5)];

    public static RequestsService? Current { get; private set; }

    private readonly CancellationTokenSource _cts = new();
    private readonly string _account;
    private readonly Dictionary<string, RequestsPageState> _states = [];

    public RequestsApi Api { get; }
    public RequestsTab? Tab { get; private set; }
    public int News { get; private set; }

    /// <summary>Rubrique affichée en tête de l'onglet.</summary>
    public string? Section { get; set; }

    public event Action? TabChanged;
    public event Action? NewsChanged;
    /// <summary>Une action ou une nouvelle a pu changer les pages affichées.</summary>
    public event Action? Stale;
    public event Action<string, string, Action?>? Notice;

    private RequestsService(JellyfinClient client, string account)
    {
        Api = new RequestsApi(client);
        _account = account;
    }

    public static RequestsService? Start()
    {
        if (AppServices.Client is not { } client || AppServices.Session is not { } session) return null;
        var service = new RequestsService(client, session.Account.Id);
        Current = service;
        _ = service.WatchTabAsync();
        _ = service.WatchNewsAsync();
        return service;
    }

    public void Dispose()
    {
        if (ReferenceEquals(Current, this)) Current = null;
        _cts.Cancel();
    }

    public string TabName => Tab is null || Tab.Name == "Demande" ? L.T("Demande") : Tab.Name;

    public RequestsPageState State(string page)
    {
        if (_states.TryGetValue(page, out var state)) return state;
        // Quelques dizaines de fiches ouvertes d'affilée : les plus vieilles partent.
        if (_states.Count >= 40) _states.Remove(_states.Keys.First());
        return _states[page] = new RequestsPageState();
    }

    // ------------------------------------------------------------ Existence et nouvelles

    private async Task WatchTabAsync()
    {
        var failures = 0;
        var asked = false;
        while (!_cts.IsCancellationRequested)
        {
            try
            {
                var tab = await Api.DescribeAsync(_cts.Token);
                failures = 0;
                var changed = tab is null ? Tab is not null : !tab.SameAs(Tab);
                if (changed || !asked)
                    AppLog.Info("requests", tab is null ? "Pas d'onglet « Demande » : greffon AskFin absent, trop ancien (0.3 au moins) ou onglet coupé dans ses réglages" : $"Onglet « {tab.Name} » : {tab.Pages.Count} rubrique(s)");
                asked = true;
                if (changed)
                {
                    Tab = tab;
                    TabChanged?.Invoke();
                }
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception e)
            {
                // Serveur muet : l'onglet déjà affiché reste, on redemande bientôt.
                AppLog.Debug("requests", $"Greffon AskFin : {e.Message}");
                failures++;
            }
            if (!await PauseAsync(failures == 0 ? TimeSpan.FromMinutes(Tab is null ? 1 : 10) : Retries[Math.Min(failures, Retries.Length) - 1])) return;
        }
    }

    private async Task WatchNewsAsync()
    {
        while (!_cts.IsCancellationRequested)
        {
            if (Tab is { } tab && tab.Pages.Any(p => p.News))
            {
                await RefreshNewsAsync();
                if (!await PauseAsync(TimeSpan.FromSeconds(tab.NewsSeconds))) return;
            }
            else if (!await PauseAsync(TimeSpan.FromSeconds(2)))
            {
                return;
            }
        }
    }

    private async Task<bool> PauseAsync(TimeSpan delay)
    {
        try
        {
            await Task.Delay(delay, _cts.Token);
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
    }

    private async Task RefreshNewsAsync()
    {
        try
        {
            var news = await Api.NewsAsync(_cts.Token);
            SetNews(news.Count);
            var seen = AppServices.Settings.RequestsNews.GetValueOrDefault(_account, "");
            var fresh = news.Since(seen);
            if (fresh.Count == 0) return;
            AppServices.Settings.RequestsNews[_account] = fresh[^1].When;
            AppServices.SaveSettings();
            foreach (var n in fresh)
            {
                var action = n.Action;
                Notice?.Invoke(string.Join(" · ", new[] { n.Title, n.Subtitle }.Where(t => t.Length > 0)), RequestIcons.Glyph(n.Icon) ?? "\uEA8F",
                    action is null ? null : () => _ = RunAsync(action));
            }
            Stale?.Invoke();
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception e)
        {
            AppLog.Debug("requests", $"Nouvelles des demandes : {e.Message}");
        }
    }

    private void SetNews(int count)
    {
        if (News == count) return;
        News = count;
        NewsChanged?.Invoke();
    }

    /// <summary>Page des demandes vue : la pastille s'efface, ici et sur les autres appareils.</summary>
    public async Task SeenAsync(DoAction action)
    {
        if (News == 0) return;
        try
        {
            if ((await Api.DoAsync(action.Name, ct: _cts.Token)).Ok) SetNews(0);
        }
        catch (Exception e)
        {
            AppLog.Debug("requests", $"Nouvelles non marquées comme vues : {e.Message}");
        }
    }

    // ------------------------------------------------------------ Actions

    public async Task RunAsync(RequestAction action, System.Text.Json.Nodes.JsonObject? values = null)
    {
        try
        {
            switch (action)
            {
                case OpenPageAction open when Tab?.Pages.FirstOrDefault(p => p.Page == open.Page) is { } section:
                    Section = section.Page;
                    Nav.Section(typeof(RequestsPage));
                    break;
                case OpenPageAction open:
                    Nav.Go(typeof(RequestsPage), open.Page);
                    break;
                case OpenItemAction item when AppServices.Media is { } media:
                    Nav.Go(typeof(DetailsPage), await media.ItemAsync(item.ItemId));
                    break;
                case OpenWebAction web:
                    if (!await Windows.System.Launcher.LaunchUriAsync(web.Url)) Say(L.T("Impossible d’ouvrir cette adresse."), false);
                    break;
                case DoAction act:
                    if (act.Confirm is { } question && !await ConfirmAsync(question)) return;
                    var page = Nav.ContentFrame?.Content;
                    var outcome = await Api.DoAsync(act.Name, values, _cts.Token);
                    var text = outcome.Message.Length > 0 ? outcome.Message : outcome.Ok ? "" : L.T("L’action a échoué.");
                    if (text.Length > 0) Say(text, outcome.Ok);
                    // La page a fini son travail, si on y est encore.
                    if (outcome.Close && page is RequestsPage && ReferenceEquals(page, Nav.ContentFrame?.Content)) Nav.Back();
                    Stale?.Invoke();
                    break;
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception e)
        {
            AppLog.Warn("requests", $"Action « {action} » : {e.Message}");
            Say(ApiException.From(e).UserMessage, false);
        }
    }

    private void Say(string text, bool ok) => Notice?.Invoke(text, ok ? "\uE73E" : "\uE783", null);

    private static async Task<bool> ConfirmAsync(string question)
    {
        if (Nav.ContentFrame?.XamlRoot is not { } root) return false;
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Content = new TextBlock { Text = question, TextWrapping = TextWrapping.Wrap, FontSize = 15 },
            PrimaryButtonText = L.T("Oui"),
            CloseButtonText = L.T("Non"),
            DefaultButton = ContentDialogButton.Close,
            RequestedTheme = ElementTheme.Dark,
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }
}
