import Foundation

package enum LibrarySort: String, CaseIterable, Hashable, Sendable {
    case title, dateAdded, premiereDate, rating, runtime, year

    package var label: String {
        switch self {
        case .title: return L.t("Titre")
        case .dateAdded: return L.t("Date d’ajout")
        case .premiereDate: return L.t("Date de sortie")
        case .rating: return L.t("Note")
        case .runtime: return L.t("Durée")
        case .year: return L.t("Année")
        }
    }

    package var defaultDescending: Bool { self != .title }

    package var sortFields: String {
        switch self {
        case .title: return "SortName"
        case .dateAdded: return "DateCreated,SortName"
        case .premiereDate: return "PremiereDate,SortName"
        case .rating: return "CommunityRating,SortName"
        case .runtime: return "Runtime,SortName"
        case .year: return "ProductionYear,SortName"
        }
    }
}

package enum ResolutionFilter: Hashable, Sendable { case any, hd, uhd }

package struct LibraryQuery: Sendable, Equatable {
    package init(parentId: String? = nil, kinds: [MediaKind] = [], recursive: Bool = true, sort: LibrarySort = .title, descending: Bool = false, played: Bool? = nil, favoritesOnly: Bool = false, genreIds: [String] = [], years: [Int] = [], resolution: ResolutionFilter = .any) {
        self.parentId = parentId
        self.kinds = kinds
        self.recursive = recursive
        self.sort = sort
        self.descending = descending
        self.played = played
        self.favoritesOnly = favoritesOnly
        self.genreIds = genreIds
        self.years = years
        self.resolution = resolution
    }

    package var parentId: String?
    package var kinds: [MediaKind] = []
    package var recursive = true
    package var sort: LibrarySort = .title
    package var descending = false
    package var played: Bool?
    package var favoritesOnly = false
    package var genreIds: [String] = []
    package var years: [Int] = []
    package var resolution: ResolutionFilter = .any

    package var activeFilterCount: Int {
        (played != nil ? 1 : 0) + (favoritesOnly ? 1 : 0) + (genreIds.isEmpty ? 0 : 1) + (years.isEmpty ? 0 : 1) + (resolution == .any ? 0 : 1)
    }

    package static func defaultKinds(for type: LibraryType?) -> [MediaKind] {
        switch type {
        case .movies: return [.movie]
        case .tvShows: return [.series]
        case .boxSets: return [.boxSet]
        case .music: return [.musicAlbum]
        case .musicVideos: return [.musicVideo]
        case .playlists: return [.playlist]
        default: return []
        }
    }

    package static func recursive(for type: LibraryType?) -> Bool {
        switch type {
        case .homeVideos, .photos, .folders, .unknown, nil: return false
        default: return true
        }
    }

    package static func of(_ library: MediaItem) -> LibraryQuery {
        LibraryQuery(parentId: library.id, kinds: defaultKinds(for: library.libraryType), recursive: recursive(for: library.libraryType))
    }
}

package struct PageResult<T: Sendable>: Sendable {
    package var items: [T]
    package var total: Int
}

package struct LibraryFilterOptions: Sendable {
    package var genres: [NamedRef]
    package var years: [Int]
}

package struct SearchResults: Sendable {
    package var movies: [MediaItem]
    package var series: [MediaItem]
    package var episodes: [MediaItem]
    package var people: [MediaItem]
    package var others: [MediaItem]
    package var isEmpty: Bool { movies.count + series.count + episodes.count + people.count + others.count == 0 }
}

package struct AdjacentEpisodes: Sendable {
    package var previous: MediaItem?
    package var next: MediaItem?
    package static let empty = AdjacentEpisodes(previous: nil, next: nil)
}

