import Foundation

package enum GroupState: String, Sendable { case idle = "Idle", waiting = "Waiting", paused = "Paused", playing = "Playing" }
package enum SyncCommandKind: String, Sendable { case unpause = "Unpause", pause = "Pause", stop = "Stop", seek = "Seek" }

package struct GroupInfo: Sendable, Identifiable {
    package var id: String
    package var name: String
    package var state: GroupState
    package var participants: [String]
}

package struct SyncCommand: Sendable {
    package var kind: SyncCommandKind
    package var playlistItemId: String
    package var when: Date
    package var position: TimeInterval
    package var emittedAt: Date
}

package struct QueueItem: Sendable {
    package var itemId: String
    package var playlistItemId: String
}

package struct PlayQueue: Sendable {
    package var reason: String
    package var items: [QueueItem]
    package var playingIndex: Int
    package var start: TimeInterval
    package var isPlaying: Bool
    package var lastUpdate: Date
    package var current: QueueItem? { playingIndex >= 0 && playingIndex < items.count ? items[playingIndex] : nil }
}

package enum SyncPlayMessage: Sendable {
    case joined(GroupInfo)
    case left(String)
    case userJoined(String)
    case userLeft(String)
    case state(GroupState, String)
    case queue(PlayQueue)
    case command(SyncCommand)
    case error(String)
    case keepAlive(Int)
    case remotePlay(String, TimeInterval)
    case remoteCommand(String, TimeInterval?)
}

package enum SyncPlayParser {
    package static func parse(_ json: String) -> SyncPlayMessage? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["MessageType"] as? String else { return nil }
        let payload = root["Data"]
        switch type {
        case "ForceKeepAlive":
            return .keepAlive(payload as? Int ?? 60)
        case "SyncPlayCommand":
            guard let data = payload as? [String: Any] else { return nil }
            return .command(command(data))
        case "SyncPlayGroupUpdate":
            guard let update = payload as? [String: Any] else { return nil }
            return groupUpdate(update)
        case "Play":
            guard let data = payload as? [String: Any],
                  let ids = data["ItemIds"] as? [String], let id = ids.first, !id.isEmpty else { return nil }
            let command = data["PlayCommand"] as? String
            if command == nil || command == "PlayNow" {
                let ticks = (data["StartPositionTicks"] as? NSNumber)?.int64Value ?? 0
                return .remotePlay(id, TimeInterval(ticks) / 10_000_000)
            }
            return nil
        case "Playstate":
            guard let data = payload as? [String: Any], let command = data["Command"] as? String else { return nil }
            let seek = (data["SeekPositionTicks"] as? NSNumber).map { TimeInterval($0.int64Value) / 10_000_000 }
            return .remoteCommand(command, seek)
        default:
            return nil
        }
    }

    package static func groups(from data: Data) -> [GroupInfo] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.map(group)
    }

    private static func groupUpdate(_ update: [String: Any]) -> SyncPlayMessage? {
        let type = update["Type"] as? String
        let data = update["Data"]
        switch type {
        case "GroupJoined":
            guard let data = data as? [String: Any] else { return nil }
            return .joined(group(data))
        case "GroupLeft":
            return .left((data as? String) ?? (update["GroupId"] as? String) ?? "")
        case "UserJoined":
            return .userJoined(data as? String ?? "")
        case "UserLeft":
            return .userLeft(data as? String ?? "")
        case "StateUpdate":
            let data = data as? [String: Any] ?? [:]
            return .state(GroupState(rawValue: data["State"] as? String ?? "") ?? .idle, data["Reason"] as? String ?? "")
        case "PlayQueue":
            guard let data = data as? [String: Any] else { return nil }
            return .queue(queue(data))
        case "NotInGroup": return .error(L.t("Vous ne faites plus partie de cette soirée."))
        case "GroupDoesNotExist": return .error(L.t("Cette soirée n’existe plus."))
        case "CreateGroupDenied": return .error(L.t("Votre compte n’a pas le droit de créer une soirée (réglage SyncPlay du serveur)."))
        case "JoinGroupDenied": return .error(L.t("Votre compte n’a pas le droit de rejoindre une soirée (réglage SyncPlay du serveur)."))
        case "LibraryAccessDenied": return .error(L.t("Un participant n’a pas accès à ce titre dans ses bibliothèques."))
        default: return nil
        }
    }

    package static func group(_ data: [String: Any]) -> GroupInfo {
        GroupInfo(
            id: data["GroupId"] as? String ?? "",
            name: data["GroupName"] as? String ?? L.t("Soirée"),
            state: GroupState(rawValue: data["State"] as? String ?? "") ?? .idle,
            participants: (data["Participants"] as? [String]) ?? []
        )
    }

    package static func command(_ data: [String: Any]) -> SyncCommand {
        SyncCommand(
            kind: SyncCommandKind(rawValue: data["Command"] as? String ?? "") ?? .stop,
            playlistItemId: data["PlaylistItemId"] as? String ?? "",
            when: date(data["When"]),
            position: TimeInterval((data["PositionTicks"] as? NSNumber)?.int64Value ?? 0) / 10_000_000,
            emittedAt: date(data["EmittedAt"])
        )
    }

    package static func queue(_ data: [String: Any]) -> PlayQueue {
        let playlist = (data["Playlist"] as? [[String: Any]] ?? []).map {
            QueueItem(itemId: $0["ItemId"] as? String ?? "", playlistItemId: $0["PlaylistItemId"] as? String ?? "")
        }
        return PlayQueue(
            reason: data["Reason"] as? String ?? "",
            items: playlist,
            playingIndex: data["PlayingItemIndex"] as? Int ?? -1,
            start: TimeInterval((data["StartPositionTicks"] as? NSNumber)?.int64Value ?? 0) / 10_000_000,
            isPlaying: data["IsPlaying"] as? Bool ?? false,
            lastUpdate: date(data["LastUpdate"])
        )
    }

    private static func date(_ value: Any?) -> Date {
        guard let raw = value as? String, let date = JellyfinJSON.parseDate(raw) else { return Date() }
        return date
    }
}

