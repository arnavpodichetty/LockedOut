import Foundation
import LockedOutCore

// lockedoutd: LockedOut's root daemon. Started by launchd (registered with SMAppService from
// LockedOut.app). `lockedoutd --cleanup [--force]` is used by uninstall.sh.

setvbuf(stdout, nil, _IOLBF, 0)

if CommandLine.arguments.contains("--check") {
    // Exit 2 if an enforced lock is active (used by uninstall.sh before changing anything).
    let book = (try? JSONStore.load(LockBook.self, from: LockedOutPaths.locksFile)) ?? LockBook()
    if let until = book.locks.filter({ $0.isActive(at: Date()) }).map(\.until).max() {
        print("locked until \(until.formatted(date: .abbreviated, time: .shortened))")
        exit(2)
    }
    exit(0)
}

if CommandLine.arguments.contains("--cleanup") {
    exit(Cleanup.run(force: CommandLine.arguments.contains("--force")))
}

guard getuid() == 0 else {
    fputs("lockedoutd is started by launchd as root. Open LockedOut.app to set it up.\n", stderr)
    exit(1)
}

let daemon = Daemon()

for sig in [SIGTERM, SIGINT, SIGHUP] { signal(sig, SIG_IGN) }
let signalSources = [SIGTERM, SIGINT, SIGHUP].map { sig -> DispatchSourceSignal in
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        daemon.shutdown()
        exit(0)
    }
    source.resume()
    return source
}

daemon.start()
withExtendedLifetime(signalSources) { dispatchMain() }

/// Used by uninstall.sh: remove the hosts section and the daemon's data.
enum Cleanup {
    static func run(force: Bool) -> Int32 {
        guard getuid() == 0 else { fputs("Run with sudo.\n", stderr); return 1 }
        let book = (try? JSONStore.load(LockBook.self, from: LockedOutPaths.locksFile)) ?? LockBook()
        if let until = book.locks.filter({ $0.isActive(at: Date()) }).map(\.until).max(), !force {
            let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
            fputs("A LockedOut lock is active until \(f.string(from: until)). Uninstall is refused until it ends.\n", stderr)
            return 2
        }
        var journal = DaemonJournal()
        var hosts = HostsManager()
        do { try hosts.reconcile([], journal: &journal) } catch {
            fputs("Couldn't clean /etc/hosts: \(error)\n", stderr)
            return 1
        }
        try? FileManager.default.removeItem(atPath: LockedOutPaths.systemDirectory)
        print("Removed LockedOut's /etc/hosts entries and /Library/Application Support/LockedOut.")
        return 0
    }
}
