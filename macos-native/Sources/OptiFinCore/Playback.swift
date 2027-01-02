import Foundation

package enum PlayMethod: String, Sendable {
    case directPlay = "DirectPlay"
    case directStream = "DirectStream"
    case transcode = "Transcode"

    package var label: String {
        switch self {
        case .directPlay: return L.t("Lecture directe")
        case .directStream: return "Remux"
        case .transcode: return L.t("Transcodage")
        }
    }
}

package enum TrackType: Sendable { case audio, subtitle }

package struct MediaTrack: Sendable, Identifiable, Equatable {
    package var index: Int
    package var type: TrackType
    package var label: String
    package var language: String?
    package var codec: String?
    package var isDefault = false
    package var isForced = false
    package var isExternal = false
    package var isTextBased = true
    package var deliveryUrl: String?
    package var channels: Int?
    package var id: Int { index }
}

package struct TrackSet: Sendable, Equatable {
    package var audio: [MediaTrack]
    package var subtitles: [MediaTrack]
    package var audioIndex: Int?
    package var subtitleIndex: Int?
}

package struct PlaybackPlan: Sendable {
    package var itemId: String
    package var mediaSourceId: String
    package var playSessionId: String?
    package var method: PlayMethod
    package var streamURL: URL
    package var audioTracks: [MediaTrack] = []
    package var subtitleTracks: [MediaTrack] = []
    package var audioIndex: Int?
    package var subtitleIndex: Int?
    package var container: String?
    package var bitrate: Int64?
    package var videoCodec: String?
    package var videoRangeType: String?
    package var start: TimeInterval = 0
    package var runtime: TimeInterval?

    package var currentAudio: MediaTrack? { audioTracks.first { $0.index == audioIndex } }
    package var currentSubtitle: MediaTrack? { subtitleTracks.first { $0.index == subtitleIndex } }

    /// Rang mpv d'une piste intégrée (1 = première piste de ce type).
    package func mpvId(_ track: MediaTrack) -> Int? {
        if track.isExternal { return nil }
        let list = track.type == .audio ? audioTracks : subtitleTracks
        var rank = 0
        for item in list.filter({ !$0.isExternal }).sorted(by: { $0.index < $1.index }) {
            rank += 1
            if item.index == track.index { return rank }
        }
        return nil
    }
}

package enum SegmentType: Sendable { case intro, recap, preview, commercial, outro }

package struct MediaSegment: Sendable {
    package var type: SegmentType
    package var start: TimeInterval
    package var end: TimeInterval

    package var skipLabel: String {
        switch type {
        case .intro: return L.t("Passer l’intro")
        case .recap: return L.t("Passer le récapitulatif")
        case .preview: return L.t("Passer l’aperçu")
        case .commercial: return L.t("Passer la publicité")
        case .outro: return L.t("Passer le générique")
        }
    }

    package var isSkippable: Bool { end - start >= 3 }
    package func contains(_ position: TimeInterval) -> Bool { position >= start && position < end }
}

package struct Chapter: Sendable, Identifiable {
    package var index: Int
    package var start: TimeInterval
    package var name: String
    package var imageTag: String?
    package var id: Int { index }
}

package struct TrickplayManifest: Sendable {
    package var width: Int
    package var height: Int
    package var tileWidth: Int
    package var tileHeight: Int
    package var thumbnailCount: Int
    package var interval: TimeInterval

    package func tile(at position: TimeInterval) -> (sheet: Int, column: Int, row: Int) {
        let last = max(0, thumbnailCount - 1)
        let index = min(last, max(0, Int(position * 1000 / max(1, interval * 1000))))
        let tileW = max(1, tileWidth)
        let tileH = max(1, tileHeight)
        let perSheet = tileW * tileH
        let inSheet = index % perSheet
        return (index / perSheet, inSheet % tileW, inSheet / tileW)
    }
}

package struct PlaybackExtras: Sendable {
    package var chapters: [Chapter]
    package var segments: [MediaSegment]
    package var nextEpisode: MediaItem?
    package var trickplay: TrickplayManifest?
    package var previousEpisode: MediaItem?

    package static let empty = PlaybackExtras(chapters: [], segments: [], nextEpisode: nil, trickplay: nil, previousEpisode: nil)

    package func chapter(at position: TimeInterval) -> Chapter? {
        chapters.last { $0.start <= position }
    }

    package func skippable(at position: TimeInterval) -> MediaSegment? {
        for segment in segments {
            guard segment.isSkippable, segment.contains(position) else { continue }
            if segment.end - position < 1 { continue }
            if segment.type == .outro && nextEpisode != nil { continue }
            return segment
        }
        return nil
    }

    package func upNext(at duration: TimeInterval) -> TimeInterval? {
        guard nextEpisode != nil, duration > 0 else { return nil }
        let outro = segments.first { $0.type == .outro && $0.end >= duration * 0.8 }
        let at = outro?.start ?? (duration - 30)
        return at < duration / 2 ? duration / 2 : at
    }
}

