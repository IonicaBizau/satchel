import Foundation
import zlib

/// Core Data and Messages count from 2001; newer Messages databases use nanoseconds.
func appleDate(_ v: Double) -> Date {
    v == 0 ? .distantPast : Date(timeIntervalSinceReferenceDate: abs(v) > 1e12 ? v / 1e9 : v)
}

extension BackupReader {
    // MARK: Contacts

    public func contacts() -> [Contact] {
        guard let db = database(domain: "HomeDomain", path: "Library/AddressBook/AddressBook.sqlitedb") else { return [] }
        func clean(_ label: String?) -> String {
            (label ?? "").replacingOccurrences(of: "_$!<", with: "").replacingOccurrences(of: ">!$_", with: "").lowercased()
        }
        var people: [Int64: Contact] = [:], order: [Int64] = []
        try? db.each("SELECT ROWID, First, Last, Organization, JobTitle, Note, Birthday FROM ABPerson ORDER BY COALESCE(Last, First, Organization) COLLATE NOCASE") { r in
            // Birthdays are stored as text holding seconds since 2001.
            let birthday = r.text(6).flatMap(Double.init).map { Date(timeIntervalSinceReferenceDate: $0) }
            people[r.int(0)] = Contact(id: r.int(0), first: r.text(1) ?? "", last: r.text(2) ?? "", organization: r.text(3) ?? "",
                                       jobTitle: r.text(4) ?? "", note: r.text(5) ?? "", birthday: birthday)
            order.append(r.int(0))
        }
        var addresses: [Int64: [String: String]] = [:]
        try? db.each("SELECT e.parent_id, k.value, e.value FROM ABMultiValueEntry e JOIN ABMultiValueEntryKey k ON k.ROWID = e.key") { r in
            addresses[r.int(0), default: [:]][(r.text(1) ?? "").lowercased()] = r.text(2) ?? ""
        }
        try? db.each("SELECT m.record_id, m.property, m.value, l.value, m.UID FROM ABMultiValue m LEFT JOIN ABMultiValueLabel l ON l.ROWID = m.label ORDER BY m.UID") { r in
            let id = r.int(0), label = clean(r.text(3))
            if r.int(1) == 5 {
                guard let a = addresses[r.int(4)] else { return }
                let line = ["street", "city", "state", "zip", "country"].compactMap { a[$0] }.filter { !$0.isEmpty }.joined(separator: ", ")
                people[id]?.addresses.append(.init(label: label, value: line))
                return
            }
            guard let text = r.text(2) else { return }
            let value = Contact.Value(label: label, value: text)
            switch r.int(1) {
            case 3: people[id]?.phones.append(value)
            case 4: people[id]?.emails.append(value)
            case 22: people[id]?.urls.append(value)
            default: break
            }
        }
        return order.compactMap { people[$0] }
    }

    // MARK: Messages

    private var sms: Database? { database(domain: "HomeDomain", path: "Library/SMS/sms.db") }

    public func conversations(_ source: Chat, book: ContactBook) -> [Conversation] {
        source == .messages ? smsConversations(book) : whatsAppConversations(source, book)
    }

