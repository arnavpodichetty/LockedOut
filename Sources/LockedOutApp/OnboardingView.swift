import SwiftUI
import LockedOutCore

/// First-run setup: what LockedOut does, the background service, browsers, and a first blocklist.
struct OnboardingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = 0
    private let steps = 5

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: service
                    case 2: browsers
                    case 3: notifications
                    default: ready
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 48)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(step == 4 ? .center : .top, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .id(step)
            .transition(.opacity)
            .padding(.top, 36)

            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<steps, id: \.self) { i in
                        Circle().fill(i == step ? Color.primary : Color.secondary.opacity(0.35)).frame(width: 6, height: 6)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(step + 1) of \(steps)")
                Spacer()
                if step > 0 {
                    Button("Back") { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { step -= 1 } }
                }
                Button(step == steps - 1 ? "Done" : "Continue") {
                    if step == steps - 1 {
                        finish()
                    } else {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { step += 1 }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .padding(20)
        }
        .frame(width: 600, height: 500)
        .windowFixedSize()
    }

    private func finish() {
        model.completeOnboarding()
        dismissWindow(id: "onboarding")
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 84, height: 84)
                .accessibilityHidden(true)
            Text("Welcome to LockedOut").font(.largeTitle.weight(.bold))
            VStack(alignment: .leading, spacing: 18) {
                Feature(symbol: "app.badge.checkmark", tint: .red, title: "Block distracting apps",
                        text: "Messages, Discord, Slack and anything else close the moment they open.")
                Feature(symbol: "globe", tint: .blue, title: "Block websites, pages and keywords",
                        text: "Block whole sites in every browser, or just YouTube Shorts and Reels in Safari and Chromium browsers.")
                Feature(symbol: "lock.fill", tint: .indigo, title: "Lock in",
                        text: "Blocks of up to two weeks that you can lock so they can’t be stopped early.")
            }
            .frame(maxWidth: 420)
        }
    }

    private var service: some View {
        VStack(spacing: 18) {
            StepIcon(symbol: "gearshape.2.fill", tint: .gray)
            Text("Turn On the Background Service").font(.title.weight(.semibold))
            Text("A small background service blocks websites in every browser and keeps blocks running even if LockedOut is quit. macOS will ask you to allow it in Login Items.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
            switch model.daemonStatus {
            case .enabled, .installedByScript:
                Label(model.daemonRunning ? "The background service is on." : "Starting…",
                      systemImage: model.daemonRunning ? "checkmark.circle.fill" : "clock")
                    .foregroundStyle(model.daemonRunning ? .green : .secondary)
            case .requiresApproval:
                LoginItemsSteps()
                    .padding(14)
                    .frame(maxWidth: 380)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            default:
                Button("Turn On…") { model.enableDaemon() }.buttonStyle(.borderedProminent)
            }
        }
        .task {
            if model.daemonStatus == .notRegistered { model.enableDaemon() }
            while !Task.isCancelled {
                await model.refreshDaemon()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var browsers: some View {
        VStack(spacing: 18) {
            StepIcon(symbol: "safari.fill", tint: .blue)
            Text("Let LockedOut Check Your Browsers").font(.title.weight(.semibold))
            Text("To block specific pages and keywords, LockedOut looks at the address of the page you’re on. It never reads page contents or history, and nothing leaves your Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            BrowserSetupList(askOnAppear: true)
                .frame(maxWidth: 460)
        }
    }

    private var notifications: some View {
        VStack(spacing: 18) {
            StepIcon(symbol: "bell.slash.fill", tint: .red)
            Text("Hide Notifications From Blocked Apps").font(.title.weight(.semibold))
            Text("While an app is blocked, LockedOut turns off its notifications and the red badge on its icon, and turns them back on when the block ends. macOS keeps these settings in a protected place, so LockedOut needs Full Disk Access to change them.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            FullDiskAccessStatus()
                .frame(maxWidth: 420)
            Toggle("Hide notifications from blocked apps", isOn: Binding(
                get: { model.config.settings.hideBlockedNotifications },
                set: { on in model.updateSettings { $0.hideBlockedNotifications = on } }))
                .toggleStyle(.checkbox)
                .foregroundStyle(.secondary)
        }
    }

    private var ready: some View {
        VStack(spacing: 18) {
            StepIcon(symbol: "lock.fill", tint: .green)
            Text("You’re Ready").font(.title.weight(.semibold))
            Text("Pick a blocklist and a length on the Focus page, then click Block. Ready-made lists like Messaging, Social Media, Gaming and Everything are there to start with, and you can make your own under Blocklists.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
        }
    }
}

private struct Feature: View {
    let symbol: String, tint: Color, title: String, text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct StepIcon: View {
    let symbol: String, tint: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 34, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 72, height: 72)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Whether LockedOut has Full Disk Access, with a button to grant it. Rechecks every 2 seconds.
struct FullDiskAccessStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.notificationAccess == .ready {
                Label("Full Disk Access is on.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Open Full Disk Access…") { NotificationSilencer.openFullDiskAccessSettings() }
                    Text("Turn on LockedOut in the list. If it isn’t there, click +, then choose LockedOut in Applications. macOS may ask you to quit and reopen LockedOut.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                model.refreshNotificationAccess()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Installed browsers, with what LockedOut needs for each (Automation permission).
struct BrowserSetupList: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    var boxed = true
    /// Shows macOS's permission prompt right away for each open browser that hasn't been asked.
    var askOnAppear = false
    /// Shrinks to one line once every browser is ready (Settings), with a button to see them.
    var collapseWhenReady = false
    @State private var statuses: [String: BrowserAccess.Status] = [:]
    @State private var browsers = BrowserAccess.installed
    @State private var expanded = false

    private func status(_ b: BrowserInfo) -> BrowserAccess.Status {
        BrowserAccess.shown(statuses[b.bundleID] ?? .unknown, for: b.bundleID)
    }

    private var allReady: Bool { !browsers.isEmpty && browsers.allSatisfy { status($0) == .ready } }

    var body: some View {
        Group {
            if collapseWhenReady && allReady && !expanded {
                HStack(spacing: 10) {
                    Label("Page and keyword blocking is on in all your browsers", systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                    Spacer()
                    Button("Show Browsers") { withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { expanded = true } }
                        .controlSize(.small)
                }
            } else {
                list
            }
        }
        .task {
            if askOnAppear {
                for b in browsers where !Task.isCancelled {
                    var s = await BrowserAccess.status(b)
                    if s == .needsPermission { s = await BrowserAccess.requestPermission(b) }
                    BrowserAccess.remember(s, for: b.bundleID)
                    statuses[b.bundleID] = s
                }
            }
            while !Task.isCancelled {
                for b in browsers {
                    let s = await BrowserAccess.status(b)
                    BrowserAccess.remember(s, for: b.bundleID)
                    statuses[b.bundleID] = s
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(browsers, id: \.bundleID) { b in
                HStack(spacing: 10) {
                    AppIconView(bundleID: b.bundleID)
                    Text(b.name)
                    Spacer()
                    statusView(b)
                }
                .padding(.vertical, boxed ? 7 : 3)
                .padding(.horizontal, boxed ? 12 : 0)
                if b.bundleID != browsers.last?.bundleID { Divider().padding(.leading, boxed ? 44 : 32) }
            }
            if browsers.isEmpty {
                Text("No supported browsers found.").foregroundStyle(.secondary).padding()
            }
        }
        .background(boxed ? AnyShapeStyle(.quaternary.opacity(0.4)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func statusView(_ b: BrowserInfo) -> some View {
        switch status(b) {
        case .ready:
            Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
        case .denied:
            Button("Open Settings…") { BrowserAccess.openAutomationSettings() }.controlSize(.small)
        case .needsPermission:
            Button("Allow…") {
                Task {
                    let s = await BrowserAccess.requestPermission(b)
                    BrowserAccess.remember(s, for: b.bundleID)
                    statuses[b.bundleID] = s
                }
            }
            .controlSize(.small)
        case .notRunning:
            Text("Asks when you open it").font(.callout).foregroundStyle(.secondary)
        case .unknown:
            ProgressView().controlSize(.small)
        }
    }
}
