import Foundation
import CoreText
import CoreGraphics

public enum ChatFormat: String, CaseIterable, Sendable { case pdf = "PDF", html = "HTML", csv = "CSV", text = "Text"
    public var ext: String { self == .text ? "txt" : rawValue.lowercased() }
}

public enum Export {
    static func stamp(_ d: Date) -> String {
        d <= .distantPast ? "" : d.formatted(.iso8601.year().month().day().dateSeparator(.dash).dateTimeSeparator(.space).time(includingFractionalSeconds: false).timeSeparator(.colon))
    }
    static let local: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()

    public static func csv(_ header: [String], _ rows: [[String]]) -> Data {
        func cell(_ s: String) -> String { s.contains { "\",\n\r".contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        // The BOM makes Excel read accents and emoji correctly.
        return Data(("\u{FEFF}" + ([header] + rows).map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n").utf8)
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Conversations

    public static func conversation(_ c: Conversation, _ messages: [Message], as format: ChatFormat, media: [Attachment: String] = [:]) -> Data {
        switch format {
        case .csv:
            return csv(["Date (UTC)", "Sender", "Text", "Attachments", "Reactions", "Service", "Details"], messages.map {
                [stamp($0.date), $0.sender, $0.text, $0.attachments.map(\.name).joined(separator: "; "), $0.reactions.joined(separator: " "), $0.service, $0.extraText] })
        case .text:
            return Data((c.title + "\n\n" + messages.map { m in
                "[\(local.string(from: m.date))] \(m.sender): \([m.text, m.extraText].filter { !$0.isEmpty }.joined(separator: " | "))" + m.attachments.map { " [\($0.name)]" }.joined() }.joined(separator: "\n") + "\n").utf8)
        case .html:
            let body = messages.map { m in
                let files = m.attachments.map { a -> String in
                    guard let file = media[a] else { return "<div class=f>\(escape(a.name))</div>" }
                    let url = escape(file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file)
                    if a.isImage { return "<a href=\"\(url)\"><img loading=lazy src=\"\(url)\" alt=\"\"></a>" }
                    if a.isVideo { return "<video controls preload=none src=\"\(url)\"></video>" }
                    if a.isAudio { return "<audio controls preload=none src=\"\(url)\"></audio>" }
                    return "<div class=f><a href=\"\(url)\">\(escape(a.name))</a></div>"
                }.joined() + (m.extraText.isEmpty ? "" : "<div class=x>\(escape(m.extraText))</div>")
                let extra = m.reactions.isEmpty ? "" : "<div class=r>\(m.reactions.joined())</div>"
                return "<div class=\"m\(m.fromMe ? " me" : "")\"><div class=b>\(escape(m.text).replacingOccurrences(of: "\n", with: "<br>"))\(files)</div>\(extra)<small>\(escape(m.sender)), \(local.string(from: m.date))</small></div>"
            }.joined(separator: "\n")
            return Data("""
            <!doctype html><html><head><meta charset=utf-8><title>\(escape(c.title))</title><style>
            :root{color-scheme:light dark}body{font:15px/1.45 -apple-system,sans-serif;max-width:720px;margin:40px auto;padding:0 20px}
            .m{margin:10px 0;display:flex;flex-direction:column;align-items:flex-start}.me{align-items:flex-end}
            .b{background:#8882;border-radius:14px;padding:8px 13px;max-width:75%;overflow-wrap:anywhere}.me .b{background:#1b6b5f;color:#fff}
            small{opacity:.6;margin-top:3px}.f{text-decoration:underline}.x{opacity:.75;font-size:13px}img,video{display:block;max-width:100%;max-height:420px;border-radius:10px;margin:4px 0}a{color:inherit}</style></head><body><h1>\(escape(c.title))</h1>
            \(body)</body></html>
            """.utf8)
        case .pdf:
            let text = NSMutableAttributedString(string: c.title + "\n\n", attributes: style(20, bold: true))
            for m in messages {
                text.append(NSAttributedString(string: "\(m.sender)  ", attributes: style(10, bold: true)))
                text.append(NSAttributedString(string: local.string(from: m.date) + "\n", attributes: style(8, gray: 0.45)))
                let body = ([m.text, m.extraText] + m.attachments.map { "[\($0.name)]" } + [m.reactions.joined(separator: " ")]).filter { !$0.isEmpty }.joined(separator: "\n")
                text.append(NSAttributedString(string: body + "\n\n", attributes: style(10.5)))
            }
            return pdf(text)
        }
    }

    /// A folder with a web page and every photo, video, voice message and document of the conversation.
    public static func withMedia(_ c: Conversation, _ messages: [Message], from reader: BackupReader, into parent: URL, progress: (Double) -> Bool) throws -> URL {
        let folder = SafeName.unique(c.title, in: parent), files = folder.appending(path: "Media")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let all = messages.flatMap(\.attachments)
        var saved: [Attachment: String] = [:]
        for (i, a) in all.enumerated() where saved[a] == nil {
            guard progress(Double(i) / Double(all.count)) else { throw CancellationError() }
            // Media that was never downloaded or was deleted is listed by the database but missing here.
            guard let f = reader.file(domain: a.domain, path: a.path) else { continue }
            let target = SafeName.unique(a.name, in: files)
            do { try reader.extract(f, to: target); saved[a] = "Media/" + target.lastPathComponent } catch { try? FileManager.default.removeItem(at: target) }
        }
        try conversation(c, messages, as: .html, media: saved).write(to: folder.appending(path: "Conversation.html"))
        return folder
    }

    static func style(_ size: CGFloat, bold: Bool = false, gray: CGFloat = 0.1) -> [NSAttributedString.Key: Any] {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
        return [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)]
    }

    /// Lays text out straight into PDF pages; far faster than printing through a web view.
    public static func pdf(_ text: NSAttributedString) -> Data {
        let out = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: out), let ctx = CGContext(consumer: consumer, mediaBox: &page, nil) else { return Data() }
        let setter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: page.insetBy(dx: 54, dy: 60), transform: nil)
        var start = 0, number = 1
        repeat {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            ctx.textPosition = CGPoint(x: 290, y: 30)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: style(8, gray: 0.5))), ctx)
            ctx.endPDFPage()
            let drawn = CTFrameGetVisibleStringRange(frame).length
            if drawn == 0 { break }
            start += drawn; number += 1
        } while start < text.length
        ctx.closePDF()
        return out as Data
    }

    // MARK: Other records

    public static func vcard(_ contacts: [Contact]) -> Data {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        }
        func type(_ l: String) -> String { let t = l.filter { $0.isLetter && $0.isASCII }; return t.isEmpty ? "" : ";TYPE=\(t.uppercased())" }
        return Data(contacts.map { c in
            var l = ["BEGIN:VCARD", "VERSION:3.0", "N:\(esc(c.last));\(esc(c.first));;;", "FN:\(esc(c.name))"]
            if !c.organization.isEmpty { l.append("ORG:\(esc(c.organization))") }
            if !c.jobTitle.isEmpty { l.append("TITLE:\(esc(c.jobTitle))") }
            l += c.phones.map { "TEL\(type($0.label)):\(esc($0.value))" } + c.emails.map { "EMAIL\(type($0.label)):\(esc($0.value))" }
            l += c.urls.map { "URL:\(esc($0.value))" } + c.addresses.map { "ADR\(type($0.label)):;;\(esc($0.value));;;;" }
            if let b = c.birthday { l.append("BDAY:\(stamp(b).prefix(10))") }
            if !c.note.isEmpty { l.append("NOTE:\(esc(c.note))") }
            return (l + ["END:VCARD"]).joined(separator: "\r\n")
        }.joined(separator: "\r\n").utf8 + Data("\r\n".utf8))
    }

    public static func contactsCSV(_ contacts: [Contact]) -> Data {
        func join(_ v: [Contact.Value]) -> String { v.map(\.value).joined(separator: "; ") }
        return csv(["First", "Last", "Organization", "Phones", "Emails", "Addresses", "Note"],
                   contacts.map { [$0.first, $0.last, $0.organization, join($0.phones), join($0.emails), join($0.addresses), $0.note] })
    }

    public static func callsCSV(_ calls: [Call]) -> Data {
        csv(["Date (UTC)", "Name", "Number", "Direction", "Type", "Seconds"], calls.map { [stamp($0.date), $0.name, $0.address, $0.direction.rawValue, $0.kind, String(Int($0.duration))] })
    }
    public static func historyCSV(_ v: [Visit]) -> Data { csv(["Date (UTC)", "Title", "URL"], v.map { [stamp($0.date), $0.title, $0.url] }) }
    public static func bookmarksCSV(_ v: [Bookmark]) -> Data { csv(["Folder", "Title", "URL"], v.map { [$0.folder, $0.title, $0.url] }) }

    public static func ics(_ events: [CalendarEvent]) -> Data {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        func time(_ d: Date, _ day: Bool) -> String { f.dateFormat = day ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"; return (day ? ";VALUE=DATE:" : ":") + f.string(from: d) }
        var l = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Satchel//EN"]
        for e in events {
            l += ["BEGIN:VEVENT", "UID:satchel-\(e.id)@localhost", "DTSTAMP\(time(e.start, false))", "DTSTART\(time(e.start, e.allDay))", "DTEND\(time(e.end, e.allDay))", "SUMMARY:\(esc(e.title))"]
            if !e.location.isEmpty { l.append("LOCATION:\(esc(e.location))") }
            if !e.notes.isEmpty { l.append("DESCRIPTION:\(esc(e.notes))") }
            l.append("END:VEVENT")
        }
        return Data((l + ["END:VCALENDAR"]).joined(separator: "\r\n").utf8 + Data("\r\n".utf8))
    }
}
