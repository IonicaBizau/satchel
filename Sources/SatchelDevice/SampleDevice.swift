import Foundation
import SatchelCore

/// A pretend iPhone backed by a temporary folder, for trying the app without hardware.
public final class SampleDevice: Device, @unchecked Sendable {
    final class Folder: DeviceFiles, @unchecked Sendable {
        let root: URL
        init(_ root: URL) { self.root = root }
        private func url(_ p: String) throws -> URL {
            guard !p.split(separator: "/").contains("..") else { throw DeviceError("Invalid path.") }
            return root.appending(path: p)
        }
        func list(_ path: String) throws -> [DeviceFile] {
            try FileManager.default.contentsOfDirectory(at: url(path), includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]).map {
                let v = try $0.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                return DeviceFile(path: (path.hasSuffix("/") ? path : path + "/") + $0.lastPathComponent, isDirectory: v.isDirectory ?? false, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? .now)
            }.sorted { ($0.isDirectory ? 0 : 1, $0.name.lowercased()) < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
        }
        func download(_ path: String, to: URL, progress: Progress) throws { try FileManager.default.copyItem(at: url(path), to: to); _ = progress(1) }
        func upload(_ source: URL, to path: String, progress: Progress) throws { try FileManager.default.copyItem(at: source, to: url(path)); guard progress(1) else { try? delete(path); throw CancellationError() } }
        func delete(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }
        func makeFolder(_ path: String) throws { try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: false) }
        func rename(_ path: String, to: String) throws { try FileManager.default.moveItem(at: url(path), to: url(to)) }
    }

    public static let ref = DeviceRef(udid: "00008140-SAMPLE0000000001", isWiFi: false)
    private let media: Folder, crashes: Folder, shared: Folder, music: Folder
    private var name = "Sample iPhone", wifi = true
    private var installed: [DeviceApp] = [
        .init(id: "com.example.trailmap", name: "Trail Map", version: "5.2", appBytes: 184_000_000, dataBytes: 921_000_000, sharesFiles: true),
        .init(id: "com.example.sketchpad", name: "Sketchpad", version: "12.0.1", appBytes: 412_000_000, dataBytes: 2_340_000_000, sharesFiles: true),
        .init(id: "com.example.podcasts", name: "Earshot", version: "3.8", appBytes: 96_000_000, dataBytes: 4_120_000_000, sharesFiles: true, playsAudio: true),
        .init(id: "com.example.ledger", name: "Pocket Ledger", version: "2.1", appBytes: 58_000_000, dataBytes: 12_000_000, sharesFiles: false),
        .init(id: "com.example.tides", name: "Tide Table", version: "1.9.4", appBytes: 41_000_000, dataBytes: 6_000_000, sharesFiles: false),
    ]

    public init() {
        let fm = FileManager.default, base = BackupReader.workRoot.appending(path: "device-\(UUID().uuidString)")
        media = Folder(base.appending(path: "media")); crashes = Folder(base.appending(path: "crashes")); shared = Folder(base.appending(path: "shared")); music = Folder(base.appending(path: "music"))
        for d in ["DCIM/100APPLE", "Downloads", "Books", "Recordings"] { try? fm.createDirectory(at: media.root.appending(path: d), withIntermediateDirectories: true) }
        try? fm.createDirectory(at: music.root.appending(path: "Night Garden"), withIntermediateDirectories: true)
        for (i, n) in ["Night Garden/01 Lanterns.wav", "Night Garden/02 Slow River.wav", "Night Garden/03 Paper Moons.wav", "Harbour Lights.wav"].enumerated() { try? SampleBackup.tone(seconds: 2 + Double(i), frequency: 330 + Double(i) * 55).write(to: music.root.appending(path: n)) }
        for f in [crashes, shared] { try? fm.createDirectory(at: f.root, withIntermediateDirectories: true) }
        for i in 0..<18 {
            let u = media.root.appending(path: String(format: "DCIM/100APPLE/IMG_%04d.JPG", 2040 + i))
            try? SampleBackup.picture(60 + i).write(to: u)
            try? fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-Double(i) * 50000)], ofItemAtPath: u.path)
        }
        try? Data("Sample text file\n".utf8).write(to: media.root.appending(path: "Downloads/readme.txt"))
        try? Data("{\"app_name\":\"Sketchpad\",\"bug_type\":\"309\"}\n".utf8).write(to: crashes.root.appending(path: "Sketchpad-sample.ips"))
        try? Data("Shared by a sample app\n".utf8).write(to: shared.root.appending(path: "Export.txt"))
    }
    deinit { try? FileManager.default.removeItem(at: media.root.deletingLastPathComponent()) }

    public func info() throws -> DeviceInfo {
        var i = DeviceInfo()
        i.udid = Self.ref.udid; i.name = name; i.productType = "iPhone17,1"; i.osVersion = "26.1"; i.build = "23B85"; i.serial = "SAMPLE000001"; i.phone = "+44 7700 900100"
        i.imei = "00 000000 000000 0"; i.wifiAddress = "02:00:00:00:00:01"; i.modelNumber = "MYMG3"; i.regionInfo = "ZD/A"
        i.capacity = 256_000_000_000; i.free = 91_400_000_000; i.photos = 74_200_000_000; i.apps = 58_300_000_000
        i.battery = 82; i.isCharging = true; i.cycleCount = 214; i.batteryHealth = 94; i.isSample = true; i.wifiEnabled = wifi
        return i
    }
    public func list(_ path: String) throws -> [DeviceFile] { try media.list(path) }
    public func photos(known: [String: DeviceFile], found: ([DeviceFile]) -> Bool) throws { _ = found(try list("/DCIM/100APPLE").filter { PhotoKinds.contains($0.name) }) }
    public func thumbnail(_ path: String, to: URL) -> Bool { false }
    public func download(_ path: String, to: URL, progress: Progress) throws { try media.download(path, to: to, progress: progress) }
    public func upload(_ source: URL, to path: String, progress: Progress) throws { try media.upload(source, to: path, progress: progress) }
    public func delete(_ path: String) throws { try media.delete(path) }
    public func makeFolder(_ path: String) throws { try media.makeFolder(path) }
    public func rename(_ path: String, to: String) throws { try media.rename(path, to: to) }
    public func apps(withSizes: Bool) throws -> [DeviceApp] { installed }
    public func icon(_ app: String) -> Data? { nil }
    public func wallpaper(lockScreen: Bool) throws -> Data { SampleBackup.picture(lockScreen ? 27 : 33) }
    public func homeLayout() throws -> HomeLayout {
        func app(_ n: String) -> [String: Any] { ["displayName": n, "bundleIdentifier": "com.example." + n.lowercased().filter(\.isLetter)] }
        let names = ["Trail Map", "Sketchpad", "Earshot", "Pocket Ledger", "Tide Table", "Kitchen", "Night Sky", "Transit"]
        return HomeLayout(state: [["Phone", "Mail", "Browser", "Tunes"].map(app),
            [["gridSize": "medium", "elementType": "widget", "displayName": "Weather"]] + names.map(app) + [["displayName": "Travel", "iconLists": [["Maps", "Hotels", "Trains", "Tickets"].map(app)]]],
            ["Reader", "Garden", "Chess"].map(app)])
    }
    public func install(_ ipa: URL, status: @escaping (Int) -> Void) throws { throw DeviceError("The sample device can’t install apps.") }
    public func uninstall(_ app: String) throws { installed.removeAll { $0.id == app } }
    public func appFiles(_ app: String) throws -> DeviceFiles { app == "com.example.podcasts" ? music : shared }
    public func crashReports() throws -> DeviceFiles { crashes }
    public func setName(_ name: String) throws { self.name = name }
    public func setWiFi(_ on: Bool) throws { wifi = on }
    public func power(_ action: PowerAction) throws { throw DeviceError("The sample device has no power button.") }
    public func screenshot() throws -> Data { SampleBackup.picture(6) }
    public func console(_ line: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) throws {
        let lines = ["kernel[0] <Notice>: wake reason: button", "SpringBoard[58] <Notice>: Presenting home screen", "wifid[71] <Error>: Scan request timed out", "backboardd[66] <Notice>: Brightness changed to 0.62", "Sketchpad[912] <Warning>: Low memory, purging tile cache"]
        var n = 0
        while !isCancelled() {
            line("\(Date.now.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())) Sample-iPhone " + lines[n % lines.count]); n += 1
            Thread.sleep(forTimeInterval: 0.12)
        }
    }
}
