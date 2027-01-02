import SwiftUI
import OptiFinCore

struct DetailsView: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var item: MediaItem?
    @State private var seasons: [MediaItem] = []
    @State private var season: MediaItem?
    @State private var episodes: [MediaItem] = []
    @State private var similar: [MediaItem] = []
    @State private var error: String?
    @State private var versionId: String?

    var body: some View {
        ScrollView {
            if let item {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        Artwork(ref: item.backdrop ?? item.primary, width: 1100, height: 380, corner: 0, fillsWidth: true)
                            .frame(maxWidth: .infinity)
                            .clipped()
                        LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom)
                    }
                    .frame(height: 380)
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 24) {
                            Artwork(ref: item.poster, width: 180, height: 270)
                            VStack(alignment: .leading, spacing: 10) {
                                Text(item.seriesName ?? item.name).font(.largeTitle.bold())
                                if item.kind == .episode {
                                    Text([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · "))
                                        .foregroundStyle(OF.secondary)
                                }
                                Text(MediaFormat.metadata(item).joined(separator: "  ·  ")).foregroundStyle(OF.secondary)
                                HStack {
                                    ForEach(QualityBadges.of(item.streams(for: versionId)), id: \.self) { badge in
                                        Text(badge).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                            .background(OF.raised, in: Capsule())
                                    }
                                }
                                if let tagline = item.tagline { Text(tagline).italic().foregroundStyle(OF.secondary) }
                                HStack {
                                    if item.kind.isPlayableVideo || item.kind == .series {
                                        Button(item.resumePosition > 5 ? L.t("Reprendre") : L.t("Lecture")) {
                                            Task { await model.play(item, versionId: versionId) }
                                        }
                                        .ofGlassButton(prominent: true)
                                        if item.resumePosition > 5 {
                                            Button(L.t("Lire depuis le début")) {
                                                Task { await model.play(item, fromStart: true, versionId: versionId) }
                                            }
                                        }
                                    }
                                    Button(item.user.favorite ? L.t("Retirer des favoris") : L.t("Ajouter aux favoris")) {
                                        Task { await toggleFavorite() }
                                    }
                                    Button(item.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu")) {
                                        Task { await togglePlayed() }
                                    }
                                    if item.kind.isPlayableVideo {
                                        Button(L.t("Télécharger")) { Task { await model.download(item, versionId: versionId) } }
                                    }
                                }
                                if item.versions.count > 1 {
                                    Picker(L.t("Version"), selection: $versionId) {
                                        ForEach(item.versions) { version in
                                            Text(version.label).tag(Optional(version.id))
                                        }
                                    }
                                    .frame(maxWidth: 360)
                                }
                            }
                        }
                        if let overview = item.overview { Text(overview).frame(maxWidth: 820, alignment: .leading) }
                        if !item.people.isEmpty {
                            Text(L.t("Distribution")).font(.title3.weight(.semibold))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(item.people) { person in
                                        Button { model.stack.append(.person(person.id)) } label: {
                                            VStack {
                                                Artwork(ref: person.image, width: 88, height: 88, corner: 44)
                                                Text(person.name).font(.caption).lineLimit(1)
                                                Text(person.role ?? "").font(.caption2).foregroundStyle(OF.secondary).lineLimit(1)
                                            }
                                            .frame(width: 100)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        if item.kind == .series { seriesBlock }
                        if !similar.isEmpty { PosterRow(title: L.t("Titres similaires"), items: similar) }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let error {
                Text(error).padding(40)
            } else {
                ProgressView().padding(40)
            }
        }
        .task(id: id) { await load() }
    }

    private var seriesBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L.t("Saison"), selection: Binding(get: { season?.id }, set: { id in season = seasons.first { $0.id == id } })) {
                ForEach(seasons) { Text($0.name).tag(Optional($0.id)) }
            }
            .frame(maxWidth: 240)
            .onChange(of: season?.id) { _ in Task { await loadEpisodes() } }
            ForEach(episodes) { episode in
                HStack(alignment: .center, spacing: 14) {
                    Button { model.openItem(episode) } label: {
                        HStack(alignment: .center, spacing: 14) {
                            Artwork(ref: episode.landscape, width: 160, height: 90)
                            VStack(alignment: .leading, spacing: 4) {
                                Text([episode.episodeLabel, episode.name].compactMap { $0 }.joined(separator: " · "))
                                    .fontWeight(.semibold)
                                    .lineLimit(1)
                                Text(episode.overview ?? "")
                                    .lineLimit(2)
                                    .foregroundStyle(OF.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button(L.t("Lecture")) { Task { await model.play(episode) } }
                        .ofGlassButton()
                }
            }
        }
    }

    private func load() async {
        item = nil
        seasons = []
        season = nil
        episodes = []
        similar = []
        error = nil
        do {
            let loaded = try await model.media?.item(id)
            item = loaded
            versionId = loaded?.versions.first?.id
            similar = (try? await model.media?.similar(id)) ?? []
            if loaded?.kind == .series {
                seasons = (try? await model.media?.seasons(seriesId: id)) ?? []
                season = seasons.first
                await loadEpisodes()
            }
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    private func loadEpisodes() async {
        guard let season, let series = item else { return }
        episodes = (try? await model.media?.episodes(seriesId: series.id, seasonId: season.id)) ?? []
    }

    private func toggleFavorite() async {
        guard var item else { return }
        if let state = try? await model.media?.setFavorite(item.id, !item.user.favorite) {
            item.user = state
            self.item = item
        }
    }

    private func togglePlayed() async {
        guard var item else { return }
        if let state = try? await model.media?.setPlayed(item.id, !item.user.played) {
            item.user = state
            self.item = item
        }
    }
}
