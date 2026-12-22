package app.optifin.tv.player

import app.optifin.tv.core.L
import android.content.Context
import app.optifin.tv.AppServices
import app.optifin.tv.PartyStart
import app.optifin.tv.WatchParty
import app.optifin.tv.core.syncplay.GroupState
import app.optifin.tv.core.syncplay.SyncCommandKind
import app.optifin.tv.core.syncplay.SyncPlayPlayback
import app.optifin.tv.core.syncplay.SyncRequests
import app.optifin.tv.core.syncplay.SyncTarget
import app.optifin.tv.core.AppLog
import app.optifin.tv.core.api.userMessage
import app.optifin.tv.core.media.MediaItem
import app.optifin.tv.core.playback.Delivery
import app.optifin.tv.core.playback.EngineDecision
import app.optifin.tv.core.playback.EngineKind
import app.optifin.tv.core.playback.EngineSelection
import app.optifin.tv.core.playback.EngineSelector
import app.optifin.tv.core.playback.MediaSegment
import app.optifin.tv.core.playback.MediaTrack
import app.optifin.tv.core.playback.PlayMethod
import app.optifin.tv.core.playback.PlaybackExtras
import app.optifin.tv.core.playback.PlaybackPlan
import app.optifin.tv.core.playback.PlaybackService
import app.optifin.tv.core.playback.SelectionRequest
import app.optifin.tv.core.playback.TrackType
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

enum class PlayerPhase { Preparing, Playing, Error, Closed }

data class PlayerUiState(
    val phase: PlayerPhase = PlayerPhase.Preparing,
    val item: MediaItem? = null,
    val plan: PlaybackPlan? = null,
    val decision: EngineDecision? = null,
    val selection: EngineSelection? = null,
    val engine: PlaybackEngine? = null,
    val extras: PlaybackExtras = PlaybackExtras.Empty,
    val error: String? = null,
    val technicalError: String? = null,
    val notice: String? = null,
    val segment: MediaSegment? = null,
    val upNext: Boolean = false,
    val subtitleDelayMs: Long = 0,
    val audioDelayMs: Long = 0,
    val fit: VideoFit = VideoFit.Fit,
    val party: String? = null,
)

/**
 * Orchestration d'une lecture, indépendante du moteur : décision de l'EngineSelector, bascule
 * automatique si le moteur échoue avant la première image (autre moteur, puis transcodage),
 * rapports au serveur, pistes, segments, épisode suivant.
 */
