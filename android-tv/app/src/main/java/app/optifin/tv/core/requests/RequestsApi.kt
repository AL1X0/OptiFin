package app.optifin.tv.core.requests

import app.optifin.tv.core.api.ApiException
import app.optifin.tv.core.api.JellyfinClient
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** Greffon AskFin du serveur Jellyfin connecté : le jeton de la session suffit. */
class RequestsApi(private val client: JellyfinClient) {
    /**
     * L'onglet, ou null si le serveur n'a pas le greffon (ou l'a coupé). Lève une [ApiException] si le serveur
     * ne répond pas : « pas de greffon » ne doit pas vouloir dire « pas de réseau ».
     */
    suspend fun describe(): RequestsTab? = try {
        RequestsTab.parse(get(ROOT))
    } catch (e: ApiException) {
        val status = e.status ?: throw e
        if (status in 400..499 && status != 401 && status != 408 && status != 429) null else throw e
    }

    suspend fun page(page: String): RequestsPageData = RequestsPageData.parse(get("$ROOT/Page/$page"))

    suspend fun options(source: String, values: JsonObject): List<RequestOption> =
        RequestOption.parseAll((post("$ROOT/Options/$source", values) as? JsonObject)?.get("options"))

    suspend fun act(name: String, values: JsonObject = JsonObject(emptyMap())): RequestOutcome = RequestOutcome.parse(post("$ROOT/Do/$name", values))

    suspend fun news(): RequestNews = RequestNews.parse(get("$ROOT/News"))

    private suspend fun get(path: String): JsonElement? = client.decode(JSON, client.send("GET", path, emptyList(), null, patient = true))

    private suspend fun post(path: String, values: JsonObject): JsonElement? =
        client.decode(JSON, client.send("POST", path, emptyList(), JellyfinClient.json(values as JsonElement), patient = true))

    private companion object {
        const val ROOT = "AskFin/App"
        val JSON = JsonElement.serializer()
    }
}
