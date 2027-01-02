import AppKit
import AVKit
import MediaPlayer
import SwiftUI
import OptiFinCore

struct PlayerScreen: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var controller: PlayerController
    @State private var monitor: Any?
    @State private var preview: NSImage?
    @State private var previewAt: TimeInterval?
    @State private var sheets: [Int: NSImage] = [:]
    @State private var remoteSubtitles: [RemoteSubtitle] = []
    @State private var searchingSubtitles = false

    var body: some View {
        ZStack {
            (controller.engine == .mpv && controller.videoEmbedded ? Color.clear : Color.black).ignoresSafeArea()
            switch controller.engine {
            case .av:
                BasePlayerSurface(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                baseChrome
            case .mpv:
                MpvSurface(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if controller.controlsVisible || controller.paused || controller.error != nil {
                    controls
                }
            case .pending:
                Color.black
            }
            if controller.buffering && controller.error == nil && !controller.firstFrame {
                ProgressView().controlSize(.large)
            }
            if let error = controller.error {
                VStack(spacing: 12) {
                    Text(error)
                    Button(L.t("Fermer")) { model.closePlayer() }
                        .ofGlassButton()
                }
            }
            if controller.statsVisible {
                Text(controller.statsText())
                    .font(.system(.caption, design: .monospaced))
                    .padding(10)
                    .ofGlass(cornerRadius: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(20)
            }
        }
        .onAppear {
            controller.reveal()
            installKeys()
            publishNowPlaying()
        }
        .onDisappear { removeKeys() }
        .onChange(of: controller.position) { _ in publishNowPlaying() }
        .onHover { _ in controller.reveal() }
    }

    /// Lecteur système : commandes d’AVPlayerView. On n’ajoute que fermer, passer l’intro, épisode suivant.
    private var baseChrome: some View {
        VStack {
            HStack {
                Button { model.closePlayer() } label: { Image(systemName: "chevron.down") }
                    .ofGlassButton()
                VStack(alignment: .leading) {
                    Text(controller.item.seriesName ?? controller.item.name).font(.headline)
                    if controller.item.kind == .episode {
                        Text(controller.item.name).foregroundStyle(OF.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .ofGlass(cornerRadius: 12)
                Spacer()
                if let method = controller.plan?.method {
                    Text(method.label).font(.caption).foregroundStyle(OF.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .ofGlass(cornerRadius: 10)
                }
            }
            .padding(20)
            Spacer()
            if let segment = controller.extras.skippable(at: controller.position) {
                Button(segment.skipLabel) { controller.seek(segment.end) }
                    .ofGlassButton(prominent: true)
                    .padding(.bottom, 72)
            }
            if let next = controller.extras.nextEpisode, let at = controller.extras.upNext(at: controller.duration), controller.position >= at {
                Button(L.t("Épisode suivant") + " · " + next.name) { controller.playNext() }
                    .ofGlassButton(prominent: true)
                    .padding(.bottom, 72)
            }
        }
        .foregroundStyle(.white)
    }

    private var controls: some View {
        VStack {
            HStack {
                Button { model.closePlayer() } label: { Image(systemName: "chevron.down") }
                VStack(alignment: .leading) {
                    Text(controller.item.seriesName ?? controller.item.name).font(.headline)
                    if controller.item.kind == .episode {
                        Text(controller.item.name).foregroundStyle(OF.secondary)
                    }
                }
                Spacer()
                if let method = controller.plan?.method { Text(method.label).font(.caption).foregroundStyle(OF.secondary) }
                Button { controller.statsVisible.toggle() } label: { Image(systemName: "info.circle") }
                Button { model.toggleFullScreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
            }
            .padding(20)
            Spacer()
            if let segment = controller.extras.skippable(at: controller.position) {
                Button(segment.skipLabel) { controller.seek(segment.end) }
                    .ofGlassButton(prominent: true)
            }
            if let next = controller.extras.nextEpisode, let at = controller.extras.upNext(at: controller.duration), controller.position >= at {
                Button(L.t("Épisode suivant") + " · " + next.name) { controller.playNext() }
                    .ofGlassButton(prominent: true)
            }
            VStack(spacing: 10) {
                if let preview, let previewAt {
                    VStack(spacing: 4) {
                        Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit).frame(width: 180)
                        Text(MediaFormat.clock(previewAt)).font(.caption2.monospacedDigit())
                    }
                    .padding(6)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                }
                Slider(value: Binding(get: { controller.position }, set: { value in
                    controller.seek(value)
                    previewAt = value
                    Task { preview = await thumbnail(at: value) }
                }), in: 0...max(controller.duration, 1))
                HStack(spacing: 16) {
                    Button { controller.playPrevious() } label: { Image(systemName: "backward.end.fill") }
                        .disabled(controller.extras.previousEpisode == nil)
                    Button { controller.skip(-10) } label: { Image(systemName: "gobackward.10") }
                    Button { controller.toggle() } label: { Image(systemName: controller.paused ? "play.fill" : "pause.fill").font(.title) }
                    Button { controller.skip(10) } label: { Image(systemName: "goforward.10") }
                    Button { controller.playNext() } label: { Image(systemName: "forward.end.fill") }
                        .disabled(controller.extras.nextEpisode == nil)
                    Text("\(MediaFormat.clock(controller.position)) / \(MediaFormat.clock(controller.duration))")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Menu {
                        ForEach(controller.plan?.audioTracks ?? []) { track in
                            Button(track.label) { controller.chooseAudio(track) }
                        }
                    } label: { Image(systemName: "waveform") }
                    Menu {
                        Button(L.t("Désactivés")) { controller.chooseSubtitle(nil) }
                        ForEach(controller.plan?.subtitleTracks ?? []) { track in
                            Button(track.label) { controller.chooseSubtitle(track) }
                        }
                        Divider()
                        Button(L.t("Décalage −0,1 s")) { controller.setSubtitleDelay(controller.subtitleDelay - 0.1) }
                        Button(L.t("Décalage +0,1 s")) { controller.setSubtitleDelay(controller.subtitleDelay + 0.1) }
                        Button(L.t("Décalage du son −0,1 s")) { controller.setAudioDelay(controller.audioDelay - 0.1) }
                        Button(L.t("Décalage du son +0,1 s")) { controller.setAudioDelay(controller.audioDelay + 0.1) }
                        Button(searchingSubtitles ? L.t("Recherche…") : L.t("Rechercher des sous-titres")) {
                            searchingSubtitles = true
                            Task {
                                remoteSubtitles = await controller.searchSubtitles()
                                searchingSubtitles = false
                            }
                        }
                        ForEach(remoteSubtitles.prefix(8), id: \.id) { subtitle in
                            Button(subtitle.name) { Task { await controller.downloadSubtitle(subtitle) } }
                        }
                    } label: { Image(systemName: "captions.bubble") }
                    if !controller.extras.chapters.isEmpty {
                        Menu {
                            ForEach(controller.extras.chapters) { chapter in
                                Button("\(MediaFormat.clock(chapter.start))  \(chapter.name)") { controller.seek(chapter.start) }
                            }
                        } label: { Image(systemName: "list.bullet") }
                    }
                    Button { controller.toggleFloating() } label: {
                        Image(systemName: controller.floating ? "pip.exit" : "pip.enter")
                    }
                    Menu {
                        ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                            Button("\(speed)×") { controller.setSpeed(speed) }
                        }
                    } label: { Text("\(controller.speed, specifier: "%.2g")×") }
                    Button { controller.toggleMute() } label: { Image(systemName: controller.muted ? "speaker.slash" : "speaker.wave.2") }
                    Slider(value: Binding(get: { controller.volume }, set: { controller.setVolume($0) }), in: 0...1).frame(width: 90)
                }
            }
            .padding(20)
            .ofGlass(cornerRadius: 0)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func installKeys() {
        removeKeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard model.player != nil else { return event }
            let shift = event.modifierFlags.contains(.shift)
            switch event.keyCode {
            case 49, 40: controller.toggle() // espace, K
            case 123, 38: controller.skip(shift ? -60 : -10) // gauche, J
            case 124, 37: controller.skip(shift ? 60 : 10) // droite, L
            case 116: controller.skip(300)
            case 121: controller.skip(-300)
            case 115: controller.seek(0)
            case 45: controller.playNext()
            case 35 where shift: controller.playPrevious()
            case 35: controller.toggleFloating()
            case 3: model.toggleFullScreen()
            case 46: controller.toggleMute()
            case 34: controller.statsVisible.toggle()
            case 1: if let segment = controller.extras.skippable(at: controller.position) { controller.seek(segment.end) }
            case 126: controller.setVolume(controller.volume + 0.05)
            case 125: controller.setVolume(controller.volume - 0.05)
            case 53: model.closePlayer()
            default:
                if let chars = event.charactersIgnoringModifiers, let digit = Int(chars), (0...9).contains(digit), controller.duration > 0 {
                    controller.seek(controller.duration * Double(digit) / 10)
                } else {
                    return event
                }
            }
            controller.reveal()
            return nil
        }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in controller.resume(); return .success }
        center.pauseCommand.addTarget { _ in controller.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { _ in controller.toggle(); return .success }
        center.nextTrackCommand.addTarget { _ in controller.playNext(); return .success }
        center.previousTrackCommand.addTarget { _ in controller.playPrevious(); return .success }
    }

    private func removeKeys() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func thumbnail(at position: TimeInterval) async -> NSImage? {
        guard let manifest = controller.extras.trickplay, let playback = model.playback else { return nil }
        let tile = manifest.tile(at: position)
        let sheet: NSImage
        if let cached = sheets[tile.sheet] {
            sheet = cached
        } else if let data = try? await playback.trickplaySheet(itemId: controller.item.id, mediaSourceId: controller.plan?.mediaSourceId, width: manifest.width, sheet: tile.sheet),
                  let image = NSImage(data: data) {
            sheets[tile.sheet] = image
            sheet = image
        } else {
            return nil
        }
        return crop(sheet, manifest: manifest, column: tile.column, row: tile.row)
    }

    private func crop(_ image: NSImage, manifest: TrickplayManifest, column: Int, row: Int) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let tileW = max(1, cg.width / max(1, manifest.tileWidth))
        let tileH = max(1, cg.height / max(1, manifest.tileHeight))
        let rect = CGRect(x: column * tileW, y: row * tileH, width: tileW, height: tileH)
        guard let cut = cg.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cut, size: NSSize(width: tileW, height: tileH))
    }

    private func publishNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: controller.item.name,
            MPMediaItemPropertyArtist: controller.item.seriesName ?? "",
            MPMediaItemPropertyPlaybackDuration: controller.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: controller.position,
            MPNowPlayingInfoPropertyPlaybackRate: controller.paused ? 0 : controller.speed,
        ]
        MPNowPlayingInfoCenter.default().playbackState = controller.paused ? .paused : .playing
    }
}

final class BasePlayerHostView: AVPlayerView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

struct BasePlayerSurface: NSViewRepresentable {
    let controller: PlayerController

    func makeNSView(context: Context) -> BasePlayerHostView {
        let view = BasePlayerHostView(frame: .zero)
        view.onLayout = { [weak view] in
            guard let view else { return }
            controller.attachBase(view)
        }
        return view
    }

    func updateNSView(_ nsView: BasePlayerHostView, context: Context) {
        controller.attachBase(nsView)
    }
}

struct MpvSurface: NSViewRepresentable {
    let controller: PlayerController

    func makeNSView(context: Context) -> MpvHostView {
        let view = MpvHostView(frame: .zero)
        view.onLayout = { [weak view] in
            guard let view else { return }
            controller.attach(view)
        }
        return view
    }

    func updateNSView(_ nsView: MpvHostView, context: Context) {
        controller.attach(nsView)
    }
}
