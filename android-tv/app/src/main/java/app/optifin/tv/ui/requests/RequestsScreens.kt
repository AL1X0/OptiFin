package app.optifin.tv.ui.requests

import android.graphics.Bitmap
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowForward
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckBox
import androidx.compose.material.icons.rounded.CheckBoxOutlineBlank
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.PlaylistAdd
import androidx.compose.material.icons.rounded.RadioButtonChecked
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Star
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.tv.material3.Border
import androidx.tv.material3.Card
import androidx.tv.material3.CardDefaults
import androidx.tv.material3.Icon
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import app.optifin.tv.AppServices
import app.optifin.tv.Requests
import app.optifin.tv.core.AppLog
import app.optifin.tv.core.L
import app.optifin.tv.core.api.userMessage
import app.optifin.tv.core.requests.RequestAction
import app.optifin.tv.core.requests.RequestAnswers
import app.optifin.tv.core.requests.RequestBadge
import app.optifin.tv.core.requests.RequestBlock
import app.optifin.tv.core.requests.RequestButton
import app.optifin.tv.core.requests.RequestCard
import app.optifin.tv.core.requests.RequestEntry
import app.optifin.tv.core.requests.RequestField
import app.optifin.tv.core.requests.RequestOption
import app.optifin.tv.core.requests.RequestTone
import app.optifin.tv.core.requests.RequestsPageData
import app.optifin.tv.ui.components.CardStyle
import app.optifin.tv.ui.components.MenuRow
import app.optifin.tv.ui.components.ProgressLine
import app.optifin.tv.ui.components.SkeletonRow
import app.optifin.tv.ui.components.TvButton
import app.optifin.tv.ui.components.TvDialog
import app.optifin.tv.ui.components.TvTextField
import app.optifin.tv.ui.shell.AppNav
import app.optifin.tv.ui.theme.OF
import app.optifin.tv.ui.theme.PivotSpec
import coil3.compose.AsyncImage
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** Onglet « Demande » : ses rubriques (« Découvrir », « Mes demandes »…) puis la page de celle choisie. */
@Composable
fun RequestsScreen(nav: AppNav) {
    val tab by Requests.tab.collectAsState()
    val chosen by Requests.section.collectAsState()
    val news by Requests.news.collectAsState()
    val current = tab ?: return
    val page = (current.pages.firstOrNull { it.page == chosen } ?: current.pages.first()).page
    val selected = remember(page) { FocusRequester() }
    androidx.compose.runtime.key(page) {
        RequestsPage(page, nav, selected, head = {
            if (current.pages.size > 1) {
                // ▲ depuis la page revient sur la rubrique affichée, pas sur la plus proche.
                Row(Modifier.padding(start = OF.Gutter - 18.dp).focusRestorer(selected).focusGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (s in current.pages) {
                        val label = if (s.news && news > 0) "${s.title} · $news" else s.title
                        SectionTab(label, s.page == page, if (s.page == page) Modifier.focusRequester(selected) else Modifier) { Requests.section.value = s.page }
                    }
                }
            }
        })
    }
}

