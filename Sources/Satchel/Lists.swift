import SwiftUI
import AVFoundation
import SatchelCore
import SatchelDevice

struct ContactsView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var contacts: [Contact]?
    @Local private var selection: Set<Int64> = []
    @Local private var search = ""
    var body: some View {
        let all = contacts ?? []
        let shown = search.isEmpty ? all : all.filter { c in c.name.localizedCaseInsensitiveContains(search) || (c.phones + c.emails).contains { $0.value.localizedCaseInsensitiveContains(search) } }
        HSplitView {
            List(shown, selection: $selection) { c in
                HStack(spacing: 10) {
                    Avatar(name: c.name, size: 30)
                    VStack(alignment: .leading, spacing: 1) { Text(c.name).fontWeight(.medium); if !c.organization.isEmpty && c.organization != c.name { Text(c.organization).font(.caption).foregroundStyle(.secondary) } }
                }.padding(.vertical, 2)
            }.frame(minWidth: 230, idealWidth: 280, maxWidth: 400)
            Group {
                if let c = all.first(where: { selection.contains($0.id) }), selection.count == 1 { card(c) }
                else { ContentUnavailableView(contacts?.isEmpty == true ? "No contacts in this backup" : selection.isEmpty ? "Choose a contact" : "\(selection.count) contacts selected", systemImage: "person.crop.circle") }
            }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $search, prompt: "Search contacts").prefilled($search)
        .toolbar {
            Menu("Export", systemImage: "square.and.arrow.down") {
                let list = selection.isEmpty ? all : all.filter { selection.contains($0.id) }
                Button("As vCard…") { model.save("Contacts.vcf") { Export.vcard(list) } }
                Button("As CSV…") { model.save("Contacts.csv") { Export.contactsCSV(list) } }
            }.disabled(all.isEmpty)
        }
        .task { let c = await session.book().contacts; contacts = c; if selection.isEmpty, let f = c.first { selection = [f.id] } }
    }
    private func card(_ c: Contact) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Avatar(name: c.name, size: 84)
                VStack(spacing: 2) { Text(c.name).font(.title.weight(.semibold)); if c.organization != c.name { Text([c.jobTitle, c.organization].filter { !$0.isEmpty }.joined(separator: ", ")).foregroundStyle(.secondary) } }
                Card {
                    VStack(spacing: 11) {
                        ForEach(c.phones, id: \.self) { Fact(label: $0.label.isEmpty ? "phone" : $0.label, value: $0.value) }
                        ForEach(c.emails, id: \.self) { Fact(label: $0.label.isEmpty ? "email" : $0.label + " email", value: $0.value) }
                        ForEach(c.urls, id: \.self) { Fact(label: "website", value: $0.value) }
                        ForEach(c.addresses, id: \.self) { Fact(label: $0.label + " address", value: $0.value) }
                        if let b = c.birthday { Fact(label: "birthday", value: b.formatted(date: .long, time: .omitted)) }
                        if !c.note.isEmpty { Fact(label: "note", value: c.note) }
                    }
                }.frame(maxWidth: 460)
            }.padding(30).frame(maxWidth: .infinity)
        }
    }
}

struct CallsView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var calls: [Call]?
    @Local private var search = ""
    @Local private var missedOnly = false
    var body: some View {
        let shown = (calls ?? []).filter { (!missedOnly || $0.direction == .missed) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.address.contains(search)) }
        Table(shown) {
            TableColumn("") { c in
                Image(systemName: c.direction == .outgoing ? "phone.arrow.up.right" : c.direction == .missed ? "phone.down" : "phone.arrow.down.left").foregroundStyle(c.direction == .missed ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.secondary)).accessibilityLabel(c.direction.rawValue)
            }.width(26)
            TableColumn("Name") { c in Text(c.name.isEmpty ? c.address : c.name).fontWeight(.medium) }
            TableColumn("Number") { Text($0.address).foregroundStyle(.secondary) }
            TableColumn("Type") { Text($0.kind).foregroundStyle(.secondary) }.width(120)
            TableColumn("Duration") { Text($0.duration > 0 ? $0.duration.clock : $0.direction == .missed ? "Missed" : "No answer").monospacedDigit().foregroundStyle(.secondary) }.width(90)
            TableColumn("Date") { Text($0.date.short).foregroundStyle(.secondary) }.width(min: 130, ideal: 170)
        }
        .overlay { if calls == nil { ProgressView() } else if shown.isEmpty { ContentUnavailableView("No calls to show", systemImage: "phone") } }
        .searchable(text: $search, prompt: "Search calls").prefilled($search)
        .toolbar {
            Toggle("Missed Only", isOn: $missedOnly)
            Button("Export…", systemImage: "square.and.arrow.down") { model.save("Calls.csv") { Export.callsCSV(shown) } }.disabled(shown.isEmpty)
        }
        .task { calls = await session.calls() }
    }
}