package struct RemoteSubtitle: Sendable, Identifiable {
    package var id: String
    package var name: String
    package var provider: String?
    package var format: String?
    package var downloads: Int?
    package var rating: Double?
    package var hashMatch: Bool
    package var hearingImpaired: Bool
    package var forced: Bool

    package var details: String {
        [
            provider,
            format?.uppercased(),
            (downloads ?? 0) > 0 ? L.f("{0} téléchargements", downloads!) : nil,
            hashMatch ? L.t("correspond au fichier") : nil,
            hearingImpaired ? L.t("malentendants") : nil,
            forced ? L.t("forcés") : nil,
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

package enum PlaybackCut {
    package static func canRecover(position: TimeInterval, recoveredAt: TimeInterval?) -> Bool {
        guard let recoveredAt else { return true }
        return abs(position - recoveredAt) > 5
    }

    package static func isCut(position: TimeInterval, duration: TimeInterval) -> Bool {
        guard duration > 0 else { return false }
        let margin = min(60, max(10, duration * 0.02))
        return position < duration - margin
    }
}

package struct PlaybackService: Sendable {
    package static let defaultMaxBitrate: Int64 = 200_000_000
    package let api: JellyfinClient
    package let userId: String
    package init(api: JellyfinClient, userId: String) {
        self.api = api
        self.userId = userId
    }

    package func prepare(itemId: String, start: TimeInterval, audioIndex: Int? = nil, subtitleIndex: Int? = nil, forceTranscode: Bool = false, maxBitrate: Int64 = defaultMaxBitrate, mediaSourceId: String? = nil) async throws -> PlaybackPlan {
        var body: [String: Any] = [
            "UserId": userId,
            "MaxStreamingBitrate": maxBitrate,
            "StartTimeTicks": Int64(start * 10_000_000),
            "DeviceProfile": Self.deviceProfile(maxBitrate: maxBitrate),
            "EnableDirectPlay": !forceTranscode,
            "EnableDirectStream": !forceTranscode,
            "EnableTranscoding": true,
            "AllowVideoStreamCopy": true,
            "AllowAudioStreamCopy": true,
            "AutoOpenLiveStream": true,
            "SubtitleStreamIndex": subtitleIndex ?? -1,
        ]
        if let audioIndex { body["AudioStreamIndex"] = audioIndex }
        if let mediaSourceId { body["MediaSourceId"] = mediaSourceId }
        let response: PlaybackInfoResponse = try await api.post("Items/\(itemId)/PlaybackInfo", body: try JellyfinClient.jsonObject(body))
        return try Self.plan(from: response, itemId: itemId, baseURL: api.baseURL, start: start, requestedAudio: audioIndex, requestedSubtitle: subtitleIndex, mediaSourceId: mediaSourceId)
    }

    package static func plan(from response: PlaybackInfoResponse, itemId: String, baseURL: URL, start: TimeInterval, requestedAudio: Int? = nil, requestedSubtitle: Int? = nil, mediaSourceId: String? = nil) throws -> PlaybackPlan {
        if let code = response.errorCode, !code.isEmpty, code != "Unknown" {
            throw ApiException(.playbackDenied, code)
        }
        let sources = response.mediaSources ?? []
        let source = (mediaSourceId.flatMap { id in sources.first { $0.id == id } }) ?? sources.first
        guard let source else { throw ApiException(.playbackDenied, "NoCompatibleStream") }

        let method: PlayMethod
        let url: URL
        if source.supportsDirectPlay == true {
            method = .directPlay
            url = Urls.resolve(baseURL, "Videos/\(itemId)/stream", query: [
                ("static", "true"),
                ("mediaSourceId", source.id ?? itemId),
                ("playSessionId", response.playSessionId),
                ("tag", source.eTag),
            ])
        } else if let transcoding = source.transcodingUrl {
            method = source.supportsDirectStream == true ? .directStream : .transcode
            url = Urls.resolve(baseURL, withoutAPIKey(transcoding))
        } else {
            throw ApiException(.playbackDenied, "NoCompatibleStream")
        }
        let tracks = tracks(of: source, requestedAudio: requestedAudio, requestedSubtitle: requestedSubtitle)
        let video = (source.mediaStreams ?? []).sorted { ($0.index ?? 0) < ($1.index ?? 0) }.first { $0.type == "Video" }
        return PlaybackPlan(
            itemId: itemId,
            mediaSourceId: source.id ?? itemId,
            playSessionId: response.playSessionId,
            method: method,
            streamURL: url,
            audioTracks: tracks.audio,
            subtitleTracks: tracks.subtitles,
            audioIndex: tracks.audioIndex,
            subtitleIndex: tracks.subtitleIndex,
            container: source.container,
            bitrate: source.bitrate,
            videoCodec: video?.codec,
            videoRangeType: video?.videoRangeType,
            start: start,
            runtime: source.runTimeTicks.map { TimeInterval($0) / 10_000_000 }
        )
    }

    package static func withoutAPIKey(_ url: String) -> String {
        guard let q = url.firstIndex(of: "?") else { return url }
        let kept = url[url.index(after: q)...].split(separator: "&").filter { part in
            let lower = part.lowercased()
            return !lower.hasPrefix("api_key=") && !lower.hasPrefix("apikey=")
        }
        let query = kept.joined(separator: "&")
        let head = String(url[..<q])
        return query.isEmpty ? head : "\(head)?\(query)"
    }

    package static func tracks(of source: MediaSourceInfo, requestedAudio: Int? = nil, requestedSubtitle: Int? = nil) -> TrackSet {
        let streams = (source.mediaStreams ?? []).sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        let audio = streams.filter { $0.type == "Audio" && $0.index != nil }.map { track($0, .audio) }
        let subtitles = streams.filter { $0.type == "Subtitle" && $0.index != nil }.map { track($0, .subtitle) }
        let defaultSub = requestedSubtitle ?? source.defaultSubtitleStreamIndex
        let subtitle = (defaultSub == nil || defaultSub! < 0 || !subtitles.contains { $0.index == defaultSub }) ? nil : defaultSub
        return TrackSet(audio: audio, subtitles: subtitles, audioIndex: requestedAudio ?? source.defaultAudioStreamIndex ?? audio.first?.index, subtitleIndex: subtitle)
    }

    private static func track(_ stream: MediaStreamDto, _ type: TrackType) -> MediaTrack {
        let language = stream.language
        let codec = stream.codec?.lowercased()
        var fallback: [String] = []
        if let language, !language.isEmpty { fallback.append(language.uppercased()) }
        if let codec { fallback.append(codec.uppercased()) }
        if type == .audio, let channels = stream.channels { fallback.append("\(channels) can.") }
        let label: String
        if let title = stream.displayTitle, !title.isEmpty { label = title }
        else if fallback.isEmpty { label = L.f("Piste {0}", stream.index ?? 0) }
        else { label = fallback.joined(separator: " · ") }
        return MediaTrack(
            index: stream.index ?? 0,
            type: type,
            label: label,
            language: language,
            codec: codec,
            isDefault: stream.isDefault ?? false,
            isForced: stream.isForced ?? false,
            isExternal: stream.isExternal ?? false,
            isTextBased: stream.isTextSubtitleStream ?? true,
            deliveryUrl: stream.deliveryUrl,
            channels: stream.channels
        )
    }

    package static func deviceProfile(maxBitrate: Int64) -> [String: Any] {
        let text = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "ttml", "sub", "smi"]
        let bitmap = ["pgs", "pgssub", "dvdsub", "dvbsub", "vobsub", "xsub"]
        var subtitles: [[String: String]] = []
        for format in text + bitmap { subtitles.append(["Format": format, "Method": "Embed"]) }
        for format in text { subtitles.append(["Format": format, "Method": "External"]) }
        for format in bitmap { subtitles.append(["Format": format, "Method": "Encode"]) }
        return [
            "Name": "OptiFin (macOS, mpv)",
            "MaxStreamingBitrate": maxBitrate,
            "MaxStaticBitrate": 400_000_000,
            "MusicStreamingTranscodingBitrate": 320_000,
            "DirectPlayProfiles": [
                ["Type": "Video", "Container": "mkv,mp4,m4v,mov,webm,avi,ts,m2ts,mts,mpegts,wmv,asf,flv,3gp,ogv,ogm,vob,mpg,mpeg"],
                ["Type": "Audio", "Container": "mp3,aac,m4a,m4b,flac,alac,wav,ogg,oga,opus,wma,ape,wv,mka,webma"],
            ],
            "TranscodingProfiles": [
                [
                    "Type": "Video", "Container": "ts", "Protocol": "hls", "Context": "Streaming",
                    "VideoCodec": "hevc,h264", "AudioCodec": "aac,ac3,eac3,mp3,opus", "MaxAudioChannels": "8",
                    "MinSegments": 1, "BreakOnNonKeyFrames": true,
                ],
                ["Type": "Audio", "Container": "mp3", "Protocol": "http", "Context": "Streaming", "AudioCodec": "mp3"],
            ],
            "ContainerProfiles": [],
            "CodecProfiles": [],
            "SubtitleProfiles": subtitles,
        ]
    }

    package func searchSubtitles(itemId: String, language: String) async throws -> [RemoteSubtitle] {
        let data = try await api.getBytes("Items/\(itemId)/RemoteSearch/Subtitles/\(language)")
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.compactMap { row -> RemoteSubtitle? in
            guard let id = row["Id"] as? String, !id.isEmpty else { return nil }
            let name = (row["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return RemoteSubtitle(
                id: id,
                name: (name?.isEmpty == false) ? name! : L.f("Sous-titre {0}", id),
                provider: row["ProviderName"] as? String,
                format: row["Format"] as? String,
                downloads: row["DownloadCount"] as? Int,
                rating: row["CommunityRating"] as? Double,
                hashMatch: row["IsHashMatch"] as? Bool ?? false,
                hearingImpaired: row["HearingImpaired"] as? Bool ?? false,
                forced: row["Forced"] as? Bool ?? false
            )
        }
        .sorted {
            if $0.hashMatch != $1.hashMatch { return $0.hashMatch && !$1.hashMatch }
            return ($0.downloads ?? 0) > ($1.downloads ?? 0)
        }
    }

    package func downloadSubtitle(itemId: String, subtitleId: String) async throws {
        let encoded = subtitleId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? subtitleId
        try await api.post("Items/\(itemId)/RemoteSearch/Subtitles/\(encoded)")
    }

    package func extras(for item: MediaItem, media: MediaRepository, mediaSourceId: String? = nil) async -> PlaybackExtras {
        async let chaptersTask: BaseItemDtoQueryResult? = optional {
            try await api.get("Users/\(userId)/Items", query: [
                ("Ids", item.id), ("Fields", "Chapters,Trickplay"), ("EnableImages", "false"), ("EnableTotalRecordCount", "false"),
            ])
        }
        async let segmentsTask: MediaSegmentDtoQueryResult? = optional {
            try await api.get("MediaSegments/\(item.id)")
        }
        async let adjacentTask: AdjacentEpisodes? = item.kind == .episode ? optional { try await media.adjacentEpisodes(item) } : nil
        let dto = await chaptersTask?.items?.first
        let segments = await segmentsTask?.items ?? []
        let adjacent = await adjacentTask
        return PlaybackExtras(
            chapters: Self.chapters(from: dto),
            segments: Self.segments(from: segments),
            nextEpisode: adjacent?.next,
            trickplay: Self.trickplay(from: dto, mediaSourceId: mediaSourceId ?? item.id),
            previousEpisode: adjacent?.previous
        )
    }

    package static func localPlan(item: MediaItem, path: String, start: TimeInterval, mediaSourceId: String? = nil) -> PlaybackPlan {
        let tracks = item.tracks(for: mediaSourceId)
        return PlaybackPlan(
            itemId: item.id,
            mediaSourceId: mediaSourceId ?? item.versions.first?.id ?? item.id,
            method: .directPlay,
            streamURL: URL(fileURLWithPath: path),
            audioTracks: tracks?.audio ?? [],
            subtitleTracks: tracks?.subtitles.filter { !$0.isExternal } ?? [],
            audioIndex: tracks?.audioIndex,
            subtitleIndex: tracks?.subtitleIndex,
            start: start,
            runtime: item.runtime
        )
    }

    package static func trickplay(from dto: BaseItemDto?, mediaSourceId: String) -> TrickplayManifest? {
        guard let all = dto?.trickplay, !all.isEmpty else { return nil }
        let byWidth = all[mediaSourceId] ?? all.values.first
        let info = byWidth?.values
            .filter { ($0.width ?? 0) > 0 && ($0.interval ?? 0) > 0 }
            .min { abs(($0.width ?? 0) - 320) < abs(($1.width ?? 0) - 320) }
        guard let info, let width = info.width, let interval = info.interval else { return nil }
        return TrickplayManifest(
            width: width,
            height: info.height ?? width * 9 / 16,
            tileWidth: info.tileWidth ?? 10,
            tileHeight: info.tileHeight ?? 10,
            thumbnailCount: info.thumbnailCount ?? 0,
            interval: TimeInterval(interval) / 1000
        )
    }

    package func trickplaySheet(itemId: String, mediaSourceId: String?, width: Int, sheet: Int) async throws -> Data {
        try await api.getBytes("Videos/\(itemId)/Trickplay/\(width)/\(sheet).jpg", query: [("mediaSourceId", mediaSourceId)])
    }

    package static func chapters(from dto: BaseItemDto?) -> [Chapter] {
        (dto?.chapters ?? []).enumerated().map { index, chapter in
            let name = chapter.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Chapter(
                index: index,
                start: TimeInterval(chapter.startPositionTicks ?? 0) / 10_000_000,
                name: (name?.isEmpty == false) ? name! : L.f("Chapitre {0}", index + 1),
                imageTag: chapter.imageTag
            )
        }
        .sorted { $0.start < $1.start }
    }

    package static func segments(from dtos: [MediaSegmentDto]) -> [MediaSegment] {
        dtos.compactMap { dto -> MediaSegment? in
            let type: SegmentType?
            switch dto.type {
            case "Intro": type = .intro
            case "Recap": type = .recap
            case "Preview": type = .preview
            case "Commercial": type = .commercial
            case "Outro": type = .outro
            default: type = nil
            }
            guard let type, let start = dto.startTicks, let end = dto.endTicks, end > start else { return nil }
            return MediaSegment(type: type, start: TimeInterval(start) / 10_000_000, end: TimeInterval(end) / 10_000_000)
        }
        .sorted { $0.start < $1.start }
    }

    package func reportStart(_ plan: PlaybackPlan, position: TimeInterval) async {
        await safeReport("début") { try await api.post("Sessions/Playing", body: try reportBody(plan, position: position, paused: false)) }
    }

    package func reportProgress(_ plan: PlaybackPlan, position: TimeInterval, paused: Bool) async {
        await safeReport("progression") { try await api.post("Sessions/Playing/Progress", body: try reportBody(plan, position: position, paused: paused)) }
    }

    package func reportStopped(_ plan: PlaybackPlan, position: TimeInterval, failed: Bool = false) async {
        let body = PlaybackReportDto(itemId: plan.itemId, mediaSourceId: plan.mediaSourceId, playSessionId: plan.playSessionId, positionTicks: Int64(position * 10_000_000), failed: failed)
        await safeReport("fin") { try await api.post("Sessions/Playing/Stopped", body: try JellyfinClient.json(body)) }
        await stopEncoding(plan)
    }

    package func stopEncoding(_ plan: PlaybackPlan) async {
        guard plan.method != .directPlay, let session = plan.playSessionId, !session.isEmpty else { return }
        let device = api.identity.deviceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? api.identity.deviceId
        let play = session.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? session
        await safeReport("arrêt du transcodage") {
            try await api.delete("Videos/ActiveEncodings?deviceId=\(device)&playSessionId=\(play)")
        }
    }

    private func reportBody(_ plan: PlaybackPlan, position: TimeInterval, paused: Bool) throws -> Data {
        try JellyfinClient.json(PlaybackReportDto(
            itemId: plan.itemId,
            mediaSourceId: plan.mediaSourceId,
            playSessionId: plan.playSessionId,
            positionTicks: Int64(position * 10_000_000),
            isPaused: paused,
            isMuted: false,
            canSeek: true,
            playMethod: plan.method.rawValue,
            audioStreamIndex: plan.audioIndex,
            subtitleStreamIndex: plan.subtitleIndex ?? -1
        ))
    }

    private func safeReport(_ what: String, _ call: () async throws -> Void) async {
        do { try await call() }
        catch { AppLog.warn("report", "Rapport « \(what) » non envoyé : \(error.localizedDescription)") }
    }
}

private func optional<T>(_ call: () async throws -> T) async -> T? {
    do { return try await call() }
    catch {
        AppLog.warn("extras", error.localizedDescription)
        return nil
    }
}