/** Rubrique : soulignée quand elle est affichée, sur fond blanc quand la télécommande est dessus. */
@Composable
private fun SectionTab(label: String, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    androidx.tv.material3.Surface(
        onClick = onClick, modifier = modifier,
        shape = androidx.tv.material3.ClickableSurfaceDefaults.shape(CircleShape),
        scale = androidx.tv.material3.ClickableSurfaceDefaults.scale(focusedScale = 1.04f),
        colors = androidx.tv.material3.ClickableSurfaceDefaults.colors(
            containerColor = Color.Transparent, contentColor = if (selected) OF.TextPrimary else OF.TextSecondary,
            focusedContainerColor = Color.White, focusedContentColor = Color.Black,
        ),
    ) {
        Column(Modifier.padding(horizontal = 18.dp, vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(label, style = MaterialTheme.typography.titleLarge)
            Box(Modifier.width(22.dp).height(3.dp).clip(CircleShape).background(if (selected) OF.Accent else Color.Transparent))
        }
    }
}

/** Page ouverte depuis l'onglet (fiche d'un titre, suite d'une rangée…). */
@Composable
fun RequestsPageScreen(page: String, nav: AppNav) = RequestsPage(page, nav, null, head = null)

/** Exécute les actions du greffon ; une demande de confirmation ou une adresse s'affiche en fenêtre. */
@Stable
private class ActionRunner(private val nav: AppNav, private val scope: CoroutineScope, private val root: Boolean) {
    var confirming by mutableStateOf<Pair<RequestAction.Do, JsonObject?>?>(null)
    var address by mutableStateOf<String?>(null)
    var busy by mutableStateOf<RequestAction?>(null)

    fun run(action: RequestAction, values: JsonObject? = null) {
        when (action) {
            is RequestAction.Open -> {
                if (Requests.tab.value?.pages?.any { it.page == action.page } == true) {
                    Requests.section.value = action.page
                    if (!root) nav.requests()
                } else nav.requestPage(action.page)
            }
            is RequestAction.Item -> nav.details(action.id)
            is RequestAction.Web -> address = action.url
            is RequestAction.Do -> if (action.confirm != null) confirming = action to values else perform(action, values)
        }
    }

    fun perform(action: RequestAction.Do, values: JsonObject?) {
        if (busy != null) return
        busy = action
        scope.launch(Dispatchers.Main.immediate) {
            try {
                if (Requests.act(action, values)?.close == true && !root) nav.back()
            } finally {
                busy = null
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RequestsPage(page: String, nav: AppNav, headFocus: FocusRequester?, head: (@Composable () -> Unit)?) {
    val state = remember(page) { Requests.state(page) }
    var data by remember(page) { mutableStateOf(state.data) }
    var error by remember(page) { mutableStateOf<String?>(null) }
    var query by remember(page) { mutableStateOf(state.query) }
    var results by remember(page) { mutableStateOf(state.results) }
    var attempt by remember(page) { mutableStateOf(0) }
    val revision by Requests.revision.collectAsState()
    val scope = rememberCoroutineScope()
    val runner = remember(page) { ActionRunner(nav, scope, head != null) }
    val list = rememberLazyListState()
    val start = remember { FocusRequester() }
    var hasFocus by remember { mutableStateOf(false) }
    val lifecycle = LocalLifecycleOwner.current

    // Lecture de la page, puis à la cadence demandée par le greffon, tant qu'elle est à l'écran.
    LaunchedEffect(page, revision, attempt) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (true) {
                val api = Requests.api ?: return@repeatOnLifecycle
                var wait = 30
                try {
                    val loaded = api.page(page)
                    val held = hasFocus
                    state.data = loaded
                    data = loaded
                    error = null
                    // L'élément sélectionné a disparu (demande envoyée, annulée…) : la télécommande garde la main.
                    if (held) scope.launch {
                        delay(150)
                        if (!hasFocus) runCatching { start.requestFocus() }
                    }
                    (loaded.onShow as? RequestAction.Do)?.let { Requests.seen(it) }
                    wait = loaded.refreshSeconds ?: return@repeatOnLifecycle
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AppLog.w("requests", "Page « $page » : ${e.message}")
                    // Une page déjà affichée reste : on réessaie sans déranger.
                    if (data == null) {
                        error = e.userMessage()
                        return@repeatOnLifecycle
                    }
                }
                delay(wait.seconds)
            }
        }
    }

    val search = data?.blocks?.firstOrNull() as? RequestBlock.Search
    LaunchedEffect(query, search?.page) {
        val text = query.trim()
        state.query = query
        if (text.isEmpty() || search == null) {
            if (text.isEmpty()) {
                results = null
                state.results = null
            }
            return@LaunchedEffect
        }
        // Retour d'une fiche : les résultats sont déjà là.
        if (results != null && state.resultsFor == text) return@LaunchedEffect
        delay(450)
        results = try {
            (Requests.api ?: return@LaunchedEffect).page(RequestsPageData.searchPage(search.page, text))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            RequestsPageData("", listOf(RequestBlock.Message(null, e.userMessage(), error = true, retry = false)))
        }
        state.results = results
        state.resultsFor = text
    }

    // Focus : l'affiche quittée au retour, sinon le premier élément de la page.
    val ready = data != null || error != null
    LaunchedEffect(page, ready) {
        if (!ready) return@LaunchedEffect
        delay(60)
        val several = (Requests.tab.value?.pages?.size ?: 0) > 1
        runCatching { (headFocus?.takeIf { several } ?: start).requestFocus() }
    }

    val pivot = remember { PivotSpec(0.3f) }
    CompositionLocalProvider(LocalBringIntoViewSpec provides pivot) {
        val shown = data
        val header = shown?.blocks?.firstOrNull() as? RequestBlock.Header
        Box(Modifier.fillMaxSize()) {
            if (header?.backdrop != null) app.optifin.tv.ui.components.AmbientBackdrop(header.backdrop)
            LazyColumn(
                Modifier.fillMaxSize().onFocusChanged { hasFocus = it.hasFocus }.focusRequester(start).focusRestorer(),
                state = list,
                contentPadding = PaddingValues(top = OF.SafeY + 12.dp, bottom = 64.dp),
                verticalArrangement = Arrangement.spacedBy(28.dp),
            ) {
                if (head != null) item(key = "tete") { head() }
                else if (header == null && shown != null && shown.title.isNotEmpty()) {
                    item(key = "titre") { Text(shown.title, style = MaterialTheme.typography.displaySmall, modifier = Modifier.padding(horizontal = OF.Gutter)) }
                }
                if (shown == null) {
                    val failure = error
                    if (failure != null) item(key = "erreur") { Message(RequestBlock.Message(null, failure, error = true, retry = true)) { attempt++ } }
                    else item(key = "attente") { SkeletonRow(CardStyle.Poster, Modifier.padding(top = 24.dp)) }
                    return@LazyColumn
                }
                val rest = if (search != null) {
                    item(key = "recherche") {
                        TvTextField(query, { query = it }, search.placeholder, Modifier.padding(horizontal = OF.Gutter).widthIn(max = 760.dp), imeAction = ImeAction.Search)
                    }
                    shown.blocks.drop(1)
                } else shown.blocks
                // La recherche reste en place pendant que ses résultats remplacent le reste.
                blocks(results?.blocks ?: rest, if (results != null) "r-${query.trim()}" else "b", state, runner) { attempt++ }
            }
        }
    }

    runner.confirming?.let { (action, values) ->
        val no = remember { FocusRequester() }
        TvDialog(action.confirm ?: "", { runner.confirming = null }) {
            MenuRow(L.t("Oui"), { runner.confirming = null; runner.perform(action, values) }, icon = Icons.Rounded.Check)
            MenuRow(L.t("Non"), { runner.confirming = null }, Modifier.focusRequester(no), icon = Icons.Rounded.Close)
            FocusOnShow(no)
        }
    }
    runner.address?.let { AddressDialog(it) { runner.address = null } }
}

/** Adresse à ouvrir : un téléviseur n'a pas toujours de navigateur, le téléphone prend le relais. */
@Composable
private fun AddressDialog(url: String, onDismiss: () -> Unit) {
    val close = remember { FocusRequester() }
    val code = remember(url) { runCatching { qrCode(url) }.getOrNull() }
    TvDialog(L.t("À ouvrir sur votre téléphone"), onDismiss, subtitle = L.t("Scannez ce code avec l’appareil photo.")) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (code != null) Image(code.asImageBitmap(), url, Modifier.size(260.dp).clip(RoundedCornerShape(16.dp)), filterQuality = FilterQuality.None)
            Text(url, style = MaterialTheme.typography.bodySmall, color = OF.TextSecondary, textAlign = TextAlign.Center, maxLines = 3, overflow = TextOverflow.Ellipsis)
            TvButton(L.t("Fermer"), onDismiss, Modifier.focusRequester(close), primary = true)
        }
        FocusOnShow(close)
    }
}

/** Fenêtre ouverte : la sélection y passe, une fois son contenu posé. */
@Composable
private fun FocusOnShow(target: FocusRequester) = LaunchedEffect(Unit) {
    delay(50)
    runCatching { target.requestFocus() }
}

internal fun qrCode(text: String): Bitmap {
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 2))
    val pixels = IntArray(matrix.width * matrix.height) { if (matrix[it % matrix.width, it / matrix.width]) 0xFF000000.toInt() else 0xFFFFFFFF.toInt() }
    return Bitmap.createBitmap(pixels, matrix.width, matrix.height, Bitmap.Config.ARGB_8888)
}

