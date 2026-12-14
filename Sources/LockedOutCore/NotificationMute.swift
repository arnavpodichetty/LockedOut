import Foundation

/// Turns off notifications and Dock badges for blocked apps by editing macOS's per-app
/// notification settings (usernoted's preferences), and puts them back afterwards.
///
/// Each app entry in those preferences has a `flags` bitfield. Verified on macOS 27 by toggling
/// the switches in System Settings › Notifications: bit 1 is "Badge application icon" and
/// bit 25 is "Allow notifications". Only those two bits are ever changed.
public enum NotificationMute {
    public static let badgeBit = 1 << 1
    public static let allowBit = 1 << 25
    public static let mask = badgeBit | allowBit

    /// What LockedOut changed, so it can be undone even after a crash: bundle ID → the
    /// original value of the two bits.
    public struct Ledger: Codable, Hashable, Sendable {
        public var saved: [String: Int] = [:]
        public init() {}
    }

    /// One app's entry in usernoted's preferences.
    public struct Entry: Hashable, Sendable {
        public var bundleID: String
        public var path: String?
        public var flags: Int
        public init(bundleID: String, path: String?, flags: Int) {
            self.bundleID = bundleID
            self.path = path
            self.flags = flags
        }

        /// What the app rules can match against.
        public var identity: AppIdentity {
            let name = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? bundleID
            return AppIdentity(name: name, bundleID: bundleID, path: path)
        }
    }

    /// Mutes the entries `shouldMute` picks and restores the rest from the ledger.
    /// Returns the indices of entries whose flags changed.
    @discardableResult
    public static func reconcile(_ entries: inout [Entry], ledger: inout Ledger, shouldMute: (Entry) -> Bool) -> [Int] {
        var changed: [Int] = []
        var present = Set<String>()
        for i in entries.indices {
            let e = entries[i]
            // System-internal entries (not apps) are never touched.
            guard !e.bundleID.hasPrefix("_SYSTEM_CENTER_:") else { continue }
            present.insert(e.bundleID)
            var flags = e.flags
            if shouldMute(e) {
                if ledger.saved[e.bundleID] == nil { ledger.saved[e.bundleID] = flags & mask }
                flags &= ~mask
            } else if let saved = ledger.saved.removeValue(forKey: e.bundleID) {
                flags = (flags & ~mask) | (saved & mask)
            }
            if flags != e.flags {
                entries[i].flags = flags
                changed.append(i)
            }
        }
        // Apps that disappeared from the settings have nothing left to restore.
        for id in ledger.saved.keys where !present.contains(id) { ledger.saved[id] = nil }
        return changed
    }
}
