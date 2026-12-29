using System.Text.Json.Nodes;

/// <summary>Greffon AskFin simulé (format décrit par docs/APPS.md du greffon) : onglet « Demande » des captures.</summary>
internal static class AskFin
{
    private const string Poster = "https://raw.githubusercontent.com/AL1X0/OptiFin/main/";
    private static bool _read;
    private static readonly DateTime Started = DateTime.UtcNow;

    public static JsonNode? Answer(string path, string? query, string method)
    {
        var rest = path["AskFin/App".Length..].Trim('/');
        if (rest == "") return JsonNode.Parse("""{"schema":1,"enabled":true,"name":"Demande","icon":"playlist_add","pages":[{"title":"Découvrir","page":"discover"},{"title":"Mes demandes","page":"requests","news":true}],"search":"search?q={q}","newsSeconds":30}""");
        if (rest == "News") return JsonNode.Parse(_read ? """{"count":0,"items":[]}""" : """{"count":2,"items":[{"when":"2026-01-02T00:00:00Z","title":"Avis de tempête","subtitle":"est disponible","icon":"check_circle","tone":"success","action":{"type":"item","id":"marees"}}]}""");
        if (rest.StartsWith("Options/")) return JsonNode.Parse("""{"value":"","options":[{"value":"","label":"Automatique (conseillé)","hint":"environ 12 Go","help":"Taille totale : environ 12 Go."},{"value":"1080p","label":"1080p","hint":"12 Go"},{"value":"2160p","label":"2160p","hint":"45 Go"}]}""");
        if (rest == "Do/seen") { _read = true; return JsonNode.Parse("""{"ok":true,"message":"","then":"none"}"""); }
        if (rest.StartsWith("Do/")) return JsonNode.Parse("""{"ok":true,"message":"Demande envoyée.","then":"close"}""");
        if (!rest.StartsWith("Page/")) return null;
        var page = rest["Page/".Length..];
        if (page == "discover") return Discover();
        if (page == "requests") return Requests();
        if (page == "search") return query?.Contains("zzz") == true
            ? new JsonObject { ["title"] = "Recherche", ["blocks"] = new JsonArray(new JsonObject { ["type"] = "empty", ["title"] = "Rien trouvé", ["text"] = "Essaie avec un autre titre." }) }
            : new JsonObject { ["title"] = "Recherche", ["blocks"] = new JsonArray(Cards("grid", null, 7, "")) };
        if (page.StartsWith("trending/"))
        {
            var number = int.TryParse(System.Web.HttpUtility.ParseQueryString(query ?? "")["page"], out var n) ? n : 1;
            return new JsonObject { ["title"] = "Films du moment", ["blocks"] = new JsonArray(Cards("grid", null, 20, $"p{number} ", number < 4 ? $"trending/movies?page={number + 1}" : null)) };
        }
        return page.StartsWith("title/") ? Title() : null;
    }

    private static JsonObject Cards(string type, string? title, int count, string prefix, string? more = null)
    {
        string[] names = ["Horizon perdu", "Avis de tempête", "Station Kepler", "Nébuleuse", "Brume", "Le Dernier Sommet", "Ville néon", "Marées", "Un titre vraiment très long qui ne tient pas sur une ligne"];
        var items = new JsonArray();
        for (var i = 0; i < count; i++)
        {
            var card = new JsonObject
            {
                ["title"] = prefix + names[i % names.Length], ["subtitle"] = $"{2018 + i % 8} · Film",
                ["image"] = Poster + (i % 2 == 0 ? "docs/appstore/01_accueil.png" : "docs/appstore/03_series.png"),
                ["action"] = new JsonObject { ["type"] = "open", ["page"] = $"title/{(i % 3 == 0 ? "tv" : "movie")}/{prefix}{i}" },
            };
            if (i % 4 == 1) card["badge"] = JsonNode.Parse("""{"text":"Disponible","tone":"success"}""");
            if (i % 4 == 2) card["badge"] = JsonNode.Parse("""{"text":"En attente","tone":"warning"}""");
            items.Add((JsonNode)card);
        }
        var block = new JsonObject { ["type"] = type, ["items"] = items };
        if (title != null) block["title"] = title;
        if (more != null) block["more"] = more;
        return block;
    }