struct AudioItem: Identifiable { let id: Int64; let title, detail: String; let date: Date; let duration: Double; let file: BackupFile? }

struct AudioList: View {
    let items: [AudioItem]
    let session: BackupSession
    let empty: String
    @Environment(AppModel.self) private var model
    @Local private var player: AVAudioPlayer?
    @Local private var playing: Int64?
    var body: some View {
        List(items) { i in
            HStack(spacing: 14) {
                Button { toggle(i) } label: { Image(systemName: playing == i.id ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 30)).foregroundStyle(i.file == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.accent)) }
                    .buttonStyle(.plain).disabled(i.file == nil).accessibilityLabel(playing == i.id ? "Pause" : "Play")
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.title).fontWeight(.medium)
                    Text([i.detail == i.title ? "" : i.detail, i.date.short].filter { !$0.isEmpty }.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(i.duration.clock).monospacedDigit().foregroundStyle(.secondary)
                Button("Export…") { if let f = i.file { model.export([DeviceFile(path: BackupFiles.path(f), isDirectory: false, size: f.size, modified: f.modified)], from: session.files) } }.controlSize(.small).disabled(i.file == nil)
            }.padding(.vertical, 7)
        }
        .overlay { if items.isEmpty { ContentUnavailableView(empty, systemImage: "waveform") } }
        .toolbar { Button("Export All…", systemImage: "square.and.arrow.down") { model.export(items.compactMap(\.file).map { DeviceFile(path: BackupFiles.path($0), isDirectory: false, size: $0.size, modified: $0.modified) }, from: session.files) }.disabled(items.isEmpty) }
        .onDisappear { player?.stop() }
        .task(id: playing) { while playing != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)); if player?.isPlaying != true { playing = nil } } }
    }
    private func toggle(_ i: AudioItem) {
        if playing == i.id { player?.stop(); playing = nil; return }
        guard let f = i.file else { return }
        let r = session.reader
        Task {
            do {
                let url = try await offMain { try r.open(f) }
                player?.stop(); player = try AVAudioPlayer(contentsOf: url); player?.play(); playing = i.id
            } catch { model.error = "This recording can’t be played here. You can still export it." }
        }
    }
}

struct NotesView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var notes: [Note]?
    @Local private var selection: Int64?
    @Local private var search = ""
    var body: some View {
        let shown = (notes ?? []).filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.body.localizedCaseInsensitiveContains(search) }
        HSplitView {
            List(shown, selection: $selection) { n in
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text(n.title).fontWeight(.medium).lineLimit(1); if n.isLocked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) } }
                    Text("\(n.modified.listStamp), \(n.folder)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.vertical, 4)
            }.frame(minWidth: 230, idealWidth: 270, maxWidth: 400)
            Group {
                if let n = notes?.first(where: { $0.id == selection }) {
                    if n.isLocked { ContentUnavailableView("This note is locked", systemImage: "lock", description: Text("Its own password protects it, separately from the backup.")) } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(n.title).font(.title.weight(.semibold))
                                Text(n.body.hasPrefix(n.title) ? String(n.body.dropFirst(n.title.count)).trimmingCharacters(in: .newlines) : n.body).lineSpacing(4).font(.body)
                            }.textSelection(.enabled).frame(maxWidth: 620, alignment: .leading).padding(30).frame(maxWidth: .infinity)
                        }.background(Color(nsColor: .textBackgroundColor))
                    }
                } else { ContentUnavailableView(notes?.isEmpty == true ? "No notes in this backup" : "Choose a note", systemImage: "note.text") }
            }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $search, prompt: "Search notes").prefilled($search)
        .toolbar { Button("Export…", systemImage: "square.and.arrow.down") { export(shown.filter { !$0.isLocked }) }.disabled(shown.isEmpty) }
        .task { let n = await session.notes(); notes = n; if selection == nil { selection = n.first?.id } }
    }
    private func export(_ list: [Note]) {
        guard let folder = Panels.folder(prompt: "Export Here") else { return }
        model.transfer("Exporting \(list.count) notes") { _ in for n in list { try Data(n.body.utf8).write(to: SafeName.unique(n.title + ".txt", in: folder)) }; return folder }
    }
}

