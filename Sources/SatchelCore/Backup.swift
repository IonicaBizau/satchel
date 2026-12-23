import Foundation
import CryptoKit

/// A backup folder on disk, described without opening its database.
public struct Backup: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let udid, deviceName, productType, osVersion, serial, phone: String
    public let date: Date
    public let isEncrypted: Bool
    public let isFull: Bool
    public let isSnapshot: Bool
    public let isSample: Bool
    public let apps: [String]

    public init?(url: URL, isSnapshot: Bool = false, isSample: Bool = false) {
        func plist(_ name: String) -> [String: Any]? {
            guard let data = try? Data(contentsOf: url.appending(path: name), options: .mappedIfSafe) else { return nil }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        }
        guard let manifest = plist("Manifest.plist") else { return nil }
        let info = plist("Info.plist") ?? [:]
        let status = plist("Status.plist") ?? [:]
        let lockdown = manifest["Lockdown"] as? [String: Any] ?? [:]
        self.url = url
        udid = (info["Target Identifier"] ?? info["Unique Identifier"] ?? lockdown["UniqueDeviceID"]) as? String ?? url.lastPathComponent
        deviceName = (info["Device Name"] ?? info["Display Name"] ?? lockdown["DeviceName"]) as? String ?? "Unknown device"
        productType = (info["Product Type"] ?? lockdown["ProductType"]) as? String ?? ""
        osVersion = (info["Product Version"] ?? lockdown["ProductVersion"]) as? String ?? ""
        serial = (info["Serial Number"] ?? lockdown["SerialNumber"]) as? String ?? ""
        phone = info["Phone Number"] as? String ?? ""
        date = (info["Last Backup Date"] ?? status["Date"] ?? manifest["Date"]) as? Date ?? .distantPast
        isEncrypted = manifest["IsEncrypted"] as? Bool ?? false
        isFull = status["IsFullBackup"] as? Bool ?? false
        apps = (info["Installed Applications"] as? [String]) ?? (manifest["Applications"] as? [String: Any]).map { Array($0.keys) } ?? []
        self.isSnapshot = isSnapshot
        self.isSample = isSample
    }

    public var modelName: String { DeviceModels.name(productType) }

    public func sizeOnDisk() -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        for case let f as URL in walk {
            if Task.isCancelled { return total }
            total += Int64((try? f.resourceValues(forKeys: Set(keys)).fileSize) ?? 0)
        }
        return total
    }
}

public enum BackupLibrary {
    public static let finderFolder = URL.homeDirectory.appending(path: "Library/Application Support/MobileSync/Backup")
    public static let defaultFolder = URL.homeDirectory.appending(path: "Library/Application Support/Satchel/Backups")
    static let snapshotsName = "Snapshots"

