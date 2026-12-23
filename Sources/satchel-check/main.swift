import Foundation
import SatchelCore
import SatchelDevice
import AVFoundation
import ImageIO

func blocking<T>(_ body: @escaping () async throws -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<T, Error>!
    Task.detached { do { result = .success(try await body()) } catch { result = .failure(error) }; done.signal() }
    done.wait()
    return try result.get()
}

// Usage: satchel-check [plain|encrypted|formats|speed|device] — no argument runs every group.
setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0, passed = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { passed += 1 } else { failures += 1; print("  FAIL \(what) (line \(line))") }
}
func timed<T>(_ what: String, limit: Double, _ body: () throws -> T) rethrows -> T {
    // Best of three: other work on the Mac can only ever make a run slower.
    var d = Double.infinity, v: T!
    for _ in 0..<3 {
        let t = ContinuousClock.now
        v = try body()
        d = min(d, (ContinuousClock.now - t) / .milliseconds(1))
        if d < limit / 3 { break }
    }
    print("  \(what): \(String(format: "%.1f", d)) ms")
    check(d < limit, "\(what) under \(limit) ms")
    return v
}
let tmp = FileManager.default.temporaryDirectory.appending(path: "satchel-check-\(getpid())")
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func contents(_ r: BackupReader) throws {
    let book = ContactBook(r.contacts())
    check(book.contacts.count == 8, "contacts")
    check(book.name("+46705550142") == "Mara Lindqvist", "number matches regardless of spacing")
    check(book.contacts.first { $0.first == "Ines" }?.addresses.first?.value == "12 Rua das Flores, Porto, Portugal", "address")
    let chats = r.conversations(.messages, book: book)
    check(chats.count == 5, "conversations")
    let mara = chats.first { $0.title == "Mara Lindqvist" }!
    check(mara.count == 7 && mara.preview == "Perfect, sending the files now", "reactions aren’t counted or previewed")
    let thread = r.messages(mara, book: book)
    check(thread.count == 7, "reaction isn’t listed as a message: \(thread.count)")
    check(thread.last?.reactions == ["❤️"], "reaction attached to its target")
    check(thread[2].text.hasPrefix("Blues are a touch heavy"), "archived text decoded")
    check(thread.map(\.date) == thread.map(\.date).sorted(), "chronological")
    let page = r.messages(mara, book: book, limit: 3)
    check(page.first.map { r.messages(mara, book: book, before: $0.date, limit: 100).last!.date < $0.date } == true, "paging doesn’t overlap")
    check(r.messages(mara, book: book, before: thread.last!.date.addingTimeInterval(0.5), limit: 1)[0].reactions == ["❤️"], "a later reaction reaches an earlier page")
    check(r.usage().allSatisfy { $0.1 > 0 }, "storage by kind")
    let ines = r.messages(chats.first { $0.title == "Ines Duarte" }!, book: book)
    let a = ines.first!.attachments.first!
    check(a.isImage && r.file(domain: a.domain, path: a.path).flatMap { try? Data(contentsOf: r.open($0)) }?.prefix(2) == Data([0xFF, 0xD8]), "attachment opens as JPEG")
    check(chats.first { $0.title == "Lake weekend" }?.isGroup == true, "group chat")
    let wa = r.conversations(.whatsapp, book: book)
    check(wa.count == 3 && wa.contains { $0.isArchived } && wa[0].picture.flatMap { r.file(domain: $0.domain, path: $0.path) } != nil, "WhatsApp chats, archive and pictures")
    let plot = r.messages(wa.first { $0.title == "Allotment 14" }!, book: book)
    check(plot.count == 7 && plot[1].text == "Plan for the new beds" && plot[2].extra == .voice(seconds: 3) && plot[3].isStarred && plot[3].sender == "Bram" && plot[3].attachments[0].name == "Watering rota.pdf" && plot[5].extra == .deleted, "WhatsApp message kinds")
    if case .location(let lat, _, "Seed shop") = plot[4].extra { check(lat == 41.1496, "location") } else { check(false, "location") }
    check(r.messages(wa.first { $0.title == "Allotment 14" }!, book: book, after: plot[2].date).first?.id == plot[2].id && r.messages(mara, book: book, after: thread[3].date).first?.id == thread[3].id, "opening at a message")
    check(plot[1].sender == "Ines Duarte" && r.file(domain: plot[1].attachments[0].domain, path: plot[1].attachments[0].path) != nil, "WhatsApp sender and media")
    check(r.searchMessages("GORGEOUS", in: chats, book: book).count == 1, "message search")
    check(r.searchMessages("görgeous", in: chats, book: book).count == 1, "message search ignores accents")
    check(r.searchMessages("gorgeousx", in: chats, book: book).isEmpty, "message search needs the whole text")
    let calls = r.calls(book: book)
    check(calls.count == 24 && calls.contains { $0.direction == .missed } && calls.contains { $0.kind == "FaceTime Video" } && calls[0].name == "Mara Lindqvist", "calls")
    check(r.voicemails(book: book).allSatisfy { $0.file != nil } && r.voicemails(book: book).count == 3, "voicemail")
    check(r.recordings().count == 3 && r.recordings().allSatisfy { $0.file != nil }, "voice memos")
    let notes = r.notes()
    check(notes.count == 4 && notes[0].body.contains("cone 6") && notes[0].folder == "Workshop" && notes.contains { $0.isLocked }, "notes")
    check(r.history().count == 6 && r.bookmarks().count == 2 && r.events().count == 4, "Safari and Calendar")
    let photos = r.photos()
    check(photos.count == 36 && photos.filter(\.isFavorite).count == 5 && photos[0].date > photos[1].date, "photos")
    check(r.apps().first { $0.id == "com.example.sketchpad" }!.bytes > 910_000, "app sizes")
    check(r.children(domain: "CameraRollDomain", path: "").map(\.name) == ["Media"], "implicit folders")
    check(r.children(domain: "CameraRollDomain", path: "Media/DCIM/100APPLE").count == 36, "folder listing")
    check(r.search("100APPLE/IMG_12").count == 36 && r.search("%").isEmpty, "file search escapes wildcards")
}

