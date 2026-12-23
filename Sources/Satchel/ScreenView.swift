import SwiftUI
import AVFoundation
import CoreMediaIO
import SatchelCore
import SatchelDevice

/// Time and date over the wallpaper, as on a lock screen.
struct LockClock: View {
    let height: CGFloat
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        f.dateFormat = f.dateFormat.replacingOccurrences(of: "a", with: "").trimmingCharacters(in: .whitespaces)
        return f
    }()
    var body: some View {
        TimelineView(.everyMinute) { t in
            VStack(spacing: 0) {
                Text(t.date.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.system(size: height * 0.026, weight: .semibold))
                Text(Self.clock.string(from: t.date)).font(.system(size: height * 0.105, weight: .semibold))
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.35), radius: height * 0.012).padding(.top, height * 0.085).frame(maxHeight: .infinity, alignment: .top)
        }.accessibilityHidden(true)
    }
}

struct ScreenView: View {
    enum Mode: String, CaseIterable { case home = "Home Screen", lock = "Lock Screen", live = "Live" }
    let udid: String, info: DeviceInfo
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var mode = Mode.home
    @Local private var layout: HomeLayout?
    @Local private var page = 0
    @Local private var mirror = Mirror()

    var body: some View {
        GeometryReader { g in
            let height = min(760, max(320, g.size.height - 90))
            VStack(spacing: 14) {
                switch mode {
                case .home:
                    DeviceShape(productType: info.productType, height: height, image: model.wallpaper(udid)) {
                        if let layout { HomePage(layout: layout, page: page, height: height, device: device, scope: udid) }
                    }
                    let count = layout?.pages.count ?? 0
                    HStack(spacing: 14) {
                        Button("Previous page", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                        Text(count == 0 ? "Reading the layout…" : "Page \(page + 1) of \(count)").monospacedDigit().foregroundStyle(.secondary)
                        Button("Next page", systemImage: "chevron.right") { page += 1 }.disabled(page + 1 >= count)
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                case .lock:
                    DeviceShape(productType: info.productType, height: height, image: model.wallpaper(udid, lock: true)) { LockClock(height: height) }
                case .live: MirrorView(mirror: mirror, name: info.name, height: height)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            Picker("Show", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
            if mode != .live {
                Button("Save Wallpaper…", systemImage: "square.and.arrow.down") {
                    let lock = mode == .lock, device = device
                    guard let url = Panels.save("\(info.name) wallpaper.png") else { return }
                    model.transfer("Saving wallpaper") { _ in try device.wallpaper(lockScreen: lock).write(to: url); return url }
                }
            }
        }
        .task { layout = (try? await offMain { try device.homeLayout() }) ?? layout }
        .onDisappear { mirror.stop() }
    }
}

/// The real arrangement of apps, folders and widgets on a four-column grid.
struct HomePage: View {
    let layout: HomeLayout
    let page: Int
    let height: CGFloat
    let device: any Device
    let scope: String

    /// Places items left to right, top to bottom, in the first spot they fit, like the home screen does.
    static func place(_ items: [HomeItem], columns: Int = 4) -> [(item: HomeItem, column: Int, row: Int, width: Int, height: Int)] {
        var used: Set<[Int]> = [], out: [(HomeItem, Int, Int, Int, Int)] = []
        for i in items {
            let (w, h): (Int, Int) = if case .widget(let c, let r) = i.kind { (min(c, columns), r) } else { (1, 1) }
            var row = 0
            search: while true {
                for col in 0...(columns - w) {
                    let cells = (row..<row + h).flatMap { r in (col..<col + w).map { [r, $0] } }
                    if cells.allSatisfy({ !used.contains($0) }) { used.formUnion(cells); out.append((i, col, row, w, h)); break search }
                }
                row += 1
            }
        }
        return out
    }

    var body: some View {
        GeometryReader { g in
            let cell = g.size.width * 0.92 / 4, icon = cell * 0.70, step = height * 0.116, top = height * 0.085, left = g.size.width * 0.04
            ZStack(alignment: .topLeading) {
                if layout.pages.indices.contains(page) {
                    ForEach(Self.place(layout.pages[page]), id: \.item.id) { p in
                        VStack(spacing: icon * 0.10) {
                            tile(p.item, size: icon, width: p.width > 1 ? CGFloat(p.width) * cell - (cell - icon) : icon, height: p.height > 1 ? CGFloat(p.height - 1) * step + icon : icon)
                            Text(p.item.name).font(.system(size: max(6, icon * 0.19), weight: .medium)).lineLimit(1).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 1.5)
                        }
                        .frame(width: CGFloat(p.width) * cell).offset(x: left + CGFloat(p.column) * cell, y: top + CGFloat(p.row) * step)
                    }
                }
                HStack(spacing: cell - icon) { ForEach(layout.dock) { tile($0, size: icon, width: icon, height: icon) } }
                    .padding(icon * 0.24).background(.ultraThinMaterial, in: .rect(cornerRadius: icon * 0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, height * 0.02)
            }
        }.id(page)
    }

    @ViewBuilder private func tile(_ i: HomeItem, size: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        switch i.kind {
        case .app(let id): RemoteIcon(app: id, name: i.name, device: device, scope: scope, size: size)
        case .folder(let apps):
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(size * 0.22), spacing: size * 0.05), count: 3), spacing: size * 0.05) {
                ForEach(Array(apps.prefix(9).enumerated()), id: \.offset) { RemoteIcon(app: $1, name: "", device: device, scope: scope, size: size * 0.22) }
            }.padding(size * 0.12).frame(width: size, height: size, alignment: .top).background(.ultraThinMaterial, in: .rect(cornerRadius: size * 0.24))
        case .widget:
            // iOS doesn't share what widgets display, only where they are.
            RoundedRectangle(cornerRadius: size * 0.3).fill(.ultraThinMaterial).frame(width: width, height: height)
                .overlay { Image(systemName: "widget.small").font(.system(size: size * 0.4)).foregroundStyle(.white.opacity(0.7)) }
        }
    }
}

struct RemoteIcon: View {
    private static let cache = NSCache<NSString, NSImage>()
    let app: String, name: String
    let device: any Device
    let scope: String
    let size: CGFloat
    @Local private var image: NSImage?
    var body: some View {
        ZStack {
            if let image = image ?? Self.cache.object(forKey: (scope + app) as NSString) { Image(nsImage: image).resizable() }
            else {
                Rectangle().fill(Color(hue: Double(app.unicodeScalars.reduce(5) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360, saturation: 0.45, brightness: 0.62).gradient)
                Text(name.prefix(1)).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.24)).accessibilityLabel(name)
        .task(id: app) {
            let key = (scope + app) as NSString
            if Self.cache.object(forKey: key) != nil { return }
            if let i = (try? await offMain { device.icon(app) }).flatMap({ $0 }).flatMap(NSImage.init(data:)) { Self.cache.setObject(i, forKey: key); image = i }
        }
    }
}

/// Live picture of a device connected by cable. macOS exposes it as a capture device, on every iOS version and without Developer Mode.
@MainActor @Observable final class Mirror: NSObject, AVCaptureFileOutputRecordingDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum State: Equatable { case idle, searching, denied, missing, running(CGSize), failed(String) }
    var state = State.idle
    var isRecording = false
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let movie = AVCaptureMovieFileOutput()
    @ObservationIgnored private let frames = AVCaptureVideoDataOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "satchel.mirror")
    @ObservationIgnored private nonisolated(unsafe) var lastFrame: CVPixelBuffer?
    @ObservationIgnored private let frameLock = NSLock()
    @ObservationIgnored private var finished: ((Error?) -> Void)?

    func start(name: String) async {
        if case .running = state { return }
        state = .searching
        guard await AVCaptureDevice.requestAccess(for: .video) else { state = .denied; return }
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
        // The device takes a moment to appear after screen capture is allowed.
        for _ in 0..<16 {
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
            if let d = found.first(where: { $0.localizedName == name }) ?? (found.count == 1 ? found[0] : nil) { begin(d); return }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { state = .idle; return }
        }
        state = .missing
    }

    private func begin(_ device: AVCaptureDevice) {
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput); session.outputs.forEach(session.removeOutput)
            if session.canAddInput(input) { session.addInput(input) }
            frames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            frames.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(frames) { session.addOutput(frames) }
            if session.canAddOutput(movie) { session.addOutput(movie) }
            session.commitConfiguration()
            state = .running(CGSize(width: 1290, height: 2796))
            let s = session
            queue.async { s.startRunning() }
        } catch { state = .failed(error.localizedDescription) }
    }

    func stop() {
        if isRecording { movie.stopRecording() }
        let s = session
        queue.async { if s.isRunning { s.stopRunning() } }
        state = .idle
    }

    nonisolated func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let p = CMSampleBufferGetImageBuffer(b) else { return }
        frameLock.lock()
        let isNew = lastFrame.map { CVPixelBufferGetWidth($0) != CVPixelBufferGetWidth(p) } ?? true
        lastFrame = p
        frameLock.unlock()
        // Follows rotation.
        if isNew { let size = CGSize(width: CVPixelBufferGetWidth(p), height: CVPixelBufferGetHeight(p)); Task { @MainActor in if case .running = self.state { self.state = .running(size) } } }
    }

    func picture() -> Data? {
        frameLock.lock(); let p = lastFrame; frameLock.unlock()
        guard let p else { return nil }
        let image = CIImage(cvPixelBuffer: p)
        guard let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    func record(to url: URL, finished: @escaping (Error?) -> Void) {
        try? FileManager.default.removeItem(at: url)
        self.finished = finished
        movie.startRecording(to: url, recordingDelegate: self); isRecording = true
    }
    func stopRecording() { movie.stopRecording() }
    nonisolated func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo url: URL, from c: [AVCaptureConnection], error: Error?) {
        // Unplugging also ends a recording, yet leaves a usable file.
        let ok = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? (error == nil)
        Task { @MainActor in self.isRecording = false; self.finished?(ok ? nil : error); self.finished = nil }
    }
}

