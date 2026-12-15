import AppKit
import LockedOutCore

enum DockPreferences {
    static func update(_ policy: ActivePolicy) throws {
        let domain = "com.apple.dock" as CFString
        let key = "persistent-apps" as CFString
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        let journal = LockedOutPaths.userDirectory(home: NSHomeDirectory()) + "/hidden-dock-pins.json"
        try DockPins.update(policy: policy, journal: journal) {
            guard getuid() != 0, CFPreferencesSynchronize(domain, user, host),
                  !CFPreferencesAppValueIsForced(key, domain),
                  let tiles = CFPreferencesCopyValue(key, domain, user, host) as? [DockPins.Tile]
            else { throw DockPins.Failure.unavailable }
            return tiles
        } write: { tiles in
            CFPreferencesSetValue(key, tiles as CFArray, domain, user, host)
            guard CFPreferencesSynchronize(domain, user, host) else { throw DockPins.Failure.unavailable }
            // Ask only the system Dock in this login session to reload its pins.
            for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                where dock.bundleURL?.path == "/System/Library/CoreServices/Dock.app" && dock.processIdentifier > 1 {
                if kill(dock.processIdentifier, SIGTERM) != 0 && errno != ESRCH {
                    throw DockPins.Failure.unavailable
                }
            }
        }
    }
}
