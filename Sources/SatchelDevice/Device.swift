import Foundation
import SatchelCore

public struct DeviceError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct DeviceRef: Hashable, Identifiable, Sendable {
    public var id: String { udid }
    public let udid: String
    public let isWiFi: Bool
    public init(udid: String, isWiFi: Bool) { self.udid = udid; self.isWiFi = isWiFi }
}

public struct DeviceInfo: Hashable, Sendable {
    public var udid = "", name = "", productType = "", osVersion = "", build = "", serial = "", phone = "", imei = "", wifiAddress = "", regionInfo = "", modelNumber = ""
    public var capacity: Int64 = 0, free: Int64 = 0, photos: Int64 = 0, apps: Int64 = 0
    /// Space for everything except iOS itself.
    public var dataCapacity: Int64 = 0
    /// Free right now, without counting what iOS could clear on demand.
    public var unused: Int64 = 0
    public var battery = 0
    public var isCharging = false
    public var cycleCount: Int?
    /// Percent of design capacity.
    public var batteryHealth: Int?
    public var willEncrypt = false
    public var wifiEnabled = false
    public var isSample = false
    public init() {}
    public var modelName: String { DeviceModels.name(productType) }
}

public struct DeviceFile: Identifiable, Hashable, Sendable, Codable {
    public var id: String { path }
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
    public var name: String { (path as NSString).lastPathComponent }
    public init(path: String, isDirectory: Bool, size: Int64, modified: Date) { self.path = path; self.isDirectory = isDirectory; self.size = size; self.modified = modified }
}

public struct DeviceApp: Identifiable, Hashable, Sendable {
    public let id, name, version: String
    public let appBytes, dataBytes: Int64
    public let sharesFiles: Bool
    /// Opens audio files and keeps playing in the background, going by what the app declares.
    public let playsAudio: Bool
    public init(id: String, name: String, version: String, appBytes: Int64, dataBytes: Int64, sharesFiles: Bool, playsAudio: Bool = false) {
        self.id = id; self.name = name; self.version = version; self.appBytes = appBytes; self.dataBytes = dataBytes; self.sharesFiles = sharesFiles; self.playsAudio = playsAudio
    }
}

/// One home-screen page: apps, folders and widgets in reading order.
public struct HomeItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case app(String), folder([String]), widget(columns: Int, rows: Int) }
    public let id: String
    public let name: String
    public let kind: Kind
}
public struct HomeLayout: Sendable {
    public var dock: [HomeItem] = [], pages: [[HomeItem]] = []
    public init() {}

    /// `state` is SpringBoard's own list of pages, the dock first.
    public init(state: Any?) {
        guard let lists = state as? [Any] else { return }
        let parsed = lists.enumerated().map { p, page in
            (page as? [Any] ?? []).enumerated().compactMap { i, raw -> HomeItem? in
                guard let d = raw as? [String: Any] else { return nil }
                let id = "\(p)-\(i)", name = d["displayName"] as? String ?? ""
                if let folders = d["iconLists"] as? [[[String: Any]]] {
                    return HomeItem(id: id, name: name, kind: .folder(folders.flatMap { $0 }.compactMap { ($0["bundleIdentifier"] ?? $0["displayIdentifier"]) as? String }))
                }
                if let size = d["gridSize"] as? String, d["elementType"] != nil || d["elements"] != nil {
                    let cells = ["small": (2, 2), "medium": (4, 2), "large": (4, 4), "extraLarge": (4, 4)][size] ?? (2, 2)
                    return HomeItem(id: id, name: name, kind: .widget(columns: cells.0, rows: cells.1))
                }
                guard let app = (d["bundleIdentifier"] ?? d["displayIdentifier"]) as? String else { return nil }
                return HomeItem(id: id, name: name, kind: .app(app))
            }
        }
        dock = parsed.first ?? []
        pages = Array(parsed.dropFirst()).filter { !$0.isEmpty }
    }
}

