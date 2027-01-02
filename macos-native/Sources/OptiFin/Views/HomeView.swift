import SwiftUI
import OptiFinCore

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var featuredIndex = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let error = model.homeError, model.home == nil {
                    VStack(spacing: 12) {
                        Text(error)
                        Button(L.t("Réessayer")) { Task { await model.refreshHome() } }
                            .ofGlassButton(prominent: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                }
                if let featured = model.home?.featured, !featured.isEmpty {
                    featuredBanner(featured[featuredIndex % featured.count], count: featured.count)
                }
                ForEach(model.home?.sections ?? []) { section in
                    PosterRow(title: section.title, items: section.items, landscape: section.landscape)
                }
                if model.home == nil && model.homeError == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .padding(.vertical, 20)
        }
        .background(OF.background)
        .task { if model.home == nil { await model.refreshHome() } }
    }

    private func featuredBanner(_ item: MediaItem, count: Int) -> some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(ref: item.backdrop, width: 980, height: 420, corner: 0, fillsWidth: true)
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                if item.logo != nil {
                    Artwork(ref: item.logo, width: 280, height: 80, corner: 0)
                }
                Text(item.name).font(.system(size: 36, weight: .bold))
                Text(MediaFormat.metadata(item).joined(separator: "  ·  ")).foregroundStyle(OF.secondary)
                if let overview = item.overview {
                    Text(overview).lineLimit(3).frame(maxWidth: 560, alignment: .leading).foregroundStyle(OF.secondary)
                }
                HStack {
                    Button { Task { await model.play(item) } } label: {
                        Label(item.resumePosition > 5 ? L.t("Reprendre") : L.t("Lecture"), systemImage: "play.fill")
                    }
                    .ofGlassButton(prominent: true)
                    Button(L.t("Infos")) { model.openItem(item) }
                        .ofGlassButton()
                    Spacer()
                    if count > 1 {
                        Button { featuredIndex = (featuredIndex + count - 1) % count } label: { Image(systemName: "chevron.left") }
                            .ofIconButton()
                        Button { featuredIndex = (featuredIndex + 1) % count } label: { Image(systemName: "chevron.right") }
                            .ofIconButton()
                    }
                }
            }
            .padding(28)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 420)
    }
}

struct LibrariesView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 16) {
                ForEach(model.libraries) { library in
                    Button { model.stack.append(.library(library)) } label: {
                        ZStack(alignment: .bottomLeading) {
                            Artwork(ref: library.primary ?? library.backdrop, width: 260, height: 146)
                            Text(library.name).font(.headline).padding(12)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
        }
    }
}