let groups: [(String, () throws -> Void)] = [
    ("plain", {
        let folder = try SampleBackup.create(in: tmp)
        let backup = Backup(url: folder)!
        check(backup.modelName == "iPhone 16 Pro" && !backup.isEncrypted, "description")
        let before = try Data(contentsOf: folder.appending(path: "Manifest.db"))
        try contents(BackupReader(backup))
        check(try Data(contentsOf: folder.appending(path: "Manifest.db")) == before, "browsing never changes the backup")
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }, "no leftovers in the backup")
        let snap = try BackupLibrary.snapshot(udid: SampleBackup.udid, in: tmp)
        try Data("changed".utf8).write(to: folder.appending(path: "Info.plist"))
        let all = try BackupLibrary.scan(tmp)
        check(all.count == 2 && all.contains { $0.isSnapshot && $0.deviceName == "Sample iPhone" }, "snapshot survives changes to the backup")
        try contents(BackupReader(Backup(url: snap)!))
    }),
    ("encrypted", {
        let backup = Backup(url: try SampleBackup.create(in: tmp, password: "correct horse"))!
        check(backup.isEncrypted, "flagged as encrypted")
        do { _ = try BackupReader(backup, password: "wrong"); check(false, "wrong password refused") }
        catch BackupCryptoError.wrongPassword { check(true, "") }
        try contents(BackupReader(backup, password: "correct horse"))
        check((try? FileManager.default.contentsOfDirectory(atPath: BackupReader.workRoot.path))?.isEmpty ?? true, "decrypted copies are removed on close")
    }),
    ("formats", {
        let csv = String(decoding: Export.csv(["a"], [["x,\"y\"\nz"]]), as: UTF8.self)
        check(csv.contains("\"x,\"\"y\"\"\nz\""), "CSV quoting")
        for bad in ["../../etc/passwd", "..", "", "a/b", "."] { check(!SafeName.clean(bad).contains("/") && !["..", ".", ""].contains(SafeName.clean(bad)), "unsafe name \(bad)") }
        let r = try BackupReader(Backup(url: SampleBackup.create(in: tmp))!)
        let book = ContactBook(r.contacts())
        let c = r.conversations(.messages, book: book)[0], m = r.messages(c, book: book)
        for f in ChatFormat.allCases { check(Export.conversation(c, m, as: f).count > 200, f.rawValue) }
        check(Export.conversation(c, m, as: .pdf).prefix(5) == Data("%PDF-".utf8), "PDF header")
        let evil = Message(id: 1, date: .now, text: "<script>x</script>", fromMe: false, sender: "<b>", service: "")
        check(!String(decoding: Export.conversation(c, [evil], as: .html), as: UTF8.self).contains("<script>"), "HTML is escaped")
        check(String(decoding: Export.vcard(book.contacts), as: UTF8.self).components(separatedBy: "BEGIN:VCARD").count == 9, "vCard")
        check(String(decoding: Export.ics(r.events()), as: UTF8.self).contains("DTSTART;VALUE=DATE:"), "all-day event")
        check(BackupReader.typedStreamText(Data("NSString".utf8) + Data([1, 0x2B, 0x81, 0xFF, 0xFF, 65])) == nil, "truncated archive")
        check((try? Keybag(Data("UUID".utf8) + Data([0xFF, 0xFF, 0xFF, 0xFF]))) == nil, "damaged keybag")
        check(BackupProgress.percent("[=====      ]  42% Finished") == 42 && BackupProgress.percent("Receiving files") == nil, "progress parsing")
    }),
    ("tools", {
        let password = "correct horse"
        for secret in [nil, password] {
            let backup = Backup(url: try SampleBackup.create(in: tmp, password: secret))!, r = try BackupReader(backup, password: secret)
            let whole = try r.check()
            check(whole.isGood && whole.databases >= 5 && whole.files > 50, "sound backup passes: \(whole.databases) databases, \(whole.problems)")
            do {
                let b = Backup(url: try SampleBackup.create(in: tmp.appending(path: "broken-\(secret ?? "plain")"), password: secret))!, x = try BackupReader(b, password: secret)
                func at(_ f: BackupFile) -> URL { b.url.appending(path: String(f.id.prefix(2))).appending(path: f.id) }
                let gone = try x.largest(2)[0], cut = try x.largest(2)[1], sms = x.file(domain: "HomeDomain", path: "Library/SMS/sms.db")!
                try FileManager.default.removeItem(at: at(gone))
                try Data(contentsOf: at(cut)).prefix(Int(cut.size) - 40).write(to: at(cut))
                // Same length, ruined contents.
                try Data(repeating: 0x5A, count: Data(contentsOf: at(sms)).count).write(to: at(sms))
                let c = try BackupReader(b, password: secret).check()
                check(Set(c.problems.map { $0.kind.rawValue + $0.path }) == ["Missing" + gone.path, "Incomplete" + cut.path, "Unreadable" + sms.path], "damage found: \(c.problems)")
                try PropertyListSerialization.data(fromPropertyList: ["SnapshotState": "uploading"], format: .binary, options: 0).write(to: b.url.appending(path: "Status.plist"))
                check(try !BackupReader(b, password: secret).check().isFinished, "interrupted backup noticed")
            }
            check(try r.largest(3).map(\.size) == r.largest(500).prefix(3).map(\.size) && r.largest(1)[0].size == 910_000, "largest files")
            // Single app: only its files survive, and the result opens with the same password.
            let part = try AppRestore.prepare("com.example.sketchpad", from: r, in: tmp.appending(path: "part"))
            let small = try BackupReader(Backup(url: part)!, password: secret)
            check(Set(small.domains().map(\.name)) == ["AppDomain-com.example.sketchpad", "AppDomainGroup-group.com.example.sketchpad"], "only that app: \(small.domains())")
            let f = small.files(domain: "AppDomain-com.example.sketchpad", under: "Documents")[0]
            check(try Data(contentsOf: small.open(f)).count == 910_000, "app data readable")
            check(small.backup.apps == ["com.example.sketchpad"], "other apps removed from the description")
            check(AppRestore.domains("net.whatsapp.WhatsApp", in: r) == ["AppDomainGroup-group.net.whatsapp.WhatsApp.shared"], "shared container found")
            let same = try BackupCompare.run(r, r)
            check(same.isEmpty, "a backup equals itself")
            let diff = try BackupCompare.run(small, r)
            let expected = try r.largest(9999).count - small.largest(9999).count
            check(diff.allSatisfy { $0.kind == .added } && diff.count == expected, "comparison: \(diff.count) of \(expected)")
            // Spyware: nothing in a clean backup, a hit for each kind that is planted in the list.
            var list = Indicators()
            list.add(stix: Data(#"{"objects":[{"type":"indicator","pattern":"[domain-name:value='evil.test']"},{"type":"indicator","pattern":"[process:name = 'bh']"}]}"#.utf8), source: "t")
            check(list.count == 2 && SpywareScan.run(r, list) { _ in }.isEmpty, "clean backup")
            list.add(stix: Data(#"{"objects":[{"type":"indicator","pattern":"[domain-name:value='Example.com']"},{"type":"indicator","pattern":"[process:name='mediaserverd']"},{"type":"indicator","pattern":"[app:id='com.example.podcasts']"},{"type":"indicator","pattern":"[file:name='rota.pdf']"}]}"#.utf8), source: "t")
            let kinds = Set(SpywareScan.run(r, list) { _ in }.map(\.kind))
            check(kinds == ["Website", "Process", "App", "File"], "planted indicators: \(kinds)")
            let book = ContactBook(r.contacts()), c = r.conversations(.whatsapp, book: book)[0]
            let folder = try Export.withMedia(c, r.messages(c, book: book), from: r, into: tmp) { _ in true }
            check(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Media").path).count == 3 && String(contentsOf: folder.appending(path: "Conversation.html"), encoding: .utf8).contains("<audio"), "export with media")
            try FileManager.default.removeItem(at: folder)
        }
        check(!Indicators.host("notevil.test", matches: "evil.test") && Indicators.host("a.evil.test", matches: "evil.test"), "domains match on label borders")
    }),
    ("schedule", {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        func at(_ s: String) -> Date { let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)! }
        var s = BackupSchedule(kind: .daily, minutes: 20 * 60, weekday: 1, since: at("2026-12-20 12:00"))
        func due(_ now: String, _ last: String? = nil, _ a: BackupSchedule.Attempts? = nil) -> Date? { s.due(at(now), lastBackup: last.map(at), attempts: a, calendar: cal) }
        check(due("2026-12-20 13:00") == nil, "switching it on doesn't start a backup")
        check(due("2026-12-20 19:59") == nil && due("2026-12-20 20:00") == at("2026-12-20 20:00"), "starts on time")
        check(due("2026-12-21 09:00") == at("2026-12-20 20:00"), "a missed time is made up for")
        check(due("2026-12-21 09:00", "2026-12-20 20:04") == nil && due("2026-12-21 20:00", "2026-12-20 20:04") != nil, "once per slot")
        let slot = at("2026-12-20 20:00")
        check(due("2026-12-20 20:30", nil, .init(slot: slot, count: 1, last: slot)) == nil && due("2026-12-20 21:01", nil, .init(slot: slot, count: 1, last: slot)) != nil, "waits an hour before trying again")
        check(due("2026-12-20 23:30", nil, .init(slot: slot, count: 3, last: slot)) == nil && due("2026-12-21 20:00", nil, .init(slot: slot, count: 3, last: slot)) != nil, "gives up until the next slot")
        s.kind = .weekly; s.weekday = 4
        check(s.next(after: at("2026-12-23 20:01"), calendar: cal) == at("2026-12-30 20:00") && s.next(after: at("2026-12-23 10:00"), calendar: cal) == at("2026-12-23 20:00"), "weekly on Wednesday")
        s.kind = .daily; s.minutes = 3 * 60 + 30; s.since = at("2027-03-01 00:00")
        check(due("2027-03-28 12:00", "2027-03-27 03:35").map { cal.isDate($0, inSameDayAs: at("2027-03-28 12:00")) } == true, "a time skipped by the clock change still counts")
        s.kind = .off
        check(due("2026-12-21 20:00") == nil && s.next(after: .now) == nil, "off means off")
    }),
    ("search", {
        let r = try BackupReader(Backup(url: try SampleBackup.create(in: tmp))!)
        let all = try r.manifest.rows("SELECT relativePath FROM Files WHERE flags = 1") { $0.text(0) }
        check(r.search("SMS.db").count >= 1 && r.search("sms.db").map(\.id) == r.search("ŠMS.dB").map(\.id), "file search ignores case and accents")
        check(r.search("%").count == all.filter { $0.contains("%") }.count, "percent sign is taken literally")
        check(try r.manifest.rows("SELECT folded('S\u{102}RB\u{102}TORI \u{219}i')") { $0.text(0) } == ["sarbatori si"], "folding")
    }),
    ("media", {
        let wav = tmp.appending(path: "tone.wav"), m4r = tmp.appending(path: "tone.m4r"), heic = tmp.appending(path: "a.heic"), jpg = tmp.appending(path: "a.jpg")
        try SampleBackup.tone(seconds: 5, frequency: 440).write(to: wav)
        try blocking { try await Ringtone.make(from: wav, start: 1, length: 3, to: m4r) }
        check(abs(try AVAudioPlayer(contentsOf: m4r).duration - 3) < 0.2, "ringtone length")
        let s = CGImageSourceCreateWithData(SampleBackup.picture(3) as CFData, nil)!, d = CGImageDestinationCreateWithURL(heic as CFURL, "public.heic" as CFString, 1, nil)!
        CGImageDestinationAddImageFromSource(d, s, 0, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"]] as CFDictionary)
        check(CGImageDestinationFinalize(d), "HEIC written")
        try Pictures.jpeg(from: heic, to: jpg, date: .now)
        let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(jpg as CFURL, nil)!, 0, nil) as! [CFString: Any]
        check((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:01:02 03:04:05" && p[kCGImagePropertyPixelWidth] as? Int == 900, "JPEG keeps size and date taken")
    }),
    // Needs the internet, so it only runs by name.
    ("lists", { let l = try blocking { try await Indicators.download() }; print("  \(l.count) indicators, \(l.sources.count) lists"); check(l.count > 1500 && l.sources.count > 5, "public lists") }),
    ("speed", {
        do {
            // As many files as a well-used phone; they don't exist, so the check's slow path is measured too.
            let u = try SampleBackup.create(in: tmp.appending(path: "many")), db = try Database(url: u.appending(path: "Manifest.db"), writable: true)
            let blob = try db.rows("SELECT file FROM Files WHERE flags = 1 LIMIT 1") { $0.data(0) }[0]
            try db.run("BEGIN")
            for i in 0..<300_000 { try db.run("INSERT INTO Files (fileID, domain, relativePath, flags, file) VALUES (?, 'AppDomain-many', ?, 1, ?)", [String(format: "%040x", i), "Documents/folder \(i % 900)/\(i % 50 == 0 ? "Fi\u{219}ier" : "file") \(i).dat", blob]) }
            try db.run("COMMIT")
            let r = try BackupReader(Backup(url: u)!)
            _ = timed("search 300k file names", limit: 1500) { r.search("fisier 29995") }
            check(r.search("fisier 299950").count == 1, "accented file name found")
            let c = try timed("check 300k files", limit: 15000) { try r.check() }
            check(c.problemCount == 300_000 && c.problems.count == 300, "missing files counted: \(c.problemCount)")
        }
        let backup = Backup(url: try SampleBackup.create(in: tmp, messageCount: 100_000))!
        let r = try timed("open backup", limit: 100) { try BackupReader(backup) }
        let book = ContactBook(r.contacts())
        let chats = timed("conversation list, 100k messages", limit: 500) { r.conversations(.messages, book: book) }
        let big = chats.max { $0.count < $1.count }!
        check(timed("latest 300 messages", limit: 250) { r.messages(big, book: book, limit: 300) }.count == 300, "page size")
        let all = timed("load 100k messages", limit: 3000) { r.messages(big, book: book) }
        check(all.count == 100_000, "all loaded")
        _ = timed("search 100k messages, first time", limit: 3000) { try! BackupReader(backup).searchMessages("harbour", in: chats, book: book) }
        let rare = timed("search again, no match", limit: 50) { r.searchMessages("zzqx", in: chats, book: book) }
        check(rare.isEmpty, "nothing found for nonsense")
        let common = r.searchMessages("e", in: chats, book: book), newest = chats.flatMap { r.messages($0, book: book) }.filter { $0.text.localizedCaseInsensitiveContains("e") }.map(\.date).max()
        check(common.count == 300 && common.first?.1.date == newest, "search shows the newest hits")
        _ = timed("export 100k messages to CSV", limit: 3000) { Export.conversation(big, all, as: .csv) }
    }),
    ("device", { try deviceChecks() }),
    // Not a check: asks connected devices for their pictures and prints only sizes and counts.
    ("probe", { probe() }),
    ("roll-probe", { try rollProbe() }),
    ("photo-probe", { try photoProbe() }),
    // Not a check: a real backup of the connected device, stopped before the disk gets too full.
    ("backup", { try realBackup() }),
    // Not a check: leaves an encrypted sample behind for scripts/crosscheck.py.
    ("write-sample", { try SampleBackup.create(in: URL(fileURLWithPath: CommandLine.arguments[2]), password: "correct horse") }),
]

let wanted = CommandLine.arguments.dropFirst().first
for (name, body) in groups where wanted == name || (wanted == nil && !["write-sample", "probe", "lists", "backup", "photo-probe", "roll-probe"].contains(name)) {
    print(name)
    do { try body() } catch { failures += 1; print("  FAIL threw \(error)") }
}
try? FileManager.default.removeItem(at: tmp)
try? FileManager.default.removeItem(at: BackupReader.workRoot)
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
