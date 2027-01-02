import Foundation

/// JSON Jellyfin : propriétés PascalCase, champs inconnus ignorés.
/// Les clés d’objet sont ramenées en camelCase avant décodage ; les clés de
/// dictionnaire (`ImageTags`, `Trickplay`, `ImageBlurHashes`) restent intactes.
package enum JellyfinJSON {
    package static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = JellyfinJSON.parseDate(raw) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "date \(raw)")
        }
        return decoder
    }()

    package static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { keys in
            // Clé de dictionnaire : on la laisse telle quelle.
            if keys.count >= 2, keys[keys.count - 2].intValue != nil {
                return keys.last!
            }
            let raw = keys.last!.stringValue
            guard let first = raw.first else { return keys.last! }
            return AnyKey(stringValue: first.uppercased() + raw.dropFirst())
        }
        return encoder
    }()

    /// Réécrit les propriétés d’objet en camelCase sans toucher aux clés de dictionnaire.
    package static func camelize(_ data: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: data)
        let rewritten = rewrite(object, dictionary: false)
        return try JSONSerialization.data(withJSONObject: rewritten)
    }

    private static let dictionaries: Set<String> = ["ImageTags", "Trickplay", "ProviderIds", "ExternalUrls"]
    private static let blurHashes: Set<String> = ["Primary", "Backdrop", "Logo", "Thumb", "Art", "Banner", "Disc", "Box", "Screenshot", "Menu", "Chapter"]

    private static func rewrite(_ value: Any, dictionary: Bool) -> Any {
        if let array = value as? [Any] { return array.map { rewrite($0, dictionary: false) } }
        guard let object = value as? [String: Any] else { return value }
        var result: [String: Any] = [:]
        for (key, child) in object {
            if dictionary {
                result[key] = rewrite(child, dictionary: false)
                continue
            }
            let camel = key.prefix(1).lowercased() + key.dropFirst()
            if key == "ImageBlurHashes", let hashes = child as? [String: Any] {
                var mapped: [String: Any] = [:]
                for (kind, tags) in hashes {
                    let name = blurHashes.contains(kind) ? kind.prefix(1).lowercased() + kind.dropFirst() : kind
                    mapped[name] = tags
                }
                result[camel] = mapped
            } else if dictionaries.contains(key) {
                result[camel] = rewrite(child, dictionary: true)
            } else if key == "Trickplay" {
                result[camel] = rewriteTrickplay(child)
            } else {
                result[camel] = rewrite(child, dictionary: false)
            }
        }
        return result
    }

    /// Trickplay : `{ sourceId: { largeur: { Width, … } } }`.
    private static func rewriteTrickplay(_ value: Any) -> Any {
        guard let sources = value as? [String: Any] else { return value }
        var result: [String: Any] = [:]
        for (source, widths) in sources {
            guard let map = widths as? [String: Any] else { result[source] = widths; continue }
            var inner: [String: Any] = [:]
            for (width, info) in map { inner[width] = rewrite(info, dictionary: false) }
            result[source] = inner
        }
        return result
    }

    package static func parseDate(_ raw: String) -> Date? {
        let formats = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSSSXXXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSSS'Z'",
            "yyyy-MM-dd'T'HH:mm:ss'Z'",
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return ISO8601DateFormatter().date(from: raw)
    }
}

