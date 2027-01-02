import AppKit
import Foundation
import OptiFinCore
import OptiFinMpv

enum EndReason { case eof, stop, error }

/// Lecteur libmpv dans une NSView. Rendu gpu-next / VideoToolbox, HDR transmis à l'écran.
final class MpvPlayer: @unchecked Sendable {
    private var ctx: OpaquePointer?
    private var eventThread: Thread?
    private let life = NSLock()
    private var disposed = false

    var onPosition: ((TimeInterval) -> Void)?
    var onDuration: ((TimeInterval) -> Void)?
    var onPause: ((Bool) -> Void)?
    var onBuffering: ((Bool) -> Void)?
    var onFirstFrame: (() -> Void)?
    var onEnded: ((EndReason, String?) -> Void)?
    var onFileLoaded: (() -> Void)?

    private var lastEmitted = -1.0
    private var cacheStall = false
    private var seeking = false
    private var loaded = false
    private var awaitingStart = false
    private var requestedEntry: Int64 = -1
    private var playingEntry: Int64 = -1

    static func create(view: NSView, passthrough: Bool, verbose: Bool) throws -> MpvPlayer {
        VulkanRuntime.prepare()
        guard let ctx = mpv_create() else { throw ApiException(.unexpected, "mpv_create a échoué") }
        let player = MpvPlayer()
        player.ctx = ctx
        let wid = Int(bitPattern: Unmanaged.passUnretained(view).toOpaque())
        func set(_ name: String, _ value: String) { mpv_set_option_string(ctx, name, value) }
        set("wid", "\(wid)")
        set("vo", "gpu-next")
        // Cette libmpv ignore encore la vue et ouvre une fenêtre. Sans bordure,
        // elle peut être collée derrière le lecteur au lieu de flotter au centre.
        set("border", "no")
        set("title-bar", "no")
        set("window-dragging", "no")
        set("hwdec", "videotoolbox")
        set("target-colorspace-hint", "yes")
        set("video-sync", "display-resample")
        set("input-default-bindings", "no")
        set("input-vo-keyboard", "no")
        set("input-cursor", "no")
        set("osc", "no")
        set("osd-level", "0")
        set("idle", "yes")
        set("keep-open", "no")
        set("force-window", "no")
        set("background-color", "#000000")
        set("sub-auto", "no")
        set("audio-file-auto", "no")
        set("ytdl", "no")
        set("load-scripts", "no")
        set("config", "no")
        set("terminal", "no")
        set("msg-level", verbose ? "all=v" : "all=warn")
        if verbose { set("log-file", AppLog.directory.appendingPathComponent("mpv.log").path) }
        set("cache", "yes")
        let memory = ProcessInfo.processInfo.physicalMemory
        set("demuxer-max-bytes", memory < 8 * 1024 * 1024 * 1024 ? "128MiB" : "256MiB")
        set("demuxer-max-back-bytes", memory < 8 * 1024 * 1024 * 1024 ? "32MiB" : "64MiB")
        set("demuxer-readahead-secs", "30")
        set("network-timeout", "30")
        set("sub-ass-override", "scale")
        set("sub-font", "SF Pro")
        if passthrough { set("audio-spdif", "ac3,eac3,dts,dts-hd,truehd") }
        let rc = mpv_initialize(ctx)
        if rc < 0 {
            mpv_terminate_destroy(ctx)
            player.ctx = nil
            throw ApiException(.unexpected, "mpv_initialize : \(String(cString: mpv_error_string(rc)))")
        }
        mpv_request_log_messages(ctx, verbose ? "info" : "warn")
        let observed: [(String, mpv_format)] = [
            ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG),
            ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG), ("demuxer-cache-time", MPV_FORMAT_DOUBLE),
        ]
        for (index, item) in observed.enumerated() {
            mpv_observe_property(ctx, UInt64(index), item.0, item.1)
        }
        player.startEvents()
        return player
    }

    private func startEvents() {
        let thread = Thread { [weak self] in self?.eventLoop() }
        thread.name = "mpv-événements"
        thread.start()
        eventThread = thread
    }

    func load(url: URL, headers: [String: String], start: TimeInterval, title: String?) {
        command(["change-list", "http-header-fields", "clr", ""])
        for (key, value) in headers {
            command(["change-list", "http-header-fields", "append", "\(key): \(value)"])
        }
        set("pause", "no")
        if let title { set("force-media-title", title) }
        let startText = String(format: "%.3f", start)
        let target = url.isFileURL ? url.path : url.absoluteString
        command(["loadfile", target, "replace", "-1", "start=\(startText)"])
        if let id = get("playlist/0/id"), let value = Int64(id) { requestedEntry = value }
        loaded = false
        awaitingStart = false
        lastEmitted = -1
    }

    func play() { set("pause", "no") }
    func pause() { set("pause", "yes") }
    func stop() { command(["stop"]) }
    func seek(_ position: TimeInterval) { command(["seek", String(format: "%.3f", position), "absolute"]) }
    func setSpeed(_ speed: Double) { set("speed", String(format: "%.2f", speed)) }
    func setVolume(_ volume: Double) { set("volume", "\(Int((min(1, max(0, volume)) * 100).rounded()))") }
    func setMute(_ mute: Bool) { set("mute", mute ? "yes" : "no") }
    func selectAudio(_ id: Int?) { set("aid", id.map(String.init) ?? "auto") }
    func selectSubtitle(_ id: Int?) { set("sid", id.map(String.init) ?? "no") }
    func setSubtitleDelay(_ seconds: Double) { set("sub-delay", String(format: "%.1f", seconds)) }
    func setAudioDelay(_ seconds: Double) { set("audio-delay", String(format: "%.1f", seconds)) }
    func setSubtitleScale(_ scale: Double) { set("sub-scale", String(format: "%.2f", scale)) }

    func addSubtitle(url: URL, title: String?, language: String?) {
        command(["sub-add", url.absoluteString, "select", title ?? "", language ?? ""])
    }

    var droppedFrames: Int {
        Int((Double(get("frame-drop-count") ?? "0") ?? 0) + (Double(get("decoder-frame-drop-count") ?? "0") ?? 0))
    }

    func stats() -> String {
        "sortie \(get("current-vo") ?? "?") · décodage \(get("hwdec-current") ?? "?") · \(get("video-codec") ?? "?") · perdues \(droppedFrames)"
    }

    func command(_ args: [String]) {
        life.lock(); defer { life.unlock() }
        guard let ctx, !disposed else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        cargs.append(nil)
        defer { for pointer in cargs { if let pointer { free(UnsafeMutablePointer(mutating: pointer)) } } }
        cargs.withUnsafeMutableBufferPointer { buffer in
            _ = mpv_command(ctx, buffer.baseAddress)
        }
    }

    @discardableResult
    func set(_ name: String, _ value: String) -> Bool {
        life.lock(); defer { life.unlock() }
        guard let ctx, !disposed else { return false }
        return mpv_set_property_string(ctx, name, value) >= 0
    }

    func get(_ name: String) -> String? {
        life.lock(); defer { life.unlock() }
        guard let ctx, !disposed else { return nil }
        guard let pointer = mpv_get_property_string(ctx, name) else { return nil }
        defer { mpv_free(pointer) }
        return String(cString: pointer)
    }

    private func eventLoop() {
        while true {
            life.lock()
            let ctx = self.ctx
            let done = disposed
            life.unlock()
            guard let ctx, !done else { return }
            guard let event = mpv_wait_event(ctx, -1) else { continue }
            switch event.pointee.event_id {
            case MPV_EVENT_SHUTDOWN:
                return
            case MPV_EVENT_PROPERTY_CHANGE:
                onProperty(event.pointee)
            case MPV_EVENT_START_FILE:
                if let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_start_file.self) {
                    playingEntry = data.pointee.playlist_entry_id
                }
                loaded = false
                awaitingStart = false
            case MPV_EVENT_FILE_LOADED:
                if current() {
                    loaded = true
                    awaitingStart = true
                    DispatchQueue.main.async { self.onFileLoaded?() }
                }
            case MPV_EVENT_PLAYBACK_RESTART:
                if current(), loaded, awaitingStart {
                    awaitingStart = false
                    DispatchQueue.main.async { self.onFirstFrame?() }
                }
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self) else { break }
                if requestedEntry >= 0 && data.pointee.playlist_entry_id != requestedEntry { break }
                loaded = false
                awaitingStart = false
                let reason: EndReason
                switch data.pointee.reason {
                case MPV_END_FILE_REASON_EOF: reason = .eof
                case MPV_END_FILE_REASON_ERROR: reason = .error
                default: reason = .stop
                }
                let message = reason == .error ? String(cString: mpv_error_string(data.pointee.error)) : nil
                DispatchQueue.main.async { self.onEnded?(reason, message) }
            case MPV_EVENT_LOG_MESSAGE:
                if let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                    let text = String(cString: data.pointee.text).trimmingCharacters(in: .whitespacesAndNewlines)
                    AppLog.debug("mpv", text)
                }
            default:
                break
            }
        }
    }

    private func current() -> Bool { requestedEntry < 0 || requestedEntry == playingEntry }

    private func onProperty(_ event: mpv_event) {
        guard let raw = event.data else { return }
        let property = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
        guard property.data != nil else { return }
        switch event.reply_userdata {
        case 0:
            let value = property.data.assumingMemoryBound(to: Double.self).pointee
            guard value.isFinite else { return }
            if lastEmitted < 0 || abs(value - lastEmitted) >= 0.2 {
                lastEmitted = value
                DispatchQueue.main.async { self.onPosition?(max(0, value)) }
            }
        case 1:
            let value = property.data.assumingMemoryBound(to: Double.self).pointee
            if value.isFinite { DispatchQueue.main.async { self.onDuration?(max(0, value)) } }
        case 2:
            let paused = property.data.assumingMemoryBound(to: Int32.self).pointee != 0
            DispatchQueue.main.async { self.onPause?(paused) }
        case 3:
            cacheStall = property.data.assumingMemoryBound(to: Int32.self).pointee != 0
            let buffering = cacheStall || seeking
            DispatchQueue.main.async { self.onBuffering?(buffering) }
        case 4:
            seeking = property.data.assumingMemoryBound(to: Int32.self).pointee != 0
            let buffering = cacheStall || seeking
            DispatchQueue.main.async { self.onBuffering?(buffering) }
        default:
            break
        }
    }

    /// Doit tourner hors du fil principal : le rendu gpu-next attend ce fil pour se fermer.
    func shutdown() {
        if Thread.isMainThread {
            DispatchQueue.global(qos: .userInitiated).async { self.shutdown() }
            return
        }
        life.lock()
        if disposed {
            life.unlock()
            return
        }
        disposed = true
        let ctx = self.ctx
        self.ctx = nil
        life.unlock()
        guard let ctx else { return }
        mpv_wakeup(ctx)
        let thread = eventThread
        let deadline = Date().addingTimeInterval(2)
        while thread?.isFinished == false && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        mpv_terminate_destroy(ctx)
    }

    deinit { shutdown() }
}

