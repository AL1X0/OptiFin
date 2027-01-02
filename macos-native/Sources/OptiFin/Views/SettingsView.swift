import SwiftUI
import OptiFinCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var checking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.t("Paramètres")).font(.title.bold()).padding(.bottom, 8)
                section(L.t("Comptes"))
                ForEach(model.accounts) { account in
                    row(account.userName, account.serverName) {
                        HStack(spacing: 8) {
                            if account.id == model.session?.account.id {
                                Text(L.t("Actif")).foregroundStyle(OF.accent)
                            } else {
                                Button(L.t("Ouvrir")) { model.switchAccount(account) }.ofGlassButton()
                            }
                        }
                    }
                }
                row(L.t("Se déconnecter"), nil) {
                    HStack(spacing: 8) {
                        Button(L.t("Se déconnecter")) { model.signOut(forget: false) }.ofGlassButton()
                        Button(L.t("Oublier ce compte")) { model.signOut(forget: true) }.ofGlassButton()
                    }
                }
                section(L.t("Lecture"))
                row(L.t("Débit maximal"), nil) {
                    OFChoiceButton(
                        title: AppSettings.bitrates.first { $0.0 == model.settings.maxBitrate }?.1 ?? "Maximum",
                        current: model.settings.maxBitrate,
                        options: AppSettings.bitrates.map { ($0.0, $0.1) }
                    ) { model.settings.maxBitrate = $0; model.saveSettings() }
                }
                row(L.t("Langue audio"), nil) {
                    OFChoiceButton(
                        title: languageTitle(model.settings.audioLanguage),
                        current: model.settings.audioLanguage ?? "",
                        options: languageOptions
                    ) { model.settings.audioLanguage = $0.isEmpty ? nil : $0; model.saveSettings() }
                }
                row(L.t("Langue des sous-titres"), nil) {
                    OFChoiceButton(
                        title: languageTitle(model.settings.subtitleLanguage),
                        current: model.settings.subtitleLanguage ?? "",
                        options: languageOptions
                    ) { model.settings.subtitleLanguage = $0.isEmpty ? nil : $0; model.saveSettings() }
                }
                row(L.t("Sous-titres"), nil) {
                    OFChoiceButton(
                        title: AppSettings.label(model.settings.subtitleMode),
                        current: model.settings.subtitleMode,
                        options: [
                            (.server, AppSettings.label(.server)),
                            (.always, AppSettings.label(.always)),
                            (.forcedOnly, AppSettings.label(.forcedOnly)),
                            (.none, AppSettings.label(.none)),
                        ]
                    ) { model.settings.subtitleMode = $0; model.saveSettings() }
                }
                row(L.t("Taille des sous-titres"), nil) {
                    Slider(value: scale, in: 0.5...2, step: 0.05).frame(width: 220).tint(OF.accent)
                }
                row(L.t("Passer automatiquement les génériques et intros"), nil) {
                    Toggle("", isOn: flag(\.autoSkipSegments)).labelsHidden().toggleStyle(.switch).tint(OF.accent)
                }
                row(L.t("Lire l’épisode suivant automatiquement"), nil) {
                    Toggle("", isOn: flag(\.autoPlayNext)).labelsHidden().toggleStyle(.switch).tint(OF.accent)
                }
                row(L.t("Audio en passthrough (HDMI)"), nil) {
                    Toggle("", isOn: flag(\.audioPassthrough)).labelsHidden().toggleStyle(.switch).tint(OF.accent)
                }
                section(L.t("Mises à jour"))
                row(L.f("Version {0}", model.version), model.update.map { L.f("Version {0} disponible", $0.version) }) {
                    HStack(spacing: 8) {
                        if let update = model.update {
                            Button(L.t("Télécharger la mise à jour")) { NSWorkspace.shared.open(update.url) }
                                .ofGlassButton(prominent: true)
                        }
                        Button(checking ? L.t("Vérification…") : L.t("Rechercher une mise à jour")) {
                            checking = true
                            Task { await model.checkUpdate(silent: false); checking = false }
                        }
                        .ofGlassButton()
                        .disabled(checking)
                    }
                }
                section(L.t("Diagnostic"))
                row(L.t("Journal détaillé"), nil) {
                    Toggle("", isOn: flag(\.debugMode)).labelsHidden().toggleStyle(.switch).tint(OF.accent)
                }
                row(L.t("Journaux"), nil) {
                    HStack(spacing: 8) {
                        Button(L.t("Journaux")) { model.stack.append(.logs) }.ofGlassButton()
                        Button(L.t("Afficher le dossier des journaux")) {
                            NSWorkspace.shared.open(AppLog.directory)
                        }
                        .ofGlassButton()
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(OF.background)
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(OF.tertiary)
            .padding(.top, 16)
            .padding(.bottom, 4)
    }

    private func row<Control: View>(_ title: String, _ detail: String?, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15))
                if let detail { Text(detail).font(.caption).foregroundStyle(OF.secondary) }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(OF.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var languageOptions: [(String, String)] {
        [("", L.t("Réglage du serveur"))] + AppSettings.languages.map { ($0.0, $0.1) }
    }

    private func languageTitle(_ code: String?) -> String {
        guard let code else { return L.t("Réglage du serveur") }
        return AppSettings.languages.first { $0.0 == code }?.1 ?? code
    }

    private var scale: Binding<Double> {
        Binding(get: { model.settings.subtitleScale }, set: { model.settings.subtitleScale = $0; model.saveSettings() })
    }
    private func flag(_ key: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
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
                    .ofGlassButton()
                Button(L.t("Copier")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .ofGlassButton()
            }
            .padding()
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        }
    }
}