package struct MediaRepository: Sendable {
    package let api: JellyfinClient
    package let userId: String
    package init(api: JellyfinClient, userId: String) {
        self.api = api
        self.userId = userId
    }

    private let cardFields = "PrimaryImageAspectRatio,ChildCount"
    private let featuredFields = "Overview,Genres,PrimaryImageAspectRatio"
    private let episodeFields = "Overview,PrimaryImageAspectRatio"
    private let detailFields = "Overview,Genres,Studios,People,Taglines,RemoteTrailers,MediaSources,MediaStreams,ChildCount,OriginalTitle,PrimaryImageAspectRatio"
    private let cardImages = "Primary,Backdrop,Thumb,Logo"

    private func map(_ items: [BaseItemDto]?) -> [MediaItem] { (items ?? []).map(MediaMapper.fromDto) }

    private func items(_ query: [(String, String?)]) async throws -> BaseItemDtoQueryResult {
        try await api.get("Users/\(userId)/Items", query: query)
    }

    package func userViewsRaw() async throws -> [BaseItemDto] {
        let result: BaseItemDtoQueryResult = try await api.get("Users/\(userId)/Views")
        return result.items ?? []
    }

    package func userViews() async throws -> [MediaItem] { map(try await userViewsRaw()) }

    package func resumeRaw(limit: Int = 16) async throws -> [BaseItemDto] {
        let result: BaseItemDtoQueryResult = try await api.get("Users/\(userId)/Items/Resume", query: [
            ("Limit", "\(limit)"), ("MediaTypes", "Video"), ("Fields", cardFields),
            ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"), ("EnableTotalRecordCount", "false"),
        ])
        return result.items ?? []
    }

    package func nextUpRaw(limit: Int = 16) async throws -> [BaseItemDto] {
        let result: BaseItemDtoQueryResult = try await api.get("Shows/NextUp", query: [
            ("UserId", userId), ("Limit", "\(limit)"), ("Fields", cardFields), ("EnableImageTypes", cardImages),
            ("ImageTypeLimit", "1"), ("EnableTotalRecordCount", "false"), ("EnableResumable", "false"), ("EnableRewatching", "false"),
        ])
        return result.items ?? []
    }

    package func latestRaw(parentId: String, limit: Int = 16) async throws -> [BaseItemDto] {
        try await api.get("Users/\(userId)/Items/Latest", query: [
            ("ParentId", parentId), ("Limit", "\(limit)"), ("GroupItems", "true"), ("Fields", cardFields),
            ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ])
    }

    package func featuredRaw(limit: Int = 12) async throws -> [BaseItemDto] {
        try await items([
            ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series"), ("ImageTypes", "Backdrop"),
            ("Filters", "IsUnplayed"), ("HasOverview", "true"), ("SortBy", "Random"), ("Limit", "\(limit)"),
            ("Fields", featuredFields), ("EnableImageTypes", "Backdrop,Logo,Primary"), ("ImageTypeLimit", "1"),
            ("EnableTotalRecordCount", "false"),
        ]).items ?? []
    }

    package func favoritesRaw(limit: Int = 20) async throws -> [BaseItemDto] {
        try await items([
            ("Recursive", "true"), ("IsFavorite", "true"), ("IncludeItemTypes", "Movie,Series,Episode,BoxSet"),
            ("SortBy", "DatePlayed,SortName"), ("SortOrder", "Descending"), ("Limit", "\(limit)"),
            ("Fields", cardFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"), ("EnableTotalRecordCount", "false"),
        ]).items ?? []
    }

    package func itemRaw(_ id: String) async throws -> BaseItemDto {
        let result = try await items([("Ids", id), ("Fields", detailFields), ("EnableTotalRecordCount", "false")])
        guard let item = result.items?.first else { throw ApiException(.unexpected, L.t("Élément introuvable")) }
        return item
    }

    package func item(_ id: String) async throws -> MediaItem { MediaMapper.fromDto(try await itemRaw(id)) }

    package func person(_ id: String) async throws -> MediaItem {
        MediaMapper.fromDto(try await api.get("Users/\(userId)/Items/\(id)"))
    }

    package func seasons(seriesId: String) async throws -> [MediaItem] {
        let result: BaseItemDtoQueryResult = try await api.get("Shows/\(seriesId)/Seasons", query: [
            ("UserId", userId), ("Fields", cardFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ])
        return map(result.items)
    }

    package func episodes(seriesId: String, seasonId: String) async throws -> [MediaItem] {
        let result: BaseItemDtoQueryResult = try await api.get("Shows/\(seriesId)/Episodes", query: [
            ("UserId", userId), ("SeasonId", seasonId), ("Fields", episodeFields), ("EnableImageTypes", "Primary,Thumb"), ("ImageTypeLimit", "1"),
        ])
        return map(result.items)
    }

    package func downloadableEpisodes(seriesId: String, seasonId: String?) async throws -> [BaseItemDto] {
        var query: [(String, String?)] = [
            ("UserId", userId), ("Fields", detailFields), ("IsMissing", "false"), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ]
        if let seasonId { query.append(("SeasonId", seasonId)) }
        let result: BaseItemDtoQueryResult = try await api.get("Shows/\(seriesId)/Episodes", query: query)
        return (result.items ?? []).filter { ($0.mediaSources?.isEmpty == false) }
    }

    package func nextUp(seriesId: String) async throws -> MediaItem? {
        let result: BaseItemDtoQueryResult = try await api.get("Shows/NextUp", query: [
            ("UserId", userId), ("SeriesId", seriesId), ("Limit", "1"), ("Fields", episodeFields),
            ("EnableResumable", "true"), ("EnableTotalRecordCount", "false"),
        ])
        return result.items?.first.map(MediaMapper.fromDto)
    }

    package func adjacentEpisodes(_ episode: MediaItem) async throws -> AdjacentEpisodes {
        guard let seriesId = episode.seriesId else { return .empty }
        let result: BaseItemDtoQueryResult = try await api.get("Shows/\(seriesId)/Episodes", query: [
            ("UserId", userId), ("AdjacentTo", episode.id), ("Fields", episodeFields),
            ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ])
        return Self.pickAdjacent(result.items ?? [], currentId: episode.id)
    }

    package static func pickAdjacent(_ items: [BaseItemDto], currentId: String) -> AdjacentEpisodes {
        guard let index = items.firstIndex(where: { $0.id == currentId }) else { return .empty }
        let previous = index > 0 ? MediaMapper.fromDto(items[index - 1]) : nil
        let next = index + 1 < items.count ? MediaMapper.fromDto(items[index + 1]) : nil
        return AdjacentEpisodes(previous: previous, next: next)
    }

    package func similar(_ id: String, limit: Int = 16) async throws -> [MediaItem] {
        let result: BaseItemDtoQueryResult = try await api.get("Items/\(id)/Similar", query: [
            ("UserId", userId), ("Limit", "\(limit)"), ("Fields", cardFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ])
        return map(result.items)
    }

    package func children(_ parentId: String, limit: Int = 200) async throws -> [MediaItem] {
        map(try await items([
            ("ParentId", parentId), ("SortBy", "PremiereDate,SortName"), ("Limit", "\(limit)"),
            ("Fields", cardFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ]).items)
    }

    package func credits(personId: String) async throws -> [MediaItem] {
        map(try await items([
            ("PersonIds", personId), ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series"),
            ("SortBy", "PremiereDate,SortName"), ("SortOrder", "Descending"), ("Fields", cardFields),
            ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
        ]).items)
    }

    private func filters(_ query: LibraryQuery) -> [(String, String?)] {
        var result: [(String, String?)] = [("ParentId", query.parentId), ("Recursive", query.recursive ? "true" : "false")]
        let kinds = query.kinds.compactMap(\.apiName)
        if !kinds.isEmpty { result.append(("IncludeItemTypes", kinds.joined(separator: ","))) }
        if let played = query.played { result.append(("IsPlayed", played ? "true" : "false")) }
        if query.favoritesOnly { result.append(("IsFavorite", "true")) }
        if !query.genreIds.isEmpty { result.append(("GenreIds", query.genreIds.joined(separator: "|"))) }
        if !query.years.isEmpty { result.append(("Years", query.years.map(String.init).joined(separator: ","))) }
        if query.resolution == .hd { result.append(("IsHd", "true")) }
        if query.resolution == .uhd { result.append(("Is4K", "true")) }
        return result
    }

    package func page(_ query: LibraryQuery, start: Int, limit: Int) async throws -> PageResult<MediaItem> {
        var q = filters(query)
        q.append(contentsOf: [
            ("SortBy", query.sort.sortFields), ("SortOrder", query.descending ? "Descending" : "Ascending"),
            ("StartIndex", "\(start)"), ("Limit", "\(limit)"), ("Fields", cardFields),
            ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"), ("EnableTotalRecordCount", "true"),
        ])
        let result = try await items(q)
        return PageResult(items: map(result.items), total: result.totalRecordCount ?? result.items?.count ?? 0)
    }

    package func indexOfLetter(_ query: LibraryQuery, letter: String) async throws -> Int {
        if letter == "#" { return 0 }
        var q = filters(query)
        q.append(contentsOf: [("NameLessThan", letter), ("Limit", "0"), ("EnableImages", "false"), ("EnableTotalRecordCount", "true")])
        return try await items(q).totalRecordCount ?? 0
    }

    package func filterOptions(_ query: LibraryQuery) async throws -> LibraryFilterOptions {
        let kinds = query.kinds.compactMap(\.apiName)
        let kindList = kinds.isEmpty ? nil : kinds.joined(separator: ",")
        async let modern: QueryFilters? = try? await api.get("Items/Filters2", query: [("UserId", userId), ("ParentId", query.parentId), ("IncludeItemTypes", kindList)])
        async let legacy: QueryFiltersLegacy? = try? await api.get("Items/Filters", query: [("UserId", userId), ("ParentId", query.parentId), ("IncludeItemTypes", kindList)])
        let genres = ((await modern)?.genres ?? []).compactMap { pair -> NamedRef? in
            guard let id = pair.id, let name = pair.name else { return nil }
            return NamedRef(id: id, name: name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let years = ((await legacy)?.years ?? []).sorted(by: >)
        return LibraryFilterOptions(genres: genres, years: years)
    }

    package static func pickSurprise(_ drawn: [MediaItem], maxMinutes: Int?, excludeId: String?) -> MediaItem? {
        let fitting = drawn.filter { item in
            guard let maxMinutes else { return true }
            guard let ticks = item.runTimeTicks else { return false }
            return ticks <= Int64(maxMinutes) * 60 * 10_000_000
        }
        return fitting.first { $0.id != excludeId } ?? fitting.first
    }

    package func surprise(genreId: String?, maxMinutes: Int?, excludeId: String?) async throws -> MediaItem? {
        for unwatchedOnly in [true, false] {
            var query: [(String, String?)] = [
                ("Recursive", "true"), ("IncludeItemTypes", maxMinutes == nil ? "Movie,Series" : "Movie"), ("SortBy", "Random"),
                ("Limit", "40"), ("Fields", featuredFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"),
                ("EnableTotalRecordCount", "false"),
            ]
            if unwatchedOnly { query.append(("Filters", "IsUnplayed")) }
            if let genreId { query.append(("GenreIds", genreId)) }
            if let pick = Self.pickSurprise(map(try await items(query).items), maxMinutes: maxMinutes, excludeId: excludeId) {
                return pick
            }
        }
        return nil
    }

    package func search(_ term: String) async throws -> SearchResults {
        func byKind(_ kinds: String) async throws -> [MediaItem] {
            map(try await items([
                ("SearchTerm", term), ("Recursive", "true"), ("IncludeItemTypes", kinds), ("Limit", "24"),
                ("Fields", cardFields), ("EnableImageTypes", cardImages), ("ImageTypeLimit", "1"), ("EnableTotalRecordCount", "false"),
            ]).items)
        }
        async let movies = byKind("Movie")
        async let series = byKind("Series")
        async let episodes = byKind("Episode")
        async let others = byKind("BoxSet,Video,MusicVideo")
        async let peopleResult: BaseItemDtoQueryResult = api.get("Persons", query: [
            ("SearchTerm", term), ("UserId", userId), ("Limit", "20"), ("EnableImageTypes", "Primary"),
        ])
        return SearchResults(
            movies: (try? await movies) ?? [],
            series: (try? await series) ?? [],
            episodes: (try? await episodes) ?? [],
            people: map((try? await peopleResult)?.items),
            others: (try? await others) ?? []
        )
    }

    package func setFavorite(_ id: String, _ favorite: Bool) async throws -> UserState {
        let path = "Users/\(userId)/FavoriteItems/\(id)"
        let data: UserItemDataDto = favorite ? try await api.post(path, body: nil) : try await api.delete(path)
        return state(of: data)
    }

    package func setPlayed(_ id: String, _ played: Bool) async throws -> UserState {
        let path = "Users/\(userId)/PlayedItems/\(id)"
        let data: UserItemDataDto = played ? try await api.post(path, body: nil) : try await api.delete(path)
        return state(of: data)
    }

    private func state(of data: UserItemDataDto) -> UserState {
        UserState(played: data.played ?? false, favorite: data.isFavorite ?? false, positionTicks: data.playbackPositionTicks ?? 0, playedPercentage: data.playedPercentage, unplayedCount: data.unplayedItemCount)
    }
}
