import AppKit
import Combine
import Foundation
import OptiFinCore

enum Route: Equatable {
    case details(String)
    case library(MediaItem)
    case person(String)
    case settings
    case logs
    case search
}

enum Tab: String, CaseIterable {
    case home, libraries, requests, downloads
}

@MainActor
final class AppModel: ObservableObject {
    @Published var session: ActiveSession?
    @Published var tab: Tab = .home
    @Published var stack: [Route] = []
    @Published var home: HomeData?
    @Published var homeError: String?
    @Published var libraries: [MediaItem] = []
    @Published var searchText = ""
    @Published var searchResults: SearchResults?
    @Published var focusSearch = false
    @Published var downloads: [DownloadRecord] = []
    @Published var requestsAvailable = false
    @Published var requestsNews = 0
    @Published var party: GroupInfo?
    @Published var playerClearsWindow = false
    @Published var parties: [GroupInfo] = []
    @Published var notice: String?
    @Published var update: AppUpdate?
    @Published var settings = AppSettings()
    @Published var accounts: [StoredAccount] = []
    @Published var discovered: [DiscoveredServer] = []
    @Published var player: PlayerController?
    @Published var selection: Set<String> = []

    let store = AccountStore()
    let settingsStore = SettingsStore()
    let downloadsManager = DownloadManager(directory: AppLog.directory.appendingPathComponent("downloads", isDirectory: true))
    var imageStore = ImageStore(folder: AppLog.directory.appendingPathComponent("images", isDirectory: true))
    var identity: ClientIdentity!
    var api: JellyfinClient?
    var media: MediaRepository?
    var playback: PlaybackService?
    var sync: SyncPlayClient?
    private var homeRepo: HomeRepository?
    private var searchTask: Task<Void, Never>?
    private var requestsTimer: Timer?
    private var updateTimer: Timer?
    private var started = false

    var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    func start() {
        guard !started else { return }
        started = true
        L.useSystemLanguage()
        AppLog.open()
        settings = settingsStore.load()
        AppLog.verbose = settings.debugMode
        identity = ClientIdentity(
            clientName: "OptiFin",
            deviceName: Host.current().localizedName ?? "Mac",
            deviceId: deviceId(),
            version: version
        )
        let file = store.load()
        accounts = file.accounts.sorted { $0.lastUsed > $1.lastUsed }
        let runningSelfTest = ProcessInfo.processInfo.arguments.contains("--self-test")
        if !runningSelfTest, let active = file.activeId, let saved = file.accounts.first(where: { $0.id == active }), let token = store.token(for: active) {
            open(ActiveSession(server: saved.server, account: saved.account, token: token))
        }
        Task { await downloadsManager.setChangeHandler { [weak self] in
            Task { @MainActor in self?.downloads = await self?.downloadsManager.recordsForAccount() ?? [] }
        } }
        Task { discovered = await ServerDiscovery.discover(timeout: 3) }
        scheduleUpdates()
        AppLog.info("app", "démarrage args \(ProcessInfo.processInfo.arguments.joined(separator: " "))")
        if ProcessInfo.processInfo.arguments.contains("--self-test") {
            Task { await selfTest() }
        }
    }

    func deviceId() -> String {
        let url = AppLog.directory.appendingPathComponent("device-id")
        if let existing = try? String(contentsOf: url, encoding: .utf8), !existing.isEmpty { return existing.trimmingCharacters(in: .whitespacesAndNewlines) }
        let id = UUID().uuidString
        try? FileManager.default.createDirectory(at: AppLog.directory, withIntermediateDirectories: true)
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }

