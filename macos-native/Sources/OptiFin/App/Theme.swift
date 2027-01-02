import SwiftUI

enum OF {
    static let background = Color.black
    static let surface = Color(red: 0.055, green: 0.055, blue: 0.063)
    static let raised = Color(red: 0.094, green: 0.094, blue: 0.106)
    static let stroke = Color.white.opacity(0.10)
    static let text = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let secondary = Color.white.opacity(0.64)
    static let tertiary = Color.white.opacity(0.40)
    static let accent = Color(red: 0.30, green: 0.64, blue: 1.0)
    static let danger = Color(red: 1, green: 0.27, blue: 0.23)
}

struct GlassBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OF.stroke, lineWidth: 0.5))
    }
}

extension View {
    /// Verre système sur macOS 26. Avant, un matériau léger : pas de flou maison.
    @ViewBuilder
    func ofGlass(cornerRadius: CGFloat = 16) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    /// Pilule OptiFin, comme Windows : blanc pour l’action principale, voile clair sinon.
    func ofGlassButton(prominent: Bool = false) -> some View {
        buttonStyle(OFPillButtonStyle(prominent: prominent))
    }

    /// Bouton rond à icône : favori, vu, télécharger, depuis le début.
    func ofIconButton(active: Bool = false, size: CGFloat = 44) -> some View {
        buttonStyle(OFPillButtonStyle(prominent: false, icon: true, active: active, iconSize: size))
    }

    /// Pilule de filtre ou de saison, comme les onglets Windows.
    func ofPillChrome(selected: Bool = false, accent: Bool = false) -> some View {
        font(.system(size: 14, weight: .semibold))
            .foregroundStyle(selected ? (accent ? Color.white : Color.black) : OF.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .background(selected ? (accent ? OF.accent : OF.text) : Color.white.opacity(0.12), in: Capsule())
    }

    /// Regroupe les verres voisins : un seul échantillon du fond, moins de travail GPU.
    @ViewBuilder
    func ofGlassGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 20, content: content)
        } else {
            content()
        }
    }
}

/// Même dessin que les boutons Windows : pilule blanche ou voile, cercle pour une icône.
struct OFPillButtonStyle: ButtonStyle {
    var prominent = false
    var icon = false
    var active = false
    var iconSize: CGFloat = 44
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: icon ? 16 : 15, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(prominent ? Color.black : (active ? Color.white : OF.text))
            .padding(.horizontal, icon ? 0 : (prominent ? 22 : 18))
            .padding(.vertical, icon ? 0 : 10)
            .frame(width: icon ? iconSize : nil, height: icon ? iconSize : 40)
            .background(fill, in: Capsule())
            .opacity(!isEnabled ? 0.4 : (configuration.isPressed ? 0.82 : 1))
            .contentShape(Capsule())
    }

    private var fill: Color {
        if prominent { return OF.text }
        if active { return OF.accent }
        return Color.white.opacity(icon ? 0.15 : 0.20)
    }
}

/// Liste déroulante en pilule, comme les ComboBox Windows.
struct OFChoiceButton<ID: Hashable>: View {
    var title: String
    var current: ID
    var options: [(ID, String)]
    var selected = false
    var pick: (ID) -> Void

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    pick(option.0)
                } label: {
                    if option.0 == current {
                        Label(option.1, systemImage: "checkmark")
                    } else {
                        Text(option.1)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.65)
            }
        }
        .menuStyle(.borderlessButton)
        .modifier(OFHiddenMenuIndicator())
        .ofPillChrome(selected: selected)
        .fixedSize()
    }
}

/// Menu à cases, pour les genres et les années.
struct OFMultiChoiceButton<ID: Hashable>: View {
    var title: String
    var options: [(ID, String)]
    var chosen: [ID]
    var emptyLabel: String
    var clearLabel: String
    var toggle: (ID) -> Void
    var clear: () -> Void
    var body: some View {
        Menu {
            if options.isEmpty {
                Text(emptyLabel)
            }
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    toggle(option.0)
                } label: {
                    if chosen.contains(option.0) {
                        Label(option.1, systemImage: "checkmark")
                    } else {
                        Text(option.1)
                    }
                }
            }
            if !chosen.isEmpty {
                Divider()
                Button(clearLabel, action: clear)
            }
        } label: {
            HStack(spacing: 8) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.65)
            }
        }
        .menuStyle(.borderlessButton)
        .modifier(OFHiddenMenuIndicator())
        .ofPillChrome(selected: !chosen.isEmpty, accent: !chosen.isEmpty)
        .fixedSize()
    }
}

private struct OFHiddenMenuIndicator: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.menuIndicator(.hidden)
        } else {
            content
        }
    }
}
