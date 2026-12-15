import SwiftUI
import LockedOutCore

/// The main window's pages, picked from the tab bar in the title bar.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case home, blocklists, statistics, general
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Focus"
        case .general: "Settings"
        case .blocklists: "Blocklists"
        case .statistics: "Statistics"
        }
    }

    var symbol: String {
        switch self {
        case .home: "lock"
        case .general: "gearshape"
        case .blocklists: "nosign"
        case .statistics: "chart.bar"
        }
    }
}

/// The main window: Focus (start and watch blocks) and the settings pages, switched with a
/// tab bar centered in the title bar, so every page gets the full width.
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Our own title bar look, the same on every page: the bar shows the window's background,
        // a full-width line under it, and pages clipped below it so nothing scrolls behind the tabs.
        // (The system's shading depends on which part of the page scrolls, which looked patchy.)
        VStack(spacing: 0) {
            Divider()
            // Isolate each page’s ideal size from the window’s resize limits.
            GeometryReader { bounds in
                detail(width: bounds.size.width)
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .navigationTitle(page == .home ? "LockedOut" : page.title)
        .toolbar(removing: .title)
        .modifier(PlainTitleBar())
        .toolbar {
            ToolbarItem(placement: .principal) {
                PageTabs(selection: Binding(get: { page }, set: { model.mainPage = $0 }))
            }
        }
        .background(TitleBarSeparator())
        .launchPrompts()
    }

    private var page: SettingsPage { model.mainPage ?? .home }

    @ViewBuilder private func detail(width: CGFloat) -> some View {
        switch page {
        case .home: HomePage()
        case .general: GeneralSettingsView()
        case .blocklists: BlocklistsPage(width: width)
        case .statistics: StatisticsPage()
        }
    }
}

/// Icon-and-title tabs with a sliding highlight. On macOS 26 the toolbar puts them in a glass
/// capsule; older versions get a material one.
struct PageTabs: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: SettingsPage
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SettingsPage.allCases) { p in
                let selected = p == selection
                Button {
                    selection = p
                } label: {
                    Label(p.title, systemImage: p.symbol)
                        .labelStyle(.titleAndIcon)   // toolbars show icons only by default
                        .lineLimit(1)
                        .fixedSize()                 // never truncate a title
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .matchedGeometryEffect(id: p, in: highlight)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(p.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            Capsule()
                .fill(Color.accentColor.gradient)
                .matchedGeometryEffect(id: selection, in: highlight, isSource: false)
                .allowsHitTesting(false)
        }
        .padding(3)
        .modifier(TabBarBackground())
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
    }
}

// The main window draws its own full-width separator on every tab.
private struct TitleBarSeparator: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarSeparatorStyle = .none
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

private struct PlainTitleBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .scrollEdgeEffectHidden(true, for: .top)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }
}

private struct TabBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
        } else {
            content.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
        }
    }
}

/// Asks for the LockedOut password, then runs `action` if it's right.
struct PasswordPrompt: ViewModifier {
    @Environment(AppModel.self) private var model
    let title: String
    let confirm: String
    @Binding var isPresented: Bool
    let action: () -> Void
    @State private var password = ""

    func body(content: Content) -> some View {
        content.alert(title, isPresented: $isPresented) {
            SecureField("Password", text: $password)
            Button("Cancel", role: .cancel) { password = "" }
            Button(confirm) {
                if model.checkPassword(password) {
                    action()
                } else {
                    model.blocker.hud.show(symbol: "xmark.circle.fill", message: "That password isn’t right", duration: 2)
                }
                password = ""
            }
        }
    }
}

extension View {
    func passwordPrompt(_ title: String, confirm: String, isPresented: Binding<Bool>, action: @escaping () -> Void) -> some View {
        modifier(PasswordPrompt(title: title, confirm: confirm, isPresented: isPresented, action: action))
    }
}

/// A yellow banner shown at the top of a blocklist's editor while a running block uses it.
struct LockedBanner: View {
    let until: Date
    var body: some View {
        Label {
            Text("A block using this list is running until \(until.formatted(date: .abbreviated, time: .shortened)). You can change it after the block ends.")
        } icon: {
            Image(systemName: "lock.fill")
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// "+ −" buttons under a sidebar-style list, like System Settings and Finder.
struct AddRemoveBar: View {
    var add: () -> Void
    var remove: () -> Void
    var canRemove: Bool
    var extra: AnyView? = nil

    var body: some View {
        HStack(spacing: 0) {
            Button(action: add) { Image(systemName: "plus").frame(width: 24, height: 22) }
                .help("Add")
                .accessibilityLabel("Add")
            Divider().frame(height: 16)
            Button(action: remove) { Image(systemName: "minus").frame(width: 24, height: 22) }
                .disabled(!canRemove)
                .help("Remove")
                .accessibilityLabel("Remove")
            if let extra {
                Divider().frame(height: 16)
                extra
            }
            Spacer()
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }
}

/// A short duration like "1 hr 20 min".
func formatDuration(_ seconds: TimeInterval) -> String {
    let f = DateComponentsFormatter()
    f.allowedUnits = seconds >= 86400 ? [.day, .hour] : seconds >= 3600 ? [.hour, .minute] : [.minute]
    f.unitsStyle = .abbreviated
    f.zeroFormattingBehavior = .dropAll
    return seconds < 60 ? "0m" : (f.string(from: seconds) ?? "")
}
