import SwiftUI
import AVFoundation
import SatchelCore
import SatchelDevice

struct LargestView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var selection: Set<String> = []
    var body: some View {
        Ready { await session.load("largest") { (try? $0.largest()) ?? [] } } content: { files in
            Table(files, selection: $selection) {
                TableColumn("Name") { Text($0.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle) }
                TableColumn("Size") { Text($0.size.bytes).monospacedDigit() }.width(90)
                TableColumn("Belongs to") { Text($0.domain).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                TableColumn("Folder") { Text(($0.path as NSString).deletingLastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
            }
            .toolbar { Button("Export…", systemImage: "square.and.arrow.down") { model.export(files.filter { selection.contains($0.id) }.map(item), from: session.files) }.disabled(selection.isEmpty) }
            .navigationSubtitle("The \(files.count) largest files, \(files.reduce(0) { $0 + $1.size }.bytes)")
        }
    }
    private func item(_ f: BackupFile) -> DeviceFile { DeviceFile(path: BackupFiles.path(f), isDirectory: false, size: f.size, modified: f.modified) }
}

struct CompareView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var other = ""
    @Local private var result: [Difference]?
    @Local private var busy = false
    @Local private var kind: Difference.Kind?
    private var choices: [Backup] { model.backups.filter { $0.id != session.backup.id } }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Compare with", selection: $other) { Text("Choose a backup").tag(""); ForEach(choices) { Text("\($0.deviceName), \($0.date.short)").tag($0.id) } }.frame(maxWidth: 420)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if let result { Text("\(result.count.formatted()) differences, \(delta(result.reduce(0) { $0 + $1.delta }))").foregroundStyle(.secondary).monospacedDigit() }
            }.padding(.horizontal, 16).frame(height: 46)
            Divider()
            if let result, !result.isEmpty {
                Table(result.filter { kind == nil || $0.kind == kind }) {
                    TableColumn("Change") { d in Label(d.kind.rawValue, systemImage: d.kind == .added ? "plus.circle" : d.kind == .removed ? "minus.circle" : "pencil.circle").foregroundStyle(d.kind == .removed ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.primary)) }.width(110)
                    TableColumn("Name") { Text($0.file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle) }
                    TableColumn("Difference") { Text(delta($0.delta)).monospacedDigit() }.width(100)
                    TableColumn("Location") { Text($0.file.domain + "/" + $0.file.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                }
            } else {
                ContentUnavailableView(result == nil ? "See what changed" : "These backups are identical", systemImage: "arrow.left.arrow.right", description: Text(result != nil ? "" : choices.isEmpty ? "You need a second backup or a snapshot to compare with." : "Pick another backup to list every file that was added, changed or removed."))
                    .frame(maxHeight: .infinity)
            }
        }
        .toolbar { Picker("Show", selection: $kind) { Text("All").tag(Difference.Kind?.none); ForEach(Difference.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) } }.pickerStyle(.segmented).disabled(result?.isEmpty != false) }
        .task(id: other) {
            result = nil
            guard let b = choices.first(where: { $0.id == other }) else { return }
            busy = true; defer { busy = false }
            do {
                // Remembered passwords open encrypted backups here; otherwise the user opens it once from the sidebar.
                if model.sessions[b.id] == nil { try await model.unlock(b, password: b.isEncrypted ? session.password ?? Keychain.password(b.udid) : nil) }
                guard let o = model.sessions[b.id]?.reader else { return }
                let mine = session.reader, older = b.date < session.backup.date
                let r = try await offMain { try BackupCompare.run(older ? o : mine, older ? mine : o) }
                if !Task.isCancelled { result = r }
            } catch is CancellationError {} catch { model.error = error.localizedDescription }
        }
    }
    private func delta(_ n: Int64) -> String { (n > 0 ? "+" : n < 0 ? "−" : "") + abs(n).bytes }
}

struct SpywareView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var list: Indicators?
    @Local private var findings: [Finding]?
    @Local private var step = ""
    @Local private var busy = false
    var body: some View {
        Page {
            HStack(alignment: .top, spacing: 18) {
                Tile(symbol: "checkmark.shield", color: Theme.accent, size: 54)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Check for known spyware").font(.title.weight(.bold))
                    Text("Compares links, apps, processes and files in this backup with traces published by Amnesty International, Citizen Lab and others. Everything is checked on this Mac; only the public lists are downloaded.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 12) {
                Button(findings == nil ? "Start Check" : "Check Again") { Task { await scan() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                Button("Update Lists") { Task { busy = true; await update(); busy = false; step = "" } }.controlSize(.large).disabled(busy)
                if busy { ProgressView().controlSize(.small); Text(step).foregroundStyle(.secondary).lineLimit(1) }
                else if let list, list.count > 0 { Text("\(list.count.formatted()) indicators from \(list.sources.count) lists, updated \(Indicators.updated?.formatted(.relative(presentation: .named)) ?? "")").foregroundStyle(.secondary) }
            }
            if let findings {
                if findings.isEmpty {
                    Card { Label { VStack(alignment: .leading, spacing: 3) { Text("No known traces found").font(.headline); Text("This is reassuring but not proof. Advanced spyware can leave nothing in a backup, and only published indicators are checked." + (session.backup.isEncrypted ? "" : " This backup isn’t encrypted, so Safari history was not included.")).foregroundStyle(.secondary) } } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.title2) } }
                } else {
                    Card { Label { VStack(alignment: .leading, spacing: 3) { Text(findings.count == 1 ? "1 match to look into" : "\(findings.count) matches to look into").font(.headline); Text("A match isn’t proof of an infection: opening a link that was reported later is enough. If you may be a target, contact Amnesty’s Security Lab or Access Now’s Digital Security Helpline before changing anything on the device.").foregroundStyle(.secondary) } } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).font(.title2) } }
                    ForEach(findings) { f in
                        Card { VStack(alignment: .leading, spacing: 7) { HStack { Text(f.what).font(.headline).textSelection(.enabled); Spacer(); Text(f.kind).foregroundStyle(.secondary) }; Fact(label: "Found in", value: f.place); Fact(label: "Listed by", value: f.source); if let d = f.date { Fact(label: "Date", value: d.short) } } }
                    }
                }
            }
        }
        .task { list = try? await offMain { Indicators.saved() } }
    }
    private func update() async {
        step = "Downloading public lists"
        do { list = try await Indicators.download() } catch { model.error = error.localizedDescription }
    }
    private func scan() async {
        busy = true; defer { busy = false; step = "" }
        if list == nil || list!.count == 0 { await update() }
        guard let list, list.count > 0 else { return }
        let r = session.reader
        findings = try? await offMain { SpywareScan.run(r, list) { s in Task { @MainActor in step = s } } }
    }
}