    public static func scan(_ root: URL) throws -> [Backup] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var found = children.compactMap { Backup(url: $0) }
        let stamps = (try? fm.contentsOfDirectory(at: root.appending(path: snapshotsName), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for stamp in stamps {
            let inner = (try? fm.contentsOfDirectory(at: stamp, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            found += inner.compactMap { Backup(url: $0, isSnapshot: true) }
        }
        return found.sorted { $0.date > $1.date }
    }

    /// Freezes the current state of a backup as an APFS clone: instant, and only later changes take space.
    @discardableResult
    public static func snapshot(udid: String, in root: URL) throws -> URL {
        let source = root.appending(path: udid)
        guard let backup = Backup(url: source) else { throw DatabaseError(message: "There’s no finished backup to snapshot yet.") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let folder = root.appending(path: snapshotsName).appending(path: f.string(from: backup.date))
        let target = folder.appending(path: udid)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard clonefile(source.path, target.path, 0) == 0 else {
            let reason = errno == ENOTSUP ? "this disk isn’t formatted as APFS" : String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: folder)
            throw DatabaseError(message: "The snapshot wasn’t kept: \(reason).")
        }
        return target
    }
}

public struct BackupFile: Identifiable, Hashable, Sendable {
    public let id: String
    public let domain, path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
    public let key: Data?
    public var name: String { path.isEmpty ? domain : (path as NSString).lastPathComponent }
}

/// Random access to the contents of one backup. Safe to use from several tasks at once.
public final class BackupReader: @unchecked Sendable {
    public let backup: Backup
    public let manifest: Database
    let keybag: Keybag?
    let work: URL
    private let lock = NSLock()
    let indexLock = NSLock()
    /// Held firmly while someone is searching: a cache the system may empty would be rebuilt on every keystroke when memory is short.
    var indexes: [String: MessageIndex] = [:]
    private var searches = 0
    static let indexLife: TimeInterval = 120
    private var openDatabases: [String: Database] = [:]

    public static let workRoot = FileManager.default.temporaryDirectory.appending(path: "Satchel-\(getpid())")

    public init(_ backup: Backup, password: String? = nil) throws {
        self.backup = backup
        work = Self.workRoot.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let source = backup.url.appending(path: "Manifest.db")
        do {
            if backup.isEncrypted {
                let data = try Data(contentsOf: backup.url.appending(path: "Manifest.plist"))
                guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let bag = plist["BackupKeyBag"] as? Data, let manifestKey = plist["ManifestKey"] as? Data
                else { throw BackupCryptoError.damaged("keybag") }
                var keybag = try Keybag(bag)
                try keybag.unlock(password: password ?? "")
                let plain = work.appending(path: "Manifest.db")
                try Crypto.cbc(encrypt: false, from: source, to: plain, key: keybag.fileKey(manifestKey), size: nil)
                manifest = try Database(url: plain)
                self.keybag = keybag
            } else {
                manifest = try Database(readOnly: source)
                keybag = nil
            }
            manifest.addFolding()
            guard manifest.hasTable("Files") else { throw BackupCryptoError.damaged("file index") }
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: work) }

    /// Lets the indexes go once nobody has searched for a while. Call with `indexLock` held.
    func keepIndexes() {
        searches += 1
        let mine = searches
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.indexLife) { [weak self] in
            guard let self else { return }
            indexLock.lock(); defer { indexLock.unlock() }
            if searches == mine { indexes = [:] }
        }
    }

    /// Removes decrypted leftovers from earlier runs that didn't exit cleanly.
    public static func purgeStaleWork() {
        let tmp = FileManager.default.temporaryDirectory
        for u in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
            let parts = u.lastPathComponent.split(separator: "-")
            if parts.count == 2, parts[0] == "Satchel", let pid = pid_t(parts[1]), pid != getpid(), kill(pid, 0) != 0 {
                try? FileManager.default.removeItem(at: u)
            }
        }
    }

    // MARK: Lookup

    private static let select = "SELECT fileID, domain, relativePath, flags, file FROM Files"

    private static func file(_ r: Database.Row) -> BackupFile? {
        guard let id = r.text(0), let domain = r.text(1) else { return nil }
        let meta = r.data(4).map(FileMeta.init) ?? FileMeta()
        return BackupFile(id: id, domain: domain, path: r.text(2) ?? "", isDirectory: r.int(3) == 2, size: meta.size, modified: meta.modified, key: meta.key)
    }

    public func file(domain: String, path: String) -> BackupFile? {
        // File names are the SHA-1 of "domain-path", which hits the primary key directly.
        let id = Insecure.SHA1.hash(data: Data("\(domain)-\(path)".utf8)).map { String(format: "%02x", $0) }.joined()
        return (try? manifest.rows(Self.select + " WHERE fileID = ?", [id], Self.file))?.first
    }

    /// All regular files under a folder. A range comparison (not LIKE) keeps this on the path index.
    public func files(domain: String, under prefix: String) -> [BackupFile] {
        let clause = prefix.isEmpty ? "" : " AND relativePath >= ? AND relativePath < ?"
        let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return (try? manifest.rows(Self.select + " WHERE domain = ? AND flags = 1" + clause,
                                   prefix.isEmpty ? [domain] : [domain, base + "/", base + "0"], Self.file)) ?? []
    }

    public func domains() -> [(name: String, count: Int)] {
        (try? manifest.rows("SELECT domain, SUM(flags = 1) FROM Files GROUP BY domain ORDER BY domain") { ($0.text(0) ?? "", Int($0.int(1))) }) ?? []
    }

    /// Immediate children of a folder, including folders that only exist implicitly.
    public func children(domain: String, path: String) -> [BackupFile] {
        let prefix = path.isEmpty ? "" : path + "/"
        // Scalars, not characters: SQLite's substr counts code points.
        let skip = prefix.unicodeScalars.count
        var result: [String: BackupFile] = [:]
        let sql = Self.select + " WHERE domain = ? AND relativePath > ?" + (path.isEmpty ? "" : " AND relativePath < ?")
        try? manifest.each(sql.replacingOccurrences(of: ", file FROM", with: ", CASE WHEN instr(substr(relativePath, \(skip + 1)), '/') = 0 THEN file END FROM"),
                           path.isEmpty ? [domain, ""] : [domain, prefix, path + "0"]) { r in
            guard let full = r.text(2) else { return }
            let rest = String(full.unicodeScalars.dropFirst(skip))
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                if result[name] == nil {
                    result[name] = BackupFile(id: domain + prefix + name, domain: domain, path: prefix + name, isDirectory: true, size: 0, modified: .distantPast, key: nil)
                }
            } else if let f = Self.file(r) { result[String(rest)] = f }
        }
        return result.values.sorted { ($0.isDirectory ? 0 : 1, $0.name.lowercased()) < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
    }

    public func search(_ text: String, limit: Int = 500) -> [BackupFile] {
        // Ignores accents like the other searches. Plain names, nearly all of them, skip the slower folding.
        let escaped = MessageIndex.fold(text).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        // Names are matched on the path index alone; reading every record from the table would be many times more data.
        let match = "SELECT rowid FROM Files WHERE CASE WHEN relativePath GLOB '*[^ -~]*' THEN folded(relativePath) ELSE relativePath END LIKE ? ESCAPE '\\'"
        return (try? manifest.rows(Self.select + " WHERE +flags = 1 AND rowid IN (\(match)) LIMIT ?", ["%\(escaped)%", limit], Self.file)) ?? []
    }

    /// Every file, for whole-backup analysis.
    public func eachFile(_ body: (BackupFile) -> Bool) throws {
        struct Stop: Error {}
        do { try manifest.each(Self.select + " WHERE flags = 1") { r in if let f = Self.file(r), !body(f) { throw Stop() } } } catch is Stop {}
    }

    public func largest(_ limit: Int = 500) throws -> [BackupFile] {
        var all: [BackupFile] = []
        try eachFile { f in
            if f.size > 0 { all.append(f) }
            // Trim now and then, so memory stays flat with a million files.
            if all.count > 20_000 { all = Array(all.sorted { $0.size > $1.size }.prefix(limit)) }
            return !Task.isCancelled
        }
        return Array(all.sorted { $0.size > $1.size }.prefix(limit))
    }

    // MARK: Contents

    /// Writes the plain contents to `target`. Unencrypted files are APFS clones, so this costs no time or space.
    public func extract(_ file: BackupFile, to target: URL) throws {
        let source = backup.url.appending(path: String(file.id.prefix(2))).appending(path: file.id)
        try? FileManager.default.removeItem(at: target)
        if let keybag {
            guard let wrapped = file.key else { throw BackupCryptoError.missingKey }
            try Crypto.cbc(encrypt: false, from: source, to: target, key: keybag.fileKey(wrapped), size: file.size)
        } else {
            try FileManager.default.copyItem(at: source, to: target)
        }
        if file.modified > .distantPast { try? FileManager.default.setAttributes([.modificationDate: file.modified], ofItemAtPath: target.path) }
    }

    /// A private, plain copy with its real name; cached for the life of the reader.
    public func open(_ file: BackupFile) throws -> URL {
        let folder = work.appending(path: file.id)
        let target = folder.appending(path: SafeName.clean(file.name))
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Extract under a unique name first: two tasks may ask for the same file.
        let partial = folder.appending(path: UUID().uuidString)
        try extract(file, to: partial)
        if rename(partial.path, target.path) != 0 { throw CocoaError(.fileWriteUnknown) }
        return target
    }

    public func database(domain: String, path: String) -> Database? {
        lock.lock(); defer { lock.unlock() }
        let id = domain + "/" + path
        if let db = openDatabases[id] { return db }
        guard let file = file(domain: domain, path: path), let url = try? open(file) else { return nil }
        if let wal = self.file(domain: domain, path: path + "-wal") {
            try? extract(wal, to: URL(fileURLWithPath: url.path + "-wal"))
        }
        guard let db = try? Database(url: url) else { return nil }
        openDatabases[id] = db
        return db
    }
}

/// The few fields needed from the archived per-file record.
struct FileMeta {
    var size: Int64 = 0
    var modified = Date.distantPast
    var key: Data?