struct SafariView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var visits: [Visit] = []
    @Local private var marks: [Bookmark] = []
    @Local private var showMarks = false
    @Local private var search = ""
    @Local private var ready = false
    private func hit(_ a: String, _ b: String) -> Bool { search.isEmpty || a.localizedCaseInsensitiveContains(search) || b.localizedCaseInsensitiveContains(search) }
    var body: some View {
        let v = visits.filter { hit($0.title, $0.url) }, m = marks.filter { hit($0.title, $0.url) }
        Group {
            if showMarks {
                Table(m) { TableColumn("Title") { Text($0.title).fontWeight(.medium) }; TableColumn("Address") { Text($0.url).foregroundStyle(.secondary).textSelection(.enabled) }; TableColumn("Folder") { Text($0.folder).foregroundStyle(.secondary) }.width(150) }
            } else {
                Table(v) { TableColumn("Title") { Text($0.title.isEmpty ? $0.url : $0.title).fontWeight(.medium) }; TableColumn("Address") { Text($0.url).foregroundStyle(.secondary).textSelection(.enabled) }; TableColumn("Visited") { Text($0.date.short).foregroundStyle(.secondary) }.width(170) }
            }
        }
        .overlay { if !ready { ProgressView() } else if showMarks ? m.isEmpty : v.isEmpty { ContentUnavailableView(showMarks ? "No bookmarks to show" : "No history to show", systemImage: "safari", description: Text(session.backup.isEncrypted || showMarks ? "" : "iOS only includes Safari history in encrypted backups.")) } }
        .searchable(text: $search, prompt: "Search Safari").prefilled($search)
        .toolbar {
            Picker("Show", selection: $showMarks) { Text("History").tag(false); Text("Bookmarks").tag(true) }.pickerStyle(.segmented)
            Button("Export…", systemImage: "square.and.arrow.down") { showMarks ? model.save("Bookmarks.csv") { Export.bookmarksCSV(m) } : model.save("History.csv") { Export.historyCSV(v) } }
        }
        .task { visits = await session.history(); marks = await session.bookmarks(); ready = true }
    }
}

struct CalendarView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var events: [CalendarEvent]?
    @Local private var search = ""
    var body: some View {
        let shown = (events ?? []).filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.location.localizedCaseInsensitiveContains(search) }
        Table(shown) {
            TableColumn("Event") { Text($0.title).fontWeight(.medium) }
            TableColumn("Starts") { e in Text(e.allDay ? e.start.formatted(date: .abbreviated, time: .omitted) + ", all day" : e.start.short).foregroundStyle(.secondary) }.width(min: 150, ideal: 180)
            TableColumn("Location") { Text($0.location).foregroundStyle(.secondary) }
            TableColumn("Calendar") { Text($0.calendar).foregroundStyle(.secondary) }.width(120)
        }
        .overlay { if events == nil { ProgressView() } else if shown.isEmpty { ContentUnavailableView("No events to show", systemImage: "calendar") } }
        .searchable(text: $search, prompt: "Search events").prefilled($search)
        .toolbar { Button("Export…", systemImage: "square.and.arrow.down") { model.save("Calendar.ics") { Export.ics(shown) } }.disabled(shown.isEmpty) }
        .task { events = await session.events() }
    }
}

struct BackupApps: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var apps: [BackupApp]?
    @Local private var restoring: BackupApp?
    private var targets: [DeviceRef] { model.refs.filter { model.infos[$0.udid] != nil && model.jobs[$0.udid] == nil } }
    @Local private var search = ""
    var body: some View {
        let shown = (apps ?? []).filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }
        Table(shown) {
            TableColumn("App") { Text($0.name).fontWeight(.medium) }
            TableColumn("Identifier") { Text($0.id).foregroundStyle(.secondary).textSelection(.enabled) }
            TableColumn("Files") { Text($0.files.formatted()).monospacedDigit().foregroundStyle(.secondary) }.width(80)
            TableColumn("Size") { Text($0.bytes.bytes).monospacedDigit().foregroundStyle(.secondary) }.width(90)
            TableColumn("") { a in HStack { Button("Restore…") { restoring = a }.controlSize(.small).disabled(a.files == 0 || targets.isEmpty); Button("Export Data…") { model.export([DeviceFile(path: "/AppDomain-" + a.id, isDirectory: true, size: a.bytes, modified: .now)], from: session.files) }.controlSize(.small).disabled(a.files == 0) } }.width(210)
        }
        .overlay { if apps == nil { ProgressView() } else if shown.isEmpty { ContentUnavailableView("No apps to show", systemImage: "square.grid.2x2") } }
        .searchable(text: $search, prompt: "Search apps").prefilled($search)
        .confirmationDialog("Restore the data of \(restoring?.name ?? "")?", isPresented: .init(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), presenting: restoring) { a in
            ForEach(targets) { t in Button("Restore to \(model.infos[t.udid]?.name ?? "device")") { model.restoreApp(a.id, from: session, to: t.udid) } }
        } message: { _ in Text("Experimental. The app’s current data on the device is replaced and the device restarts. Install the app first, turn off Find My, and make a full backup before you try this.") }
        .task { apps = await session.apps() }
    }
}