/// gpu-next sur Mac passe par Vulkan. MoltenVK et le chargeur sont dans le bundle :
/// sans eux, libmpv n'ouvre aucune sortie vidéo.
enum VulkanRuntime {
    static func prepare() {
        guard let resources = Bundle.main.resourcePath else { return }
        let icd = (resources as NSString).appendingPathComponent("MoltenVK_icd.json")
        guard FileManager.default.fileExists(atPath: icd) else { return }
        setenv("VK_ICD_FILENAMES", icd, 1)
        setenv("VK_DRIVER_FILES", icd, 1)
    }
}

final class MpvHostView: NSView {
    var onLayout: (() -> Void)?

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }
    override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.isOpaque = false
        layer.backgroundColor = NSColor.clear.cgColor
        return layer
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onLayout?()
    }
}

/// Colle la fenêtre mpv derrière la vue du lecteur. La libmpv précompilée
/// n'intègre pas encore `--wid` dans une NSView sur macOS.
@MainActor
enum MpvWindowEmbed {
    private static weak var videoWindow: NSWindow?

    @discardableResult
    static func sync(host: NSView) -> Bool {
        guard let window = host.window else { return false }
        let video = videoWindow ?? NSApp.windows.first { candidate in
            candidate !== window && candidate.isVisible && candidate.parent == nil
                && (candidate.title.hasSuffix("mpv") || candidate.styleMask.contains(.titled))
        }
        guard let video else { return false }
        videoWindow = video
        if video.styleMask.contains(.titled) || video.styleMask.contains(.borderless) == false {
            video.styleMask = [.borderless]
        }
        video.hasShadow = false
        video.isMovable = false
        video.level = window.level
        video.collectionBehavior = window.collectionBehavior
        video.backgroundColor = .black
        if window.childWindows?.contains(video) != true {
            window.isOpaque = false
            window.backgroundColor = .clear
            window.addChildWindow(video, ordered: .below)
        }
        // La vue SwiftUI peut dépasser la fenêtre. Le cadre visible est celui de la fenêtre.
        let rect = window.contentRect(forFrameRect: window.frame)
        if video.frame != rect {
            video.setFrame(rect, display: true)
        }
        return rect.width >= 32 && rect.height >= 32
    }

    static func release(host: NSView?) {
        guard let video = videoWindow else { return }
        if let window = host?.window ?? video.parent {
            window.removeChildWindow(video)
            window.isOpaque = true
            window.backgroundColor = .black
        }
        video.orderOut(nil)
        videoWindow = nil
    }

    static var embeddedSize: NSSize { videoWindow?.frame.size ?? .zero }
}
