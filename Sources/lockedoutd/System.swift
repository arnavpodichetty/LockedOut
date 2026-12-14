import Foundation
import LockedOutCore
import SystemConfiguration
import os

let log = Logger(subsystem: LockedOutIdentifiers.daemonLabel, category: "daemon")
/// The version of the LockedOut.app this daemon came in (it runs from Contents/MacOS).
let daemonVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"

/// The user logged in at the console (the one whose config the daemon enforces).
struct ConsoleUser: Equatable {
    var name: String
    var uid: uid_t
    var gid: gid_t
    var home: String

    static func current() -> ConsoleUser? {
        var uid: uid_t = 0, gid: gid_t = 0
        guard let cfName = SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) else { return nil }
        let name = cfName as String
        guard name != "loginwindow", !name.isEmpty, uid != 0, let pw = getpwuid(uid), let dir = pw.pointee.pw_dir else { return nil }
        return ConsoleUser(name: name, uid: uid, gid: gid, home: String(cString: dir))
    }

}

enum Shell {
    /// Runs a command without waiting. Output is discarded; failures are logged.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15, label: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { proc in
            if proc.terminationStatus != 0 { log.error("\(label, privacy: .public) exited with \(proc.terminationStatus)") }
        }
        do {
            try p.run()
            let pid = p.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if p.isRunning { log.error("\(label, privacy: .public) timed out"); kill(pid, SIGKILL) }
            }
        } catch {
            log.error("\(label, privacy: .public) failed to start: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Runs a command in the user's GUI session, as that user.
    static func runAsUser(_ user: ConsoleUser, _ args: [String], label: String) {
        run("/bin/launchctl", ["asuser", String(user.uid), "/usr/bin/sudo", "-u", user.name, "--"] + args, label: label)
    }

    static func flushDNS() {
        run("/usr/bin/dscacheutil", ["-flushcache"], label: "dscacheutil")
        // HUP asks mDNSResponder to drop its cache; it does not stop it.
        run("/usr/bin/killall", ["-HUP", "mDNSResponder"], label: "mDNSResponder HUP")
    }
}

/// LockedOut's section of /etc/hosts. Rewrites only when the domain set changes.
struct HostsManager {
    static let path = "/private/etc/hosts"
    private var lastSignature: String?
    private var lastApplied: Set<String>?
    private(set) var currentCount = 0

    /// Makes the section match `desired`. Returns true if the file was rewritten.
    @discardableResult
    mutating func reconcile(_ desired: Set<String>, journal: inout DaemonJournal) throws -> Bool {
        let sig = AtomicFile.signature(Self.path)
        if sig != nil, sig == lastSignature, lastApplied == desired { return false }

        let data = try AtomicFile.read(Self.path, limit: 16 << 20)
        guard let contents = String(data: data, encoding: .utf8) else {
            throw AtomicFileError.posix("decode /etc/hosts", EILSEQ)   // never touch a file we can't round-trip
        }
        let current = HostsFile.currentDomains(in: contents)
        let hasSection = contents.contains(HostsFile.beginMarker) || contents.contains(HostsFile.endMarker)
        if current == desired && hasSection == !desired.isEmpty {
            lastSignature = sig; lastApplied = desired; currentCount = desired.count
            journal.hostsSectionPresent = hasSection
            return false
        }

        if !journal.hostsBackedUp || !FileManager.default.fileExists(atPath: LockedOutPaths.hostsBackupFile) {
            if !FileManager.default.fileExists(atPath: LockedOutPaths.hostsBackupFile) {
                try AtomicFile.write(data, to: LockedOutPaths.hostsBackupFile, mode: 0o600)
            }
            journal.hostsBackedUp = true
        }

        var st = stat()
        guard stat(Self.path, &st) == 0 else { throw AtomicFileError.posix("stat /etc/hosts", errno) }
        let updated = HostsFile.apply(domains: desired, to: contents)
        try AtomicFile.write(Data(updated.utf8), to: Self.path, mode: st.st_mode & 0o7777, owner: st.st_uid, group: st.st_gid)
        Shell.flushDNS()
        lastSignature = AtomicFile.signature(Self.path)
        lastApplied = desired
        currentCount = desired.count
        journal.hostsSectionPresent = !desired.isEmpty
        log.info("Updated /etc/hosts: \(desired.count) entries")
        return true
    }

    mutating func invalidate() { lastSignature = nil }
}

/// Watches a directory for changes (atomic renames into it show up as writes).
final class DirectoryWatcher {
    private let source: DispatchSourceFileSystemObject
    let path: String

    init?(path: String, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        self.path = path
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}

func ensureSystemDirectory() {
    let dir = LockedOutPaths.systemDirectory
    var isDir: ObjCBool = false
    if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0])
    }
}

func monotonicSeconds() -> TimeInterval {
    // CLOCK_MONOTONIC on Darwin keeps counting during sleep and ignores wall-clock changes.
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
}