    func open(_ session: ActiveSession) {
        self.session = session
        var file = store.load()
        file.deviceId = identity.deviceId
        let stored = StoredAccount(
            serverId: session.server.id, serverName: session.server.name, baseURL: session.server.baseURL.absoluteString,
            serverVersion: session.server.version, userId: session.account.userId, userName: session.account.userName,
            avatarTag: session.account.avatarTag, lastUsed: Date()
        )
        file.accounts.removeAll { $0.id == stored.id }
        file.accounts.append(stored)
        file.activeId = stored.id
        store.save(file)
        store.setToken(session.token, for: stored.id)
        accounts = file.accounts.sorted { $0.lastUsed > $1.lastUsed }

        let client = JellyfinClient(baseURL: session.server.baseURL, identity: identity, token: { session.token })
        client.onUnauthorized = { [weak self] in
            Task { @MainActor in self?.signOut(forget: false) }
        }
        api = client
        media = MediaRepository(api: client, userId: session.account.userId)
        playback = PlaybackService(api: client, userId: session.account.userId)
        homeRepo = HomeRepository(media: media!, accountId: session.account.id)
        let syncClient = SyncPlayClient(api: client)
        syncClient.onMessage = { [weak self] message in
            Task { @MainActor in self?.handleSync(message) }
        }
        sync = syncClient
        syncClient.connect()
        Task { await RemoteControlClient.register(client) }
        Task { await downloadsManager.attach(api: client, accountId: session.account.id, userId: session.account.userId) }
        tab = .home
        stack = []
        home = nil
        homeError = nil
        Task { await refreshHome() }
        Task { await refreshRequests() }
        requestsTimer?.invalidate()
        requestsTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshRequests() }
        }
    }

    func refreshHome() async {
        guard let homeRepo else { return }
        homeError = nil
        do {
            for snapshot in try await homeRepo.load() {
                home = snapshot
                libraries = snapshot.libraries
            }
        } catch {
            homeError = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    func refreshRequests() async {
        guard let api else { return }
        do {
            let tab = try await RequestsApi(client: api).describe()
            requestsAvailable = tab != nil
            if tab != nil, let news = try? await RequestsApi(client: api).news() {
                requestsNews = news["count"] as? Int ?? (news["Count"] as? Int ?? 0)
            }
        } catch {
            // réseau : on garde l'état précédent
        }
    }

    func search(_ text: String) {
        searchText = text
        searchTask?.cancel()
        guard text.trimmingCharacters(in: .whitespaces).count >= 2, let media else {
            searchResults = nil
            if stack.last == .search { stack.removeLast() }
            return
        }
        if stack.last != .search { stack.append(.search) }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            searchResults = try? await media.search(text)
        }
    }

    func openItem(_ item: MediaItem) {
        if item.kind == .collectionFolder || item.libraryType != nil && item.kind == .collectionFolder {
            stack.append(.library(item))
            return
        }
        if item.kind == .person {
            stack.append(.person(item.id))
            return
        }
        if item.kind == .collectionFolder {
            stack.append(.library(item))
            return
        }
        stack.append(.details(item.id))
    }

    func goBack() {
        if player != nil { closePlayer(); return }
        if !selection.isEmpty { selection.removeAll(); return }
        if !stack.isEmpty { stack.removeLast() }
        if stack.last != .search { searchText = ""; searchResults = nil }
    }

    func signOut(forget: Bool) {
        if let session {
            Task { await AuthService(identity: identity).logout(session) }
            if forget {
                store.deleteToken(for: session.account.id)
                var file = store.load()
                file.accounts.removeAll { $0.id == session.account.id }
                file.activeId = nil
                store.save(file)
            }
        }
        sync?.disconnect()
        requestsTimer?.invalidate()
        session = nil
        api = nil
        media = nil
        home = nil
        stack = []
        player = nil
        party = nil
        let file = store.load()
        accounts = file.accounts
        Task { await downloadsManager.attach(api: nil, accountId: nil, userId: nil) }
    }

    func switchAccount(_ stored: StoredAccount) {
        guard let token = store.token(for: stored.id) else {
            notice = L.t("Identifiant ou mot de passe incorrect.")
            return
        }
        open(ActiveSession(server: stored.server, account: stored.account, token: token))
    }

    func download(_ item: MediaItem, versionId: String? = nil) async {
        guard let media else { return }
        do {
            let dto = try await media.itemRaw(item.id)
            await downloadsManager.enqueue(dto, mediaSourceId: versionId)
            downloads = await downloadsManager.recordsForAccount()
            notice = L.t("Téléchargement ajouté")
        } catch {
            notice = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    func markSelection(played: Bool) async {
        for id in selection {
            _ = try? await media?.setPlayed(id, played)
        }
        selection.removeAll()
        await refreshHome()
    }

    func favoriteSelection() async {
        for id in selection {
            _ = try? await media?.setFavorite(id, true)
        }
        selection.removeAll()
        await refreshHome()
    }

    func listParties() async -> [GroupInfo] {
        (try? await sync?.list()) ?? []
    }

    func createParty(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? L.f("Soirée de {0}", session?.account.userName ?? "OptiFin") : trimmed
        do { try await sync?.create(name: title) }
        catch { notice = (error as? ApiException)?.userMessage ?? error.localizedDescription }
    }

    func joinParty(_ id: String) async {
        do { try await sync?.join(id) }
        catch { notice = (error as? ApiException)?.userMessage ?? error.localizedDescription }
    }

    func leaveParty() async {
        do { try await sync?.leave() }
        catch { notice = (error as? ApiException)?.userMessage ?? error.localizedDescription }
    }

    func play(_ item: MediaItem, fromStart: Bool = false, versionId: String? = nil) async {
        guard let media, let playback else { return }
        if party != nil, let sync {
            try? await sync.setQueue(itemId: item.id, start: fromStart ? 0 : item.resumePosition)
            return
        }
        var target = item
        if item.kind == .series, let next = try? await media.nextUp(seriesId: item.id) {
            target = next
        }
        guard target.kind.isPlayableVideo || target.kind == .series else { return }
        let local = await downloadsManager.completedFile(target.id, mediaSourceId: versionId)
        let start = fromStart ? 0 : target.resumePosition
        let controller = PlayerController(model: self, item: target, versionId: versionId)
        player = controller
        await controller.start(localFile: local, start: start, playback: playback, api: api)
    }

    func closePlayer() {
        guard let current = player else { return }
        player = nil
        applyFloating(false)
        Task { await current.stop() }
    }

    func closePlayerAndWait() async {
        guard let current = player else { return }
        player = nil
        applyFloating(false)
        await current.stop()
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func applyFloating(_ floating: Bool) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }
        if floating {
            window.level = .floating
            window.minSize = NSSize(width: 420, height: 240)
            window.setContentSize(NSSize(width: 520, height: 300))
        } else {
            window.level = .normal
            window.minSize = NSSize(width: 960, height: 620)
            if window.frame.width < 960 || window.frame.height < 620 {
                window.setContentSize(NSSize(width: 1100, height: 700))
            }
        }
    }

    func handleSync(_ message: SyncPlayMessage) {
        switch message {
        case .joined(let group):
            party = group
            notice = L.f("Vous avez rejoint « {0} »", group.name)
        case .left:
            party = nil
            notice = L.t("Vous avez quitté la soirée")
        case .userJoined(let name):
            notice = L.f("{0} a rejoint la soirée", name)
        case .userLeft(let name):
            notice = L.f("{0} a quitté la soirée", name)
        case .queue(let queue):
            if let current = queue.current {
                Task { await playPartyItem(current.itemId, start: queue.start) }
            }
        case .command(let command):
            player?.apply(command, clock: sync?.clock)
        case .remotePlay(let id, let start):
            Task {
                if let item = try? await media?.item(id) { await play(item, fromStart: start < 1) }
            }
        case .remoteCommand(let command, let seek):
            player?.applyRemote(command, seek: seek)
        case .error(let text):
            notice = text
        case .state, .keepAlive:
            break
        }
    }

    private func playPartyItem(_ id: String, start: TimeInterval) async {
        guard let item = try? await media?.item(id), let playback else { return }
        let controller = PlayerController(model: self, item: item, versionId: nil)
        player = controller
        await controller.start(localFile: nil, start: start, playback: playback, api: api)
    }

    func saveSettings() {
        settingsStore.save(settings)
        AppLog.verbose = settings.debugMode
    }

    private func scheduleUpdates() {
        Task { await checkUpdate(silent: true) }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkUpdate(silent: true) }
        }
    }

    func checkUpdate(silent: Bool) async {
        do {
            update = try await AppUpdater.latest(current: version)
            if update == nil && !silent { notice = L.t("OptiFin est à jour.") }
        } catch {
            if !silent { notice = L.t("Impossible de vérifier : connexion à GitHub indisponible.") }
        }
    }

    func selfTest() async {
        let resultURL = AppLog.directory.appendingPathComponent("controle.txt")
        func write(_ line: String) {
            let previous = (try? String(contentsOf: resultURL, encoding: .utf8)) ?? ""
            try? (previous + line + "\n").write(to: resultURL, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.createDirectory(at: AppLog.directory, withIntermediateDirectories: true)
        try? "".write(to: resultURL, atomically: true, encoding: .utf8)
        do {
            let serverURL = ProcessInfo.processInfo.environment["OPTIFIN_SERVER"] ?? "http://127.0.0.1:8097"
            let auth = AuthService(identity: identity)
            let server = try await auth.probe(serverURL)
            write("serveur \(server.name)")
            let session = try await auth.login(server, username: "lea", password: "demo")
            open(session)
            for _ in 0..<20 {
                if let home, !home.sections.isEmpty || !home.featured.isEmpty { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            guard let home, !home.sections.isEmpty || !home.featured.isEmpty else {
                write("ECHEC accueil vide")
                write("FIN")
                return
            }
            write("accueil \(home.sections.count) rangées")
            if let movie = home.sections.flatMap(\.items).first(where: { $0.kind.isPlayableVideo }) ?? home.featured.first {
                await play(movie, fromStart: true)
                let controller = player
                for _ in 0..<40 {
                    if controller?.firstFrame == true { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                for _ in 0..<40 {
                    if controller?.videoEmbedded == true { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                let surface = controller?.surfaceSize ?? .zero
                let engine = controller?.engine == .av ? "AVPlayer" : "mpv"
                if controller?.engine != .av {
                    write("ECHEC lecture · lecteur \(engine)")
                    write("FIN")
                    return
                }
                if controller?.firstFrame == true, controller?.videoEmbedded == true, surface.width >= 400, surface.height >= 200 {
                    write("lecture ok · \(engine) · surface \(Int(surface.width))x\(Int(surface.height))")
                } else if controller?.firstFrame == true {
                    write("ECHEC lecture · surface \(Int(surface.width))x\(Int(surface.height))")
                    write("FIN")
                    return
                } else {
                    let detail = controller?.error ?? (controller?.engine == .pending ? "lecteur absent" : "pas d’image")
                    write("ECHEC lecture · \(detail) · t=\(Int(controller?.position ?? -1))")
                    write("FIN")
                    return
                }
                await closePlayerAndWait()
            }
            write("FIN : tout est bon")
            NSApp.terminate(nil)
        } catch {
            write("ECHEC \(error.localizedDescription)")
            write("FIN")
        }
    }
}

struct AppUpdate: Equatable {
    var version: String
    var url: URL
    var sha256: String?
    var notes: String?
}

enum AppUpdater {
    static func latest(current: String) async throws -> AppUpdate? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/AL1X0/OptiFin/releases?per_page=20")!)
        request.setValue("OptiFin", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var best: AppUpdate?
        for release in releases {
            let tag = release["tag_name"] as? String ?? ""
            guard tag.hasPrefix("build-") else { continue }
            let assets = release["assets"] as? [[String: Any]] ?? []
            guard let asset = assets.first(where: { ($0["name"] as? String) == "OptiFin-macos.dmg" }),
                  let urlString = asset["browser_download_url"] as? String,
                  let url = URL(string: urlString) else { continue }
            let name = release["name"] as? String ?? tag
            let version = name.split(separator: " ").last.map(String.init) ?? current
            if version.compare(current, options: .numeric) == .orderedDescending {
                let digest = (asset["digest"] as? String)?.replacingOccurrences(of: "sha256:", with: "")
                let candidate = AppUpdate(version: version, url: url, sha256: digest, notes: release["body"] as? String)
                if best == nil || version.compare(best!.version, options: .numeric) == .orderedDescending { best = candidate }
            }
        }
        return best
    }
}
