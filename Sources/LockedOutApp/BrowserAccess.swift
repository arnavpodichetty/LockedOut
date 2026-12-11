import AppKit
import SwiftUI
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "browser")

/// What each installed browser needs before LockedOut can check its pages.
enum BrowserAccess {
    enum Status: Equatable { case unknown, ready, needsPermission, denied, notRunning, unsupported }

    static var installed: [BrowserInfo] {
        var seen = Set<String>()
        return BrowserCatalog.all.filter { b in
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: b.bundleID) != nil else { return false }
            // One row per app even if several bundle IDs resolve to the same install.
            return seen.insert(b.name).inserted
        }
    }

    static func status(_ b: BrowserInfo) async -> Status {
        if b.family == .unreadable {
            return .unsupported
        }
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

    static func openAutomationSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
    }
}

/// Settings › General: which browsers LockedOut can check.
struct BrowserExtensionSection: View {
    var body: some View {
        GlassSection {
            BrowserSetupList(boxed: false)
        } header: {
            Text("Browsers")
        } footer: {
            Text("Pages and keywords are blocked in Safari, Chrome, Arc, Brave, Edge and other Chromium browsers. Firefox-based browsers like Zen still get whole-site blocking.")
        }
    }
}
