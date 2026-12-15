import SwiftUI

/// Liquid Glass on macOS 26 and later, with the closest material look on older versions.
extension View {
    /// A floating glass panel, like a widget or a Control Center module.
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = 22, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .background(tint.map { AnyShapeStyle($0.opacity(0.12)) } ?? AnyShapeStyle(.clear), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    /// Glass buttons: prominent for the main action, regular for everything else.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Groups glass shapes so neighbors blend into each other, as macOS does for toolbar items.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// Shared button shape and spacing for modal forms, with native default and cancel actions.
    func dialogLayout(width: CGFloat = 400) -> some View {
        padding(22)
            .frame(width: width)
            .buttonBorderShape(.capsule)
    }
}
