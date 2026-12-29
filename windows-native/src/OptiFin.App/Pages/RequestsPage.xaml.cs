using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using OptiFin.App.Controls;
using OptiFin.App.Services;
using OptiFin.Core.Api;
using OptiFin.Core.Localization;
using OptiFin.Core.Logging;
using OptiFin.Core.Requests;

namespace OptiFin.App.Pages;

/// <summary>
/// Page de l'onglet « Demande » : ses rubriques, ou une page ouverte depuis l'une d'elles (paramètre :
/// son nom). Le greffon décrit les blocs, l'appli les dessine ; relue, seuls les blocs changés bougent.
/// </summary>
public sealed partial class RequestsPage : Page
{
    private readonly RequestsService? _service = RequestsService.Current;
    private readonly DispatcherQueueTimer _refresh;
    private readonly DispatcherQueueTimer _typing;
    private readonly List<(NavTab Tab, RequestsSection Section)> _sections = [];
    private readonly RequestBlocksView _pinned;
    private readonly RequestBlocksView _blocks;
    private readonly RequestBlocksView _results;
    private string? _page;
    private bool _root;
    private RequestsPageState _state = new();
    private CancellationTokenSource? _cts;
    private CancellationTokenSource? _searchCts;
    private bool _left;
    private string? _searchTemplate;

    public RequestsPage()
    {
        InitializeComponent();
        Nav.TrackScroll(Scroll);
        _pinned = new RequestBlocksView(Pinned, Scroll) { OnSearch = OnSearch, OnRetry = Reload };
        _blocks = new RequestBlocksView(Blocks, Scroll) { OnSearch = OnSearch, OnRetry = Reload };
        _results = new RequestBlocksView(Results, Scroll) { OnSearch = OnSearch, OnRetry = () => _ = SearchAsync() };
        _refresh = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _refresh.IsRepeating = false;
        _refresh.Tick += (_, _) => Reload();
        _typing = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _typing.Interval = TimeSpan.FromMilliseconds(450);
        _typing.IsRepeating = false;
        _typing.Tick += (_, _) => _ = SearchAsync();
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        if (_service is null) return;
        _root = e.Parameter is not string;
        _service.Stale += Reload;
        _service.TabChanged += OnTabChanged;
        _service.NewsChanged += UpdateBadges;
        if (e.Parameter is string page) Show(page);
        else BuildSections();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        Leave();
        _left = true;
        if (_service is null) return;
        _service.Stale -= Reload;
        _service.TabChanged -= OnTabChanged;
        _service.NewsChanged -= UpdateBadges;
    }

    /// <summary>Quitte la page affichée : plus rien ne tourne pour elle, sa position est gardée.</summary>
    private void Leave()
    {
        _state.Offset = Scroll.VerticalOffset;
        _refresh.Stop();
        _typing.Stop();
        _cts?.Cancel();
        _searchCts?.Cancel();
    }

    // ------------------------------------------------------------ Rubriques

    private void OnTabChanged()
    {
        if (_root && _service?.Tab is not null) BuildSections();
    }

    private void BuildSections()
    {
        if (_service?.Tab is not { } tab) return;
        Head.Children.Clear();
        _sections.Clear();
        foreach (var section in tab.Pages)
        {
            var button = new NavTab(section.Title, "\uE8FD", large: true);
            button.Activated += () =>
            {
                if (_page != section.Page) Show(section.Page);
                else Scroll.ChangeView(null, 0, null);
            };
            _sections.Add((button, section));
            Head.Children.Add(button);
        }
        UpdateBadges();
        Show(tab.Pages.FirstOrDefault(p => p.Page == (_service.Section ?? _page))?.Page ?? tab.Pages[0].Page);
    }

    private void UpdateBadges()
    {
        foreach (var (tab, section) in _sections) tab.Badge = section.News ? _service?.News ?? 0 : 0;
    }

