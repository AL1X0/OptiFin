package app.optifin.tv.ui.shell

import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.runtime.State
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.tv.material3.DrawerState
import kotlinx.coroutines.delay
import app.optifin.tv.core.L
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.PlaylistAdd
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.VideoLibrary
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.PlaylistAdd
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SystemUpdate
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.VideoLibrary
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import androidx.tv.material3.DrawerValue
import androidx.tv.material3.Icon
import androidx.tv.material3.ModalNavigationDrawer
import androidx.tv.material3.NavigationDrawerItem
import androidx.tv.material3.NavigationDrawerItemDefaults
import androidx.tv.material3.NavigationDrawerScope
import androidx.tv.material3.Text
import androidx.tv.material3.rememberDrawerState
import app.optifin.tv.AppServices
import app.optifin.tv.R
import app.optifin.tv.Requests
import app.optifin.tv.core.update.AppUpdater
import app.optifin.tv.ui.components.Avatar
import app.optifin.tv.ui.details.DetailsScreen
import app.optifin.tv.ui.details.PersonScreen
import app.optifin.tv.ui.home.HomeScreen
import app.optifin.tv.ui.library.LibrariesScreen
import app.optifin.tv.ui.library.LibraryScreen
import app.optifin.tv.ui.party.PartyScreen
import app.optifin.tv.ui.search.SearchScreen
import app.optifin.tv.ui.settings.AccountScreen
import app.optifin.tv.ui.settings.LogsScreen
import app.optifin.tv.ui.settings.SettingsScreen
import app.optifin.tv.ui.theme.OF
import kotlinx.coroutines.flow.MutableStateFlow
import androidx.compose.foundation.Image
import androidx.compose.ui.res.painterResource

/** Navigation interne de l'appli (sous le menu latéral). */
object Screens {
    const val HOME = "home"
    const val SEARCH = "search"
    const val LIBRARIES = "libraries"
    const val LIBRARY = "library/{id}"
    const val DETAILS = "details/{id}"
    const val PERSON = "person/{id}"
    const val REQUESTS = "requests"
    const val REQUEST_PAGE = "request/{page}"
    const val PARTY = "party"
    const val ACCOUNT = "account"
    const val SETTINGS = "settings"
    const val LOGS = "logs"
    fun library(id: String) = "library/$id"
    fun details(id: String) = "details/$id"
    fun requestPage(page: String) = "request/${android.net.Uri.encode(page)}"
    fun person(id: String) = "person/$id"
}