    private func smsConversations(_ book: ContactBook) -> [Conversation] {
        guard let db = sms else { return [] }
        var people: [Int64: [String]] = [:]
        try? db.each("SELECT j.chat_id, h.id FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id") { people[$0.int(0), default: []].append($0.text(1) ?? "") }
        struct Part { let row: Int64; let identifier, name, service: String; let count: Int; let last: Double; let lastID: Int64 }
        // SQLite returns the bare columns from the row that supplied MAX(), i.e. the newest message.
        let hasDate = db.columns("chat_message_join").contains("message_date")
        let sql = hasDate
            ? "SELECT c.ROWID, c.chat_identifier, c.display_name, c.service_name, COUNT(*), MAX(j.message_date), j.message_id FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID GROUP BY c.ROWID"
            : "SELECT c.ROWID, c.chat_identifier, c.display_name, c.service_name, COUNT(*), MAX(m.date), m.ROWID FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id GROUP BY c.ROWID"
        let parts = (try? db.rows(sql) { r in
            Part(row: r.int(0), identifier: r.text(1) ?? "", name: r.text(2) ?? "", service: r.text(3) ?? "", count: Int(r.int(4)), last: r.double(5), lastID: r.int(6))
        }) ?? []
        // Reactions are stored as messages of their own; they shouldn't be counted or shown as the latest one.
        let hasReactions = db.columns("message").contains("associated_message_type")
        var reactions: [Int64: Int] = [:]
        if hasReactions {
            try? db.each("SELECT j.chat_id, COUNT(*) FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID WHERE m.associated_message_type >= 2000 GROUP BY j.chat_id") { reactions[$0.int(0)] = Int($0.int(1)) }
        }
        let latest = hasReactions && hasDate
            ? "SELECT m.text, m.attributedBody, m.cache_has_attachments FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id WHERE j.chat_id = ? AND m.associated_message_type < 2000 ORDER BY j.message_date DESC LIMIT 1"
            : "SELECT text, attributedBody, cache_has_attachments FROM message WHERE ROWID = ?"
        // The same person can have separate SMS and iMessage chats; show them as one conversation.
        return Dictionary(grouping: parts, by: \.identifier).map { identifier, group in
            let newest = group.max { $0.last < $1.last }!
            var members: [String] = []
            for p in group { for a in people[p.row] ?? [] where !members.contains(a) { members.append(a) } }
            if members.isEmpty { members = [identifier] }
            let named = group.first { !$0.name.isEmpty }?.name
            let preview = (try? db.rows(latest, [hasReactions && hasDate ? newest.row : newest.lastID]) { r in
                let t = Self.body(r.text(0), r.data(1))
                return t.isEmpty && r.int(2) != 0 ? "Attachment" : t
            })?.first ?? ""
            return Conversation(id: "m-" + identifier, source: .messages, title: named ?? members.map(book.name).joined(separator: ", "), participants: members,
                                service: newest.service, last: appleDate(newest.last), preview: preview, count: group.reduce(0) { $0 + $1.count - (reactions[$1.row] ?? 0) }, rowIDs: group.map(\.row))
        }.sorted { $0.last > $1.last }
    }

