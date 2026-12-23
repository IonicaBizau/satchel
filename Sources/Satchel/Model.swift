import SwiftUI
import SatchelCore
import SatchelDevice
import Security
import UserNotifications

enum DeviceSection: String, CaseIterable, Identifiable {
    case overview = "Overview", screen = "Screen", photos = "Photos", messages = "Messages", whatsapp = "WhatsApp", music = "Music", files = "Files", apps = "Apps", crashes = "Crash Reports", console = "Console"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .overview: "iphone"; case .screen: "platter.filled.bottom.iphone"; case .messages: "message"; case .whatsapp: "bubble.left.and.bubble.right"; case .music: "music.note"; case .photos: "photo.on.rectangle"; case .files: "folder"; case .apps: "square.grid.2x2"; case .crashes: "waveform.path.ecg"; case .console: "terminal" }
    }
}

enum BackupSection: String, CaseIterable, Identifiable {
    case overview = "Overview", search = "Search", photos = "Photos", messages = "Messages", whatsapp = "WhatsApp", business = "WhatsApp Business", contacts = "Contacts", calls = "Calls", voicemail = "Voicemail"
    case memos = "Voice Memos", notes = "Notes", safari = "Safari", calendar = "Calendar", apps = "Apps", files = "Files"
    case largest = "Largest Files", compare = "Compare", check = "Check Backup", spyware = "Spyware Check"
    var id: String { rawValue }
    static let data = allCases.filter { ![.overview, .search, .largest, .compare, .check, .spyware].contains($0) }
    static let tools: [BackupSection] = [.check, .largest, .compare, .spyware]
    var symbol: String {
        switch self {
        case .overview: "archivebox"; case .photos: "photo.on.rectangle"; case .messages: "message"; case .whatsapp: "bubble.left.and.bubble.right"; case .search: "magnifyingglass"; case .business: "storefront"; case .largest: "chart.bar.doc.horizontal"; case .check: "checkmark.seal"; case .compare: "arrow.left.arrow.right"; case .spyware: "checkmark.shield"; case .contacts: "person.crop.circle"
        case .calls: "phone"; case .voicemail: "recordingtape"; case .memos: "waveform"; case .notes: "note.text"; case .safari: "safari"; case .calendar: "calendar"; case .apps: "square.grid.2x2"; case .files: "folder"
        }
    }
    var color: Color {
        switch self {
        case .search, .check, .largest, .compare, .spyware, .overview, .files: Color(red: 0.36, green: 0.44, blue: 0.52); case .photos: Color(red: 0.80, green: 0.36, blue: 0.42); case .messages: Color(red: 0.20, green: 0.58, blue: 0.40)
        case .whatsapp, .business: Color(red: 0.10, green: 0.50, blue: 0.46); case .contacts: Color(red: 0.62, green: 0.46, blue: 0.32); case .calls: Color(red: 0.26, green: 0.62, blue: 0.32)
        case .voicemail: Color(red: 0.44, green: 0.40, blue: 0.70); case .memos: Color(red: 0.76, green: 0.28, blue: 0.26); case .notes: Color(red: 0.82, green: 0.60, blue: 0.14)
        case .safari: Color(red: 0.18, green: 0.48, blue: 0.78); case .calendar: Color(red: 0.82, green: 0.42, blue: 0.20); case .apps: Color(red: 0.30, green: 0.40, blue: 0.72)
        }
    }
}

enum Place: Hashable { case library, device(String, DeviceSection), backup(String, BackupSection) }

/// Runs blocking work off the main thread.
func offMain<T>(_ priority: TaskPriority = .userInitiated, _ body: @escaping () throws -> T) async throws -> T {
    let t = Task.detached(priority: priority) { try body() }
    return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
}

/// An opened backup plus everything already parsed from it.
@MainActor @Observable final class BackupSession {
    let backup: Backup
    let reader: BackupReader
    let files: BackupFiles
    private(set) var counts: [BackupSection: Int] = [:]
    @ObservationIgnored private var cache: [String: Task<Any, Never>] = [:]

    let password: String?

    init(_ reader: BackupReader, password: String?) { self.password = password; self.reader = reader; backup = reader.backup; files = BackupFiles(reader) }

