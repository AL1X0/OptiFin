import AppKit
import Foundation
import OptiFinCore

@MainActor
final class PlayerController: ObservableObject {
    unowned let model: AppModel
    @Published var item: MediaItem
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var paused = false
    @Published var buffering = true
    @Published var firstFrame = false
    @Published var error: String?
    @Published var controlsVisible = true
    @Published var extras = PlaybackExtras.empty
    @Published var speed = 1.0
    @Published var volume = 1.0
    @Published var muted = false
    @Published var statsVisible = false
    @Published var plan: PlaybackPlan?
    @Published var subtitleDelay = 0.0
    @Published var audioDelay = 0.0
    @Published var floating = false
    @Published var videoEmbedded = false

    let versionId: String?
    private(set) var mpv: MpvPlayer?
    weak var host: MpvHostView?
    private var reportTimer: Timer?
    private var hideTimer: Timer?
    private var playback: PlaybackService?
    private var api: JellyfinClient?
    private var local = false
    private var recoveredAt: TimeInterval?
    private var recoveries = 0
    private var skipped = Set<String>()
    private var startedAt = Date()
    private var embedTimer: Timer?

    init(model: AppModel, item: MediaItem, versionId: String?) {
        self.model = model
        self.item = item
        self.versionId = versionId
        duration = item.runtime ?? 0
        volume = model.settings.volume
    }

    func attach(_ view: MpvHostView) {
        host = view
        // mpv reprend la taille de la vue à l'ouverture. Une vue encore vide
        // laissait la vidéo à sa taille native (souvent minuscule au centre).
        guard view.bounds.width >= 32, view.bounds.height >= 32 else { return }
        if mpv == nil {
            do {
                let player = try MpvPlayer.create(view: view, passthrough: model.settings.audioPassthrough, verbose: model.settings.debugMode)
                bind(player)
                mpv = player
                if let plan { load(plan) }
                startEmbedding()
            } catch {
                self.error = error.localizedDescription
            }
        } else {
            MpvWindowEmbed.sync(host: view)
        }
    }

