import Foundation

package struct ClientIdentity: Sendable {
    package var clientName: String
    package var deviceName: String
    package var deviceId: String
    package var version: String
    package init(clientName: String, deviceName: String, deviceId: String, version: String) {
        self.clientName = clientName
        self.deviceName = deviceName
        self.deviceId = deviceId
        self.version = version
    }

    package func authorizationHeader(token: String?) -> String {
        func q(_ value: String) -> String {
            "\"\(value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value)\""
        }
        var header = "MediaBrowser Client=\(q(clientName)), Device=\(q(deviceName)), DeviceId=\(q(deviceId)), Version=\(q(version))"
        if let token, !token.isEmpty { header += ", Token=\(q(token))" }
        return header
    }
}

package enum Urls {
    package static func resolve(_ base: URL, _ path: String, query: [(String, String?)] = []) -> URL {
        var basePath = base.path
        if !basePath.hasSuffix("/") { basePath += "/" }
        var relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var existing = ""
        if let q = relative.firstIndex(of: "?") {
            existing = String(relative[relative.index(after: q)...])
            relative = String(relative[..<q])
        }
        var parts: [String] = []
        if !existing.isEmpty { parts.append(existing) }
        for (key, value) in query {
            guard let value else { continue }
            let ek = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            parts.append("\(ek)=\(ev)")
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = basePath + relative
        components.percentEncodedQuery = parts.isEmpty ? nil : parts.joined(separator: "&")
        return components.url ?? base
    }
}

/// Client HTTP Jellyfin : jeton dans l'en-tête, jamais dans l'URL.
package final class JellyfinClient: @unchecked Sendable {
    package static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 10
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    package let baseURL: URL
    package let identity: ClientIdentity
    private let token: @Sendable () -> String?
    package var onUnauthorized: (@Sendable () -> Void)?
    private let timeout: TimeInterval

    package init(baseURL: URL, identity: ClientIdentity, token: @escaping @Sendable () -> String? = { nil }, timeout: TimeInterval = 30) {
        self.baseURL = baseURL
        self.identity = identity
        self.token = token
        self.timeout = timeout
    }

    package func withPatience() -> JellyfinClient {
        let client = JellyfinClient(baseURL: baseURL, identity: identity, token: token, timeout: 90)
        client.onUnauthorized = onUnauthorized
        return client
    }

    package var authorizationHeader: String { identity.authorizationHeader(token: token()) }

    package func resolve(_ path: String, query: [(String, String?)] = []) -> URL {
        Urls.resolve(baseURL, path, query: query)
    }

    package func get<T: Decodable>(_ path: String, query: [(String, String?)] = []) async throws -> T {
        let data = try await send(method: "GET", path: path, query: query, body: nil)
        return try decode(data)
    }

    package func post<T: Decodable>(_ path: String, body: Data?, query: [(String, String?)] = []) async throws -> T {
        let data = try await send(method: "POST", path: path, query: query, body: body)
        return try decode(data)
    }

    package func post(_ path: String, body: Data? = nil, query: [(String, String?)] = []) async throws {
        _ = try await send(method: "POST", path: path, query: query, body: body)
    }

    package func delete<T: Decodable>(_ path: String) async throws -> T {
        let data = try await send(method: "DELETE", path: path, query: [], body: nil)
        return try decode(data)
    }

    package func delete(_ path: String) async throws {
        _ = try await send(method: "DELETE", path: path, query: [], body: nil)
    }

    package func getBytes(_ path: String, query: [(String, String?)] = []) async throws -> Data {
        try await send(method: "GET", path: path, query: query, body: nil, acceptJSON: false)
    }

    package func getResponse(_ path: String, from offset: Int64 = 0) async throws -> (HTTPURLResponse, URLSession.AsyncBytes) {
        var request = URLRequest(url: resolve(path))
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let (bytes, response) = try await Self.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ApiException(.unexpected) }
        if !(200...299).contains(http.statusCode) && http.statusCode != 206 {
            throw statusError(http.statusCode)
        }
        return (http, bytes)
    }

    package static func json<T: Encodable>(_ value: T) throws -> Data {
        try JellyfinJSON.encoder.encode(value)
    }

    package static func jsonObject(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        if data.isEmpty { throw ApiException(.unexpected, "Réponse vide") }
        do {
            let prepared = (try? JellyfinJSON.camelize(data)) ?? data
            return try JellyfinJSON.decoder.decode(T.self, from: prepared)
        } catch {
            throw ApiException(.unexpected, "Réponse illisible : \(error)")
        }
    }

    private func send(method: String, path: String, query: [(String, String?)], body: Data?, acceptJSON: Bool = true) async throws -> Data {
        let url = resolve(path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        if acceptJSON { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            AppLog.warn("http", "\(method) \(url.path) : \(error.localizedDescription)")
            throw ApiException.from(error)
        }
        guard let http = response as? HTTPURLResponse else { throw ApiException(.unexpected) }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        AppLog.debug("http", "\(method) \(url.path) → \(http.statusCode) (\(ms) ms)")
        if (200...299).contains(http.statusCode) { return data }
        if http.statusCode == 401, let token = token(), !token.isEmpty { onUnauthorized?() }
        throw statusError(http.statusCode)
    }

    private func statusError(_ status: Int) -> ApiException {
        switch status {
        case 401: return ApiException(.unauthorized, status: 401)
        case 403: return ApiException(.forbidden, status: 403)
        case 500...: return ApiException(.server, status: status)
        default: return ApiException(.unexpected, "HTTP \(status)", status: status)
        }
    }
}
