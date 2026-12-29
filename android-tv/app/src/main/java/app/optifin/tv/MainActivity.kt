package app.optifin.tv

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import app.optifin.tv.ui.NoticeHost
import app.optifin.tv.ui.auth.ConnectScreen
import app.optifin.tv.ui.auth.LoginScreen
import app.optifin.tv.ui.player.PlayerScreen
import app.optifin.tv.ui.shell.MainShell
import app.optifin.tv.ui.theme.OF
import app.optifin.tv.ui.theme.OptiFinTheme
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/** Routes de premier niveau : connexion, appli (menu latéral), lecteur plein écran. */
object Routes {
    const val CONNECT = "connect"
    const val LOGIN = "login"
    const val MAIN = "main"
    const val PLAYER = "player/{id}?fromStart={fromStart}&party={party}&startMs={startMs}&source={source}"
    fun player(id: String, fromStart: Boolean = false, party: Boolean = false, startMs: Long = -1, source: String? = null) =
        "player/$id?fromStart=$fromStart&party=$party&startMs=$startMs" + (source?.let { "&source=${android.net.Uri.encode(it)}" } ?: "")
}

class MainActivity : ComponentActivity() {
    /** Titre demandé par le lanceur (« Continuer à regarder ») : optifin://item/{id}. */
    private val launchItem = MutableStateFlow<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        launchItem.value = itemFrom(intent)
        setContent {
            OptiFinTheme {
                Box(Modifier.fillMaxSize().background(OF.Background)) {
                    AppNavigation(launchItem)
                    NoticeHost()
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        Requests.active.value = true
    }

    override fun onStop() {
        Requests.active.value = false
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        itemFrom(intent)?.let { launchItem.value = it }
    }

    private fun itemFrom(intent: Intent?): String? =
        intent?.data?.takeIf { it.scheme == "optifin" && it.host == "item" }?.lastPathSegment
}

@Composable
private fun AppNavigation(launchItem: MutableStateFlow<String?>) {
    val nav = rememberNavController()
    val session by AppServices.session.collectAsState()
    val start = if (AppServices.session.value != null) Routes.MAIN else Routes.CONNECT

    // Session perdue (déconnexion, jeton révoqué) : retour à la connexion.
    LaunchedEffect(session) {
        if (session == null && nav.currentDestination?.route != Routes.CONNECT && nav.currentDestination?.route != Routes.LOGIN) {
            nav.navigate(Routes.CONNECT) { popUpTo(0) }
        }
    }

    // Soirée : un titre lancé par le groupe ouvre le lecteur (ou remplace celui en cours).
    LaunchedEffect(Unit) {
        WatchParty.open.collect { start ->
            val inPlayer = nav.currentDestination?.route == Routes.PLAYER
            nav.navigate(Routes.player(start.itemId, party = true)) {
                if (inPlayer) popUpTo(Routes.PLAYER) { inclusive = true }
            }
        }
    }
    // « Lire sur… » depuis un autre appareil : le lecteur s'ouvre à la position demandée.
    LaunchedEffect(Unit) {
        WatchParty.remotePlays.collect { request ->
            app.optifin.tv.core.AppLog.i("remote", "Lecture demandée par un autre appareil : ${request.itemId}")
            val inPlayer = nav.currentDestination?.route == Routes.PLAYER
            nav.navigate(Routes.player(request.itemId, startMs = request.startMs)) {
                if (inPlayer) popUpTo(Routes.PLAYER) { inclusive = true }
            }
        }
    }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    fun play(id: String, fromStart: Boolean, source: String? = null) {
        if (!WatchParty.inParty) {
            nav.navigate(Routes.player(id, fromStart, source = source))
            return
        }
        // En soirée : le titre est lancé pour tout le groupe ; le lecteur s'ouvre à réception de la file.
        scope.launch {
            val start = if (fromStart) 0L else runCatching { AppServices.media?.item(id)?.resumeMs }.getOrNull() ?: 0L
            WatchParty.play(id, start)
        }
    }

    NavHost(nav, startDestination = start) {
        composable(Routes.CONNECT) {
            ConnectScreen(onServer = { nav.navigate(Routes.LOGIN) }, onSignedIn = { goMain(nav) })
        }
        composable(Routes.LOGIN) {
            LoginScreen(onSignedIn = { goMain(nav) }, onBack = { nav.popBackStack() })
        }
        composable(Routes.MAIN) {
            MainShell(
                launchItem = launchItem,
                onPlay = ::play,
                onAddAccount = { nav.navigate(Routes.CONNECT) },
            )
        }
        composable(
            Routes.PLAYER,
            arguments = listOf(
                navArgument("id") { type = NavType.StringType },
                navArgument("fromStart") { type = NavType.BoolType; defaultValue = false },
                navArgument("party") { type = NavType.BoolType; defaultValue = false },
                navArgument("startMs") { type = NavType.LongType; defaultValue = -1L },
                navArgument("source") { type = NavType.StringType; nullable = true; defaultValue = null },
            ),
        ) { entry ->
            val args = entry.arguments!!
            PlayerScreen(
                itemId = args.getString("id")!!,
                fromStart = args.getBoolean("fromStart"),
                party = args.getBoolean("party"),
                startAtMs = args.getLong("startMs").takeIf { it >= 0 },
                mediaSourceId = args.getString("source"),
                onExit = { nav.popBackStack() },
                onPlayItem = { next -> nav.navigate(Routes.player(next)) { popUpTo(Routes.PLAYER) { inclusive = true } } },
            )
        }
    }
}

private fun goMain(nav: NavHostController) {
    nav.navigate(Routes.MAIN) { popUpTo(0) }
}