/// Songs synced from a computer. iOS allows reading them only.
struct LibrarySongs: View {
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var search = ""
    @Local private var selection: Set<Int64> = []
    var body: some View {
        Loading(id: "music") { try device.songs() } content: { songs in
            let shown = search.isEmpty ? songs : songs.filter { ($0.title + " " + $0.artist + " " + $0.album).localizedCaseInsensitiveContains(search) }
            Table(shown, selection: $selection) {
                TableColumn("Title") { Text($0.title).fontWeight(.medium) }
                TableColumn("Artist") { Text($0.artist).foregroundStyle(.secondary) }
                TableColumn("Album") { Text($0.album).foregroundStyle(.secondary) }
                TableColumn("Length") { Text($0.seconds.clock).monospacedDigit().foregroundStyle(.secondary) }.width(70)
            }
            .overlay { if songs.isEmpty { ContentUnavailableView { Label("No synced songs", systemImage: "music.note") } description: { Text("Songs streamed or downloaded from Apple Music are protected and aren’t listed. To add music, choose a player app on the left.") } actions: { Button("Make a Ringtone…") { model.ringtone = RingtoneSource(url: nil) } } } }
            .searchable(text: $search, prompt: "Search music")
            .toolbar { Button("Export…", systemImage: "square.and.arrow.down") { export(shown.filter { selection.isEmpty || selection.contains($0.id) }) }.disabled(songs.isEmpty) }
        }
    }
    private func export(_ songs: [Song]) {
        guard let folder = Panels.folder(prompt: "Export Here") else { return }
        let device = device
        model.transfer("Exporting \(songs.count) songs") { report in
            for (i, s) in songs.enumerated() {
                // Files on the device have random four-letter names, so they're renamed here.
                let name = (s.artist.isEmpty ? "" : s.artist + " - ") + s.title + "." + (s.path as NSString).pathExtension
                try device.download(s.path, to: SafeName.unique(name, in: folder)) { _ in report(s.title, Double(i) / Double(songs.count)) }
            }
            return folder
        }
    }
}

struct RingtoneSource: Identifiable { let id = UUID(); let url: URL? }

/// Cuts up to 30 seconds out of an audio file and saves it as a ringtone.
struct RingtoneSheet: View {
    let source: RingtoneSource
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Local private var url: URL?
    @Local private var total = 0.0
    @Local private var start = 0.0
    @Local private var length = 25.0
    @Local private var player: AVAudioPlayer?
    @Local private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Make a ringtone").font(.title2.weight(.semibold))
            HStack { Button("Choose Audio…") { pick() }; Text(url?.lastPathComponent ?? "MP3, M4A, WAV or AIFF").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            Form {
                LabeledContent("Start") { HStack { Slider(value: $start, in: 0...max(0.1, total - length)); Text(start.clock).monospacedDigit().frame(width: 48, alignment: .trailing) } }
                LabeledContent("Length") { HStack { Slider(value: $length, in: 3...max(3.1, min(30, total))); Text("\(Int(length)) s").monospacedDigit().frame(width: 48, alignment: .trailing) } }
            }.disabled(url == nil)
            Text("To use it, AirDrop the file to your iPhone or add it to an app’s documents. On iOS 26 and later, open it in Files, tap Share and choose Use as Ringtone.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(player?.isPlaying == true ? "Stop" : "Listen") { listen() }.disabled(url == nil)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Ringtone…") { Task { await save() } }.keyboardShortcut(.defaultAction).disabled(url == nil || busy)
            }
        }.padding(24).frame(width: 480).onDisappear { player?.stop() }.onAppear { if let u = source.url { load(u) } }
    }
    private func pick() { if let u = Panels.files(["mp3", "m4a", "wav", "aiff", "aif", "aac"]).first { load(u) } }
    private func load(_ u: URL) {
        do { let p = try AVAudioPlayer(contentsOf: u); player = p; url = u; total = p.duration; start = 0; length = min(25, max(3, total)) } catch { model.error = "That file can’t be read. Protected music can’t be used." }
    }
    private func listen() {
        guard let p = player else { return }
        if p.isPlaying { p.stop(); player = p; return }
        p.currentTime = start; p.play()
        let end = length
        Task { try? await Task.sleep(for: .seconds(end)); p.stop() }
    }
    private func save() async {
        guard let url, let target = Panels.save(url.deletingPathExtension().lastPathComponent + ".m4r") else { return }
        busy = true; defer { busy = false }
        do { try await Ringtone.make(from: url, start: start, length: length, to: target); dismiss(); NSWorkspace.shared.activateFileViewerSelecting([target]) } catch { model.error = error.localizedDescription }
    }
}