    /// Each kind of data is parsed once, however many views ask for it.
    func load<T>(_ key: String, _ body: @escaping (BackupReader) -> T) async -> T {
        if let t = cache[key] { return await t.value as! T }
        let r = reader
        let t = Task.detached(priority: .userInitiated) { body(r) as Any }
        cache[key] = t
        return await t.value as! T
    }
    func book() async -> ContactBook { await load("book") { ContactBook($0.contacts()) } }
    func chats(_ s: Chat) async -> [Conversation] { let b = await book(); return await load("chats-" + s.rawValue) { $0.conversations(s, book: b) } }
    func photos() async -> [Photo] { await load("photos") { $0.photos() } }
    func calls() async -> [Call] { let b = await book(); return await load("calls") { $0.calls(book: b) } }
    func voicemails() async -> [Voicemail] { let b = await book(); return await load("voicemail") { $0.voicemails(book: b) } }
    func memos() async -> [Recording] { await load("memos") { $0.recordings() } }
    func notes() async -> [Note] { await load("notes") { $0.notes() } }
    func history() async -> [Visit] { await load("history") { $0.history() } }
    func bookmarks() async -> [Bookmark] { await load("bookmarks") { $0.bookmarks() } }
    func events() async -> [CalendarEvent] { await load("events") { $0.events() } }
    func apps() async -> [BackupApp] { await load("apps") { $0.apps() } }

    func count() async {
        guard counts.isEmpty else { return }
        async let c = book().contacts.count, p = photos().count, m = chats(.messages).reduce(0) { $0 + $1.count }, w = chats(.whatsapp).reduce(0) { $0 + $1.count }
        async let u = chats(.business).reduce(0) { $0 + $1.count }
        async let k = calls().count, v = voicemails().count, r = memos().count, n = notes().count, h = history().count, e = events().count, a = apps().count
        async let f = load("files") { $0.domains().reduce(0) { $0 + $1.count } }
        counts = await [.contacts: c, .photos: p, .messages: m, .whatsapp: w, .business: u, .calls: k, .voicemail: v, .memos: r, .notes: n, .safari: h, .calendar: e, .apps: a, .files: f]
    }
}

struct Transfer: Identifiable {
    enum State { case running, done(URL?), failed(String) }
    let id = UUID()
    var title: String, detail = "", fraction: Double?
    var state = State.running
    var task: Task<Void, Never>?
}

struct BackupJob {
    enum Phase: Equatable { case working, passcode }
    var title: String, percent: Double = 0, phase = Phase.working
    let tool: BackupTool
    var started = Date.now
    /// Rough, and only once enough has happened to extrapolate from.
    var remaining: String {
        guard percent >= 4, percent < 100 else { return "" }
        let left = -started.timeIntervalSinceNow / percent * (100 - percent)
        return left < 60 ? ", less than a minute left" : ", about \(Duration.seconds(left).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2))) left"
    }
}

@MainActor @Observable final class AppModel {
    var place: Place? = .library
    var backups: [Backup] = []
    var needsDiskAccess = false
    var refs: [DeviceRef] = []
    var infos: [String: DeviceInfo] = [:]
    var deviceErrors: [String: String] = [:]
    var devices: [String: any Device] = [:]
    var sessions: [String: BackupSession] = [:]
    var jobs: [String: BackupJob] = [:]
    var transfers: [Transfer] = []
    var error: String?
    var ringtone: RingtoneSource?
    var photoIndex: [String: [PhotoItem]] = [:]
    /// Text to put into the search field of the section opened next.
    var pendingSearch = ""
    /// Message the chat view should open at.
    @ObservationIgnored var pendingMessage: (chat: String, message: Message)?
    var checks: [String: BackupCheck] = Launch.isCapturing ? [:] : CheckStore.load()
    var sizes: [String: Int64] = [:]
    /// Home and lock screen pictures, kept on disk so backups show them when the device is away.
    var wallpapers: [String: NSImage] = [:]
    /// How the last scheduled backup went, when it didn’t work.
    var scheduleNote = ""
    @ObservationIgnored var attempts: [String: BackupSchedule.Attempts] = [:]
    @ObservationIgnored private var samples: [Backup] = []
    @ObservationIgnored private var autoTried: Set<String> = []

