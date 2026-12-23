import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Writes a small, entirely fictional backup in Apple's on-disk format. Used by "Explore Sample Backup" and by the checks.
public enum SampleBackup {
    public static let udid = "00008140-SAMPLE0000000001"

    final class Writer {
        let folder: URL, db: Database, password: String?
        let classKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let scratch: URL

        init(_ folder: URL, password: String?) throws {
            self.folder = folder; self.password = password
            scratch = folder.appending(path: ".scratch")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            db = try Database(url: scratch.appending(path: "Manifest.db"), writable: true)
            try db.run("CREATE TABLE Files (fileID TEXT PRIMARY KEY, domain TEXT, relativePath TEXT, flags INTEGER, file BLOB)")
            try db.run("CREATE INDEX FilesDomainIdx ON Files(domain)")
            try db.run("CREATE INDEX FilesRelativePathIdx ON Files(relativePath)")
            try db.run("CREATE TABLE Properties (key TEXT PRIMARY KEY, value BLOB)")
        }

        func wrapped(_ key: Data) -> Data { Data([3, 0, 0, 0]) + Crypto.wrap(key, with: classKey) }

        func add(_ domain: String, _ path: String, _ data: Data, date: Date = .now) throws {
            let id = Insecure.SHA1.hash(data: Data("\(domain)-\(path)".utf8)).map { String(format: "%02x", $0) }.joined()
            let dir = folder.appending(path: String(id.prefix(2)))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let meta = SampleFile(size: data.count, date: date)
            if password != nil {
                let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
                let plain = scratch.appending(path: "plain")
                try data.write(to: plain)
                try Crypto.cbc(encrypt: true, from: plain, to: dir.appending(path: id), key: key, size: nil)
                meta.key = wrapped(key) as NSData
            } else { try data.write(to: dir.appending(path: id)) }
            let archiver = NSKeyedArchiver(requiringSecureCoding: false)
            archiver.setClassName("MBFile", for: SampleFile.self)
            archiver.encode(meta, forKey: "root")
            try db.run("INSERT INTO Files VALUES (?,?,?,1,?)", [id, domain, path, archiver.encodedData])
        }

        func database(_ domain: String, _ path: String, _ build: (Database) throws -> Void) throws {
            let url = scratch.appending(path: UUID().uuidString)
            try autoreleasepool {
                let d = try Database(url: url, writable: true)
                try d.run("BEGIN"); try build(d); try d.run("COMMIT")
            }
            try add(domain, path, Data(contentsOf: url))
        }
    }

    @objc(SatchelSampleFile) final class SampleFile: NSObject, NSCoding {
        let size: Int, date: Date
        var key: NSData?
        init(size: Int, date: Date) { self.size = size; self.date = date }
        init?(coder: NSCoder) { nil }
        func encode(with c: NSCoder) {
            c.encode(size, forKey: "Size")
            c.encode(Int(date.timeIntervalSince1970), forKey: "LastModified")
            c.encode(3, forKey: "ProtectionClass")
            // NSMutableData keeps the {NS.data: …} wrapper that real backups have.
            if let key { c.encode(NSMutableData(data: key as Data), forKey: "EncryptionKey") }
        }
    }

