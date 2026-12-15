import AppKit
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "notifications")

/// Hides notifications and Dock badges from blocked apps while a block is on, and puts them back
/// when it ends. Needs Full Disk Access: macOS keeps these settings in a protected container.
actor NotificationSilencer {
    enum Status: Equatable, Sendable { case unknown, ready, needsAccess }

    private let domain = NSHomeDirectory()
        + "/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted" as CFString
    private let ledgerPath = LockedOutPaths.userDirectory(home: NSHomeDirectory()) + "/muted-notifications.json"
    private lazy var ledger: NotificationMute.Ledger =
        (try? JSONStore.load(NotificationMute.Ledger.self, from: ledgerPath)) ?? .init()
    private(set) var status: Status = .unknown

    /// Mutes the apps `policy` blocks (if `enabled`) and restores every other app LockedOut muted.
    @discardableResult
    func update(policy: ActivePolicy, enabled: Bool) -> Status {
        // Same check the setup screens use, so the status shown never disagrees with what happens here.
        guard Self.hasAccess, let raw = CFPreferencesCopyValue("apps" as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                as? [[String: Any]] else {
            status = .needsAccess
            return status
        }
        status = .ready
        var apps = raw
        var entries: [NotificationMute.Entry] = []
        var rows: [Int] = []
        for (i, app) in apps.enumerated() {
            guard let id = app["bundle-id"] as? String, let flags = (app["flags"] as? NSNumber)?.intValue else { continue }
            entries.append(.init(bundleID: id, path: app["path"] as? String, flags: flags))
            rows.append(i)
        }
        let before = ledger
        let changed = NotificationMute.reconcile(&entries, ledger: &ledger) { e in
            enabled && policy.appBlock(for: e.identity) != nil
        }
        // Keep restore values on disk until the corresponding settings change succeeds.
        let after = ledger
        ledger.saved.merge(before.saved) { _, original in original }
        if ledger != before, !saveLedger() {
            ledger = before
            return status
        }
        guard !changed.isEmpty else {
            if ledger != after { ledger = after; saveLedger() }
            return status
        }

        for i in changed { apps[rows[i]]["flags"] = entries[i].flags }
        CFPreferencesSetValue("apps" as CFString, apps as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            log.error("Couldn't save notification settings")
            return status
        }
        if ledger != after { ledger = after; saveLedger() }
        // usernoted only reads its settings at launch; launchd restarts it right away.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["usernoted"]
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            log.error("Couldn’t restart usernoted: \(error.localizedDescription)")
        }
        let names = changed.map { entries[$0].identity.name }.joined(separator: ", ")
        log.notice("Updated notifications for \(names, privacy: .public)")
        return status
    }

    @discardableResult
    private func saveLedger() -> Bool {
        do {
            if ledger.saved.isEmpty {
                try FileManager.default.removeItem(atPath: ledgerPath)
            } else {
                try JSONStore.save(ledger, to: ledgerPath, mode: 0o600)
            }
            return true
        } catch {
            log.error("Couldn’t save notification restore values: \(error.localizedDescription)")
            return false
        }
    }

    /// True if LockedOut has Full Disk Access (macOS refuses to list the folder without it).
    nonisolated static var hasAccess: Bool {
        let dir = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/Library/Preferences"
        return (try? FileManager.default.contentsOfDirectory(atPath: dir)) != nil
    }

    /// Puts back every app's notifications, from code that can't await (command-line use).
    nonisolated static func restoreAllBlocking() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await NotificationSilencer().update(policy: ActivePolicy(), enabled: false)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
    }

    nonisolated static func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
    }
}
