import SwiftUI
import LockedOutCore

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = DaemonService.launchAtLogin
    @State private var showUninstall = false
    @State private var showPassword = false
    @State private var removePassword = false
    @AppStorage(AppPresence.menuBarKey) private var showInMenuBar = false
    @AppStorage(AppPresence.hideDockKey) private var hideDockIcon = false
    @AppStorage(HomePage.listCountKey) private var homeListCount = HomePage.listCountRange.upperBound

    private var settings: Binding<AppSettings> {
        Binding(get: { model.config.settings }, set: { new in model.updateSettings { $0 = new } })
    }

    var body: some View {
        GlassForm {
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
                Toggle("Open LockedOut at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { try DaemonService.setLaunchAtLogin(on) } catch {
                            model.lastError = error.localizedDescription
                            launchAtLogin = DaemonService.launchAtLogin
                        }
                    }
            }

            GlassSection("Dock and Menu Bar") {
                Toggle(isOn: $showInMenuBar) {
                    Text("Show in the menu bar")
                    Text("Start and check blocks from the menu bar without opening the window.")
                }
                Toggle(isOn: $hideDockIcon) {
                    Text("Hide from the Dock")
                    Text("LockedOut stays in the menu bar only.")
                }
                .disabled(!showInMenuBar)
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

            GlassSection("Home") {
                Stepper(value: $homeListCount, in: HomePage.listCountRange) {
                    Text("Blocklists to show: \(homeListCount)")
                    Text("The rest are under More when you start a block.")
                }
            }

            GlassSection("Blocking") {
                Toggle("Show an alert when something is blocked", isOn: settings.showHUD)
                Toggle(isOn: settings.hideBlockedNotifications) {
                    Text("Hide notifications from blocked apps")
                    Text("Turns off notifications and red badges for blocked apps, and turns them back on when the block ends.")
                }
                if model.notificationsNeedAccess {
                    LabeledContent {
                        Button("Allow…") { NotificationSilencer.openFullDiskAccessSettings() }
                    } label: {
                        Text("Full Disk Access")
                        Text("Needed to hide notifications. Turn on LockedOut in Privacy & Security › Full Disk Access.")
                    }
                }
            }

            BrowserExtensionSection()

            UpdatesSection()

            GlassSection("Privacy") {
                Toggle(isOn: settings.trackUsage) {
                    Text("Keep usage statistics")
                    Text("Which apps and websites you use, stored only on this Mac.")
                }
            }

            GlassSection {
                LabeledContent("End Block Password") {
                    HStack {
                        Button(model.hasPassword ? "Change…" : "Set Password…") { showPassword = true }
                        if model.hasPassword {
                            Button("Remove…") { removePassword = true }
                        }
                    }
                }
            } header: {
                Text("Password")
            } footer: {
                Text("Asks for a password before a block can be ended or restarted early. Choose one you won’t remember on impulse, or have someone else set it.")
            }

            GlassSection("Uninstall") {
                LabeledContent {
                    Button("Uninstall…", role: .destructive) { showUninstall = true }
                        .disabled(model.uninstallBlockedReason != nil)
                } label: {
                    Text("Uninstall LockedOut")
                    if let reason = model.uninstallBlockedReason {
                        Text(reason)
                    } else {
                        Text("Removes LockedOut and everything it changed on this Mac.")
                    }
                }
            }
        }
        .task { await model.refreshDaemon() }
        .sheet(isPresented: $showUninstall) { UninstallSheet() }
        .sheet(isPresented: $showPassword) { PasswordSheet() }
        .passwordPrompt("Enter Current Password", confirm: "Remove Password", isPresented: $removePassword) {
            model.setPassword(nil)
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
                    Text("An update is ready and installs when the locked block ends.")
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
        VStack(alignment: .leading, spacing: 14) {
            Text(model.hasPassword ? "Change Password" : "Set a Password").font(.headline)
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
        .padding(20)
        .frame(width: 380)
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
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("LockedOut will:")
                Label("End all blocks", systemImage: "lock.open")
                Label("Remove its entries from /etc/hosts", systemImage: "network")
                Label("Remove its background service and login item", systemImage: "gearshape.2")
                Label("Move LockedOut to the Trash", systemImage: "trash")
            }
            .labelStyle(.titleAndIcon)
            Toggle("Also delete my blocklists and usage history", isOn: $deleteData)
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
        .padding(20)
        .frame(width: 420)
    }
}
