import AppKit
import AVFoundation
import AVKit
import Foundation
import OptiFinCore

enum PlayerEngine: Equatable {
    case pending, av, mpv
}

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
    @Published var engine: PlayerEngine = .pending

    let versionId: String?
    private(set) var mpv: MpvPlayer?
    weak var host: MpvHostView?
    weak var playerView: AVPlayerView?
    private var avPlayer: AVPlayer?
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
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var avStarted = false

    init(model: AppModel, item: MediaItem, versionId: String?) {
        self.model = model
        self.item = item
        self.versionId = versionId
        duration = item.runtime ?? 0
        volume = model.settings.volume
    }

    var surfaceSize: CGSize {
        if engine == .av { return playerView?.bounds.size ?? .zero }
        return MpvWindowEmbed.embeddedSize
    }

    func statsText() -> String {
        if engine == .av {
            let method = plan?.method.label ?? ""
            return "AVPlayer · \(method) · \(MediaFormat.clock(position))"
        }
        return mpv?.stats() ?? ""
    }

    func attach(_ view: MpvHostView) {
        host = view
        // mpv reprend la taille de la vue à l'ouverture. Une vue encore vide
        // laissait la vidéo à sa taille native (souvent minuscule au centre).
        guard engine == .mpv, view.bounds.width >= 32, view.bounds.height >= 32 else { return }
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

    func attachBase(_ view: AVPlayerView) {
        playerView = view
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        view.player = avPlayer
        if view.bounds.width >= 400, view.bounds.height >= 200 {
            videoEmbedded = true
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
                    self.model.playerClearsWindow = true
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
            if await canOpenWithBasePlayer(prepared) {
                engine = .av
                openBase(prepared)
            } else {
                engine = .mpv
                if mpv != nil { load(prepared) }
            }
            if !local { await playback.reportStart(prepared, position: start) }
            startReporting()
            scheduleHide()
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? L.t("La lecture n’a pas pu démarrer.")
            AppLog.error("player", error.localizedDescription)
        }
    }

    /// AVPlayer dès que le fichier passe. mpv reste pour le passthrough, les sous-titres
    /// externes, et tout ce qu’AVFoundation refuse, sans transcodage serveur.
    private func canOpenWithBasePlayer(_ plan: PlaybackPlan) async -> Bool {
        if model.settings.audioPassthrough { return false }
        if plan.currentSubtitle?.isExternal == true { return false }
        let asset = makeAsset(plan.streamURL)
        do {
            return try await asset.load(.isPlayable)
        } catch {
            AppLog.info("player", "AVPlayer indisponible : \(error.localizedDescription)")
            return false
        }
    }

    private func makeAsset(_ url: URL) -> AVURLAsset {
        var options: [String: Any]?
        if let api, !url.isFileURL {
            options = ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": api.authorizationHeader]]
        }
        return AVURLAsset(url: url, options: options)
    }

    private func openBase(_ plan: PlaybackPlan) {
        tearDownBase(keepView: true)
        avStarted = false
        firstFrame = false
        buffering = true
        let item = AVPlayerItem(asset: makeAsset(plan.streamURL))
        let player = AVPlayer(playerItem: item)
        player.volume = Float(volume)
        player.isMuted = muted
        player.automaticallyWaitsToMinimizeStalling = false
        avPlayer = player
        playerView?.player = player
        observeBase(item, player: player, start: plan.start)
        applyPreferredTracks(plan)
    }

    private func observeBase(_ item: AVPlayerItem, player: AVPlayer, start: TimeInterval) {
        observations.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.beginBase(start: start)
                case .failed:
                    self.fallbackToMpv(item.error?.localizedDescription ?? "échec AVPlayer")
                default:
                    break
                }
            }
        })
        observations.append(item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                let seconds = item.duration.seconds
                if seconds.isFinite, seconds > 0 { self?.duration = seconds }
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.engine == .av else { return }
                self.paused = player.timeControlStatus == .paused && self.avStarted
                self.buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if player.timeControlStatus == .playing { self.markFirstFrame("AVPlayer") }
            }
        })
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, self.engine == .av else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.position = seconds
                    self.tick()
                    if seconds > 0.05 { self.markFirstFrame("AVPlayer") }
                }
            }
        }
        let center = NotificationCenter.default
        endObserver = center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.ended(.eof, nil) }
        }
        failObserver = center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in self?.fallbackToMpv(message ?? "lecture interrompue") }
        }
        if item.status == .readyToPlay { beginBase(start: start) }
    }

    private func beginBase(start: TimeInterval) {
        guard engine == .av, let player = avPlayer, !avStarted else { return }
        avStarted = true
        if start > 0.5 {
            let target = CMTime(seconds: start, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: CMTime(seconds: 2, preferredTimescale: 1), toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.finishBaseStart() }
            }
        } else {
            finishBaseStart()
        }
    }

    private func finishBaseStart() {
        guard engine == .av, let player = avPlayer else { return }
        player.playImmediately(atRate: Float(speed))
        paused = false
        buffering = false
        markFirstFrame("AVPlayer")
    }

    private func markFirstFrame(_ engineName: String) {
        guard !firstFrame else { return }
        firstFrame = true
        buffering = false
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        AppLog.info("player", "Première image +\(ms) ms · \(engineName)")
    }

    private func applyPreferredTracks(_ plan: PlaybackPlan) {
        guard let current = avPlayer?.currentItem else { return }
        Task {
            if let audio = plan.currentAudio {
                await selectMedia(current, media: .audible, track: audio)
            }
            if let subtitle = plan.currentSubtitle, !subtitle.isExternal {
                await selectMedia(current, media: .legible, track: subtitle)
            } else if let group = try? await current.asset.loadMediaSelectionGroup(for: .legible) {
                current.select(nil, in: group)
            }
        }
    }

    private func selectMedia(_ item: AVPlayerItem, media: AVMediaCharacteristic, track: MediaTrack) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: media) else { return }
        let options = group.options
        guard let rank = plan?.mpvId(track), rank >= 1, rank <= options.count else { return }
        item.select(options[rank - 1], in: group)
    }

    private func fallbackToMpv(_ reason: String) {
        guard engine != .mpv else { return }
        AppLog.info("player", "AVPlayer : \(reason) · repli mpv")
        tearDownBase(keepView: false)
        engine = .mpv
        firstFrame = false
        videoEmbedded = false
        buffering = true
        error = nil
        if let plan, mpv != nil { load(plan) }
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
            self.markFirstFrame(player.stats())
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
        if engine == .av {
            avPlayer?.pause()
            paused = true
        } else {
            mpv?.pause()
        }
    }

    func resume() {
        if model.party != nil { Task { try? await model.sync?.unpause() }; return }
        if engine == .av {
            avPlayer?.playImmediately(atRate: Float(speed))
            paused = false
        } else {
            mpv?.play()
        }
    }

    func seek(_ value: TimeInterval) {
        let clamped = min(max(0, value), max(duration, 0))
        if model.party != nil { Task { try? await model.sync?.seek(clamped) }; return }
        if engine == .av {
            avPlayer?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            mpv?.seek(clamped)
        }
        position = clamped
        reveal()
    }

    func skip(_ delta: TimeInterval) { seek(position + delta) }

    func setSpeed(_ value: Double) {
        speed = value
        if engine == .av {
            if !paused { avPlayer?.rate = Float(value) }
        } else {
            mpv?.setSpeed(value)
        }
    }

    func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        model.settings.volume = volume
        model.saveSettings()
        if engine == .av {
            avPlayer?.volume = Float(volume)
        } else {
            mpv?.setVolume(volume)
        }
    }

    func toggleMute() {
        muted.toggle()
        if engine == .av {
            avPlayer?.isMuted = muted
        } else {
            mpv?.setMute(muted)
        }
    }

    func chooseAudio(_ track: MediaTrack) {
        guard var plan else { return }
        plan.audioIndex = track.index
        self.plan = plan
        if engine == .av, let current = avPlayer?.currentItem {
            Task { await selectMedia(current, media: .audible, track: track) }
        } else if plan.method == .directPlay, let id = plan.mpvId(track) {
            mpv?.selectAudio(id)
        } else {
            Task { await reload(audio: track.index, subtitle: plan.subtitleIndex) }
        }
    }

    func chooseSubtitle(_ track: MediaTrack?) {
        guard var plan else { return }
        plan.subtitleIndex = track?.index
        self.plan = plan
        if engine == .av {
            if track?.isExternal == true {
                fallbackToMpv("sous-titre externe")
                return
            }
            guard let current = avPlayer?.currentItem else { return }
            Task {
                guard let group = try? await current.asset.loadMediaSelectionGroup(for: .legible) else { return }
                guard let track else { current.select(nil, in: group); return }
                await selectMedia(current, media: .legible, track: track)
            }
            return
        }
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
            if engine == .av, await canOpenWithBasePlayer(next) {
                openBase(next)
            } else {
                if engine == .av { fallbackToMpv("nouvelle piste") }
                load(next)
            }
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
                self.seek(command.position)
                self.resume()
            case .pause:
                self.seek(command.position)
                self.pause()
            case .seek:
                self.seek(command.position)
            case .stop:
                self.model.closePlayer()
            }
        }
    }

    func applyRemote(_ command: String, seek: TimeInterval?) {
        guard model.party == nil else { return }
        switch command {
        case "Pause": pause()
        case "Unpause": resume()
        case "PlayPause": toggle()
        case "Stop": model.closePlayer()
        case "Seek": if let seek { self.seek(seek) }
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
        guard engine != .av else { return }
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
                if let plan {
                    if engine == .av { openBase(plan) } else { load(plan) }
                }
                return
            }
            if model.settings.autoPlayNext, extras.nextEpisode != nil, model.party == nil {
                playNext()
            } else {
                model.closePlayer()
            }
        case .error:
            if engine == .av {
                fallbackToMpv(message ?? "erreur")
                return
            }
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

    private func tearDownBase(keepView: Bool) {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if let timeObserver, let avPlayer { avPlayer.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        endObserver = nil
        failObserver = nil
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        if !keepView { playerView?.player = nil }
        avPlayer = nil
        avStarted = false
    }

    func stop() async {
        reportTimer?.invalidate()
        hideTimer?.invalidate()
        embedTimer?.invalidate()
        embedTimer = nil
        tearDownBase(keepView: false)
        MpvWindowEmbed.release(host: host)
        videoEmbedded = false
        model.playerClearsWindow = false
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
