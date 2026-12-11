import Foundation
import ServiceManagement
import LockedOutCore

/// Registers the root daemon and the login item with SMAppService, so both appear in
/// System Settings › General › Login Items & Extensions.
enum DaemonService {
    enum Status: Equatable {
        case enabled
        case requiresApproval
        case notRegistered
        /// Installed with the install.sh fallback (a plist in /Library/LaunchDaemons).
        case installedByScript
        case unavailable(String)

        var isOn: Bool { self == .enabled || self == .installedByScript }
    }

    static let legacyPlist = "/Library/LaunchDaemons/\(LockedOutIdentifiers.daemonPlistName)"

    static var daemon: SMAppService { SMAppService.daemon(plistName: LockedOutIdentifiers.daemonPlistName) }

    static var status: Status {
        if FileManager.default.fileExists(atPath: legacyPlist) { return .installedByScript }
        switch daemon.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .unavailable("LockedOut’s background service is missing from the app bundle.")
        @unknown default: return .notRegistered
        }
    }

    /// Registers the daemon. macOS then asks the user to allow it in Login Items.
    static func register() throws {
        try daemon.register()
    }

    static func unregister() async throws {
        if daemon.status != .notRegistered { try await daemon.unregister() }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // Login item (the app itself at login).
    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func setLaunchAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
