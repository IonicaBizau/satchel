import Foundation
import SatchelDevice
import SatchelCore
import ImageIO

func deviceChecks() throws {
    func film(_ n: String, _ t: Double) -> DeviceFile { DeviceFile(path: "/DCIM/100APPLE/" + n, isDirectory: false, size: 1, modified: Date(timeIntervalSince1970: t)) }
    let roll = RollItem.pair([film("IMG_1.HEIC", 1), film("IMG_1.MOV", 1), film("IMG_2.MOV", 3), film("IMG_3.JPG", 2)])
    check(roll.map(\.file.name) == ["IMG_2.MOV", "IMG_3.JPG", "IMG_1.HEIC"] && roll.map { $0.movie?.name } == [nil, nil, "IMG_1.MOV"], "Live Photos are one item")
    let d = SampleDevice()
    let info = try d.info()
    check(info.isSample && info.capacity > info.free, "device info")
    let root = try d.list("/")
    check(root.contains { $0.name == "DCIM" && $0.isDirectory }, "root listing")
    let fm = FileManager.default
    let up = fm.temporaryDirectory.appending(path: "satchel-up-\(getpid()).txt"), down = up.appendingPathExtension("copy")
    defer { try? fm.removeItem(at: up); try? fm.removeItem(at: down) }
    try Data("hello".utf8).write(to: up)
    try d.makeFolder("/Downloads/New"); try d.upload(up, to: "/Downloads/New/a.txt") { _ in true }
    try d.download("/Downloads/New/a.txt", to: down) { _ in true }
    check(try Data(contentsOf: down) == Data("hello".utf8), "round trip")
    try d.rename("/Downloads/New/a.txt", to: "/Downloads/New/b.txt")
    check(try d.list("/Downloads/New").map(\.name) == ["b.txt"], "rename")
    try d.delete("/Downloads/New")
    check(try !d.list("/Downloads").contains { $0.name == "New" }, "delete")
    check((try? d.list("/../../..")) == nil, "sample device can’t leave its folder")
    try musicChecks(d)
    // Talks to the real usbmuxd service; harmless with nothing attached.
    _ = DeviceMonitor.connected()
    check(BackupTool.locate() != nil, "backup tool found")
}

func musicChecks(_ d: SampleDevice) throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: "satchel-music-\(getpid())"), album = root.appending(path: "Album"), disc = album.appending(path: "Disc 2")
    try fm.createDirectory(at: disc, withIntermediateDirectories: true); defer { try? fm.removeItem(at: root) }
    try Data(count: 3_000_000).write(to: album.appending(path: "1.mp3")); try Data(count: 20).write(to: disc.appending(path: "Caf\u{e9}.flac"))
    try Data(count: 5).write(to: album.appending(path: "cover.jpg")); try Data(count: 5).write(to: album.appending(path: "locked.m4p")); try Data(count: 5).write(to: album.appending(path: ".hidden.mp3"))
    let items = PlayerMusic.collect([album, album.appending(path: "1.mp3"), album.appending(path: "cover.jpg")])
    check(items.map(\.path.precomposedStringWithCanonicalMapping) == ["/Album/1.mp3", "/Album/Disc 2/Café.flac", "/1.mp3"], "music found in folders: \(items.map(\.path))")
    let audio: [String: Any] = ["CFBundleDocumentTypes": [["LSItemContentTypes": ["public.mp3"]]], "UIBackgroundModes": ["audio"]]
    check(PlayerMusic.isPlayer("x", audio) && !PlayerMusic.isPlayer("x", audio.merging(["NSCameraUsageDescription": "Film"]) { $1 }) && !PlayerMusic.isPlayer("x", [:]) && PlayerMusic.isPlayer("org.videolan.vlc-ios", [:]), "players told apart from camera apps")
    let player = try d.apps(withSizes: false).first(where: \.playsAudio)!, f = try d.appFiles(player.id), before = try PlayerMusic.list(f).count
    check(try PlayerMusic.send(items, to: f) { _, _ in true } == .init(added: 3, skipped: 0), "songs added")
    check(try PlayerMusic.list(f).count == before + 3 && f.list("/Album").map(\.name) == ["Disc 2", "1.mp3"], "folders kept, nothing left over")
    check(try PlayerMusic.send(items, to: f) { _, _ in true } == .init(added: 0, skipped: 3), "same songs skipped")
    try Data(count: 21).write(to: album.appending(path: "1.mp3"))
    _ = try PlayerMusic.send(PlayerMusic.collect([album.appending(path: "1.mp3")]), to: f) { _, _ in true }
    check(try f.list("/").contains { $0.name == "1 2.mp3" && $0.size == 21 } && f.list("/").contains { $0.name == "1.mp3" && $0.size == 3_000_000 }, "different song keeps both")
    var stopped = false, calls = 0
    try Data(count: 22).write(to: album.appending(path: "new.mp3"))
    do { _ = try PlayerMusic.send(PlayerMusic.collect([album.appending(path: "new.mp3")]), to: f) { _, _ in calls += 1; return calls < 2 } } catch is CancellationError { stopped = true }
    check(try stopped && calls == 2 && !f.list("/").contains { $0.name.contains("new") || $0.name.contains("part") }, "stopping leaves nothing behind")
}

