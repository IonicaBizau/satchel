import SwiftUI
import SatchelCore
import SatchelDevice

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared, because devices are watched and backups run without a window too.
    static let model = AppModel()

    func applicationDidFinishLaunching(_ n: Notification) {
        Task { await Self.model.start() }
        guard !Launch.isCapturing else { return }
        Task { await Self.model.watchSchedule() }
        // Opened by macOS at login: stay out of the way.
        let e = NSAppleEventManager.shared().currentAppleEvent
        if e?.eventID == kAEOpenApplication, e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem, BackupSchedule.keepsRunning {
            DispatchQueue.main.async { NSApp.windows.filter { $0.identifier?.rawValue.contains("main") == true }.forEach { $0.close() } }
        }
    }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let jobs = Self.model.jobs
        guard !jobs.isEmpty else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "\(jobs.values.first!.title) isn’t finished"
        a.informativeText = "Quitting stops it. A stopped backup continues where it left off next time; a stopped restore can leave the device incomplete."
        a.addButton(withTitle: "Keep Running"); a.addButton(withTitle: "Quit Anyway")
        NSApp.activate()
        guard a.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // The device is told to stop first, which needs a moment.
        for j in jobs.values { j.tool.cancel() }
        Task { for _ in 0..<50 where !Self.model.jobs.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }; NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ n: Notification) { try? FileManager.default.removeItem(at: BackupReader.workRoot) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool {
        !BackupSchedule.keepsRunning && Self.model.jobs.isEmpty && !Self.model.transfers.contains { if case .running = $0.state { true } else { false } }
    }
}

