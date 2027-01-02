import Foundation

package struct JellyfinServer: Sendable, Equatable {
    package var id: String
    package var name: String
    package var baseURL: URL
    package var version: String
}

package struct Account: Sendable, Equatable {
    package var serverId: String
    package var userId: String
    package var userName: String
    package var avatarTag: String?
    package var id: String { "\(serverId):\(userId)" }
}

package struct PublicUser: Sendable, Identifiable {
    package var id: String
    package var name: String
    package var avatarTag: String?
    package var hasPassword: Bool
}

package struct ActiveSession: Sendable {
    package var server: JellyfinServer
    package var account: Account
    package var token: String
    package init(server: JellyfinServer, account: Account, token: String) {
        self.server = server
        self.account = account
        self.token = token
    }
}

package struct DiscoveredServer: Sendable, Identifiable, Equatable {
    package var id: String
    package var name: String
    package var address: URL
    package init(id: String, name: String, address: URL) {
        self.id = id
        self.name = name
        self.address = address
    }
}

package struct QuickConnectTicket: Sendable {
    package var code: String
    package var secret: String
}

package enum ServerAddress {
    package static let defaultHTTPPort = 8096

    package static func candidates(_ input: String) -> [URL] {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }
        let hasScheme = raw.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil
        while raw.hasSuffix("/") { raw.removeLast() }
        if hasScheme {
            guard let url = URL(string: raw), let scheme = url.scheme, scheme == "http" || scheme == "https", url.host != nil else { return [] }
            return [normalize(url)]
        }
        guard let https = URL(string: "https://" + raw), https.host != nil, let http = URL(string: "http://" + raw) else { return [] }
        var result = [normalize(https), normalize(http)]
        if !hasExplicitPort(raw), var components = URLComponents(url: http, resolvingAgainstBaseURL: false) {
            components.port = defaultHTTPPort
            if let url = components.url { result.append(normalize(url)) }
        }
        return result
    }

    package static func normalize(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = url.scheme?.lowercased()
        components.host = url.host?.lowercased()
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        components.query = nil
        components.fragment = nil
        if let scheme = components.scheme, let port = components.port {
            if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) { components.port = nil }
        }
        return components.url ?? url
    }

    package static func parseVersion(_ version: String?) -> (Int, Int, Int)? {
        guard let version else { return nil }
        let pattern = #"^(\d+)\.(\d+)(?:\.(\d+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: version, range: NSRange(version.startIndex..., in: version)) else { return nil }
        func group(_ index: Int) -> Int {
            guard match.range(at: index).location != NSNotFound, let range = Range(match.range(at: index), in: version) else { return 0 }
            return Int(version[range]) ?? 0
        }
        return (group(1), group(2), group(3))
    }

    package static func isSupportedVersion(_ version: String?) -> Bool {
        guard let parsed = parseVersion(version) else { return false }
        if parsed.0 != 10 { return parsed.0 > 10 }
        return parsed.1 >= 9
    }

    private static func hasExplicitPort(_ hostAndPath: String) -> Bool {
        let authority = hostAndPath.split(separator: "/", maxSplits: 1)[0]
        if authority.hasPrefix("[") {
            if let close = authority.firstIndex(of: "]") {
                let next = authority.index(after: close)
                return next < authority.endIndex && authority[next] == ":"
            }
            return false
        }
        return authority.contains(":")
    }
}

