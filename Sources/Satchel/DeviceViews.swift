import SwiftUI
import SatchelCore
import SatchelDevice

struct DeviceTrustView: View {
    let udid: String
    @Environment(AppModel.self) private var model
    var body: some View {
        ContentUnavailableView {
            Label("Waiting for this device", systemImage: "lock.iphone")
        } description: { Text(model.deviceErrors[udid] ?? "Unlock it and tap Trust, then enter its passcode.") } actions: {
            Button("Try Again") { if let r = model.refs.first(where: { $0.udid == udid }) { Task { await model.connect(r) } } }.buttonStyle(.borderedProminent)
        }
        .navigationTitle("New Device")
    }
}

struct DeviceDetail: View {
    let udid: String, info: DeviceInfo
    let device: any Device
    let section: DeviceSection
    var body: some View {
        Group {
            switch section {
            case .overview: DeviceOverview(udid: udid, info: info, device: device)
            case .screen: ScreenView(udid: udid, info: info, device: device)
            case .messages: DeviceChats(udid: udid, name: info.name, source: .messages)
            case .whatsapp: DeviceChats(udid: udid, name: info.name, source: .whatsapp)
            case .music: MusicView(udid: udid, device: device)
            case .photos: DevicePhotos(udid: udid, device: device)
            case .files: FileBrowser(source: device, rootName: "Media", writable: true)
            case .apps: DeviceApps(device: device)
            case .crashes: CrashReports(device: device)
            case .console: ConsoleView(device: device)
            }
        }
        .navigationTitle(section == .overview ? info.name : section.rawValue).navigationSubtitle(section == .overview ? "" : info.name)
    }
}

struct DeviceOverview: View {
    let udid: String, info: DeviceInfo
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var sheet: Sheet?
    @Local private var newName = ""
    @Local private var renaming = false
    @Local private var power: PowerAction?
    enum Sheet: String, Identifiable { case encryption, restore; var id: String { rawValue } }

    private var latest: Backup? { model.backups.first { $0.udid == udid && !$0.isSnapshot } }

    var body: some View {
        Page {
            HStack(alignment: .center, spacing: 34) {
                Button { model.place = .device(udid, .screen) } label: { DeviceShape(productType: info.productType, height: 236, image: model.wallpaper(udid, lock: true) ?? model.wallpaper(udid)) { LockClock(height: 236) } }.buttonStyle(.plain).help("Show the screen").accessibilityLabel("Show the screen")
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                        Text("\(info.modelName), iOS \(info.osVersion)").font(.title3).foregroundStyle(.secondary)
                    }
                    StorageBar(info: info)
                    BackupControl(udid: udid, latest: latest)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                Card(fills: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Battery", systemImage: info.isCharging ? "battery.100percent.bolt" : "battery.75percent").font(.headline)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(info.battery)%").font(.system(size: 34, weight: .semibold)).monospacedDigit()
                            if info.isCharging { Text("charging").foregroundStyle(.secondary) }
                        }
                        Fact(label: "Maximum capacity", value: info.batteryHealth.map { "\($0)%" } ?? "")
                        Fact(label: "Charge cycles", value: info.cycleCount.map(String.init) ?? "")
                    }
                }
                Card(fills: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Backup options", systemImage: "archivebox").font(.headline)
                        HStack {
                            Text("Encryption"); Spacer()
                            Button(info.willEncrypt ? "On, change…" : "Turn On…") { sheet = .encryption }.disabled(model.jobs[udid] != nil)
                        }
                        Text(info.willEncrypt ? "Passwords, Health data and call history are included." : "Without encryption, iOS leaves out passwords, Health data and call history.").font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Text("Connect over Wi-Fi"); Spacer()
                            Toggle("Connect over Wi-Fi", isOn: .init(get: { info.wifiEnabled }, set: { on in act { try device.setWiFi(on) } })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Button("Restore a Backup…") { sheet = .restore }.disabled(!model.backups.contains { !$0.isSample } || model.jobs[udid] != nil)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            HStack {
                SectionTitle("Details")
                Spacer()
                Button("Rename…") { newName = info.name; renaming = true }
                Button("Screenshot…") { model.place = .device(udid, .screen) }
                Menu("Power") { ForEach(PowerAction.allCases, id: \.self) { a in Button(a.rawValue + "…") { power = a } } }.fixedSize()
            }
            Card {
                Grid(horizontalSpacing: 40, verticalSpacing: 11) {
                    GridRow { Fact(label: "Serial number", value: info.serial); Fact(label: "Phone number", value: info.phone) }
                    GridRow { Fact(label: "IMEI", value: info.imei); Fact(label: "Model number", value: info.modelNumber + info.regionInfo) }
                    GridRow { Fact(label: "Wi-Fi address", value: info.wifiAddress); Fact(label: "Build", value: info.build) }
                    GridRow { Fact(label: "Identifier", value: info.udid).gridCellColumns(2) }
                }
            }
        }
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.reloadInfo(udid) } } }
        .sheet(item: $sheet) { s in
            switch s { case .encryption: EncryptionSheet(udid: udid, isOn: info.willEncrypt); case .restore: RestoreSheet(udid: udid, name: info.name) }
        }
        .alert("Rename device", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { let n = newName; act { try device.setName(n) } }.disabled(newName.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("\(power?.rawValue ?? "") \(info.name)?", isPresented: .init(get: { power != nil }, set: { if !$0 { power = nil } }), presenting: power) { a in
            Button(a.rawValue) { act(reload: false) { try device.power(a) } }
        }
    }

    private func act(reload: Bool = true, _ work: @escaping () throws -> Void) {
        Task {
            do { try await offMain { try work() }; if reload { await model.reloadInfo(udid) } } catch { model.error = error.localizedDescription }
        }
    }
}