// ---------------------------------------------------------------- Blocs

private const val COLUMNS = 6
private val WIDTH = 171.dp

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
private fun LazyListScope.blocks(blocks: List<RequestBlock>, prefix: String, state: Requests.PageState, runner: ActionRunner, onRetry: () -> Unit) {
    val side = Modifier.padding(horizontal = OF.Gutter)
    blocks.forEachIndexed { index, block ->
        val key = "$prefix-$index-${block::class.simpleName}"
        when (block) {
            is RequestBlock.Search -> Unit
            is RequestBlock.Hero -> item(key = key) { Hero(block, runner) }
            is RequestBlock.Header -> item(key = key) { Header(block) }
            is RequestBlock.Cards -> if (block.grid) grid(key, block, state, runner) else item(key = key) { CardsRow(key, block, state, runner) }
            is RequestBlock.Notice -> item(key = key) { Notice(block) }
            is RequestBlock.Texts -> item(key = key) {
                Column(side.widthIn(max = 900.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    block.title?.let { Text(it, style = MaterialTheme.typography.headlineSmall) }
                    if (block.text.isNotEmpty()) Text(block.text, style = MaterialTheme.typography.bodyLarge, color = OF.TextSecondary)
                }
            }
            is RequestBlock.Buttons -> item(key = key) { Buttons(block.buttons, runner, side) }
            is RequestBlock.Form -> item(key = key) { Form(block, runner) }
            is RequestBlock.Message -> item(key = key) { Message(block, onRetry) }
            is RequestBlock.Listing -> {
                block.title?.let { title -> item(key = "$key-titre") { Text(title, style = MaterialTheme.typography.headlineSmall, modifier = side) } }
                itemsIndexed(block.entries, key = { i, e -> "$key-${e.id}-$i" }) { _, entry -> Entry(entry, runner) }
            }
        }
    }
}

private fun icon(name: String?): ImageVector? = when (name) {
    "add" -> Icons.Rounded.Add
    "playlist_add" -> Icons.Rounded.PlaylistAdd
    "check" -> Icons.Rounded.Check
    "check_circle" -> Icons.Rounded.CheckCircle
    "schedule" -> Icons.Rounded.Schedule
    "play_arrow" -> Icons.Rounded.PlayArrow
    "play_circle" -> Icons.Rounded.PlayCircle
    "notifications" -> Icons.Rounded.Notifications
    "refresh" -> Icons.Rounded.Refresh
    "block" -> Icons.Rounded.Block
    "download" -> Icons.Rounded.Download
    "error" -> Icons.Rounded.Error
    "close" -> Icons.Rounded.Close
    "info" -> Icons.Rounded.Info
    "delete" -> Icons.Rounded.Delete
    "star" -> Icons.Rounded.Star
    else -> null
}

private fun color(tone: RequestTone): Color = when (tone) {
    RequestTone.Info -> OF.Accent
    RequestTone.Success -> OF.Success
    RequestTone.Warning -> Color(0xFFFF9F0A)
    RequestTone.Danger -> Color(0xFFFF6B62)
    RequestTone.Neutral -> OF.TextSecondary
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Buttons(buttons: List<RequestButton>, runner: ActionRunner, modifier: Modifier = Modifier) {
    // On arrive toujours sur le premier bouton utilisable (le principal), pas sur le plus proche.
    val first = remember { FocusRequester() }
    val entry = buttons.indexOfFirst { !it.disabled }
    FlowRow(if (entry >= 0) modifier.focusRestorer(first).focusGroup() else modifier, horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        buttons.forEachIndexed { i, b ->
            TvButton(b.label, { runner.run(b.action) }, if (i == entry) Modifier.focusRequester(first) else Modifier, icon = icon(b.icon), primary = b.primary, enabled = !b.disabled)
        }
    }
}

@Composable
private fun Chip(badge: RequestBadge, modifier: Modifier = Modifier, onImage: Boolean = false) {
    Box(modifier.clip(RoundedCornerShape(9.dp)).background(if (onImage) Color(0xE0101012) else color(badge.tone).copy(alpha = 0.18f)).padding(horizontal = 10.dp, vertical = 4.dp)) {
        Text(badge.text, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold, color = color(badge.tone), maxLines = 1)
    }
}

@Composable
private fun Hero(b: RequestBlock.Hero, runner: ActionRunner) {
    Box(Modifier.padding(horizontal = OF.Gutter).fillMaxWidth().height(340.dp).clip(RoundedCornerShape(20.dp)).background(OF.Surface)) {
        if (b.image != null) AsyncImage(b.image, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(0f to Color(0xF0000000), 0.5f to Color(0x99000000), 0.95f to Color.Transparent)))
        Column(Modifier.align(Alignment.BottomStart).padding(32.dp).widthIn(max = 620.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(b.title, style = MaterialTheme.typography.displaySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (b.subtitle.isNotEmpty()) Text(b.subtitle, style = MaterialTheme.typography.bodyMedium, color = OF.TextSecondary, maxLines = 1)
            if (b.text.isNotEmpty()) Text(b.text, style = MaterialTheme.typography.bodyLarge, maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (b.buttons.isNotEmpty()) Buttons(b.buttons, runner, Modifier.padding(top = 6.dp))
        }
    }
}

@Composable
private fun Header(b: RequestBlock.Header) {
    Row(Modifier.padding(horizontal = OF.Gutter).padding(top = 40.dp), horizontalArrangement = Arrangement.spacedBy(32.dp), verticalAlignment = Alignment.Bottom) {
        if (b.image != null) AsyncImage(b.image, null, contentScale = ContentScale.Crop, modifier = Modifier.width(180.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(14.dp)).background(OF.SurfaceRaised))
        Column(Modifier.widthIn(max = 820.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(b.title, style = MaterialTheme.typography.displayMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (b.subtitle.isNotEmpty()) Text(b.subtitle, style = MaterialTheme.typography.bodyMedium, color = OF.TextSecondary)
            if (b.text.isNotEmpty()) Text(b.text, style = MaterialTheme.typography.bodyLarge, maxLines = 6, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun Notice(b: RequestBlock.Notice) {
    Row(
        Modifier.padding(horizontal = OF.Gutter).clip(RoundedCornerShape(12.dp)).background(color(b.tone).copy(alpha = 0.16f)).padding(horizontal = 18.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        icon(b.icon)?.let { Icon(it, null, tint = color(b.tone), modifier = Modifier.size(22.dp)) }
        Text(b.text, style = MaterialTheme.typography.bodyLarge)
    }
}

@Composable
private fun Message(b: RequestBlock.Message, onRetry: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(vertical = 90.dp, horizontal = OF.Gutter), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        b.title?.let { Text(it, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center) }
        if (b.text.isNotEmpty()) Text(b.text, style = MaterialTheme.typography.titleLarge, color = OF.TextSecondary, textAlign = TextAlign.Center)
        if (b.retry) TvButton(L.t("Réessayer"), onRetry, Modifier.padding(top = 10.dp), icon = Icons.Rounded.Refresh, primary = true)
    }
}

/** Affiche d'un titre à demander : même allure que les cartes de l'accueil, avec son état. */
@Composable
private fun Poster(card: RequestCard, place: String, width: Dp, state: Requests.PageState, runner: ActionRunner) {
    // Au retour d'une fiche, le focus revient sur l'affiche qui l'a ouverte.
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        if (state.focused == "$place|${card.key}") {
            state.focused = null
            delay(90)
            runCatching { focus.requestFocus() }
        }
    }
    Column(Modifier.width(width)) {
        Card(
            onClick = { state.focused = "$place|${card.key}"; card.action?.let { runner.run(it) } },
            modifier = Modifier.fillMaxWidth().aspectRatio(2f / 3f).focusRequester(focus),
            shape = CardDefaults.shape(RoundedCornerShape(10.dp)),
            scale = CardDefaults.scale(focusedScale = 1.08f),
            border = CardDefaults.border(focusedBorder = Border(BorderStroke(3.dp, Color.White), shape = RoundedCornerShape(10.dp))),
            colors = CardDefaults.colors(containerColor = OF.SurfaceRaised),
        ) {
            Box(Modifier.fillMaxSize()) {
                Text(card.title, style = MaterialTheme.typography.titleSmall, color = OF.TextSecondary, textAlign = TextAlign.Center, maxLines = 4, modifier = Modifier.align(Alignment.Center).padding(12.dp))
                if (card.image != null) AsyncImage(card.image, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                card.badge?.let { Chip(it, Modifier.align(Alignment.TopStart).padding(8.dp), onImage = true) }
            }
        }
        Spacer(Modifier.height(10.dp))
        Text(card.title, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (card.subtitle.isNotEmpty()) Text(card.subtitle, style = MaterialTheme.typography.bodySmall, color = OF.TextTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun CardsRow(place: String, b: RequestBlock.Cards, state: Requests.PageState, runner: ActionRunner) {
    val gutterPx = with(LocalDensity.current) { OF.Gutter.toPx() }
    val spec = remember(gutterPx) { PivotSpec(0f, gutterPx) }
    val list = rememberLazyListState()
    Column {
        b.title?.let { Text(it, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(start = OF.Gutter, bottom = 14.dp)) }
        CompositionLocalProvider(LocalBringIntoViewSpec provides spec) {
            LazyRow(
                state = list, modifier = Modifier.focusRestorer(), contentPadding = PaddingValues(horizontal = OF.Gutter, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                itemsIndexed(b.cards, key = { i, c -> "${c.key}-$i" }) { _, card -> Poster(card, place, CardStyle.Poster.width, state, runner) }
                b.more?.let { more ->
                    item(key = "suite") {
                        Card(
                            onClick = { runner.run(RequestAction.Open(more)) },
                            modifier = Modifier.width(CardStyle.Poster.width).aspectRatio(2f / 3f),
                            shape = CardDefaults.shape(RoundedCornerShape(10.dp)), scale = CardDefaults.scale(focusedScale = 1.08f),
                            border = CardDefaults.border(focusedBorder = Border(BorderStroke(3.dp, Color.White), shape = RoundedCornerShape(10.dp))),
                            colors = CardDefaults.colors(containerColor = OF.SurfaceRaised),
                        ) {
                            Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                                Icon(Icons.Rounded.ArrowForward, null, modifier = Modifier.size(30.dp))
                                Text(L.t("Tout voir"), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 10.dp))
                            }
                        }
                    }
                }
            }
        }
    }
}

/** Grille sans fin : la suite se charge en approchant des dernières lignes. */
private fun LazyListScope.grid(key: String, b: RequestBlock.Cards, state: Requests.PageState, runner: ActionRunner) {
    b.title?.let { title -> item(key = "$key-titre") { Text(title, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = OF.Gutter)) } }
    val known = b.more?.let { state.gridOf(it) }
    val cards = (b.cards + known?.cards.orEmpty()).distinctBy { it.key }
    val rows = cards.chunked(COLUMNS)
    itemsIndexed(rows, key = { i, _ -> "$key-$i" }) { i, row ->
        Row(Modifier.padding(horizontal = OF.Gutter).focusRestorer().focusGroup(), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
            for (card in row) androidx.compose.runtime.key(card.key) { Poster(card, key, WIDTH, state, runner) }
        }
        if (known != null && i >= rows.size - 3) LaunchedEffect(known.more, rows.size) { known.load() }
    }
    if (known?.failed == true) item(key = "$key-suite") {
        val scope = rememberCoroutineScope()
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { TvButton(L.t("Réessayer"), { scope.launch { known.load(retry = true) } }, icon = Icons.Rounded.Refresh) }
    }
}

/** Suite d'une grille, gardée avec sa page. */
@Stable
private class GridMore(private val state: Requests.PageState, private val first: String) {
    var cards by mutableStateOf(state.grids[first]?.first.orEmpty())
        private set
    var more by mutableStateOf(if (first in state.grids) state.grids[first]?.second else first)
        private set
    var failed by mutableStateOf(false)
        private set
    private var loading = false

    suspend fun load(retry: Boolean = false) {
        val page = more ?: return
        if (loading || (failed && !retry)) return
        loading = true
        try {
            val next = (Requests.api ?: return).page(page).blocks.filterIsInstance<RequestBlock.Cards>().firstOrNull()
            val fresh = next?.cards.orEmpty().filter { c -> cards.none { it.key == c.key } }
            // Rien de neuf : inutile d'insister.
            more = next?.more?.takeIf { it != page && fresh.isNotEmpty() }
            cards = cards + fresh
            failed = false
            state.grids[first] = cards to more
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            AppLog.w("requests", "Suite « $page » : ${e.message}")
            failed = true
        } finally {
            loading = false
        }
    }
}

private val gridStates = java.util.WeakHashMap<Requests.PageState, MutableMap<String, GridMore>>()
private fun Requests.PageState.gridOf(first: String): GridMore = gridStates.getOrPut(this) { mutableMapOf() }.getOrPut(first) { GridMore(this, first) }

/** Une demande : état, étapes, avancement et boutons. */
@Composable
private fun Entry(e: RequestEntry, runner: ActionRunner) {
    // Sans bouton, la ligne prend quand même le focus : sinon on ne pourrait pas descendre jusqu'à elle.
    val shape = RoundedCornerShape(16.dp)
    val body: @Composable () -> Unit = {
        Row(Modifier.fillMaxWidth().alpha(if (e.dimmed) 0.6f else 1f).padding(16.dp), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
            Box(Modifier.width(84.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(8.dp)).background(OF.SurfaceHigh)) {
                if (e.image != null) AsyncImage(e.image, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            }
            Column(Modifier.weight(1f).align(Alignment.CenterVertically), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    Text(e.title, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    e.badge?.let { Chip(it) }
                }
                if (e.subtitle.isNotEmpty()) Text(e.subtitle, style = MaterialTheme.typography.bodySmall, color = OF.TextSecondary)
                if (e.text.isNotEmpty()) Text(e.text, style = MaterialTheme.typography.bodyMedium)
                if (e.steps.isNotEmpty()) Steps(e)
                e.percent?.let { percent ->
                    ProgressLine(percent / 100.0, Modifier.padding(top = 8.dp))
                    Text(listOf(L.f("{0} %", percent), e.progressText).filter { it.isNotEmpty() }.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = OF.TextSecondary)
                }
                if (e.buttons.isNotEmpty()) Buttons(e.buttons, runner, Modifier.padding(top = 10.dp))
            }
        }
    }
    val outer = Modifier.padding(horizontal = OF.Gutter).widthIn(max = 1040.dp).fillMaxWidth()
    if (e.buttons.isNotEmpty()) Box(outer.clip(shape).background(OF.Surface)) { body() }
    else Card(
        onClick = {}, modifier = outer, shape = CardDefaults.shape(shape), scale = CardDefaults.scale(focusedScale = 1.01f),
        border = CardDefaults.border(focusedBorder = Border(BorderStroke(2.dp, Color.White), shape = shape)), colors = CardDefaults.colors(containerColor = OF.Surface),
    ) { body() }
}

@Composable
private fun Steps(e: RequestEntry) {
    val now = e.currentStep.coerceIn(0, e.steps.size - 1)
    Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        e.steps.forEachIndexed { i, label ->
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Box(Modifier.fillMaxWidth().height(4.dp).clip(CircleShape).background(if (i <= now) OF.Accent else Color(0x26FFFFFF)))
                Text(label, style = MaterialTheme.typography.labelSmall, color = if (i == now) OF.TextPrimary else OF.TextTertiary, fontWeight = if (i == now) FontWeight.Bold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

// ---------------------------------------------------------------- Formulaire

/** Formulaire décrit par le greffon : l'appli tient les réponses, le greffon décide des questions. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Form(form: RequestBlock.Form, runner: ActionRunner) {
    val identity = form.submit.action
    var open by remember(identity) { mutableStateOf(form.collapsed == null) }
    var answers by remember(identity, form.fields) { mutableStateOf(RequestAnswers(form.fields)) }
    val found = remember(identity) { mutableStateMapOf<String, List<RequestOption>>() }
    val loading = remember(identity) { mutableStateMapOf<String, Boolean>() }
    val jobs = remember(identity) { mutableMapOf<String, Job>() }
    var menu by remember(identity) { mutableStateOf<RequestField?>(null) }
    val scope = rememberCoroutineScope()

    fun options(f: RequestField) = found[f.id] ?: f.options

    /** Options calculées par le serveur ; pendant ce temps, on peut déjà envoyer. */
    fun ask(f: RequestField, wait: Long) {
        val source = f.source ?: return
        jobs[f.id]?.cancel()
        loading[f.id] = true
        jobs[f.id] = scope.launch {
            delay(wait)
            val fresh = try {
                Requests.api?.options(source, answers.toJson()).orEmpty()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // Sans les sources, on peut quand même demander : les options d'origine restent.
                AppLog.d("requests", "Options « ${f.id} » : ${e.message}")
                emptyList()
            }
            if (fresh.isEmpty()) found.remove(f.id) else found[f.id] = fresh
            loading.remove(f.id)
            val now = options(f)
            if (f.kind == RequestField.Kind.Choice && now.none { it.value == answers.one(f.id) }) answers = answers.with(f.id, now.firstOrNull()?.value ?: "")
        }
    }

    fun changed(field: RequestField) {
        for (f in form.fields) if (field.id in f.dependsOn) ask(f, 700)
    }

    LaunchedEffect(identity, open) { if (open) form.fields.forEach { ask(it, 0) } }

    if (!open) {
        TvButton(form.collapsed ?: "", { open = true }, Modifier.padding(horizontal = OF.Gutter), icon = Icons.Rounded.Add)
        return
    }
    Column(
        Modifier.padding(horizontal = OF.Gutter).widthIn(max = 1000.dp).fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Color(0xE6121214)).padding(26.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        if (form.title != null || form.text != null) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            form.title?.let { Text(it, style = MaterialTheme.typography.headlineSmall) }
            form.text?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = OF.TextSecondary) }
        }
        for (f in form.fields.filter(answers::visible)) androidx.compose.runtime.key(f.id) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (f.label.isNotEmpty()) Text(f.label, style = MaterialTheme.typography.titleMedium)
                when {
                    f.kind == RequestField.Kind.Text -> TvTextField(answers.one(f.id), { v -> answers = answers.with(f.id, if (f.max > 0) v.take(f.max) else v) }, "")
                    f.menu && f.kind == RequestField.Kind.Choice -> {
                        val now = options(f).firstOrNull { it.value == answers.one(f.id) }
                        TvButton(listOfNotNull(now?.label ?: "—", now?.hint).joinToString("  ·  "), { menu = f }, icon = Icons.Rounded.ExpandMore)
                    }
                    else -> FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        val many = f.kind == RequestField.Kind.Multi
                        for (o in options(f)) {
                            val on = answers.has(f.id, o.value)
                            Choice(o, on, many) {
                                if (many || !on) {
                                    answers = if (many) answers.toggled(f.id, o.value) else answers.with(f.id, o.value)
                                    changed(f)
                                }
                            }
                        }
                    }
                }
                val note = if (f.id in loading) f.loading else if (f.kind == RequestField.Kind.Choice) options(f).firstOrNull { it.value == answers.one(f.id) }?.help else null
                note?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = OF.TextSecondary) }
            }
        }
        form.help?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = OF.TextSecondary) }
        TvButton(form.submit.label, { runner.run(form.submit.action, answers.toJson()) }, icon = icon(form.submit.icon), primary = true, enabled = !form.submit.disabled)
    }

    menu?.let { f ->
        val first = remember { FocusRequester() }
        TvDialog(f.label, { menu = null }) {
            LazyColumn(Modifier.heightIn(max = 440.dp)) {
                itemsIndexed(options(f).filter { !it.disabled }, key = { _, o -> o.value }) { i, o ->
                    val on = o.value == answers.one(f.id)
                    MenuRow(o.label, {
                        menu = null
                        if (!on) {
                            answers = answers.with(f.id, o.value)
                            changed(f)
                        }
                    }, if (on || (i == 0 && options(f).none { it.value == answers.one(f.id) })) Modifier.focusRequester(first) else Modifier,
                        supporting = o.hint, selected = on, trailing = if (on) { { Icon(Icons.Rounded.Check, null) } } else null)
                }
            }
            FocusOnShow(first)
        }
    }
}

/** Réponse à cocher : une seule, ou plusieurs. */
@Composable
private fun Choice(option: RequestOption, selected: Boolean, many: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    var focused by remember { mutableStateOf(false) }
    androidx.tv.material3.Surface(
        onClick = onClick,
        enabled = !option.disabled,
        modifier = Modifier.onFocusChanged { focused = it.isFocused }.alpha(if (option.disabled) 0.45f else 1f),
        shape = androidx.tv.material3.ClickableSurfaceDefaults.shape(shape),
        scale = androidx.tv.material3.ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
        colors = androidx.tv.material3.ClickableSurfaceDefaults.colors(
            containerColor = if (selected) OF.Accent.copy(alpha = 0.22f) else OF.SurfaceRaised, contentColor = OF.TextPrimary,
            focusedContainerColor = Color.White, focusedContentColor = Color.Black, disabledContainerColor = OF.SurfaceRaised, disabledContentColor = OF.TextSecondary,
        ),
    ) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(
                if (many) (if (selected) Icons.Rounded.CheckBox else Icons.Rounded.CheckBoxOutlineBlank) else if (selected) Icons.Rounded.RadioButtonChecked else Icons.Rounded.RadioButtonUnchecked,
                null, Modifier.size(20.dp), tint = if (focused) Color.Black else if (selected) OF.Accent else OF.TextTertiary,
            )
            Text(option.label, style = MaterialTheme.typography.titleSmall)
            option.hint?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = if (focused) Color(0xB3000000) else OF.TextSecondary) }
        }
    }
}