    private void Show(string page)
    {
        if (_service is null) return;
        if (_page != null) Leave();
        _page = page;
        if (_root) _service.Section = page;
        foreach (var (tab, section) in _sections) tab.Selected = section.Page == page;
        _state = _service.State(page);
        _pinned.Clear();
        _blocks.Clear();
        _results.Clear();
        _pinned.State = _blocks.State = _results.State = _state;
        _searchTemplate = null;
        Results.Visibility = Visibility.Collapsed;
        Blocks.Visibility = Visibility.Visible;
        if (_state.Data is { } known)
        {
            Draw(known);
            if (_state.Results is { } results && _state.Query.Length > 0) DrawResults(results);
            var offset = _state.Offset;
            if (offset > 0) DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
            {
                if (_page != page) return;
                Scroll.UpdateLayout();
                Scroll.ChangeView(null, offset, null, true);
            });
        }
        else
        {
            Scroll.ChangeView(null, 0, null, true);
        }
        Reload();
    }

    // ------------------------------------------------------------ Contenu

    private void Reload()
    {
        if (!_left && _page is { } page) _ = LoadAsync(page);
    }

    private async Task LoadAsync(string page)
    {
        if (_service is null) return;
        _refresh.Stop();
        _cts?.Cancel();
        var mine = _cts = new CancellationTokenSource();
        Spinner.IsActive = _state.Data is null;
        try
        {
            var data = await _service.Api.PageAsync(page, mine.Token);
            if (mine.IsCancellationRequested) return;
            _state.Data = data;
            Draw(data);
            if (data.OnShow is DoAction seen) _ = _service.SeenAsync(seen);
            if (data.RefreshSeconds is { } seconds) Again(seconds);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception e)
        {
            if (mine.IsCancellationRequested) return;
            AppLog.Warn("requests", $"Page « {page} » : {e.Message}");
            // Une page déjà affichée reste : on réessaie sans déranger.
            if (_state.Data is { RefreshSeconds: var every }) Again(Math.Max(every ?? 0, 30));
            else _blocks.Update([new MessageBlock(null, ApiException.From(e).UserMessage, true, true)]);
        }
        finally
        {
            if (ReferenceEquals(_cts, mine)) Spinner.IsActive = false;
        }
    }

    private void Again(int seconds)
    {
        _refresh.Interval = TimeSpan.FromSeconds(seconds);
        _refresh.Start();
    }

    private void Draw(RequestsPageData data)
    {
        // La recherche reste en place pendant que ses résultats remplacent le reste.
        var pinned = data.Blocks.TakeWhile(b => b is SearchBlock).ToList();
        _searchTemplate = (pinned.FirstOrDefault() as SearchBlock)?.Page;
        // Image en tête : elle passe sous la barre du haut.
        var fullBleed = !_root && data.Blocks.FirstOrDefault() is HeaderBlock;
        Body.Padding = new Thickness(0, fullBleed ? 0 : 96, 0, 56);
        if (!_root)
        {
            Head.Children.Clear();
            if (!fullBleed && data.Title.Length > 0) Head.Children.Add(new TextBlock { Text = data.Title, Style = Ui.StyleOf("OFTitle1"), Margin = new Thickness(16, 0, 0, 0) });
        }
        Head.Visibility = Head.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Pinned.Visibility = pinned.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _pinned.Update(pinned);
        _blocks.Update([.. data.Blocks.Skip(pinned.Count)]);
    }

    // ------------------------------------------------------------ Recherche

    /// <summary>Outil de capture : tape dans la recherche de la page.</summary>
    internal void DevSearch(string text) => OnSearch(text);

    private void OnSearch(string text)
    {
        _state.Query = text.Trim();
        _typing.Stop();
        if (_state.Query.Length > 0)
        {
            _typing.Start();
            return;
        }
        _searchCts?.Cancel();
        _state.Results = null;
        Results.Visibility = Visibility.Collapsed;
        Blocks.Visibility = Visibility.Visible;
        Spinner.IsActive = false;
    }

    private async Task SearchAsync()
    {
        if (_service is null || _searchTemplate is not { } template || _state.Query.Length == 0) return;
        _searchCts?.Cancel();
        var mine = _searchCts = new CancellationTokenSource();
        Spinner.IsActive = true;
        try
        {
            var data = await _service.Api.PageAsync(RequestsPageData.SearchPage(template, _state.Query), mine.Token);
            if (mine.IsCancellationRequested) return;
            _state.Results = data;
            DrawResults(data);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception e)
        {
            if (!mine.IsCancellationRequested) DrawResults(new RequestsPageData("", [new MessageBlock(null, ApiException.From(e).UserMessage, true, true)], null, null));
        }
        finally
        {
            if (ReferenceEquals(_searchCts, mine)) Spinner.IsActive = false;
        }
    }

    private void DrawResults(RequestsPageData data)
    {
        Blocks.Visibility = Visibility.Collapsed;
        Results.Visibility = Visibility.Visible;
        _results.Update(data.Blocks);
    }
}
