package app.optifin.tv

import app.optifin.tv.core.api.ClientIdentity
import app.optifin.tv.core.api.JellyfinClient
import app.optifin.tv.core.requests.RequestAction
import app.optifin.tv.core.requests.RequestAnswers
import app.optifin.tv.core.requests.RequestBlock
import app.optifin.tv.core.requests.RequestNews
import app.optifin.tv.core.requests.RequestsApi
import app.optifin.tv.core.requests.RequestsPageData
import app.optifin.tv.core.requests.RequestsTab
import app.optifin.tv.core.update.AppUpdater
import com.google.zxing.BinaryBitmap
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Onglet « Demande » : lecture tolérante du format, réponses du formulaire, présence du greffon. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RequestsTest {
    private fun json(text: String) = Json.parseToJsonElement(text)

    @Test
    fun `onglet affiché seulement s'il est actif et compris`() {
        val ok = """{"schema":1,"enabled":true,"name":"Demande","pages":[{"title":"Découvrir","page":"discover"},{"title":"Mes demandes","page":"requests","news":true}],"newsSeconds":2}"""
        val tab = RequestsTab.parse(json(ok))!!
        assertEquals(listOf("discover", "requests"), tab.pages.map { it.page })
        assertEquals(15, tab.newsSeconds)
        assertNull(RequestsTab.parse(json(ok.replace("true,\"name", "false,\"name"))))
        assertNull(RequestsTab.parse(json(ok.replace("\"schema\":1", "\"schema\":2"))))
        assertNull(RequestsTab.parse(json("[]")))
    }

    @Test
    fun `bloc inconnu remplacé ou ignoré, jamais fatal`() {
        val page = RequestsPageData.parse(json("""{"title":4,"blocks":[
            {"type":"futur","fallback":[{"type":"text","text":"remplacé"}]},{"type":"autre"},7,
            {"type":"row","items":[{"title":"A","image":"http://x/a.png","action":{"type":"open","page":"title/movie/1"}},{"title":"B","image":"https://x/b.png","action":{"type":"inconnu"}}]},
            {"type":"form","fields":[{"type":"inconnu","id":"x"}],"submit":{"label":"OK","action":{"type":"do","name":"n"}}}]}"""))
        assertEquals(3, page.blocks.size)
        assertEquals("remplacé", (page.blocks[0] as RequestBlock.Texts).text)
        val cards = (page.blocks[1] as RequestBlock.Cards).cards
        assertNull("jamais d'image en clair", cards[0].image)
        assertEquals(RequestAction.Open("title/movie/1"), cards[0].action)
        assertNull(cards[1].action)
        assertTrue((page.blocks[2] as RequestBlock.Form).fields.isEmpty())
        assertNull(RequestAction.parse(json("""{"type":"web","url":"javascript:alert(1)"}""")))
        assertEquals("search?q=l%27%C3%A9t%C3%A9%20%26", RequestsPageData.searchPage("search?q={q}", "l'été &"))
    }

    @Test
    fun `formulaire, seuls les champs visibles sont envoyés`() {
        val form = RequestBlock.parseAll(json("""[{"type":"form","submit":{"label":"OK","action":{"type":"do","name":"n"}},"fields":[
            {"type":"choice","id":"scope","value":"all","options":[{"value":"all"},{"value":"pick"}]},
            {"type":"multi","id":"seasons","value":["2"],"when":{"field":"scope","is":"pick"}},{"type":"text","id":"note","value":""}]}]""")).single() as RequestBlock.Form
        val answers = RequestAnswers(form.fields)
        assertEquals("""{"scope":"all","note":""}""", answers.toJson().toString())
        assertEquals("""{"scope":"pick","seasons":["2","3"],"note":"x"}""", answers.with("scope", "pick").toggled("seasons", "3").with("note", "x").toJson().toString())
    }

    @Test
    fun `nouvelles, seulement celles d'après la dernière annoncée`() {
        val news = RequestNews.parse(json("""{"count":5,"items":[{"when":"4","title":"d"},{"when":"3","title":"c"},{"when":"2","title":"b"},{"when":"5","title":"e"},{"when":"1","title":"a"}]}"""))
        assertEquals(listOf("c", "d", "e"), news.since("1").map { it.title })
        assertTrue(news.since("5").isEmpty())
    }

    @Test
    fun `greffon absent n'est pas serveur en panne`() = runBlocking {
        val server = MockWebServer().apply { start() }
        try {
            val api = RequestsApi(JellyfinClient(server.url("/jf").toString(), ClientIdentity("OptiFin TV", "Test", "id", "1.2.0")) { "jeton" })
            server.enqueue(MockResponse.Builder().code(404).build())
            assertNull(api.describe())
            server.enqueue(MockResponse.Builder().code(503).build())
            assertThrows(Exception::class.java) { runBlocking { api.describe() } }
            server.enqueue(MockResponse.Builder().body("""{"title":"R","blocks":[]}""").build())
            assertEquals("R", api.page("search?q=a%20b").title)
            repeat(2) { server.takeRequest() }
            assertEquals("/jf/AskFin/App/Page/search?q=a%20b", server.takeRequest().target)
        } finally {
            server.close()
        }
    }

    @Test
    fun `code QR lisible`() {
        val bitmap = app.optifin.tv.ui.requests.qrCode("https://example.org/film?id=42")
        val scale = 4
        val w = bitmap.width * scale
        val pixels = IntArray(w * w) { bitmap.getPixel(it % w / scale, it / w / scale) }
        assertEquals("https://example.org/film?id=42", QRCodeReader().decode(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(w, w, pixels)))).text)
    }

    @Test
    fun `nouveautés d'une mise à jour sans mise en forme ni signatures`() {
        val notes = AppUpdater.cleanNotes("## Nouveau\n- **Demande** : [voir](https://x)\n\n\n\nFin\n\nCo-Authored-By: X <x@y>\nSome-Session: https://z")
        assertEquals("Nouveau\n• Demande : voir\n\nFin", notes)
        assertNull(AppUpdater.cleanNotes(null))
        assertNotNull(notes)
        assertFalse(notes!!.contains("**"))
    }
}
