import AppKit
import SwiftUI
import OptiFinCore

/// Image Jellyfin servie par ImageStore (disque, 10 téléchargements, la dernière passe devant).
struct Artwork: View {
    @EnvironmentObject var model: AppModel
    var ref: ImageRef?
    var width: CGFloat
    var height: CGFloat
    var corner: CGFloat = 10
    var fillsWidth = false

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(OF.raised)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(OF.tertiary)
            }
        }
        .frame(width: fillsWidth ? nil : width, height: height)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: ref) { await load() }
    }

    private func load() async {
        image = nil
        guard let ref, let api = model.api else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let url = ImageURLs.image(ref, baseURL: api.baseURL, logicalWidth: Double(width), scale: Double(scale))
        if let cached = await model.imageStore.cached(url), let loaded = NSImage(contentsOf: cached) {
            image = loaded
            return
        }
        if let file = try? await model.imageStore.get(url), let loaded = NSImage(contentsOf: file) {
            image = loaded
        }
    }
}

struct MediaCard: View {
    @EnvironmentObject var model: AppModel
    let item: MediaItem
    var landscape = false
    var width: CGFloat = 148

    private var height: CGFloat { landscape ? width * 9 / 16 : width * 3 / 2 }

    var body: some View {
        Button {
            if NSEvent.modifierFlags.contains(.command) {
                if model.selection.contains(item.id) { model.selection.remove(item.id) }
                else { model.selection.insert(item.id) }
            } else if !model.selection.isEmpty {
                if model.selection.contains(item.id) { model.selection.remove(item.id) }
                else { model.selection.insert(item.id) }
            } else {
                model.openItem(item)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottom) {
                    Artwork(ref: landscape ? item.landscape : item.poster, width: width, height: height)
                    if let progress = item.user.progress {
                        GeometryReader { geo in
                            Rectangle().fill(OF.accent).frame(width: geo.size.width * progress, height: 3)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                    if model.selection.contains(item.id) {
                        RoundedRectangle(cornerRadius: 10).stroke(OF.accent, lineWidth: 3)
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(OF.accent).padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    if item.user.played {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.white).padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                .frame(width: width, height: height)
                Text(item.seriesName ?? item.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(OF.secondary).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu { CardMenu(item: item) }
    }

    private var subtitle: String {
        if item.kind == .episode { return [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · ") }
        return MediaFormat.metadata(item).prefix(2).joined(separator: " · ")
    }
}

struct CardMenu: View {
    @EnvironmentObject var model: AppModel
    let item: MediaItem

    var body: some View {
        if item.kind.isPlayableVideo || item.kind == .series {
            Button(item.resumePosition > 5 ? L.t("Reprendre") : L.t("Lecture")) {
                Task { await model.play(item) }
            }
            if item.resumePosition > 5 {
                Button(L.t("Lire depuis le début")) { Task { await model.play(item, fromStart: true) } }
            }
        }
        Button(L.t("Afficher la fiche")) { model.openItem(item) }
        Button(item.user.favorite ? L.t("Retirer des favoris") : L.t("Ajouter aux favoris")) {
            Task { try? await model.media?.setFavorite(item.id, !item.user.favorite); await model.refreshHome() }
        }
        Button(item.user.played ? L.t("Marquer comme non vu") : L.t("Marquer comme vu")) {
            Task { try? await model.media?.setPlayed(item.id, !item.user.played); await model.refreshHome() }
        }
        if item.kind.isPlayableVideo {
            Button(L.t("Télécharger")) { Task { await model.download(item) } }
        }
    }
}

struct PosterRow: View {
    let title: String
    let items: [MediaItem]
    var landscape = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).padding(.horizontal, 28)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(items) { item in
                        MediaCard(item: item, landscape: landscape, width: landscape ? 240 : 148)
                    }
                }
                .padding(.horizontal, 28)
            }
        }
    }
}
