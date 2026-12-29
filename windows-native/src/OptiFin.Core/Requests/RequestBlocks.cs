using System.Text.Json;
using System.Text.Json.Nodes;

namespace OptiFin.Core.Requests;

// L'onglet « Demande » tel que le greffon AskFin le décrit : des blocs que l'appli dessine sans savoir
// ce qu'ils contiennent. Une nouveauté du greffon n'a donc pas besoin d'une nouvelle version d'OptiFin.
// Règle : ce qui est inconnu ou mal formé est ignoré, jamais fatal.

public enum RequestTone { Neutral, Info, Success, Warning, Danger }

public sealed record RequestsSection(string Title, string Page, bool News);

/// <summary>L'onglet lui-même (<c>GET AskFin/App</c>).</summary>
public sealed record RequestsTab(string Name, IReadOnlyList<RequestsSection> Pages, int NewsSeconds)
{
    /// <summary>Version du format que cette appli sait dessiner.</summary>
    public const int Schema = 1;

    /// <summary>Null : l'onglet ne doit pas s'afficher.</summary>
    public static RequestsTab? Parse(JsonNode? json)
    {
        if (json is not JsonObject o || !o.Yes("enabled") || o.Whole("schema") is < 1 or > Schema) return null;
        var pages = o.Objects("pages").Where(p => p.Str("page").Length > 0)
            .Select(p => new RequestsSection(p.Str("title"), p.Str("page"), p.Yes("news"))).ToList();
        if (pages.Count == 0) return null;
        var name = o.Str("name").Trim();
        return new RequestsTab(name.Length == 0 ? "Demande" : name, pages, Math.Clamp(o.Whole("newsSeconds"), 15, 3600));
    }

    public bool SameAs(RequestsTab? other) =>
        other != null && Name == other.Name && NewsSeconds == other.NewsSeconds && Pages.SequenceEqual(other.Pages);
}

/// <summary>Une page : ses blocs, et comment la tenir à jour.</summary>
public sealed record RequestsPageData(string Title, IReadOnlyList<RequestBlock> Blocks, int? RefreshSeconds, RequestAction? OnShow)
{
    public static RequestsPageData Parse(JsonNode? json)
    {
        var o = json as JsonObject ?? [];
        var refresh = o.Whole("refreshSeconds");
        return new RequestsPageData(o.Str("title"), RequestBlock.ParseAll(o["blocks"]),
            refresh > 0 ? Math.Clamp(refresh, 3, 3600) : null, RequestAction.Parse(o["onShow"]));
    }

    /// <summary>Page de recherche : <c>{q}</c> remplacé par le texte encodé.</summary>
    public static string SearchPage(string template, string query) => template.Replace("{q}", Uri.EscapeDataString(query));
}

public abstract record RequestAction
{
    public static RequestAction? Parse(JsonNode? json)
    {
        if (json is not JsonObject o) return null;
        return o.Str("type") switch
        {
            "open" when o.Str("page") is { Length: > 0 } page => new OpenPageAction(page),
            "item" when o.Str("id") is { Length: > 0 } id => new OpenItemAction(id),
            "do" when o.Str("name") is { Length: > 0 } name => new DoAction(name, o.Some("confirm")),
            "web" when o.Https("url") is { } url => new OpenWebAction(url),
            _ => null,
        };
    }
}

public sealed record OpenPageAction(string Page) : RequestAction;
public sealed record OpenItemAction(string ItemId) : RequestAction;
public sealed record DoAction(string Name, string? Confirm) : RequestAction;
public sealed record OpenWebAction(Uri Url) : RequestAction;

public sealed record RequestBadge(string Text, RequestTone Tone)
{
    public static RequestBadge? Parse(JsonNode? json) =>
        json is JsonObject o && o.Str("text") is { Length: > 0 } text ? new RequestBadge(text, o.Tone("tone")) : null;
}

public sealed record RequestButton(string Label, string? Icon, bool Primary, bool Disabled, RequestAction Action)
{
    public static RequestButton? Parse(JsonNode? json) =>
        json is JsonObject o && o.Str("label") is { Length: > 0 } label && RequestAction.Parse(o["action"]) is { } action
            ? new RequestButton(label, o.Some("icon"), o.Yes("primary"), o.Yes("disabled"), action)
            : null;

