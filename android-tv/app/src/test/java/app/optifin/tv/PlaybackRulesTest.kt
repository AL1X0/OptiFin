package app.optifin.tv

import app.optifin.tv.core.update.AppUpdater
import app.optifin.tv.player.CutDetector
import app.optifin.tv.player.SeekAccumulator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackRulesTest {
    private val film = 7_200_000L

    @Test
    fun `un flux terminé au milieu du film est une coupure, pas la fin`() {
        val cuts = CutDetector()
        assertTrue(cuts.isCut(3_600_000, film))
        assertFalse(cuts.isCut(film - 30_000, film))
        assertFalse(cuts.isCut(3_600_000, 0))
        // Épisode court : la marge ne descend pas sous 10 s.
        assertFalse(cuts.isCut(51_000, 60_000))
    }

    @Test
    fun `une seconde coupure au même endroit est une vraie fin`() {
        val cuts = CutDetector()
        cuts.recovering(3_600_000)
        assertFalse(cuts.isCut(3_601_000, film))
        assertTrue(cuts.isCut(3_700_000, film))
        cuts.reset()
        assertTrue(cuts.isCut(3_601_000, film))
    }

    @Test
    fun `touche maintenue, chaque saut compte`() {
        var now = 0L
        val seeks = SeekAccumulator { now }
        assertEquals(70_000, seeks.next(60_000, 10_000, film))
        now += 100
        // Le lecteur affiche encore l'ancienne position.
        assertEquals(100_000, seeks.next(60_000, 30_000, film))
        now += 5_000
        assertEquals(110_000, seeks.next(100_000, 10_000, film))
        assertEquals(film - 1_000, seeks.next(0, film * 2, film))
        now += 5_000
        assertEquals(0, seeks.next(5_000, -10_000, film))
        now += 5_000
        assertEquals("durée inconnue", 70_000, seeks.next(60_000, 10_000, 0))
    }

    @Test
    fun `mise à jour, dernière version TV publiée avec son empreinte`() {
        fun release(tag: String, extra: String = "") = """{"tag_name":"$tag","draft":false$extra,"assets":[{"name":"${AppUpdater.ASSET}","size":1,"digest":"sha256:ab","browser_download_url":"https://x/$tag"}]}"""
        val list = "[" + listOf(release("windows-27"), release("tv-9", ""","prerelease":true"""), release("tv-8"), release("tv-7"), release("build-78")).joinToString(",") + "]"
        val update = AppUpdater.latest(list, "1.2.7")!!
        assertEquals("1.2.8", update.version)
        assertEquals("https://x/tv-8", update.url)
        assertEquals("ab", update.sha256)
        assertNull(AppUpdater.latest(list, "1.2.8"))
    }
}
