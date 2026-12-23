import SwiftUI
import SatchelCore
import SatchelDevice

struct BackupDetail: View {
    let backup: Backup, section: BackupSection
    @Environment(AppModel.self) private var model
    @Local private var failure: String?
    var body: some View {
        Group {
            if let s = model.sessions[backup.id] {
                content(s)
            } else if backup.isEncrypted { UnlockView(backup: backup) }
            else if let failure { ContentUnavailableView("This backup can’t be opened", systemImage: "archivebox", description: Text(failure)) }
            else { ProgressView().task { do { try await model.unlock(backup, password: nil) } catch { failure = error.localizedDescription } } }
        }
        .navigationTitle(section == .overview ? backup.deviceName : section.rawValue)
        .navigationSubtitle(section == .overview ? "" : "\(backup.deviceName), \(backup.date.short)")
    }

    @ViewBuilder private func content(_ s: BackupSession) -> some View {
        switch section {
        case .overview: BackupOverview(session: s)
        case .photos: Ready { await s.photos().map { PhotoItem(file: DeviceFile(path: BackupFiles.path($0.file), isDirectory: false, size: $0.file.size, modified: $0.file.modified), date: $0.date, isFavorite: $0.isFavorite, duration: $0.duration) } } content: { PhotoGrid(items: $0, scope: backup.id, source: s.files) }
        case .messages: ChatView(session: s, source: .messages).id("messages")
        case .whatsapp: ChatView(session: s, source: .whatsapp).id("whatsapp")
        case .business: ChatView(session: s, source: .business).id("business")
        case .search: SearchView(session: s)
        case .check: CheckView(session: s)
        case .largest: LargestView(session: s)
        case .compare: CompareView(session: s)
        case .spyware: SpywareView(session: s)
        case .contacts: ContactsView(session: s)
        case .calls: CallsView(session: s)
        case .voicemail: Ready { await s.voicemails().map { AudioItem(id: $0.id, title: $0.name, detail: $0.isDeleted ? "Deleted" : $0.sender, date: $0.date, duration: $0.duration, file: $0.file) } } content: { AudioList(items: $0, session: s, empty: "No voicemail in this backup") }
        case .memos: Ready { await s.memos().map { AudioItem(id: $0.id, title: $0.title, detail: "", date: $0.date, duration: $0.duration, file: $0.file) } } content: { AudioList(items: $0, session: s, empty: "No voice memos in this backup") }
        case .notes: NotesView(session: s)
        case .safari: SafariView(session: s)
        case .calendar: CalendarView(session: s)
        case .apps: BackupApps(session: s)
        case .files: FileBrowser(source: s.files, rootName: "Backup", writable: false)
        }
    }
}

/// Waits for data the session loads (and keeps) in the background.
struct Ready<T, Content: View>: View {
    let load: () async -> T
    @ViewBuilder let content: (T) -> Content
    @Local private var value: T?
    var body: some View {
        Group { if let value { content(value) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } }
            .task { if value == nil { value = await load() } }
    }
}

struct UnlockView: View {
    let backup: Backup
    @Environment(AppModel.self) private var model
    @Local private var password = ""
    @Local private var remember = true
    @Local private var busy = false
    @Local private var message = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(Theme.accent)
            Text("This backup is encrypted").font(.title2.weight(.semibold))
            Text("Enter the password that was set when encryption was turned on for \(backup.deviceName).").foregroundStyle(.secondary).multilineTextAlignment(.center)
            SecureField("Backup password", text: $password).textFieldStyle(.roundedBorder).focused($focused).onSubmit(open).disabled(busy)
            Toggle("Remember in my keychain", isOn: $remember)
            if !message.isEmpty { Text(message).foregroundStyle(Theme.warning) }
            Button(action: open) { if busy { ProgressView().controlSize(.small) } else { Text("Open Backup").padding(.horizontal, 10) } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(password.isEmpty || busy)
        }
        .frame(width: 340).frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true; if let p = Keychain.password(backup.udid) { password = p; open() } }
    }
    private func open() {
        guard !password.isEmpty, !busy else { return }
        busy = true; message = ""
        Task {
            do { try await model.unlock(backup, password: password); if remember { Keychain.remember(password, backup.udid) } } catch { message = error.localizedDescription }
            busy = false
        }
    }
}