    /// Newer iOS versions leave `text` empty and keep the message only in the archived attributed string.
    static func body(_ text: String?, _ archive: Data?) -> String {
        let raw = text.flatMap { $0.isEmpty ? nil : $0 } ?? archive.flatMap(typedStreamText) ?? ""
        return raw.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads the first NSString out of a "typedstream" archive.
    public static func typedStreamText(_ data: Data) -> String? {
        guard let marker = data.range(of: Data("NSString".utf8)) else { return nil }
        let b = [UInt8](data[marker.upperBound...])
        guard let plus = b.prefix(16).firstIndex(of: 0x2B) else { return nil }
        var i = plus + 1, length = 0
        guard i < b.count else { return nil }
        switch b[i] {
        case 0x81 where i + 2 < b.count: length = Int(b[i+1]) | Int(b[i+2]) << 8; i += 3
        case 0x82 where i + 4 < b.count: length = (0..<4).reduce(0) { $0 | Int(b[i+1+$1]) << (8 * $1) }; i += 5
        default: length = Int(b[i]); i += 1
        }
        guard length >= 0, length <= b.count - i else { return nil }
        return String(decoding: b[i..<i+length], as: UTF8.self)
    }

    /// Newest `limit` messages older than `before` and not older than `after`, in chronological order.
    public func messages(_ c: Conversation, book: ContactBook, before: Date? = nil, after: Date? = nil, limit: Int = .max) -> [Message] {
        c.source == .messages ? smsMessages(c, book, before, after, limit) : whatsAppMessages(c, book, before, after, limit)
    }

    private func smsMessages(_ c: Conversation, _ book: ContactBook, _ before: Date?, _ after: Date?, _ limit: Int) -> [Message] {
        guard let db = sms else { return [] }
        let ids = c.rowIDs.map(String.init).joined(separator: ",")
        let nanos = db.scalar("SELECT MAX(date) > 1000000000000 FROM message") == 1
        let columns = db.columns("message")
        // The join table's own date is indexed per chat, so a page costs the same in a short or a huge conversation.
        let when = db.columns("chat_message_join").contains("message_date") ? "j.message_date" : "m.date"
        let emoji = columns.contains("associated_message_emoji") ? "m.associated_message_emoji" : "NULL"
        let assoc = columns.contains("associated_message_type") ? "m.associated_message_type, m.associated_message_guid" : "0, NULL"
        var out: [Message] = [], position: [String: Int] = [:], reactions: [(target: String, who: String, type: Int64, emoji: String?)] = []
        var args: [Any?] = []
        var clause = ""
        if let before { clause += " AND \(when) < ?"; args.append(Int64(before.timeIntervalSinceReferenceDate * (nanos ? 1e9 : 1))) }
        if let after { clause += " AND \(when) >= ?"; args.append(Int64((after.timeIntervalSinceReferenceDate * (nanos ? 1e9 : 1)).rounded(.down)) - 1) }
        args.append(limit)
        let sql = """
        SELECT * FROM (SELECT m.ROWID, m.guid, m.text, m.attributedBody, m.date, m.is_from_me, h.id, m.service, m.item_type, m.group_title, \(emoji), \(assoc)
        FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE j.chat_id IN (\(ids))\(clause) ORDER BY \(when) DESC LIMIT ?) ORDER BY 5
        """
        try? db.each(sql, args) { r in
            let fromMe = r.int(5) != 0
            let sender = fromMe ? "Me" : book.name(r.text(6) ?? c.participants.first ?? "")
            let type = r.int(11)
            if type >= 2000 {
                // Targets look like "p:0/GUID" or "bp:GUID".
                if let t = r.text(12) { reactions.append((String(t.suffix(36)), sender, type, r.text(10))) }
                return
            }
            var m = Message(id: r.int(0), date: appleDate(r.double(4)), text: Self.body(r.text(2), r.data(3)), fromMe: fromMe, sender: sender, service: r.text(7) ?? "")
            if r.int(8) != 0 {
                m = Message(id: m.id, date: m.date, text: r.text(9).map { "\(sender) named the conversation “\($0)”" } ?? "\(sender) changed the conversation", fromMe: fromMe, sender: sender, service: m.service)
                m.isNotice = true
            }
            position[String((r.text(1) ?? "").suffix(36))] = out.count
            out.append(m)
        }
        if let before, columns.contains("associated_message_type") {
            // Someone may react much later, so newer pages can hold reactions to this one.
            try? db.each("""
            SELECT m.associated_message_guid, m.is_from_me, h.id, m.associated_message_type, \(emoji) FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id IN (\(ids)) AND \(when) >= ? AND m.associated_message_type >= 2000 ORDER BY m.date
            """, [Int64(before.timeIntervalSinceReferenceDate * (nanos ? 1e9 : 1))]) { r in
                if let t = r.text(0) { reactions.append((String(t.suffix(36)), r.int(1) != 0 ? "Me" : book.name(r.text(2) ?? c.participants.first ?? ""), r.int(3), r.text(4))) }
            }
        }
        // Each person has one reaction per message: a later one replaces it, and the 3000 range takes it back.
        var current: [String: [(who: String, symbol: String)]] = [:]
        for t in reactions where position[t.target] != nil {
            current[t.target, default: []].removeAll { $0.who == t.who }
            if t.type < 3000 { current[t.target]!.append((t.who, t.emoji ?? [2000: "❤️", 2001: "👍", 2002: "👎", 2003: "😂", 2004: "‼️", 2005: "❓"][t.type] ?? "💬")) }
        }
        for (target, list) in current { out[position[target]!].reactions = list.map(\.symbol) }
        guard !out.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: out.enumerated().map { ($1.id, $0) })
        let wanted = out.count <= 1000 ? out.map { String($0.id) }.joined(separator: ",") : "SELECT message_id FROM chat_message_join WHERE chat_id IN (\(ids))"
        try? db.each("""
        SELECT j.message_id, a.filename, a.mime_type, a.transfer_name FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
        WHERE j.message_id IN (\(wanted))
        """) { r in
            guard let i = byID[r.int(0)], let filename = r.text(1), let lib = filename.range(of: "Library/SMS/") else { return }
            let path = String(filename[lib.lowerBound...])
            out[i].attachments.append(Attachment(name: r.text(3) ?? (path as NSString).lastPathComponent, mime: r.text(2) ?? "", domain: "MediaDomain", path: path))
        }
        return out.filter { !$0.text.isEmpty || !$0.attachments.isEmpty }
    }

    // MARK: WhatsApp

