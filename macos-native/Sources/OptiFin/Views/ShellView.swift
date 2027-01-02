import SwiftUI
import OptiFinCore

struct ShellView: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var searchFocused: Bool
    @State private var partyOpen = false

    var body: some View {
        ofGlassGroup {
            HStack(spacing: 0) {
                sidebar
                VStack(spacing: 0) {
                    topBar
                    Divider().overlay(OF.stroke)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.focusSearch) { focused in
            if focused { searchFocused = true; model.focusSearch = false }
        }
        .onChange(of: model.searchText) { text in model.search(text) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OptiFin").font(.title2.bold()).padding(.bottom, 12)
            nav(L.t("Accueil"), "house", .home)
            nav(L.t("Bibliothèques"), "rectangle.stack", .libraries)
            if model.requestsAvailable {
                nav(L.t("Demandes"), "sparkles", .requests, badge: model.requestsNews)
            }
            nav(L.t("Téléchargements"), "arrow.down.circle", .downloads, badge: model.downloads.filter { $0.status == .running || $0.status == .queued }.count)
            Spacer()
            if let party = model.party {
                Text(party.name).font(.caption).foregroundStyle(OF.accent)
            }
            Button(L.t("Paramètres")) { model.stack = [.settings] }
                .buttonStyle(.plain).foregroundStyle(OF.secondary)
            Text(model.session?.account.userName ?? "").font(.caption).foregroundStyle(OF.tertiary)
        }
        .padding(20)
        .frame(width: 220, alignment: .topLeading)
        .foregroundStyle(OF.text)
        .ofGlass(cornerRadius: 0)
        .layoutPriority(1)
    }

    private func nav(_ title: String, _ icon: String, _ tab: Tab, badge: Int = 0) -> some View {
        Button {
            model.tab = tab
            model.stack = []
            model.searchText = ""
        } label: {
            HStack {
                Image(systemName: icon)
                Text(title)
                Spacer()
                if badge > 0 {
                    Text("\(badge)").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(OF.accent, in: Capsule()).foregroundStyle(.black)
                }
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(model.tab == tab && model.stack.isEmpty ? OF.accent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .ofIconButton()
                .disabled(model.stack.isEmpty && model.selection.isEmpty)
                .help(L.t("Retour"))
            TextField(L.t("Rechercher"), text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .ofGlass(cornerRadius: 18)
                .frame(maxWidth: 420)
            Spacer()
            if !model.selection.isEmpty {
                Text(L.f("{0} sélectionnés", model.selection.count)).foregroundStyle(OF.secondary)
                Button(L.t("Vu")) { Task { await model.markSelection(played: true) } }.ofGlassButton()
                Button(L.t("Non vu")) { Task { await model.markSelection(played: false) } }.ofGlassButton()
                Button(L.t("Favoris")) { Task { await model.favoriteSelection() } }.ofGlassButton()
                Button(L.t("Quitter la sélection")) { model.selection.removeAll() }.ofGlassButton()
            }
            Button {
                partyOpen.toggle()
            } label: {
                Label(model.party?.name ?? L.t("Soirée"), systemImage: "person.2")
            }
            .ofGlassButton()
            .help(L.t("Soirée : regarder ensemble"))
            .popover(isPresented: $partyOpen, arrowEdge: .bottom) {
                PartyPopover()
                    .environmentObject(model)
                    .frame(width: 320)
            }
            if model.home?.fromCache == true {
                Text(L.t("Hors ligne")).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .ofGlass(cornerRadius: 0)
    }

    @ViewBuilder
    private var content: some View {
        if let route = model.stack.last {
            switch route {
            case .details(let id): DetailsView(id: id).id(id)
            case .library(let item): LibraryView(library: item).id(item.id)
            case .person(let id): PersonView(id: id).id(id)
            case .settings: SettingsView()
            case .logs: LogsView()
            case .search: SearchView()
            }
        } else {
            switch model.tab {
            case .home: HomeView()
            case .libraries: LibrariesView()
            case .requests: RequestsView()
            case .downloads: DownloadsView()
            }
        }
    }
}

private struct PartyPopover: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var parties: [GroupInfo] = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Soirée")).font(.headline)
            Text(L.t("Regardez un film à plusieurs, chacun chez soi : lecture, pause et avance sont synchronisées."))
                .font(.caption)
                .foregroundStyle(OF.secondary)
            if let party = model.party {
                Text(party.name).font(.title3.weight(.semibold))
                Text(L.f("Participants ({0})", party.participants.count)).foregroundStyle(OF.secondary)
                ForEach(party.participants, id: \.self) { Text($0) }
                Text(L.t("Lancez un film ou un épisode : il démarre chez tout le monde, au même moment."))
                    .font(.caption)
                    .foregroundStyle(OF.secondary)
                Button(L.t("Quitter la soirée")) { Task { await model.leaveParty() } }
                    .ofGlassButton()
            } else {
                TextField(L.t("Nom de la soirée"), text: $name)
                    .textFieldStyle(.roundedBorder)
                Button(L.t("Créer une soirée")) { Task { await model.createParty(name) } }
                    .ofGlassButton(prominent: true)
                Text(L.t("Soirées en cours")).font(.subheadline.weight(.semibold))
                if loading {
                    ProgressView().controlSize(.small)
                } else if parties.isEmpty {
                    Text(L.t("Aucune soirée pour le moment.")).foregroundStyle(OF.secondary)
                } else {
                    ForEach(parties) { party in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(party.name)
                                Text(L.f("Participants ({0})", party.participants.count))
                                    .font(.caption)
                                    .foregroundStyle(OF.secondary)
                            }
                            Spacer()
                            Button(L.t("Rejoindre")) { Task { await model.joinParty(party.id) } }
                                .ofGlassButton()
                        }
                    }
                }
            }
        }
        .padding(16)
        .task {
            parties = await model.listParties()
            loading = false
        }
    }
}
