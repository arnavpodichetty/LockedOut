import SwiftUI
import LockedOutCore

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = DaemonService.launchAtLogin
    @State private var showUninstall = false
    @State private var showPassword = false
    @State private var showReasons = false
    @State private var removePassword = false
    @AppStorage(AppPresence.menuBarKey) private var showInMenuBar = false
    @AppStorage(AppPresence.hideDockKey) private var hideDockIcon = false

    private var settings: Binding<AppSettings> {
        Binding(get: { model.config.settings }, set: { new in model.updateSettings { $0 = new } })
    }

    /// The Settings tab is split into a few short pages instead of one long one.
    enum Category: String, CaseIterable, Identifiable {
        case general, blocking, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: "General"
            case .blocking: "Blocking"
            case .about: "About"
            }
        }
    }

    @AppStorage("settingsCategory") private var category: Category = .general

    var body: some View {
        GlassForm {
            CategorySwitcher(selection: $category)
                .frame(maxWidth: .infinity)

            switch category {
            case .general: generalPage
            case .blocking: blockingPage
            case .about: aboutPage
            }
        }
        .task { await model.refreshDaemon() }
        .sheet(isPresented: $showUninstall) { UninstallSheet() }
        .sheet(isPresented: $showReasons) { SavedReasonsSheet() }
        .sheet(isPresented: $showPassword) { PasswordSheet() }
        .passwordPrompt("Enter Current Password", confirm: "Remove Password", isPresented: $removePassword) {
            model.setPassword(nil)
        }
        .onChange(of: showInMenuBar) { _, on in
            if !on { hideDockIcon = false }
            AppPresence.apply()
        }
        .onChange(of: hideDockIcon) {
            AppPresence.apply()
            // Leaving the Dock deactivates the app; keep this window in front.
            DispatchQueue.main.async { NSApp.activate() }
        }
        .onChange(of: launchAtLogin) { _, on in
            do { try DaemonService.setLaunchAtLogin(on) } catch {
                model.lastError = error.localizedDescription
                launchAtLogin = DaemonService.launchAtLogin
            }
        }
    }

    // MARK: General

    @ViewBuilder private var generalPage: some View {
        GlassSection("Background Service") {
            LabeledContent {
                HStack(spacing: 10) {
                    serviceStatus
                    if !model.daemonStatus.isOn && model.daemonStatus != .requiresApproval {
                        Button("Turn On…") { model.enableDaemon() }
                    }
                }
            } label: {
                Text("Status")
                Text("Blocks websites in every browser and keeps blocks running if LockedOut is quit.")
            }
            if model.daemonStatus == .requiresApproval {
                LoginItemsSteps()
            }
        }

        GlassSection("App") {
            Toggle("Open LockedOut at login", isOn: $launchAtLogin)
            Toggle("Show in the menu bar", isOn: $showInMenuBar)
            Toggle(isOn: $hideDockIcon) {
                Text("Hide from the Dock")
                if !showInMenuBar { Text("Needs the menu bar icon.") }
            }
            .disabled(!showInMenuBar)
        }
    }

    // MARK: Blocking

    @ViewBuilder private var blockingPage: some View {
        GlassSection("While Blocking") {
            Toggle("Show an alert when something is blocked", isOn: settings.showHUD)
            Toggle(isOn: settings.hideBlockedNotifications) {
                Text("Hide notifications from blocked apps")
                Text("Turned back on when the block ends.")
            }
            if model.notificationsNeedAccess {
                LabeledContent {
                    Button("Allow…") { NotificationSilencer.openFullDiskAccessSettings() }
                } label: {
                    Text("Full Disk Access")
                    Text("Needed to hide notifications.")
                }
            }
            Toggle(isOn: settings.hideBlockedDockApps) {
                Text("Hide blocked apps from the Dock")
                Text("Restore pins during breaks and when blocking ends. The Dock may briefly restart.")
            }
            if let problem = model.dockProblem {
                Text(problem).font(.callout).foregroundStyle(.orange)
            }
        }

        GlassSection("Breaks and Ending") {
            LabeledContent {
                Picker("Time between breaks", selection: settings.breakIntervalMinutes) {
                    ForEach(AppSettings.breakIntervalChoices, id: \.self) { m in
                        Text(m == 60 ? "1 hour" : "\(m) minutes").tag(m)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Time between breaks")
                Text("Breaks last 1, 5 or 10 minutes. Not during a lockdown.")
            }
            Toggle(isOn: settings.intentionalAccess) {
                Text("Intentional Access")
                Text("Ask for a short reason before taking a break or ending a block early.")
            }
            Toggle(isOn: settings.saveReasons) {
                Text("Save Reasons")
                Text("Keep a history of your Intentional Access reasons on this Mac.")
            }
            .disabled(!model.config.settings.intentionalAccess)
            LabeledContent("Saved Reasons") {
                Button("View History…") { showReasons = true }
            }
            LabeledContent {
                HStack {
                    Button(model.hasPassword ? "Change…" : "Set…") { showPassword = true }
                    if model.hasPassword {
                        Button("Remove…") { removePassword = true }
                    }
                }
            } label: {
                Text("End Block Password")
                Text("Asked for before a block is ended or restarted early.")
            }
        }

        BrowserExtensionSection()
    }

    // MARK: About

    @ViewBuilder private var aboutPage: some View {
        UpdatesSection()

        GlassSection("Data") {
            Toggle(isOn: settings.trackUsage) {
                Text("Keep usage statistics")
                Text("Stored only on this Mac.")
            }
            LabeledContent {
                Button("Uninstall…", role: .destructive) { showUninstall = true }
                    .disabled(model.uninstallBlockedReason != nil)
            } label: {
                Text("Uninstall LockedOut")
                Text(model.uninstallBlockedReason ?? "Removes LockedOut and everything it changed on this Mac.")
            }
        }
    }

    @ViewBuilder private var serviceStatus: some View {
        switch model.daemonStatus {
        case .enabled, .installedByScript:
            if model.daemonRunning {
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("Starting…", systemImage: "clock").foregroundStyle(.secondary)
            }
        case .requiresApproval:
            Label("Needs Approval", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .notRegistered:
            Label("Off", systemImage: "circle").foregroundStyle(.secondary)
        case .unavailable(let why):
            Label("Unavailable", systemImage: "xmark.circle.fill").foregroundStyle(.red).help(why)
        }
    }
}

/// Settings' page switcher: quieter than the tab bar above it. A faint track, equal-width
/// options, and a soft pill that slides to the chosen one.
private struct CategorySwitcher: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: GeneralSettingsView.Category
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(GeneralSettingsView.Category.allCases) { c in
                let selected = c == selection
                Button {
                    selection = c
                } label: {
                    Text(c.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: 92)
                        .padding(.vertical, 6)
                        .matchedGeometryEffect(id: c, in: pill)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            Capsule()
                .fill(Color.primary.opacity(0.12))
                .matchedGeometryEffect(id: selection, in: pill, isSource: false)
                .allowsHitTesting(false)
        }
        .padding(3)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings category")
    }
}

private struct UpdatesSection: View {
    @Bindable private var updater = Updater.shared

    var body: some View {
        GlassSection("Updates") {
            LabeledContent {
                Button("Check Now") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            } label: {
                Text("Version \(Updater.currentVersion)")
                if updater.waitingForBlockToEnd {
                    Text("An update is ready and installs when the lockdown ends.")
                }
            }
            Toggle(isOn: $updater.automaticallyChecks) {
                Text("Check for updates automatically")
                Text("Checks once a day and asks before installing.")
            }
        }
    }
}

struct PasswordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var first = ""
    @State private var second = ""
    @State private var wrongCurrent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.hasPassword ? "Change Password" : "Set a Password").font(.title3.bold())
            Form {
                if model.hasPassword {
                    SecureField("Current password", text: $current)
                }
                SecureField("New password", text: $first)
                SecureField("Verify", text: $second)
            }
            .formStyle(.columns)
            if wrongCurrent {
                Text("The current password isn’t right.").font(.callout).foregroundStyle(.red)
            } else if !second.isEmpty && first != second {
                Text("The passwords don’t match.").font(.callout).foregroundStyle(.red)
            }
            Text("There’s no way to recover a forgotten password other than deleting LockedOut’s settings.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.hasPassword ? "Change Password" : "Set Password") {
                    // Changing the password needs the old one, or anyone could swap it out.
                    guard model.checkPassword(current) else { wrongCurrent = true; current = ""; return }
                    model.setPassword(first)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(first.count < 4 || first != second)
            }
        }
        .dialogLayout()
    }
}

struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var deleteData = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Uninstall LockedOut?")
                .font(.title3.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("LockedOut will:")
                Label("End all blocks", systemImage: "lock.open")
                Label("Remove its entries from /etc/hosts", systemImage: "network")
                Label("Remove its background service and login item", systemImage: "gearshape.2")
                Label("Move LockedOut to the Trash", systemImage: "trash")
            }
            .labelStyle(.titleAndIcon)
            Toggle("Also delete my blocklists, usage history and saved reasons", isOn: $deleteData)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Uninstall", role: .destructive) {
                    working = true
                    Task {
                        error = await model.uninstall(deleteData: deleteData)
                        working = false
                    }
                }
                .disabled(working)
            }
        }
        .dialogLayout(width: 440)
    }
}
