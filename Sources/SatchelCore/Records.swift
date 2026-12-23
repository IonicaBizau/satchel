import Foundation

public enum Chat: String, Sendable, CaseIterable {
    case messages, whatsapp, business
    public var title: String { self == .messages ? "Messages" : self == .whatsapp ? "WhatsApp" : "WhatsApp Business" }
}

/// What a message carries besides plain text.
public enum Extra: Hashable, Sendable {
    case voice(seconds: Double), sticker, document(String), location(latitude: Double, longitude: Double, name: String), contact(String), link(title: String), deleted
}

public struct Attachment: Hashable, Sendable {
    public let name, mime, domain, path: String
    public var isImage: Bool { mime.hasPrefix("image/") || ["jpg", "jpeg", "png", "heic", "gif", "webp"].contains((name as NSString).pathExtension.lowercased()) }
    public var isAudio: Bool { mime.hasPrefix("audio/") || ["opus", "m4a", "amr", "caf", "mp3", "aac"].contains((name as NSString).pathExtension.lowercased()) }
    public var isVideo: Bool { mime.hasPrefix("video/") || ["mov", "mp4", "m4v"].contains((name as NSString).pathExtension.lowercased()) }
}

public struct Conversation: Identifiable, Hashable, Sendable {
    public let id: String
    public let source: Chat
    public let title: String
    public let participants: [String]
    public let service: String
    public let last: Date
    public let preview: String
    public let count: Int
    public let rowIDs: [Int64]
    public var isArchived = false
    /// Profile picture, when the backup has one.
    public var picture: Attachment?
    public var isGroupChat = false
    public var isGroup: Bool { isGroupChat || participants.count > 1 }
}

public struct Message: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let date: Date
    public let text: String
    public let fromMe: Bool
    public let sender: String
    public let service: String
    public var attachments: [Attachment] = []
    public var reactions: [String] = []
    public var isNotice = false
    public var isStarred = false
    public var extra: Extra?

    public init(id: Int64, date: Date, text: String, fromMe: Bool, sender: String, service: String) {
        self.id = id; self.date = date; self.text = text; self.fromMe = fromMe; self.sender = sender; self.service = service
    }
}

extension Message {
    func with(text: String) -> Message {
        var m = Message(id: id, date: date, text: text, fromMe: fromMe, sender: sender, service: service)
        m.attachments = attachments; m.reactions = reactions; m.isNotice = isNotice; m.isStarred = isStarred; m.extra = extra
        return m
    }
    /// One line describing media and special messages, for exports.
    public var extraText: String {
        switch extra {
        case .voice(let s): "Voice message, \(Int(s)) s"
        case .sticker: "Sticker"
        case .document(let n): "Document: \(n)"
        case .location(let la, let lo, let n): "Location: \(n.isEmpty ? "" : n + " ")\(la), \(lo)"
        case .contact(let n): "Contact: \(n)"
        case .link(let t): "Link: \(t)"
        case .deleted: "Deleted message"
        case nil: ""
        }
    }
}

public struct Contact: Identifiable, Hashable, Sendable {
    public struct Value: Hashable, Sendable { public let label, value: String }
    public let id: Int64
    public let first, last, organization, jobTitle, note: String
    public let birthday: Date?
    public var phones: [Value] = [], emails: [Value] = [], urls: [Value] = [], addresses: [Value] = []
    public var name: String {
        let n = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return n.isEmpty ? (organization.isEmpty ? phones.first?.value ?? emails.first?.value ?? "No name" : organization) : n
    }
}

public struct Call: Identifiable, Hashable, Sendable {
    public enum Direction: String, Sendable { case incoming = "Incoming", outgoing = "Outgoing", missed = "Missed" }
    public let id: Int64
    public let address, name, kind: String
    public let date: Date
    public let duration: Double
    public let direction: Direction
}

public struct Voicemail: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let sender, name: String
    public let date: Date
    public let duration: Double
    public let isDeleted: Bool
    public let file: BackupFile?
}

public struct Note: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title, folder, body: String
    public let modified: Date
    public let isLocked: Bool
}

public struct Recording: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title: String
    public let date: Date
    public let duration: Double
    public let file: BackupFile?
}

public struct Visit: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title, url: String
    public let date: Date
}

public struct Bookmark: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title, url, folder: String
}

public struct CalendarEvent: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let title, calendar, location, notes: String
    public let start, end: Date
    public let allDay: Bool
}

public struct Photo: Identifiable, Hashable, Sendable {
    public var id: String { file.id }
    public let file: BackupFile
    public let date: Date
    public let isFavorite: Bool
    public let duration: Double
    public var isVideo: Bool { ["mov", "mp4", "m4v"].contains((file.name as NSString).pathExtension.lowercased()) }
}

public struct BackupApp: Identifiable, Hashable, Sendable {
    public let id: String
    public let files: Int
    public let bytes: Int64
    /// "com.example.reader" reads better as "Reader" when no display name is stored.
    public var name: String { (id.split(separator: ".").last.map(String.init) ?? id).capitalized }
}

/// Resolves phone numbers and e-mail addresses to names.
public struct ContactBook: Sendable {
    public let contacts: [Contact]
    private let index: [String: String]

    public init(_ contacts: [Contact]) {
        self.contacts = contacts
        var index: [String: String] = [:]
        for c in contacts { for v in c.phones + c.emails { index[Self.normalize(v.value)] = c.name } }
        self.index = index
    }

    /// Numbers are compared by their last nine digits, so "+40 721…" and "0721…" match.
    static func normalize(_ s: String) -> String {
        if s.contains("@") { return s.lowercased() }
        let digits = s.filter(\.isNumber)
        return digits.count >= 7 ? String(digits.suffix(9)) : s.lowercased()
    }

    public func name(_ address: String) -> String { index[Self.normalize(address)] ?? address }
    public func known(_ address: String) -> String? { index[Self.normalize(address)] }
}