    public static IReadOnlyList<RequestButton> ParseAll(JsonNode? json) => [.. (json as JsonArray ?? []).Select(Parse).OfType<RequestButton>()];
}

/// <summary>Une affiche dans une rangée ou une grille.</summary>
public sealed record RequestCard(string Title, string Subtitle, Uri? Image, RequestBadge? Badge, RequestAction? Action)
{
    public static RequestCard Parse(JsonObject o) =>
        new(o.Str("title"), o.Str("subtitle"), o.Https("image"), RequestBadge.Parse(o["badge"]), RequestAction.Parse(o["action"]));

    /// <summary>Ce qui distingue une affiche d'une autre : la page qu'elle ouvre, sinon son titre.</summary>
    public string Key => Action switch
    {
        OpenPageAction a => a.Page,
        OpenItemAction a => a.ItemId,
        _ => $"{Title}/{Subtitle}",
    };
}

/// <summary>Un bloc. <see cref="Raw"/> : sa description d'origine, pour ne redessiner que ce qui a changé.</summary>
public abstract record RequestBlock
{
    public string Raw { get; private init; } = "";

    public static IReadOnlyList<RequestBlock> ParseAll(JsonNode? json) => [.. JsonReading.ObjectsOf(json).SelectMany(ParseOne)];

    private static IEnumerable<RequestBlock> ParseOne(JsonObject o)
    {
        RequestBlock? block = o.Str("type") switch
        {
            "search" when o.Str("page").Contains("{q}") => new SearchBlock(o.Str("placeholder"), o.Str("page")),
            "hero" => new HeroBlock(o.Str("title"), o.Str("subtitle"), o.Str("text"), o.Https("image"), RequestButton.ParseAll(o["buttons"])),
            "row" or "grid" => new CardsBlock(o.Some("title"), [.. o.Objects("items").Select(RequestCard.Parse)], o.Some("more"), o.Str("type") == "grid"),
            "header" => new HeaderBlock(o.Str("title"), o.Str("subtitle"), o.Str("text"), o.Https("image"), o.Https("backdrop")),
            "notice" => new NoticeBlock(o.Tone("tone"), o.Some("icon"), o.Str("text")),
            "text" => new TextBlockData(o.Some("title"), o.Str("text")),
            "buttons" => new ButtonsBlock(RequestButton.ParseAll(o["buttons"])),
            "list" => new ListBlock(o.Some("title"), [.. o.Objects("items").Select(RequestEntry.Parse)]),
            "form" => FormBlock.Parse(o),
            "empty" => new MessageBlock(o.Some("title"), o.Str("text"), false, false),
            "error" => new MessageBlock(o.Some("title"), o.Str("text"), true, o.Yes("retry")),
            _ => null,
        };
        return block is null ? ParseAll(o["fallback"]) : [block with { Raw = o.ToJsonString() }];
    }
}

public sealed record SearchBlock(string Placeholder, string Page) : RequestBlock;
public sealed record HeroBlock(string Title, string Subtitle, string Text, Uri? Image, IReadOnlyList<RequestButton> Buttons) : RequestBlock;

/// <summary>Rangée ou grille d'affiches ; <paramref name="More"/> : page où trouver la suite.</summary>
public sealed record CardsBlock(string? Title, IReadOnlyList<RequestCard> Cards, string? More, bool Grid) : RequestBlock;
public sealed record HeaderBlock(string Title, string Subtitle, string Text, Uri? Image, Uri? Backdrop) : RequestBlock;
public sealed record NoticeBlock(RequestTone Tone, string? Icon, string Text) : RequestBlock;
public sealed record TextBlockData(string? Title, string Text) : RequestBlock;
public sealed record ButtonsBlock(IReadOnlyList<RequestButton> Buttons) : RequestBlock;
public sealed record MessageBlock(string? Title, string Text, bool Error, bool Retry) : RequestBlock;
public sealed record ListBlock(string? Title, IReadOnlyList<RequestEntry> Entries) : RequestBlock;