package final class AuthService: Sendable {
    package let identity: ClientIdentity
    package init(identity: ClientIdentity) { self.identity = identity }

    private func client(_ url: URL, token: String? = nil) -> JellyfinClient {
        JellyfinClient(baseURL: url, identity: identity, token: { token })
    }

    package func probe(_ input: String) async throws -> JellyfinServer {
        let candidates = ServerAddress.candidates(input)
        guard !candidates.isEmpty else { throw ApiException(.unreachable) }
        var last: ApiException?
        for url in candidates {
            do { return try await probeOne(url) }
            catch let error as ApiException where error.kind != .unsupportedVersion {
                last = error.kind == .unexpected ? ApiException(.notJellyfin) : error
            }
        }
        throw last ?? ApiException(.unreachable)
    }

    private func probeOne(_ url: URL) async throws -> JellyfinServer {
        let info: PublicSystemInfo = try await client(url).get("System/Info/Public")
        if info.id == nil || (info.productName != nil && info.productName != "Jellyfin Server") {
            throw ApiException(.notJellyfin)
        }
        guard ServerAddress.isSupportedVersion(info.version) else {
            throw ApiException(.unsupportedVersion, info.version ?? "?")
        }
        let name = (info.serverName?.isEmpty == false) ? info.serverName! : (url.host ?? url.absoluteString)
        return JellyfinServer(id: info.id!, name: name, baseURL: url, version: info.version!)
    }

    package func publicUsers(_ server: JellyfinServer) async -> [PublicUser] {
        do {
            let users: [UserDto] = try await client(server.baseURL).get("Users/Public")
            return users.map { PublicUser(id: $0.id, name: $0.name ?? "", avatarTag: $0.primaryImageTag, hasPassword: $0.hasPassword ?? true) }
        } catch {
            return []
        }
    }

    package func login(_ server: JellyfinServer, username: String, password: String) async throws -> ActiveSession {
        let body = try JellyfinClient.json(AuthenticateUserByName(username: username, pw: password))
        let result: AuthenticationResult = try await client(server.baseURL).post("Users/AuthenticateByName", body: body)
        return try session(server, result)
    }

    package func quickConnectEnabled(_ server: JellyfinServer) async -> Bool {
        do {
            let data = try await client(server.baseURL).getBytes("QuickConnect/Enabled")
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        } catch {
            return false
        }
    }

    package func initiateQuickConnect(_ server: JellyfinServer) async throws -> QuickConnectTicket {
        do {
            let result: QuickConnectResult = try await client(server.baseURL).post("QuickConnect/Initiate", body: nil)
            guard let code = result.code, let secret = result.secret else { throw ApiException(.unexpected, "Quick Connect sans code") }
            return QuickConnectTicket(code: code, secret: secret)
        } catch let error as ApiException where error.kind == .unauthorized {
            throw ApiException(.quickConnectDisabled)
        }
    }

    package func awaitQuickConnect(_ server: JellyfinServer, ticket: QuickConnectTicket) async throws -> ActiveSession {
        let client = client(server.baseURL)
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                let state: QuickConnectResult = try await client.get("QuickConnect/Connect", query: [("secret", ticket.secret)])
                if state.authenticated == true {
                    let body = try JellyfinClient.json(QuickConnectDto(secret: ticket.secret))
                    let result: AuthenticationResult = try await client.post("Users/AuthenticateWithQuickConnect", body: body)
                    return try session(server, result)
                }
            } catch let error as ApiException where error.kind == .unexpected || error.kind == .unauthorized {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // erreur passagère
            }
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
        throw ApiException(.timeout, "Quick Connect expiré")
    }

    package func logout(_ session: ActiveSession) async {
        try? await client(session.server.baseURL, token: session.token).post("Sessions/Logout")
    }

    private func session(_ server: JellyfinServer, _ result: AuthenticationResult) throws -> ActiveSession {
        guard let user = result.user, let token = result.accessToken, !token.isEmpty else {
            throw ApiException(.unexpected, "Réponse d’authentification incomplète")
        }
        return ActiveSession(
            server: server,
            account: Account(serverId: server.id, userId: user.id, userName: user.name ?? "", avatarTag: user.primaryImageTag),
            token: token
        )
    }
}

