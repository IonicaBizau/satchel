import SwiftUI
import QuickLook
import AVFoundation
import ImageIO
import SatchelCore
import SatchelDevice

struct PhotoItem: Identifiable, Hashable {
    var id: String { file.path }
    let file: DeviceFile
    let date: Date
    let isFavorite: Bool
    let duration: Double
    /// The film of a Live Photo.
    var movie: DeviceFile?
    var isVideo: Bool { ["mov", "mp4", "m4v"].contains((file.name as NSString).pathExtension.lowercased()) }
}

/// Decodes thumbnails on a few threads, newest request first, and remembers them.
final class Thumbnails: @unchecked Sendable {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()
    init() { queue.maxConcurrentOperationCount = 4; queue.qualityOfService = .userInitiated; cache.totalCostLimit = 256 << 20 }

    func cached(_ key: String) -> CGImage? { cache.object(forKey: key as NSString) }

    func image(_ f: DeviceFile, scope: String, from source: any DeviceFiles, pixels: Int = 360) async -> CGImage? {
        let key = scope + f.path
        if let hit = cached(key) { return hit }
        let op = BlockOperation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                var result: CGImage?
                op.addExecutionBlock { [weak op, cache] in
                    // Scrolled out of sight before its turn: skip the work.
                    guard op?.isCancelled == false else { return }
                    if let device = source as? any Device {
                        let small = FileManager.default.temporaryDirectory.appending(path: "satchel-\(UUID().uuidString).jpg")
                        defer { try? FileManager.default.removeItem(at: small) }
                        if device.thumbnail(f.path, to: small) { result = Self.make(small, pixels) }
                    }
                    if let result { cache.setObject(result, forKey: key as NSString, cost: result.bytesPerRow * result.height); return }
                    guard let url = try? PreviewFile.url(f, from: source) else { return }
                    defer { if !(source is BackupFiles) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
                    result = Self.make(url, pixels)
                    if let result { cache.setObject(result, forKey: key as NSString, cost: result.bytesPerRow * result.height) }
                }
                op.completionBlock = { done.resume(returning: result) }
                queue.addOperation(op)
            }
        } onCancel: { op.cancel() }
    }

    static func shrink(_ data: Data, _ pixels: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func make(_ url: URL, _ pixels: Int) -> CGImage? {
        if ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: pixels, height: pixels)
            let wait = DispatchSemaphore(value: 0)
            var image: CGImage?
            g.generateCGImageAsynchronously(for: .zero) { i, _, _ in image = i; wait.signal() }
            _ = wait.wait(timeout: .now() + 10)
            return image
        }
        guard let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

struct Thumbnail: View {
    let file: DeviceFile, scope: String
    let source: any DeviceFiles
    var pixels = 360
    @Local private var image: CGImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color.primary.opacity(0.06))
            if let image = image ?? Thumbnails.shared.cached(scope + file.path) { Image(decorative: image, scale: 2).resizable().scaledToFill() }
        }
        .task(id: file.path) { if image == nil { image = await Thumbnails.shared.image(file, scope: scope, from: source, pixels: pixels) } }
    }
}

