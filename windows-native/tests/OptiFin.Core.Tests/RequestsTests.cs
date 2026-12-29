using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using OptiFin.Core.Api;
using OptiFin.Core.Requests;

namespace OptiFin.Core.Tests;

/// <summary>Onglet « Demande » : ce que le greffon AskFin décrit, et ce qu'on lui renvoie.</summary>
public class RequestsTests
{
    private const string Tab = """{"schema":1,"enabled":true,"name":"Demande","pages":[{"title":"Découvrir","page":"discover"},{"title":"Mes demandes","page":"requests","news":true}],"search":"search?q={q}","newsSeconds":30}""";

    private static JsonNode? Json(string s) => JsonNode.Parse(s);

    [Fact]
    public void Onglet_absent_coupe_ou_trop_recent()
    {
        Assert.Equal(["Découvrir", "Mes demandes"], RequestsTab.Parse(Json(Tab))!.Pages.Select(p => p.Title));
        Assert.Null(RequestsTab.Parse(Json(Tab.Replace("true,\"name", "false,\"name"))));
        Assert.Null(RequestsTab.Parse(Json(Tab.Replace("\"schema\":1", "\"schema\":2"))));
        Assert.Null(RequestsTab.Parse(Json("[]")));
        Assert.Null(RequestsTab.Parse(null));
    }

    [Fact]
    public void Bloc_inconnu_remplace_ou_ignore_et_donnees_de_travers()
    {
        var page = RequestsPageData.Parse(Json("""
            {"title":4,"refreshSeconds":1,"blocks":[7,{"type":"futur"},{"type":"futur","fallback":[{"type":"notice","text":"a"}]},
            {"type":"row","items":"x"},{"type":"list","items":[{"steps":3,"progress":{"percent":"abc"}}]},{"type":"form","fields":[]}]}
            """));
        Assert.Equal([typeof(NoticeBlock), typeof(CardsBlock), typeof(ListBlock)], page.Blocks.Select(b => b.GetType()));
        Assert.Equal(3, page.RefreshSeconds);
        Assert.Equal("4", page.Title);
    }

    [Fact]
    public void Images_et_liens_en_https_seulement()
    {
        Assert.Null(RequestAction.Parse(Json("""{"type":"web","url":"http://x.fr"}""")));
        Assert.IsType<OpenWebAction>(RequestAction.Parse(Json("""{"type":"web","url":"https://x.fr"}""")));
        Assert.Null(RequestCard.Parse((JsonObject)Json("""{"title":"t","image":"file:///c:/x.jpg"}""")!).Image);
    }

    [Fact]
    public void Recherche_encodee() =>
        Assert.Equal("search?q=l%E2%80%99%C3%A9t%C3%A9%20%26%20moi", RequestsPageData.SearchPage("search?q={q}", "l’été & moi"));

    [Fact]
    public void Formulaire_seuls_les_champs_visibles_partent()
    {
        var form = Assert.IsType<FormBlock>(Assert.Single(RequestBlock.ParseAll(Json("""
            [{"type":"form","submit":{"label":"Envoyer","action":{"type":"do","name":"request/tv/9"}},"fields":[
            {"type":"choice","id":"scope","label":"Quoi","value":"all","options":[{"value":"all","label":"Tout"},{"value":"pick","label":"Choisir"}]},
            {"type":"multi","id":"seasons","label":"Saisons","value":[],"when":{"field":"scope","is":"pick"},"options":[{"value":"2","label":"Saison 2"}]},
            {"type":"champ-du-futur","id":"x"},
            {"type":"text","id":"note","label":"Mot","value":"","max":500,"lines":2}]}]
            """))));
        var answers = new RequestAnswers(form.Fields);
        Assert.Equal("""{"scope":"all","note":""}""", answers.ToJson().ToJsonString());
        answers["scope"] = "pick";
        answers.Toggle("seasons", "2");
        Assert.Equal("""{"scope":"pick","seasons":["2"],"note":""}""", answers.ToJson().ToJsonString());
        answers.Toggle("seasons", "2");
        Assert.False(answers.Has("seasons", "2"));
    }

    [Fact]
    public void Avancement_seul_change_la_ligne_reste()
    {
        static RequestEntry Entry(string progress) => RequestEntry.Parse((JsonObject)Json("{\"id\":\"r1\",\"title\":\"a\",\"progress\":" + progress + "}")!);
        var a = Entry("""{"percent":4,"text":"x"}""");
        Assert.Equal(a.Shape, Entry("""{"percent":80,"text":"y"}""").Shape);
        Assert.NotEqual(a.Shape, RequestEntry.Parse((JsonObject)Json("""{"id":"r1","title":"a"}""")!).Shape);
    }

    [Fact]
    public void Nouvelles_annoncees_une_seule_fois()
    {
        var news = RequestNews.Parse(Json("""{"count":2,"items":[{"when":"2026-02","title":"b"},{"when":"2026-01","title":"a"}]}"""));
        Assert.Equal(["a", "b"], news.Since("").Select(n => n.Title));
        Assert.Equal(["b"], news.Since("2026-01").Select(n => n.Title));
        Assert.Empty(news.Since("2026-02"));
    }

    [Fact]
    public async Task Sans_greffon_null_serveur_muet_erreur()
    {
        using var listener = new HttpListener();
        var port = Random.Shared.Next(20000, 60000);
        listener.Prefixes.Add($"http://localhost:{port}/");
        listener.Start();
        var status = 404;
        var asked = new List<string>();
        _ = Task.Run(async () =>
        {
            while (listener.IsListening)
            {
                var c = await listener.GetContextAsync();
                asked.Add(c.Request.HttpMethod + " " + c.Request.RawUrl);
                c.Response.StatusCode = status;
                c.Response.ContentType = "application/json";
                if (status == 200) c.Response.OutputStream.Write(Encoding.UTF8.GetBytes(Tab));
                c.Response.Close();
            }
        }, TestContext.Current.CancellationToken);
        var api = new RequestsApi(new JellyfinClient(new Uri($"http://localhost:{port}/jellyfin"), new ClientIdentity("OptiFin", "t", "d", "1"), () => "jeton"));
        var ct = TestContext.Current.CancellationToken;
        Assert.Null(await api.DescribeAsync(ct));
        status = 503;
        await Assert.ThrowsAsync<ApiException>(() => api.DescribeAsync(ct));
        status = 200;
        Assert.Equal("Demande", (await api.DescribeAsync(ct))!.Name);
        await api.PageAsync("search?q=a%20b", ct);
        Assert.Equal("GET /jellyfin/AskFin/App/Page/search?q=a%20b", asked[^1]);
    }
}