    var backupFolder: URL {
        UserDefaults.standard.string(forKey: "backupFolder").map { URL(fileURLWithPath: $0) } ?? BackupLibrary.defaultFolder
    }

    func start() async {
        BackupReader.purgeStaleWork()
        if !Launch.isCapturing { loadSavedWallpapers() }
        await refreshBackups()
        if Launch.isCapturing { return }
        for await list in DeviceMonitor.changes() { await update(list) }
    }

    // MARK: Devices

    private func update(_ list: [DeviceRef]) async {
        let sample = refs.filter { $0 == SampleDevice.ref }
        let gone = Set(refs.map(\.udid)).subtracting((list + sample).map(\.udid))
        for id in gone {
            devices[id] = nil; infos[id] = nil; photoIndex[id] = nil; deviceErrors[id] = nil
            if case .device(id, _) = place { place = .library }
        }
        refs = list + sample
        for r in list where infos[r.udid] == nil { await connect(r) }
    }

    func connect(_ ref: DeviceRef) async {
        deviceErrors[ref.udid] = nil
        do {
            let device: any Device
            if let d = devices[ref.udid] { device = d } else { device = try await offMain { try LiveDevice(ref) } }
            devices[ref.udid] = device
            infos[ref.udid] = try await offMain { try device.info() }
            if place == .library && backups.isEmpty { place = .device(ref.udid, .overview) }
            autoBackup(ref)
            await loadWallpapers(ref.udid, device)
        } catch { deviceErrors[ref.udid] = error.localizedDescription }
    }

    private static let wallpaperFolder = URL.homeDirectory.appending(path: "Library/Application Support/Satchel/Wallpapers")
    func wallpaper(_ udid: String, lock: Bool = false) -> NSImage? { wallpapers[udid + (lock ? "-lock" : "-home")] }