    init() {}
    init(_ blob: Data) {
        guard let root = (try? PropertyListSerialization.propertyList(from: blob, format: nil)) as? [String: Any],
              let objects = root["$objects"] as? [Any], objects.count > 1, let main = objects[1] as? [String: Any] else { return }
        size = (main["Size"] as? NSNumber)?.int64Value ?? 0
        if let t = (main["LastModified"] as? NSNumber)?.doubleValue { modified = Date(timeIntervalSince1970: t) }
        if let uid = main["EncryptionKey"], let i = Self.uidIndex(uid), i < objects.count {
            key = (objects[i] as? [String: Any])?["NS.data"] as? Data ?? objects[i] as? Data
        }
    }

    /// Foundation hides archive UIDs behind a private type whose description is stable: "{value = 3}".
    private static func uidIndex(_ uid: Any) -> Int? {
        if let d = uid as? [String: Any] { return d["CF$UID"] as? Int }
        let text = String(describing: uid)
        guard let r = text.range(of: "value = ") else { return nil }
        return Int(text[r.upperBound...].prefix { $0.isNumber })
    }
}

public enum SafeName {
    /// One path component that can't escape the folder it's written to.
    public static func clean(_ name: String) -> String {
        let s = String(name.map { "/:\0".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s == "." || s == ".." ? "Untitled" : String(s.prefix(180))
    }

    public static func unique(_ name: String, in folder: URL) -> URL {
        let clean = clean(name) as NSString
        var url = folder.appending(path: clean as String), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(clean.deletingPathExtension) \(n)" + (clean.pathExtension.isEmpty ? "" : ".\(clean.pathExtension)"))
            n += 1
        }
        return url
    }
}