func probe() {
    func show(_ what: String, _ body: () throws -> String) {
        let t = ContinuousClock.now
        let text = (try? body()).map { $0 } ?? { do { return try body() } catch { return "failed: \(error.localizedDescription)" } }()
        print("  \(what): \(text) in \(ContinuousClock.now - t)")
    }
    for ref in DeviceMonitor.connected() {
        guard let d = try? LiveDevice(ref) else { print("  can’t connect"); continue }
        for lock in [false, true] {
            show(lock ? "lock screen" : "home screen") {
                let data = try d.wallpaper(lockScreen: lock)
                guard let s = CGImageSourceCreateWithData(data as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [String: Any] else { return "\(data.count) bytes, not a picture" }
                return "\(p["PixelWidth"] ?? 0)x\(p["PixelHeight"] ?? 0), \(data.count) bytes"
            }
        }
        show("layout") { let l = try d.homeLayout(); return "dock \(l.dock.count), pages \(l.pages.map(\.count))" }
        show("icons on first page and dock") {
            let l = try d.homeLayout(), ids = (l.dock + (l.pages.first ?? [])).compactMap { if case .app(let a) = $0.kind { a } else { nil } }
            let widgets = l.pages.flatMap { $0 }.filter { if case .widget = $0.kind { true } else { false } }.count, folders = l.pages.flatMap { $0 }.filter { if case .folder = $0.kind { true } else { false } }.count
            return "\(ids.filter { d.icon($0) != nil }.count) of \(ids.count), widgets \(widgets), folders \(folders)"
        }
        show("apps that take music") {
            let a = try d.apps(withSizes: false).filter { $0.sharesFiles && !$0.id.hasPrefix("com.apple.") }
            let p = a.filter(\.playsAudio)
            return "\(a.count) share files, players: " + (try p.map { "\($0.name) (\(try PlayerMusic.list(d.appFiles($0.id)).count) songs)" }.joined(separator: ", "))
        }
        show("apps") { "\(try d.apps(withSizes: false).count)" }
        show("root folders") { "\(try d.list("/").count)" }
        show("songs with files") { "\(try d.songs().count)" }
    }
}

func realBackup() throws {
    guard let ref = DeviceMonitor.connected().first else { throw DeviceError("No device.") }
    let folder = BackupLibrary.defaultFolder, tool = BackupTool()
    func free() -> Int64 { ((try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()))?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0 }
    let guardian = DispatchSource.makeTimerSource(queue: .global())
    guardian.schedule(deadline: .now(), repeating: 5)
    guardian.setEventHandler { if free() < 6_000_000_000 { print("  low disk space, stopping"); tool.cancel() } }
    guardian.resume()
    var shown = -1.0
    let start = Date.now
    try tool.run(.backup(full: false), device: ref, folder: folder) { e in
        switch e {
        case .percent(let p): if p >= shown + 5 || (p == 100 && shown < 100) { shown = p; print("  \(Int(p))% after \(Int(-start.timeIntervalSinceNow)) s, \(free() / 1_000_000_000) GB free") }
        case .needsPasscode: print("  waiting for the passcode on the device")
        // Status lines can name files, so only their first word is shown.
        case .status(let s): if s.contains("rror") || s.contains("Successful") || s.contains("Failed") { print("  " + s) }
        }
    }
    print("  finished in \(Int(-start.timeIntervalSinceNow)) s")
}

func photoProbe() throws {
    guard let ref = DeviceMonitor.connected().first else { throw DeviceError("No device.") }
    let d = try LiveDevice(ref), clock = ContinuousClock()
    let folders = try d.list("/DCIM").filter { $0.isDirectory && !$0.name.hasPrefix(".") }
    print("  folders \(folders.count)")
    guard let last = folders.last else { return }
    var files: [DeviceFile] = []
    print("  newest folder listed in \(try clock.measure { files = try d.list(last.path) }), files \(files.count)")
    for f in files.filter({ ["heic", "jpg"].contains(($0.name as NSString).pathExtension.lowercased()) }).suffix(2) {
        let small = (try? d.list("/PhotoData/Thumbnails/V2" + f.path)) ?? []
        print("  ready-made: \(small.map { "\($0.name) \($0.size)" }), original \(f.size) bytes")
        let to = FileManager.default.temporaryDirectory.appending(path: "satchel-probe-\(getpid())")
        if let t = small.first { print("    small in \(try clock.measure { try d.download(t.path, to: to) { _ in true } })") }
        print("    original in \(try clock.measure { try d.download(f.path, to: to) { _ in true } })")
        try FileManager.default.removeItem(at: to)
    }
    let db = try d.list("/PhotoData").filter { $0.name.hasPrefix("Photos.sqlite") }
    print("  library: \(db.map { "\($0.name) \($0.size)" })")
}

/// Times the whole camera roll and a screenful of thumbnails, giving up after 45 seconds. Prints counts only.
func rollProbe() throws {
    guard let ref = DeviceMonitor.connected().first else { throw DeviceError("No device.") }
    let d = try LiveDevice(ref), start = Date.now
    func seconds() -> String { String(format: "%.1f s", -start.timeIntervalSinceNow) }
    var all: [DeviceFile] = [], batches = 0, stopped = false
    do {
        try d.photos(known: [:]) { all += $0; batches += 1; if batches == 1 { print("  first \(all.count) after \(seconds())") }; return -start.timeIntervalSinceNow < 45 }
    } catch is CancellationError { stopped = true }
    print("  \(all.count) photos in \(batches) folders after \(seconds())\(stopped ? ", stopped early" : "")")
    let known = Dictionary(all.map { ($0.path, $0) }) { $1 }, again = Date.now
    var count = 0
    do { try d.photos(known: known) { count += $0.count; return count < all.count } } catch is CancellationError {}
    print("  again with the saved list: \(count) in \(String(format: "%.1f s", -again.timeIntervalSinceNow))")
    let paired = RollItem.pair(all)
    print("  shown as \(paired.count) items, \(paired.filter { $0.movie != nil }.count) of them Live Photos")
    let some = paired.prefix(60).map(\.file), thumbs = Date.now, lock = NSLock()
    nonisolated(unsafe) var good = 0
    DispatchQueue.concurrentPerform(iterations: some.count) { i in
        let to = FileManager.default.temporaryDirectory.appending(path: "satchel-roll-\(getpid())-\(i).jpg")
        defer { try? FileManager.default.removeItem(at: to) }
        if d.thumbnail(some[i].path, to: to) { lock.withLock { good += 1 } }
    }
    let stills = Set(all.filter { !["mov", "mp4", "m4v"].contains(($0.name as NSString).pathExtension.lowercased()) }.map { ($0.path as NSString).deletingPathExtension })
    var missing: [String: Int] = [:]
    for f in some where ((try? d.list("/PhotoData/Thumbnails/V2" + f.path)) ?? []).isEmpty {
        let ext = (f.name as NSString).pathExtension.lowercased(), pair = stills.contains((f.path as NSString).deletingPathExtension)
        missing[ext + (pair && ext == "mov" ? " beside a still" : ""), default: 0] += 1
    }
    print("  without a small picture: \(missing), Live Photo videos in all: \(all.filter { ["mov"].contains(($0.name as NSString).pathExtension.lowercased()) && stills.contains(($0.path as NSString).deletingPathExtension) }.count)")
    print("  thumbnails: \(good) of \(some.count) in \(String(format: "%.1f s", -thumbs.timeIntervalSinceNow))")
}
