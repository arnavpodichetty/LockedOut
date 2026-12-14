import AppKit
import SwiftUI
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "browser")

/// What each installed browser needs before LockedOut can check its pages.
enum BrowserAccess {
    enum Status: Equatable { case unknown, ready, needsPermission, denied, notRunning }

    static var installed: [BrowserInfo] {
        var seen = Set<String>()
        return BrowserCatalog.all.filter { b in
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: b.bundleID) != nil else { return false }
            // One row per app even if several bundle IDs resolve to the same install.
            return seen.insert(b.name).inserted
        }
    }

    static func status(_ b: BrowserInfo) async -> Status {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).isEmpty else { return .notRunning }
        let code = await Task.detached { permission(b.bundleID, ask: false) }.value
        switch Int(code) {
        case Int(noErr): return .ready
        case -1744: return .needsPermission
        case -1743: return .denied
        default: return .notRunning
        }
    }

    /// Shows macOS's "LockedOut wants to control …" prompt and waits for the answer.
    static func requestPermission(_ b: BrowserInfo) async -> Status {
        let code = await Task.detached { permission(b.bundleID, ask: true) }.value
        return code == noErr ? .ready : .denied
    }

    nonisolated static func permission(_ bundleID: String, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }

    // MARK: Remembered approvals
    // macOS can only be asked about a browser while it's running, so approvals are remembered
    // to show a closed browser as ready instead of "not set up".

    private static let approvedKey = "approvedBrowsers"

    static func wasApproved(_ bundleID: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: approvedKey) ?? []).contains(bundleID)
    }

    /// Records what macOS just said about a browser. Only definite answers change anything.
    static func remember(_ status: Status, for bundleID: String) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: approvedKey) ?? [])
        switch status {
        case .ready: guard ids.insert(bundleID).inserted else { return }
        case .denied, .needsPermission: guard ids.remove(bundleID) != nil else { return }
        case .notRunning, .unknown: return
        }
        UserDefaults.standard.set(ids.sorted(), forKey: approvedKey)
    }

    /// The status to show: a closed browser that was approved before counts as ready.
    static func shown(_ status: Status, for bundleID: String) -> Status {
        switch status {
        case .notRunning, .unknown: wasApproved(bundleID) ? .ready : status
        default: status
        }
    }

    static func openAutomationSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
    }
}

/// The Settings tab: which browsers LockedOut can check.
struct BrowserExtensionSection: View {
    var body: some View {
        GlassSection {
            BrowserSetupList(boxed: false, collapseWhenReady: true)
        } header: {
            Text("Browsers")
        } footer: {
            Text("Whole websites need no setup. For pages and keywords, macOS asks once per browser.")
        }
    }
}
