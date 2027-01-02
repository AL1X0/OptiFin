import SwiftUI
import OptiFinCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var checking = false

    var body: some View {
        Form {
            Section(L.t("Lecture")) {
                Picker(L.t("Débit maximal"), selection: bitrate) {
                    ForEach(AppSettings.bitrates, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker(L.t("Langue audio"), selection: language(\.audioLanguage)) {
                    Text(L.t("Réglage du serveur")).tag(Optional<String>.none)
                    ForEach(AppSettings.languages, id: \.0) { Text($0.1).tag(Optional($0.0)) }
                }
                Picker(L.t("Langue des sous-titres"), selection: language(\.subtitleLanguage)) {
                    Text(L.t("Réglage du serveur")).tag(Optional<String>.none)
                    ForEach(AppSettings.languages, id: \.0) { Text($0.1).tag(Optional($0.0)) }
                }
                Picker(L.t("Sous-titres"), selection: subtitleMode) {
                    Text(AppSettings.label(.server)).tag(SubtitleMode.server)
                    Text(AppSettings.label(.always)).tag(SubtitleMode.always)
                    Text(AppSettings.label(.forcedOnly)).tag(SubtitleMode.forcedOnly)
                    Text(AppSettings.label(.none)).tag(SubtitleMode.none)
                }
                Toggle(L.t("Passer automatiquement les génériques et intros"), isOn: flag(\.autoSkipSegments))
                Toggle(L.t("Lire l’épisode suivant automatiquement"), isOn: flag(\.autoPlayNext))
                Toggle(L.t("Audio en passthrough (HDMI)"), isOn: flag(\.audioPassthrough))
                Slider(value: scale, in: 0.5...2, step: 0.05) { Text(L.t("Taille des sous-titres")) }
            }
            Section(L.t("Comptes")) {
                ForEach(model.accounts) { account in
                    HStack {
                        Text(account.userName)
                        Text(account.serverName).foregroundStyle(OF.secondary)
                        Spacer()
                        if account.id == model.session?.account.id { Text(L.t("Actif")).foregroundStyle(OF.accent) }
                        else { Button(L.t("Ouvrir")) { model.switchAccount(account) } }
                    }
                }
                Button(L.t("Se déconnecter")) { model.signOut(forget: false) }
                Button(L.t("Oublier ce compte"), role: .destructive) { model.signOut(forget: true) }
            }
            Section(L.t("Mises à jour")) {
                Text(L.f("Version {0}", model.version))
                if let update = model.update {
                    Text(L.f("Version {0} disponible", update.version))
                    Button(L.t("Télécharger la mise à jour")) { NSWorkspace.shared.open(update.url) }
                }
                Button(checking ? L.t("Vérification…") : L.t("Rechercher une mise à jour")) {
                    checking = true
                    Task { await model.checkUpdate(silent: false); checking = false }
                }
            }
            Section(L.t("Diagnostic")) {
                Toggle(L.t("Journal détaillé"), isOn: flag(\.debugMode))
                Button(L.t("Journaux")) { model.stack.append(.logs) }
                Button(L.t("Afficher le dossier des journaux")) {
                    NSWorkspace.shared.open(AppLog.directory)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var bitrate: Binding<Int64> {
        Binding(get: { model.settings.maxBitrate }, set: { model.settings.maxBitrate = $0; model.saveSettings() })
    }
    private var subtitleMode: Binding<SubtitleMode> {
        Binding(get: { model.settings.subtitleMode }, set: { model.settings.subtitleMode = $0; model.saveSettings() })
    }
    private var scale: Binding<Double> {
        Binding(get: { model.settings.subtitleScale }, set: { model.settings.subtitleScale = $0; model.saveSettings() })
    }
    private func flag(_ key: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.settings[keyPath: key] }, set: { model.settings[keyPath: key] = $0; model.saveSettings() })
    }
    private func language(_ key: WritableKeyPath<AppSettings, String?>) -> Binding<String?> {
        Binding(get: { model.settings[keyPath: key] }, set: { model.settings[keyPath: key] = $0; model.saveSettings() })
    }
}

struct LogsView: View {
    @State private var text = AppLog.export()

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(L.t("Journaux")).font(.title2.bold())
                Spacer()
                Button(L.t("Actualiser")) { text = AppLog.export() }
                Button(L.t("Copier")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            .padding()
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        }
    }
}