public struct Song: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title, artist, album, path: String
    public let seconds: Double
    public let bytes: Int64
    public init(id: Int64, title: String, artist: String, album: String, path: String, seconds: Double, bytes: Int64) {
        self.id = id; self.title = title; self.artist = artist; self.album = album; self.path = path; self.seconds = seconds; self.bytes = bytes
    }
}

public enum PowerAction: String, CaseIterable, Sendable { case restart = "Restart", shutDown = "Shut Down", sleep = "Sleep" }

/// Reports bytes moved so far; return false to cancel.
public typealias Progress = (Int64) -> Bool

/// A folder tree on the device.
public protocol DeviceFiles: AnyObject, Sendable {
    func list(_ path: String) throws -> [DeviceFile]
    func download(_ path: String, to: URL, progress: Progress) throws
    func upload(_ source: URL, to path: String, progress: Progress) throws
    func delete(_ path: String) throws
    func makeFolder(_ path: String) throws
    func rename(_ path: String, to: String) throws
}

extension DeviceFiles {
    /// Copies a file or a whole folder to the Mac.
    public func downloadTree(_ file: DeviceFile, into folder: URL, progress: Progress) throws {
        let target = SafeName.unique(file.name, in: folder)
        guard file.isDirectory else { return try download(file.path, to: target, progress: progress) }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for child in try list(file.path) { try downloadTree(child, into: target, progress: progress) }
    }
}

public enum PhotoKinds {
    static let all: Set = ["jpg", "jpeg", "heic", "heif", "png", "gif", "webp", "dng", "tif", "tiff", "mov", "mp4", "m4v"]
    public static func contains(_ name: String) -> Bool { !name.hasPrefix(".") && all.contains((name as NSString).pathExtension.lowercased()) }
}

/// A photo or video of the camera roll. A Live Photo is a still plus a short film with the same name.
public struct RollItem: Sendable {
    public let file: DeviceFile, movie: DeviceFile?
    /// Newest first, with Live Photo films joined to their stills.
    public static func pair(_ files: [DeviceFile]) -> [RollItem] {
        func stem(_ f: DeviceFile) -> String { (f.path as NSString).deletingPathExtension }
        func isFilm(_ f: DeviceFile) -> Bool { f.name.lowercased().hasSuffix(".mov") }
        var films: [String: DeviceFile] = [:]
        for f in files where isFilm(f) { films[stem(f)] = f }
        var out: [RollItem] = []
        for f in files where !isFilm(f) { out.append(RollItem(file: f, movie: films.removeValue(forKey: stem(f)))) }
        out += films.values.map { RollItem(file: $0, movie: nil) }
        return out.sorted { ($0.file.modified, $0.file.path) > ($1.file.modified, $1.file.path) }
    }
}

public protocol Device: DeviceFiles {
    /// Reports the camera roll folder by folder, newest first. Files in `known` aren't looked up again.
    func photos(known: [String: DeviceFile], found: ([DeviceFile]) -> Bool) throws
    /// Saves a small ready-made picture, if the device has one.
    func thumbnail(_ path: String, to: URL) -> Bool
    func info() throws -> DeviceInfo
    /// Measuring sizes makes iOS walk every app, which takes many seconds over Wi-Fi.
    func apps(withSizes: Bool) throws -> [DeviceApp]
    func icon(_ app: String) -> Data?
    /// The current wallpaper as picture data.
    func wallpaper(lockScreen: Bool) throws -> Data
    func homeLayout() throws -> HomeLayout
    func install(_ ipa: URL, status: @escaping (Int) -> Void) throws
    func uninstall(_ app: String) throws
    func appFiles(_ app: String) throws -> DeviceFiles
    func crashReports() throws -> DeviceFiles
    func setName(_ name: String) throws
    func setWiFi(_ on: Bool) throws
    func power(_ action: PowerAction) throws
    func screenshot() throws -> Data
    /// Streams the system log until `isCancelled` returns true.
    func console(_ line: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) throws
}