    @discardableResult
    public static func create(in root: URL, password: String? = nil, messageCount: Int = 0) throws -> URL {
        let folder = root.appending(path: udid)
        try? FileManager.default.removeItem(at: folder)
        let w = try Writer(folder, password: password)
        try w.db.run("BEGIN")
        let now = Date.now, day = 86400.0
        func ref(_ ago: Double) -> Double { now.timeIntervalSinceReferenceDate - ago }

        // Contacts
        let people: [(String, String, String, String, String)] = [
            ("Mara", "Lindqvist", "Northlight Studio", "+46 70 555 0142", "mara@northlight.example"), ("Theo", "Okafor", "", "+44 7700 900321", "theo.okafor@mail.example"),
            ("Ines", "Duarte", "Duarte Ceramics", "+351 910 555 018", "ines@duarte.example"), ("Jonah", "Weiss", "", "+49 1512 5550177", "jonah.w@mail.example"),
            ("Priya", "Raman", "Tern Architects", "+1 415 555 0136", "priya@tern.example"), ("Oskar", "Nowak", "", "+48 500 555 019", "oskar@mail.example"),
            ("Lena", "Fischer", "City Library", "+43 660 555 0188", "lena.fischer@library.example"), ("", "", "Harbour Dental", "+44 1632 960041", "hello@harbourdental.example"),
        ]
        try w.database("HomeDomain", "Library/AddressBook/AddressBook.sqlitedb") { d in
            try d.run("CREATE TABLE ABPerson (ROWID INTEGER PRIMARY KEY, First TEXT, Last TEXT, Organization TEXT, JobTitle TEXT, Note TEXT, Birthday TEXT)")
            try d.run("CREATE TABLE ABMultiValue (UID INTEGER PRIMARY KEY, record_id INTEGER, property INTEGER, label INTEGER, value TEXT)")
            try d.run("CREATE TABLE ABMultiValueLabel (value TEXT)")
            try d.run("CREATE TABLE ABMultiValueEntry (parent_id INTEGER, key INTEGER, value TEXT)")
            try d.run("CREATE TABLE ABMultiValueEntryKey (value TEXT)")
            try d.run("INSERT INTO ABMultiValueLabel VALUES ('_$!<Mobile>!$_'), ('_$!<Work>!$_')")
            try d.run("INSERT INTO ABMultiValueEntryKey VALUES ('Street'), ('City'), ('Country')")
            for (i, p) in people.enumerated() {
                try d.run("INSERT INTO ABPerson VALUES (?,?,?,?,?,?,?)", [i + 1, p.0.isEmpty ? nil : p.0, p.1.isEmpty ? nil : p.1, p.2.isEmpty ? nil : p.2, nil, i == 0 ? "Met at the print fair" : nil, i == 1 ? "-300000000.0" : nil])
                try d.run("INSERT INTO ABMultiValue (record_id, property, label, value) VALUES (?,3,1,?), (?,4,2,?)", [i + 1, p.3, i + 1, p.4])
            }
            try d.run("INSERT INTO ABMultiValue VALUES (100, 3, 5, 2, NULL)")
            try d.run("INSERT INTO ABMultiValueEntry VALUES (100,1,'12 Rua das Flores'), (100,2,'Porto'), (100,3,'Portugal')")
        }

        // Photos
        var photoRows: [(String, Double, Bool)] = []
        for i in 0..<36 {
            let name = String(format: "IMG_%04d.JPG", 1200 + i), ago = Double(i * i) * day * 0.4 + 5000
            try w.add("CameraRollDomain", "Media/DCIM/100APPLE/" + name, picture(i), date: now.addingTimeInterval(-ago))
            photoRows.append((name, ref(ago), i % 7 == 2))
        }
        try w.database("CameraRollDomain", "Media/PhotoData/Photos.sqlite") { d in
            try d.run("CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZDIRECTORY TEXT, ZFILENAME TEXT, ZDATECREATED REAL, ZFAVORITE INTEGER, ZDURATION REAL, ZTRASHEDSTATE INTEGER)")
            for p in photoRows { try d.run("INSERT INTO ZASSET VALUES (NULL,'DCIM/100APPLE',?,?,?,0,0)", [p.0, p.1, p.2]) }
        }

        // Messages
        try w.add("MediaDomain", "Library/SMS/Attachments/ab/11/AT-1/glaze-test.jpg", picture(41))
        try w.database("HomeDomain", "Library/SMS/sms.db") { d in
            try d.run("CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER, service TEXT, date INTEGER, is_from_me INTEGER, cache_has_attachments INTEGER, item_type INTEGER DEFAULT 0, group_title TEXT, associated_message_guid TEXT, associated_message_type INTEGER DEFAULT 0, associated_message_emoji TEXT)")
            try d.run("CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT, service_name TEXT)")
            try d.run("CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT)")
            try d.run("CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER, PRIMARY KEY (chat_id, message_id))")
            // iOS ships these indexes too.
            try d.run("CREATE INDEX chat_message_join_idx_message_id_only ON chat_message_join(message_id)")
            try d.run("CREATE INDEX chat_message_join_idx_message_date_id_chat_id ON chat_message_join(chat_id, message_date, message_id)")
            try d.run("CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER)")
            try d.run("CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, transfer_name TEXT)")
            try d.run("CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER)")
            for (i, p) in people.enumerated() { try d.run("INSERT INTO handle VALUES (?,?,'iMessage')", [i + 1, p.3.filter { $0 != " " }]) }
            var id = 0
            func say(_ chat: Int, _ who: Int, _ ago: Double, _ text: String, archived: Bool = false, attachment: Int? = nil) throws {
                id += 1
                let t = Int64(ref(ago) * 1e9)
                try d.run("INSERT INTO message (ROWID,guid,text,attributedBody,handle_id,service,date,is_from_me,cache_has_attachments) VALUES (?,?,?,?,?,?,?,?,?)",
                          [id, UUID().uuidString, archived ? nil : text, archived ? typedStream(text) : nil, who, chat == 4 ? "SMS" : "iMessage", t, who == 0, attachment != nil])
                try d.run("INSERT INTO chat_message_join VALUES (?,?,?)", [chat, id, t])
                if let attachment { try d.run("INSERT INTO message_attachment_join VALUES (?,?)", [id, attachment]) }
            }
            for (c, h) in [(1, 1), (2, 3), (4, 8), (5, 2)] {
                try d.run("INSERT INTO chat VALUES (?,?,?,NULL,?)", [c, "chat\(c)", people[h-1].3.filter { $0 != " " }, c == 4 ? "SMS" : "iMessage"])
                try d.run("INSERT INTO chat_handle_join VALUES (?,?)", [c, h])
            }
            try d.run("INSERT INTO chat VALUES (3,'chat3','chat889','Lake weekend','iMessage')")
            for h in [2, 4, 5] { try d.run("INSERT INTO chat_handle_join VALUES (3,?)", [h]) }
            try d.run("INSERT INTO attachment VALUES (1,'~/Library/SMS/Attachments/ab/11/AT-1/glaze-test.jpg','image/jpeg','glaze-test.jpg')")
            try say(1, 1, 3 * day, "The proofs came back from the printer this morning")
            try say(1, 0, 3 * day - 200, "How do they look?")
            try say(1, 1, 3 * day - 420, "Blues are a touch heavy, everything else is spot on. I asked for one more round.", archived: true)
            try say(1, 0, 2 * day, "Good call. Can we still make Friday?")
            try say(1, 1, 2 * day - 300, "Yes, if I approve them by noon tomorrow", archived: true)
            try say(1, 0, 4200, "Approved on my side 👍", archived: true)
            try say(1, 1, 3600, "Perfect, sending the files now")
            let target = try d.rows("SELECT guid FROM message WHERE ROWID = 7") { $0.text(0) }[0]
            id += 1
            try d.run("INSERT INTO message (ROWID,guid,text,handle_id,service,date,is_from_me,associated_message_guid,associated_message_type) VALUES (?,?,'Loved a message',0,'iMessage',?,1,?,2000)", [id, UUID().uuidString, Int64(ref(3500) * 1e9), "p:0/" + target])
            try d.run("INSERT INTO chat_message_join VALUES (1,?,?)", [id, Int64(ref(3500) * 1e9)])
            try say(2, 3, 1.2 * day, "First glaze test out of the kiln", attachment: 1)
            try say(2, 0, 1.2 * day - 90, "That green is gorgeous")
            try say(2, 3, 1.1 * day, "I’ll put two aside for you", archived: true)
            try say(3, 2, 6 * day, "Cabin is booked from the 14th")
            try say(3, 4, 6 * day - 100, "I can bring the big tent for the kids")
            try say(3, 5, 6 * day - 400, "Train gets me there around four")
            try say(3, 0, 5 * day, "I’ll pick you up from the station, Priya", archived: true)
            try say(4, 8, 9 * day, "Reminder: your check-up is on Tuesday at 09:40. Reply C to confirm.")
            try say(4, 0, 9 * day - 600, "C")
            // Volume conversation, for performance checks.
            for n in 0..<messageCount { try say(5, n % 3 == 0 ? 0 : 2, 400 * day - Double(n) * 60, "Filler message number \(n)", archived: n % 2 == 0) }
            if messageCount == 0 { try say(5, 2, 12 * day, "Did you find the charger?"); try say(5, 0, 12 * day - 50, "Behind the sofa, of course") }
        }

        // WhatsApp
        let wa = "AppDomainGroup-group.net.whatsapp.WhatsApp.shared"
        try w.add(wa, "Message/Media/plan/garden-plan.jpg", picture(47))
        try w.add(wa, "Message/Media/plan/voice.opus", tone(seconds: 3, frequency: 330))
        try w.add(wa, "Message/Media/plan/rota.pdf", Export.pdf(NSAttributedString(string: "Watering rota\n\nMonday: Lena\nThursday: Ines", attributes: Export.style(14))))
        try w.add(wa, "Media/Profile/48500555019-1700000000.jpg", picture(12))
        try w.add(wa, "Media/Profile/1203630001-1700000000.jpg", picture(47))
        try w.database(wa, "ChatStorage.sqlite") { d in
            try d.run("CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZPARTNERNAME TEXT, ZCONTACTJID TEXT, ZARCHIVED INTEGER, ZSESSIONTYPE INTEGER)")
            try d.run("CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZTEXT TEXT, ZMESSAGEDATE REAL, ZISFROMME INTEGER, ZGROUPMEMBER INTEGER, ZMESSAGETYPE INTEGER, ZMEDIAITEM INTEGER, ZSTARRED INTEGER)")
            try d.run("CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZCONTACTNAME TEXT, ZMEMBERJID TEXT)")
            try d.run("CREATE TABLE ZWAMEDIAITEM (Z_PK INTEGER PRIMARY KEY, ZMESSAGE INTEGER, ZMEDIALOCALPATH TEXT, ZTITLE TEXT, ZMOVIEDURATION INTEGER, ZLATITUDE REAL, ZLONGITUDE REAL, ZVCARDNAME TEXT)")
            try d.run("CREATE TABLE ZWAPROFILEPUSHNAME (Z_PK INTEGER PRIMARY KEY, ZJID TEXT, ZPUSHNAME TEXT)")
            try d.run("INSERT INTO ZWACHATSESSION VALUES (1,'Oskar Nowak','48500555019@s.whatsapp.net',0,0), (2,'Allotment 14','1203630001@g.us',0,1), (3,'Old flat','4915125550177@s.whatsapp.net',1,0)")
            try d.run("INSERT INTO ZWAGROUPMEMBER VALUES (1,2,'Lena Fischer','436605550188@s.whatsapp.net'), (2,2,NULL,'351910555018@s.whatsapp.net'), (3,2,NULL,'99887766@lid')")
            try d.run("INSERT INTO ZWAPROFILEPUSHNAME VALUES (1,'99887766@lid','Bram')")
            try d.run("INSERT INTO ZWAMEDIAITEM VALUES (1,0,'Media/plan/garden-plan.jpg','Plan for the new beds',0,0,0,NULL), (2,0,'Media/plan/voice.opus',NULL,3,0,0,NULL), (3,0,'Media/plan/rota.pdf','Watering rota.pdf',0,0,0,NULL), (4,0,NULL,NULL,0,41.1496,-8.6110,'Seed shop')")
            for (chat, text, ago, me, member, type, media) in [(1, "Is the bike still for sale?", 2.4 * day, 0, nil, 0, nil), (1, "It is! Come by on Saturday if you like", 2.3 * day, 1, nil, 0, nil), (1, "Great, see you around ten", 2.2 * day, 0, nil, 0, nil),
                (3, "The deposit has been returned", 90 * day, 0, nil, 0, nil),
                (2, "Water is back on at the plots", 0.8 * day, 0, 1, 0, nil), (2, nil, 0.7 * day, 0, 2, 1, 1), (2, nil, 0.66 * day, 0, 1, 3, 2), (2, nil, 0.64 * day, 0, 3, 8, 3),
                (2, nil, 0.63 * day, 0, 3, 5, 4), (2, nil, 0.62 * day, 0, 2, 14, nil), (2, "Beans along the south fence then", 0.6 * day, 1, nil, 0, nil)] as [(Int, String?, Double, Int, Int?, Int, Int?)] {
                try d.run("INSERT INTO ZWAMESSAGE VALUES (NULL,?,?,?,?,?,?,?,?)", [chat, text, ref(ago), me, member, type, media, type == 8])
            }
        }

        // Calls, voicemail, recordings
        try w.database("HomeDomain", "Library/CallHistoryDB/CallHistory.storedata") { d in
            try d.run("CREATE TABLE ZCALLRECORD (Z_PK INTEGER PRIMARY KEY, ZADDRESS TEXT, ZDATE REAL, ZDURATION REAL, ZORIGINATED INTEGER, ZANSWERED INTEGER, ZCALLTYPE INTEGER, ZSERVICE_PROVIDER TEXT, ZNAME TEXT)")
            for i in 0..<24 {
                let answered = i % 4 != 1
                try d.run("INSERT INTO ZCALLRECORD VALUES (NULL,?,?,?,?,?,?,'com.apple.Telephony',NULL)",
                          [people[i % 7].3.filter { $0 != " " }, ref(Double(i) * 0.7 * day + 1500), answered ? Double(35 + i * 47) : 0.0, i % 3 == 0, answered, i % 5 == 2 ? 8 : 1])
            }
        }
        for i in 1...3 { try w.add("HomeDomain", "Library/Voicemail/\(i).amr", tone(seconds: 1, frequency: 300 + Double(i) * 60)) }
        try w.database("HomeDomain", "Library/Voicemail/voicemail.db") { d in
            try d.run("CREATE TABLE voicemail (ROWID INTEGER PRIMARY KEY, sender TEXT, date INTEGER, duration INTEGER, trashed_date INTEGER)")
            for (i, p) in [0, 7, 4].enumerated() { try d.run("INSERT INTO voicemail VALUES (?,?,?,?,0)", [i + 1, people[p].3, Int(now.timeIntervalSince1970 - Double(i + 1) * 2.5 * day), 14 + i * 9]) }
        }
        let vm = "AppDomainGroup-group.com.apple.VoiceMemos.shared"
        for i in 1...3 { try w.add(vm, "Recordings/memo\(i).m4a", tone(seconds: 2, frequency: 220 * Double(i))) }
        try w.database(vm, "Recordings/CloudRecordings.db") { d in
            try d.run("CREATE TABLE ZCLOUDRECORDING (Z_PK INTEGER PRIMARY KEY, ZENCRYPTEDTITLE TEXT, ZDATE REAL, ZDURATION REAL, ZPATH TEXT)")
            for (i, t) in ["Interview with Lena, part 1", "Rain on the workshop roof", "Speech draft"].enumerated() { try d.run("INSERT INTO ZCLOUDRECORDING VALUES (NULL,?,?,2.0,?)", [t, ref(Double(i + 1) * 4 * day), "memo\(i + 1).m4a"]) }
        }

        // Notes
        try w.database("AppDomainGroup-group.com.apple.notes", "NoteStore.sqlite") { d in
            try d.run("CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZTITLE1 TEXT, ZTITLE2 TEXT, ZFOLDER INTEGER, ZMODIFICATIONDATE1 REAL, ZMARKEDFORDELETION INTEGER, ZISPASSWORDPROTECTED INTEGER)")
            try d.run("CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, ZNOTE INTEGER, ZDATA BLOB)")
            try d.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2) VALUES (1,'Notes'), (2,'Workshop')")
            for (i, n) in [(2, "Glaze ratios", "Glaze ratios\nCopper carbonate 2%\nRutile 4%\nFire to cone 6 and hold for ten minutes."), (1, "Packing list", "Packing list\nTent\nHead torch\nCoffee grinder\nRain jackets for everyone"),
                           (1, "Books to borrow", "Books to borrow\nAsk Lena about the atlas of tide mills.\nRenew the map collection card."), (1, "Door codes", "")].enumerated() {
                try d.run("INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (?,?,NULL,?,?,0,?)", [10 + i, n.1, n.0, ref(Double(i) * 3.3 * day + 7000), n.2.isEmpty])
                func field(_ num: UInt8, _ v: Data) -> Data {
                    var size = v.count, out = Data([num << 3 | 2])
                    repeat { out.append(UInt8(size & 0x7F) | (size > 127 ? 0x80 : 0)); size >>= 7 } while size > 0
                    return out + v
                }
                let body = field(2, field(3, field(2, Data(n.2.utf8))))
                try d.run("INSERT INTO ZICNOTEDATA VALUES (NULL,?,?)", [10 + i, Gzip.deflate(body)])
            }
        }