struct MirrorView: View {
    let mirror: Mirror
    let name: String
    let height: CGFloat
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            switch mirror.state {
            case .running(let size):
                Preview(session: mirror.session).aspectRatio(size, contentMode: .fit).frame(maxHeight: height).clipShape(.rect(cornerRadius: height * 0.05)).shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                HStack {
                    Button("Save Screenshot…") { if let d = mirror.picture() { model.save("\(name) screenshot.png") { d } } else { model.error = "There’s no picture yet. Wake the device and try again." } }.disabled(mirror.isRecording)
                    Button(mirror.isRecording ? "Stop Recording" : "Record…") {
                        if mirror.isRecording { mirror.stopRecording() } else if let u = Panels.save("\(name) recording.mov") {
                            mirror.record(to: u) { e in if let e { model.error = e.localizedDescription } else { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                        }
                    }
                    if mirror.isRecording { Label("Recording", systemImage: "record.circle").foregroundStyle(Theme.warning) }
                }
            case .searching, .idle: ProgressView("Looking for \(name)…")
            case .denied:
                ContentUnavailableView { Label("Camera access is off", systemImage: "video.slash") } description: { Text("macOS treats a connected iPhone’s screen as a camera. Allow it for Satchel in System Settings.") } actions: {
                    Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!) }
                }
            case .missing:
                ContentUnavailableView { Label("Connect with a cable", systemImage: "cable.connector") } description: { Text("The live screen isn’t available over Wi-Fi. Plug the device in, unlock it, then try again.") } actions: { Button("Try Again") { Task { await mirror.start(name: name) } }.buttonStyle(.borderedProminent) }
            case .failed(let why): ContentUnavailableView("The live screen stopped", systemImage: "exclamationmark.triangle", description: Text(why))
            }
        }.task { await mirror.start(name: name) }
    }

    struct Preview: NSViewRepresentable {
        let session: AVCaptureSession
        func makeNSView(context: Context) -> NSView {
            let v = NSView(), l = AVCaptureVideoPreviewLayer(session: session)
            l.videoGravity = .resizeAspect; v.layer = l; v.wantsLayer = true
            return v
        }
        func updateNSView(_ v: NSView, context: Context) {}
    }
}

