import SwiftUI
import LockedOutCore

/// The settings window: a System Settings–style sidebar with one page per area.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case home, blocklists, statistics, general
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Focus"
        case .general: "General"
        case .blocklists: "Blocklists"
        case .statistics: "Statistics"
        }
    }

    var symbol: String {
        switch self {
        case .home: "lock.fill"
        case .general: "gearshape"
        case .blocklists: "nosign"
        case .statistics: "chart.bar"
        }
    }

    var tint: Color {
        switch self {
        case .home: .black   // matches the app icon
        case .general: .gray
        case .blocklists: .red
        case .statistics: .green
        }
    }
}

/// The main window: Focus (start and watch blocks) and the settings pages, in a sidebar.
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(SettingsPage.allCases, selection: $model.mainPage) { p in
                Label { Text(p.title) } icon: { SidebarIcon(symbol: p.symbol, tint: p.tint) }
                    .tag(p)
            }
            .navigationSplitViewColumnWidth(210)
        } detail: {
            detail
                .navigationTitle(page == .home ? "LockedOut" : page.title)
        }
        .windowMinSize(width: 820, height: 600)
        .launchPrompts()
    }

    private var page: SettingsPage { model.mainPage ?? .home }

    @ViewBuilder private var detail: some View {
        switch page {
        case .home: HomePage()
        case .general: GeneralSettingsView()
        case .blocklists: BlocklistsPage()
        case .statistics: StatisticsPage()
        }
    }
}

/// White symbol on a colored rounded square, like System Settings.
struct SidebarIcon: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            // A faint edge keeps the black tile visible on a dark sidebar.
            .overlay {
                if tint == .black {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                }
            }
            .accessibilityHidden(true)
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