    private func loadSavedWallpapers() {
        for f in (try? FileManager.default.contentsOfDirectory(at: Self.wallpaperFolder, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "jpg" {
            wallpapers[f.deletingPathExtension().lastPathComponent] = NSImage(contentsOf: f)
        }
    }
    func loadWallpapers(_ udid: String, _ device: any Device) async {
        let sample = udid == SampleDevice.ref.udid
        for lock in [false, true] {
            let key = udid + (lock ? "-lock" : "-home")
            let jpeg = try? await offMain { () -> Data? in
                guard let small = Thumbnails.shrink(try device.wallpaper(lockScreen: lock), 1100) else { return nil }
                return NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            }
            guard let data = jpeg ?? nil else { continue }
            wallpapers[key] = NSImage(data: data)
            if !sample {
                try? FileManager.default.createDirectory(at: Self.wallpaperFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? data.write(to: Self.wallpaperFolder.appending(path: key + ".jpg"), options: .atomic)
            }
        }
    }

    func reloadInfo(_ udid: String) async {
        guard let d = devices[udid] else { return }
        do { infos[udid] = try await offMain { try d.info() } } catch { self.error = error.localizedDescription }
    }

    private func autoBackup(_ ref: DeviceRef) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "autoBackup"), !autoTried.contains(ref.udid) else { return }
        let days = max(1, d.integer(forKey: "autoBackupDays"))
        let last = backups.first { $0.udid == ref.udid && !$0.isSnapshot }?.date ?? .distantPast
        if Date.now.timeIntervalSince(last) > Double(days) * 86400 { autoTried.insert(ref.udid); backUp(ref.udid, full: false) }
    }

    // MARK: Backups

    func refreshBackups() async {
        let roots = [backupFolder, BackupLibrary.finderFolder]
        let (found, denied) = (try? await offMain { () -> ([Backup], Bool) in
            var all: [Backup] = [], denied = false
            for r in roots { do { all += try BackupLibrary.scan(r) } catch { if r == BackupLibrary.finderFolder { denied = true } } }
            return (all, denied)
        }) ?? ([], false)
        backups = (found + samples).sorted { $0.date > $1.date }
        needsDiskAccess = denied
        let list = backups
        for b in list where sizes[b.id] == nil {
            Task { if let s = try? await offMain(.utility, { b.sizeOnDisk() }) { self.sizes[b.id] = s } }
        }
    }

    func openSample() async {
        do {
            let b = try await offMain { () -> Backup? in Backup(url: try SampleBackup.create(in: BackupReader.workRoot.appending(path: "sample")), isSample: true) }
            guard let b else { return }
            samples = [b]; sessions[b.id] = nil
            let device = try await offMain { SampleDevice() }
            devices[SampleDevice.ref.udid] = device
            infos[SampleDevice.ref.udid] = try device.info()
            if !refs.contains(SampleDevice.ref) { refs.append(SampleDevice.ref) }
            await refreshBackups()
            place = .backup(b.id, .overview)
            await loadWallpapers(SampleDevice.ref.udid, device)
        } catch { self.error = error.localizedDescription }
    }

    func unlock(_ b: Backup, password: String?) async throws {
        guard sessions[b.id] == nil else { return }
        sessions[b.id] = BackupSession(try await offMain { try BackupReader(b, password: password) }, password: password)
    }

    func moveToTrash(_ b: Backup) {
        sessions[b.id] = nil
        do {
            // A snapshot sits alone in its dated folder.
            try FileManager.default.trashItem(at: b.isSnapshot ? b.url.deletingLastPathComponent() : b.url, resultingItemURL: nil)
            samples.removeAll { $0.id == b.id }; place = .library
        } catch { self.error = error.localizedDescription }
        Task { await refreshBackups() }
    }

    /// The last check, unless the backup changed since.
    func check(_ b: Backup) -> BackupCheck? { checks[b.id].flatMap { $0.backupDate == b.date ? $0 : nil } }
    func remember(_ c: BackupCheck, for b: Backup) {
        checks[b.id] = c
        if !b.isSample && !Launch.isCapturing { CheckStore.save(checks.filter { FileManager.default.fileExists(atPath: $0.key) }) }
    }

    /// Checks a backup that was just made. Returns what to tell the user.
    private func checkFresh(_ udid: String, _ folder: URL) async -> String {
        guard let b = Backup(url: folder.appending(path: udid)) else { return "" }
        let password = b.isEncrypted ? Keychain.password(udid) : nil
        if b.isEncrypted && password == nil { return "It wasn’t checked, because the password isn’t saved in the keychain." }
        do {
            let c = try await offMain(.utility) { try BackupReader(b, password: password).check() }
            remember(c, for: b)
            if c.isGood { return "Checked: \(c.files.formatted()) files, complete and readable." }
            error = "The backup was made, but the check says: \(c.summary.lowercased()). Open Check Backup for details."
            return c.summary + "."
        } catch { return "The check couldn’t run: \(error.localizedDescription)" }
    }

    func snapshot(_ b: Backup) {
        let root = b.url.deletingLastPathComponent()
        Task {
            do { try await offMain { try BackupLibrary.snapshot(udid: b.url.lastPathComponent, in: root) }; await refreshBackups() }
            catch { self.error = error.localizedDescription }
        }
    }

    func backUp(_ udid: String, full: Bool, scheduled: Bool = false) {
        let folder = backupFolder, keep = UserDefaults.standard.bool(forKey: "snapshots")
        let parts = folder.pathComponents
        if parts.count > 2, parts[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) {
            let why = "The backup disk “\(parts[2])” isn’t connected."
            if scheduled { scheduleNote = why; Notice.post("Scheduled backup didn’t run", why) } else { error = why }
            return
        }
        run("Backing up", udid, .backup(full: full), folder, scheduled: scheduled) { [weak self] in
            // Taken afterwards, so every finished backup stays available as it was.
            if keep { do { try await offMain { try BackupLibrary.snapshot(udid: udid, in: folder) } } catch { self?.error = error.localizedDescription } }
            self?.sizes = [:]; self?.sessions = self?.sessions.filter { !$0.key.hasSuffix("/" + udid) } ?? [:]
            await self?.refreshBackups()
            self?.jobs[udid]?.title = "Checking the backup"; self?.jobs[udid]?.percent = 0
            return await self?.checkFresh(udid, folder) ?? ""
        }
    }

    /// How much more room a first backup may need than the disk has; nil when it should fit.
    func missingSpace(_ udid: String) -> Int64? {
        guard let i = infos[udid], !backups.contains(where: { $0.udid == udid && !$0.isSnapshot && !$0.isSample && $0.url.deletingLastPathComponent().path == backupFolder.path }) else { return nil }
        var u = backupFolder
        while !FileManager.default.fileExists(atPath: u.path) && u.path != "/" { u = u.deletingLastPathComponent() }
        guard let free = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return nil }
        let need = (i.dataCapacity > 0 ? i.dataCapacity : i.capacity) - (i.unused > 0 ? min(i.unused, i.free) : i.free)
        return need > free ? need - free : nil
    }