@main struct SatchelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppDelegate.model
    @AppStorage("scheduleKind") private var schedule = BackupSchedule.Kind.off
    @AppStorage("autoBackup") private var auto = false

    init() { UserDefaults.standard.register(defaults: ["snapshots": true, "autoBackupDays": 1, "scheduleMinutes": 1200, "scheduleWeekday": 1]) }

    var body: some Scene {
        Window("Satchel", id: "main") {
            RootView().environment(model).tint(Theme.accent).frame(minWidth: 900, minHeight: 580)
                .task { await Launch.run(model) }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Explore Sample Backup") { Task { await model.openSample() } }
                Button("Make a Ringtone…") { model.ringtone = RingtoneSource(url: nil) }
                Button("Search This Backup") { if case .backup(let id, _) = model.place { model.place = .backup(id, .search) } }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Refresh Backups") { Task { await model.refreshBackups() } }.keyboardShortcut("r")
            }
        }
        MenuBarExtra("Satchel", systemImage: model.jobs.isEmpty ? "archivebox" : "archivebox.fill", isInserted: .init(get: { !Launch.isCapturing && (schedule != .off || auto) }, set: { _ in })) { StatusMenu(model: model) }
        Settings { SettingsView().environment(model).tint(Theme.accent) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
        } detail: {
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) { TransferStack().padding(18) }
        .sheet(item: $model.ringtone) { RingtoneSheet(source: $0) }
        .alert("Something went wrong", isPresented: .init(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") {} } message: { Text(model.error ?? "") }
    }

    @ViewBuilder private var detail: some View {
        switch model.place {
        case .device(let id, let section):
            if let info = model.infos[id], let device = model.devices[id] { DeviceDetail(udid: id, info: info, device: device, section: section).id(id) }
            else { DeviceTrustView(udid: id) }
        case .backup(let id, let section):
            if let b = model.backups.first(where: { $0.id == id }) { BackupDetail(backup: b, section: section).id(id) } else { LibraryView() }
        default: LibraryView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        List(selection: $model.place) {
            Label("All Backups", systemImage: "square.stack.3d.up").tag(Place.library).listItemTint(Theme.accent)
            if !model.refs.isEmpty {
                Section("Connected") { Group {
                    ForEach(model.refs) { r in
                        let info = model.infos[r.udid]
                        Source(title: info?.name ?? "New device", detail: info.map { "\($0.modelName), \($0.battery)%" } ?? "Waiting for trust", symbol: r.udid.count == 24 || info?.productType.hasPrefix("iPad") != true ? "iphone" : "ipad", busy: model.jobs[r.udid] != nil)
                            .tag(Place.device(r.udid, .overview))
                        if info != nil, case .device(r.udid, _) = model.place {
                            ForEach(DeviceSection.allCases.dropFirst()) { s in Label(s.rawValue, systemImage: s.symbol).padding(.leading, 14).tag(Place.device(r.udid, s)) }
                        }
                    }
                }.listItemTint(Theme.accent) }
            }
            if !model.backups.isEmpty {
                Section("Backups") { Group {
                    ForEach(model.backups) { b in
                        Source(title: b.deviceName, detail: (b.isSnapshot ? "Snapshot, " : "") + b.date.short, symbol: b.isEncrypted ? "lock" : "archivebox", busy: false).tag(Place.backup(b.id, .overview))
                        if model.sessions[b.id] != nil, case .backup(b.id, _) = model.place {
                            Label("Search", systemImage: "magnifyingglass").padding(.leading, 14).tag(Place.backup(b.id, .search))
                            ForEach(BackupSection.data.filter { $0 != .business || model.sessions[b.id]?.counts[.business] ?? 0 > 0 }) { s in Label(s.rawValue, systemImage: s.symbol).padding(.leading, 14).tag(Place.backup(b.id, s)) }
                            Text("Tools").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 14).selectionDisabled()
                            ForEach(BackupSection.tools) { s in Label(s.rawValue, systemImage: s.symbol).padding(.leading, 14).tag(Place.backup(b.id, s)) }
                        }
                    }
                }.listItemTint(Theme.accent) }
            }
        }.tint(Theme.accent)
    }

    struct Source: View {
        let title, detail, symbol: String
        let busy: Bool
        var body: some View {
            Label {
                VStack(alignment: .leading, spacing: 1) { Text(title).fontWeight(.medium).lineLimit(1); Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            } icon: { Image(systemName: symbol) }
            .badge(busy ? Text("Busy") : nil).padding(.vertical, 2)
        }
    }
}

struct TransferStack: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            ForEach(model.transfers) { t in
                HStack(spacing: 12) {
                    switch t.state {
                    case .running: ProgressView(value: t.fraction).progressViewStyle(.circular).controlSize(.small)
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).fontWeight(.medium).lineLimit(1)
                        switch t.state {
                        case .running: if !t.detail.isEmpty { Text(t.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        case .done: Text("Finished").font(.caption).foregroundStyle(.secondary)
                        case .failed(let why): Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 0)
                    switch t.state {
                    case .running: Button("Cancel") { t.task?.cancel() }
                    case .done(let url): if let url { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                    case .failed: Button("Dismiss") { model.transfers.removeAll { $0.id == t.id } }
                    }
                }
                .controlSize(.small).padding(14).frame(width: 340).glassEffect(.regular, in: .rect(cornerRadius: 16))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.transfers.count)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("autoBackup") private var auto = false
    @AppStorage("autoBackupDays") private var days = 1
    @AppStorage("snapshots") private var snapshots = true
    @AppStorage("backupFolder") private var folder = ""
    var body: some View {
        Form {
            Section("Backup folder") {
                LabeledContent("Location") { Text(model.backupFolder.path(percentEncoded: false)).textSelection(.enabled).foregroundStyle(.secondary) }
                HStack {
                    Button("Choose…") { if let u = Panels.folder(prompt: "Use This Folder") { folder = u.path; Task { await model.refreshBackups() } } }
                    if !folder.isEmpty { Button("Use Default") { folder = ""; Task { await model.refreshBackups() } } }
                }
            }
            Section {
                Toggle("Keep a snapshot of every backup", isOn: $snapshots)
            } footer: { Text("Snapshots share unchanged files with each other, so each one only takes the space of what changed. Requires an APFS disk.") }
            ScheduleSettings()
            Section {
                Toggle("Back up automatically when a device connects", isOn: $auto)
                Picker("At most every", selection: $days) { Text("day").tag(1); Text("3 days").tag(3); Text("week").tag(7); Text("month").tag(30) }.disabled(!auto)
            } footer: { Text("Works over cable and Wi-Fi while Satchel is running, also from the menu bar. iOS asks for the passcode on the device.") }
        }
        .formStyle(.grouped).frame(width: 520).fixedSize(horizontal: false, vertical: true)
    }
}