class PlayerController(
    private val context: Context,
    val itemId: String,
    private val fromStart: Boolean,
    private val partyMode: Boolean = false,
    private val startAtMs: Long? = null,
    private val mediaSourceId: String? = null,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _state = MutableStateFlow(PlayerUiState())
    val state: StateFlow<PlayerUiState> = _state
    private val failures = mutableListOf<String>()
    private var chain: List<EngineDecision> = emptyList()
    /** Routes (moteur + mode) déjà en échec : jamais reprises pendant cette lecture. */
    private val failedRoutes = mutableListOf<EngineDecision>()
    /** Une seule opération de moteur à la fois (démarrage, repli, piste, reprise). */
    private val engineLock = Mutex()
    private var launchId = 0
    private val cuts = CutDetector()
    private val seeks = SeekAccumulator()
    /** Dernière position connue, gardée quand le moteur est rouvert. */
    private var lastPosition = 0L
    private var partyReady = false
    private var rate = 1f
    private var startMs = 0L
    private var reported = false
    private var lastReport = 0L
    private var lastPaused: Boolean? = null
    private var skipped = mutableSetOf<MediaSegment>()
    private var upNextDismissed = false
    private var startupJob: Job? = null
    private var tickJob: Job? = null
    private var reportJob: Job? = null
    private var closed = false
    private val started = System.currentTimeMillis()

    // ------------------------------------------------------------ Soirée
    private var party: PartyStart? = null
    private var sync: SyncPlayPlayback? = null
    private var awaitedSeek: Long? = null
    private var stoppedByParty = false

    /** Moteur vu par la synchronisation de soirée. */
    private val syncTarget = object : SyncTarget {
        override val positionMs: Long get() = engine?.state?.value?.positionMs ?: 0
        override val paused: Boolean get() = engine?.state?.value?.playing != true
        override fun play() { engine?.play() }
        override fun pause() { engine?.pause() }
        override fun seek(positionMs: Long) { engine?.seek(positionMs) }
        override fun setSpeed(speed: Float) { engine?.setRate(speed) }
    }

    private val syncRequests = object : SyncRequests {
        private val c get() = WatchParty.syncClient
        override suspend fun ready(positionMs: Long, isPlaying: Boolean, playlistItemId: String) { c?.ready(positionMs, isPlaying, playlistItemId) }
        override suspend fun buffering(positionMs: Long, isPlaying: Boolean, playlistItemId: String) { c?.buffering(positionMs, isPlaying, playlistItemId) }
        override suspend fun pause() { c?.pause() }
        override suspend fun unpause() { c?.unpause() }
        override suspend fun seek(positionMs: Long) { c?.seek(positionMs) }
    }

    /** Lecture lancée par une soirée : synchronisation avec le groupe. */
    private fun setupParty() {
        if (partyReady) return // « Réessayer » : les abonnements au groupe sont déjà en place
        partyReady = true
        scope.launch { WatchParty.remoteCommands.collect(::applyRemote) }
        val start = if (partyMode) WatchParty.partyFor(itemId) else null
        val client = WatchParty.syncClient
        if (start == null || client == null) return
        party = start
        sync = SyncPlayPlayback(syncTarget, syncRequests, client.time, start.playlistItemId, scope)
        scope.launch {
            WatchParty.commands.collect { command ->
                val s = sync ?: return@collect
                if (command.kind == SyncCommandKind.Stop) {
                    if (command.playlistItemId.replace("0", "").isNotEmpty()) {
                        stoppedByParty = true
                        onFinished?.invoke()
                    }
                    return@collect
                }
                if (command.kind == SyncCommandKind.Seek && command.playlistItemId == s.playlistItemId) awaitedSeek = command.positionMs
                s.apply(command)
                updatePartyBadge()
            }
        }
        scope.launch {
            WatchParty.states.collect {
                sync?.onGroupState(it)
                updatePartyBadge()
            }
        }
        scope.launch { WatchParty.group.collect { updatePartyBadge() } }
    }

    /** Ordre d'un autre appareil (« Lire sur… ») ; en soirée, c'est le groupe qui décide. */
    private fun applyRemote(remote: app.optifin.tv.core.syncplay.RemoteCommand) {
        val e = engine
        if (sync != null || e == null) return
        AppLog.i("remote", "Commande reçue : ${remote.command}")
        when (remote.command) {
            "Pause" -> e.pause()
            "Unpause" -> e.play()
            "PlayPause" -> togglePlay()
            "Stop" -> onFinished?.invoke()
            "Seek" -> remote.seekMs?.let { seekTo(it) }
            "NextTrack" -> playNext()
        }
    }

    private fun updatePartyBadge() {
        val s = sync ?: return
        val group = WatchParty.group.value
        val count = group?.participants?.size ?: 0
        _state.value = _state.value.copy(
            party = when {
                group == null -> null
                s.waiting && group.state == GroupState.Waiting -> L.f("{0} · en attente des autres…", group.name)
                else -> L.f(if (count > 1) "{0} · {1} participants" else "{0} · {1} participant", group.name, count)
            },
        )
    }

    /** Lecture de l'épisode suivant demandée (écran : navigation). */
    var onPlayNext: ((String) -> Unit)? = null

    /** Fin de lecture (écran : retour). */
    var onFinished: (() -> Unit)? = null

    val engine: PlaybackEngine? get() = _state.value.engine

    fun start() {
        scope.launch { engineLock.withLock { prepare() } }
    }

    private fun mark(step: String) = AppLog.i("player", "Démarrage +${System.currentTimeMillis() - started} ms : $step")

    private suspend fun prepare(resumeAt: Long? = null) {
        val media = AppServices.media ?: return
        val playback = AppServices.playback ?: return
        try {
            val item = media.item(itemId)
            _state.value = _state.value.copy(item = item)
            setupParty()
            startMs = resumeAt ?: party?.startMs ?: startAtMs ?: if (fromStart) 0 else item.resumeMs
            val settings = AppServices.settings.value
            val caps = AppServices.capabilities
            // Sonde : profil mpv (tout en lecture directe) pour connaître la source réelle.
            val probe = playback.prepare(itemId, startMs, EngineDecision(EngineKind.Mpv, Delivery.DirectPlay, reason = "sonde"), caps, settings.effectiveMaxBitrate, mediaSourceId = mediaSourceId)
            val (audio, subtitle) = PlaybackService.preferredTracks(probe, settings)
            val selection = EngineSelector.select(SelectionRequest(
                source = probe.source, device = caps, audioIndex = audio, subtitleIndex = subtitle,
                maxBitrate = settings.effectiveMaxBitrate, preference = settings.enginePreference, imageSubtitles = settings.imageSubtitles,
            ))
            selection.trace.forEach { AppLog.i("selector", it) }
            chain = selection.chain
            failedRoutes.clear()
            _state.value = _state.value.copy(selection = selection)
            mark("fiche et plan prêts (${selection.primary.label})")
            scope.launch {
                val extras = playback.extras(item, media, probe.mediaSourceId)
                _state.value = _state.value.copy(extras = extras)
                AppLog.i("extras", "${extras.chapters.size} chapitres, trickplay ${if (extras.trickplay != null) "présent" else "absent"}, ${extras.segments.size} segments")
            }
            launch(chain[0], audio, subtitle, probe)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            fail(e.userMessage(), e.message)
        }
    }

    /** Lance une décision : plan (réutilise la sonde si même profil), moteur, ouverture. */
    private suspend fun launch(decision: EngineDecision, audio: Int?, subtitle: Int?, probe: PlaybackPlan? = null) {
        val playback = AppServices.playback ?: return
        val settings = AppServices.settings.value
        val plan = if (probe != null && decision.engine == EngineKind.Mpv && decision.delivery == Delivery.DirectPlay &&
            probe.audioIndex == audio && probe.subtitleIndex == subtitle) {
            probe
        } else {
            playback.prepare(itemId, startMs, decision, AppServices.capabilities, settings.effectiveMaxBitrate, audio, subtitle, mediaSourceId ?: probe?.mediaSourceId ?: _state.value.plan?.mediaSourceId)
        }
        AppLog.i("player", "« ${_state.value.item?.name} » → ${decision.label}${if (failedRoutes.isNotEmpty()) " (repli n° ${failedRoutes.size})" else ""} : ${decision.reason}\n" +
            "  serveur : ${plan.method.label}, conteneur ${plan.container ?: "?"}, vidéo ${plan.videoCodec ?: "?"}, " +
            "débit ${plan.bitrate?.let { "%.1f Mb/s".format(it / 1e6) } ?: "?"}\n" +
            "  audio : ${plan.currentAudio?.label ?: "—"}, sous-titres : ${plan.currentSubtitle?.label ?: "aucun"}")
        // Ancien transcodage arrêté tout de suite : il occuperait le serveur pour rien.
        _state.value.plan?.takeIf { it.method == PlayMethod.Transcode && it.playSessionId != plan.playSessionId }
            ?.let { old -> AppServices.scope.launch { playback.stopEncoding(old) } }
        launchId++
        startupJob?.cancel()
        tickJob?.cancel()
        lastPosition = startMs
        val previous = _state.value.engine
        val engine = if (previous != null && previous.name == engineName(decision.engine)) previous else {
            if (previous != null) {
                _state.value = _state.value.copy(engine = null)
                previous.release()
                delay(300)
            } // décodeur rendu au système (une seule instance 4K sur bien des TV)
            if (decision.engine == EngineKind.Native) ExoEngine(context) else MpvEngine(context)
        }
        engine.setSubtitleStyle(SubtitleStyle(settings.subtitleScale, settings.subtitleBackground))
        engine.setFit(_state.value.fit)
        _state.value = _state.value.copy(engine = engine, plan = plan, decision = decision, phase = PlayerPhase.Playing, error = null)
        engine.open(mediaFor(plan, startMs))
        if (_state.value.subtitleDelayMs != 0L) engine.setSubtitleDelay(_state.value.subtitleDelayMs)
        if (rate != 1f) engine.setRate(rate)
        if (_state.value.audioDelayMs != 0L) engine.setAudioDelay(_state.value.audioDelayMs)
        mark("moteur ${engine.name} prêt")
        watchStartup(engine)
        startTicks()
    }

    private fun engineName(kind: EngineKind) = if (kind == EngineKind.Native) L.t("Natif") else "mpv"

    /** Média à ouvrir : pistes intégrées par rang, sous-titres texte externes servis par Jellyfin. */
    private fun mediaFor(plan: PlaybackPlan, start: Long): EngineMedia {
        val external = plan.subtitleTracks.filter { (it.isExternal || it.deliveryMethod == "External") && it.isTextBased && it.deliveryUrl != null }
            .map { ExternalSubtitle("ext${it.index}", it.deliveryUrl!!, it.codec, it.language, it.label) }
        val sub = plan.currentSubtitle
        val audio = plan.currentAudio?.let(plan::embeddedOrdinal)
        return EngineMedia(
            url = plan.streamUrl,
            startMs = start,
            authorization = AppServices.client?.authorizationHeader ?: "",
            userAgent = "OptiFin TV/${AppServices.version}",
            audioOrdinal = if (plan.method == PlayMethod.DirectPlay) audio else null,
            subtitleOrdinal = sub?.let(plan::embeddedOrdinal),
            externalSubtitles = external,
            selectedExternal = sub?.let { s -> external.firstOrNull { it.id == "ext${s.index}" }?.id },
            hls = plan.streamUrl.contains(".m3u8"),
        )
    }

    /** Pas d'image dans le délai, ou erreur avant la première image : repli suivant. */
    private fun watchStartup(engine: PlaybackEngine) {
        val id = launchId
        startupJob = scope.launch {
            val deadline = System.currentTimeMillis() + 25_000
            while (isActive && System.currentTimeMillis() < deadline) {
                val s = engine.state.value
                if (s.ready) {
                    mark("première image")
                    onFirstFrame()
                    return@launch
                }
                if (s.error != null) {
                    startupFailed(id, s.error)
                    return@launch
                }
                delay(100)
            }
            if (isActive) startupFailed(id, "aucune image après 25 s")
        }
    }

    private fun startupFailed(id: Int, message: String) {
        scope.launch { engineLock.withLock { if (id == launchId) startupFailure(message) } }
    }

    private suspend fun startupFailure(message: String) {
        val decision = _state.value.decision ?: return
        failures += "${decision.label} : $message"
        AppLog.w("player", "Échec au démarrage — ${decision.label} : $message")
        failedRoutes += decision
        val next = chain.firstOrNull { d -> failedRoutes.none(d::sameRoute) }
        if (next == null) {
            fail(L.t("Le lecteur n’a pas pu lire ce fichier."), failures.joinToString("\n"))
            return
        }
        AppLog.i("player", "Bascule automatique → ${next.label} (${next.reason})")
        _state.value = _state.value.copy(notice = L.f("Bascule vers {0}…", next.label))
        val plan = _state.value.plan
        try {
            launch(next, plan?.audioIndex, plan?.subtitleIndex)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            fail(e.userMessage(), e.message)
        }
    }

    private fun onFirstFrame() {
        _state.value = _state.value.copy(notice = null)
        // Soirée : en pause à la position du groupe, « prêt » ; le serveur relance tout le monde.
        sync?.let { s ->
            engine?.pause()
            s.loaded(party?.isPlaying == true)
        }
        val plan = _state.value.plan ?: return
        if (!reported) {
            reported = true
            scope.launch { AppServices.playback?.reportStart(plan, startMs) }
        }
    }

    /** Coupure en cours de lecture : même flux rouvert là où il s'est arrêté, en insistant un peu. */
    private fun recover(why: String) {
        val id = launchId
        val position = lastPosition
        cuts.recovering(position)
        AppLog.w("player", "Lecture coupée à ${position / 1000} s ($why) : reprise")
        _state.value = _state.value.copy(notice = L.t("Connexion perdue. Reprise de la lecture…"))
        scope.launch {
            engineLock.withLock {
                if (id != launchId) return@withLock
                val decision = _state.value.decision ?: return@withLock
                val plan = _state.value.plan
                var wait = 1_000L
                while (true) {
                    try {
                        startMs = position
                        launch(decision, plan?.audioIndex, plan?.subtitleIndex)
                        return@withLock
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        if (wait > 8_000) {
                            fail(e.userMessage(), e.message)
                            return@withLock
                        }
                        delay(wait)
                        wait *= 2
                    }
                }
            }
        }
    }

    /** Erreur du moteur après la première image. */
    private fun playbackError(message: String) {
        if (cuts.canRecover(lastPosition)) recover(message)
        else {
            // Déjà repris au même endroit : ce moteur bute sur ce passage, on essaie le suivant.
            startMs = lastPosition
            startupFailed(launchId, message)
        }
    }

    private fun fail(message: String, technical: String?) {
        tickJob?.cancel()
        engine?.pause()
        AppLog.e("player", "Lecture impossible : $message${technical?.let { "\n$it" } ?: ""}")
        _state.value = _state.value.copy(phase = PlayerPhase.Error, error = message, technicalError = technical)
    }

    /** Boucle : position, rapports (10 s, pause), segments, épisode suivant, fin. */
    private fun startTicks() {
        tickJob?.cancel()
        tickJob = scope.launch {
            while (isActive) {
                val engine = _state.value.engine ?: break
                engine.poll()
                val s = engine.state.value
                val plan = _state.value.plan
                if (s.ready && s.positionMs > 0) lastPosition = s.positionMs
                if (s.ready && s.error != null) {
                    playbackError(s.error)
                    break
                }
                sync?.let { sp ->
                    sp.onBuffering(s.buffering && s.ready)
                    val target = awaitedSeek
                    if (target != null && !s.buffering && kotlin.math.abs(s.positionMs - target) < 1500) {
                        awaitedSeek = null
                        sp.onSeekCompleted()
                    }
                    sp.tick()
                }
                if (s.ready && plan != null) {
                    val now = System.currentTimeMillis()
                    val paused = !s.playing
                    // À part : un serveur lent ne doit figer ni la barre de lecture ni la soirée.
                    if ((paused != lastPaused || now - lastReport > 10_000) && reportJob?.isActive != true) {
                        lastPaused = paused
                        lastReport = now
                        reportJob = scope.launch { AppServices.playback?.reportProgress(plan, s.positionMs, paused) }
                    }
                    updateSegments(s.positionMs, s.durationMs)
                }
                if (s.ended && s.ready) {
                    if (cuts.isCut(lastPosition, s.durationMs)) recover("flux terminé trop tôt") else onEnded()
                    break
                }
                delay(250)
            }
        }
    }

    private fun updateSegments(position: Long, duration: Long) {
        val extras = _state.value.extras
        val segment = extras.skippableAt(position)?.takeIf { it !in skipped }
        if (segment != null && sync == null && AppServices.settings.value.autoSkipSegments) {
            skipped += segment
            engine?.seek(segment.endMs)
            AppServices.notice("${segment.type.skipLabel.removePrefix(if (L.isEnglish) "Skip " else "Passer ").replaceFirstChar { it.uppercase() }} ${if (L.isEnglish) "skipped" else "passé"}")
            return
        }
        val upNextAt = extras.upNextAt(duration)
        val upNext = !upNextDismissed && upNextAt != null && position >= upNextAt
        if (segment != _state.value.segment || upNext != _state.value.upNext) _state.value = _state.value.copy(segment = segment, upNext = upNext)
    }

    private fun onEnded() {
        val next = _state.value.extras.nextEpisode
        if (next != null && AppServices.settings.value.autoPlayNext && !upNextDismissed) playNext() else onFinished?.invoke()
    }

    // ------------------------------------------------------------ Commandes

    fun togglePlay() {
        val e = engine ?: return
        // En soirée : demande au groupe (appliquée chez tous en même temps).
        sync?.let { s ->
            scope.launch { runCatching { s.requestTogglePlay() } }
            return
        }
        if (e.state.value.playing) e.pause() else e.play()
    }

    /** Touches « Lecture » et « Pause » séparées de certaines télécommandes. */
    fun setPlaying(playing: Boolean) {
        if (engine?.state?.value?.playing != playing) togglePlay()
    }

    fun seekBy(deltaMs: Long) {
        val e = engine ?: return
        val s = e.state.value
        seekTo(seeks.next(s.positionMs, deltaMs, s.durationMs))
    }

    fun seekTo(positionMs: Long) {
        seeks.remember(positionMs)
        sync?.let { s ->
            scope.launch { runCatching { s.requestSeek(positionMs.coerceAtLeast(0)) } }
            return
        }
        engine?.seek(positionMs)
    }

    fun skipSegment() {
        val segment = _state.value.segment ?: return
        skipped += segment
        seekTo(segment.endMs)
        _state.value = _state.value.copy(segment = null)
    }

    fun dismissUpNext() {
        upNextDismissed = true
        _state.value = _state.value.copy(upNext = false)
    }

    fun playNext() {
        val next = _state.value.extras.nextEpisode ?: return
        onPlayNext?.invoke(next.id)
    }

    fun setRate(rate: Float) {
        this.rate = rate
        engine?.setRate(rate)
    }

    fun setFit(fit: VideoFit) {
        engine?.setFit(fit)
        _state.value = _state.value.copy(fit = fit)
    }

    fun setSubtitleDelay(ms: Long) {
        engine?.setSubtitleDelay(ms)
        _state.value = _state.value.copy(subtitleDelayMs = ms)
    }

    fun setAudioDelay(ms: Long) {
        engine?.setAudioDelay(ms)
        _state.value = _state.value.copy(audioDelayMs = ms)
    }

    fun applySubtitleStyle() {
        val s = AppServices.settings.value
        engine?.setSubtitleStyle(SubtitleStyle(s.subtitleScale, s.subtitleBackground))
    }

    /**
     * Changement de piste : lecture directe → changement local par le moteur ; sinon nouveau plan
     * du serveur à la position courante (transcodage avec la nouvelle piste). Tout est lu dans le
     * verrou : deux changements rapprochés s'ajoutent au lieu de s'annuler.
     */
    fun selectTrack(type: TrackType, track: MediaTrack?) = exclusive {
        val plan = _state.value.plan ?: return@exclusive
        val engine = engine ?: return@exclusive
        val audio = if (type == TrackType.Audio) track?.index else plan.audioIndex
        val subtitle = if (type == TrackType.Subtitle) track?.index else plan.subtitleIndex
        val local = when {
            type == TrackType.Subtitle && track == null -> true
            plan.method != PlayMethod.DirectPlay -> track?.let { it.type == TrackType.Subtitle && it.isTextBased && it.deliveryUrl != null } == true
            else -> track == null || plan.embeddedOrdinal(track) != null || (track.isTextBased && track.deliveryUrl != null)
        }
        if (local) {
            if (type == TrackType.Audio) engine.selectAudio(track?.let(plan::embeddedOrdinal))
            else engine.selectSubtitle(track?.let(plan::embeddedOrdinal), track?.takeIf { plan.embeddedOrdinal(it) == null }?.let { "ext${it.index}" })
            _state.value = _state.value.copy(plan = plan.copy(audioIndex = audio, subtitleIndex = subtitle))
            return@exclusive
        }
        val decision = _state.value.decision ?: return@exclusive
        startMs = currentPosition()
        _state.value = _state.value.copy(notice = L.t("Changement de piste…"))
        launch(decision, audio, subtitle)
    }

    private fun currentPosition(): Long = engine?.state?.value?.takeIf { it.ready }?.positionMs ?: lastPosition

    /** Action sur le moteur, après celles en cours ; un échec garde la lecture et l'annonce. */
    private fun exclusive(action: suspend () -> Unit) {
        scope.launch {
            engineLock.withLock {
                try {
                    action()
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    _state.value = _state.value.copy(notice = null)
                    AppServices.notice(e.userMessage())
                }
            }
        }
    }

    /** Moteur imposé pour cette lecture (menu Réglages du lecteur). */
    fun switchEngine(kind: EngineKind) = exclusive {
        val plan = _state.value.plan ?: return@exclusive
        startMs = currentPosition()
        val decision = EngineDecision(kind, Delivery.DirectPlay, reason = "choisi pendant la lecture")
        failedRoutes.removeAll(decision::sameRoute)
        _state.value = _state.value.copy(notice = L.f("Bascule vers {0}…", kind.label))
        launch(decision, plan.audioIndex, plan.subtitleIndex)
    }

    /** Sous-titre téléchargé sur le serveur : nouveau plan (nouvelle piste sélectionnée), même position. */
    fun reloadAfterSubtitleDownload() = exclusive {
        val plan = _state.value.plan ?: return@exclusive
        val decision = _state.value.decision ?: return@exclusive
        startMs = currentPosition()
        val settings = AppServices.settings.value
        val fresh = AppServices.playback?.prepare(itemId, startMs, decision, AppServices.capabilities, settings.effectiveMaxBitrate, plan.audioIndex, null, mediaSourceId ?: plan.mediaSourceId) ?: return@exclusive
        val newest = fresh.subtitleTracks.maxByOrNull { it.index }
        launch(decision, plan.audioIndex, newest?.index)
    }

    /** « Réessayer » : tout repart de zéro, à la position atteinte. */
    fun retry() {
        if (closed) return
        val id = ++launchId
        startupJob?.cancel()
        tickJob?.cancel()
        scope.launch {
            engineLock.withLock {
                if (id != launchId || closed) return@withLock
                val old = _state.value
                val resumeAt = lastPosition.takeIf { it > 0 }
                old.plan?.takeIf { reported }?.let { plan ->
                    reported = false
                    AppServices.scope.launch { AppServices.playback?.reportStopped(plan, lastPosition, failed = true) }
                }
                failures.clear()
                cuts.reset()
                _state.value = PlayerUiState(fit = old.fit, subtitleDelayMs = old.subtitleDelayMs, audioDelayMs = old.audioDelayMs, party = old.party)
                old.engine?.release()
                if (old.engine != null) delay(300) // décodeur rendu au système (une seule instance 4K sur bien des TV)
                prepare(resumeAt)
            }
        }
    }

    /** Fermeture : rapport « arrêt » envoyé à la position courante, moteur libéré. */
    fun close() {
        if (closed) return
        closed = true
        startupJob?.cancel()
        tickJob?.cancel()
        val engine = _state.value.engine
        val plan = _state.value.plan
        // Moteur en cours de réouverture : sa position vaut 0, celle d'avant fait foi.
        val position = engine?.state?.value?.takeIf { it.ready }?.positionMs ?: lastPosition
        engine?.pause()
        _state.value = _state.value.copy(phase = PlayerPhase.Closed)
        val leavingHost = sync != null && !stoppedByParty
        AppServices.scope.launch {
            withContext(NonCancellable) {
                // L'hôte quitte : la lecture s'arrête chez tous les participants.
                if (leavingHost) WatchParty.stopForAll()
                if (plan != null && reported) AppServices.playback?.reportStopped(plan, position)
                engine?.release()
                AppServices.notifyChanged(itemId)
            }
        }
        scope.cancel()
    }
}
