import Foundation

package struct HomeSnapshot: Codable, Sendable {
    package var v = 1
    package var views: [BaseItemDto] = []
    package var featured: [BaseItemDto] = []
    package var resume: [BaseItemDto] = []
    package var nextUp: [BaseItemDto] = []
    package var latest: [String: [BaseItemDto]] = [:]
    package var favorites: [BaseItemDto] = []
    package var partial = false

    enum CodingKeys: String, CodingKey {
        case v = "V", views = "Views", featured = "Featured", resume = "Resume", nextUp = "NextUp", latest = "Latest", favorites = "Favorites"
    }
}

package struct HomeSection: Sendable, Identifiable {
    package var title: String
    package var items: [MediaItem]
    package var landscape: Bool
    package var libraryId: String?
    package var id: String { title }
}

package struct HomeData: Sendable {
    package var featured: [MediaItem]
    package var sections: [HomeSection]
    package var libraries: [MediaItem]
    package var fromCache: Bool
}

/// Accueil : cache disque d'abord, puis serveur. Hors ligne, le cache reste utilisable.
package actor HomeRepository {
    private let media: MediaRepository
    private let cacheURL: URL
    private var shown: HomeSnapshot?

    package init(media: MediaRepository, accountId: String, cacheDirectory: URL? = nil) {
        self.media = media
        let safe = accountId.filter { $0.isLetter || $0.isNumber }
        let folder = cacheDirectory ?? AppLog.directory.appendingPathComponent("cache", isDirectory: true)
        cacheURL = folder.appendingPathComponent("home-\(safe).json")
    }

    package func clearCache() { shown = nil }

    package func load() async throws -> [HomeData] {
        var emissions: [HomeData] = []
        let cached = shown ?? readCache()
        if let cached { emissions.append(Self.build(cached, fromCache: true)) }
        do {
            let fresh = try await fetch()
            var display = fresh
            if let cached, !cached.featured.isEmpty {
                let started = Self.startedIds(fresh)
                let kept = cached.featured.filter { !started.contains($0.id) }
                if !kept.isEmpty { display.featured = kept }
            }
            shown = display
            emissions.append(Self.build(display, fromCache: false))
            if !fresh.partial { writeCache(fresh) }
            return emissions
        } catch {
            if cached == nil { throw error }
            AppLog.warn("home", "Accueil en cache (serveur indisponible : \(error.localizedDescription))")
            return emissions
        }
    }

    package func fetch() async throws -> HomeSnapshot {
        async let viewsTask = media.userViewsRaw()
        async let featuredTask = row { try await media.featuredRaw() }
        async let resumeTask = row { try await media.resumeRaw() }
        async let nextTask = row { try await media.nextUpRaw() }
        async let favoritesTask = row { try await media.favoritesRaw() }
        let views = try await viewsTask
        let latestTypes: Set<String> = ["movies", "tvshows", "music", "musicvideos", "homevideos"]
        var latest: [String: [BaseItemDto]] = [:]
        await withTaskGroup(of: (String, [BaseItemDto]).self) { group in
            for view in views where latestTypes.contains(view.collectionType?.lowercased() ?? "") {
                group.addTask {
                    let items = (try? await self.media.latestRaw(parentId: view.id)) ?? []
                    return (view.id, items)
                }
            }
            for await (id, items) in group { latest[id] = items }
        }
        let featured = await featuredTask
        let resume = await resumeTask
        let nextUp = await nextTask
        let favorites = await favoritesTask
        var snapshot = HomeSnapshot(views: views, resume: resume.items, nextUp: nextUp.items, latest: latest, favorites: favorites.items)
        snapshot.partial = featured.failed || resume.failed || nextUp.failed || favorites.failed
        let started = Self.startedIds(snapshot)
        snapshot.featured = Array(featured.items.filter { !started.contains($0.id) }.prefix(8))
        return snapshot
    }

    private func row(_ call: () async throws -> [BaseItemDto]) async -> (items: [BaseItemDto], failed: Bool) {
        do { return (try await call(), false) }
        catch let error as ApiException where error.kind == .unauthorized { return ([], true) }
        catch {
            AppLog.warn("home", "Rangée indisponible : \(error.localizedDescription)")
            return ([], true)
        }
    }

    package static func startedIds(_ snapshot: HomeSnapshot) -> Set<String> {
        Set(snapshot.resume.map(\.id) + snapshot.nextUp.compactMap(\.seriesId))
    }

    package static func build(_ snapshot: HomeSnapshot, fromCache: Bool) -> HomeData {
        let libraries = snapshot.views.map(MediaMapper.fromDto)
        let resume = snapshot.resume.map(MediaMapper.fromDto)
        let resumeIds = Set(resume.map(\.id))
        let nextUp = snapshot.nextUp.map(MediaMapper.fromDto).filter { !resumeIds.contains($0.id) }
        var sections: [HomeSection] = []
        if !resume.isEmpty { sections.append(HomeSection(title: L.t("Reprendre"), items: resume, landscape: true)) }
        if !nextUp.isEmpty { sections.append(HomeSection(title: L.t("À suivre"), items: nextUp, landscape: true)) }
        for library in libraries {
            guard let items = snapshot.latest[library.id], !items.isEmpty else { continue }
            sections.append(HomeSection(title: L.f("Ajouts récents · {0}", library.name), items: items.map(MediaMapper.fromDto), landscape: false, libraryId: library.id))
        }
        if !snapshot.favorites.isEmpty {
            sections.append(HomeSection(title: L.t("Favoris"), items: snapshot.favorites.map(MediaMapper.fromDto), landscape: false))
        }
        let featured = snapshot.featured.map(MediaMapper.fromDto).filter { !$0.backdrops.isEmpty }
        return HomeData(featured: featured, sections: sections, libraries: libraries, fromCache: fromCache)
    }

    private func readCache() -> HomeSnapshot? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        let decoder = JSONDecoder()
        guard let snapshot = try? decoder.decode(HomeSnapshot.self, from: data), snapshot.v == 1 else { return nil }
        return snapshot
    }

    private func writeCache(_ snapshot: HomeSnapshot) {
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = cacheURL.appendingPathExtension("tmp")
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: cacheURL)
            try? FileManager.default.moveItem(at: tmp, to: cacheURL)
        }
    }
}