    /// libmpv 0.41 ouvre encore sa propre fenêtre sur Mac : `--wid` n'y place pas l'image.
    /// On colle cette fenêtre derrière la vue, qui devient transparente le temps de la lecture.
    private func startEmbedding() {
        embedTimer?.invalidate()
        embedTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let host = self.host, MpvWindowEmbed.sync(host: host) {
                    self.videoEmbedded = true
                    self.model.playbackSurfaceOpen = true
                    self.embedTimer?.invalidate()
                    self.embedTimer = nil
                }
            }
        }
    }

    func start(localFile: URL?, start: TimeInterval, playback: PlaybackService, api: JellyfinClient?) async {
        self.playback = playback
        self.api = api
        startedAt = Date()
        if let media = model.media {
            extras = await playback.extras(for: item, media: media, mediaSourceId: versionId)
        }
        do {
            let prepared: PlaybackPlan
            if let localFile {
                local = true
                prepared = PlaybackService.localPlan(item: item, path: localFile.path, start: start, mediaSourceId: versionId)
            } else {
                let tracks = item.tracks(for: versionId)
                let preferred = tracks.map { TrackPreferences.preferred($0, settings: model.settings) }
                prepared = try await playback.prepare(
                    itemId: item.id,
                    start: start,
                    audioIndex: preferred?.audio,
                    subtitleIndex: preferred?.subtitle,
                    maxBitrate: model.settings.effectiveMaxBitrate,
                    mediaSourceId: versionId
                )
            }
            plan = prepared
            duration = prepared.runtime ?? item.runtime ?? duration
            if mpv != nil { load(prepared) }
            if !local { await playback.reportStart(prepared, position: start) }
            startReporting()
            scheduleHide()
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? L.t("La lecture n’a pas pu démarrer.")
            AppLog.error("player", error.localizedDescription)
        }
    }

    private func load(_ plan: PlaybackPlan) {
        var headers: [String: String] = [:]
        if let api, !plan.streamURL.isFileURL {
            headers["Authorization"] = api.authorizationHeader
        }
        mpv?.setVolume(volume)
        mpv?.load(url: plan.streamURL, headers: headers, start: plan.start, title: item.name)
        if let audio = plan.currentAudio, let id = plan.mpvId(audio) { mpv?.selectAudio(id) }
        if let subtitle = plan.currentSubtitle {
            if subtitle.isExternal, let delivery = subtitle.deliveryUrl, let api {
                mpv?.addSubtitle(url: api.resolve(delivery), title: subtitle.label, language: subtitle.language)
            } else if let id = plan.mpvId(subtitle) {
                mpv?.selectSubtitle(id)
            }
        } else {
            mpv?.selectSubtitle(nil)
        }
        mpv?.setSubtitleScale(model.settings.subtitleScale)
    }

    private func bind(_ player: MpvPlayer) {
        player.onPosition = { [weak self] value in self?.position = value; self?.tick() }
        player.onDuration = { [weak self] value in if value > 0 { self?.duration = value } }
        player.onPause = { [weak self] value in self?.paused = value }
        player.onBuffering = { [weak self] value in self?.buffering = value }
        player.onFirstFrame = { [weak self] in
            guard let self else { return }
            self.firstFrame = true
            self.buffering = false
            let ms = Int(Date().timeIntervalSince(self.startedAt) * 1000)
            AppLog.info("player", "Première image +\(ms) ms · \(player.stats())")
        }
        player.onEnded = { [weak self] reason, message in self?.ended(reason, message) }
    }

    private func tick() {
        if model.party == nil, model.settings.autoSkipSegments, let segment = extras.skippable(at: position) {
            let key = "\(segment.type)-\(segment.start)"
            if !skipped.contains(key) {
                skipped.insert(key)
                seek(segment.end)
            }
        }
    }

    func toggle() {
        if paused { resume() } else { pause() }
        reveal()
    }

    func pause() {
        if model.party != nil { Task { try? await model.sync?.pause() }; return }
        mpv?.pause()
    }

    func resume() {
        if model.party != nil { Task { try? await model.sync?.unpause() }; return }
        mpv?.play()
    }

    func seek(_ value: TimeInterval) {
        let clamped = min(max(0, value), max(duration, 0))
        if model.party != nil { Task { try? await model.sync?.seek(clamped) }; return }
        mpv?.seek(clamped)
        position = clamped
        reveal()
    }

    func skip(_ delta: TimeInterval) { seek(position + delta) }

    func setSpeed(_ value: Double) {
        speed = value
        mpv?.setSpeed(value)
    }

    func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        model.settings.volume = volume
        model.saveSettings()
        mpv?.setVolume(volume)
    }

    func toggleMute() {
        muted.toggle()
        mpv?.setMute(muted)
    }

    func chooseAudio(_ track: MediaTrack) {
        guard var plan else { return }
        plan.audioIndex = track.index
        self.plan = plan
        if plan.method == .directPlay, let id = plan.mpvId(track) {
            mpv?.selectAudio(id)
        } else {
            Task { await reload(audio: track.index, subtitle: plan.subtitleIndex) }
        }
    }

    func chooseSubtitle(_ track: MediaTrack?) {
        guard var plan else { return }
        plan.subtitleIndex = track?.index
        self.plan = plan
        guard let track else { mpv?.selectSubtitle(nil); return }
        if track.isExternal, let delivery = track.deliveryUrl, let api {
            mpv?.addSubtitle(url: api.resolve(delivery), title: track.label, language: track.language)
        } else if let id = plan.mpvId(track), plan.method == .directPlay {
            mpv?.selectSubtitle(id)
        } else {
            Task { await reload(audio: plan.audioIndex, subtitle: track.index) }
        }
    }

    private func reload(audio: Int?, subtitle: Int?) async {
        guard let playback else { return }
        do {
            if let plan { await playback.reportStopped(plan, position: position) }
            let next = try await playback.prepare(itemId: item.id, start: position, audioIndex: audio, subtitleIndex: subtitle, mediaSourceId: versionId)
            plan = next
            load(next)
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    func playNext() {
        guard let next = extras.nextEpisode ?? nil else { return }
        Task {
            await stop()
            await model.play(next, fromStart: true)
        }
    }

    func playPrevious() {
        guard let previous = extras.previousEpisode else { return }
        Task {
            await stop()
            await model.play(previous, fromStart: true)
        }
    }

    func apply(_ command: SyncCommand, clock: TimeSync?) {
        let when = clock?.toLocal(command.when) ?? command.when
        let delay = max(0, when.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            switch command.kind {
            case .unpause:
                self.mpv?.seek(command.position)
                self.mpv?.play()
            case .pause:
                self.mpv?.seek(command.position)
                self.mpv?.pause()
            case .seek:
                self.mpv?.seek(command.position)
            case .stop:
                self.model.closePlayer()
            }
        }
    }

    func applyRemote(_ command: String, seek: TimeInterval?) {
        guard model.party == nil else { return }
        switch command {
        case "Pause": mpv?.pause()
        case "Unpause": mpv?.play()
        case "PlayPause": toggle()
        case "Stop": model.closePlayer()
        case "Seek": if let seek { mpv?.seek(seek) }
        case "NextTrack": playNext()
        default: break
        }
    }

    func reveal() {
        controlsVisible = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            Task { @MainActor in
                if self?.paused == false { self?.controlsVisible = false }
            }
        }
    }

    private func startReporting() {
        reportTimer?.invalidate()
        reportTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let plan = self.plan else { return }
                if self.local {
                    await self.model.downloadsManager.savePosition(itemId: self.item.id, position: self.position)
                } else {
                    await self.playback?.reportProgress(plan, position: self.position, paused: self.paused)
                }
            }
        }
    }

    private func ended(_ reason: EndReason, _ message: String?) {
        switch reason {
        case .eof:
            if PlaybackCut.isCut(position: position, duration: duration), recoveries < 4, PlaybackCut.canRecover(position: position, recoveredAt: recoveredAt) {
                recoveries += 1
                recoveredAt = position
                if let plan { load(plan) }
                return
            }
            if model.settings.autoPlayNext, extras.nextEpisode != nil, model.party == nil {
                playNext()
            } else {
                model.closePlayer()
            }
        case .error:
            if plan?.method == .directPlay, let playback {
                Task {
                    do {
                        let fallback = try await playback.prepare(itemId: item.id, start: position, forceTranscode: true, mediaSourceId: versionId)
                        plan = fallback
                        load(fallback)
                    } catch {
                        self.error = message ?? L.t("Le lecteur n’a pas pu lire ce fichier.")
                    }
                }
            } else {
                error = message ?? L.t("Le lecteur n’a pas pu lire ce fichier.")
            }
        case .stop:
            break
        }
    }

    func setSubtitleDelay(_ value: Double) {
        subtitleDelay = min(10, max(-10, value))
        mpv?.setSubtitleDelay(subtitleDelay)
    }

    func setAudioDelay(_ value: Double) {
        audioDelay = min(10, max(-10, value))
        mpv?.setAudioDelay(audioDelay)
    }

    func toggleFloating() {
        floating.toggle()
        model.applyFloating(floating)
    }

    func searchSubtitles() async -> [RemoteSubtitle] {
        guard let playback else { return [] }
        let language = model.settings.subtitleLanguage ?? "fre"
        return (try? await playback.searchSubtitles(itemId: item.id, language: language)) ?? []
    }

    func downloadSubtitle(_ subtitle: RemoteSubtitle) async {
        guard let playback else { return }
        do {
            try await playback.downloadSubtitle(itemId: item.id, subtitleId: subtitle.id)
            if let media = model.media {
                extras = await playback.extras(for: item, media: media, mediaSourceId: versionId)
            }
            model.notice = L.t("Sous-titre ajouté")
        } catch {
            model.notice = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    func stop() async {
        reportTimer?.invalidate()
        hideTimer?.invalidate()
        embedTimer?.invalidate()
        embedTimer = nil
        MpvWindowEmbed.release(host: host)
        videoEmbedded = false
        model.playbackSurfaceOpen = false
        let position = self.position
        let plan = self.plan
        let local = self.local
        let player = mpv
        mpv = nil
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                player?.shutdown()
                continuation.resume()
            }
        }
        if local {
            await model.downloadsManager.savePosition(itemId: item.id, position: position)
        } else if let plan {
            await playback?.reportStopped(plan, position: position)
        }
    }
}
