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
                                HStack(spacing: 10) {
                                    if item.kind.isPlayableVideo || item.kind == .series {
                                        Button {
                                            Task { await model.play(item, versionId: versionId) }
                                        } label: {
                                            Label(item.resumePosition > 5 ? L.t("Reprendre") : L.t("Lecture"), systemImage: "play.fill")
                                        }
                                        .ofGlassButton(prominent: true)
                                        if item.resumePosition > 5 {
                                            Button {
                                                Task { await model.play(item, fromStart: true, versionId: versionId) }
                                            } label: {
                                                Image(systemName: "arrow.counterclockwise")
                                            }
                                            .ofIconButton()
                                            .help(L.t("Lire depuis le début"))
                                            .accessibilityLabel(L.t("Lire depuis le début"))
                                        }
                                    }
                                    if item.versions.count > 1, let versionId {
                                        OFChoiceButton(
                                            title: L.f("Version : {0}", item.versions.first { $0.id == versionId }?.label ?? L.t("Version")),
                                            current: versionId,
                                            options: item.versions.map { ($0.id, $0.label) }
                                        ) { self.versionId = $0 }
                                    }
                                    if item.kind != .person {
                                        Button { Task { await togglePlayed() } } label: {
                                            Image(systemName: "checkmark")
                                        }
                                        .ofIconButton(active: item.user.played)
                                        .help(item.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu"))
                                        .accessibilityLabel(item.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu"))
                                        Button { Task { await toggleFavorite() } } label: {
                                            Image(systemName: item.user.favorite ? "heart.fill" : "heart")
                                                .foregroundStyle(item.user.favorite ? OF.danger : OF.text)
                                        }
                                        .ofIconButton()
                                        .help(item.user.favorite ? L.t("Retirer des favoris") : L.t("Ajouter aux favoris"))
                                        .accessibilityLabel(item.user.favorite ? L.t("Retirer des favoris") : L.t("Ajouter aux favoris"))
                                    }
                                    if item.kind.isPlayableVideo {
                                        Button { Task { await model.download(item, versionId: versionId) } } label: {
                                            Image(systemName: "arrow.down")
                                        }
                                        .ofIconButton()
                                        .help(L.t("Télécharger"))
                                        .accessibilityLabel(L.t("Télécharger"))
                                    }
                                    if item.resumePosition > 5, let runtime = item.runtime, runtime > 0 {
                                        HStack(spacing: 10) {
                                            ProgressView(value: min(1, item.resumePosition / runtime))
                                                .tint(OF.accent)
                                                .frame(width: 120)
                                            Text(L.f("{0} restantes", MediaFormat.clock(max(0, runtime - item.resumePosition))))
                                                .font(.caption)
                                                .foregroundStyle(OF.secondary)
                                        }
                                    }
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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons) { item in
                        Button(item.name) { season = item }
                            .buttonStyle(.plain)
                            .ofPillChrome(selected: season?.id == item.id, accent: true)
                    }
                }
            }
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
                    Button { Task { await toggleEpisodePlayed(episode) } } label: {
                        Image(systemName: "checkmark")
                            .opacity(episode.user.played ? 1 : 0.5)
                    }
                    .ofIconButton(active: episode.user.played, size: 40)
                    .help(episode.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu"))
                    .accessibilityLabel(episode.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu"))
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

    private func toggleEpisodePlayed(_ episode: MediaItem) async {
        guard let state = try? await model.media?.setPlayed(episode.id, !episode.user.played) else { return }
        if let index = episodes.firstIndex(where: { $0.id == episode.id }) {
            episodes[index].user = state
        }
    }
}
