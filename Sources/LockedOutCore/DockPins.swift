import Foundation

/// Merge saved pins into the current Dock before applying the next set of blocks.
/// Keep opaque tile fields (including bookmark data) intact across restarts.
public enum DockPins {
    public typealias Tile = [String: Any]
    public enum Failure: Error { case unavailable, changed, invalidPin }

    private struct Pin: Codable, Equatable {
        let tile: Data
        let index: Int
        let previous: Int64?
        let next: Int64?
    }

    private static func guid(_ tile: Tile) -> Int64? {
        (tile["GUID"] as? NSNumber)?.int64Value
    }

    private static func identity(_ tile: Tile) -> AppIdentity? {
        guard tile["tile-type"] as? String == "file-tile",
              let data = tile["tile-data"] as? Tile,
              let file = data["file-data"] as? Tile,
              let string = file["_CFURLString"] as? String,
              let url = URL(string: string), url.isFileURL, url.pathExtension.lowercased() == "app"
        else { return nil }
        return AppIdentity(name: data["file-label"] as? String ?? url.deletingPathExtension().lastPathComponent,
                           bundleID: data["bundle-identifier"] as? String, path: url.path)
    }

    public static func update(policy: ActivePolicy, journal: String,
                              read: () throws -> [Tile], write: ([Tile]) throws -> Void) throws {
        let saved: [Pin]
        do { saved = try JSONStore.load([Pin].self, from: journal) }
        catch AtomicFileError.posix(_, ENOENT) { saved = [] }
        guard !saved.isEmpty || policy.groups.contains(where: { !$0.apps.isEmpty }) else { return }

        let live = try read()
        var full = live
        for pin in saved.sorted(by: { $0.index < $1.index }) {
            guard let tile = try PropertyListSerialization.propertyList(from: pin.tile, format: nil) as? Tile,
                  let app = identity(tile), pin.index >= 0 else { throw Failure.invalidPin }
            // A manually re-pinned app takes precedence over our saved copy.
            if full.contains(where: { other in
                if let id = guid(tile), id == guid(other) { return true }
                guard let candidate = identity(other) else { return false }
                return candidate.path == app.path || (app.bundleID != nil && candidate.bundleID == app.bundleID)
            }) { continue }
            let left = pin.previous.flatMap { id in full.firstIndex { guid($0) == id } }
            let right = pin.next.flatMap { id in full.firstIndex { guid($0) == id } }
            full.insert(tile, at: left.map { $0 + 1 } ?? right ?? min(pin.index, full.count))
        }

        var visible: [Tile] = []
        var hidden: [Pin] = []
        let apps = full.compactMap(identity)
        for (index, tile) in full.enumerated() {
            // Leave ambiguous duplicate pins alone so restoration can't collapse them.
            guard let app = identity(tile), policy.appBlock(for: app) != nil,
                  apps.count(where: { $0.path == app.path || (app.bundleID != nil && $0.bundleID == app.bundleID) }) == 1
            else { visible.append(tile); continue }
            let data = try PropertyListSerialization.data(fromPropertyList: tile, format: .binary, options: 0)
            hidden.append(Pin(tile: data, index: index,
                              previous: index > 0 ? guid(full[index - 1]) : nil,
                              next: index + 1 < full.count ? guid(full[index + 1]) : nil))
        }

        var pending = saved
        if !NSArray(array: live).isEqual(to: visible) {
            // Cover both sides of a policy change until the preferences write is verified.
            pending = hidden + saved.filter { !hidden.contains($0) }
            if pending != saved {
                let data = try JSONStore.encoder().encode(pending)
                guard data.count <= 4 << 20 else { throw AtomicFileError.tooLarge(journal) }
                try AtomicFile.write(data, to: journal, mode: 0o600)
            }
            guard NSArray(array: live).isEqual(to: try read()) else { throw Failure.changed }
            try write(visible)
            guard NSArray(array: visible).isEqual(to: try read()) else { throw Failure.changed }
        }
        if hidden.isEmpty && !pending.isEmpty {
            try FileManager.default.removeItem(atPath: journal)
        } else if hidden != pending {
            try JSONStore.save(hidden, to: journal, mode: 0o600)
        }
    }
}