/// Horloge du serveur façon NTP : on garde l'échantillon au plus court aller-retour.
package final class TimeSync: @unchecked Sendable {
    private var samples: [(offset: TimeInterval, delay: TimeInterval)] = []
    private let gate = NSLock()
    private(set) var offset: TimeInterval = 0
    private(set) var roundTrip: TimeInterval = 0

    package func addSample(t0: Date, t1: Date, t2: Date, t3: Date) {
        let offset = ((t1.timeIntervalSince(t0)) + (t2.timeIntervalSince(t3))) / 2
        var delay = t3.timeIntervalSince(t0) - t2.timeIntervalSince(t1)
        if delay < 0 { delay = 0 }
        gate.lock()
        samples.append((offset, delay))
        if samples.count > 8 { samples.removeFirst() }
        if let best = samples.min(by: { $0.delay < $1.delay }) {
            self.offset = best.offset
            roundTrip = best.delay
        }
        gate.unlock()
    }

    package var serverNow: Date { Date().addingTimeInterval(offset) }
    package func toLocal(_ server: Date) -> Date { server.addingTimeInterval(-offset) }
}

package final class SyncPlayClient: @unchecked Sendable {
    private let api: JellyfinClient
    private var task: URLSessionWebSocketTask?
    private var keepAlive: Task<Void, Never>?
    package var onMessage: (@Sendable (SyncPlayMessage) -> Void)?
    package let clock = TimeSync()

    package init(api: JellyfinClient) { self.api = api }

    package func connect() {
        disconnect()
        var components = URLComponents(url: api.resolve("socket"), resolvingAgainstBaseURL: false)!
        components.scheme = api.baseURL.scheme == "https" ? "wss" : "ws"
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue(api.authorizationHeader, forHTTPHeaderField: "Authorization")
        let socket = JellyfinClient.session.webSocketTask(with: request)
        task = socket
        socket.resume()
        listen()
        Task { await syncClock() }
    }

    package func disconnect() {
        keepAlive?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func listen() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                if let message = SyncPlayParser.parse(text) {
                    if case .keepAlive(let seconds) = message { self.startKeepAlive(seconds) }
                    self.onMessage?(message)
                }
                self.listen()
            case .success(.data(let data)):
                if let text = String(data: data, encoding: .utf8), let message = SyncPlayParser.parse(text) {
                    self.onMessage?(message)
                }
                self.listen()
            case .failure:
                break
            @unknown default:
                break
            }
        }
    }

    private func startKeepAlive(_ seconds: Int) {
        keepAlive?.cancel()
        keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(5, seconds / 2)) * 1_000_000_000)
                let payload = #"{"MessageType":"KeepAlive"}"#
                try? await task?.send(.string(payload))
            }
        }
    }

    package func syncClock() async {
        let t0 = Date()
        guard let data = try? await api.getBytes("GetUtcTime"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let received = json["RequestReceptionTime"] as? String,
              let sent = json["ResponseTransmissionTime"] as? String,
              let t1 = JellyfinJSON.parseDate(received),
              let t2 = JellyfinJSON.parseDate(sent) else { return }
        clock.addSample(t0: t0, t1: t1, t2: t2, t3: Date())
    }

    package func list() async throws -> [GroupInfo] {
        SyncPlayParser.groups(from: try await api.getBytes("SyncPlay/List"))
    }

    package func create(name: String) async throws {
        try await api.post("SyncPlay/New", body: try JellyfinClient.jsonObject(["GroupName": name]))
    }

    package func join(_ id: String) async throws {
        try await api.post("SyncPlay/Join", body: try JellyfinClient.jsonObject(["GroupId": id]))
    }

    package func leave() async throws { try await api.post("SyncPlay/Leave") }

    package func setQueue(itemId: String, start: TimeInterval) async throws {
        try await api.post("SyncPlay/SetNewQueue", body: try JellyfinClient.jsonObject([
            "PlayingQueue": [itemId],
            "PlayingItemPosition": 0,
            "StartPositionTicks": Int64(start * 10_000_000),
        ]))
    }

    package func unpause() async throws { try await api.post("SyncPlay/Unpause") }
    package func pause() async throws { try await api.post("SyncPlay/Pause") }
    package func seek(_ position: TimeInterval) async throws {
        try await api.post("SyncPlay/Seek", body: try JellyfinClient.jsonObject(["PositionTicks": Int64(position * 10_000_000)]))
    }
    package func stop() async throws { try await api.post("SyncPlay/Stop") }
}