    /// Puts one app's data back without touching anything else.
    func restoreApp(_ app: String, from s: BackupSession, to udid: String) {
        let b = s.backup, reader = s.reader, root = BackupReader.workRoot.appending(path: "restore-\(UUID().uuidString)")
        let password = b.isEncrypted ? s.password : nil
        Task {
            do {
                try await offMain { try AppRestore.prepare(app, from: reader, in: root) }
                run("Restoring app data", udid, .restore(source: b.udid, password: password, settings: false, system: false, removeOthers: false, skipApps: true), root) { "" }
                while jobs[udid] != nil { try await Task.sleep(for: .seconds(1)) }
            } catch { self.error = error.localizedDescription }
            try? FileManager.default.removeItem(at: root)
        }
    }

    func restore(_ b: Backup, to udid: String, password: String?, settings: Bool, system: Bool, removeOthers: Bool) {
        run("Restoring", udid, .restore(source: b.url.lastPathComponent, password: password, settings: settings, system: system, removeOthers: removeOthers, skipApps: false), b.url.deletingLastPathComponent()) { "" }
    }

    func setEncryption(_ udid: String, _ job: BackupTool.Job) {
        run("Changing encryption", udid, job, backupFolder) { [weak self] in await self?.reloadInfo(udid); return "" }
    }

    private func run(_ title: String, _ udid: String, _ job: BackupTool.Job, _ folder: URL, scheduled: Bool = false, then: @escaping @MainActor () async -> String) {
        guard jobs[udid] == nil, let ref = refs.first(where: { $0.udid == udid }) else { return }
        guard ref != SampleDevice.ref else { error = "This is a sample device. Connect an iPhone or iPad to use this."; return }
        let tool = BackupTool()
        Notice.prepare()
        jobs[udid] = BackupJob(title: title, tool: tool)
        // Keeps the Mac from sleeping through a long transfer.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: title)
        Task {
            do {
                try await offMain { try tool.run(job, device: ref, folder: folder) { event in
                    Task { @MainActor in
                        switch event {
                        case .percent(let p): if self.jobs[udid]?.percent == 0 { self.jobs[udid]?.started = .now }; self.jobs[udid]?.percent = p; self.jobs[udid]?.phase = .working
                        case .needsPasscode:
                            guard self.jobs[udid]?.phase != .passcode else { break }
                            self.jobs[udid]?.phase = .passcode
                            Notice.post("Enter the passcode on \(self.infos[udid]?.name ?? "the device")", "iOS needs it to start.")
                            if scheduled {
                                try? await Task.sleep(for: .seconds(600))
                                if let j = self.jobs[udid], j.tool === tool, j.phase == .passcode { self.scheduleNote = "The last backup waited for the passcode"; Task.detached { tool.cancel() } }
                            }
                        case .status: break
                        }
                    }
                } }
                let note = await then()
                if scheduled { self.scheduleNote = "" }
                Notice.post("\(title) finished", [self.infos[udid]?.name ?? "", note].filter { !$0.isEmpty }.joined(separator: ". "))
            } catch is CancellationError {} catch {
                // Nobody may be at the Mac for a scheduled backup, so it doesn’t leave an alert in the way.
                if scheduled { self.scheduleNote = "The last scheduled backup failed" } else { self.error = error.localizedDescription }
                Notice.post("\(title) stopped", error.localizedDescription)
            }
            jobs[udid] = nil
            ProcessInfo.processInfo.endActivity(awake)
        }
    }

