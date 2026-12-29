using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using OptiFin.Core.Api;

namespace OptiFin.Core.Requests;

[JsonSerializable(typeof(JsonNode))]
internal sealed partial class RequestsJson : JsonSerializerContext;

/// <summary>Greffon AskFin du serveur Jellyfin connecté : le jeton de la session suffit.</summary>
public sealed class RequestsApi(JellyfinClient session)
{
    private readonly JellyfinClient _client = session.WithPatience();
    private const string Root = "AskFin/App";

    /// <summary>
    /// L'onglet, ou null si le serveur n'a pas le greffon (ou l'a coupé). Lève une <see cref="ApiException"/> si le
    /// serveur ne répond pas : « pas de greffon » ne doit pas vouloir dire « pas de réseau ».
    /// </summary>
    public async Task<RequestsTab?> DescribeAsync(CancellationToken ct = default)
    {
        try
        {
            return RequestsTab.Parse(await GetAsync(Root, ct).ConfigureAwait(false));
        }
        catch (ApiException e) when (e.Status is >= 400 and < 500 and not 401 and not 408 and not 429)
        {
            return null;
        }
    }

    public async Task<RequestsPageData> PageAsync(string page, CancellationToken ct = default) =>
        RequestsPageData.Parse(await GetAsync($"{Root}/Page/{page}", ct).ConfigureAwait(false));

    public async Task<IReadOnlyList<RequestOption>> OptionsAsync(string source, JsonObject values, CancellationToken ct = default) =>
        RequestOption.ParseAll((await PostAsync($"{Root}/Options/{source}", values, ct).ConfigureAwait(false) as JsonObject)?["options"]);

    public async Task<RequestOutcome> DoAsync(string name, JsonObject? values = null, CancellationToken ct = default) =>
        RequestOutcome.Parse(await PostAsync($"{Root}/Do/{name}", values ?? [], ct).ConfigureAwait(false));

    public async Task<RequestNews> NewsAsync(CancellationToken ct = default) =>
        RequestNews.Parse(await GetAsync($"{Root}/News", ct).ConfigureAwait(false));

    private Task<JsonNode> GetAsync(string path, CancellationToken ct) => _client.GetAsync(path, RequestsJson.Default.JsonNode, ct: ct);

    private Task<JsonNode> PostAsync(string path, JsonObject values, CancellationToken ct) =>
        _client.PostAsync(path, JellyfinClient.Json(values), RequestsJson.Default.JsonNode, ct: ct);
}
