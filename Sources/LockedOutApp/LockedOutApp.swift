import SwiftUI
import LockedOutCore

@main
struct LockedOutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @AppStorage(AppPresence.menuBarKey) private var showInMenuBar = false

    init() {
        if CommandLine.arguments.contains("--unregister-services") {
            // Used by uninstall.sh: remove the daemon and login item registrations, then exit.
            // uninstall.sh stops the app with a signal, which skips the normal quit, so give
            // blocked apps their notifications back here too.
            NotificationSilencer.restoreAllBlocking()
            try? DaemonService.daemon.unregister()
            try? DaemonService.setLaunchAtLogin(false)
            exit(0)
        }
        if CommandLine.arguments.contains("--service-status") {
            // Used by dev-install.sh: print the daemon's registration status without changing it.
            print("status: \(DaemonService.status)")
            exit(0)
        }
        if CommandLine.arguments.contains("--register-services") {
            // Scripted setup: register the daemon and print its status, then exit.
            do { try DaemonService.register() } catch { print("register: \(error.localizedDescription)") }
            print("status: \(DaemonService.status)")
            exit(0)
        }
        #if DEBUG
        // Developer aid (debug builds only): run an AppleScript file as LockedOut, so it uses
        // LockedOut's Automation permission, and write the result to a file.
        //   open -n -g LockedOut.app --args --probe in.applescript out.txt
        if let i = CommandLine.arguments.firstIndex(of: "--probe"), CommandLine.arguments.count > i + 2 {
            let args = CommandLine.arguments
            let source = (try? String(contentsOfFile: args[i + 1], encoding: .utf8)) ?? ""
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let text = error.map { "ERROR \($0)" } ?? (result.map { "\($0)" } ?? "nil")
            try? text.write(toFile: args[i + 2], atomically: true, encoding: .utf8)
            exit(0)
        }
        #endif
        // LockedOut keeps enforcing blocks with no windows open; make sure macOS never quits
        // it to save memory.
        ProcessInfo.processInfo.disableAutomaticTermination("LockedOut enforces blocks")
        let model = AppModel()
        _model = State(initialValue: model)
        AppDelegate.model = model
        model.start()
        Updater.start()
    }

    var body: some Scene {
        // Menu-bar-only mode: don't pop the window open at every login.
        mainWindow.defaultLaunchBehavior(AppPresence.menuBarOnly ? .suppressed : .presented)

        MenuBarExtra(isInserted: $showInMenuBar) {
            MenuView()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("LockedOut Permissions", id: "permissions") {
            PermissionsView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window("Welcome to LockedOut", id: "onboarding") {
            OnboardingView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
    }

    private var mainWindow: some Scene {
        Window("LockedOut", id: "main") {
            MainWindow()
                .environment(model)
        }
        .defaultSize(width: 980, height: 720)
        // Min size is set on the window itself (see windowMinSize); letting SwiftUI derive it
        // from the content crashed the app in a layout loop.
        .windowResizability(.automatic)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenPageButton(title: "Settings…", page: .general)
                    .environment(model)
                    .keyboardShortcut(",", modifiers: .command)
            }
            // The standard About window, showing "Version 1.3" without the build number after it.
            CommandGroup(replacing: .appInfo) {
                Button("About LockedOut") {
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: Updater.currentVersion, .version: ""])
                    NSApp.activate()
                }
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton()
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(before: .windowList) {
                OpenPageButton(title: "LockedOut", page: .home)
                    .environment(model)
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
        }
    }
}

/// Opens the main window at a page (menu commands).
private struct OpenPageButton: View {
    let title: String
    let page: SettingsPage
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title) {
            model.mainPage = page
            openWindow(id: "main")
        }
    }
}

struct CheckForUpdatesButton: View {
    private let updater = Updater.shared

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// Whether LockedOut shows in the Dock, the menu bar, or both.
enum AppPresence {
    static let menuBarKey = "showInMenuBar"
    static let hideDockKey = "hideDockIcon"

    /// Only in the menu bar: allowed only while the menu bar icon is on, so LockedOut can
    /// always be found.
    static var menuBarOnly: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: menuBarKey) && d.bool(forKey: hideDockKey)
    }

    @MainActor static func apply() {
        let policy: NSApplication.ActivationPolicy = menuBarOnly ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var model: AppModel?

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppPresence.apply() }
    }

    /// Closing the window doesn't quit: LockedOut keeps blocking in the background.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Refuses ⌘Q, the Dock's Quit and scripted quits during a locked block, but never logging
    /// out, restarting or shutting down (those quit events say why).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let model = Self.model else { return .terminateNow }
            let event = NSAppleEventManager.shared().currentAppleEvent
            let systemQuit = event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
            if model.policy.isEnforced && !systemQuit {
                let alert = NSAlert()
                alert.messageText = "LockedOut Can’t Quit Right Now"
                alert.informativeText = "A lockdown is running\(model.policy.enforcedUntil.map { " until " + $0.formatted(date: .omitted, time: .shortened) } ?? ""). You can quit when it ends."
                alert.alertStyle = .informational
                NSApp.activate()
                alert.runModal()
                return .terminateCancel
            }
            Task {
                await model.flushSave()
                // Blocking stops when LockedOut quits, so give apps their notifications back.
                await model.restoreNotifications()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}

/// Opens onboarding on first launch, and the Permissions window when something isn't allowed.
/// Attached to both the main window and the menu bar icon, whichever exists.
private struct LaunchPrompts: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onChange(of: model.showOnboarding, initial: true) { _, show in
                if show {
                    NSApp.activate()
                    openWindow(id: "onboarding")
                }
            }
            .onChange(of: model.showPermissions, initial: true) { _, show in
                if show {
                    NSApp.activate()
                    openWindow(id: "permissions")
                }
            }
    }
}

extension View {
    func launchPrompts() -> some View { modifier(LaunchPrompts()) }
}

/// The menu bar icon (when it's turned on).
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.policy.isActive
        Image(systemName: active ? "lock.fill" : "lock.open")
            .accessibilityLabel(active ? "LockedOut, blocking" : "LockedOut")
            .launchPrompts()
    }
}