    private static JsonObject Discover() => new()
    {
        ["title"] = "",
        ["blocks"] = new JsonArray(
            JsonNode.Parse("""{"type":"search","placeholder":"Un film, une série, un anime…","page":"search?q={q}"}"""),
            JsonNode.Parse("""{"type":"hero","title":"Horizon perdu","subtitle":"Film du moment · 2025 · ★ 7,9","text":"Échouée sur une planète désertique après un saut raté, une pilote cartographe cherche son vaisseau et découvre qu’elle n’est pas seule.","image":"IMG","buttons":[{"label":"Demander","icon":"add","primary":true,"action":{"type":"open","page":"title/movie/1"}},{"label":"Bande-annonce","icon":"play_circle","action":{"type":"web","url":"https://example.org/"}}]}""".Replace("IMG", Poster + "docs/media/windows.jpg")),
            JsonNode.Parse("""{"type":"bloc-du-futur","fallback":[{"type":"notice","tone":"info","icon":"schedule","text":"Bloc inconnu remplacé."}]}"""),
            Cards("row", "Films du moment", 12, "", "trending/movies?page=1"),
            Cards("row", "Séries du moment", 5, "Série ")),
    };

    private static JsonNode? Title() => JsonNode.Parse("""
        {"title":"Les Veilleurs","blocks":[
        {"type":"header","title":"Les Veilleurs","subtitle":"2023 · Série · ★ 8,2 · Drame, Science-fiction","text":"Dans une base polaire, une équipe surveille un signal venu des étoiles. Chaque nuit, il change, et ceux qui l’écoutent aussi.","image":"IMGdocs/appstore/01_accueil.png","backdrop":"IMGdocs/media/windows.jpg"},
        {"type":"notice","tone":"success","icon":"check_circle","text":"La saison 1 est déjà dans Jellyfin."},
        {"type":"buttons","buttons":[{"label":"Regarder","icon":"play_arrow","action":{"type":"item","id":"veilleurs"}},{"label":"Suivre la série","icon":"notifications","action":{"type":"do","name":"follow/tv/9"}}]},
        {"type":"form","title":"Demander","text":"Prochain épisode : S2E5 le 4 janvier","help":"Il te reste 40 Go sur 100 ce mois-ci.","fields":[
        {"type":"choice","id":"scope","label":"Que demander ?","value":"pick","options":[{"value":"all","label":"Tout ce qui manque","hint":"6 épisodes"},{"value":"pick","label":"Choisir les saisons"}]},
        {"type":"multi","id":"seasons","label":"Saisons","value":["2"],"when":{"field":"scope","is":"pick"},"options":[{"value":"1","label":"Saison 1","hint":"déjà là","disabled":true},{"value":"2","label":"Saison 2","hint":"6 épisodes"},{"value":"3","label":"Saison 3","hint":"8 épisodes"}]},
        {"type":"choice","id":"quality","label":"Qualité","value":"","display":"menu","options":[{"value":"","label":"Automatique"}],"source":"quality/tv/9","loading":"Recherche des sources…","dependsOn":["scope","seasons"]},
        {"type":"text","id":"note","label":"Un mot pour l’administrateur (facultatif)","value":"","max":500,"lines":2}],
        "submit":{"label":"Envoyer la demande","icon":"check","primary":true,"action":{"type":"do","name":"request/tv/9"}}}]}
        """.Replace("IMG", Poster));

    private static JsonNode? Requests()
    {
        var percent = Math.Min(99, 42 + (int)(DateTime.UtcNow - Started).TotalSeconds / 5);
        return JsonNode.Parse("""
            {"title":"Mes demandes","refreshSeconds":5,"onShow":{"type":"do","name":"seen"},"blocks":[{"type":"list","items":[
            {"id":"r1","title":"Station Kepler","subtitle":"2023 · Saisons 1, 2 · 1080p · 24 Go","text":"Copie vers le serveur","image":"IMGdocs/appstore/01_accueil.png","badge":{"text":"En cours","tone":"info"},"steps":{"labels":["Demandée","Recherche","Téléchargement","Disponible"],"current":2},"progress":{"percent":PCT,"text":"10 Go sur 24 Go · 80 Mb/s · 12 min"},"buttons":[{"label":"Relancer","icon":"refresh","action":{"type":"do","name":"requests/1/retry"}}]},
            {"id":"r2","title":"Nébuleuse","subtitle":"2025 · Film","text":"En attente : un administrateur doit l’accepter.","image":"IMGdocs/appstore/03_series.png","badge":{"text":"En attente","tone":"warning"},"buttons":[{"label":"Annuler","icon":"block","action":{"type":"do","name":"requests/2/cancel","confirm":"Annuler la demande de « Nébuleuse » ?"}}]},
            {"id":"r3","title":"Brume","subtitle":"2024 · Film","dimmed":true,"badge":{"text":"Annulée","tone":"neutral"}}]}]}
            """.Replace("IMG", Poster).Replace("PCT", percent.ToString()));
    }
}