    private func whatsAppDomain(_ s: Chat) -> String {
        s == .business ? "AppDomainGroup-group.net.whatsapp.WhatsAppSMB.shared" : "AppDomainGroup-group.net.whatsapp.WhatsApp.shared"
    }
    private func whatsApp(_ s: Chat) -> Database? { database(domain: whatsAppDomain(s), path: "ChatStorage.sqlite") }

    /// "447700900321@s.whatsapp.net" → "+447700900321". Newer "@lid" addresses are opaque and hide the number.
    static func phone(_ jid: String?) -> String? {
        guard let jid, jid.hasSuffix("@s.whatsapp.net"), let n = jid.split(separator: "@").first, n.allSatisfy(\.isNumber) else { return nil }
        return "+" + n
    }

    private func whatsAppConversations(_ source: Chat, _ book: ContactBook) -> [Conversation] {
        guard let db = whatsApp(source) else { return [] }
        let domain = whatsAppDomain(source)
        var members: [Int64: [String]] = [:]
        let push = whatsAppPushNames(db)
        try? db.each("SELECT ZCHATSESSION, ZCONTACTNAME, ZMEMBERJID FROM ZWAGROUPMEMBER") { r in members[r.int(0), default: []].append(Self.person(r.text(1), r.text(2), book, push)) }
        // Pictures are stored as "<number>-<time>.jpg" with a small ".thumb" twin; the last one in order is the newest.
        var pictures: [String: String] = [:]
        for f in files(domain: domain, under: "Media/Profile").sorted(by: { $0.path < $1.path }) {
            let stem = (f.name as NSString).deletingPathExtension
            let key = f.name.contains("@") ? String(stem.split(separator: "@")[0]) : stem.contains("-") ? String(stem[..<stem.lastIndex(of: "-")!]) : stem
            pictures[key] = f.path
        }
        let columns = db.columns("ZWACHATSESSION")
        let archived = columns.contains("ZARCHIVED") ? "s.ZARCHIVED" : "0", type = columns.contains("ZSESSIONTYPE") ? "s.ZSESSIONTYPE" : "0"
        return (try? db.rows("""
        SELECT s.Z_PK, s.ZPARTNERNAME, s.ZCONTACTJID, COUNT(m.Z_PK), MAX(m.ZMESSAGEDATE), m.ZTEXT, m.ZMESSAGETYPE, \(archived), \(type)
        FROM ZWACHATSESSION s JOIN ZWAMESSAGE m ON m.ZCHATSESSION = s.Z_PK GROUP BY s.Z_PK ORDER BY 5 DESC
        """) { r in
            let jid = r.text(2) ?? "", group = jid.hasSuffix("@g.us"), id = jid.split(separator: "@").first.map(String.init) ?? ""
            var title = r.text(1) ?? ""
            if title.isEmpty { title = Self.person(nil, jid, book, push) }
            // Session type 3 collects status updates.
            if r.int(8) == 3 || jid == "status@broadcast" { title = "Status updates" + (r.text(1).map { ": \($0)" } ?? "") }
            let preview = r.text(5).flatMap { $0.isEmpty ? nil : $0 } ?? Self.kindName(r.int(6))
            var c = Conversation(id: "\(source.rawValue)-\(r.int(0))", source: source, title: title, participants: group ? members[r.int(0)] ?? [] : [Self.phone(jid) ?? title],
                                 service: source.title, last: appleDate(r.double(4)), preview: preview, count: Int(r.int(3)), rowIDs: [r.int(0)])
            c.isGroupChat = group
            c.isArchived = r.int(7) != 0
            c.picture = pictures[id].map { Attachment(name: "\(id).jpg", mime: "image/jpeg", domain: domain, path: $0) }
            return c
        }) ?? []
    }

    private func whatsAppPushNames(_ db: Database) -> [String: String] {
        var names: [String: String] = [:]
        if db.hasTable("ZWAPROFILEPUSHNAME") { try? db.each("SELECT ZJID, ZPUSHNAME FROM ZWAPROFILEPUSHNAME") { names[$0.text(0) ?? ""] = $0.text(1) } }
        return names
    }

    static func person(_ name: String?, _ jid: String?, _ book: ContactBook, _ push: [String: String]) -> String {
        let number = phone(jid)
        return number.flatMap(book.known) ?? name.flatMap { $0.isEmpty ? nil : $0 } ?? jid.flatMap { push[$0] } ?? number ?? "Unknown"
    }

