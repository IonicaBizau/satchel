import SwiftUI
import QuickLook
import SatchelCore
import SatchelDevice

struct FileBrowser: View {
    let source: any DeviceFiles
    let rootName: String
    let writable: Bool
    @Environment(AppModel.self) private var model
    @Local private var path = "/"
    @Local private var files: [DeviceFile]?
    @Local private var selection: Set<String> = []
    @Local private var order = [KeyPathComparator(\DeviceFile.name, comparator: .localizedStandard)]
    @Local private var preview: URL?
    @Local private var search = ""
    @Local private var generation = 0
    @Local private var deleting: [DeviceFile] = []
    @Local private var naming: DeviceFile?
    @Local private var creating = false
    @Local private var text = ""

    private var shown: [DeviceFile] {
        let list = (files ?? []).sorted(using: order)
        return list.filter(\.isDirectory) + list.filter { !$0.isDirectory }
    }
    private var selected: [DeviceFile] { (files ?? []).filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            crumbs
            Divider()
            Table(shown, selection: $selection, sortOrder: $order) {
                TableColumn("Name", value: \.name) { f in
                    HStack(spacing: 8) {
                        Image(systemName: f.isDirectory ? "folder.fill" : symbol(f.name)).foregroundStyle(f.isDirectory ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary)).frame(width: 18)
                        Text(f.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("Modified", value: \.modified) { Text($0.modified.short).foregroundStyle(.secondary) }.width(min: 120, ideal: 160)
                TableColumn("Size", value: \.size) { Text($0.isDirectory ? "" : $0.size.bytes).monospacedDigit().foregroundStyle(.secondary) }.width(90)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                let items = (files ?? []).filter { ids.contains($0.id) }
                if !items.isEmpty {
                    if items.count == 1 { Button("Open") { open(items[0]) } }
                    Button("Export…") { model.export(items, from: source) }
                    if writable { if items.count == 1 { Button("Rename…") { text = items[0].name; naming = items[0] } }; Divider(); Button("Delete…", role: .destructive) { deleting = items } }
                }
            } primaryAction: { ids in if let f = (files ?? []).first(where: { ids.contains($0.id) }) { open(f) } }
            .overlay {
                if files == nil { ProgressView() } else if shown.isEmpty { ContentUnavailableView(search.isEmpty ? "This folder is empty" : "No files match “\(search)”", systemImage: "folder") }
            }
            .dropDestination(for: URL.self) { urls, _ in if writable { upload(urls) }; return writable }
        }
        .quickLookPreview($preview)
        .modifier(OptionalSearch(isOn: source is BackupFiles, text: $search)).prefilled($search)
        .toolbar {
            Button("Export…", systemImage: "square.and.arrow.down") { model.export(selected, from: source) }.disabled(selection.isEmpty)
            if writable {
                Button("Add Files…", systemImage: "plus") { upload(Panels.files()) }
                Button("New Folder", systemImage: "folder.badge.plus") { text = ""; creating = true }
            }
        }
        .task(id: "\(path)|\(search)|\(generation)") { await load() }
        .confirmationDialog(deleting.count == 1 ? "Delete “\(deleting[0].name)” from the device?" : "Delete \(deleting.count) items from the device?", isPresented: .init(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            let items = deleting
            Button("Delete", role: .destructive) { change { for f in items { try source.delete(f.path) } } }
        } message: { Text("This can’t be undone.") }
        .alert(creating ? "New folder" : "Rename", isPresented: .init(get: { creating || naming != nil }, set: { if !$0 { creating = false; naming = nil } })) {
            TextField("Name", text: $text)
            let from = naming, name = text, folder = path
            Button(from == nil ? "Create" : "Rename") {
                change { if let from { try source.rename(from.path, to: (from.path as NSString).deletingLastPathComponent.appendingPath(name)) } else { try source.makeFolder(folder.appendingPath(name)) } }
            }.disabled(text.isEmpty || text.contains("/"))
            Button("Cancel", role: .cancel) {}
        }
    }

    private var crumbs: some View {
        let parts = path.split(separator: "/").map(String.init)
        return HStack(spacing: 4) {
            Button("Back", systemImage: "chevron.left") { go((path as NSString).deletingLastPathComponent) }.labelStyle(.iconOnly).disabled(path == "/").keyboardShortcut("[")
            Button(rootName) { go("/") }
            ForEach(parts.indices, id: \.self) { i in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                Button(parts[i]) { go("/" + parts[...i].joined(separator: "/")) }.lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(selection.isEmpty ? files?.count == 1 ? "1 item" : "\(files?.count ?? 0) items" : "\(selection.count) selected").foregroundStyle(.secondary).monospacedDigit()
        }
        .buttonStyle(.borderless).padding(.horizontal, 14).frame(height: 36)
    }

    private func go(_ p: String) { search = ""; selection = []; files = nil; path = p.isEmpty ? "/" : p }
    private func load() async {
        let p = path, q = search, source = source
        if !q.isEmpty { try? await Task.sleep(for: .milliseconds(200)); if Task.isCancelled { return } }
        do {
            let list = try await offMain { () -> [DeviceFile] in if !q.isEmpty, let b = source as? BackupFiles { return b.search(q) }; return try source.list(p) }
            if !Task.isCancelled { files = list }
        } catch { if !Task.isCancelled { files = []; model.error = error.localizedDescription } }
    }
    private func change(_ work: @escaping () throws -> Void) {
        Task { do { try await offMain { try work() } } catch { model.error = error.localizedDescription }; selection = []; generation += 1 }
    }
    private func upload(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let folder = path, source = source
        model.transfer(urls.count == 1 ? "Adding \(urls[0].lastPathComponent)" : "Adding \(urls.count) files") { report in
            let existing = Set(try source.list(folder).map(\.name))
            for (i, u) in urls.enumerated() {
                guard !existing.contains(u.lastPathComponent) else { throw DeviceError("“\(u.lastPathComponent)” already exists in this folder.") }
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder), !isFolder.boolValue else { throw DeviceError("Folders can’t be added. Create a folder first, then add its files.") }
                let size = Double((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1)
                try source.upload(u, to: folder.appendingPath(u.lastPathComponent)) { report(u.lastPathComponent, (Double(i) + min(1, Double($0) / max(size, 1))) / Double(urls.count)) }
            }
            Task { @MainActor in generation += 1 }
            return nil
        }
    }
    private func open(_ f: DeviceFile) {
        if f.isDirectory { go(f.path); return }
        let source = source
        Task { do { preview = try await offMain { try PreviewFile.url(f, from: source) } } catch { model.error = error.localizedDescription } }
    }
    private func symbol(_ n: String) -> String {
        switch (n as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "gif", "webp": "photo"
        case "mov", "mp4", "m4v": "film"
        case "m4a", "mp3", "wav", "amr", "caf": "waveform"
        case "db", "sqlite", "sqlitedb", "storedata": "cylinder"
        case "plist", "json", "xml": "curlybraces"
        case "ips", "txt", "log": "doc.text"
        default: "doc"
        }
    }
}

extension String { func appendingPath(_ s: String) -> String { hasSuffix("/") ? self + s : self + "/" + s } }

struct OptionalSearch: ViewModifier {
    let isOn: Bool
    @Binding var text: String
    func body(content: Content) -> some View { if isOn { content.searchable(text: $text, prompt: "Search all files") } else { content } }
}

enum PreviewFile {
    /// A readable local copy for Quick Look or a thumbnail.
    static func url(_ f: DeviceFile, from source: any DeviceFiles) throws -> URL {
        if let b = source as? BackupFiles { return try b.open(f.path) }
        let folder = BackupReader.workRoot.appending(path: "preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = folder.appending(path: SafeName.clean(f.name))
        try source.download(f.path, to: target) { _ in !Task.isCancelled }
        return target
    }
}
