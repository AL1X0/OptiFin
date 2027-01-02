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

    @ViewBuilder
    func ofGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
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
