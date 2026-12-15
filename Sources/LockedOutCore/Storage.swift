import Foundation

public enum LockedOutPaths {
    /// Root-owned daemon data.
    public static let systemDirectory = "/Library/Application Support/LockedOut"
    public static let locksFile = systemDirectory + "/locks.json"
    /// World-readable daemon status for the app.
    public static let stateFile = systemDirectory + "/state.json"
    /// What the daemon has changed on the system, for crash recovery.
    public static let journalFile = systemDirectory + "/journal.json"
    public static let hostsBackupFile = systemDirectory + "/hosts.backup"

    public static func userDirectory(home: String) -> String { home + "/Library/Application Support/LockedOut" }
    public static func configFile(home: String) -> String { userDirectory(home: home) + "/config.json" }
    public static func requestsDirectory(home: String) -> String { userDirectory(home: home) + "/requests" }
    public static func statsFile(home: String) -> String { userDirectory(home: home) + "/stats.json" }
}

public enum AtomicFileError: Error, CustomStringConvertible {
    case posix(String, Int32)
    case tooLarge(String)
    public var description: String {
        switch self {
        case .posix(let op, let code): "\(op) failed: \(String(cString: strerror(code)))"
        case .tooLarge(let path): "\(path) is unexpectedly large"
        }
    }
}

public enum AtomicFile {
    /// Writes `data` to a temporary file in the same directory, fsyncs, applies `mode`
    /// (and owner/group if given), then renames it over `path`. Readers see either the old
    /// or the new file, never a partial one.
    public static func write(_ data: Data, to path: String, mode: mode_t = 0o644, owner: uid_t? = nil, group: gid_t? = nil) throws {
        let dir = (path as NSString).deletingLastPathComponent
        let template = dir + "/." + (path as NSString).lastPathComponent + ".XXXXXX"
        var buf = Array(template.utf8CString)
        let fd = mkstemp(&buf)
        guard fd >= 0 else { throw AtomicFileError.posix("mkstemp \(dir)", errno) }
        let tmp = String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        var ok = false
        defer {
            if !ok { unlink(tmp) }
        }
        let written = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, base + off, raw.count - off)
                if n <= 0 { return -1 }
                off += n
            }
            return off
        }
        guard written == data.count else { let e = errno; close(fd); throw AtomicFileError.posix("write", e) }
        guard fchmod(fd, mode) == 0 else { let e = errno; close(fd); throw AtomicFileError.posix("fchmod", e) }
        if owner != nil || group != nil {
            guard fchown(fd, owner ?? uid_t.max, group ?? gid_t.max) == 0 else { let e = errno; close(fd); throw AtomicFileError.posix("fchown", e) }
        }
        guard fsync(fd) == 0 else { let e = errno; close(fd); throw AtomicFileError.posix("fsync", e) }
        guard close(fd) == 0 else { throw AtomicFileError.posix("close", errno) }
        guard rename(tmp, path) == 0 else { throw AtomicFileError.posix("rename", errno) }
        ok = true
    }

    /// Reads a regular file without following a symlink at the final component, refusing
    /// anything over `limit` bytes.
    public static func read(_ path: String, limit: Int = 4 << 20) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw AtomicFileError.posix("open \(path)", errno) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw AtomicFileError.posix("fstat", errno) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw AtomicFileError.posix("open \(path)", EINVAL) }
        guard st.st_size <= limit else { throw AtomicFileError.tooLarge(path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        // The file can grow after fstat. Bound each read, including the final EOF check.
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, limit - data.count) + 1), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else { throw AtomicFileError.tooLarge(path) }
            data.append(chunk)
        }
        return data
    }

    /// mtime + size + inode, for cheap "did it change?" checks.
    public static func signature(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)-\(st.st_size)-\(st.st_ino)"
    }
}

public enum JSONStore {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func load<T: Decodable>(_ type: T.Type, from path: String, limit: Int = 4 << 20) throws -> T {
        try decoder().decode(T.self, from: AtomicFile.read(path, limit: limit))
    }

    public static func save<T: Encodable>(_ value: T, to path: String, mode: mode_t = 0o644, owner: uid_t? = nil, group: gid_t? = nil) throws {
        try AtomicFile.write(encoder().encode(value), to: path, mode: mode, owner: owner, group: group)
    }
}

/// Status the daemon publishes in state.json (world-readable).
public struct DaemonState: Codable, Hashable, Sendable {
    public struct LockSummary: Codable, Hashable, Sendable, Identifiable {
        public var id: UUID
        public var reason: String
        public var until: Date
        public var ownerUID: UInt32
        public init(id: UUID, reason: String, until: Date, ownerUID: UInt32) {
            self.id = id
            self.reason = reason
            self.until = until
            self.ownerUID = ownerUID
        }
    }

    public var version: String
    public var pid: Int32
    public var updatedAt: Date
    public var consoleUID: UInt32?
    public var locks: [LockSummary]
    public var activeSourceNames: [String]
    public var hostsDomainCount: Int
    public var lastError: String?
    /// The daemon has cleaned up and is waiting to be unregistered.
    public var uninstallPrepared: Bool

    public init(version: String, pid: Int32, updatedAt: Date, consoleUID: UInt32?, locks: [LockSummary],
                activeSourceNames: [String], hostsDomainCount: Int, lastError: String?, uninstallPrepared: Bool = false) {
        self.uninstallPrepared = uninstallPrepared
        self.version = version
        self.pid = pid
        self.updatedAt = updatedAt
        self.consoleUID = consoleUID
        self.locks = locks
        self.activeSourceNames = activeSourceNames
        self.hostsDomainCount = hostsDomainCount
        self.lastError = lastError
    }
}

/// What the daemon has changed on the system. Reconciled on every start.
public struct DaemonJournal: Codable, Hashable, Sendable {
    public var hostsBackedUp = false
    public var hostsSectionPresent = false
    /// LockedOut.app was flagged "Locked" (uchg) to keep it out of the Trash during a lock.
    public var appLockedPath: String?
    public init() {}
}