struct BackupOverview: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var deleting = false
    var body: some View {
        let b = session.backup
        Page {
            HStack(spacing: 30) {
                DeviceShape(productType: b.productType, height: 190, image: model.wallpaper(b.udid, lock: true) ?? model.wallpaper(b.udid)) { LockClock(height: 190) }
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(b.deviceName).font(.largeTitle.weight(.bold)).lineLimit(2)
                        Text("Backed up \(b.date.formatted(date: .long, time: .shortened))").font(.title3).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        Label(b.isEncrypted ? "Encrypted" : "Not encrypted", systemImage: b.isEncrypted ? "lock.fill" : "lock.open")
                        if b.isSnapshot { Label("Snapshot", systemImage: "clock.arrow.circlepath") }
                        if b.isSample { Label("Sample data", systemImage: "sparkles") }
                        if let c = model.check(b) { Label(c.isGood ? "Checked" : c.summary, systemImage: c.isGood ? "checkmark.seal" : "exclamationmark.triangle").foregroundStyle(c.isGood ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warning)) }
                        Text(model.sizes[b.id]?.bytes ?? "Measuring…").monospacedDigit()
                    }.foregroundStyle(.secondary)
                    HStack {
                        if !b.isSnapshot && !b.isSample { Button("Keep Snapshot") { model.snapshot(b) } }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([b.url]) }
                        Button("Move to Trash…") { deleting = true }
                    }
                }
            }
            BackupStorage(session: session)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                ForEach(BackupSection.data.filter { $0 != .business || session.counts[.business] ?? 0 > 0 }) { s in Category(section: s, count: session.counts[s]) { model.place = .backup(b.id, s) } }
            }
            SectionTitle("Tools")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(BackupSection.tools) { s in Category(section: s, count: nil, note: s == .check ? model.check(b)?.summary ?? "Is it complete and readable?" : ["Largest Files": "See what takes up space", "Compare": "See what changed", "Spyware Check": "Look for known traces"][s.rawValue]) { model.place = .backup(b.id, s) } }
            }
            SectionTitle("Details")
            Card {
                Grid(horizontalSpacing: 40, verticalSpacing: 11) {
                    GridRow { Fact(label: "Model", value: b.modelName); Fact(label: "iOS version", value: b.osVersion) }
                    GridRow { Fact(label: "Serial number", value: b.serial); Fact(label: "Phone number", value: b.phone) }
                    GridRow { Fact(label: "Identifier", value: b.udid).gridCellColumns(2) }
                }
            }
        }
        .task { await session.count() }
        .confirmationDialog("Move this backup to the Trash?", isPresented: $deleting) { Button("Move to Trash", role: .destructive) { model.moveToTrash(b) } }
    }

    struct Category: View {
        let section: BackupSection, count: Int?
        var note: String?
        let open: () -> Void
        @Local private var hovering = false
        var body: some View {
            Button(action: open) {
                HStack(spacing: 12) {
                    Tile(symbol: section.symbol, color: section.color, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(section.rawValue).fontWeight(.semibold)
                        Text(note ?? count.map { $0 == 0 ? "None" : $0.formatted() } ?? "Counting…").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .padding(13).contentShape(.rect)
                .background(hovering ? AnyShapeStyle(section.color.opacity(0.10)) : AnyShapeStyle(Theme.card), in: .rect(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.line))
            }
            .buttonStyle(.plain).onHover { hovering = $0 }.opacity(count == 0 ? 0.6 : 1)
        }
    }
}
