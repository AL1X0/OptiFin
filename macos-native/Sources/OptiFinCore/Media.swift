import Foundation

package enum MediaKind: String, Sendable, Codable {
    case movie, series, season, episode, boxSet, folder, collectionFolder, person
    case musicAlbum, musicArtist, audio, playlist, video, musicVideo, photo, photoAlbum, trailer, tvChannel, other

    package var isPlayableVideo: Bool {
        self == .movie || self == .episode || self == .video || self == .musicVideo || self == .trailer
    }

    package var apiName: String? {
        switch self {
        case .other: return nil
        case .boxSet: return "BoxSet"
        case .collectionFolder: return "CollectionFolder"
        case .musicAlbum: return "MusicAlbum"
        case .musicArtist: return "MusicArtist"
        case .musicVideo: return "MusicVideo"
        case .photoAlbum: return "PhotoAlbum"
        case .tvChannel: return "TvChannel"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
}

package enum LibraryType: String, Sendable {
    case movies, tvShows, music, musicVideos, homeVideos, boxSets, books, photos, liveTv, playlists, folders, unknown
}

package enum ImageKind: String, Sendable {
    case primary = "Primary", backdrop = "Backdrop", logo = "Logo", thumb = "Thumb", banner = "Banner", art = "Art"
}

package struct ImageRef: Sendable, Hashable {
    package var itemId: String
    package var type: ImageKind
    package var tag: String
    package var blurHash: String?
    package var index: Int = 0
}

package struct UserState: Sendable, Equatable {
    package var played = false
    package var favorite = false
    package var positionTicks: Int64 = 0
    package var playedPercentage: Double?
    package var unplayedCount: Int?

    package var progress: Double? {
        guard let playedPercentage, playedPercentage > 0, playedPercentage < 100 else { return nil }
        return playedPercentage / 100
    }
}

package enum PersonKind: Sendable { case actor, guestStar, director, writer, producer, composer, other }

package struct PersonCredit: Sendable, Identifiable {
    package var id: String
    package var name: String
    package var role: String?
    package var kind: PersonKind
    package var image: ImageRef?
}

package struct NamedRef: Sendable, Identifiable, Hashable {
    package var id: String
    package var name: String
}

package struct Trailer: Sendable {
    package var url: URL
    package var name: String?
}

package enum VideoRange: Sendable { case sdr, hlg, hdr10, hdr10Plus, dolbyVision }
package enum SpatialAudio: Sendable { case none, atmos, dtsX }

package struct StreamSummary: Sendable {
    package var isVideo: Bool
    package var codec: String
    package var width: Int?
    package var height: Int?
    package var videoRange: VideoRange = .sdr
    package var bitDepth: Int?
    package var profile: String?
    package var channels: Int?
    package var spatial: SpatialAudio = .none
    package var language: String?
    package var title: String?
}

package struct MediaVersion: Sendable, Identifiable {
    package var id: String
    package var name: String?
    package var sizeBytes: Int64?
    package var container: String?
    package var streams: [StreamSummary]
    package var tracks: TrackSet?

    package var label: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name.trimmingCharacters(in: .whitespaces) }
        return MediaFormat.versionLabel(self)
    }
}

package struct MediaItem: Sendable, Identifiable, Equatable {
    package static func == (lhs: MediaItem, rhs: MediaItem) -> Bool { lhs.id == rhs.id && lhs.user == rhs.user && lhs.name == rhs.name }

    package var id: String
    package var name: String
    package var kind: MediaKind
    package var originalTitle: String?
    package var overview: String?
    package var tagline: String?
    package var year: Int?
    package var premiereDate: Date?
    package var endDate: Date?
    package var status: String?
    package var runTimeTicks: Int64?
    package var communityRating: Double?
    package var criticRating: Double?
    package var officialRating: String?
    package var genres: [NamedRef] = []
    package var studios: [NamedRef] = []
    package var people: [PersonCredit] = []
    package var trailers: [Trailer] = []
    package var localTrailerCount = 0
    package var user = UserState()
    package var seriesId: String?
    package var seriesName: String?
    package var seasonId: String?
    package var seasonName: String?
    package var indexNumber: Int?
    package var parentIndexNumber: Int?
    package var childCount: Int?
    package var libraryType: LibraryType?
    package var streams: [StreamSummary] = []
    package var versions: [MediaVersion] = []
    package var tracks: TrackSet?
    package var primary: ImageRef?
    package var backdrops: [ImageRef] = []
    package var logo: ImageRef?
    package var thumb: ImageRef?
    package var parentBackdrop: ImageRef?
    package var parentThumb: ImageRef?
    package var seriesPrimary: ImageRef?
    package var primaryAspectRatio: Double?
    package var isFolder = false

    package var runtime: TimeInterval? { runTimeTicks.map { TimeInterval($0) / 10_000_000 } }
    package var resumePosition: TimeInterval { TimeInterval(user.positionTicks) / 10_000_000 }
    package var backdrop: ImageRef? { backdrops.first ?? parentBackdrop ?? thumb ?? parentThumb }
    package var landscape: ImageRef? {
        switch kind {
        case .episode, .video, .musicVideo: return primary ?? parentThumb ?? parentBackdrop
        default: return thumb ?? backdrops.first ?? parentThumb ?? parentBackdrop ?? primary
        }
    }
    package var poster: ImageRef? { kind == .episode ? (seriesPrimary ?? primary) : primary }

    package var episodeLabel: String? {
        guard kind == .episode else { return nil }
        if parentIndexNumber == nil && indexNumber == nil { return nil }
        if parentIndexNumber == 0 { return indexNumber.map { L.f("Spécial {0}", $0) } ?? L.t("Spécial") }
        var parts: [String] = []
        if let parentIndexNumber { parts.append("S\(parentIndexNumber)") }
        if let indexNumber { parts.append("\(L.isEnglish ? "E" : "É")\(indexNumber)") }
        return parts.joined(separator: " · ")
    }

    package func streams(for versionId: String?) -> [StreamSummary] {
        if let versionId, let version = versions.first(where: { $0.id == versionId }) { return version.streams }
        return streams
    }

    package func tracks(for versionId: String?) -> TrackSet? {
        if let versionId, let tracks = versions.first(where: { $0.id == versionId })?.tracks { return tracks }
        return tracks
    }
}

