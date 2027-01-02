import SwiftUI
import OptiFinCore

struct ConnectView: View {
    @EnvironmentObject var model: AppModel
    @State private var address = ""
    @State private var busy = false
    @State private var error: String?
    @State private var server: JellyfinServer?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Text("OptiFin").font(.system(size: 42, weight: .bold))
                Text(L.t("Votre Jellyfin, en version cinéma. Connectez-vous à votre serveur pour commencer."))
                    .foregroundStyle(OF.secondary)
                    .frame(maxWidth: 420, alignment: .leading)
                Text(L.t("Serveur Jellyfin 10.9 ou plus récent")).foregroundStyle(OF.tertiary)
                Spacer()
            }
            .padding(48)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 16) {
                if let server {
                    LoginView(server: server) { self.server = nil }
                } else {
                    Text(L.t("Bienvenue sur OptiFin")).font(.title.bold())
                    if !model.accounts.isEmpty {
                        Text(L.t("Comptes")).foregroundStyle(OF.secondary)
                        ForEach(model.accounts) { account in
                            Button {
                                model.switchAccount(account)
                            } label: {
                                HStack {
                                    Text(account.userName).fontWeight(.semibold)
                                    Spacer()
                                    Text(account.serverName).foregroundStyle(OF.secondary)
                                }
                                .padding(12)
                                .ofGlass(cornerRadius: 12)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !model.discovered.isEmpty {
                        Text(L.t("Sur ce réseau")).foregroundStyle(OF.secondary)
                        ForEach(model.discovered) { found in
                            Button(found.name) { address = found.address.absoluteString; Task { await probe() } }
                                .buttonStyle(.plain)
                        }
                    }
                    TextField(L.t("Adresse du serveur"), text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await probe() } }
                    if let error { Text(error).foregroundStyle(OF.danger) }
                    HStack {
                        Button(L.t("Continuer")) { Task { await probe() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                            .ofGlassButton(prominent: true)
                        Button(L.t("Essayer avec le serveur de démonstration")) {
                            address = "https://demo.jellyfin.org/stable"
                            Task { await probe(demo: true) }
                        }
                        .ofGlassButton()
                    }
                }
                Spacer()
            }
            .padding(40)
            .frame(width: 460)
            .ofGlass(cornerRadius: 0)
        }
    }

    private func probe(demo: Bool = false) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let found = try await AuthService(identity: model.identity).probe(address)
            server = found
            if demo { /* login screen offers demo user */ }
        } catch {
            self.error = demo ? L.t("Le serveur de démonstration ne répond pas. Réessayez plus tard.") : ((error as? ApiException)?.userMessage ?? error.localizedDescription)
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    let server: JellyfinServer
    var onBack: () -> Void
    @State private var users: [PublicUser] = []
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var quickConnect = false
    @State private var code: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(L.t("Changer de serveur"), action: onBack).buttonStyle(.plain).foregroundStyle(OF.accent)
            Text(server.name).font(.title2.bold())
            if server.baseURL.scheme == "http" {
                Text(L.t("Connexion non chiffrée : mot de passe et jeton passent en clair sur le réseau."))
                    .font(.callout).foregroundStyle(.orange)
            }
            if !users.isEmpty {
                Text(L.t("Qui regarde ?")).foregroundStyle(OF.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(users) { user in
                            Button(user.name) { username = user.name }
                                .ofGlassButton()
                        }
                    }
                }
            }
            if quickConnect {
                Button(L.t("Se connecter avec Quick Connect")) { Task { await startQuickConnect() } }
                    .disabled(busy)
                    .ofGlassButton()
                Text(L.t("Un code s’affiche : validez-le depuis Jellyfin sur votre téléphone."))
                    .font(.callout).foregroundStyle(OF.secondary)
            }
            if let code {
                Text(code).font(.system(size: 36, weight: .bold, design: .rounded))
                Text(L.t("En attente d’autorisation…")).foregroundStyle(OF.secondary)
            }
            Text(L.t("Ou avec un mot de passe")).foregroundStyle(OF.secondary)
            TextField(L.t("Nom d’utilisateur"), text: $username).textFieldStyle(.roundedBorder)
            SecureField(L.t("Mot de passe"), text: $password).textFieldStyle(.roundedBorder)
                .onSubmit { Task { await login() } }
            if let error { Text(error).foregroundStyle(OF.danger) }
            Button(L.t("Se connecter")) { Task { await login() } }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || username.isEmpty)
                .ofGlassButton(prominent: true)
        }
        .task {
            let auth = AuthService(identity: model.identity)
            users = await auth.publicUsers(server)
            quickConnect = await auth.quickConnectEnabled(server)
            if server.baseURL.host == "demo.jellyfin.org" { username = "demo" }
        }
    }

    private func login() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let session = try await AuthService(identity: model.identity).login(server, username: username, password: password)
            model.open(session)
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? error.localizedDescription
        }
    }

    private func startQuickConnect() async {
        busy = true
        defer { busy = false }
        do {
            let auth = AuthService(identity: model.identity)
            let ticket = try await auth.initiateQuickConnect(server)
            code = ticket.code
            let session = try await auth.awaitQuickConnect(server, ticket: ticket)
            model.open(session)
        } catch {
            self.error = (error as? ApiException)?.userMessage ?? L.t("Le code a expiré. Réessayez.")
            code = nil
        }
    }
}
