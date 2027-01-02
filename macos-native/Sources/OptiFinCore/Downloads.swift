import Foundation

package enum DownloadStatus: String, Codable, Sendable { case queued, running, paused, complete, failed }

package struct DownloadRecord: Codable, Sendable, Identifiable {
    package var itemId: String
    package var accountId: String
    package var mediaSourceId: String?
    package var name: String
    package var subtitle: String?
    package var fileName: String
    package var itemJSON: String
    package var totalBytes: Int64
    package var doneBytes: Int64
    package var status: DownloadStatus
    package var error: String?
    package var localPositionTicks: Int64?
    package var localWatchedAt: Date?
    package var positionUnsent = false
    package var id: String { itemId }
}

/// Téléchargements hors ligne : un fichier à la fois, reprise Range, fichier d'origine.
package actor DownloadManager {
    private let directory: URL
    private let indexURL: URL
    private var records: [DownloadRecord]
    private var api: JellyfinClient?
    private var account: String?
    private var userId: String?
    private var worker: Task<Void, Never>?
    private var pumping = false
    package var onChange: (@Sendable () -> Void)?

    package init(directory: URL) {
        self.directory = directory
        indexURL = directory.appendingPathComponent("downloads.json")
        records = Self.load(indexURL)
    }

    package func setChangeHandler(_ handler: @escaping @Sendable () -> Void) { onChange = handler }

    private static func load(_ url: URL) -> [DownloadRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            var records = try JSONDecoder().decode([DownloadRecord].self, from: data)
            for index in records.indices where records[index].status == .running { records[index].status = .queued }
            return records
        } catch {
            AppLog.warn("downloads", "Liste illisible : \(error.localizedDescription)")
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("bak"))
            return []
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    package func attach(api: JellyfinClient?, accountId: String?, userId: String?) {
        self.api = api
        account = accountId
        self.userId = userId
        pump()
        if api != nil, userId != nil { Task { await syncPositions() } }
    }

    package func recordsForAccount() -> [DownloadRecord] {
        records.filter { $0.accountId == account }
    }

    package func find(_ itemId: String) -> DownloadRecord? {
        records.first { $0.itemId == itemId && $0.accountId == account }
    }

    package func path(of record: DownloadRecord) -> URL { directory.appendingPathComponent(record.fileName) }

    package func completedFile(_ itemId: String, mediaSourceId: String? = nil) -> URL? {
        guard let record = find(itemId), record.status == .complete else { return nil }
        if let mediaSourceId, let stored = record.mediaSourceId, stored != mediaSourceId { return nil }
        let url = path(of: record)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    package static func item(of record: DownloadRecord) -> MediaItem? {
        guard let data = record.itemJSON.data(using: .utf8),
              let prepared = ((try? JellyfinJSON.camelize(data)) ?? data) as Data?,
              let dto = try? JellyfinJSON.decoder.decode(BaseItemDto.self, from: prepared) else { return nil }
        var item = MediaMapper.fromDto(dto)
        if let ticks = record.localPositionTicks {
            let finished = (item.runTimeTicks ?? 0) > 0 && ticks >= (item.runTimeTicks ?? 0) * 9 / 10
            item.user.positionTicks = finished ? 0 : ticks
            item.user.played = item.user.played || finished
        }
        return item
    }

    package func enqueue(_ dto: BaseItemDto, mediaSourceId: String? = nil) {
        guard let account, !records.contains(where: { $0.itemId == dto.id && $0.accountId == account }) else { return }
        let source = (mediaSourceId.flatMap { id in dto.mediaSources?.first { $0.id == id } }) ?? dto.mediaSources?.first
        let container = source?.container?.split(separator: ",").first.map(String.init) ?? "mkv"
        let item = MediaMapper.fromDto(dto)
        let json = (try? String(data: JellyfinJSON.encoder.encode(dto), encoding: .utf8)) ?? "{}"
        records.append(DownloadRecord(
            itemId: dto.id,
            accountId: account,
            mediaSourceId: source?.id ?? mediaSourceId,
            name: item.kind == .episode ? (item.seriesName ?? item.name) : item.name,
            subtitle: item.kind == .episode ? "\(item.episodeLabel ?? "") · \(item.name)" : item.year.map(String.init),
            fileName: "\(dto.id).\(container)",
            itemJSON: json,
            totalBytes: source?.size ?? 0,
            doneBytes: 0,
            status: .queued
        ))
        save()
        onChange?()
        pump()
    }

    package func pause(_ itemId: String) {
        guard let index = records.firstIndex(where: { $0.itemId == itemId && $0.accountId == account }) else { return }
        guard records[index].status == .queued || records[index].status == .running else { return }
        records[index].status = .paused
        save()
        onChange?()
        worker?.cancel()
    }

    package func resume(_ itemId: String) {
        guard let index = records.firstIndex(where: { $0.itemId == itemId && $0.accountId == account }) else { return }
        guard records[index].status == .paused || records[index].status == .failed else { return }
        records[index].status = .queued
        records[index].error = nil
        save()
        onChange?()
        pump()
    }

    package func delete(_ itemId: String) {
        guard let index = records.firstIndex(where: { $0.itemId == itemId && $0.accountId == account }) else { return }
        let record = records.remove(at: index)
        for url in [path(of: record), path(of: record).appendingPathExtension("part")] {
            try? FileManager.default.removeItem(at: url)
        }
        save()
        onChange?()
        pump()
    }

    package func savePosition(itemId: String, position: TimeInterval) {
        guard let index = records.firstIndex(where: { $0.itemId == itemId && $0.accountId == account }) else { return }
        records[index].localPositionTicks = Int64(position * 10_000_000)
        records[index].localWatchedAt = Date()
        records[index].positionUnsent = true
        save()
    }

    package func nextDownloaded(_ episode: MediaItem) -> MediaItem? {
        adjacent(episode, after: true)
    }

    package func previousDownloaded(_ episode: MediaItem) -> MediaItem? {
        adjacent(episode, after: false)
    }

    private func adjacent(_ episode: MediaItem, after: Bool) -> MediaItem? {
        guard let seriesId = episode.seriesId else { return nil }
        let items = records.filter { $0.accountId == account && $0.status == .complete }.compactMap(Self.item(of:))
            .filter { $0.seriesId == seriesId }
        let key = (episode.parentIndexNumber ?? 0, episode.indexNumber ?? 0)
        let filtered = items.filter {
            let other = ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0)
            return after ? other > key : other < key
        }
        return filtered.sorted {
            let a = ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0)
            let b = ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0)
            return after ? a < b : a > b
        }.first
    }

    package func syncPositions() async {
        guard let api, let userId else { return }
        let pending = records.filter { $0.accountId == account && $0.positionUnsent }
        for record in pending {
            do {
                let result: BaseItemDtoQueryResult = try await api.get("Users/\(userId)/Items", query: [
                    ("Ids", record.itemId), ("EnableImages", "false"), ("EnableTotalRecordCount", "false"),
                ])
                let dto = result.items?.first
                guard let index = records.firstIndex(where: { $0.itemId == record.itemId && $0.accountId == record.accountId }) else { continue }
                if let remote = dto?.userData?.lastPlayedDate, let local = records[index].localWatchedAt, remote > local {
                    records[index].localPositionTicks = dto?.userData?.playbackPositionTicks ?? 0
                } else if dto != nil, let ticks = records[index].localPositionTicks {
                    let report = PlaybackReportDto(itemId: record.itemId, mediaSourceId: record.mediaSourceId ?? record.itemId, positionTicks: ticks)
                    try await api.post("Sessions/Playing/Stopped", body: try JellyfinClient.json(report))
                }
                records[index].positionUnsent = false
                save()
            } catch {
                AppLog.debug("downloads", "Positions non envoyées : \(error.localizedDescription)")
                return
            }
        }
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        worker = Task { await runQueue() }
    }

    private func runQueue() async {
        while !Task.isCancelled {
            guard let api, let index = records.firstIndex(where: { $0.accountId == account && $0.status == .queued }) else {
                pumping = false
                return
            }
            records[index].status = .running
            save()
            onChange?()
            await download(index: index, api: api)
            save()
            onChange?()
        }
        pumping = false
    }

    private func download(index: Int, api: JellyfinClient) async {
        let record = records[index]
        let destination = path(of: record)
        let part = destination.appendingPathExtension("part")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var offset = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
            var stream = "Videos/\(record.itemId)/stream?static=true"
            if let mediaSourceId = record.mediaSourceId {
                stream += "&mediaSourceId=\(mediaSourceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mediaSourceId)"
            }
            let response: HTTPURLResponse
            let bytes: URLSession.AsyncBytes
            do {
                (response, bytes) = try await api.getResponse(stream, from: offset)
            } catch let error as ApiException where error.status == 416 && offset > 0 {
                try? FileManager.default.removeItem(at: part)
                offset = 0
                (response, bytes) = try await api.getResponse(stream, from: 0)
            }
            if response.statusCode != 206 { offset = 0 }
            if let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) {
                records[index].totalBytes = offset + length
            }
            records[index].doneBytes = offset
            if !FileManager.default.fileExists(atPath: part.path) || offset == 0 {
                FileManager.default.createFile(atPath: part.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: part)
            if offset > 0 { try handle.seekToEnd() } else { try handle.truncate(atOffset: 0) }
            var buffer = Data()
            buffer.reserveCapacity(1 << 16)
            var lastNotice = Date()
            for try await byte in bytes {
                if records[index].status == .paused || Task.isCancelled { break }
                buffer.append(byte)
                if buffer.count >= 1 << 16 {
                    try handle.write(contentsOf: buffer)
                    records[index].doneBytes += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if Date().timeIntervalSince(lastNotice) > 0.4 {
                        lastNotice = Date()
                        onChange?()
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                records[index].doneBytes += Int64(buffer.count)
            }
            try handle.close()
            if records[index].status == .paused {
                return
            }
            if Task.isCancelled {
                if records[index].status == .running { records[index].status = .queued }
                return
            }
            if records[index].totalBytes > 0 && records[index].doneBytes < records[index].totalBytes {
                throw ApiException(.unexpected, "Fichier incomplet")
            }
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: part, to: destination)
            records[index].totalBytes = records[index].doneBytes
            records[index].status = .complete
            AppLog.info("downloads", "Téléchargé : \(record.name)")
        } catch is CancellationError {
            if records[index].status == .running { records[index].status = .queued }
        } catch {
            if records[index].status == .paused { return }
            AppLog.warn("downloads", "Échec de « \(record.name) » : \(error.localizedDescription)")
            records[index].status = .failed
            records[index].error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }
}