    // MARK: Exports

    func transfer(_ title: String, _ work: @escaping (_ report: @escaping (String, Double?) -> Bool) throws -> URL?) {
        var t = Transfer(title: title, fraction: nil)
        let id = t.id
        t.task = Task {
            var state = Transfer.State.done(nil)
            do {
                let url = try await offMain {
                    var last = ContinuousClock.now - .seconds(1)
                    return try work { detail, fraction in
                        // Ten updates a second are plenty; more would only slow the copy down.
                        if ContinuousClock.now - last > .milliseconds(100) {
                            last = .now
                            Task { @MainActor in if let i = self.transfers.firstIndex(where: { $0.id == id }) { self.transfers[i].detail = detail; self.transfers[i].fraction = fraction } }
                        }
                        return !Task.isCancelled
                    }
                }
                state = .done(url)
            } catch is CancellationError { transfers.removeAll { $0.id == id }; return } catch { state = .failed(error.localizedDescription) }
            guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
            transfers[i].state = state
            if case .done = state { try? await Task.sleep(for: .seconds(6)); transfers.removeAll { $0.id == id } }
        }
        transfers.append(t)
    }

    /// Saves files or folders from a device or backup to a folder the user picks.
    func export(_ items: [DeviceFile], from source: any DeviceFiles, jpeg: Bool = false) {
        guard !items.isEmpty, let folder = Panels.folder(prompt: "Export Here") else { return }
        transfer(items.count == 1 ? "Exporting \(items[0].name)" : "Exporting \(items.count) items") { report in
            for (i, f) in items.enumerated() {
                let share = 1 / Double(items.count)
                if jpeg, ["heic", "heif"].contains((f.name as NSString).pathExtension.lowercased()) {
                    let temp = BackupReader.workRoot.appending(path: UUID().uuidString + ".heic")
                    try FileManager.default.createDirectory(at: BackupReader.workRoot, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try source.download(f.path, to: temp) { _ in report(f.name, Double(i) * share) }
                    try Pictures.jpeg(from: temp, to: SafeName.unique((f.name as NSString).deletingPathExtension + ".jpg", in: folder), date: f.modified)
                    continue
                }
                try source.downloadTree(f, into: folder) { n in
                    let inside = f.isDirectory || f.size == 0 ? 0 : min(1, Double(n) / Double(f.size))
                    return report(f.name, (Double(i) + inside) * share)
                }
            }
            return folder
        }
    }

    func save(_ name: String, _ make: @escaping () -> Data) {
        guard let url = Panels.save(name) else { return }
        transfer("Saving \(url.lastPathComponent)") { _ in try make().write(to: url, options: .atomic); return url }
    }
}

@MainActor enum Panels {
    static func folder(prompt: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = prompt
        return p.runModal() == .OK ? p.url : nil
    }
    static func files(_ types: [String]? = nil) -> [URL] {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = types == nil
        if let types { p.allowedContentTypes = types.compactMap { .init(filenameExtension: $0) } }
        return p.runModal() == .OK ? p.urls : []
    }
    static func music() -> [URL] {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.allowedContentTypes = [.audio, .folder]; p.prompt = "Add"
        return p.runModal() == .OK ? p.urls : []
    }
    static func save(_ name: String) -> URL? {
        let p = NSSavePanel()
        p.nameFieldStringValue = SafeName.clean(name); p.canCreateDirectories = true
        return p.runModal() == .OK ? p.url : nil
    }
}

enum Keychain {
    private static func query(_ udid: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "Satchel backup password", kSecAttrAccount: udid] }
    static func password(_ udid: String) -> String? {
        var out: AnyObject?
        guard SecItemCopyMatching(query(udid).merging([kSecReturnData: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func remember(_ password: String, _ udid: String) {
        SecItemDelete(query(udid) as CFDictionary)
        SecItemAdd(query(udid).merging([kSecValueData: Data(password.utf8)]) { $1 } as CFDictionary, nil)
    }
}

/// Tells the user when a long job ends while they're doing something else.
@MainActor enum Notice {
    static func prepare() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    static func post(_ title: String, _ body: String) {
        guard !NSApp.isActive else { return }
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
