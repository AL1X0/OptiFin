import Foundation

package struct RequestsTab: Sendable {
    package var title: String
    package var pages: [String]
}

package struct RequestsApi: Sendable {
    package let client: JellyfinClient
    package init(client: JellyfinClient) { self.client = client }

    package func describe() async throws -> [String: Any]? {
        do {
            let data = try await client.withPatience().getBytes("AskFin/App")
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch let error as ApiException where (error.status ?? 0) >= 400 && (error.status ?? 0) < 500 && error.status != 401 && error.status != 408 && error.status != 429 {
            return nil
        }
    }

    package func page(_ name: String) async throws -> [String: Any] {
        let data = try await client.withPatience().getBytes("AskFin/App/Page/\(name)")
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    package func news() async throws -> [String: Any] {
        let data = try await client.withPatience().getBytes("AskFin/App/News")
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    package func act(_ name: String, values: [String: Any]) async throws -> [String: Any] {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let data: Data = try await client.withPatience().post("AskFin/App/Do/\(encoded)", body: try JellyfinClient.jsonObject(values))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

package struct RemoteDevice: Sendable, Identifiable {
    package var sessionId: String
    package var name: String
    package var client: String?
    package var nowPlayingId: String?
    package var nowPlaying: String?
    package var position: TimeInterval
    package var runtime: TimeInterval?
    package var paused: Bool
    package var id: String { sessionId }
}

package struct RemoteControlClient: Sendable {
    package let api: JellyfinClient
    package let userId: String

    package static func register(_ api: JellyfinClient) async {
        let body: [String: Any] = [
            "PlayableMediaTypes": ["Video"],
            "SupportedCommands": ["Play", "Playstate"],
            "SupportsMediaControl": true,
            "SupportsPersistentIdentifier": true,
        ]
        try? await api.post("Sessions/Capabilities/Full", body: try? JellyfinClient.jsonObject(body))
    }

    package func devices() async throws -> [RemoteDevice] {
        let data = try await api.getBytes("Sessions", query: [("controllableByUserId", userId), ("activeWithinSeconds", "960")])
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.compactMap { session in
            guard let id = session["Id"] as? String, session["DeviceId"] as? String != api.identity.deviceId else { return nil }
            guard session["SupportsRemoteControl"] as? Bool == true else { return nil }
            if let types = session["PlayableMediaTypes"] as? [String], !types.isEmpty, !types.contains("Video") { return nil }
            let playing = session["NowPlayingItem"] as? [String: Any]
            let state = session["PlayState"] as? [String: Any]
            return RemoteDevice(
                sessionId: id,
                name: (session["DeviceName"] as? String) ?? (session["Client"] as? String) ?? id,
                client: session["Client"] as? String,
                nowPlayingId: playing?["Id"] as? String,
                nowPlaying: playing?["Name"] as? String,
                position: TimeInterval((state?["PositionTicks"] as? NSNumber)?.int64Value ?? 0) / 10_000_000,
                runtime: (playing?["RunTimeTicks"] as? NSNumber).map { TimeInterval($0.int64Value) / 10_000_000 },
                paused: state?["IsPaused"] as? Bool ?? false
            )
        }
    }

    package func play(sessionId: String, itemId: String, start: TimeInterval) async throws {
        try await api.post("Sessions/\(sessionId)/Playing", body: nil, query: [
            ("playCommand", "PlayNow"), ("itemIds", itemId), ("startPositionTicks", "\(Int64(start * 10_000_000))"),
        ])
    }

    package func command(sessionId: String, _ command: String, seek: TimeInterval? = nil) async throws {
        var query: [(String, String?)] = []
        if let seek { query.append(("seekPositionTicks", "\(Int64(seek * 10_000_000))")) }
        try await api.post("Sessions/\(sessionId)/Playing/\(command)", body: nil, query: query)
    }
}