struct StorageBar: View {
    let info: DeviceInfo
    var body: some View {
        let used = max(0, info.capacity - info.free)
        SplitBar(parts: [("Photos", info.photos, BackupSection.photos.color), ("Apps", info.apps, BackupSection.apps.color), ("Other", max(0, used - info.photos - info.apps), .gray)], total: info.capacity, note: "\(info.free.bytes) free of \(info.capacity.bytes)")
    }
}

/// Coloured shares of a whole, with a legend.
struct SplitBar: View {
    let parts: [(String, Int64, Color)]
    let total: Int64
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { p in Rectangle().fill(p.2.gradient).frame(width: total > 0 ? g.size.width * min(1, Double(p.1) / Double(total)) : 0) }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 12).background(Color.primary.opacity(0.08)).clipShape(.capsule)
            HStack(spacing: 14) {
                ForEach(parts, id: \.0) { p in HStack(spacing: 5) { Circle().fill(p.2).frame(width: 8, height: 8); Text("\(p.0) \(p.1.bytes)") } }
                Spacer()
                Text(note).foregroundStyle(.primary)
            }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct BackupControl: View {
    let udid: String
    let latest: Backup?
    @Environment(AppModel.self) private var model
    @Local private var short: Int64?
    @AppStorage("scheduleKind") private var schedule = BackupSchedule.Kind.off
    var body: some View {
        if let job = model.jobs[udid] {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    if job.phase == .passcode { Label("Enter the passcode on your device to continue", systemImage: "lock.iphone").fontWeight(.medium).foregroundStyle(Theme.warning) }
                    else { Text(job.percent > 0 ? "\(job.title), \(Int(job.percent))%\(job.remaining)" : "\(job.title), preparing…").fontWeight(.medium).monospacedDigit() }
                    if job.percent > 0 && job.phase == .working { ProgressView(value: job.percent, total: 100) } else { ProgressView().progressViewStyle(.linear) }
                }
                Button("Stop") { let t = job.tool; Task.detached { t.cancel() } }
            }
        } else {
            HStack(spacing: 12) {
                Button { if let s = model.missingSpace(udid) { short = s } else { model.backUp(udid, full: false) } } label: { Text("Back Up Now").padding(.horizontal, 8) }.buttonStyle(.borderedProminent).controlSize(.large)
                Menu("More") {
                    Button("Full Backup, Ignoring the Last One") { model.backUp(udid, full: true) }
                    if let latest { Button("Browse Latest Backup") { model.place = .backup(latest.id, .overview) } }
                }.controlSize(.large).fixedSize()
                .confirmationDialog("The first backup may not fit", isPresented: .init(get: { short != nil }, set: { if !$0 { short = nil } })) {
                    Button("Choose Another Folder…") { if let u = Panels.folder(prompt: "Use This Folder") { UserDefaults.standard.set(u.path, forKey: "backupFolder"); Task { await model.refreshBackups() } } }
                    Button("Back Up Anyway") { model.backUp(udid, full: false) }
                } message: { Text("The device holds up to \((short ?? 0).bytes) more than this disk has free. Apps and photos kept only in iCloud aren’t copied, so the real size is usually smaller. If it’s too big, iOS stops the backup before copying anything. An external disk is the safest choice.") }
                Text(latest.map { "Last backed up \($0.date.formatted(.relative(presentation: .named)))" } ?? "Never backed up here").foregroundStyle(.secondary)
                if schedule != .off, let n = BackupSchedule.current.next(after: .now) { Label(n.formatted(.dateTime.weekday(.abbreviated).hour().minute()), systemImage: "calendar.badge.clock").foregroundStyle(.secondary).help("Next scheduled backup") }
            }
        }
    }
}

