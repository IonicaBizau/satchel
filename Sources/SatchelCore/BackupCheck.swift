import Foundation

/// What a look through a finished backup found. Nothing in the backup is changed.
public struct BackupCheck: Codable, Sendable, Equatable {
    public struct Problem: Codable, Sendable, Equatable, Identifiable {
        public enum Kind: String, Codable, Sendable { case missing = "Missing", short = "Incomplete", unreadable = "Unreadable" }
        public var id: String { domain + "/" + path }
        public let kind: Kind
        public let domain, path: String
    }
    public var checked = Date.now
    /// Date of the backup this result belongs to; a newer backup in the same folder needs a new check.
    public var backupDate = Date.distantPast
    public var files = 0, bytes: Int64 = 0
    public var databases = 0
    /// The first few hundred; `problemCount` has the real number.
    public var problems: [Problem] = []
    public var problemCount = 0
    /// iOS marks a backup as finished at the very end.
    public var isFinished = true
    public var isGood: Bool { isFinished && problemCount == 0 }

    public var summary: String {
        if !isFinished { return "This backup was interrupted before it finished" }
        return problemCount == 0 ? "Complete and readable" : problemCount == 1 ? "1 problem found" : "\(problemCount.formatted()) problems found"
    }
}

extension BackupReader {
    /// The databases that hold what people would miss most.
    private static let vital: [(String, String)] = [
        ("HomeDomain", "Library/SMS/sms.db"), ("HomeDomain", "Library/AddressBook/AddressBook.sqlitedb"), ("HomeDomain", "Library/Calendar/Calendar.sqlitedb"),
        ("HomeDomain", "Library/CallHistoryDB/CallHistory.storedata"), ("CameraRollDomain", "Media/PhotoData/Photos.sqlite"), ("AppDomainGroup-group.com.apple.notes", "NoteStore.sqlite"),
        ("AppDomainGroup-group.net.whatsapp.WhatsApp.shared", "ChatStorage.sqlite"), ("AppDomainGroup-group.net.whatsapp.WhatsAppSMB.shared", "ChatStorage.sqlite"),
    ]

    /// Confirms that every listed file is there in full and that the main databases open and are sound.
    /// iOS stores no checksums, so a file with the right length but altered contents can't be noticed, except in those databases.
    public func check(progress: (Double) -> Bool = { _ in true }) throws -> BackupCheck {
        var result = BackupCheck()
        result.backupDate = backup.date
        if let d = try? Data(contentsOf: backup.url.appending(path: "Status.plist")), let s = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any],
           let state = s["SnapshotState"] as? String { result.isFinished = state == "finished" }

        func add(_ kind: BackupCheck.Problem.Kind, _ domain: String, _ path: String) {
            result.problemCount += 1
            if result.problems.count < 300 { result.problems.append(.init(kind: kind, domain: domain, path: path)) }
        }
        let total = max(1, manifest.scalar("SELECT COUNT(*) FROM Files WHERE flags = 1")), base = backup.url.path + "/"
        var batch: [BackupFile] = [], stopped = false
        batch.reserveCapacity(4096)
        func flush() {
            // Looking up sizes is waiting for the disk, so several at once is much faster.
            var sizes = [Int64](repeating: -1, count: batch.count)
            sizes.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let out = out
                let list = batch
                DispatchQueue.concurrentPerform(iterations: 8) { n in
                    for i in stride(from: n, to: list.count, by: 8) {
                        var s = stat()
                        if stat(base + list[i].id.prefix(2) + "/" + list[i].id, &s) == 0 { out[i] = Int64(s.st_size) }
                    }
                }
            }
            for (f, size) in zip(batch, sizes) {
                // Encrypted files are padded, so only shorter ones are wrong. Empty files may be left out.
                if size < 0 { if f.size > 0 { add(.missing, f.domain, f.path) } } else if size < f.size { add(.short, f.domain, f.path) }
                result.files += 1; result.bytes += f.size
            }
            batch.removeAll(keepingCapacity: true)
            if !progress(0.8 * Double(result.files) / Double(total)) || Task.isCancelled { stopped = true }
        }
        try eachFile { f in batch.append(f); if batch.count == 4096 { flush() }; return !stopped }
        if !stopped { flush() }
        if stopped { throw CancellationError() }

        let bad = Set(result.problems.map(\.id))
        for (i, (domain, path)) in Self.vital.enumerated() {
            guard progress(0.8 + 0.2 * Double(i) / Double(Self.vital.count)), !Task.isCancelled else { throw CancellationError() }
            guard file(domain: domain, path: path) != nil, !bad.contains(domain + "/" + path) else { continue }
            result.databases += 1
            let answer = try? database(domain: domain, path: path)?.rows("PRAGMA quick_check(1)") { $0.text(0) }.first
            if answer != "ok" { add(.unreadable, domain, path) }
        }
        _ = progress(1)
        return result
    }
}
