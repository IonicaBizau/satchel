import SwiftUI
import QuickLook
import AVFoundation
import Charts
import SatchelCore
import SatchelDevice

struct ChatView: View {
    let session: BackupSession, source: Chat
    @Environment(AppModel.self) private var model
    @Local private var chats: [Conversation]?
    @Local private var selection: String?
    @Local private var search = ""
    @Local private var hits: [(Conversation, Message)] = []
    @Local private var searching = false
    @Local private var focus: Message?
    @Local private var focusChat: String?
    @Local private var showArchived = false

    var body: some View {
        HSplitView {
            list.frame(minWidth: 240, idealWidth: 290, maxWidth: 400)
            Group {
                if let c = chats?.first(where: { $0.id == selection }) { ThreadView(session: session, conversation: c, focus: focus).id("\(c.id)|\(focus?.id ?? 0)") }
                else { ContentUnavailableView("Choose a conversation", systemImage: "message") }
            }.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $search, prompt: "Search all messages")
        .toolbar {
            Menu("Export", systemImage: "square.and.arrow.down") {
                ForEach(ChatFormat.allCases, id: \.self) { f in
                    Button("This Conversation as \(f.rawValue)…") { if let c = chats?.first(where: { $0.id == selection }) { export(c, f) } }.disabled(selection == nil)
                }
                Button("This Conversation with Photos and Voice Messages…") { if let c = chats?.first(where: { $0.id == selection }) { exportMedia([c]) } }.disabled(selection == nil)
                Divider()
                Button("All Conversations with Photos and Voice Messages…") { if let chats { exportMedia(chats) } }
                ForEach(ChatFormat.allCases, id: \.self) { f in Button("All Conversations as \(f.rawValue)…") { exportAll(f) } }
            }.disabled(chats?.isEmpty != false)
        }
        .prefilled($search)
        .task { let c = await session.chats(source); 
            if let p = model.pendingMessage, let chat = c.first(where: { $0.id == p.chat }) { model.pendingMessage = nil; showArchived = chat.isArchived; focus = p.message; focusChat = chat.id; selection = chat.id }
            chats = c; if selection == nil { selection = c.first?.id } }
        .onChange(of: selection) { if focus != nil, selection != focusChat { focus = nil } }
        .task(id: search) {
            guard search.count > 1 else { hits = []; searching = false; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            let all = await session.chats(source), book = await session.book(), r = session.reader, q = search
            let found = (try? await offMain { r.searchMessages(q, in: all, book: book) }) ?? []
            if !Task.isCancelled { hits = found; searching = false }
        }
    }

    @ViewBuilder private var list: some View {
        if let chats {
            List(selection: $selection) {
                if search.count > 1 {
                    let names = chats.filter { $0.title.localizedStandardContains(search) }
                    if !names.isEmpty { Section("Conversations") { ForEach(names) { ChatRow(chat: $0, session: session).tag($0.id) } } }
                    Section(searching ? "Searching…" : "\(hits.count) messages") {
                        ForEach(hits, id: \.1.id) { c, m in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack { Text(c.title).fontWeight(.medium).lineLimit(1); Spacer(); Text(m.date.listStamp).font(.caption).foregroundStyle(.secondary) }
                                Text(m.text).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }.padding(.vertical, 3).contentShape(.rect).onTapGesture { focus = m; focusChat = c.id; selection = c.id }
                        }
                    }
                } else {
                    ForEach(chats.filter { !$0.isArchived }) { ChatRow(chat: $0, session: session).tag($0.id) }
                    let archived = chats.filter(\.isArchived)
                    if !archived.isEmpty { Section("Archived (\(archived.count))", isExpanded: $showArchived) { ForEach(archived) { ChatRow(chat: $0, session: session).tag($0.id) } } }
                }
            }
            .overlay { if chats.isEmpty { ContentUnavailableView("No \(source.title) chats in this backup", systemImage: "message", description: Text(source == .messages ? "If Messages in iCloud is on, iOS leaves messages out of backups." : "\(source.title) may not be installed, or it’s excluded from backups.")) } }
        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    private func export(_ c: Conversation, _ f: ChatFormat) {
        let r = session.reader
        Task { let book = await session.book(); model.save("\(c.title).\(f.ext)") { Export.conversation(c, r.messages(c, book: book), as: f) } }
    }
    private func exportMedia(_ list: [Conversation]) {
        guard let folder = Panels.folder(prompt: "Export Here") else { return }
        let r = session.reader
        Task {
            let book = await session.book()
            model.transfer(list.count == 1 ? "Exporting \(list[0].title)" : "Exporting \(list.count) conversations") { report in
                var last = folder
                for (i, c) in list.enumerated() {
                    try autoreleasepool { last = try Export.withMedia(c, r.messages(c, book: book), from: r, into: folder) { report(c.title, (Double(i) + $0) / Double(list.count)) } }
                }
                return list.count == 1 ? last : folder
            }
        }
    }
    private func exportAll(_ f: ChatFormat) {
        guard let chats, let folder = Panels.folder(prompt: "Export Here") else { return }
        let r = session.reader
        Task {
            let book = await session.book()
            model.transfer("Exporting \(chats.count) conversations") { report in
                for (i, c) in chats.enumerated() {
                    guard report(c.title, Double(i) / Double(chats.count)) else { throw CancellationError() }
                    try autoreleasepool { try Export.conversation(c, r.messages(c, book: book), as: f).write(to: SafeName.unique("\(c.title).\(f.ext)", in: folder)) }
                }
                return folder
            }
        }
    }
}

/// Round picture of a chat: the profile photo from the backup, or initials.
struct ChatAvatar: View {
    let chat: Conversation
    let session: BackupSession
    var size: CGFloat = 38
    var body: some View {
        if let p = chat.picture {
            Thumbnail(file: DeviceFile(path: "/\(p.domain)/\(p.path)", isDirectory: false, size: 0, modified: .distantPast), scope: session.backup.id + "avatar", source: session.files, pixels: 160)
                .frame(width: size, height: size).clipShape(.circle).accessibilityHidden(true)
        } else { Avatar(name: chat.title, isGroup: chat.isGroup, size: size) }
    }
}

struct ChatRow: View {
    let chat: Conversation
    let session: BackupSession
    var body: some View {
        HStack(spacing: 10) {
            ChatAvatar(chat: chat, session: session)
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text(chat.title).fontWeight(.medium).lineLimit(1); Spacer(); Text(chat.last.listStamp).font(.caption).foregroundStyle(.secondary) }
                Text(chat.preview).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }.padding(.vertical, 4)
    }
}

enum ThreadTab: String, CaseIterable { case messages = "Messages", media = "Media", documents = "Documents", starred = "Starred", statistics = "Statistics" }

struct ThreadView: View {
    let session: BackupSession, conversation: Conversation
    let focus: Message?
    @Environment(AppModel.self) private var model
    @Local private var tab = Launch.startTab
    @Local private var messages: [Message] = []
    @Local private var hasEarlier = false
    @Local private var loaded = false
    @Local private var target: Int64?
    @Local private var preview: URL?
    @Local private var choosingDate = false
    @Local private var date = Date.now
    private static let page = 300

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ChatAvatar(chat: conversation, session: session, size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(conversation.title).font(.headline).lineLimit(1)
                    Text(conversation.isGroup ? conversation.participants.joined(separator: ", ") : conversation.participants.first ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.help(conversation.participants.joined(separator: "\n"))
                Spacer()
                Text("\(conversation.count.formatted()) messages").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                Button("Go to Date", systemImage: "calendar") { choosingDate = true }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Go to a date")
                    .popover(isPresented: $choosingDate) {
                        VStack { DatePicker("Date", selection: $date, in: ...conversation.last, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden(); Button("Go") { choosingDate = false; tab = .messages; Task { await jump(to: Calendar.current.startOfDay(for: date), id: nil) } }.buttonStyle(.borderedProminent) }.padding(14)
                    }
            }.padding(.horizontal, 16).frame(height: 52)
            Picker("View", selection: $tab) { ForEach(ThreadTab.allCases.filter { conversation.source != .messages || $0 != .starred }, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.bottom, 9)
            Divider()
            switch tab {
            case .messages: thread
            case .media: Ready { await gallery() } content: { PhotoGrid(items: $0, scope: session.backup.id + "chat", source: session.files) }
            case .documents: Ready { await all().filter { !$0.attachments.isEmpty && $0.attachments.contains { !$0.isImage && !$0.isVideo } } } content: { rows($0, empty: "No documents or voice messages") }
            case .starred: Ready { await all().filter(\.isStarred) } content: { rows($0, empty: "No starred messages") }
            case .statistics: Ready { await all() } content: { ChatStatistics(messages: $0) }
            }
        }
        .quickLookPreview($preview)
        .task { if !loaded { if let f = focus { await jump(to: f.date, id: f.id) } else { await earlier(); loaded = true } } }
    }

    @ViewBuilder private var thread: some View {
        if !loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else {
            // Created only once there's content, so it opens exactly at the newest message.
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if hasEarlier { Button("Load Earlier Messages") { Task { await earlier() } }.padding(.vertical, 8) }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { i, m in
                            let previous = i > 0 ? messages[i - 1] : nil
                            VStack(spacing: 0) {
                                if previous == nil || !Calendar.current.isDate(previous!.date, inSameDayAs: m.date) {
                                    Text(m.date.formatted(date: .complete, time: .omitted)).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 16).padding(.bottom, 6)
                                }
                                bubble(m, sender: conversation.isGroup && !m.fromMe && previous?.sender != m.sender)
                            }
                            .padding(.top, previous?.fromMe == m.fromMe ? 0 : 7)
                            .background { if m.id == target { RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.14)).padding(.horizontal, -8) } }
                        }
                    }.padding(.horizontal, 18).padding(.vertical, 12)
                }
                .defaultScrollAnchor(target == nil ? .bottom : .top).defaultScrollAnchor(.top, for: .alignment).background(Color(nsColor: .textBackgroundColor))
                .task(id: target) { if let target { try? await Task.sleep(for: .milliseconds(60)); reader.scrollTo(target, anchor: .center) } }
            }
        }
    }

    private func bubble(_ m: Message, sender: Bool) -> some View { Bubble(message: m, showSender: sender, session: session) { open($0) } }

    private func rows(_ list: [Message], empty: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(list.reversed()) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("\(m.sender), \(m.date.short)").font(.caption).foregroundStyle(.secondary); Button("Show in Chat") { tab = .messages; Task { await jump(to: m.date, id: m.id) } }.buttonStyle(.plain).foregroundStyle(Theme.accent).font(.caption) }
                        bubble(m, sender: false)
                    }
                }
            }.padding(18)
        }
        .background(Color(nsColor: .textBackgroundColor)).overlay { if list.isEmpty { ContentUnavailableView(empty, systemImage: "tray") } }
    }

    private func all() async -> [Message] { let book = await session.book(), c = conversation; return await session.load("thread-" + c.id) { $0.messages(c, book: book) } }

    private func gallery() async -> [PhotoItem] {
        let list = await all(), r = session.reader
        return (try? await offMain {
            list.reversed().flatMap { m in m.attachments.filter { $0.isImage || $0.isVideo }.compactMap { a -> PhotoItem? in
                guard let f = r.file(domain: a.domain, path: a.path) else { return nil }
                return PhotoItem(file: DeviceFile(path: BackupFiles.path(f), isDirectory: false, size: f.size, modified: m.date), date: m.date, isFavorite: m.isStarred, duration: 0)
            } }
        }) ?? []
    }

    private func earlier() async {
        let book = await session.book(), r = session.reader, c = conversation, first = messages.first?.date
        let older = (try? await offMain { r.messages(c, book: book, before: first, limit: Self.page) }) ?? []
        messages = older + messages
        hasEarlier = !older.isEmpty && messages.count < c.count
    }

    /// Loads everything from a point in time onwards, plus some context before it.
    private func jump(to date: Date, id: Int64?) async {
        let book = await session.book(), r = session.reader, c = conversation
        let (before, after) = (try? await offMain { (r.messages(c, book: book, before: date, limit: 100), r.messages(c, book: book, after: date)) }) ?? ([], [])
        let known = Set(before.map(\.id))
        target = nil
        messages = before + after.filter { !known.contains($0.id) }
        hasEarlier = !before.isEmpty && messages.count < c.count
        loaded = true
        target = id ?? after.first?.id ?? messages.last?.id
    }
    private func open(_ a: Attachment) {
        let files = session.files
        Task { do { preview = try await offMain { try files.open("/\(a.domain)/\(a.path)") } } catch { model.error = "This file wasn’t downloaded on the phone, so it isn’t in the backup." } }
    }
}

