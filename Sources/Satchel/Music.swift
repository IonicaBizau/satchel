import SwiftUI
import UniformTypeIdentifiers
import SatchelCore
import SatchelDevice

/// Music on a device: songs in player apps, where music can be added, and the synced library, which iOS keeps read-only.
struct MusicView: View {
    let udid: String
    let device: any Device
    @Environment(AppModel.self) private var model
    @AppStorage("musicPlayer") private var last = ""
    @Local private var apps: [DeviceApp]?
    @Local private var choice: String?
    static let library = "library"

    var body: some View {
        HStack(spacing: 0) {
            if let apps {
                let players = apps.filter(\.playsAudio), others = apps.filter { !$0.playsAudio }
                List(selection: $choice) {
                    Section("Player Apps") {
                        ForEach(players) { row($0) }
                        if players.isEmpty { Text("None installed").foregroundStyle(.secondary) }
                    }
                    Section("Apple Music") { Label("Synced Songs", systemImage: "music.note").listItemTint(Theme.accent).tag(Self.library) }
                    if !others.isEmpty { Section("Other Apps That Take Files") { ForEach(others) { row($0) } } }
                }
                .frame(width: 230)
                Divider()
                Group {
                    if choice == Self.library { LibrarySongs(device: device) }
                    else if let a = apps.first(where: { $0.id == choice }) { PlayerSongs(app: a, device: device).id(a.id) }
                    else { suggestions }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { ProgressView("Looking for player apps…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.help("Look for newly installed apps") }
        .task { await load() }
        .onChange(of: choice) { if let choice, choice != Self.library { last = choice } }
    }

    private func row(_ a: DeviceApp) -> some View {
        HStack(spacing: 10) { RemoteIcon(app: a.id, name: a.name, device: device, scope: udid, size: 26); Text(a.name).lineLimit(1) }.padding(.vertical, 2).tag(a.id)
    }

    private var suggestions: some View {
        ContentUnavailableView {
            Label("Install a player app first", systemImage: "music.note.list")
        } description: {
            Text("iOS doesn’t let other apps add songs to Apple Music, but a player app such as VLC or foobar2000 takes them directly. Both are free. Install one on the device, then refresh.")
        } actions: {
            HStack {
                Link("VLC on the App Store", destination: URL(string: "https://apps.apple.com/app/id650377962")!)
                Link("foobar2000 on the App Store", destination: URL(string: "https://apps.apple.com/app/id1072807669")!)
            }.buttonStyle(.bordered)
        }
    }

    private func load() async {
        do {
            // Apple's own apps are left out: none of them plays music from its documents.
            let found = try await offMain { try device.apps(withSizes: false).filter { $0.sharesFiles && !$0.id.hasPrefix("com.apple.") } }
            let players = found.filter { $0.playsAudio && !Launch.hidePlayers }
            apps = Launch.hidePlayers ? found.filter { !$0.playsAudio } : found
            if choice == nil || (choice != Self.library && !found.contains { $0.id == choice }) {
                choice = players.first { $0.id == last }?.id ?? players.first?.id
            }
        } catch { if !Task.isCancelled { apps = apps ?? []; model.error = error.localizedDescription } }
    }
}

/// The music inside one app, with adding by button or drag and drop.
struct PlayerSongs: View {
    let app: DeviceApp
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var files: (any DeviceFiles)?
    @Local private var songs: [DeviceFile]?
    @Local private var problem: String?
    @Local private var search = ""
    @Local private var selection: Set<String> = []
    @Local private var order = [KeyPathComparator(\DeviceFile.name, comparator: .localizedStandard)]
    @Local private var targeted = false
    @Local private var deleting: [DeviceFile] = []
    @Local private var generation = 0

    private var shown: [DeviceFile] { (songs ?? []).filter { search.isEmpty || $0.path.localizedStandardContains(search) }.sorted(using: order) }
    private var chosen: [DeviceFile] { shown.filter { selection.contains($0.path) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline)
                    if let songs { Text("\(songs.count.formatted()) songs, \(songs.reduce(0) { $0 + $1.size }.bytes)").font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Add Music…", systemImage: "plus") { add(Panels.music()) }.buttonStyle(.borderedProminent).disabled(files == nil)
            }.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if let problem {
                ContentUnavailableView { Label("Not available", systemImage: "exclamationmark.triangle") } description: { Text(problem) } actions: { Button("Try Again") { files = nil; generation += 1 } }
            } else if songs == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { table }
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).background(Theme.accent.opacity(0.10), in: .rect(cornerRadius: 14))
                    .overlay { Label("Add to \(app.name)", systemImage: "music.note").font(.title3.weight(.semibold)).padding(14).background(.regularMaterial, in: .capsule) }
                    .padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in add(urls); return files != nil } isTargeted: { targeted = $0 && files != nil }
        .searchable(text: $search, prompt: "Search songs")
        .toolbar {
            Button("Export…", systemImage: "square.and.arrow.down") { model.export(chosen.isEmpty ? shown : chosen, from: files!) }.disabled(files == nil || shown.isEmpty).help("Copy songs to this Mac")
            Button("Delete…", systemImage: "trash") { deleting = chosen }.disabled(chosen.isEmpty)
        }
        .task(id: generation) { await load() }
        .confirmationDialog(deleting.count == 1 ? "Delete “\(deleting[0].name)”?" : "Delete \(deleting.count) songs?", isPresented: .init(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("Delete From Device", role: .destructive) { remove(deleting) }
        } message: { Text("They’re removed from \(app.name) on the device. This can’t be undone.") }
    }

    private var table: some View {
        Table(shown, selection: $selection, sortOrder: $order) {
            TableColumn("Name", value: \.name) { f in Label(f.name, systemImage: "music.note").lineLimit(1) }
            TableColumn("Folder", value: \.path) { f in Text(String((f.path as NSString).deletingLastPathComponent.dropFirst())).foregroundStyle(.secondary).lineLimit(1) }
            TableColumn("Size", value: \.size) { Text($0.size.bytes).monospacedDigit().foregroundStyle(.secondary) }.width(80)
            TableColumn("Added", value: \.modified) { Text($0.modified.listStamp).foregroundStyle(.secondary) }.width(90)
        }
        .overlay {
            if songs?.isEmpty == true {
                ContentUnavailableView { Label("Drop music here", systemImage: "music.note") } description: { Text("Drag songs, albums or whole folders from Finder. They appear in \(app.name) the next time you open it. Downloads from Apple Music are protected and won’t play in other apps.") }
            } else if shown.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    private func load() async {
        do {
            let device = device, id = app.id, open = files
            let (f, list) = try await offMain { () -> (any DeviceFiles, [DeviceFile]) in let f = try open ?? device.appFiles(id); return (f, try PlayerMusic.list(f)) }
            if Task.isCancelled { return }
            files = f; songs = list; problem = nil; selection.formIntersection(list.map(\.path))
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty, let files else { return }
        Task {
            let items = (try? await offMain { PlayerMusic.collect(urls) }) ?? []
            guard !items.isEmpty else { model.error = "There are no music files in what you added. MP3, M4A, FLAC, WAV, AIFF, OGG and Opus work; protected Apple Music downloads don’t."; return }
            model.transfer(items.count == 1 ? "Adding \(items[0].source.lastPathComponent)" : "Adding \(items.count) songs to \(app.name)") { report in
                // Also after a failure, since some songs may have arrived.
                defer { Task { @MainActor in generation += 1 } }
                let r = try PlayerMusic.send(items, to: files) { report($0, $1) }
                if r.added == 0 { throw DeviceError(items.count == 1 ? "This song is already there." : "All these songs are already there.") }
                return nil
            }
        }
    }

    private func remove(_ list: [DeviceFile]) {
        guard let files else { return }
        Task {
            do { try await offMain { for f in list { try files.delete(f.path) } } } catch { model.error = error.localizedDescription }
            selection = []; generation += 1
        }
    }
}