    static func kindName(_ t: Int64) -> String {
        [1: "Photo", 2: "Video", 3: "Voice message", 4: "Contact", 5: "Location", 7: "Link", 8: "Document", 11: "GIF", 14: "Deleted message", 15: "Sticker"][t] ?? "Message"
    }

    private func whatsAppMessages(_ c: Conversation, _ book: ContactBook, _ before: Date?, _ after: Date?, _ limit: Int) -> [Message] {
        guard let db = whatsApp(c.source), let id = c.rowIDs.first else { return [] }
        let domain = whatsAppDomain(c.source), push = c.isGroup ? whatsAppPushNames(db) : [:]
        // WhatsApp adds columns over time; missing ones read as NULL instead of failing the whole query.
        let mc = db.columns("ZWAMESSAGE"), ac = db.columns("ZWAMEDIAITEM")
        func m(_ n: String) -> String { mc.contains(n) ? "m." + n : "NULL" }
        func a(_ n: String) -> String { ac.contains(n) ? "a." + n : "NULL" }
        var args: [Any?] = [id], clause = ""
        if let before { clause += " AND m.ZMESSAGEDATE < ?"; args.append(before.timeIntervalSinceReferenceDate) }
        if let after { clause += " AND m.ZMESSAGEDATE >= ?"; args.append(after.timeIntervalSinceReferenceDate) }
        args.append(limit)
        return (try? db.rows("""
        SELECT * FROM (SELECT m.Z_PK, m.ZTEXT, m.ZMESSAGEDATE, m.ZISFROMME, g.ZCONTACTNAME, g.ZMEMBERJID, m.ZMESSAGETYPE, a.ZMEDIALOCALPATH,
        \(m("ZSTARRED")), \(a("ZTITLE")), \(a("ZMOVIEDURATION")), \(a("ZLATITUDE")), \(a("ZLONGITUDE")), \(a("ZVCARDNAME"))
        FROM ZWAMESSAGE m LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK = m.ZGROUPMEMBER LEFT JOIN ZWAMEDIAITEM a ON a.Z_PK = m.ZMEDIAITEM
        WHERE m.ZCHATSESSION = ?\(clause) ORDER BY m.ZMESSAGEDATE DESC, m.Z_PK DESC LIMIT ?) ORDER BY 3, 1
        """, args) { r in
            let fromMe = r.int(3) != 0, type = r.int(6), title = r.text(9) ?? ""
            let member = r.text(4) == nil && r.text(5) == nil ? nil : Self.person(r.text(4), r.text(5), book, push)
            var text = r.text(1) ?? ""
            // Captions live with the media, not with the message.
            if text.isEmpty, [1, 2, 11].contains(type) { text = title }
            if [7, 8, 15].contains(type), text.isEmpty, type == 7 { text = title }
            var out = Message(id: r.int(0), date: appleDate(r.double(2)), text: text, fromMe: fromMe, sender: fromMe ? "Me" : member ?? c.title, service: c.service)
            out.isNotice = type == 6
            out.isStarred = r.int(8) != 0
            if let path = r.text(7), !path.isEmpty {
                let name = type == 8 && !title.isEmpty ? title : (path as NSString).lastPathComponent
                // The folder prefix is implied, and some versions already include it.
                out.attachments = [Attachment(name: name, mime: "", domain: domain, path: path.hasPrefix("Message/") ? path : "Message/" + path.drop { $0 == "/" })]
            }
            switch type {
            case 3: out.extra = .voice(seconds: r.double(10))
            case 4: out.extra = .contact(r.text(13) ?? text); out = out.with(text: "")
            case 5: out.extra = .location(latitude: r.double(11), longitude: r.double(12), name: r.text(13) ?? title); out.attachments = []
            case 7: out.extra = title.isEmpty ? nil : .link(title: title); out.attachments = []
            case 8: out.extra = .document(title)
            case 14: out.extra = .deleted; out = out.with(text: "")
            case 15: out.extra = .sticker
            default: break
            }
            return out.text.isEmpty && out.attachments.isEmpty && out.extra == nil ? nil : out
        }) ?? []
    }

