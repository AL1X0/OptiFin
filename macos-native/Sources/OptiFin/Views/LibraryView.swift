import SwiftUI
import OptiFinCore

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    let library: MediaItem
    @State private var query = LibraryQuery()
    @State private var items: [MediaItem] = []
    @State private var total = 0
    @State private var loading = false
    @State private var filters: LibraryFilterOptions?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(library.name).font(.title2.bold())
                Spacer()
                Picker(L.t("Tri"), selection: $query.sort) {
                    ForEach(LibrarySort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .frame(width: 180)
                Toggle(L.t("Ordre inverse"), isOn: $query.descending).toggleStyle(.checkbox)
                Menu(L.t("Filtres")) {
                    Button(L.t("Tous")) { query.played = nil; query.favoritesOnly = false; query.resolution = .any }
                    Button(L.t("Non vus")) { query.played = false }
                    Button(L.t("Vus")) { query.played = true }
                    Button(L.t("Favoris")) { query.favoritesOnly = true }
                    Divider()
                    Button("4K") { query.resolution = .uhd }
                    Button("HD") { query.resolution = .hd }
                    if let genres = filters?.genres, !genres.isEmpty {
                        Divider()
                        ForEach(genres) { genre in
                            Button(genre.name) { query.genreIds = [genre.id] }
                        }
                    }
                }
                Text("\(total)").foregroundStyle(OF.secondary)
            }
            .padding(20)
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
        .onAppear {
            query = LibraryQuery.of(library)
            query.descending = query.sort.defaultDescending
        }
        .task(id: query) { await reload() }
        .task {
            filters = try? await model.media?.filterOptions(query)
        }
    }

    private func reload() async {
        items = []
        total = 0
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, let media = model.media else { return }
        if total > 0 && items.count >= total { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await media.page(query, start: items.count, limit: 60)
            items.append(contentsOf: page.items)
            total = page.total
            error = nil
        } catch {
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