/// <summary>Une demande, ou un suivi.</summary>
public sealed record RequestEntry(string Id, string Title, string Subtitle, string Text, Uri? Image, RequestBadge? Badge, bool Dimmed,
    IReadOnlyList<string> Steps, int CurrentStep, int? Percent, string ProgressText, IReadOnlyList<RequestButton> Buttons)
{
    /// <summary>Tout sauf l'avancement : inchangé, la ligne garde ses éléments et seule la barre bouge.</summary>
    public string Shape { get; private init; } = "";

    public static RequestEntry Parse(JsonObject o)
    {
        var steps = o["steps"] as JsonObject;
        var progress = o["progress"] as JsonObject;
        var shape = (JsonObject)o.DeepClone();
        if (progress != null) shape["progress"] = true;
        return new RequestEntry(o.Str("id"), o.Str("title"), o.Str("subtitle"), o.Str("text"), o.Https("image"), RequestBadge.Parse(o["badge"]),
            o.Yes("dimmed"), steps?["labels"] is JsonArray labels ? [.. labels.Select(JsonReading.TextOf)] : [], steps?.Whole("current") ?? 0,
            progress is null ? null : Math.Clamp(progress.Whole("percent"), 0, 100), progress?.Str("text") ?? "", RequestButton.ParseAll(o["buttons"]))
        {
            Shape = shape.ToJsonString(),
        };
    }
}

/// <param name="Collapsed">Nom du bouton qui déplie le formulaire (null : déjà déplié).</param>
public sealed record FormBlock(string? Title, string? Text, string? Help, IReadOnlyList<RequestField> Fields, RequestButton Submit, string? Collapsed) : RequestBlock
{
    public static FormBlock? Parse(JsonObject o) => RequestButton.Parse(o["submit"]) is { } submit
        ? new FormBlock(o.Some("title"), o.Some("text"), o.Some("help"), [.. o.Objects("fields").Select(RequestField.Parse).OfType<RequestField>()], submit, o.Some("collapsed"))
        : null;
}

public enum RequestFieldKind { Choice, Multi, Text }

public sealed record RequestOption(string Value, string Label, string? Hint, string? Help, bool Disabled)
{
    public static IReadOnlyList<RequestOption> ParseAll(JsonNode? json) =>
        [.. JsonReading.ObjectsOf(json).Select(o => new RequestOption(o.Str("value"), o.Str("label"), o.Some("hint"), o.Some("help"), o.Yes("disabled")))];
}

/// <param name="Source">Où demander ses options ; <paramref name="DependsOn"/> : les champs dont elles dépendent.</param>
public sealed record RequestField(RequestFieldKind Kind, string Id, string Label, string Value, IReadOnlyList<string> Values,
    IReadOnlyList<RequestOption> Options, bool Menu, string? WhenField, string WhenValue, string? Source, IReadOnlyList<string> DependsOn,
    string? Loading, int Max, int Lines)
{
    public static RequestField? Parse(JsonObject o)
    {
        RequestFieldKind? kind = o.Str("type") switch
        {
            "choice" => RequestFieldKind.Choice,
            "multi" => RequestFieldKind.Multi,
            "text" => RequestFieldKind.Text,
            _ => null,
        };
        if (kind is null || o.Str("id").Length == 0) return null;
        var when = o["when"] as JsonObject;
        return new RequestField(kind.Value, o.Str("id"), o.Str("label"), o.Str("value"), JsonReading.Texts(o["value"]), RequestOption.ParseAll(o["options"]),
            o.Str("display") == "menu", when?.Str("field"), when?.Str("is") ?? "", o.Some("source"), JsonReading.Texts(o["dependsOn"]),
            o.Some("loading"), Math.Max(0, o.Whole("max")), Math.Clamp(o.Whole("lines"), 1, 8));
    }
}

/// <summary>Réponses d'un formulaire en cours de saisie.</summary>
public sealed class RequestAnswers
{
    private readonly Dictionary<string, string> _one = [];
    private readonly Dictionary<string, List<string>> _many = [];
    private readonly IReadOnlyList<RequestField> _fields;

    public RequestAnswers(IReadOnlyList<RequestField> fields)
    {
        _fields = fields;
        foreach (var f in fields)
        {
            if (f.Kind == RequestFieldKind.Multi) _many[f.Id] = [.. f.Values];
            else _one[f.Id] = f.Value;
        }
    }

    public string this[string id]
    {
        get => _one.GetValueOrDefault(id, "");
        set => _one[id] = value;
    }

    public bool Has(string id, string value) => _many.TryGetValue(id, out var chosen) && chosen.Contains(value);