    /// Searches every conversation. Decoding is needed because modern messages aren't stored as plain text.
    public func searchMessages(_ needle: String, in conversations: [Conversation], book: ContactBook, limit: Int = 300) -> [(Conversation, Message)] {
        guard !conversations.isEmpty else { return [] }
        let key = conversations.map { "\($0.id)" }.joined(separator: ",") as NSString
        // One caller builds the index while others wait for it, instead of each reading every message.
        indexLock.lock(); defer { indexLock.unlock() }
        let index = indexes.object(forKey: key) ?? {
            let new = MessageIndex(conversations.flatMap { c in messages(c, book: book).map { (c, $0) } })
            indexes.setObject(new, forKey: key)
            return new
        }()
        return index.search(needle, limit: limit)
    }

    /// Bytes per kind of data: photos, message attachments, WhatsApp, other apps, everything else.
    public func usage() -> [(String, Int64)] {
        var sums = [Int64](repeating: 0, count: 5)
        try? eachFile { f in
            let d = f.domain
            let i = d == "CameraRollDomain" ? 0 : d.contains("whatsapp") || d.contains("WhatsApp") ? 2 : d.hasPrefix("AppDomain") ? 3 : f.path.hasPrefix("Library/SMS/") ? 1 : 4
            sums[i] += f.size
            return !Task.isCancelled
        }
        return Array(zip(["Photos", "Messages", "WhatsApp", "Apps", "Other"], sums))
    }

    // MARK: Phone

    public func calls(book: ContactBook) -> [Call] {
        guard let db = database(domain: "HomeDomain", path: "Library/CallHistoryDB/CallHistory.storedata") else { return [] }
        let name = db.columns("ZCALLRECORD").contains("ZNAME") ? "ZNAME" : "NULL"
        return (try? db.rows("SELECT Z_PK, ZADDRESS, ZDATE, ZDURATION, ZORIGINATED, ZANSWERED, ZCALLTYPE, ZSERVICE_PROVIDER, \(name) FROM ZCALLRECORD ORDER BY ZDATE DESC") { r in
            let address = r.text(1) ?? "", provider = r.text(7) ?? ""
            let kind = switch r.int(6) {
            case 8: "FaceTime Video"
            case 16: "FaceTime Audio"
            default: provider.isEmpty || provider.hasPrefix("com.apple.") ? "Phone" : (provider.split(separator: ".").last.map(String.init) ?? provider)
            }
            let direction: Call.Direction = r.int(4) != 0 ? .outgoing : r.int(5) != 0 ? .incoming : .missed
            return Call(id: r.int(0), address: address.isEmpty ? "No caller ID" : address, name: book.known(address) ?? r.text(8) ?? "", kind: kind,
                        date: appleDate(r.double(2)), duration: r.double(3), direction: direction)
        }) ?? []
    }

    public func voicemails(book: ContactBook) -> [Voicemail] {
        guard let db = database(domain: "HomeDomain", path: "Library/Voicemail/voicemail.db") else { return [] }
        return (try? db.rows("SELECT ROWID, sender, date, duration, trashed_date FROM voicemail ORDER BY date DESC") { r in
            let sender = r.text(1) ?? ""
            return Voicemail(id: r.int(0), sender: sender, name: book.name(sender), date: Date(timeIntervalSince1970: r.double(2)), duration: r.double(3),
                             isDeleted: r.int(4) != 0, file: file(domain: "HomeDomain", path: "Library/Voicemail/\(r.int(0)).amr"))
        }) ?? []
    }

    public func recordings() -> [Recording] {
        let places = [("AppDomainGroup-group.com.apple.VoiceMemos.shared", "Recordings", "CloudRecordings.db"), ("MediaDomain", "Media/Recordings", "CloudRecordings.db"), ("MediaDomain", "Media/Recordings", "Recordings.db")]
        for (domain, folder, name) in places {
            guard let db = database(domain: domain, path: folder + "/" + name) else { continue }
            let table = db.hasTable("ZCLOUDRECORDING") ? "ZCLOUDRECORDING" : "ZRECORDING"
            let columns = db.columns(table)
            let titles = ["ZENCRYPTEDTITLE", "ZCUSTOMLABEL"].filter(columns.contains) + ["ZPATH"]
            guard columns.contains("ZPATH") else { continue }
            return (try? db.rows("SELECT Z_PK, COALESCE(\(titles.joined(separator: ", ")), ''), ZDATE, ZDURATION, ZPATH FROM \(table) ORDER BY ZDATE DESC") { r in
                let base = ((r.text(4) ?? "") as NSString).lastPathComponent
                return Recording(id: r.int(0), title: r.text(1) ?? base, date: appleDate(r.double(2)), duration: r.double(3), file: file(domain: domain, path: folder + "/" + base))
            }) ?? []
        }
        return []
    }