/// Chats of a connected device. iOS only hands them out inside a backup, so this opens the latest one.
struct DeviceChats: View {
    let udid: String, name: String
    let source: Chat
    @Environment(AppModel.self) private var model
    var body: some View {
        if let b = model.backups.first(where: { $0.udid == udid && !$0.isSnapshot }) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                    Text("Showing the backup from \(b.date.formatted(date: .long, time: .shortened))").foregroundStyle(.secondary)
                    Spacer()
                    if let job = model.jobs[udid] { Text(job.phase == .passcode ? "Enter the passcode on your device" : "\(job.title), \(Int(job.percent))%").monospacedDigit() }
                    else { Button("Update Now") { model.backUp(udid, full: false) }.controlSize(.small) }
                }.padding(.horizontal, 16).frame(height: 38)
                Divider()
                BackupDetail(backup: b, section: source == .messages ? .messages : .whatsapp).id(b.id + "\(b.date)")
            }
        } else {
            VStack(spacing: 16) {
                Tile(symbol: source == .messages ? "message" : "bubble.left.and.bubble.right", color: source == .messages ? BackupSection.messages.color : BackupSection.whatsapp.color, size: 64)
                Text("Back up \(name) to read its \(source.title) chats").font(.title2.weight(.semibold))
                Text("iOS doesn’t let a Mac read chats directly. A backup contains all of them, with photos, voice messages and documents. It stays on this Mac.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                BackupControl(udid: udid, latest: nil).frame(maxWidth: 480).fixedSize(horizontal: model.jobs[udid] == nil, vertical: false)
            }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
