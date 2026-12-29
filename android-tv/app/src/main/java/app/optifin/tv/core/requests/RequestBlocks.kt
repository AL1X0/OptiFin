package app.optifin.tv.core.requests

import app.optifin.tv.core.L
import java.net.URLEncoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull

// L'onglet « Demande » tel que le greffon AskFin le décrit : des blocs que l'appli dessine sans savoir
// ce qu'ils contiennent. Une nouveauté du greffon n'a donc pas besoin d'une nouvelle version d'OptiFin.
// Règle : ce qui est inconnu ou mal formé est ignoré, jamais fatal.

private fun JsonObject.str(key: String): String = (this[key] as? JsonPrimitive)?.let { if (it.isString || it.doubleOrNull != null) it.contentOrNull else null } ?: ""
private fun JsonObject.some(key: String): String? = str(key).takeIf { it.isNotEmpty() }
private fun JsonObject.yes(key: String): Boolean = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull == true
private fun JsonObject.whole(key: String): Int = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.toInt() ?: 0
private fun JsonElement?.objects(): List<JsonObject> = (this as? JsonArray)?.filterIsInstance<JsonObject>().orEmpty()
private fun JsonElement?.texts(): List<String> = (this as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()

/** Adresse affichable : jamais d'image ni de lien en clair. */
private fun JsonObject.https(key: String): String? = some(key)?.takeIf { it.startsWith("https://") && it.length > 8 }

enum class RequestTone {
    Neutral, Info, Success, Warning, Danger;

    companion object {
        fun of(name: String) = entries.firstOrNull { it.name.equals(name, ignoreCase = true) } ?: Neutral
    }
}

data class RequestsSection(val title: String, val page: String, val news: Boolean)

/** L'onglet lui-même (`GET AskFin/App`). */
data class RequestsTab(val name: String, val pages: List<RequestsSection>, val newsSeconds: Int) {
    val label: String get() = if (name == "Demande") L.t("Demande") else name

    companion object {
        /** Version du format que cette appli sait dessiner. */
        const val SCHEMA = 1

        /** Null : l'onglet ne doit pas s'afficher. */
        fun parse(json: JsonElement?): RequestsTab? {
            val o = json as? JsonObject ?: return null
            if (!o.yes("enabled") || o.whole("schema") !in 1..SCHEMA) return null
            val pages = o["pages"].objects().filter { it.str("page").isNotEmpty() }.map { RequestsSection(it.str("title"), it.str("page"), it.yes("news")) }
            if (pages.isEmpty()) return null
            return RequestsTab(o.str("name").trim().ifEmpty { "Demande" }, pages, o.whole("newsSeconds").coerceIn(15, 3600))
        }
    }
}

/** Une page : ses blocs, et comment la tenir à jour. */
data class RequestsPageData(val title: String, val blocks: List<RequestBlock>, val refreshSeconds: Int? = null, val onShow: RequestAction? = null) {
    companion object {
        fun parse(json: JsonElement?): RequestsPageData {
            val o = json as? JsonObject ?: JsonObject(emptyMap())
            return RequestsPageData(o.str("title"), RequestBlock.parseAll(o["blocks"]), o.whole("refreshSeconds").takeIf { it > 0 }?.coerceIn(3, 3600), RequestAction.parse(o["onShow"]))
        }

        /** Page de recherche : `{q}` remplacé par le texte encodé. */
        fun searchPage(template: String, query: String) = template.replace("{q}", URLEncoder.encode(query, "UTF-8").replace("+", "%20"))
    }
}

sealed interface RequestAction {
    data class Open(val page: String) : RequestAction
    data class Item(val id: String) : RequestAction
    data class Do(val name: String, val confirm: String?) : RequestAction
    data class Web(val url: String) : RequestAction

    companion object {
        fun parse(json: JsonElement?): RequestAction? {
            val o = json as? JsonObject ?: return null
            return when (o.str("type")) {
                "open" -> o.some("page")?.let(::Open)
                "item" -> o.some("id")?.let(::Item)
                "do" -> o.some("name")?.let { Do(it, o.some("confirm")) }
                "web" -> o.https("url")?.let(::Web)
                else -> null
            }
        }
    }
}

data class RequestBadge(val text: String, val tone: RequestTone) {
    companion object {
        fun parse(json: JsonElement?): RequestBadge? = (json as? JsonObject)?.let { o -> o.some("text")?.let { RequestBadge(it, RequestTone.of(o.str("tone"))) } }
    }
}

data class RequestButton(val label: String, val icon: String?, val primary: Boolean, val disabled: Boolean, val action: RequestAction) {
    companion object {
        fun parse(json: JsonElement?): RequestButton? {
            val o = json as? JsonObject ?: return null
            return RequestButton(o.some("label") ?: return null, o.some("icon"), o.yes("primary"), o.yes("disabled"), RequestAction.parse(o["action"]) ?: return null)
        }

        fun parseAll(json: JsonElement?): List<RequestButton> = json.objects().mapNotNull(::parse)
    }
}

/** Une affiche dans une rangée ou une grille. */
data class RequestCard(val title: String, val subtitle: String, val image: String?, val badge: RequestBadge?, val action: RequestAction?) {
    /** Ce qui distingue une affiche d'une autre : la page qu'elle ouvre, sinon son titre. */
    val key: String
        get() = when (action) {
            is RequestAction.Open -> action.page
            is RequestAction.Item -> action.id
            else -> "$title/$subtitle"
        }

    companion object {
        fun parse(o: JsonObject) = RequestCard(o.str("title"), o.str("subtitle"), o.https("image"), RequestBadge.parse(o["badge"]), RequestAction.parse(o["action"]))
    }
}

sealed interface RequestBlock {
    data class Search(val placeholder: String, val page: String) : RequestBlock
    data class Hero(val title: String, val subtitle: String, val text: String, val image: String?, val buttons: List<RequestButton>) : RequestBlock

    /** Rangée ou grille d'affiches ; [more] : page où trouver la suite. */
    data class Cards(val title: String?, val cards: List<RequestCard>, val more: String?, val grid: Boolean) : RequestBlock
    data class Header(val title: String, val subtitle: String, val text: String, val image: String?, val backdrop: String?) : RequestBlock
    data class Notice(val tone: RequestTone, val icon: String?, val text: String) : RequestBlock
    data class Texts(val title: String?, val text: String) : RequestBlock
    data class Buttons(val buttons: List<RequestButton>) : RequestBlock
    data class Listing(val title: String?, val entries: List<RequestEntry>) : RequestBlock

    /** [collapsed] : nom du bouton qui déplie le formulaire (null : déjà déplié). */
    data class Form(val title: String?, val text: String?, val help: String?, val fields: List<RequestField>, val submit: RequestButton, val collapsed: String?) : RequestBlock
    data class Message(val title: String?, val text: String, val error: Boolean, val retry: Boolean) : RequestBlock

    companion object {
        fun parseAll(json: JsonElement?): List<RequestBlock> = json.objects().flatMap { o -> parse(o)?.let(::listOf) ?: parseAll(o["fallback"]) }

        private fun parse(o: JsonObject): RequestBlock? = when (o.str("type")) {
            "search" -> o.str("page").takeIf { "{q}" in it }?.let { Search(o.str("placeholder"), it) }
            "hero" -> Hero(o.str("title"), o.str("subtitle"), o.str("text"), o.https("image"), RequestButton.parseAll(o["buttons"]))
            "row", "grid" -> Cards(o.some("title"), o["items"].objects().map(RequestCard::parse), o.some("more"), o.str("type") == "grid")
            "header" -> Header(o.str("title"), o.str("subtitle"), o.str("text"), o.https("image"), o.https("backdrop"))
            "notice" -> Notice(RequestTone.of(o.str("tone")), o.some("icon"), o.str("text"))
            "text" -> Texts(o.some("title"), o.str("text"))
            "buttons" -> Buttons(RequestButton.parseAll(o["buttons"]))
            "list" -> Listing(o.some("title"), o["items"].objects().map(RequestEntry::parse))
            "form" -> RequestButton.parse(o["submit"])?.let { submit ->
                Form(o.some("title"), o.some("text"), o.some("help"), o["fields"].objects().mapNotNull(RequestField::parse), submit, o.some("collapsed"))
            }
            "empty" -> Message(o.some("title"), o.str("text"), error = false, retry = false)
            "error" -> Message(o.some("title"), o.str("text"), error = true, retry = o.yes("retry"))
            else -> null
        }
    }
}

/** Une demande, ou un suivi. */
data class RequestEntry(
    val id: String, val title: String, val subtitle: String, val text: String, val image: String?, val badge: RequestBadge?, val dimmed: Boolean,
    val steps: List<String>, val currentStep: Int, val percent: Int?, val progressText: String, val buttons: List<RequestButton>,
) {
    companion object {
        fun parse(o: JsonObject): RequestEntry {
            val steps = o["steps"] as? JsonObject
            val progress = o["progress"] as? JsonObject
            return RequestEntry(
                o.str("id"), o.str("title"), o.str("subtitle"), o.str("text"), o.https("image"), RequestBadge.parse(o["badge"]), o.yes("dimmed"),
                steps?.get("labels").texts(), steps?.whole("current") ?: 0, progress?.whole("percent")?.coerceIn(0, 100), progress?.str("text") ?: "",
                RequestButton.parseAll(o["buttons"]),
            )
        }
    }
}

data class RequestOption(val value: String, val label: String, val hint: String?, val help: String?, val disabled: Boolean) {
    companion object {
        fun parseAll(json: JsonElement?): List<RequestOption> =
            json.objects().map { RequestOption(it.str("value"), it.str("label"), it.some("hint"), it.some("help"), it.yes("disabled")) }
    }
}

/** [source] : où demander ses options ; [dependsOn] : les champs dont elles dépendent. */
data class RequestField(
    val kind: Kind, val id: String, val label: String, val value: String, val values: List<String>, val options: List<RequestOption>, val menu: Boolean,
    val whenField: String?, val whenValue: String, val source: String?, val dependsOn: List<String>, val loading: String?, val max: Int,
) {
    enum class Kind { Choice, Multi, Text }

    companion object {
        fun parse(o: JsonObject): RequestField? {
            val kind = Kind.entries.firstOrNull { it.name.lowercase() == o.str("type") } ?: return null
            val rule = o["when"] as? JsonObject
            return RequestField(
                kind, o.some("id") ?: return null, o.str("label"), o.str("value"), o["value"].texts(), RequestOption.parseAll(o["options"]),
                o.str("display") == "menu", rule?.some("field"), rule?.str("is") ?: "", o.some("source"), o["dependsOn"].texts(), o.some("loading"),
                o.whole("max").coerceAtLeast(0),
            )
        }
    }
}

/** Réponses d'un formulaire en cours de saisie (une valeur par champ, plusieurs pour un choix multiple). */
data class RequestAnswers(val fields: List<RequestField>, private val values: Map<String, List<String>> = fields.associate { it.id to if (it.kind == RequestField.Kind.Multi) it.values else listOf(it.value) }) {
    fun one(id: String): String = values[id]?.firstOrNull() ?: ""
    fun has(id: String, value: String): Boolean = values[id]?.contains(value) == true
    fun with(id: String, value: String) = copy(values = values + (id to listOf(value)))
    fun toggled(id: String, value: String) = copy(values = values + (id to values[id].orEmpty().let { if (value in it) it - value else it + value }))
    fun visible(field: RequestField): Boolean = field.whenField == null || has(field.whenField, field.whenValue)

    /** Les champs visibles, par `id`. */
    fun toJson(): JsonObject = buildJsonObject {
        for (f in fields.filter(::visible)) put(f.id, if (f.kind == RequestField.Kind.Multi) JsonArray(values[f.id].orEmpty().map(::JsonPrimitive)) else JsonPrimitive(one(f.id)))
    }
}

/** Réponse à une action (`POST AskFin/App/Do/…`). [close] : la page a fini son travail. */
data class RequestOutcome(val ok: Boolean, val message: String, val close: Boolean) {
    companion object {
        fun parse(json: JsonElement?): RequestOutcome =
            (json as? JsonObject)?.let { RequestOutcome(it.yes("ok"), it.str("message"), it.str("then") == "close") } ?: RequestOutcome(false, "", false)
    }
}

data class RequestNewsItem(val whenAt: String, val title: String, val subtitle: String)

data class RequestNews(val count: Int, val items: List<RequestNewsItem>) {
    /** Celles arrivées depuis la dernière annoncée, de la plus ancienne à la plus récente (trois au plus). */
    fun since(last: String): List<RequestNewsItem> = items.filter { it.whenAt > last }.sortedBy { it.whenAt }.takeLast(3)

    companion object {
        fun parse(json: JsonElement?): RequestNews {
            val o = json as? JsonObject ?: return RequestNews(0, emptyList())
            return RequestNews(o.whole("count").coerceIn(0, 999), o["items"].objects().map { RequestNewsItem(it.str("when"), it.str("title"), it.str("subtitle")) })
        }
    }
}
