import SwiftUI
import OptiFinCore

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    let library: MediaItem
    @State private var query: LibraryQuery
    @State private var items: [MediaItem] = []
    @State private var total = 0
    @State private var loading = false
    @State private var filters: LibraryFilterOptions?
    @State private var error: String?
    @State private var loadID = 0

    init(library: MediaItem) {
        self.library = library
        var initial = LibraryQuery.of(library)
        initial.descending = initial.sort.defaultDescending
        _query = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(library.name).font(.title2.bold())
                Text(L.count(total, "{0} élément", "{0} éléments")).foregroundStyle(OF.secondary)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    OFChoiceButton(
                        title: query.sort.label,
                        current: query.sort,
                        options: LibrarySort.allCases.map { ($0, $0.label) }
                    ) { sort in
                        query.sort = sort
                        query.descending = sort.defaultDescending
                    }
                    Button {
                        query.descending.toggle()
                    } label: {
                        Image(systemName: query.descending ? "arrow.down" : "arrow.up")
                    }
                    .ofIconButton(size: 36)
                    .help(query.descending ? L.t("Décroissant") : L.t("Croissant"))
                    .accessibilityLabel(query.descending ? L.t("Décroissant") : L.t("Croissant"))
                    OFChoiceButton(
                        title: playedLabel,
                        current: playedChoice,
                        options: [(0, L.t("Tous")), (1, L.t("Non vus")), (2, L.t("Vus"))]
                    ) { choice in
                        query.played = choice == 1 ? false : (choice == 2 ? true : nil)
                    }
                    Button(L.t("Favoris")) { query.favoritesOnly.toggle() }
                        .buttonStyle(.plain)
                        .ofPillChrome(selected: query.favoritesOnly, accent: true)
                    OFChoiceButton(
                        title: resolutionLabel,
                        current: query.resolution,
                        options: [(.any, L.t("Toutes résolutions")), (.hd, "HD"), (.uhd, "4K")]
                    ) { query.resolution = $0 }
                    OFMultiChoiceButton(
                        title: query.genreIds.isEmpty ? "Genres" : L.f("Genres ({0})", query.genreIds.count),
                        options: (filters?.genres ?? []).map { ($0.id, $0.name) },
                        chosen: query.genreIds,
                        emptyLabel: L.t("Tous les genres"),
                        clearLabel: L.t("Tous les genres"),
                        toggle: { id in
                            if let index = query.genreIds.firstIndex(of: id) { query.genreIds.remove(at: index) }
                            else { query.genreIds.append(id) }
                        },
                        clear: { query.genreIds = [] }
                    )
                    OFMultiChoiceButton(
                        title: query.years.isEmpty ? L.t("Années") : L.f("Années ({0})", query.years.count),
                        options: (filters?.years ?? []).map { ($0, String($0)) },
                        chosen: query.years,
                        emptyLabel: L.t("Aucune année"),
                        clearLabel: L.t("Réinitialiser"),
                        toggle: { year in
                            if let index = query.years.firstIndex(of: year) { query.years.remove(at: index) }
                            else { query.years.append(year) }
                        },
                        clear: { query.years = [] }
                    )
                    if query.activeFilterCount > 0 {
                        Button {
                            let sort = query.sort
                            let descending = query.descending
                            query = LibraryQuery.of(library)
                            query.sort = sort
                            query.descending = descending
                        } label: {
                            Label(L.t("Réinitialiser"), systemImage: "arrow.counterclockwise")
                        }
                        .ofGlassButton()
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 14)
            if let error { Text(error).foregroundStyle(OF.danger).padding() }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 16)], spacing: 20) {
                    ForEach(items) { item in
                        MediaCard(item: item)
                            .onAppear { if item.id == items.last?.id { Task { await loadMore() } } }
                    }
                }
                .padding(24)
                if loading { ProgressView().padding() }
            }
        }
        .task(id: query) { await reload() }
        .task {
            filters = try? await model.media?.filterOptions(query)
        }
    }

    private var playedChoice: Int {
        switch query.played {
        case false: return 1
        case true: return 2
        default: return 0
        }
    }

    private var playedLabel: String {
        switch query.played {
        case false: return L.t("Non vus")
        case true: return L.t("Vus")
        default: return L.t("Tous")
        }
    }

    private var resolutionLabel: String {
        switch query.resolution {
        case .hd: return "HD"
        case .uhd: return "4K"
        case .any: return L.t("Toutes résolutions")
        }
    }

    private func reload() async {
        loadID += 1
        let id = loadID
        items = []
        total = 0
        loading = false
        error = nil
        await loadMore(id)
    }

    private func loadMore(_ id: Int? = nil) async {
        let token = id ?? loadID
        guard !loading, let media = model.media else { return }
        if total > 0 && items.count >= total { return }
        loading = true
        defer { if token == loadID { loading = false } }
        do {
            let page = try await media.page(query, start: items.count, limit: 60)
            guard token == loadID else { return }
            items.append(contentsOf: page.items)
            total = page.total
            error = nil
        } catch {
            guard token == loadID, !Task.isCancelled else { return }
            if (error as? ApiException)?.detail == "cancelled" { return }
            self.error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }
}

struct PersonView: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var person: MediaItem?
    @State private var credits: [MediaItem] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    Artwork(ref: person?.primary, width: 160, height: 240)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(person?.name ?? "").font(.largeTitle.bold())
                        if let overview = person?.overview { Text(overview).foregroundStyle(OF.secondary) }
                    }
                }
                PosterRow(title: L.t("Filmographie"), items: credits)
            }
            .padding(28)
        }
        .task {
            person = try? await model.media?.person(id)
            credits = (try? await model.media?.credits(personId: id)) ?? []
        }
    }
}

struct SearchView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let results = model.searchResults {
                    if results.isEmpty {
                        Text(L.t("Aucun résultat")).foregroundStyle(OF.secondary).padding(28)
                    }
                    group(L.t("Films"), results.movies)
                    group(L.t("Séries"), results.series)
                    group(L.t("Épisodes"), results.episodes, landscape: true)
                    group(L.t("Personnes"), results.people)
                    group(L.t("Autres"), results.others)
                } else {
                    ProgressView().padding(40)
                }
            }
            .padding(.vertical, 16)
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [MediaItem], landscape: Bool = false) -> some View {
        if !items.isEmpty { PosterRow(title: title, items: items, landscape: landscape) }
    }
}