/** Actions de navigation communes aux écrans. */
class AppNav(
    private val nav: NavHostController,
    private val onPlay: (String, Boolean, String?) -> Unit,
    val addAccount: () -> Unit,
) {
    val play: (String, Boolean) -> Unit = { id, fromStart -> onPlay(id, fromStart, null) }
    fun playVersion(id: String, fromStart: Boolean, sourceId: String?) = onPlay(id, fromStart, sourceId)
    fun details(id: String) = nav.navigate(Screens.details(id))
    fun person(id: String) = nav.navigate(Screens.person(id))
    fun library(id: String) = nav.navigate(Screens.library(id))
    fun requestPage(page: String) = nav.navigate(Screens.requestPage(page))

    /** Onglet « Demande », depuis une de ses pages. */
    fun requests() {
        if (!nav.popBackStack(Screens.REQUESTS, inclusive = false)) section(Screens.REQUESTS)
    }
    fun logs() = nav.navigate(Screens.LOGS)
    fun back() = nav.popBackStack()
    fun section(route: String) {
        nav.navigate(route) {
            popUpTo(Screens.HOME) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
    }
}

private data class DrawerEntry(val route: String, val label: String, val icon: ImageVector, val selectedIcon: ImageVector)

private val baseEntries = listOf(
    DrawerEntry(Screens.SEARCH, L.t("Recherche"), Icons.Outlined.Search, Icons.Rounded.Search),
    DrawerEntry(Screens.HOME, L.t("Accueil"), Icons.Outlined.Home, Icons.Rounded.Home),
    DrawerEntry(Screens.LIBRARIES, L.t("Bibliothèques"), Icons.Outlined.VideoLibrary, Icons.Rounded.VideoLibrary),
    DrawerEntry(Screens.PARTY, L.t("Soirée"), Icons.Outlined.Groups, Icons.Rounded.Groups),
)

/**
 * Coquille : menu latéral TV (icônes, déployé avec libellés quand il a le focus, comme sur
 * Google TV) et pages. ◀ au bord gauche d'une page ouvre le menu ; Retour sur une page racine
 * ramène à l'accueil, puis quitte.
 */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
@Composable
fun MainShell(launchItem: MutableStateFlow<String?>, onPlay: (String, Boolean, String?) -> Unit, onAddAccount: () -> Unit) {
    val nav = rememberNavController()
    val appNav = remember(nav) { AppNav(nav, onPlay, onAddAccount) }
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val backStack by nav.currentBackStackEntryAsState()
    val route = backStack?.destination?.route
    val session by AppServices.session.collectAsState()
    val pending by launchItem.collectAsState()

    // Mise à jour publiée : annoncée une fois, puis entrée « Mise à jour » en bas du menu. Revérifiée toutes les six heures.
    LaunchedEffect(Unit) {
        while (true) {
            val before = AppUpdater.available.value
            val found = try {
                AppUpdater.check()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            }
            if (found != null && found.version != before?.version) AppServices.notice(L.f("OptiFin TV {0} est disponible : menu › Mise à jour", found.version))
            delay(6 * 60 * 60 * 1000L)
        }
    }
    var updating by remember { mutableStateOf(false) }
    val requestsTab by Requests.tab.collectAsState()

    // Greffon retiré du serveur (ou autre compte) : la page « Demande » n'a plus rien à montrer.
    LaunchedEffect(requestsTab == null, route) {
        if (requestsTab == null && (route == Screens.REQUESTS || route == Screens.REQUEST_PAGE)) appNav.section(Screens.HOME)
    }

    LaunchedEffect(pending) {
        val id = pending ?: return@LaunchedEffect
        launchItem.value = null
        appNav.details(id)
    }

    // Page racine autre que l'accueil : Retour y ramène.
    BackHandler(enabled = route != Screens.HOME && nav.previousBackStackEntry == null) { appNav.section(Screens.HOME) }

    // Changement de page : l'élément sélectionné disparaît et le focus irait au premier élément disponible,
    // le menu, qui se dépliait un instant. Il ne le reçoit donc que sur ◀, ou si la page reste sans rien à
    // sélectionner (page vide, erreur) : sans cela, la télécommande n'aurait plus d'effet.
    val menuAllowed = remember { mutableStateOf(false) }
    var pageHasFocus by remember { mutableStateOf(false) }
    val activeEntry = remember { FocusRequester() }
    val pageFocus = remember { FocusRequester() }
    LaunchedEffect(route, pageHasFocus) {
        if (pageHasFocus || drawer.currentValue == DrawerValue.Open) return@LaunchedEffect
        delay(4000)
        if (drawer.currentValue == DrawerValue.Open) return@LaunchedEffect
        menuAllowed.value = true
        runCatching { activeEntry.requestFocus() }
        menuAllowed.value = false
    }

    // Par-dessus le contenu : fermé, le menu ne réserve plus de bande noire à gauche.
    ModalNavigationDrawer(
        modifier = Modifier.fillMaxSize().background(OF.Background).onPreviewKeyEvent { e ->
            if (e.key == Key.DirectionLeft) menuAllowed.value = e.type == KeyEventType.KeyDown
            // Menu ouvert par-dessus la page : ▶ et Retour y retournent. La recherche de focus par position
            // ne suffit pas, les éléments de la page se trouvant sous le menu et non à sa droite.
            if (drawer.currentValue == DrawerValue.Open && (e.key == Key.DirectionRight || e.key == Key.Back)) {
                if (e.type == KeyEventType.KeyDown && e.nativeKeyEvent.repeatCount == 0) runCatching { pageFocus.requestFocus() }
                true
            } else false
        },
        drawerState = drawer,
        scrimBrush = SolidColor(Color(0x66000000)),
        drawerContent = { value ->
            DrawerContent(value, route, session?.account?.userName ?: "", appNav, drawer, menuAllowed, activeEntry) { updating = true }
        },
    ) {
        Box(Modifier.fillMaxSize().onFocusChanged { pageHasFocus = it.hasFocus }.focusRequester(pageFocus).focusRestorer()) {
            NavHost(nav, startDestination = Screens.HOME) {
                composable(Screens.HOME) { HomeScreen(appNav) }
                composable(Screens.SEARCH) { SearchScreen(appNav) }
                composable(Screens.LIBRARIES) { LibrariesScreen(appNav) }
                composable(Screens.LIBRARY, listOf(navArgument("id") { type = NavType.StringType })) {
                    LibraryScreen(it.arguments!!.getString("id")!!, appNav)
                }
                composable(Screens.DETAILS, listOf(navArgument("id") { type = NavType.StringType })) {
                    DetailsScreen(it.arguments!!.getString("id")!!, appNav)
                }
                composable(Screens.PERSON, listOf(navArgument("id") { type = NavType.StringType })) {
                    PersonScreen(it.arguments!!.getString("id")!!, appNav)
                }
                composable(Screens.REQUESTS) { app.optifin.tv.ui.requests.RequestsScreen(appNav) }
                composable(Screens.REQUEST_PAGE, listOf(navArgument("page") { type = NavType.StringType })) {
                    app.optifin.tv.ui.requests.RequestsPageScreen(it.arguments!!.getString("page")!!, appNav)
                }
                composable(Screens.PARTY) { PartyScreen(appNav) }
                composable(Screens.ACCOUNT) { AccountScreen(appNav) }
                composable(Screens.SETTINGS) { SettingsScreen(appNav) }
                composable(Screens.LOGS) { LogsScreen(appNav) }
            }
        }
    }
    if (updating) app.optifin.tv.ui.settings.UpdateDialog { updating = false }
}

@Composable
private fun NavigationDrawerScope.DrawerContent(
    value: DrawerValue,
    route: String?,
    userName: String,
    nav: AppNav,
    drawer: DrawerState,
    menuAllowed: State<Boolean>,
    activeEntry: FocusRequester,
    onUpdate: () -> Unit,
) {
    val requests by Requests.tab.collectAsState()
    val news by Requests.news.collectAsState()
    val update by AppUpdater.available.collectAsState()
    // « Demande » après « Bibliothèques », seulement si le serveur a le greffon.
    val entries = remember(requests) {
        val tab = requests ?: return@remember baseEntries
        baseEntries.flatMap { e -> if (e.route == Screens.LIBRARIES) listOf(e, DrawerEntry(Screens.REQUESTS, tab.label, Icons.Outlined.PlaylistAdd, Icons.Rounded.PlaylistAdd)) else listOf(e) }
    }
    val open = value == DrawerValue.Open
    val session = AppServices.session.value
    // ◀ ouvre le menu sur la page active (Accueil depuis une page hors menu), pas sur l'entrée la plus
    // proche : menu fermé, c'est la seule qui peut recevoir le focus.
    val activeRoute = when (route) {
        Screens.LIBRARY -> Screens.LIBRARIES
        Screens.REQUEST_PAGE -> Screens.REQUESTS
        Screens.LOGS -> Screens.SETTINGS
        Screens.ACCOUNT, Screens.SETTINGS -> route
        else -> entries.firstOrNull { it.route == route }?.route ?: Screens.HOME
    }
    // État lu au moment de la recherche de focus : « open » n'est à jour qu'à l'image suivante.
    fun Modifier.activeFocus(entry: String) = focusProperties {
        canFocus = drawer.currentValue == DrawerValue.Open || (menuAllowed.value && entry == activeRoute)
    }.then(if (entry == activeRoute) Modifier.focusRequester(activeEntry) else Modifier)
    Box(
        Modifier.fillMaxHeight().background(
            if (open) Brush.horizontalGradient(listOf(Color(0xF7000000), Color(0xE6000000), Color(0x00000000)))
            else SolidColor(Color.Transparent),
        ),
    ) {
        Column(
            Modifier.fillMaxHeight().padding(start = 6.dp, end = if (open) 60.dp else 6.dp, top = OF.SafeY, bottom = OF.SafeY),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (open) Image(painterResource(R.drawable.logo_full), null, modifier = Modifier.padding(start = 14.dp).size(28.dp))
            Spacer(Modifier.weight(1f))
            for (entry in entries) {
                val selected = route == entry.route || (entry.route == Screens.LIBRARIES && route == Screens.LIBRARY) || (entry.route == Screens.REQUESTS && route == Screens.REQUEST_PAGE)
                val count = if (entry.route == Screens.REQUESTS) news else 0
                NavigationDrawerItem(
                    modifier = Modifier.activeFocus(entry.route),
                    selected = selected,
                    onClick = { nav.section(entry.route) },
                    leadingContent = {
                        Box {
                            Icon(if (selected) entry.selectedIcon else entry.icon, null)
                            if (count > 0) Box(Modifier.align(androidx.compose.ui.Alignment.TopEnd).size(9.dp).background(OF.Accent, androidx.compose.foundation.shape.CircleShape))
                        }
                    },
                    colors = drawerColors(),
                ) { Text(if (count > 0) "${entry.label} · $count" else entry.label) }
            }
            NavigationDrawerItem(
                modifier = Modifier.activeFocus(Screens.ACCOUNT).alpha(if (open) 1f else 0.7f),
                selected = route == Screens.ACCOUNT,
                onClick = { nav.section(Screens.ACCOUNT) },
                leadingContent = {
                    val images = AppServices.images
                    Avatar(userName, session?.let { images?.userAvatar(it.account.userId, 96, it.account.avatarTag) }, 24.dp)
                },
                colors = drawerColors(),
            ) { Text(userName.ifEmpty { L.t("Compte") }) }
            NavigationDrawerItem(
                modifier = Modifier.activeFocus(Screens.SETTINGS),
                selected = route == Screens.SETTINGS || route == Screens.LOGS,
                onClick = { nav.section(Screens.SETTINGS) },
                leadingContent = { Icon(if (route == Screens.SETTINGS) Icons.Rounded.Settings else Icons.Outlined.Settings, null) },
                colors = drawerColors(),
            ) { Text(L.t("Réglages")) }
            update?.let {
                NavigationDrawerItem(
                    modifier = Modifier.activeFocus("update"),
                    selected = false,
                    onClick = onUpdate,
                    leadingContent = { Icon(Icons.Rounded.SystemUpdate, null, tint = OF.Accent) },
                    colors = drawerColors(),
                ) { Text(L.f("Mise à jour {0}", it.version)) }
            }
            Spacer(Modifier.weight(1.4f))
        }
    }
}

@Composable
private fun drawerColors() = NavigationDrawerItemDefaults.colors(
    focusedContainerColor = Color.White,
    focusedContentColor = Color.Black,
    // Fermé : icônes seules, sans pastille, juste plus claires pour la page active.
    selectedContainerColor = Color.Transparent,
    selectedContentColor = OF.TextPrimary,
    contentColor = Color(0xCCFFFFFF),
)