private struct AnyKey: CodingKey {
    package var stringValue: String
    package var intValue: Int?
    package init(stringValue: String) { self.stringValue = stringValue }
    package init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

package struct PublicSystemInfo: Codable, Sendable {
    package var id: String?
    package var serverName: String?
    package var version: String?
    package var productName: String?
}

package struct UserDto: Codable, Sendable {
    package var id: String
    package var name: String?
    package var primaryImageTag: String?
    package var hasPassword: Bool?
}

package struct AuthenticationResult: Codable, Sendable {
    package var user: UserDto?
    package var accessToken: String?
}

package struct QuickConnectResult: Codable, Sendable {
    package var authenticated: Bool?
    package var secret: String?
    package var code: String?
}

package struct NameGuidPair: Codable, Sendable {
    package var id: String?
    package var name: String?
}

package struct BaseItemPerson: Codable, Sendable {
    package var id: String
    package var name: String?
    package var role: String?
    package var type: String?
    package var primaryImageTag: String?
}

package struct MediaUrl: Codable, Sendable {
    package var url: String?
    package var name: String?
}

package struct UserItemDataDto: Codable, Sendable {
    package var played: Bool?
    package var isFavorite: Bool?
    package var playbackPositionTicks: Int64?
    package var playedPercentage: Double?
    package var unplayedItemCount: Int?
    package var lastPlayedDate: Date?
}

package struct ImageBlurHashes: Codable, Sendable {
    package var primary: [String: String]?
    package var backdrop: [String: String]?
    package var logo: [String: String]?
    package var thumb: [String: String]?
}

package struct ChapterInfo: Codable, Sendable {
    package var startPositionTicks: Int64?
    package var name: String?
    package var imageTag: String?
}

package struct TrickplayInfoDto: Codable, Sendable {
    package var width: Int?
    package var height: Int?
    package var tileWidth: Int?
    package var tileHeight: Int?
    package var thumbnailCount: Int?
    package var interval: Int?
}

package struct MediaStreamDto: Codable, Sendable {
    package var type: String?
    package var index: Int?
    package var codec: String?
    package var language: String?
    package var displayTitle: String?
    package var title: String?
    package var channels: Int?
    package var isDefault: Bool?
    package var isForced: Bool?
    package var isExternal: Bool?
    package var isTextSubtitleStream: Bool?
    package var deliveryUrl: String?
    package var width: Int?
    package var height: Int?
    package var bitDepth: Int?
    package var videoRangeType: String?
    package var profile: String?
    package var audioSpatialFormat: String?
}

package struct MediaSourceInfo: Codable, Sendable {
    package var id: String?
    package var name: String?
    package var size: Int64?
    package var container: String?
    package var bitrate: Int64?
    package var runTimeTicks: Int64?
    package var supportsDirectPlay: Bool?
    package var supportsDirectStream: Bool?
    package var transcodingUrl: String?
    package var eTag: String?
    package var defaultAudioStreamIndex: Int?
    package var defaultSubtitleStreamIndex: Int?
    package var mediaStreams: [MediaStreamDto]?
}

package struct BaseItemDto: Codable, Sendable {
    package var id: String
    package var name: String?
    package var type: String?
    package var originalTitle: String?
    package var overview: String?
    package var taglines: [String]?
    package var productionYear: Int?
    package var premiereDate: Date?
    package var endDate: Date?
    package var status: String?
    package var runTimeTicks: Int64?
    package var cumulativeRunTimeTicks: Int64?
    package var communityRating: Float?
    package var criticRating: Float?
    package var officialRating: String?
    package var genreItems: [NameGuidPair]?
    package var studios: [NameGuidPair]?
    package var people: [BaseItemPerson]?
    package var remoteTrailers: [MediaUrl]?
    package var localTrailerCount: Int?
    package var userData: UserItemDataDto?
    package var seriesId: String?
    package var seriesName: String?
    package var seasonId: String?
    package var seasonName: String?
    package var indexNumber: Int?
    package var parentIndexNumber: Int?
    package var childCount: Int?
    package var recursiveItemCount: Int?
    package var collectionType: String?
    package var mediaSources: [MediaSourceInfo]?
    package var mediaStreams: [MediaStreamDto]?
    package var imageTags: [String: String]?
    package var backdropImageTags: [String]?
    package var parentBackdropItemId: String?
    package var parentBackdropImageTags: [String]?
    package var parentLogoItemId: String?
    package var parentLogoImageTag: String?
    package var parentThumbItemId: String?
    package var parentThumbImageTag: String?
    package var seriesThumbImageTag: String?
    package var seriesPrimaryImageTag: String?
    package var imageBlurHashes: ImageBlurHashes?
    package var primaryImageAspectRatio: Double?
    package var isFolder: Bool?
    package var chapters: [ChapterInfo]?
    package var trickplay: [String: [String: TrickplayInfoDto]]?
}

package struct BaseItemDtoQueryResult: Codable, Sendable {
    package var items: [BaseItemDto]?
    package var totalRecordCount: Int?
}

package struct QueryFilters: Codable, Sendable {
    package var genres: [NameGuidPair]?
}

package struct QueryFiltersLegacy: Codable, Sendable {
    package var years: [Int]?
}

package struct PlaybackInfoResponse: Codable, Sendable {
    package var mediaSources: [MediaSourceInfo]?
    package var playSessionId: String?
    package var errorCode: String?
}

package struct MediaSegmentDto: Codable, Sendable {
    package var type: String?
    package var startTicks: Int64?
    package var endTicks: Int64?
}

package struct MediaSegmentDtoQueryResult: Codable, Sendable {
    package var items: [MediaSegmentDto]?
}

package struct PlaybackReportDto: Codable, Sendable {
    package var itemId: String
    package var mediaSourceId: String?
    package var playSessionId: String?
    package var positionTicks: Int64
    package var isPaused: Bool?
    package var isMuted: Bool?
    package var canSeek: Bool?
    package var playMethod: String?
    package var audioStreamIndex: Int?
    package var subtitleStreamIndex: Int?
    package var failed: Bool?
}

package struct AuthenticateUserByName: Codable, Sendable {
    package var username: String
    package var pw: String
}

package struct QuickConnectDto: Codable, Sendable {
    package var secret: String
}

package struct DiscoveryResponse: Codable, Sendable {
    package var id: String?
    package var address: String?
    package var name: String?
}

package struct UtcTimeResponse: Codable, Sendable {
    package var requestReceptionTime: String?
    package var responseTransmissionTime: String?
}