    // MARK: Notes

    public func notes() -> [Note] {
        guard let db = database(domain: "AppDomainGroup-group.com.apple.notes", path: "NoteStore.sqlite") else { return [] }
        let table = "ZICCLOUDSYNCINGOBJECT", columns = db.columns(table)
        guard columns.contains("ZTITLE1") else { return [] }
        let locked = columns.contains("ZISPASSWORDPROTECTED") ? "n.ZISPASSWORDPROTECTED" : "0"
        let deleted = columns.contains("ZMARKEDFORDELETION") ? "COALESCE(n.ZMARKEDFORDELETION, 0) = 0" : "1"
        return (try? db.rows("""
        SELECT n.Z_PK, n.ZTITLE1, f.ZTITLE2, n.ZMODIFICATIONDATE1, d.ZDATA, \(locked) FROM \(table) n
        JOIN ZICNOTEDATA d ON d.ZNOTE = n.Z_PK LEFT JOIN \(table) f ON f.Z_PK = n.ZFOLDER WHERE \(deleted) ORDER BY n.ZMODIFICATIONDATE1 DESC
        """) { r in
            let isLocked = r.int(5) != 0
            let body = isLocked ? "" : r.data(4).flatMap(Gzip.inflate).flatMap(Self.noteText) ?? ""
            return Note(id: r.int(0), title: r.text(1) ?? "Untitled", folder: r.text(2) ?? "Notes", body: body, modified: appleDate(r.double(3)), isLocked: isLocked)
        }) ?? []
    }

    /// Note text lives at protobuf path 2.3.2.
    static func noteText(_ data: Data) -> String? {
        guard let document = Protobuf.field(2, in: data), let note = Protobuf.field(3, in: document), let text = Protobuf.field(2, in: note) else { return nil }
        return String(decoding: text, as: UTF8.self).replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    // MARK: Safari and Calendar

    private func safari(_ name: String) -> Database? {
        database(domain: "AppDomain-com.apple.mobilesafari", path: "Library/Safari/" + name) ?? database(domain: "HomeDomain", path: "Library/Safari/" + name)
    }

    public func history() -> [Visit] {
        (try? safari("History.db")?.rows("SELECT v.id, v.title, i.url, v.visit_time FROM history_visits v JOIN history_items i ON i.id = v.history_item ORDER BY v.visit_time DESC") { r in
            Visit(id: r.int(0), title: r.text(1) ?? "", url: r.text(2) ?? "", date: appleDate(r.double(3)))
        }) ?? []
    }

    public func bookmarks() -> [Bookmark] {
        (try? safari("Bookmarks.db")?.rows("SELECT b.id, b.title, b.url, p.title FROM bookmarks b LEFT JOIN bookmarks p ON p.id = b.parent WHERE b.type = 0 AND b.url <> '' ORDER BY p.title, b.title") { r in
            let folder = r.text(3) ?? ""
            let names = ["BookmarksBar": "Favourites", "BookmarksMenu": "Bookmarks Menu", "com.apple.ReadingList": "Reading List", "Root": "Bookmarks"]
            return Bookmark(id: r.int(0), title: r.text(1) ?? "", url: r.text(2) ?? "", folder: names[folder] ?? folder)
        }) ?? []
    }

    public func events() -> [CalendarEvent] {
        guard let db = database(domain: "HomeDomain", path: "Library/Calendar/Calendar.sqlitedb") else { return [] }
        return (try? db.rows("""
        SELECT i.ROWID, i.summary, c.title, l.title, i.description, i.start_date, i.end_date, i.all_day FROM CalendarItem i
        LEFT JOIN Calendar c ON c.ROWID = i.calendar_id LEFT JOIN Location l ON l.ROWID = i.location_id WHERE i.start_date IS NOT NULL ORDER BY i.start_date DESC
        """) { r in
            CalendarEvent(id: r.int(0), title: r.text(1) ?? "Untitled", calendar: r.text(2) ?? "", location: r.text(3) ?? "", notes: r.text(4) ?? "",
                          start: appleDate(r.double(5)), end: appleDate(r.double(6)), allDay: r.int(7) != 0)
        }) ?? []
    }

    // MARK: Photos and apps

    public func photos() -> [Photo] {
        struct Info { let date: Date; let favorite: Bool; let duration: Double; let hidden: Bool }
        var info: [String: Info] = [:]
        if let db = database(domain: "CameraRollDomain", path: "Media/PhotoData/Photos.sqlite") {
            // The table was renamed in iOS 14.
            let table = db.hasTable("ZASSET") ? "ZASSET" : "ZGENERICASSET"
            try? db.each("SELECT ZDIRECTORY, ZFILENAME, ZDATECREATED, ZFAVORITE, ZDURATION, ZTRASHEDSTATE FROM \(table)") { r in
                info["Media/\(r.text(0) ?? "")/\(r.text(1) ?? "")"] = Info(date: appleDate(r.double(2)), favorite: r.int(3) != 0, duration: r.double(4), hidden: r.int(5) != 0)
            }
        }
        let kinds: Set = ["jpg", "jpeg", "heic", "heif", "png", "gif", "webp", "dng", "tif", "tiff", "mov", "mp4", "m4v"]
        return files(domain: "CameraRollDomain", under: "Media/DCIM").compactMap { f in
            guard kinds.contains((f.name as NSString).pathExtension.lowercased()) else { return nil }
            let i = info[f.path]
            if i?.hidden == true { return nil }
            return Photo(file: f, date: i?.date ?? f.modified, isFavorite: i?.favorite ?? false, duration: i?.duration ?? 0)
        }.sorted { $0.date > $1.date }
    }

    public func apps() -> [BackupApp] {
        var usage: [String: (Int, Int64)] = [:]
        try? manifest.each("SELECT domain, file FROM Files WHERE domain >= 'AppDomain-' AND domain < 'AppDomain.' AND flags = 1") { r in
            guard let domain = r.text(0) else { return }
            let size = r.data(1).map { FileMeta($0).size } ?? 0
            usage[String(domain.dropFirst("AppDomain-".count)), default: (0, 0)].0 += 1
            usage[String(domain.dropFirst("AppDomain-".count))]!.1 += size
        }
        for id in backup.apps where usage[id] == nil { usage[id] = (0, 0) }
        return usage.map { BackupApp(id: $0.key, files: $0.value.0, bytes: $0.value.1) }.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) }
    }
}