struct EncryptionSheet: View {
    let udid: String, isOn: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Local private var old = ""
    @Local private var new = ""
    @Local private var again = ""
    @Local private var turnOff = false
    @Local private var remember = true
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isOn ? "Backup encryption" : "Turn on backup encryption").font(.title2.weight(.semibold))
            Form {
                if isOn { Picker("Action", selection: $turnOff) { Text("Change password").tag(false); Text("Turn off").tag(true) }.pickerStyle(.segmented); SecureField("Current password", text: $old) }
                if !turnOff {
                    SecureField("New password", text: $new); SecureField("Repeat password", text: $again)
                    Toggle("Remember in my keychain", isOn: $remember)
                }
            }
            Text("There’s no way to open an encrypted backup without its password. The device will ask for its passcode to confirm.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(turnOff ? "Turn Off" : isOn ? "Change" : "Turn On") {
                    model.setEncryption(udid, turnOff ? .disableEncryption(old) : isOn ? .changePassword(old: old, new: new) : .enableEncryption(new))
                    if !turnOff && remember { Keychain.remember(new, udid) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled((isOn && old.isEmpty) || (!turnOff && (new.isEmpty || new != again)))
            }
        }.padding(24).frame(width: 440)
    }
}

struct RestoreSheet: View {
    let udid: String, name: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Local private var choice = ""
    @Local private var password = ""
    @Local private var settings = true
    @Local private var system = false
    @Local private var removeOthers = false
    @Local private var confirming = false
    private var options: [Backup] { model.backups.filter { !$0.isSample } }
    private var picked: Backup? { options.first { $0.id == choice } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore \(name)").font(.title2.weight(.semibold))
            if options.isEmpty { Text("There are no backups of this device yet.").foregroundStyle(.secondary) }
            Form {
                Picker("Backup", selection: $choice) { ForEach(options) { b in Text((b.udid == udid ? "" : b.deviceName + ", ") + b.date.formatted(date: .abbreviated, time: .shortened)).tag(b.id) } }
                if picked?.isEncrypted == true { SecureField("Backup password", text: $password) }
                Toggle("Restore settings", isOn: $settings)
                Toggle("Restore system files", isOn: $system)
                Toggle("Remove items that aren’t in the backup", isOn: $removeOthers)
            }
            if let p = picked, p.udid != udid { Label("This backup was made by another device, \(p.deviceName). It needs the same or a newer iOS version than \(p.osVersion).", systemImage: "info.circle").foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
            Text("This replaces the data on the device and restarts it. Turn off Find My first, and keep the cable connected.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore…") { confirming = true }.disabled(picked == nil || (picked?.isEncrypted == true && password.isEmpty))
            }
        }
        .padding(24).frame(width: 480)
        .onAppear { choice = (options.first { $0.udid == udid } ?? options.first)?.id ?? "" }
        .onChange(of: choice) { password = picked.flatMap { Keychain.password($0.udid) } ?? "" }
        .confirmationDialog("Replace the data on \(name) with this backup?", isPresented: $confirming) {
            Button("Replace and Restart", role: .destructive) {
                if let b = picked { model.restore(b, to: udid, password: b.isEncrypted ? password : nil, settings: settings, system: system, removeOthers: removeOthers) }
                dismiss()
            }
        } message: { Text("Anything created since the backup will be lost. This can’t be undone.") }
    }
}

