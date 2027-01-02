import Foundation
import CryptoKit

package enum ImageURLs {
    package nonisolated(unsafe) static var format = "Webp"
    package static let widthBuckets = [120, 180, 240, 320, 480, 640, 800, 1080, 1280, 1920, 2560, 3840]

    package static func bucket(logicalWidth: Double, scale: Double) -> Int {
        let physical = Int(ceil(logicalWidth * scale))
        return widthBuckets.first { $0 >= physical } ?? widthBuckets.last!
    }

    package static func image(_ ref: ImageRef, baseURL: URL, logicalWidth: Double, scale: Double = 1, quality: Int = 90) -> URL {
        let path = ref.type == .backdrop
            ? "Items/\(ref.itemId)/Images/\(ref.type.rawValue)/\(ref.index)"
            : "Items/\(ref.itemId)/Images/\(ref.type.rawValue)"
        let format = (Self.format == "Jpg" && (ref.type == .logo || ref.type == .art)) ? "Png" : Self.format
        return Urls.resolve(baseURL, path, query: [
            ("maxWidth", "\(bucket(logicalWidth: logicalWidth, scale: scale))"),
            ("quality", "\(quality)"),
            ("format", format),
            ("tag", ref.tag),
        ])
    }
}

/// Images gardées sur le disque. 10 téléchargements en parallèle, la dernière demandée passe devant.
package actor ImageStore {
    private let folder: URL
    private let maxBytes: Int64
    private let parallel: Int
    private var jobs: [String: Task<URL, Error>] = [:]
    private var queue: [Job] = []
    private var running = 0
    private let retryDelays: [UInt64] = [400_000_000, 1_500_000_000]

    private struct Job {
        package var url: URL
        package var path: URL
        package var continuation: CheckedContinuation<URL, Error>
    }

    package init(folder: URL, maxBytes: Int64 = 400 * 1024 * 1024, parallel: Int = 10) {
        self.folder = folder
        self.maxBytes = maxBytes
        self.parallel = parallel
    }

    package func cached(_ url: URL) -> URL? {
        let file = path(of: url)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let date = values.contentModificationDate, date < Date().addingTimeInterval(-86_400) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return file
    }

    package func get(_ url: URL, ahead: Bool = false) async throws -> URL {
        if let cached = cached(url) { return cached }
        let file = path(of: url)
        if let existing = jobs[file.path] { return try await existing.value }
        let task = Task<URL, Error> {
            try await self.enqueue(url: url, path: file, ahead: ahead)
        }
        jobs[file.path] = task
        do {
            let result = try await task.value
            jobs[file.path] = nil
            return result
        } catch {
            jobs[file.path] = nil
            throw error
        }
    }

    package func forget(_ url: URL) {
        try? FileManager.default.removeItem(at: path(of: url))
    }

    package func trim() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        for part in files where part.pathExtension == "part" {
            if let date = try? part.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < Date().addingTimeInterval(-3600) {
                try? fm.removeItem(at: part)
            }
        }
        let images = files.filter { $0.pathExtension == "img" }
        var total = images.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard total > maxBytes else { return }
        let ordered = images.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        for file in ordered {
            if total <= maxBytes * 8 / 10 { break }
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? fm.removeItem(at: file)
            total -= size
        }
    }

    private func enqueue(url: URL, path: URL, ahead: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let job = Job(url: url, path: path, continuation: continuation)
            if ahead { queue.append(job) } else { queue.insert(job, at: 0) }
            pump()
        }
    }

    private func pump() {
        while running < parallel, !queue.isEmpty {
            let job = queue.removeFirst()
            running += 1
            Task { await self.work(job) }
        }
    }

    private func work(_ job: Job) async {
        do {
            try await download(job)
            job.continuation.resume(returning: job.path)
        } catch {
            AppLog.debug("image", "Image non téléchargée : \(error.localizedDescription)")
            job.continuation.resume(throwing: error)
        }
        running -= 1
        pump()
    }

    private func download(_ job: Job) async throws {
        var last: Error?
        for attempt in 0...retryDelays.count {
            do {
                try await fetch(job)
                return
            } catch {
                last = error
                if attempt < retryDelays.count, mayRetry(error) {
                    try await Task.sleep(nanoseconds: retryDelays[attempt])
                } else {
                    break
                }
            }
        }
        throw last ?? ApiException(.unexpected)
    }

    private func mayRetry(_ error: Error) -> Bool {
        if let api = error as? ApiException {
            if let status = api.status { return status >= 500 || status == 408 || status == 429 }
            return api.kind == .unreachable || api.kind == .timeout
        }
        return true
    }

    private func fetch(_ job: Job) async throws {
        var request = URLRequest(url: job.url)
        request.timeoutInterval = 30
        let (data, response) = try await JellyfinClient.session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ApiException(.unexpected, status: (response as? HTTPURLResponse)?.statusCode)
        }
        if let type = http.value(forHTTPHeaderField: "Content-Type"), type.lowercased().hasPrefix("text/") {
            throw ApiException(.unexpected, "réponse de type \(type)")
        }
        guard !data.isEmpty else { throw ApiException(.unexpected, "image vide") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = job.path.appendingPathExtension("part")
        do {
            try data.write(to: part, options: .atomic)
            if FileManager.default.fileExists(atPath: job.path.path) { try FileManager.default.removeItem(at: job.path) }
            try FileManager.default.moveItem(at: part, to: job.path)
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
    }

    private func path(of url: URL) -> URL {
        var key = url.absoluteString
        if url.query?.localizedCaseInsensitiveContains("tag=") != true {
            let day = DateFormatter()
            day.dateFormat = "yyyyMMdd"
            day.timeZone = TimeZone(secondsFromGMT: 0)
            key += "|" + day.string(from: Date())
        }
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".img")
    }
}

