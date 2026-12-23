import Foundation

public struct Difference: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable { case added = "Added", changed = "Changed", removed = "Removed" }
    public var id: String { file.id }
    public let kind: Kind
    public let file: BackupFile
    /// Growth in bytes compared with the older backup.
    public let delta: Int64
}

public enum BackupCompare {
    public static func run(_ old: BackupReader, _ new: BackupReader) throws -> [Difference] {
        var before: [String: BackupFile] = [:]
        try old.eachFile { before[$0.id] = $0; return !Task.isCancelled }
        var out: [Difference] = []
        try new.eachFile { f in
            if let o = before.removeValue(forKey: f.id) {
                if o.size != f.size || o.modified != f.modified { out.append(.init(kind: .changed, file: f, delta: f.size - o.size)) }
            } else { out.append(.init(kind: .added, file: f, delta: f.size)) }
            return !Task.isCancelled
        }
        try Task.checkCancellation()
        out += before.values.map { .init(kind: .removed, file: $0, delta: -$0.size) }
        return out.sorted { abs($0.delta) > abs($1.delta) }
    }
}

/// Builds a reduced backup holding one app's data. Restoring it leaves everything else on the device alone,
/// provided "remove other items" stays off.
public enum AppRestore {
    /// The app's own container plus shared containers that clearly belong to it.
    public static func domains(_ app: String, in r: BackupReader) -> [String] {
        let all = r.domains().map(\.name), vendor = app.split(separator: ".").prefix(2).joined(separator: ".")
        let siblings = Set(r.backup.apps + all.filter { $0.hasPrefix("AppDomain-") }.map { String($0.dropFirst(10)) }).filter { $0 != app && $0.hasPrefix(vendor + ".") }
        return all.filter { d in
            if d == "AppDomain-" + app || d.hasPrefix("AppDomainPlugin-\(app).") { return true }
            guard d.hasPrefix("AppDomainGroup-") else { return false }
            let group = String(d.dropFirst("AppDomainGroup-".count))
            // A vendor-wide container is only safe to roll back when no other app of that vendor uses it.
            return "\(group).".contains(".\(app).") || (siblings.isEmpty && "\(group).".contains(".\(vendor)."))
        }
    }

    public static func prepare(_ app: String, from r: BackupReader, in root: URL) throws -> URL {
        let keep = domains(app, in: r)
        guard !keep.isEmpty else { throw DatabaseError(message: "This backup has no data for that app.") }
        let fm = FileManager.default, source = r.backup.url, target = root.appending(path: r.backup.udid)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let marks = keep.map { _ in "?" }.joined(separator: ",")
            for id in try r.manifest.rows("SELECT fileID FROM Files WHERE flags = 1 AND domain IN (\(marks))", keep, { $0.text(0) }) {
                let folder = target.appending(path: String(id.prefix(2)))
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.copyItem(at: source.appending(path: String(id.prefix(2))).appending(path: id), to: folder.appending(path: id))
            }
            func plist(_ name: String) throws -> [String: Any] {
                try PropertyListSerialization.propertyList(from: Data(contentsOf: source.appending(path: name)), format: nil) as? [String: Any] ?? [:]
            }
            var manifest = try plist("Manifest.plist"), info = try plist("Info.plist")
            if let apps = manifest["Applications"] as? [String: Any] { manifest["Applications"] = apps.filter { $0.key == app } }
            info["Installed Applications"] = [app]
            if let apps = info["Applications"] as? [String: Any] { info["Applications"] = apps.filter { $0.key == app } }

            let index = target.appending(path: "Manifest.db"), plain = r.keybag == nil ? index : target.appending(path: "plain.db")
            try fm.copyItem(at: r.keybag == nil ? source.appending(path: "Manifest.db") : r.work.appending(path: "Manifest.db"), to: plain)
            try autoreleasepool {
                let db = try Database(url: plain, writable: true)
                try db.run("PRAGMA journal_mode=DELETE")
                try db.run("DELETE FROM Files WHERE domain NOT IN (\(marks))", keep)
                try db.run("VACUUM")
            }
            if let keybag = r.keybag {
                guard let wrapped = manifest["ManifestKey"] as? Data else { throw BackupCryptoError.missingKey }
                try Crypto.cbc(encrypt: true, from: plain, to: index, key: keybag.fileKey(wrapped), size: nil)
                try fm.removeItem(at: plain)
            }
            try PropertyListSerialization.data(fromPropertyList: manifest, format: .binary, options: 0).write(to: target.appending(path: "Manifest.plist"))
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: target.appending(path: "Info.plist"))
            try fm.copyItem(at: source.appending(path: "Status.plist"), to: target.appending(path: "Status.plist"))
            return target
        } catch { try? fm.removeItem(at: target); throw error }
    }
}
