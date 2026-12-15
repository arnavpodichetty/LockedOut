import SwiftUI

/// Shared insets keep the panel edges aligned as the user changes tabs.
enum PageLayout {
    static let inset: CGFloat = 28
    static let column: CGFloat = 680
    static let spacing: CGFloat = 22
}

struct PageColumn<Content: View>: View {
    var maxWidth: CGFloat = PageLayout.column
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PageLayout.spacing) { content }
                .frame(maxWidth: maxWidth)
                .padding(PageLayout.inset)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A centered column of glass panels.
/// Use like `Form`: `GlassForm { GlassSection("Title") { rows } }`.
struct GlassForm<Content: View>: View {
    var maxWidth: CGFloat = PageLayout.column
    @ViewBuilder var content: Content

    var body: some View {
        PageColumn(maxWidth: maxWidth) { content }
        .toggleStyle(RowToggleStyle())
        .labeledContentStyle(RowLabeledContentStyle())
        .glassButtonStyle()
        .buttonBorderShape(.capsule)
    }
}

/// A glass panel with a title, its rows separated by thin lines, and an optional footer.
struct GlassSection<Content: View, Header: View, Footer: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var header: Header
    @ViewBuilder var footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    private var hasHeader: Bool { Header.self != EmptyView.self }
    private var hasFooter: Bool { Footer.self != EmptyView.self }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasHeader {
                header
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Group(subviews: content) { rows in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Divider()
                        }
                        row
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 9)
                    }
                }
            }
            footer
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        // Without a header the first row's own top padding would add to the panel's.
        .padding(.top, hasHeader ? 0 : -9)
        .padding(.bottom, hasFooter ? 0 : -9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
    }
}

extension GlassSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension GlassSection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

extension GlassSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension GlassSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

/// Title and optional description on the left, switch on the right (like System Settings).
struct RowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            HStack(spacing: 12) {
                RowLabel { configuration.label }
                Spacer(minLength: 12)
                Toggle(isOn: configuration.$isOn) { EmptyView() }
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .contentShape(Rectangle())
            .onTapGesture { if isEnabled { configuration.isOn.toggle() } }
        }
    }
}

/// Title and optional description on the left, the control on the right.
struct RowLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            RowLabel { configuration.label }
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

/// The first text is the title; any after it are smaller, secondary descriptions.
struct RowLabel<Label: View>: View {
    @ViewBuilder var label: Label
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group(subviews: label) { parts in
            VStack(alignment: .leading, spacing: 2) {
                if let title = parts.first { title }
                ForEach(parts.dropFirst()) { detail in
                    detail
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .opacity(isEnabled ? 1 : 0.5)
    }
}