        // Safari and Calendar
        try w.database("AppDomain-com.apple.mobilesafari", "Library/Safari/History.db") { d in
            try d.run("CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT)")
            try d.run("CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT)")
            for (i, t) in ["Kiln temperature chart", "Lake cabin rentals", "Tide mills of the Atlantic coast", "Letterpress paper weights", "Night train timetable", "How to prune an apple tree"].enumerated() {
                try d.run("INSERT INTO history_items VALUES (?,?)", [i + 1, "https://www.example.com/" + t.lowercased().replacingOccurrences(of: " ", with: "-")])
                try d.run("INSERT INTO history_visits VALUES (NULL,?,?,?)", [i + 1, ref(Double(i) * 0.6 * day + 900), t])
            }
        }
        try w.database("HomeDomain", "Library/Safari/Bookmarks.db") { d in
            try d.run("CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, parent INTEGER, type INTEGER, title TEXT, url TEXT)")
            try d.run("INSERT INTO bookmarks VALUES (1,0,1,'BookmarksBar',''), (2,1,0,'City library','https://library.example/'), (3,1,0,'Weather','https://weather.example/')")
        }
        try w.database("HomeDomain", "Library/Calendar/Calendar.sqlitedb") { d in
            try d.run("CREATE TABLE Calendar (ROWID INTEGER PRIMARY KEY, title TEXT)")
            try d.run("CREATE TABLE Location (ROWID INTEGER PRIMARY KEY, title TEXT)")
            try d.run("CREATE TABLE CalendarItem (ROWID INTEGER PRIMARY KEY, summary TEXT, calendar_id INTEGER, location_id INTEGER, description TEXT, start_date REAL, end_date REAL, all_day INTEGER)")
            try d.run("INSERT INTO Calendar VALUES (1,'Home'), (2,'Work')")
            try d.run("INSERT INTO Location VALUES (1,'Harbour Dental'), (2,'Studio 4')")
            for (i, e) in [("Dental check-up", 1, 1), ("Proof review with Mara", 2, 2), ("Lake weekend", 1, nil), ("Quarterly planning", 2, 2)].enumerated() as EnumeratedSequence<[(String, Int, Int?)]> {
                let start = ref(Double(i - 2) * 5 * day)
                try d.run("INSERT INTO CalendarItem VALUES (NULL,?,?,?,NULL,?,?,?)", [e.0, e.1, e.2, start, start + (i == 2 ? 2 * day : 3600), i == 2])
            }
        }
        try w.database("WirelessDomain", "Library/Databases/DataUsage.sqlite") { d in
            try d.run("CREATE TABLE ZPROCESS (Z_PK INTEGER PRIMARY KEY, ZPROCNAME TEXT, ZBUNDLENAME TEXT)")
            try d.run("INSERT INTO ZPROCESS VALUES (1,'Sketchpad/com.example.sketchpad','com.example.sketchpad'), (2,'mediaserverd',NULL)")
        }
        try w.add("AppDomainGroup-group.com.example.sketchpad", "shared.plist", Data("shared".utf8))
        for (app, size) in [("com.example.trailmap", 480_000), ("com.example.sketchpad", 910_000), ("com.example.podcasts", 220_000)] {
            try w.add("AppDomain-" + app, "Library/Preferences/\(app).plist", PropertyListSerialization.data(fromPropertyList: ["launches": 42], format: .binary, options: 0))
            try w.add("AppDomain-" + app, "Documents/library.bin", Data(count: size))
        }
        try w.db.run("COMMIT")

