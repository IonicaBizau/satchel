import Foundation

/// Publicly known traces of spyware, as published in STIX files by Amnesty International, Citizen Lab and others.
public struct Indicators: Sendable {
    var domains: [String: String] = [:], processes: [String: String] = [:], emails: [String: String] = [:], files: [String: String] = [:], paths: [String: String] = [:], apps: [String: String] = [:]
    public private(set) var sources: [String] = []
    public init() {}
    public var count: Int { domains.count + processes.count + emails.count + files.count + paths.count + apps.count }

    private static let pattern = try! NSRegularExpression(pattern: #"([a-z-]+):([a-z_.']+)\s*=\s*'([^']+)'"#)

    public mutating func add(stix: Data, source: String) {
        guard let root = try? JSONSerialization.jsonObject(with: stix) as? [String: Any], let objects = root["objects"] as? [[String: Any]] else { return }
        sources.append(source)
        for o in objects where o["type"] as? String == "indicator" {
            guard let p = o["pattern"] as? String else { continue }
            for m in Self.pattern.matches(in: p, range: NSRange(p.startIndex..., in: p)) {
                let part = { (i: Int) in String(p[Range(m.range(at: i), in: p)!]) }
                let value = part(3)
                switch part(1) + ":" + part(2) {
                case "domain-name:value": domains[value.lowercased()] = source
                case "process:name": processes[value] = source
                case "email-addr:value": emails[value.lowercased()] = source
                case "file:name": files[value] = source
                case "file:path": paths[value] = source
                case "app:id": apps[value] = source
                default: break
                }
            }
        }
    }

    public static func host(_ host: String, matches domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
    func domain(_ url: String) -> (String, String)? {
        guard var host = URLComponents(string: url)?.host?.lowercased() else { return nil }
        while true {
            if let s = domains[host] { return (host, s) }
            guard let dot = host.firstIndex(of: ".") else { return nil }
            host = String(host[host.index(after: dot)...])
        }
    }

    // MARK: Download

    static let folder = URL.homeDirectory.appending(path: "Library/Application Support/Satchel/Indicators")
    public static var updated: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }

    public static func saved() -> Indicators {
        var out = Indicators()
        for f in ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []) where f.pathExtension == "stix2" {
            if let d = try? Data(contentsOf: f) { out.add(stix: d, source: f.deletingPathExtension().lastPathComponent) }
        }
        return out
    }

    /// Fetches the lists named in the Mobile Verification Toolkit's public index. Nothing about the backup is sent.
    public static func download() async throws -> Indicators {
        let index = URL(string: "https://raw.githubusercontent.com/mvt-project/mvt-indicators/main/indicators.yaml")!
        let session = URLSession(configuration: .ephemeral)
        func get(_ u: URL) async throws -> Data {
            let (d, r) = try await session.data(from: u)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw DatabaseError(message: "The list at \(u.lastPathComponent) couldn’t be downloaded.") }
            return d
        }
        var entries: [(name: String, url: URL)] = []
        for block in String(decoding: try await get(index), as: UTF8.self).components(separatedBy: "\n  -\n").dropFirst() {
            func value(_ key: String) -> String? {
                block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix(key + ": ") }?.dropFirst(key.count + 2).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
            guard let name = value("name"), let owner = value("owner"), let repo = value("repo"), let branch = value("branch"), let path = value("path"), !path.contains(".."),
                  let url = URL(string: "https://raw.githubusercontent.com/")?.appending(path: "\(owner)/\(repo)/\(branch)/\(path)") else { continue }
            entries.append((name.replacingOccurrences(of: " Indicators of Compromise", with: ""), url))
        }
        guard !entries.isEmpty else { throw DatabaseError(message: "The list of indicators has an unexpected format.") }
        let files = try await withThrowingTaskGroup(of: (String, Data).self) { g in
            for e in entries { g.addTask { (e.name, try await get(e.url)) } }
            var out: [(String, Data)] = []
            for try await f in g { out.append(f) }
            return out
        }
        // Replaced only once everything has arrived, so a dropped connection keeps the old lists.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.appending(path: SafeName.clean(name) + ".stix2")) }
        return saved()
    }
}

public struct Finding: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let kind, what, place, source: String
    public let date: Date?
}

public enum SpywareScan {
    public static func run(_ r: BackupReader, _ list: Indicators, progress: (String) -> Void) -> [Finding] {
        var out: [Finding] = []
        progress("Apps")
        for a in Set(r.apps().map(\.id) + r.backup.apps) { if let s = list.apps[a] { out.append(Finding(kind: "App", what: a, place: "Installed apps", source: s, date: nil)) } }

        progress("Safari")
        for v in r.history() { if let (d, s) = list.domain(v.url) { out.append(Finding(kind: "Website", what: d, place: "Safari history: \(v.url)", source: s, date: v.date)) } }
        for b in r.bookmarks() { if let (d, s) = list.domain(b.url) { out.append(Finding(kind: "Website", what: d, place: "Safari bookmark: \(b.title)", source: s, date: nil)) } }

        let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let book = ContactBook([])
        for source in Chat.allCases {
            for c in r.conversations(source, book: book) {
                if Task.isCancelled { return out }
                progress("\(source.title): \(c.title)")
                for p in c.participants { if let s = list.emails[p.lowercased()] { out.append(Finding(kind: "Account", what: p, place: source.title, source: s, date: c.last)) } }
                // The detector is slow, so only messages that can contain a link reach it.
                for m in r.messages(c, book: book) where m.text.contains(".") {
                    for hit in links.matches(in: m.text, range: NSRange(m.text.startIndex..., in: m.text)) {
                        if let u = hit.url, let (d, s) = list.domain(u.absoluteString) { out.append(Finding(kind: "Website", what: d, place: "\(source.title), from \(m.sender)", source: s, date: m.date)) }
                    }
                }
            }
        }

        progress("Processes")
        if let db = r.database(domain: "WirelessDomain", path: "Library/Databases/DataUsage.sqlite") {
            try? db.each("SELECT ZPROCNAME FROM ZPROCESS") { row in
                let name = (row.text(0) ?? "").split(separator: "/").first.map(String.init) ?? ""
                if let s = list.processes[name] { out.append(Finding(kind: "Process", what: name, place: "Network usage records", source: s, date: nil)) }
            }
        }

        progress("Files")
        try? r.manifest.each("SELECT domain, relativePath FROM Files") { row in
            let path = row.text(1) ?? "", name = (path as NSString).lastPathComponent
            if let s = list.files[name] ?? list.paths.first(where: { path.hasSuffix($0.key.drop { $0 == "/" }) })?.value { out.append(Finding(kind: "File", what: name, place: (row.text(0) ?? "") + "/" + path, source: s, date: nil)) }
        }
        return out
    }
}