struct ChatStatistics: View {
    let messages: [Message]
    var body: some View {
        let real = messages.filter { !$0.isNotice }
        let senders = Dictionary(grouping: real, by: \.sender).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        let months = Dictionary(grouping: real) { Calendar.current.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }.map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 }
        let hours = Dictionary(grouping: real) { Calendar.current.component(.hour, from: $0.date) }
        Page {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                figure("Messages", real.count.formatted()); figure("Photos and videos", real.flatMap(\.attachments).filter { $0.isImage || $0.isVideo }.count.formatted())
                figure("Voice messages", real.filter { if case .voice = $0.extra { true } else { false } }.count.formatted()); figure("First message", real.first?.date.formatted(date: .abbreviated, time: .omitted) ?? "")
                figure("Busiest hour", hours.max { $0.value.count < $1.value.count }.map { "\($0.key):00" } ?? "")
            }
            if months.count > 1 {
                SectionTitle("Messages per month")
                Card { Chart(months, id: \.0) { BarMark(x: .value("Month", $0.0, unit: .month), y: .value("Messages", $0.1)).foregroundStyle(Theme.accent) }.frame(height: 180) }
            }
            SectionTitle("Who writes most")
            Card {
                VStack(spacing: 10) {
                    ForEach(senders.prefix(12), id: \.0) { name, n in
                        HStack(spacing: 12) {
                            Text(name).lineLimit(1).frame(width: 130, alignment: .leading)
                            GeometryReader { g in RoundedRectangle(cornerRadius: 4).fill(Theme.accent).frame(width: max(3, g.size.width * Double(n) / Double(senders[0].1))) }.frame(height: 12)
                            Text(n.formatted()).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
    private func figure(_ label: String, _ value: String) -> some View {
        Card(padding: 14) { VStack(alignment: .leading, spacing: 2) { Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7); Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(1) } }
    }
}

/// One player for the whole app, so starting a voice message stops the previous one.
@MainActor @Observable final class VoicePlayer {
    static let shared = VoicePlayer()
    private(set) var playing: String?
    private(set) var progress = 0.0
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ a: Attachment, _ files: BackupFiles) async throws {
        if playing == a.path { player?.stop(); playing = nil; return }
        let url = try await offMain { try files.open("/\(a.domain)/\(a.path)") }
        player?.stop()
        let p = try AVAudioPlayer(contentsOf: url)
        player = p; playing = a.path; progress = 0; p.play()
        Task {
            while player === p, playing == a.path {
                progress = p.duration > 0 ? p.currentTime / p.duration : 0
                if !p.isPlaying { playing = nil; break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

struct Bubble: View {
    let message: Message, showSender: Bool
    let session: BackupSession
    let open: (Attachment) -> Void
    @Environment(AppModel.self) private var model
    var body: some View {
        if message.isNotice { Text(message.text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.vertical, 6).frame(maxWidth: .infinity) } else {
            HStack {
                if message.fromMe { Spacer(minLength: 90) }
                VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 3) {
                    if showSender { Text(message.sender).font(.caption).foregroundStyle(.secondary).padding(.leading, 12) }
                    ForEach(message.attachments, id: \.self) { a in attachment(a) }
                    if message.attachments.isEmpty || !isFile { special }
                    if !message.text.isEmpty { filled { Text(links(message.text)).textSelection(.enabled) } }
                    if !message.reactions.isEmpty { Text(message.reactions.joined(separator: " ")).font(.callout).padding(.horizontal, 7).padding(.vertical, 2).background(Theme.card, in: .capsule).overlay(Capsule().strokeBorder(Theme.line)) }
                    if message.isStarred { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 10).accessibilityLabel("Starred") }
                }
                .help(message.date.formatted(date: .long, time: .shortened))
                if !message.fromMe { Spacer(minLength: 90) }
            }
        }
    }

    private var isFile: Bool { switch message.extra { case .voice, .document, .sticker: true; default: false } }

    private func links(_ s: String) -> AttributedString {
        var out = AttributedString(s)
        guard s.contains("://") || s.contains("www."), let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        for m in d.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            if let u = m.url, let r = Range(m.range, in: s), let a = AttributedString.Index(r.lowerBound, within: out), let b = AttributedString.Index(r.upperBound, within: out) { out[a..<b].link = u; out[a..<b].underlineStyle = .single; if message.fromMe { out[a..<b].foregroundColor = .white } }
        }
        return out
    }

    private func filled(@ViewBuilder _ content: () -> some View) -> some View {
        content().foregroundStyle(message.fromMe ? .white : .primary).padding(.horizontal, 13).padding(.vertical, 8)
            .background(message.fromMe ? AnyShapeStyle(Theme.bubble) : AnyShapeStyle(Color.primary.opacity(0.08)), in: .rect(cornerRadius: 15))
    }

    @ViewBuilder private var special: some View {
        switch message.extra {
        case .deleted: filled { Label("Deleted message", systemImage: "nosign").italic().opacity(0.7) }
        case .contact(let n): filled { Label(n, systemImage: "person.crop.circle") }
        case .location(let la, let lo, let n):
            Button { NSWorkspace.shared.open(URL(string: "https://maps.apple.com/?ll=\(la),\(lo)&q=\(la),\(lo)")!) } label: { filled { Label { VStack(alignment: .leading) { Text(n.isEmpty ? "Shared location" : n); Text("Open in Maps").font(.caption).opacity(0.75) } } icon: { Image(systemName: "mappin.and.ellipse") } } }.buttonStyle(.plain)
        case .link(let t): if t != message.text { filled { Label(t, systemImage: "link") } }
        case .voice: filled { Label("Voice message, not in the backup", systemImage: "waveform").opacity(0.7) }
        case .document(let n): filled { Label(n.isEmpty ? "Document, not in the backup" : n, systemImage: "doc").opacity(0.7) }
        case .sticker: filled { Label("Sticker", systemImage: "face.smiling").opacity(0.7) }
        case nil: EmptyView()
        }
    }

    @ViewBuilder private func attachment(_ a: Attachment) -> some View {
        let file = DeviceFile(path: "/\(a.domain)/\(a.path)", isDirectory: false, size: 0, modified: .distantPast)
        if a.isAudio {
            let voice = VoicePlayer.shared, on = voice.playing == a.path
            Button { Task { do { try await voice.toggle(a, session.files) } catch { model.error = "This recording isn’t in the backup or can’t be played." } } } label: {
                filled {
                    HStack(spacing: 10) {
                        Image(systemName: on ? "pause.fill" : "play.fill").frame(width: 16)
                        Capsule().fill(.primary.opacity(0.2)).frame(width: 130, height: 4).overlay(alignment: .leading) { Capsule().frame(width: 130 * (on ? voice.progress : 0), height: 4) }
                        if case .voice(let s) = message.extra, s > 0 { Text(s.clock).monospacedDigit() } else { Image(systemName: "waveform") }
                    }
                }
            }.buttonStyle(.plain).accessibilityLabel(on ? "Stop voice message" : "Play voice message")
        } else {
            Button { open(a) } label: {
                if message.extra == .sticker { Thumbnail(file: file, scope: session.backup.id + "chat", source: session.files, pixels: 320).frame(width: 120, height: 120).clipShape(.rect(cornerRadius: 10)) }
                else if a.isImage || a.isVideo {
                    Thumbnail(file: file, scope: session.backup.id + "chat", source: session.files, pixels: 640).frame(width: 240, height: 180).clipShape(.rect(cornerRadius: 14))
                        .overlay { if a.isVideo { Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 4) } }
                } else { filled { Label(a.name, systemImage: "doc") } }
            }.buttonStyle(.plain).accessibilityLabel("Attachment \(a.name)")
        }
    }
}
