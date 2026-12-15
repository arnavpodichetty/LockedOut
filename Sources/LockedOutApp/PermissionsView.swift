import SwiftUI
import LockedOutCore

/// Opens on launch when something LockedOut needs isn't allowed yet: the background service
/// (Login Items), Automation access to open browsers, and Full Disk Access for hiding
/// notifications. Asks for each right away, and closes itself once everything is allowed.
struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var browsersPending = true

    private var serviceReady: Bool { model.daemonStatus.isOn }
    private var notificationsReady: Bool { !model.notificationsNeedAccess }
    private var allSet: Bool { serviceReady && !browsersPending && notificationsReady }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                Text(allSet ? "You’re All Set" : "LockedOut Needs Your Permission")
                    .font(.title2.weight(.semibold))
                Text(allSet
                     ? "Everything LockedOut needs is allowed."
                     : "Allow these so LockedOut can block apps and websites. macOS will ask you to confirm each one.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }
            .padding(.top, 24)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    PermissionSection(symbol: "gearshape.2.fill", tint: .gray, title: "Background Service",
                                      done: serviceReady) {
                        switch model.daemonStatus {
                        case .enabled, .installedByScript:
                            Text("On. Blocks keep running even when LockedOut is closed.")
                                .foregroundStyle(.secondary)
                        case .requiresApproval:
                            LoginItemsSteps(compact: true)
                        case .notRegistered:
                            Button("Turn On…") { model.enableDaemon() }
                        case .unavailable(let why):
                            Text(why).foregroundStyle(.secondary)
                        }
                    }

                    PermissionSection(symbol: "safari.fill", tint: .blue, title: "Browsers",
                                      done: !browsersPending) {
                        Text("Lets LockedOut see the address of the page you’re on to block pages and keywords. Browsers that are closed are asked the next time they’re open.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        BrowserSetupList(askOnAppear: true)
                    }

                    if model.config.settings.hideBlockedNotifications {
                        PermissionSection(symbol: "bell.slash.fill", tint: .red, title: "Full Disk Access",
                                          done: notificationsReady) {
                            Text("Lets LockedOut turn off notifications and red badges from blocked apps while they’re blocked.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !notificationsReady { FullDiskAccessStatus() }
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)

            HStack {
                Spacer()
                if !allSet {
                    Button("Later") { close() }
                }
                Button("Done") { close() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!allSet)
            }
            .controlSize(.large)
            .padding(20)
        }
        .frame(width: 560, height: min(780, (NSScreen.main?.visibleFrame.height ?? 800) - 40))
        .windowFixedSize()
        .task {
            // Turning the service on registers it, which makes macOS show its own
            // "Background Items Added" notice and opens Login Items to approve it.
            if model.daemonStatus == .notRegistered { model.enableDaemon() }
            while !Task.isCancelled {
                await model.refreshDaemon()
                browsersPending = await !model.browsersNeedingPermission().isEmpty
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { model.showPermissions = false }
    }

    private func close() {
        model.showPermissions = false
        dismissWindow(id: "permissions")
    }
}

private struct PermissionSection<Content: View>: View {
    let symbol: String, tint: Color, title: String, done: Bool
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if done {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout)
                    }
                }
                content
            }
        }
    }
}