package enum ServerDiscovery {
    package static func discover(timeout: TimeInterval = 3) async -> [DiscoveredServer] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: discoverSync(timeout: timeout))
            }
        }
    }

    private static func discoverSync(timeout: TimeInterval) -> [DiscoveredServer] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(7359).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_BROADCAST)
        let payload = Array("who is JellyfinServer?".utf8)
        _ = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                payload.withUnsafeBytes { buffer in
                    sendto(fd, buffer.baseAddress, buffer.count, 0, sock, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var found: [String: DiscoveredServer] = [:]
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { continue }
            if let server = parse(Data(buffer.prefix(Int(n)))), found[server.id] == nil {
                found[server.id] = server
            }
        }
        return Array(found.values)
    }

    package static func parse(_ data: Data) -> DiscoveredServer? {
        let prepared = (try? JellyfinJSON.camelize(data)) ?? data
        guard let response = try? JellyfinJSON.decoder.decode(DiscoveryResponse.self, from: prepared),
              let id = response.id, !id.isEmpty, let address = response.address,
              let url = ServerAddress.candidates(address).first else { return nil }
        let name = (response.name?.isEmpty == false) ? response.name! : (url.host ?? address)
        return DiscoveredServer(id: id, name: name, address: url)
    }
}

package struct StoredAccount: Codable, Sendable, Identifiable {
    package var serverId: String
    package var serverName: String
    package var baseURL: String
    package var serverVersion: String
    package var userId: String
    package var userName: String
    package var avatarTag: String?
    package var lastUsed: Date
    package var id: String { "\(serverId):\(userId)" }
    package init(serverId: String, serverName: String, baseURL: String, serverVersion: String, userId: String, userName: String, avatarTag: String?, lastUsed: Date) {
        self.serverId = serverId
        self.serverName = serverName
        self.baseURL = baseURL
        self.serverVersion = serverVersion
        self.userId = userId
        self.userName = userName
        self.avatarTag = avatarTag
        self.lastUsed = lastUsed
    }
    package var server: JellyfinServer { JellyfinServer(id: serverId, name: serverName, baseURL: URL(string: baseURL)!, version: serverVersion) }
    package var account: Account { Account(serverId: serverId, userId: userId, userName: userName, avatarTag: avatarTag) }
}

package struct AccountFile: Codable {
    package var version: Int = 1
    package var activeId: String?
    package var accounts: [StoredAccount] = []
    package var deviceId: String?
}

/// Comptes sur disque, jetons dans un fichier privé. Jamais de mot de passe.
package final class AccountStore: @unchecked Sendable {
    private let url: URL
    private let gate = NSLock()

    package init(directory: URL = AppLog.directory) {
        url = directory.appendingPathComponent("accounts.json")
    }

    package func load() -> AccountFile {
        gate.lock(); defer { gate.unlock() }
        guard let data = try? Data(contentsOf: url) else { return AccountFile() }
        do {
            return try JSONDecoder().decode(AccountFile.self, from: data)
        } catch {
            AppLog.warn("auth", "Comptes illisibles, copie gardée : \(error.localizedDescription)")
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("bak"))
            return AccountFile()
        }
    }

    package func save(_ file: AccountFile) {
        gate.lock(); defer { gate.unlock() }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.appendingPathExtension("tmp")
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.moveItem(at: tmp, to: url)
        }
    }

    package func token(for accountId: String) -> String? {
        Keychain.read(account: accountId)
    }

    package func setToken(_ token: String, for accountId: String) {
        Keychain.write(account: accountId, value: token)
    }

    package func deleteToken(for accountId: String) {
        Keychain.delete(account: accountId)
    }
}

package enum Keychain {
    package static let service = "app.optifin.optifin"

    /// Une signature ad hoc change à chaque build. Le trousseau de session redemande alors
    /// le mot de passe et bloque le lancement. Le jeton reste dans un fichier privé au compte.
    private static var folder: URL {
        AppLog.directory.appendingPathComponent("tokens", isDirectory: true)
    }

    private static func file(for account: String) -> URL {
        let safe = account.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == ":" }
        return folder.appendingPathComponent(safe.isEmpty ? "token" : safe)
    }

    package static func write(account: String, value: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = file(for: account)
        try? Data(value.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    package static func read(account: String) -> String? {
        guard let data = try? Data(contentsOf: file(for: account)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    package static func delete(account: String) {
        try? FileManager.default.removeItem(at: file(for: account))
    }
}