struct DeviceApps: View {
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var apps: [DeviceApp]?
    @Local private var search = ""
    @Local private var selection: String?
    @Local private var removing: DeviceApp?
    @Local private var browsing: DeviceApp?
    @Local private var order = [KeyPathComparator(\DeviceApp.name, comparator: .localizedStandard)]
    var body: some View {
        Group {
            if let apps {
                Table(apps.filter { search.isEmpty || $0.name.localizedStandardContains(search) }.sorted(using: order), selection: $selection, sortOrder: $order) {
                    TableColumn("Name", value: \.name) { a in HStack(spacing: 10) { AppIcon(app: a, device: device); Text(a.name).fontWeight(.medium) }.padding(.vertical, 3) }
                    TableColumn("Version", value: \.version).width(90)
                    TableColumn("App", value: \.appBytes) { Text($0.appBytes > 0 ? $0.appBytes.bytes : "…").monospacedDigit() }.width(90)
                    TableColumn("Documents & data", value: \.dataBytes) { Text($0.appBytes > 0 ? $0.dataBytes.bytes : "…").monospacedDigit() }.width(130)
                    TableColumn("") { a in
                        HStack { if a.sharesFiles { Button("Documents") { browsing = a } }; Button("Remove…") { removing = a } }.controlSize(.small)
                    }.width(180)
                }
            } else { ProgressView("Reading apps…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .searchable(text: $search, prompt: "Search apps")
        .toolbar { Button("Install App…", systemImage: "plus") { install() } }
        .task { await load() }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { a in
            Button("Remove App and Data", role: .destructive) { Task { do { try await offMain { try device.uninstall(a.id) }; await load() } catch { model.error = error.localizedDescription } } }
        } message: { _ in Text("The app and its documents are deleted from the device.") }
        .sheet(item: $browsing) { a in
            VStack(spacing: 0) {
                HStack { Text(a.name).font(.headline); Spacer(); Button("Done") { browsing = nil }.keyboardShortcut(.defaultAction) }.padding(14)
                Divider()
                Loading(id: a.id) { try device.appFiles(a.id) } content: { FileBrowser(source: $0, rootName: a.name, writable: true) }
            }.frame(width: 720, height: 480)
        }
    }
    private func load() async { do { apps = try await offMain { try device.apps(withSizes: false) }; apps = try await offMain { try device.apps(withSizes: true) } } catch { apps = []; model.error = error.localizedDescription } }
    private func install() {
        guard let ipa = Panels.files(["ipa"]).first else { return }
        model.transfer("Installing \(ipa.lastPathComponent)") { report in
            try device.install(ipa) { p in _ = report("\(p)%", Double(p) / 100) }
            Task { await load() }
            return nil
        }
    }
}

struct AppIcon: View {
    let app: DeviceApp
    let device: any Device
    @Local private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().clipShape(.rect(cornerRadius: 7)) }
            else { Text(app.name.prefix(1)).font(.system(size: 14, weight: .bold)).foregroundStyle(.white).frame(width: 30, height: 30).background(Color(hue: Double(abs(app.id.hashValue % 360)) / 360, saturation: 0.45, brightness: 0.6).gradient, in: .rect(cornerRadius: 8)) }
        }
        .frame(width: 30, height: 30).accessibilityHidden(true)
        .task(id: app.id) { image = (try? await offMain { device.icon(app.id) }).flatMap { $0 }.flatMap(NSImage.init(data:)) }
    }
}

/// Runs a blocking loader once per id and shows its result, a spinner or the error.
struct Loading<T, Content: View>: View {
    let id: String
    let load: () throws -> T
    @ViewBuilder let content: (T) -> Content
    @Local private var result: Result<T, Error>?
    var body: some View {
        Group {
            switch result {
            case .success(let v): content(v)
            case .failure(let e): ContentUnavailableView("Not available", systemImage: "exclamationmark.triangle", description: Text(e.localizedDescription))
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) { let load = load; do { result = .success(try await offMain { try load() }) } catch { result = .failure(error) } }
    }
}

struct CrashReports: View {
    let device: any Device
    var body: some View { Loading(id: "crash") { try device.crashReports() } content: { FileBrowser(source: $0, rootName: "Crash Reports", writable: false) } }
}

struct ConsoleView: View {
    struct Line: Identifiable { let id: Int; let text: String }
    /// Collects lines from the device thread; the view drains it a few times a second instead of redrawing per line.
    final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = [], stopped = false
        func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
        func drain() -> [String] { lock.lock(); defer { lines = []; lock.unlock() }; return lines }
        var isStopped: Bool { get { lock.lock(); defer { lock.unlock() }; return stopped } set { lock.lock(); stopped = newValue; lock.unlock() } }
    }
    let device: any Device
    @Environment(AppModel.self) private var model
    @Local private var lines: [Line] = []
    @Local private var paused = false
    @Local private var filter = ""
    @Local private var next = 0
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(filter.isEmpty ? lines : lines.filter { $0.text.localizedStandardContains(filter) }) { l in
                    Text(l.text).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                        .foregroundStyle(l.text.contains("<Error>") || l.text.contains("<Critical>") ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(14)
        }
        .defaultScrollAnchor(.bottom).background(Color(nsColor: .textBackgroundColor))
        .searchable(text: $filter, prompt: "Filter")
        .toolbar {
            Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") { paused.toggle() }
            Button("Clear", systemImage: "trash") { lines = [] }
            Button("Save…", systemImage: "square.and.arrow.down") { let text = lines.map(\.text).joined(separator: "\n"); model.save("Console.txt") { Data(text.utf8) } }
        }
        .task {
            let buffer = Buffer()
            Thread.detachNewThread {
                do { try device.console({ buffer.add($0) }, isCancelled: { buffer.isStopped }) } catch { buffer.add("Satchel: " + error.localizedDescription) }
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if paused { continue }
                let new = buffer.drain()
                if new.isEmpty { continue }
                lines += new.enumerated().map { Line(id: next + $0.offset, text: $0.element) }
                next += new.count
                if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
            }
            buffer.isStopped = true
        }
    }
}