        // Index and descriptions
        let index = w.scratch.appending(path: "Manifest.db")
        let info: [String: Any] = ["Device Name": "Sample iPhone", "Product Type": "iPhone17,1", "Product Version": "26.1", "Serial Number": "SAMPLE000001", "Phone Number": "+44 7700 900100",
                                   "Target Identifier": udid, "Unique Identifier": udid, "Last Backup Date": now, "Installed Applications": ["com.example.trailmap", "com.example.sketchpad", "com.example.podcasts", "net.whatsapp.WhatsApp"]]
        var manifest: [String: Any] = ["IsEncrypted": password != nil, "Date": now, "Version": "10.0", "Lockdown": ["DeviceName": "Sample iPhone", "ProductVersion": "26.1", "ProductType": "iPhone17,1", "UniqueDeviceID": udid]]
        if let password {
            let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            try Crypto.cbc(encrypt: true, from: index, to: folder.appending(path: "Manifest.db"), key: key, size: nil)
            manifest["ManifestKey"] = w.wrapped(key)
            manifest["BackupKeyBag"] = keybag(password, classKey: w.classKey)
        } else { try FileManager.default.copyItem(at: index, to: folder.appending(path: "Manifest.db")) }
        for (name, value) in [("Info.plist", info), ("Manifest.plist", manifest), ("Status.plist", ["IsFullBackup": true, "Date": now, "SnapshotState": "finished"])] as [(String, [String: Any])] {
            try PropertyListSerialization.data(fromPropertyList: value, format: name == "Info.plist" ? .xml : .binary, options: 0).write(to: folder.appending(path: name))
        }
        try FileManager.default.removeItem(at: w.scratch)
        return folder
    }

    static func keybag(_ password: String, classKey: Data) -> Data {
        func be(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
        func tlv(_ t: String, _ v: Data) -> Data { Data(t.utf8) + be(v.count) + v }
        func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }
        let salt = random(20), outer = random(20)
        // Same structure as a real keybag with fewer rounds, so samples open at once.
        let master = Crypto.pbkdf2(password: Crypto.pbkdf2(password: Data(password.utf8), salt: outer, rounds: 20000, sha256: true), salt: salt, rounds: 1000, sha256: false)
        let parts: [Data] = [
            tlv("VERS", be(5)), tlv("TYPE", be(1)), tlv("UUID", random(16)), tlv("HMCK", random(40)), tlv("WRAP", be(1)), tlv("SALT", salt), tlv("ITER", be(1000)),
            tlv("DPWT", be(1)), tlv("DPIC", be(20000)), tlv("DPSL", outer),
            tlv("UUID", random(16)), tlv("CLAS", be(3)), tlv("WRAP", be(2)), tlv("KTYP", be(0)), tlv("WPKY", Crypto.wrap(classKey, with: master)),
        ]
        return Data(parts.joined())
    }

    static func typedStream(_ text: String) -> Data {
        let t = Data(text.utf8)
        let length = t.count < 128 ? Data([UInt8(t.count)]) : Data([0x81, UInt8(t.count & 0xFF), UInt8(t.count >> 8)])
        let parts: [Data] = [
            Data([4, 11]), Data("streamtyped".utf8), Data([0x81, 0xE8, 3, 0x84, 1, 0x40, 0x84, 0x84, 0x84, 18]), Data("NSAttributedString".utf8),
            Data([0, 0x84, 0x84, 8]), Data("NSObject".utf8), Data([0, 0x85, 0x92, 0x84, 0x84, 0x84, 8]), Data("NSString".utf8),
            Data([1, 0x94, 0x84, 1, 0x2B]), length, t, Data([0x86, 0x84, 2]),
        ]
        return Data(parts.joined())
    }

    /// Generated landscapes, so the sample contains nobody's photographs.
    public static func picture(_ seed: Int) -> Data {
        let w = 900, h = seed % 3 == 0 ? 1200 : 675
        let space = CGColorSpaceCreateDeviceRGB()
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func hue(_ h: Double, _ s: Double, _ v: Double) -> CGColor {
            let k = { (n: Double) -> Double in let x = (n + h * 6).truncatingRemainder(dividingBy: 6); return v - v * s * max(0, min(x, 4 - x, 1)) }
            return CGColor(red: k(5), green: k(3), blue: k(1), alpha: 1)
        }
        let base = Double((seed * 37) % 100) / 100
        let sky = CGGradient(colorsSpace: space, colors: [hue(base, 0.25, 0.98), hue((base + 0.09).truncatingRemainder(dividingBy: 1), 0.6, 0.72)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: h / 3), end: CGPoint(x: 0, y: h), options: [.drawsBeforeStartLocation])
        c.setFillColor(CGColor(red: 1, green: 0.97, blue: 0.88, alpha: 0.9))
        let r = 40 + (seed * 13) % 60
        c.fillEllipse(in: CGRect(x: 120 + (seed * 97) % 600, y: h * 6 / 10, width: r * 2, height: r * 2))
        for layer in 0..<4 {
            let depth = Double(layer) / 4
            c.setFillColor(hue((base + 0.5 + depth * 0.06).truncatingRemainder(dividingBy: 1), 0.35 + depth * 0.35, 0.62 - depth * 0.42))
            c.move(to: .zero)
            for x in stride(from: 0, through: w, by: 6) {
                let t = Double(x) / Double(w)
                let y = Double(h) * (0.48 - depth * 0.38) + 60 * sin(t * (5 + Double((seed + layer) % 5)) + Double(seed * (layer + 1))) + 22 * sin(t * 23 + Double(seed + layer * 3))
                c.addLine(to: CGPoint(x: Double(x), y: y))
            }
            c.addLine(to: CGPoint(x: w, y: 0)); c.fillPath()
        }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    /// A WAV beep. Audio players go by content, so the extension doesn't matter.
    public static func tone(seconds: Double, frequency: Double) -> Data {
        let rate = 16000, n = Int(Double(rate) * seconds)
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let header: [Data] = [
            Data("RIFF".utf8), le(UInt32(36 + n * 2)), Data("WAVEfmt ".utf8), le(UInt32(16)), le(UInt16(1)), le(UInt16(1)),
            le(UInt32(rate)), le(UInt32(rate * 2)), le(UInt16(2)), le(UInt16(16)), Data("data".utf8), le(UInt32(n * 2)),
        ]
        var d = Data(header.joined())
        for i in 0..<n {
            let t = Double(i) / Double(rate)
            let level: Double = sin(t * frequency * 2 * .pi) * 6000 * max(0, 1 - t / seconds)
            d.append(le(Int16(level)))
        }
        return d
    }
}
