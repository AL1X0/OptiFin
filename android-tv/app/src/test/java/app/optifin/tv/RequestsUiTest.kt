package app.optifin.tv

import android.graphics.Bitmap
import android.os.Looper
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.test.core.app.ApplicationProvider
import app.optifin.tv.core.auth.Account
import app.optifin.tv.core.auth.ActiveSession
import app.optifin.tv.core.auth.JellyfinServer
import app.optifin.tv.core.auth.TokenCipher
import app.optifin.tv.ui.shell.MainShell
import app.optifin.tv.ui.theme.OptiFinTheme
import java.io.File
import java.time.Duration
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.flow.MutableStateFlow
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private object NoCipher : TokenCipher {
    override fun encrypt(plain: String) = plain
    override fun decrypt(cipher: String) = cipher
}

/** Onglet « Demande » à la télécommande, greffon AskFin simulé : captures dans build/screens. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w960dp-h540dp-land-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RequestsUiTest {
    @get:Rule
    val compose = createComposeRule()

    private val screens = File("build/screens").apply { mkdirs() }
    private val server = MockWebServer()
    private val asked = CopyOnWriteArrayList<String>()

    @Volatile
    private var plugin = true

    @Before
    fun start() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.target.substringAfter("/AskFin/App", "?")
                val body = request.body?.utf8().orEmpty()
                if (path != "?") asked += "${request.method} $path $body".trim()
                val answer = if (plugin) answer(path) else null
                return if (answer != null) MockResponse.Builder().addHeader("Content-Type", "application/json").body(answer).build()
                else MockResponse.Builder().code(404).build()
            }
        }
        server.start()
        AppServices.init(ApplicationProvider.getApplicationContext(), NoCipher)
    }

    private fun signIn() = AppServices.signIn(
        ActiveSession(JellyfinServer("srv", "Salon", server.url("/").toString().trimEnd('/'), "10.11.0"), Account("srv", "u", "Alix"), "jeton"),
    )

    @After
    fun stop() {
        Requests.attach(null, "")
        server.close()
    }

    private fun card(i: Int, prefix: String = "") = """{"title":"${prefix}Titre $i","subtitle":"${2010 + i} · Film","action":{"type":"open","page":"title/movie/$prefix$i"}${if (i % 3 == 1) ""","badge":{"text":"Disponible","tone":"success"}""" else ""}}"""
    private fun cards(n: Int, prefix: String = "") = (1..n).joinToString(",", "[", "]") { card(it, prefix) }

    private fun answer(path: String): String? = when {
        path == "" -> """{"schema":1,"enabled":true,"name":"Demande","pages":[{"title":"Découvrir","page":"discover"},{"title":"Mes demandes","page":"requests","news":true}],"search":"search?q={q}","newsSeconds":30}"""
        path == "/News" -> """{"count":2,"items":[{"when":"2026-01-01","title":"Brume","subtitle":"est disponible"}]}"""
        path.startsWith("/Options/") -> """{"value":"","options":[{"value":"","label":"Automatique (conseillé)","hint":"12 Go"},{"value":"2160p","label":"2160p","hint":"45 Go"}]}"""
        path.startsWith("/Do/") -> """{"ok":true,"message":"Demande envoyée.","then":"close"}"""
        path == "/Page/discover" -> """{"title":"","blocks":[{"type":"search","placeholder":"Un film, une série…","page":"search?q={q}"},
            {"type":"hero","title":"Horizon perdu","subtitle":"Film du moment · 2025","text":"Une pilote cherche son vaisseau.","buttons":[{"label":"Demander","icon":"add","primary":true,"action":{"type":"open","page":"title/movie/1"}},{"label":"Bande-annonce","icon":"play_circle","action":{"type":"web","url":"https://example.org/"}}]},
            {"type":"row","title":"Films du moment","items":${cards(12)},"more":"trending?page=1"}]}"""
        path.startsWith("/Page/trending") -> path.substringAfter("page=").toInt().let { p -> """{"title":"Films du moment","blocks":[{"type":"grid","items":${cards(20, "p$p-")}${if (p < 3) ""","more":"trending?page=${p + 1}"""" else ""}}]}""" }
        path == "/Page/requests" -> """{"title":"Mes demandes","refreshSeconds":5,"onShow":{"type":"do","name":"seen"},"blocks":[{"type":"list","items":[
            {"id":"1","title":"Station Kepler","subtitle":"Saisons 1, 2 · 24 Go","text":"Copie vers le serveur","badge":{"text":"En cours","tone":"info"},"steps":{"labels":["Demandée","Recherche","Téléchargement","Disponible"],"current":2},"progress":{"percent":42,"text":"10 Go sur 24 Go"},"buttons":[{"label":"Relancer","icon":"refresh","action":{"type":"do","name":"requests/1/retry"}}]},
            {"id":"2","title":"Nébuleuse","badge":{"text":"En attente","tone":"warning"},"buttons":[{"label":"Annuler","icon":"block","action":{"type":"do","name":"requests/2/cancel","confirm":"Annuler cette demande ?"}}]},
            {"id":"3","title":"Brume","dimmed":true,"badge":{"text":"Annulée","tone":"neutral"}}]}]}"""
        path.startsWith("/Page/title/") -> """{"title":"Les Veilleurs","blocks":[{"type":"header","title":"Les Veilleurs","subtitle":"2023 · Série","text":"Dans une base polaire, une équipe surveille un signal."},
            {"type":"notice","tone":"success","icon":"check_circle","text":"La saison 1 est déjà dans Jellyfin."},
            {"type":"form","title":"Demander","help":"Il te reste 40 Go ce mois-ci.","fields":[
            {"type":"choice","id":"scope","label":"Que demander ?","value":"pick","options":[{"value":"all","label":"Tout ce qui manque","hint":"6 épisodes"},{"value":"pick","label":"Choisir les saisons"}]},
            {"type":"multi","id":"seasons","label":"Saisons","value":["2"],"when":{"field":"scope","is":"pick"},"options":[{"value":"2","label":"Saison 2"},{"value":"3","label":"Saison 3"}]},
            {"type":"choice","id":"quality","label":"Qualité","value":"","display":"menu","options":[{"value":"","label":"Automatique"}],"source":"quality/tv/9","dependsOn":["scope","seasons"],"loading":"Recherche…"}],
            "submit":{"label":"Envoyer la demande","icon":"check","primary":true,"action":{"type":"do","name":"request/tv/9"}}}]}"""
        else -> null
    }

    private fun texts(focusedOnly: Boolean = false) = compose
        .onAllNodes(if (focusedOnly) isFocused() else SemanticsMatcher.keyIsDefined(SemanticsProperties.Text), useUnmergedTree = !focusedOnly)
        .fetchSemanticsNodes().flatMap { it.config.getOrNull(SemanticsProperties.Text).orEmpty() }.map { it.text }

    private fun focusedOn(text: String) = texts(focusedOnly = true).any { it.startsWith(text) }

    private fun capture(name: String) {
        val roots = compose.onAllNodes(isRoot())
        val bitmap = roots[roots.fetchSemanticsNodes().size - 1].captureToImage().asAndroidBitmap()
        File(screens, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitMs(ms: Long) {
        val end = System.currentTimeMillis() + ms
        while (System.currentTimeMillis() < end) {
            compose.mainClock.advanceTimeBy(100)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(60))
            Thread.sleep(40)
        }
    }

    private fun waitFor(what: String, ok: () -> Boolean) {
        val end = System.currentTimeMillis() + 15_000
        while (!ok() && System.currentTimeMillis() < end) waitMs(200)
        if (!ok()) {
            capture("echec")
            throw AssertionError("$what ; focus : ${texts(true)} ; à l'écran : ${texts()} ; demandé : $asked")
        }
    }

    @OptIn(ExperimentalTestApi::class)
    private fun press(key: Key, times: Int = 1) = repeat(times) {
        val roots = compose.onAllNodes(isRoot())
        roots[roots.fetchSemanticsNodes().size - 1].performKeyInput { pressKey(key) }
        waitMs(400)
    }

    private fun show() {
        compose.mainClock.autoAdvance = false
        signIn()
        compose.setContent { OptiFinTheme { MainShell(MutableStateFlow(null), onPlay = { _, _, _ -> }, onAddAccount = {}) } }
    }

    /** Ouvre le menu, puis l'onglet (deux crans sous « Accueil »). */
    private fun openTab() {
        waitFor("onglet trouvé") { Requests.tab.value != null && Requests.news.value == 2 }
        waitFor("menu ouvert") { focusedOn("Accueil") || run { press(Key.DirectionLeft); focusedOn("Accueil") } }
        press(Key.DirectionDown, 2)
        capture("20-demande-menu")
        assertTrue("« Demande » suit « Bibliothèques » : ${texts(true)}", focusedOn("Demande"))
        press(Key.DirectionCenter)
        waitFor("page « Découvrir »") { "Horizon perdu" in texts() }
        waitFor("focus en tête de page") { focusedOn("Découvrir") }
        waitMs(500)
    }

    @Test
    fun `découvrir, fiche, formulaire et envoi`() {
        show()
        openTab()
        capture("21-demande-decouvrir")
        waitFor("focus dans la page") { focusedOn("Découvrir") }
        press(Key.DirectionDown, 2)
        waitFor("focus sur « Demander »") { focusedOn("Demander") }
        press(Key.DirectionDown)
        waitFor("focus sur la première affiche") { compose.onAllNodes(isFocused()).fetchSemanticsNodes().isNotEmpty() && !focusedOn("Demander") }
        capture("22-demande-rangee")
        press(Key.DirectionRight)
        press(Key.DirectionCenter)
        waitFor("fiche ouverte") { "Envoyer la demande" in texts() || "Les Veilleurs" in texts() }
        waitMs(1200)
        capture("23-demande-fiche")
        press(Key.DirectionDown)
        press(Key.DirectionRight)
        press(Key.DirectionCenter)
        capture("24-demande-formulaire")
        repeat(6) { if (!focusedOn("Envoyer")) press(Key.DirectionDown) }
        waitFor("bouton d'envoi atteint") { focusedOn("Envoyer la demande") }
        capture("25-demande-envoi")
        press(Key.DirectionCenter)
        waitFor("demande envoyée") { asked.any { it.startsWith("POST /Do/request/tv/9") } }
        val sent = asked.first { it.startsWith("POST /Do/request/tv/9") }
        assertTrue(sent, sent.contains("\"scope\":\"pick\"") && sent.contains("\"seasons\":[") && sent.contains("\"quality\":\"\""))
        waitFor("retour à « Découvrir »") { "Horizon perdu" in texts() || "Films du moment" in texts() }
        waitMs(1000)
        capture("26-demande-retour")
        assertTrue("le focus revient dans la page", compose.onAllNodes(isFocused()).fetchSemanticsNodes().isNotEmpty())
    }

    @Test
    fun `mes demandes, confirmation et pastille`() {
        show()
        openTab()
        waitFor("rubriques") { focusedOn("Découvrir") }
        press(Key.DirectionRight)
        press(Key.DirectionCenter)
        waitFor("liste") { "Station Kepler" in texts() }
        waitFor("nouvelles vues") { Requests.news.value == 0 }
        waitMs(800)
        capture("27-demande-liste")
        repeat(5) { if (!focusedOn("Annuler")) press(Key.DirectionDown) }
        waitFor("bouton Annuler") { focusedOn("Annuler") }
        press(Key.DirectionCenter)
        waitFor("confirmation") { "Annuler cette demande ?" in texts() }
        capture("28-demande-confirmation")
        assertEquals("rien d'envoyé sans confirmation", 0, asked.count { "cancel" in it })
        waitFor("« Non » par défaut") { focusedOn("Non") }
        press(Key.DirectionUp)
        press(Key.DirectionCenter)
        waitFor("annulation envoyée") { asked.any { "requests/2/cancel" in it } }
    }

    @Test
    fun `sans greffon, pas d'onglet`() {
        plugin = false
        show()
        waitFor("serveur interrogé") { asked.isNotEmpty() }
        waitMs(1500)
        waitFor("menu ouvert") { focusedOn("Accueil") || run { press(Key.DirectionLeft); focusedOn("Accueil") } }
        capture("29-sans-greffon")
        assertTrue("menu lisible", "Bibliothèques" in texts())
        assertTrue("pas d'onglet", "Demande" !in texts())
    }

    @Test
    fun `grille sans fin`() {
        compose.mainClock.autoAdvance = false
        signIn()
        compose.setContent {
            val nav = androidx.navigation.compose.rememberNavController()
            OptiFinTheme { app.optifin.tv.ui.requests.RequestsPageScreen("trending?page=1", app.optifin.tv.ui.shell.AppNav(nav, { _, _, _ -> }, {})) }
        }
        waitFor("grille") { "p1-Titre 1" in texts() }
        waitMs(600)
        capture("30-demande-grille")
        press(Key.DirectionDown, 9)
        waitFor("suite chargée") { asked.any { "page=3" in it } }
        capture("31-demande-grille-bas")
        assertEquals("chaque suite n'est demandée qu'une fois", 1, asked.count { "page=2" in it })
    }
}
