import SwiftUI
import SatchelCore

extension View {
    /// Takes over the text typed on the search page when the user continues into a section.
    func prefilled(_ text: Binding<String>) -> some View { modifier(Prefill(text: text)) }
}
struct Prefill: ViewModifier {
    @Binding var text: String
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View { content.onAppear { if !model.pendingSearch.isEmpty { text = model.pendingSearch; model.pendingSearch = "" } } }
}

struct BackupStorage: View {
    let session: BackupSession
    @Local private var parts: [(String, Int64)] = []
    var body: some View {
        let total = parts.reduce(0) { $0 + $1.1 }
        let colors: [String: Color] = ["Photos": BackupSection.photos.color, "Messages": BackupSection.messages.color, "WhatsApp": BackupSection.whatsapp.color, "Apps": BackupSection.apps.color, "Other": .gray]
        SplitBar(parts: parts.filter { $0.1 > 0 }.map { ($0.0, $0.1, colors[$0.0] ?? .gray) }, total: total, note: total > 0 ? "\(total.bytes) of data" : "Measuring…")
            .task { parts = await session.load("usage") { $0.usage() } }
    }
}

/// One search over everything in a backup.
struct SearchView: View {
    struct Hit: Identifiable { let id = UUID(); let title, detail: String; let date: Date?; var message: (chat: String, message: Message)? }
    struct Group: Identifiable { let section: BackupSection; let hits: [Hit]; let total: Int; var id: String { section.rawValue } }
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var text = ""
    @Local private var groups: [Group] = []
    @Local private var busy = false
    @FocusState private var focused: Bool

    var body: some View {
        Page {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField("Search messages, people, notes, files and more", text: $text).textFieldStyle(.plain).font(.title2).focused($focused)
                if busy { ProgressView().controlSize(.small) }
            }.padding(16).background(Theme.card, in: .rect(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionTitle(g.section.rawValue); Text(g.total >= 300 ? "300 or more" : g.total.formatted()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Show in \(g.section.rawValue)") { go(g.section) }.controlSize(.small)
                    }
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(g.hits) { h in
                                Button { if let m = h.message { model.pendingMessage = m; model.pendingSearch = ""; model.place = .backup(session.backup.id, g.section) } else { go(g.section) } } label: {
                                    HStack(spacing: 12) {
                                        Tile(symbol: g.section.symbol, color: g.section.color, size: 26)
                                        VStack(alignment: .leading, spacing: 1) { Text(h.title).fontWeight(.medium).lineLimit(1); if !h.detail.isEmpty { Text(h.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) } }
                                        Spacer()
                                        if let d = h.date { Text(d.listStamp).font(.callout).foregroundStyle(.secondary) }
                                    }.padding(.horizontal, 14).padding(.vertical, 8).contentShape(.rect)
                                }.buttonStyle(.plain)
                                if h.id != g.hits.last?.id { Divider().padding(.leading, 52) }
                            }
                        }
                    }
                }
            }
            if text.count < 2 {
                ContentUnavailableView("Search this backup", systemImage: "magnifyingglass", description: Text("Looks through messages, WhatsApp, contacts, notes, calendar, Safari history and file names. Nothing leaves this Mac.")).padding(.top, 60)
            } else if groups.isEmpty && !busy { ContentUnavailableView.search(text: text) }
        }
        .prefilled($text)
        .onAppear { focused = true }
        .task(id: text) { await run() }
    }

    private func go(_ s: BackupSection) { model.pendingSearch = text; model.place = .backup(session.backup.id, s) }

    private func run() async {
        let q = text
        guard q.count > 1 else { groups = []; busy = false; return }
        busy = true
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return }
        var out: [Group] = []
        func add(_ s: BackupSection, _ hits: [Hit]) {
            guard !hits.isEmpty, !Task.isCancelled else { return }
            out.append(Group(section: s, hits: Array(hits.prefix(5)), total: hits.count)); groups = out
        }
        func has(_ s: String...) -> Bool { s.contains { $0.localizedStandardContains(q) } }
        groups = []
        let book = await session.book(), r = session.reader
        add(.contacts, book.contacts.filter { c in has(c.name, c.organization) || (c.phones + c.emails).contains { has($0.value) } }.map { Hit(title: $0.name, detail: $0.phones.first?.value ?? $0.emails.first?.value ?? "", date: nil) })
        for (source, section) in [(Chat.messages, BackupSection.messages), (.whatsapp, .whatsapp), (.business, .business)] {
            let chats = await session.chats(source)
            let found = (try? await offMain { r.searchMessages(q, in: chats, book: book) }) ?? []
            add(section, found.map { Hit(title: $0.0.title, detail: $0.1.text, date: $0.1.date, message: ($0.0.id, $0.1)) })
            if Task.isCancelled { return }
        }
        add(.notes, await session.notes().filter { has($0.title, $0.body) }.map { Hit(title: $0.title, detail: $0.folder, date: $0.modified) })
        add(.calendar, await session.events().filter { has($0.title, $0.location) }.map { Hit(title: $0.title, detail: $0.location, date: $0.start) })
        add(.safari, await session.history().filter { has($0.title, $0.url) }.map { Hit(title: $0.title.isEmpty ? $0.url : $0.title, detail: $0.url, date: $0.date) })
        add(.files, ((try? await offMain { r.search(q, limit: 300) }) ?? []).map { Hit(title: $0.name, detail: $0.domain, date: nil) })
        if !Task.isCancelled { busy = false }
    }
}
