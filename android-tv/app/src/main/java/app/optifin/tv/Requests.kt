package app.optifin.tv

import app.optifin.tv.core.AppLog
import app.optifin.tv.core.L
import app.optifin.tv.core.api.JellyfinClient
import app.optifin.tv.core.api.userMessage
import app.optifin.tv.core.requests.RequestAction
import app.optifin.tv.core.requests.RequestCard
import app.optifin.tv.core.requests.RequestOutcome
import app.optifin.tv.core.requests.RequestsApi
import app.optifin.tv.core.requests.RequestsPageData
import app.optifin.tv.core.requests.RequestsTab
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** Onglet « Demande » (greffon AskFin) du serveur connecté : existe-t-il, quoi de neuf, et ses actions. */
object Requests {
    /** Ce qui reste d'une page quand on la quitte : le retour l'affiche aussitôt, sur la même affiche. */
    class PageState {
        var data: RequestsPageData? = null
        var query: String = ""
        var results: RequestsPageData? = null
        var resultsFor: String = ""
        var focused: String? = null

        /** Suites déjà chargées des grilles sans fin, par première page « suite ». */
        val grids = mutableMapOf<String, Pair<List<RequestCard>, String?>>()
    }

    private val retries = listOf(5.seconds, 20.seconds, 1.minutes, 5.minutes)

    var api: RequestsApi? = null
        private set
    private var job: Job? = null
    private var account = ""
    private val states = LinkedHashMap<String, PageState>()

    private val _tab = MutableStateFlow<RequestsTab?>(null)
    val tab: StateFlow<RequestsTab?> = _tab

    private val _news = MutableStateFlow(0)
    val news: StateFlow<Int> = _news

    /** Change quand une action ou une nouvelle a pu changer les pages affichées. */
    private val _revision = MutableStateFlow(0)
    val revision: StateFlow<Int> = _revision

    /** Rubrique affichée en tête de l'onglet. */
    val section = MutableStateFlow<String?>(null)

    /** Appli à l'écran : inutile d'interroger le serveur quand le téléviseur fait autre chose. */
    val active = MutableStateFlow(true)

    fun attach(client: JellyfinClient?, accountId: String) {
        job?.cancel()
        states.clear()
        _tab.value = null
        _news.value = 0
        section.value = null
        account = accountId
        api = client?.let(::RequestsApi)
        val api = api ?: return
        job = AppServices.scope.launch {
            launch { active.collectLatest { if (it) watchTab(api) } }
            launch { active.collectLatest { on -> if (on) _tab.collectLatest { tab -> if (tab != null && tab.pages.any { it.news }) watchNews(api, tab) } } }
        }
    }

    fun state(page: String): PageState {
        // Quelques dizaines de fiches ouvertes d'affilée : les plus vieilles partent.
        if (page !in states && states.size >= 40) states.remove(states.keys.first())
        return states.getOrPut(page) { PageState() }
    }

    private suspend fun watchTab(api: RequestsApi) {
        var failures = 0
        while (true) {
            try {
                val found = api.describe()
                failures = 0
                if (found != _tab.value) {
                    AppLog.i("requests", if (found == null) "Greffon AskFin absent : pas d'onglet « Demande »" else "Onglet « ${found.name} » : ${found.pages.size} rubrique(s)")
                    _tab.value = found
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // Serveur muet : l'onglet déjà affiché reste, on redemande bientôt.
                AppLog.d("requests", "Greffon AskFin : ${e.message}")
                failures++
            }
            delay(if (failures == 0) 10.minutes else retries[minOf(failures, retries.size) - 1])
        }
    }

    private suspend fun watchNews(api: RequestsApi, tab: RequestsTab) {
        while (true) {
            try {
                val news = api.news()
                _news.value = news.count
                val fresh = news.since(AppServices.settings.value.requestsNews[account] ?: "")
                if (fresh.isNotEmpty()) {
                    AppServices.settings.update { it.copy(requestsNews = it.requestsNews + (account to fresh.last().whenAt)) }
                    for (n in fresh) AppServices.notice(listOf(n.title, n.subtitle).filter { it.isNotEmpty() }.joinToString(" · "))
                    _revision.value++
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                AppLog.d("requests", "Nouvelles des demandes : ${e.message}")
            }
            delay(tab.newsSeconds.seconds)
        }
    }

    /** Page des demandes vue : la pastille s'efface, ici et sur les autres appareils. */
    suspend fun seen(action: RequestAction.Do) {
        if (_news.value == 0) return
        try {
            if (api?.act(action.name)?.ok == true) _news.value = 0
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            AppLog.d("requests", "Nouvelles non marquées comme vues : ${e.message}")
        }
    }

    /** Action du greffon : son message est annoncé, les pages sont relues. Renvoie null en cas d'échec. */
    suspend fun act(action: RequestAction.Do, values: JsonObject?): RequestOutcome? = try {
        val outcome = api?.act(action.name, values ?: JsonObject(emptyMap()))
        val text = outcome?.message.orEmpty().ifEmpty { if (outcome?.ok == true) "" else L.t("L’action a échoué.") }
        if (text.isNotEmpty()) AppServices.notice(text)
        _revision.value++
        outcome
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        AppLog.w("requests", "Action « ${action.name} » : ${e.message}")
        AppServices.notice(e.userMessage())
        null
    }
}