struct PhotoGrid: View {
    let items: [PhotoItem], scope: String
    let source: any DeviceFiles
    var busy = false
    @Environment(AppModel.self) private var model
    @AppStorage("photoSize") private var size = 150.0
    @Local private var selection: Set<String> = []
    @Local private var anchor: String?
    @Local private var preview: URL?
    @Local private var kind = Kind.all
    @Local private var months: [(String, [PhotoItem])] = []
    enum Kind: String, CaseIterable { case all = "All", photos = "Photos", videos = "Videos", favorites = "Favourites" }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.6), spacing: 6)], spacing: 6, pinnedViews: .sectionHeaders) {
                ForEach(months, id: \.0) { month, list in
                    Section { ForEach(list) { cell($0) } } header: {
                        HStack { Text(month).font(.headline); Text("\(list.count)").foregroundStyle(.secondary); Spacer() }
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: .rect(cornerRadius: 9)).padding(.top, 6)
                    }
                }
            }.padding(16)
        }
        .overlay { if months.isEmpty && busy { ProgressView("Reading photos…") } else if months.isEmpty { ContentUnavailableView(kind == .all ? "No photos here" : "No \(kind.rawValue.lowercased()) here", systemImage: "photo.on.rectangle") } }
        .quickLookPreview($preview)
        .toolbar {
            Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
            Slider(value: $size, in: 90...280) { Text("Thumbnail size") }.labelsHidden().frame(width: 100)
            Menu("Export", systemImage: "square.and.arrow.down") {
                let chosen = (selection.isEmpty ? filtered : items.filter { selection.contains($0.id) })
                Button("Originals…") { model.export(chosen.flatMap { [$0.file] + ($0.movie.map { [$0] } ?? []) }, from: source) }
                Button("HEIC Photos as JPEG…") { model.export(chosen.map(\.file), from: source, jpeg: true) }
            }.help(selection.isEmpty ? "Export everything shown" : "Export \(selection.count) selected")
        }
        .navigationSubtitle(selection.isEmpty ? "\(filtered.count.formatted()) items" + (busy ? ", still reading" : "") : "\(selection.count) selected")
        .onChange(of: kind, initial: true) { group() }.onChange(of: items) { group() }
        .onKeyPress(.space) { if let i = items.first(where: { $0.id == anchor }) { open(i) }; return .handled }
        .onKeyPress(.escape) { selection = []; return .handled }
        .focusable().focusEffectDisabled()
    }

    private var filtered: [PhotoItem] {
        switch kind { case .all: items; case .photos: items.filter { !$0.isVideo }; case .videos: items.filter(\.isVideo); case .favorites: items.filter(\.isFavorite) }
    }
    private func group() {
        var out: [(String, [PhotoItem])] = []
        // Items are sorted by date, so each month is named once instead of formatting every date.
        var end = Date.distantFuture, start = Date.distantFuture
        for i in filtered {
            if i.date < start || i.date >= end {
                let span = Calendar.current.dateInterval(of: .month, for: i.date) ?? DateInterval(start: i.date, duration: 1)
                start = span.start; end = span.end
                out.append((i.date <= .distantPast ? "No date" : i.date.formatted(.dateTime.month(.wide).year()), []))
            }
            out[out.count - 1].1.append(i)
        }
        months = out
    }

    private func cell(_ i: PhotoItem) -> some View {
        let on = selection.contains(i.id)
        return Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Thumbnail(file: i.file, scope: scope, source: source) }.clipShape(.rect(cornerRadius: 7))
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    if i.isFavorite { Image(systemName: "heart.fill") }
                    if i.movie != nil { Image(systemName: "livephoto") }
                    if i.isVideo { Image(systemName: "video.fill"); if i.duration > 0 { Text(i.duration.clock) } }
                }.font(.caption.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 2).padding(6)
            }
            .overlay { if on { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent, lineWidth: 3.5) } }
            .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Theme.accent).font(.title3).padding(6) } }
            .contentShape(.rect)
            .onTapGesture(count: 2) { open(i) }
            .simultaneousGesture(TapGesture().onEnded { select(i) })
            .contextMenu { Button("Open") { open(i) }; Button("Export…") { model.export(on ? items.filter { selection.contains($0.id) }.map(\.file) : [i.file], from: source) } }
            .accessibilityElement().accessibilityLabel("\(i.isVideo ? "Video" : "Photo"), \(i.date.short)").accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func select(_ i: PhotoItem) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift), let anchor, let a = filtered.firstIndex(where: { $0.id == anchor }), let b = filtered.firstIndex(of: i) {
            selection.formUnion(filtered[min(a, b)...max(a, b)].map(\.id))
        } else if keys.contains(.command) { selection.formSymmetricDifference([i.id]); anchor = i.id } else { selection = [i.id]; anchor = i.id }
    }
    private func open(_ i: PhotoItem) {
        let source = source
        Task { do { preview = try await offMain { try PreviewFile.url(i.file, from: source) } } catch { model.error = error.localizedDescription } }
    }
}

struct DevicePhotos: View {
    let udid: String
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var items: [PhotoItem] = []
    @Local private var busy = true
    var body: some View {
        PhotoGrid(items: items, scope: udid, source: device, busy: busy).task { await load() }
    }

    private func load() async {
        if let saved = model.photoIndex[udid] { items = saved }
        let id = udid, device = device, isSample = id == SampleDevice.ref.udid
        let (stream, out) = AsyncThrowingStream<[DeviceFile], Error>.makeStream()
        let work = Task.detached(priority: .userInitiated) {
            let known = isSample ? [:] : PhotoIndex.load(id)
            do { try device.photos(known: known) { out.yield($0); return !Task.isCancelled }; out.finish() } catch { out.finish(throwing: error) }
        }
        defer { work.cancel(); busy = false }
        var all: [DeviceFile] = [], shown = ContinuousClock.now - .seconds(5)
        do {
            for try await batch in stream {
                all += batch
                // A few refreshes a second at most; a big library arrives in a hundred batches.
                if model.photoIndex[udid] == nil, ContinuousClock.now - shown > .milliseconds(700) { shown = .now; items = await Self.order(all) }
            }
            if Task.isCancelled { return }
            items = await Self.order(all); model.photoIndex[udid] = items
            let list = all
            if !isSample { Task.detached(priority: .utility) { PhotoIndex.save(id, list) } }
        } catch { if !Task.isCancelled { model.error = error.localizedDescription } }
    }
    /// Away from the main thread: sorting tens of thousands of photos would make scrolling stutter.
    nonisolated private static func order(_ f: [DeviceFile]) async -> [PhotoItem] {
        await Task.detached(priority: .userInitiated) { RollItem.pair(f).map { PhotoItem(file: $0.file, date: $0.file.modified, isFavorite: false, duration: 0, movie: $0.movie) } }.value
    }
}

/// Remembers names, sizes and dates of a device's photos, so reopening doesn't ask for each one again.
enum PhotoIndex {
    private static let folder = URL.homeDirectory.appending(path: "Library/Application Support/Satchel/Index")
    static func load(_ udid: String) -> [String: DeviceFile] {
        guard let d = try? Data(contentsOf: folder.appending(path: udid + ".plist")), let list = try? PropertyListDecoder().decode([DeviceFile].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.path, $0) }) { $1 }
    }
    static func save(_ udid: String, _ files: [DeviceFile]) {
        let e = PropertyListEncoder(); e.outputFormat = .binary
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? e.encode(files).write(to: folder.appending(path: udid + ".plist"), options: .atomic)
    }
}
