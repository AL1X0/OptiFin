import Foundation

package enum SubtitleMode: String, Codable, Hashable, Sendable { case server, always, forcedOnly, none }
package enum SubtitleBackground: String, Codable, Sendable { case none, shadow, box }

package struct AppSettings: Codable, Sendable {
    package init() {}

    package var debugMode = false
    package var maxBitrate: Int64 = 0
    package var audioLanguage: String?
    package var subtitleLanguage: String?
    package var subtitleMode: SubtitleMode = .server
    package var subtitleScale = 1.0
    package var subtitleBackground: SubtitleBackground = .none
    package var autoSkipSegments = false
    package var autoPlayNext = true
    package var volume = 1.0
    package var audioPassthrough = false
    package var requestsNews: [String: String] = [:]
    package var postponedUpdate: String?

    package var effectiveMaxBitrate: Int64 { maxBitrate > 0 ? maxBitrate : PlaybackService.defaultMaxBitrate }

    package static func label(_ mode: SubtitleMode) -> String {
        switch mode {
        case .server: return L.t("Réglage du serveur")
        case .always: return L.t("Toujours")
        case .forcedOnly: return L.t("Forcés uniquement")
        case .none: return L.t("Jamais")
        }
    }

    package static let languages: [(String, String)] = [
        ("fre", "Français"), ("eng", "Anglais"), ("spa", "Espagnol"), ("ger", "Allemand"), ("ita", "Italien"),
        ("por", "Portugais"), ("jpn", "Japonais"), ("kor", "Coréen"), ("chi", "Chinois"), ("rus", "Russe"),
        ("ara", "Arabe"), ("dut", "Néerlandais"),
    ]

    package static let bitrates: [(Int64, String)] = [
        (0, "Maximum"), (120_000_000, "120 Mb/s (4K)"), (60_000_000, "60 Mb/s"), (40_000_000, "40 Mb/s (1080p)"),
        (20_000_000, "20 Mb/s"), (10_000_000, "10 Mb/s (720p)"),
    ]
}

package final class SettingsStore: @unchecked Sendable {
    private let url: URL
    package init(directory: URL = AppLog.directory) { url = directory.appendingPathComponent("settings.json") }

    package func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    package func save(_ settings: AppSettings) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

package enum TrackPreferences {
    private static let aliases: [String: String] = [
        "fr": "fre", "fra": "fre", "fre": "fre", "en": "eng", "eng": "eng", "es": "spa", "spa": "spa",
        "de": "ger", "deu": "ger", "ger": "ger", "it": "ita", "ita": "ita", "pt": "por", "por": "por",
        "ja": "jpn", "jpn": "jpn", "ko": "kor", "kor": "kor", "zh": "chi", "zho": "chi", "chi": "chi",
        "ru": "rus", "rus": "rus", "ar": "ara", "ara": "ara", "nl": "dut", "nld": "dut", "dut": "dut",
    ]

    package static func normalize(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code.lowercased()
        return aliases[base] ?? base
    }

    package static func preferred(_ tracks: TrackSet, settings: AppSettings) -> (audio: Int?, subtitle: Int?) {
        var audio = tracks.audioIndex
        if let language = normalize(settings.audioLanguage) {
            let matches = tracks.audio.filter { normalize($0.language) == language }
            if !matches.isEmpty, !matches.contains(where: { $0.index == audio }) {
                audio = (matches.first { $0.isDefault } ?? matches[0]).index
            }
        }
        let subLanguage = normalize(settings.subtitleLanguage)
        func inLanguage(_ list: [MediaTrack]) -> [MediaTrack] {
            guard let subLanguage else { return list }
            return list.filter { normalize($0.language) == subLanguage }
        }
        let subtitle: Int?
        switch settings.subtitleMode {
        case .server: subtitle = tracks.subtitleIndex
        case .none: subtitle = nil
        case .always:
            subtitle = (inLanguage(tracks.subtitles.filter { !$0.isForced }).first ?? inLanguage(tracks.subtitles).first)?.index ?? tracks.subtitleIndex
        case .forcedOnly:
            subtitle = inLanguage(tracks.subtitles.filter(\.isForced)).first?.index
        }
        return (audio, subtitle)
    }

    package static func preferred(_ plan: PlaybackPlan, settings: AppSettings) -> (audio: Int?, subtitle: Int?) {
        preferred(TrackSet(audio: plan.audioTracks, subtitles: plan.subtitleTracks, audioIndex: plan.audioIndex, subtitleIndex: plan.subtitleIndex), settings: settings)
    }
}