package struct RGB: Sendable, Equatable {
    package var r: UInt8
    package var g: UInt8
    package var b: UInt8
}

package enum Accent {
    package static func dominant(rgba: [UInt8]) -> RGB? {
        let buckets = 24
        var weight = [Double](repeating: 0, count: buckets)
        var red = [Double](repeating: 0, count: buckets)
        var green = [Double](repeating: 0, count: buckets)
        var blue = [Double](repeating: 0, count: buckets)
        var i = 0
        while i + 3 < rgba.count {
            defer { i += 4 }
            if rgba[i + 3] < 128 { continue }
            let hsl = toHSL(rgba[i], rgba[i + 1], rgba[i + 2])
            if hsl.l < 0.12 || hsl.l > 0.9 || hsl.s < 0.2 { continue }
            let bucket = Int(hsl.h / 360 * Double(buckets)) % buckets
            let w = hsl.s * (1 - abs(hsl.l - 0.5))
            weight[bucket] += w
            red[bucket] += Double(rgba[i]) * w
            green[bucket] += Double(rgba[i + 1]) * w
            blue[bucket] += Double(rgba[i + 2]) * w
        }
        var best = 0
        for index in 1..<buckets where weight[index] > weight[best] { best = index }
        let pixels = Double(rgba.count / 4)
        if weight[best] <= 0 || weight[best] < pixels * 0.03 * 0.3 { return nil }
        let total = weight[best]
        return normalize(RGB(r: UInt8(red[best] / total), g: UInt8(green[best] / total), b: UInt8(blue[best] / total)))
    }

    package static func normalize(_ source: RGB) -> RGB {
        let hsl = toHSL(source.r, source.g, source.b)
        return fromHSL(hsl.h, min(0.85, max(0.35, hsl.s)), min(0.72, max(0.55, hsl.l)))
    }

    package static func toHSL(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> (h: Double, s: Double, l: Double) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let maxV = max(r, max(g, b)), minV = min(r, min(g, b))
        let delta = maxV - minV
        let l = (maxV + minV) / 2
        let s = delta == 0 ? 0 : delta / (1 - abs(2 * l - 1))
        var h = 0.0
        if delta != 0 {
            if maxV == r { h = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6)) }
            else if maxV == g { h = 60 * ((b - r) / delta + 2) }
            else { h = 60 * ((r - g) / delta + 4) }
        }
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    package static func fromHSL(_ h: Double, _ s: Double, _ l: Double) -> RGB {
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let rgb: (Double, Double, Double)
        switch h {
        case ..<60: rgb = (c, x, 0)
        case ..<120: rgb = (x, c, 0)
        case ..<180: rgb = (0, c, x)
        case ..<240: rgb = (0, x, c)
        case ..<300: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        func channel(_ value: Double) -> UInt8 { UInt8(max(0, min(255, (value + m) * 255)).rounded()) }
        return RGB(r: channel(rgb.0), g: channel(rgb.1), b: channel(rgb.2))
    }
}