extension Device {
    /// Reads the synced music library. Streaming-only songs have no file and are left out.
    public func songs() throws -> [Song] {
        let folder = BackupReader.workRoot.appending(path: "music-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = "/iTunes_Control/iTunes/MediaLibrary.sqlitedb", local = folder.appending(path: "library.db")
        guard let files = try? list("/iTunes_Control/iTunes"), files.contains(where: { $0.path == base }) else { return [] }
        try download(base, to: local) { _ in !Task.isCancelled }
        try? download(base + "-wal", to: URL(fileURLWithPath: local.path + "-wal")) { _ in !Task.isCancelled }
        return try MusicLibrary.songs(Database(url: local))
    }
}

public enum MusicLibrary {
    public static func songs(_ db: Database) throws -> [Song] {
        try db.rows("""
        SELECT i.item_pid, e.title, a.item_artist, b.album, l.path, e.location, e.total_time_ms, e.file_size FROM item i
        JOIN item_extra e ON e.item_pid = i.item_pid JOIN base_location l ON l.base_location_id = i.base_location_id
        LEFT JOIN item_artist a ON a.item_artist_pid = i.item_artist_pid LEFT JOIN album b ON b.album_pid = i.album_pid
        WHERE COALESCE(e.location, '') <> '' AND COALESCE(l.path, '') <> '' ORDER BY a.item_artist COLLATE NOCASE, b.album COLLATE NOCASE, e.title
        """) { r in
            Song(id: r.int(0), title: r.text(1) ?? "Untitled", artist: r.text(2) ?? "", album: r.text(3) ?? "", path: "/" + (r.text(4) ?? "") + "/" + (r.text(5) ?? ""), seconds: r.double(6) / 1000, bytes: r.int(7))
        }
    }
}

/// Presents a backup as a folder tree: the top level lists domains, everything below is the real path.
public final class BackupFiles: DeviceFiles, @unchecked Sendable {
    let reader: BackupReader
    public init(_ reader: BackupReader) { self.reader = reader }

    public static func path(_ f: BackupFile) -> String { "/" + f.domain + (f.path.isEmpty ? "" : "/" + f.path) }
    private func split(_ path: String) -> (String, String) {
        let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }
    private func item(_ f: BackupFile) -> DeviceFile { DeviceFile(path: Self.path(f), isDirectory: f.isDirectory, size: f.size, modified: f.modified) }

    public func list(_ path: String) throws -> [DeviceFile] {
        let (domain, rest) = split(path)
        if domain.isEmpty { return reader.domains().filter { $0.count > 0 }.map { DeviceFile(path: "/" + $0.name, isDirectory: true, size: 0, modified: .distantPast) } }
        return reader.children(domain: domain, path: rest).map(item)
    }
    public func search(_ text: String) -> [DeviceFile] { reader.search(text).map(item) }
    public func open(_ path: String) throws -> URL {
        let (domain, rest) = split(path)
        guard let f = reader.file(domain: domain, path: rest) else { throw DeviceError("That file isn’t in the backup.") }
        return try reader.open(f)
    }
    public func download(_ path: String, to: URL, progress: Progress) throws {
        let (domain, rest) = split(path)
        guard let f = reader.file(domain: domain, path: rest) else { throw DeviceError("That file isn’t in the backup.") }
        try reader.extract(f, to: to)
        guard progress(f.size) else { throw CancellationError() }
    }
    private func readOnly() -> DeviceError { DeviceError("Backups are read-only.") }
    public func upload(_ source: URL, to path: String, progress: Progress) throws { throw readOnly() }
    public func delete(_ path: String) throws { throw readOnly() }
    public func makeFolder(_ path: String) throws { throw readOnly() }
    public func rename(_ path: String, to: String) throws { throw readOnly() }
}
