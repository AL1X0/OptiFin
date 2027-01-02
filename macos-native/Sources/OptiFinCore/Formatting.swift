import Foundation

package enum QualityBadges {
    package static func of(_ streams: [StreamSummary]) -> [String] {
        let video = streams.first { $0.isVideo }
        let audios = streams.filter { !$0.isVideo }
        var badges: [String] = []
        if let video {
            if let resolution = resolutionLabel(width: video.width, height: video.height) { badges.append(resolution) }
            switch video.videoRange {
            case .dolbyVision: badges.append("Dolby Vision")
            case .hdr10Plus: badges.append("HDR10+")
            case .hdr10: badges.append("HDR10")
            case .hlg: badges.append("HLG")
            case .sdr: break
            }
        }
        if let audio = bestAudio(audios) { badges.append(audio) }
        let channels = audios.map { $0.channels ?? 0 }.max() ?? 0
        if channels == 6 { badges.append("5.1") }
        else if channels == 8 { badges.append("7.1") }
        return badges
    }

    package static func resolutionLabel(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        if width >= 3200 || height >= 2000 { return "4K" }
        if width >= 1800 || height >= 1000 { return "1080p" }
        if width >= 1200 || height >= 700 { return "720p" }
        return "SD"
    }

    private static let ranking = ["Atmos", "DTS:X", "TrueHD", "DTS-HD MA", "DTS", "Dolby Digital+", "Dolby Digital"]

    private static func bestAudio(_ audios: [StreamSummary]) -> String? {
        var best: String?
        for audio in audios {
            guard let label = audioLabel(audio) else { continue }
            if best == nil || ranking.firstIndex(of: label)! < ranking.firstIndex(of: best!)! { best = label }
        }
        return best
    }

    package static func audioLabel(_ audio: StreamSummary) -> String? {
        if audio.spatial == .atmos { return "Atmos" }
        if audio.spatial == .dtsX { return "DTS:X" }
        let profile = (audio.profile ?? "").lowercased()
        switch audio.codec {
        case "truehd", "mlp": return "TrueHD"
        case "dts", "dca": return (profile.contains("ma") || profile.contains("hd")) ? "DTS-HD MA" : "DTS"
        case "eac3": return "Dolby Digital+"
        case "ac3": return "Dolby Digital"
        default: return nil
        }
    }
}

package enum MediaFormat {
    package static func duration(_ seconds: TimeInterval?) -> String? {
        guard let seconds, Int(seconds / 60) > 0 else { return nil }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours == 0 { return "\(minutes) min" }
        return minutes == 0 ? "\(hours) h" : String(format: "%d h %02d min", hours, minutes)
    }

    package static func clock(_ seconds: TimeInterval) -> String {
        let value = max(0, seconds)
        let total = Int(value)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    package static func years(_ item: MediaItem) -> String? {
        let start = item.year ?? item.premiereDate.map { Calendar.current.component(.year, from: $0) }
        guard let start else { return nil }
        if item.kind != .series { return "\(start)" }
        if item.status == "Continuing" { return "\(start) –" }
        let end = item.endDate.map { Calendar.current.component(.year, from: $0) }
        if end == nil || end == start { return "\(start)" }
        return "\(start) – \(end!)"
    }

    package static func rating(_ value: Double?) -> String? {
        guard let value, value > 0 else { return nil }
        return String(format: "%.1f", locale: L.locale, value)
    }

    package static func metadata(_ item: MediaItem) -> [String] {
        var parts: [String] = []
        if let years = years(item) { parts.append(years) }
        if item.kind == .series, let count = item.childCount {
            parts.append(L.count(count, "{0} saison", "{0} saisons"))
        } else if let duration = duration(item.runtime) {
            parts.append(duration)
        }
        if let official = item.officialRating, !official.isEmpty { parts.append(official) }
        if let rating = rating(item.communityRating) { parts.append("★ \(rating)") }
        return parts
    }

    package static func fileSize(_ bytes: Int64) -> String {
        if bytes >= 1 << 30 { return L.f("{0:0.0} Go", Double(bytes) / Double(1 << 30)) }
        return L.f("{0:0} Mo", Double(bytes) / Double(1 << 20))
    }

    package static func versionLabel(_ version: MediaVersion) -> String {
        let video = version.streams.first { $0.isVideo }
        let resolution = video.flatMap { QualityBadges.resolutionLabel(width: $0.width, height: $0.height) }.map { $0 == "4K" ? "2160p" : $0 }
        let codec = video.flatMap { $0.codec.isEmpty ? nil : $0.codec.uppercased() }
        var videoPart = [resolution, codec].compactMap { $0 }.joined(separator: " ")
        if videoPart.isEmpty, let container = version.container {
            videoPart = container.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces).uppercased() } ?? ""
        }
        let size = version.sizeBytes.flatMap { $0 > 0 ? fileSize($0) : nil }
        let label = [videoPart.isEmpty ? nil : videoPart, size].compactMap { $0 }.joined(separator: " · ")
        return label.isEmpty ? version.id : label
    }
}