    public void Toggle(string id, string value)
    {
        if (_many.TryGetValue(id, out var chosen) && !chosen.Remove(value)) chosen.Add(value);
    }

    public bool Visible(RequestField field) =>
        field.WhenField is not { } other || (_many.TryGetValue(other, out var chosen) ? chosen.Contains(field.WhenValue) : this[other] == field.WhenValue);

    /// <summary>Les champs visibles, par <c>id</c>.</summary>
    public JsonObject ToJson()
    {
        var json = new JsonObject();
        foreach (var f in _fields.Where(Visible))
            json[f.Id] = f.Kind == RequestFieldKind.Multi ? new JsonArray([.. _many[f.Id].Select(v => (JsonNode)JsonValue.Create(v))]) : JsonValue.Create(this[f.Id]);
        return json;
    }
}

/// <summary>Réponse à une action (<c>POST AskFin/App/Do/…</c>). <paramref name="Close"/> : la page a fini son travail.</summary>
public sealed record RequestOutcome(bool Ok, string Message, bool Close)
{
    public static RequestOutcome Parse(JsonNode? json) =>
        json is JsonObject o ? new RequestOutcome(o.Yes("ok"), o.Str("message"), o.Str("then") == "close") : new RequestOutcome(false, "", false);
}

public sealed record RequestNewsItem(string When, string Title, string Subtitle, string? Icon, RequestAction? Action);

public sealed record RequestNews(int Count, IReadOnlyList<RequestNewsItem> Items)
{
    public static RequestNews Parse(JsonNode? json)
    {
        var o = json as JsonObject ?? [];
        return new RequestNews(Math.Clamp(o.Whole("count"), 0, 999), [.. o.Objects("items").Select(n =>
            new RequestNewsItem(n.Str("when"), n.Str("title"), n.Str("subtitle"), n.Some("icon"), RequestAction.Parse(n["action"])))]);
    }

    /// <summary>Celles arrivées depuis la dernière annoncée, de la plus ancienne à la plus récente (trois au plus).</summary>
    public IReadOnlyList<RequestNewsItem> Since(string last) =>
        [.. Items.Where(n => string.CompareOrdinal(n.When, last) > 0).OrderBy(n => n.When, StringComparer.Ordinal).TakeLast(3)];
}

/// <summary>Lecture tolérante du JSON : un champ absent ou du mauvais type vaut « rien ».</summary>
internal static class JsonReading
{
    public static string TextOf(JsonNode? node) => node is not JsonValue v ? "" : v.GetValueKind() switch
    {
        JsonValueKind.String => v.GetValue<string>(),
        JsonValueKind.Number => v.ToJsonString(),
        _ => "",
    };

    public static string Str(this JsonObject o, string key) => TextOf(o[key]);
    public static string? Some(this JsonObject o, string key) => TextOf(o[key]) is { Length: > 0 } s ? s : null;
    public static bool Yes(this JsonObject o, string key) => o[key] is JsonValue v && v.GetValueKind() == JsonValueKind.True;

    public static int Whole(this JsonObject o, string key) =>
        double.TryParse(o[key] is JsonValue v && v.GetValueKind() == JsonValueKind.Number ? v.ToJsonString() : "",
            System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var n)
            ? (int)Math.Clamp(n, int.MinValue, int.MaxValue) : 0;

    public static RequestTone Tone(this JsonObject o, string key) => o.Str(key) switch
    {
        "info" => RequestTone.Info,
        "success" => RequestTone.Success,
        "warning" => RequestTone.Warning,
        "danger" => RequestTone.Danger,
        _ => RequestTone.Neutral,
    };

    /// <summary>Adresse affichable : jamais d'image ni de lien en clair.</summary>
    public static Uri? Https(this JsonObject o, string key) =>
        Uri.TryCreate(o.Str(key), UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps ? uri : null;

    public static IEnumerable<JsonObject> ObjectsOf(JsonNode? node) => (node as JsonArray ?? []).OfType<JsonObject>();
    public static IEnumerable<JsonObject> Objects(this JsonObject o, string key) => ObjectsOf(o[key]);
    public static IReadOnlyList<string> Texts(JsonNode? node) => [.. (node as JsonArray ?? []).Select(TextOf)];
}