enum Protobuf {
    /// First length-delimited value of a field.
    static func field(_ wanted: UInt64, in data: Data) -> Data? {
        let b = [UInt8](data)
        var i = 0
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]; i += 1
                v |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let tag = varint() else { return nil }
            switch tag & 7 {
            case 0: guard varint() != nil else { return nil }
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let n = varint(), n <= UInt64(b.count - i) else { return nil }
                if tag >> 3 == wanted { return Data(b[i..<i + Int(n)]) }
                i += Int(n)
            default: return nil
            }
        }
        return nil
    }
}

public enum Gzip {
    public static func inflate(_ data: Data) -> Data? { process(data, compress: false) }
    public static func deflate(_ data: Data) -> Data? { process(data, compress: true) }

    private static func process(_ data: Data, compress: Bool) -> Data? {
        var s = z_stream()
        let size = Int32(MemoryLayout<z_stream>.size)
        let ready = compress ? deflateInit2_(&s, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size) : inflateInit2_(&s, 47, ZLIB_VERSION, size)
        guard ready == Z_OK else { return nil }
        defer { _ = compress ? deflateEnd(&s) : inflateEnd(&s) }
        var input = [UInt8](data), out = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        return input.withUnsafeMutableBufferPointer { p -> Data? in
            s.next_in = p.baseAddress; s.avail_in = UInt32(p.count)
            while true {
                let capacity = chunk.count
                let status = chunk.withUnsafeMutableBufferPointer { c -> Int32 in
                    s.next_out = c.baseAddress; s.avail_out = UInt32(capacity)
                    return compress ? zlib.deflate(&s, Z_FINISH) : zlib.inflate(&s, Z_NO_FLUSH)
                }
                out.append(contentsOf: chunk[0..<(capacity - Int(s.avail_out))])
                if status == Z_STREAM_END { return out }
                // 256 MB is far beyond any real note; stop decompression bombs.
                guard status == Z_OK, out.count < 1 << 28 else { return nil }
            }
        }
    }
}