package enum MediaMapper {
    package static func fromDto(_ dto: BaseItemDto) -> MediaItem {
        let blur = dto.imageBlurHashes
        func blurOf(_ map: [String: String]?, _ tag: String?) -> String? {
            guard let tag, let map else { return nil }
            return map[tag]
        }
        func tag(_ key: String) -> String? {
            dto.imageTags?[key] ?? dto.imageTags?[key.prefix(1).lowercased() + key.dropFirst()]
        }
        func own(_ kind: ImageKind, _ key: String, _ blurs: [String: String]?) -> ImageRef? {
            guard let tag = tag(key) else { return nil }
            return ImageRef(itemId: dto.id, type: kind, tag: tag, blurHash: blurOf(blurs, tag))
        }
        let backdrops = (dto.backdropImageTags ?? []).enumerated().map { index, tag in
            ImageRef(itemId: dto.id, type: .backdrop, tag: tag, blurHash: blurOf(blur?.backdrop, tag), index: index)
        }
        let parentBackdrop: ImageRef? = {
            guard let id = dto.parentBackdropItemId, let tag = dto.parentBackdropImageTags?.first else { return nil }
            return ImageRef(itemId: id, type: .backdrop, tag: tag, blurHash: blurOf(blur?.backdrop, tag))
        }()
        let logo = own(.logo, "Logo", blur?.logo) ?? {
            guard let id = dto.parentLogoItemId, let tag = dto.parentLogoImageTag else { return nil }
            return ImageRef(itemId: id, type: .logo, tag: tag, blurHash: blurOf(blur?.logo, tag))
        }()
        let parentThumb: ImageRef? = {
            if let id = dto.parentThumbItemId, let tag = dto.parentThumbImageTag {
                return ImageRef(itemId: id, type: .thumb, tag: tag, blurHash: blurOf(blur?.thumb, tag))
            }
            if let id = dto.seriesId, let tag = dto.seriesThumbImageTag {
                return ImageRef(itemId: id, type: .thumb, tag: tag)
            }
            return nil
        }()
        let seriesPrimary: ImageRef? = {
            guard let id = dto.seriesId, let tag = dto.seriesPrimaryImageTag else { return nil }
            return ImageRef(itemId: id, type: .primary, tag: tag, blurHash: blurOf(blur?.primary, tag))
        }()
        let versions = (dto.mediaSources ?? []).map { source in
            MediaVersion(
                id: source.id ?? dto.id,
                name: source.name,
                sizeBytes: source.size,
                container: source.container,
                streams: mapStreams(source.mediaStreams ?? []),
                tracks: PlaybackService.tracks(of: source)
            )
        }
        let streams = versions.first?.streams ?? mapStreams(dto.mediaStreams ?? [])
        let user = dto.userData
        return MediaItem(
            id: dto.id,
            name: dto.name ?? "",
            kind: kind(of: dto.type),
            originalTitle: dto.originalTitle,
            overview: clean(dto.overview),
            tagline: dto.taglines?.first,
            year: dto.productionYear,
            premiereDate: dto.premiereDate,
            endDate: dto.endDate,
            status: dto.status,
            runTimeTicks: dto.runTimeTicks ?? dto.cumulativeRunTimeTicks,
            communityRating: dto.communityRating.map(Double.init),
            criticRating: dto.criticRating.map(Double.init),
            officialRating: dto.officialRating,
            genres: (dto.genreItems ?? []).compactMap { pair in
                guard let id = pair.id, let name = pair.name else { return nil }
                return NamedRef(id: id, name: name)
            },
            studios: (dto.studios ?? []).compactMap { pair in
                guard let id = pair.id, let name = pair.name else { return nil }
                return NamedRef(id: id, name: name)
            },
            people: (dto.people ?? []).map { person in
                PersonCredit(
                    id: person.id,
                    name: person.name ?? "",
                    role: (person.role?.isEmpty == false) ? person.role : nil,
                    kind: personKind(person.type),
                    image: person.primaryImageTag.map { ImageRef(itemId: person.id, type: .primary, tag: $0) }
                )
            },
            trailers: (dto.remoteTrailers ?? []).compactMap { trailer in
                guard let raw = trailer.url, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else { return nil }
                return Trailer(url: url, name: trailer.name)
            },
            localTrailerCount: dto.localTrailerCount ?? 0,
            user: UserState(
                played: user?.played ?? false,
                favorite: user?.isFavorite ?? false,
                positionTicks: user?.playbackPositionTicks ?? 0,
                playedPercentage: user?.playedPercentage,
                unplayedCount: user?.unplayedItemCount
            ),
            seriesId: dto.seriesId,
            seriesName: dto.seriesName,
            seasonId: dto.seasonId,
            seasonName: dto.seasonName,
            indexNumber: dto.indexNumber,
            parentIndexNumber: dto.parentIndexNumber,
            childCount: dto.childCount ?? dto.recursiveItemCount,
            libraryType: libraryType(dto.collectionType),
            streams: streams,
            versions: versions,
            tracks: versions.first?.tracks,
            primary: own(.primary, "Primary", blur?.primary),
            backdrops: backdrops,
            logo: logo,
            thumb: own(.thumb, "Thumb", blur?.thumb),
            parentBackdrop: parentBackdrop,
            parentThumb: parentThumb,
            seriesPrimary: seriesPrimary,
            primaryAspectRatio: dto.primaryImageAspectRatio,
            isFolder: dto.isFolder ?? false
        )
    }

    package static func kind(of type: String?) -> MediaKind {
        switch type {
        case "Movie": return .movie
        case "Series": return .series
        case "Season": return .season
        case "Episode": return .episode
        case "BoxSet": return .boxSet
        case "Folder", "AggregateFolder": return .folder
        case "CollectionFolder", "UserView": return .collectionFolder
        case "Person": return .person
        case "MusicAlbum": return .musicAlbum
        case "MusicArtist": return .musicArtist
        case "Audio", "AudioBook": return .audio
        case "Playlist": return .playlist
        case "Video": return .video
        case "MusicVideo": return .musicVideo
        case "Photo": return .photo
        case "PhotoAlbum": return .photoAlbum
        case "Trailer": return .trailer
        case "TvChannel", "LiveTvChannel": return .tvChannel
        default: return .other
        }
    }

    package static func libraryType(_ type: String?) -> LibraryType? {
        switch type?.lowercased() {
        case nil: return nil
        case "movies": return .movies
        case "tvshows": return .tvShows
        case "music": return .music
        case "musicvideos": return .musicVideos
        case "homevideos": return .homeVideos
        case "boxsets": return .boxSets
        case "books": return .books
        case "photos": return .photos
        case "livetv": return .liveTv
        case "playlists": return .playlists
        case "folders": return .folders
        default: return .unknown
        }
    }

    private static func personKind(_ type: String?) -> PersonKind {
        switch type {
        case "Actor": return .actor
        case "GuestStar": return .guestStar
        case "Director": return .director
        case "Writer": return .writer
        case "Producer": return .producer
        case "Composer": return .composer
        default: return .other
        }
    }

    package static func videoRange(_ type: String?) -> VideoRange {
        switch type {
        case "DOVI", "DOVIWithHDR10", "DOVIWithHLG", "DOVIWithSDR", "DOVIWithEL", "DOVIWithHDR10Plus", "DOVIWithELHDR10Plus":
            return .dolbyVision
        case "HDR10Plus": return .hdr10Plus
        case "HDR10": return .hdr10
        case "HLG": return .hlg
        default: return .sdr
        }
    }

    private static func mapStreams(_ streams: [MediaStreamDto]) -> [StreamSummary] {
        streams.compactMap { stream in
            let codec = (stream.codec ?? "").lowercased()
            if stream.type == "Video" {
                return StreamSummary(isVideo: true, codec: codec, width: stream.width, height: stream.height, videoRange: videoRange(stream.videoRangeType), bitDepth: stream.bitDepth)
            }
            if stream.type == "Audio" {
                let spatial: SpatialAudio = stream.audioSpatialFormat == "DolbyAtmos" ? .atmos : stream.audioSpatialFormat == "DTSX" ? .dtsX : .none
                return StreamSummary(isVideo: false, codec: codec, profile: stream.profile, channels: stream.channels, spatial: spatial, language: stream.language, title: stream.displayTitle)
            }
            return nil
        }
    }

    package static func clean(_ text: String?) -> String? {
        guard var text else { return nil }
        if !text.contains("<") && !text.contains("&") {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
