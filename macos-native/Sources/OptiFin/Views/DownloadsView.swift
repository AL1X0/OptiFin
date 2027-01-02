import SwiftUI
import OptiFinCore

struct DownloadsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.downloads.isEmpty {
                VStack(spacing: 8) {
                    Text(L.t("Aucun téléchargement")).font(.title3)
                    Text(L.t("Les films et épisodes téléchargés se lisent sans réseau.")).foregroundStyle(OF.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.downloads) { record in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(record.name).fontWeight(.semibold)
                            if let subtitle = record.subtitle { Text(subtitle).foregroundStyle(OF.secondary) }
                            Text(status(record)).font(.caption).foregroundStyle(OF.secondary)
                            if record.totalBytes > 0 && record.status != .complete {
                                ProgressView(value: Double(record.doneBytes), total: Double(record.totalBytes))
                            }
                        }
                        Spacer()
                        if record.status == .complete, let item = DownloadManager.item(of: record) {
                            Button { Task { await model.play(item) } } label: { Image(systemName: "play.fill") }
                                .ofIconButton()
                                .help(L.t("Lecture"))
                                .accessibilityLabel(L.t("Lecture"))
                        }
                        if record.status == .running || record.status == .queued {
                            Button { Task { await model.downloadsManager.pause(record.itemId) } } label: { Image(systemName: "pause.fill") }
                                .ofIconButton()
                                .help(L.t("Mettre en pause"))
                                .accessibilityLabel(L.t("Mettre en pause"))
                        }
                        if record.status == .paused || record.status == .failed {
                            Button { Task { await model.downloadsManager.resume(record.itemId) } } label: { Image(systemName: "play.fill") }
                                .ofIconButton()
                                .help(L.t("Reprendre"))
                                .accessibilityLabel(L.t("Reprendre"))
                        }
                        Button { Task { await model.downloadsManager.delete(record.itemId) } } label: { Image(systemName: "trash") }
                            .ofIconButton()
                            .help(L.t("Supprimer"))
                            .accessibilityLabel(L.t("Supprimer"))
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .task { model.downloads = await model.downloadsManager.recordsForAccount() }
    }

    private func status(_ record: DownloadRecord) -> String {
        switch record.status {
        case .queued: return L.t("En attente")
        case .running: return L.f("{0} / {1}", MediaFormat.fileSize(record.doneBytes), MediaFormat.fileSize(max(record.totalBytes, record.doneBytes)))
        case .paused: return L.t("En pause")
        case .complete: return L.t("Disponible hors ligne")
        case .failed: return record.error ?? L.t("Échec")
        }
    }
}

struct RequestsView: View {
    @EnvironmentObject var model: AppModel
    @State private var page: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L.t("Demandes")).font(.largeTitle.bold())
                if let error { Text(error).foregroundStyle(OF.danger) }
                if let title = page["Title"] as? String ?? page["title"] as? String {
                    Text(title).font(.title2)
                }
                if let blocks = page["Blocks"] as? [[String: Any]] ?? page["blocks"] as? [[String: Any]] {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        Text(block["Text"] as? String ?? block["Title"] as? String ?? block["text"] as? String ?? "")
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(OF.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                } else if page.isEmpty && error == nil {
                    ProgressView()
                }
            }
            .padding(28)
        }
        .task { await load() }
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            let described = try await RequestsApi(client: api).describe()
            let pages = described?["Pages"] as? [String] ?? described?["pages"] as? [String] ?? ["home"]
            page = try await RequestsApi(client: api).page(pages.first ?? "home")
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }
}
