import Foundation
import SatchelCore

/// Copies music into the documents of a player app, which is the only place iOS lets a Mac app put songs.
public enum PlayerMusic {
    static let types: Set = ["mp3", "m4a", "m4b", "aac", "flac", "alac", "wav", "aif", "aiff", "ogg", "oga", "opus", "wma", "ape", "wv", "caf", "mka", "dsf", "dff"]
    public static func isMusic(_ name: String) -> Bool { !name.hasPrefix(".") && types.contains((name as NSString).pathExtension.lowercased()) }

    static let players: Set = ["org.videolan.vlc-ios", "com.foobar2000.mobile", "com.leshko.cloudplayer", "com.leshko.flap", "co.brushedtype.doppler-ios", "com.coppertino.VoxMobile", "com.newin.nplayer.free", "com.newin.nplayer.basic",
                               "com.firecore.infuse", "com.onkyo.jp.OnkyoHFPlayer", "com.onkyo.jp.OnkyoHFPlayer.PV", "com.neutroncode.NeutronMP", "com.jetappfactory.jetaudio", "cloudbeats.lite", "com.willenapps.cloudplayer", "com.offlinemusic"]
    /// A known player, or an app that opens audio files and plays in the background. Camera and recording apps do that too, so those don't count.
    public static func isPlayer(_ id: String, _ info: [String: Any]) -> Bool {
        if players.contains(id) { return true }
        let opens = (info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        return opens.contains { t in ["audio", "mp3", "flac", "wav"].contains { t.lowercased().contains($0) } }
            && (info["UIBackgroundModes"] as? [String] ?? []).contains("audio")
            && info["NSCameraUsageDescription"] == nil && info["NSMicrophoneUsageDescription"] == nil
    }

    public struct Item: Sendable, Equatable {
        public let source: URL
        /// Below the app's documents; dropped folders keep their structure.
        public let path: String
        public let size: Int64
    }
    public struct Outcome: Sendable, Equatable {
        public var added, skipped: Int
        public init(added: Int = 0, skipped: Int = 0) { self.added = added; self.skipped = skipped }
    }

    /// Finds the music in dropped files and folders.
    public static func collect(_ urls: [URL]) -> [Item] {
        func size(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var out: [Item] = []
        for u in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else { if isMusic(u.lastPathComponent) { out.append(Item(source: u, path: "/" + u.lastPathComponent, size: size(u))) }; continue }
            var found: [Item] = []
            func walk(_ folder: URL, _ base: String) {
                let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? []
                for c in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    let v = try? c.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), path = base + "/" + c.lastPathComponent
                    if v?.isSymbolicLink == true { continue }
                    if v?.isDirectory == true { walk(c, path) } else if isMusic(c.lastPathComponent) { found.append(Item(source: c, path: path, size: size(c))) }
                }
            }
            walk(u, "/" + u.lastPathComponent)
            out += found
        }
        return out
    }

    /// All music in the app's documents, subfolders included.
    public static func list(_ files: DeviceFiles) throws -> [DeviceFile] {
        var out: [DeviceFile] = []
        func walk(_ path: String, _ depth: Int) throws {
            for f in try files.list(path) {
                if Task.isCancelled { throw CancellationError() }
                if f.isDirectory { if depth < 8, !f.name.hasPrefix(".") { try? walk(f.path, depth + 1) } } else if isMusic(f.name) { out.append(f) }
            }
        }
        try walk("/", 0)
        return out
    }

    /// Songs already there with the same name and size are skipped; a different song of the same name gets a number.
    public static func send(_ items: [Item], to files: DeviceFiles, report: (String, Double) -> Bool) throws -> Outcome {
        // Names are compared the way iOS does: ignoring case and how accents are encoded.
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        var folders: [String: [String: DeviceFile]] = [:]
        func contents(_ folder: String) throws -> [String: DeviceFile] {
            if let known = folders[key(folder)] { return known }
            if folder != "/" {
                let parent = (folder as NSString).deletingLastPathComponent, name = (folder as NSString).lastPathComponent
                if try contents(parent)[key(name)] == nil {
                    try files.makeFolder(folder)
                    folders[key(parent)]?[key(name)] = DeviceFile(path: folder, isDirectory: true, size: 0, modified: .now)
                }
            }
            let found = Dictionary(try files.list(folder).map { (key($0.name), $0) }) { $1 }
            folders[key(folder)] = found
            return found
        }
        let total = Double(max(1, items.reduce(0) { $0 + $1.size }))
        var done: Int64 = 0, outcome = Outcome()
        for i in items {
            guard report(i.source.lastPathComponent, Double(done) / total) else { throw CancellationError() }
            let folder = (i.path as NSString).deletingLastPathComponent, original = (i.path as NSString).lastPathComponent
            let there = try contents(folder), stem = (original as NSString).deletingPathExtension, ext = (original as NSString).pathExtension
            var name = original, n = 2, exists = false
            while let old = there[key(name)] {
                if !old.isDirectory && old.size == i.size { exists = true; break }
                name = "\(stem) \(n).\(ext)"; n += 1
            }
            if exists { outcome.skipped += 1; done += i.size; continue }
            // Copied under a hidden name first, so the player never picks up half a song, even if the connection drops.
            let part = folder.appendingName(".satchel-part"), target = folder.appendingName(name)
            if there[".satchel-part"] != nil { try? files.delete(part) }
            do {
                try files.upload(i.source, to: part) { report(name, (Double(done) + Double(min($0, i.size))) / total) }
                try files.rename(part, to: target)
            } catch { try? files.delete(part); throw error }
            folders[key(folder)]?[key(name)] = DeviceFile(path: target, isDirectory: false, size: i.size, modified: .now)
            outcome.added += 1; done += i.size
        }
        _ = report("", 1)
        return outcome
    }
}
