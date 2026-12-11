import Foundation

/// A running process, resolved to the outermost .app bundle that contains it.
public struct ProcessInfoRecord: Hashable, Sendable {
    public var pid: pid_t
    public var uid: uid_t
    public var executablePath: String
    /// Outermost .app bundle (e.g. /Applications/Slack.app), if any.
    public var appPath: String?
    public var bundleID: String?
    public var appName: String
    /// True for the app's main executable (Contents/MacOS/<CFBundleExecutable> of the outermost app).
    public var isMainExecutable: Bool

    public var identity: AppIdentity { AppIdentity(name: appName, bundleID: bundleID, path: appPath ?? executablePath) }
}

/// Lists processes with `sysctl(KERN_PROC_ALL)` and `proc_pidpath`. Records are cached by
/// pid + start time, and bundle info by bundle path, so a steady-state scan does one sysctl
/// and no file I/O. Not thread-safe: use from one queue/actor.
public final class ProcessScanner {
    private struct Key: Hashable { let pid: pid_t; let sec: Int; let usec: Int32 }
    private struct BundleInfo { let bundleID: String?; let name: String; let executable: String? }

    private var recordCache: [Key: ProcessInfoRecord] = [:]
    private var bundleCache: [String: BundleInfo] = [:]

    public init() {}

    /// All processes, optionally only those owned by `uid`.
    public func scan(uid: uid_t? = nil) -> [ProcessInfoRecord] {
        let procs = Self.kinfoProcs()
        var seen = Set<Key>()
        var result: [ProcessInfoRecord] = []
        result.reserveCapacity(procs.count / 2)

        for kp in procs {
            let pid = kp.kp_proc.p_pid
            guard pid > 1 else { continue }
            let owner = kp.kp_eproc.e_ucred.cr_uid
            if let uid, owner != uid { continue }
            let key = Key(pid: pid, sec: kp.kp_proc.p_starttime.tv_sec, usec: kp.kp_proc.p_starttime.tv_usec)
            seen.insert(key)

            if let cached = recordCache[key] {
                result.append(cached)
            } else if let path = Self.path(of: pid) {
                let r = record(pid: pid, uid: owner, path: path)
                recordCache[key] = r
                result.append(r)
            }
        }
        // Forget exited processes.
        if recordCache.count > seen.count { recordCache = recordCache.filter { seen.contains($0.key) } }
        return result
    }

    public func record(pid: pid_t, uid: uid_t, path: String) -> ProcessInfoRecord {
        let appPath = AppBundlePath.outermostApp(forExecutable: path)
        let info = appPath.map(bundleInfo(at:))
        let name = info?.name ?? (path as NSString).lastPathComponent
        let isMain: Bool = {
            guard let appPath, let exe = info?.executable else { return false }
            return path == appPath + "/Contents/MacOS/" + exe
        }()
        return ProcessInfoRecord(pid: pid, uid: uid, executablePath: path, appPath: appPath, bundleID: info?.bundleID,
                                 appName: name, isMainExecutable: isMain)
    }

    private func bundleInfo(at appPath: String) -> BundleInfo {
        if let cached = bundleCache[appPath] { return cached }
        var info = BundleInfo(bundleID: nil, name: ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension, executable: nil)
        if let data = try? AtomicFile.read(appPath + "/Contents/Info.plist", limit: 1 << 20),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            info = BundleInfo(bundleID: plist["CFBundleIdentifier"] as? String,
                              name: (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? info.name,
                              executable: plist["CFBundleExecutable"] as? String)
        }
        if bundleCache.count > 2000 { bundleCache.removeAll() }
        bundleCache[appPath] = info
        return info
    }

    public static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func kinfoProcs() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
            // Room for processes started between the two calls.
            size += size / 8
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            var bytes = procs.count * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, 3, &procs, &bytes, nil, 0) == 0 {
                return Array(procs.prefix(bytes / MemoryLayout<kinfo_proc>.stride))
            }
            if errno != ENOMEM { return [] }
        }
        return []
    }

    /// True if the process is still running (and not a zombie we can't signal).
    public static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
