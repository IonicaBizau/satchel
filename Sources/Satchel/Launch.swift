import SwiftUI
import SatchelDevice

/// Development aid: SATCHEL_SHOTS=<folder> walks through every screen with sample data and saves a picture of each.
@MainActor enum Launch {
    /// Real devices stay out of the pictures.
    static var isCapturing: Bool { ProcessInfo.processInfo.environment["SATCHEL_SHOTS"] != nil }

    static var startTab = ThreadTab.messages
    static var hidePlayers = false

    static func run(_ model: AppModel) async {
        guard let out = ProcessInfo.processInfo.environment["SATCHEL_SHOTS"] else { return }
        let folder = URL(fileURLWithPath: out)
        let dark = ProcessInfo.processInfo.environment["SATCHEL_DARK"] != nil
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        print("screen capture permission:", CGPreflightScreenCaptureAccess())
        try? await Task.sleep(for: .seconds(1.2))
        shoot(folder, "00-empty")
        await model.openSample()
        guard case .backup(let id, _) = model.place else { return }
        var places: [(String, Place)] = [("01-library", .library)]
        places += BackupSection.allCases.map { ("backup-" + $0.rawValue, .backup(id, $0)) }
        places += ThreadTab.allCases.dropFirst().map { ("chat-" + $0.rawValue, .backup(id, .whatsapp)) }
        places += DeviceSection.allCases.map { ("device-" + $0.rawValue, .device(SampleDevice.ref.udid, $0)) }
        // SATCHEL_ONLY=<text> keeps just the matching pictures.
        if let only = ProcessInfo.processInfo.environment["SATCHEL_ONLY"] { places = places.filter { $0.0.contains(only) } }
        for (name, place) in places {
            // Leaving first makes the chat reopen on the wanted tab.
            if let tab = ThreadTab.allCases.first(where: { name == "chat-" + $0.rawValue }) { model.place = .library; startTab = tab; try? await Task.sleep(for: .milliseconds(150)) }
            if name == "backup-Search" { model.pendingSearch = "be" }
            model.place = place
            try? await Task.sleep(for: .milliseconds(1100))
            shoot(folder, name)
        }
        if let s = model.sessions[id], let c = try? await offMain(.userInitiated, { try s.reader.check() }) {
            model.remember(c, for: s.backup); model.place = .backup(id, .check); try? await Task.sleep(for: .milliseconds(700)); shoot(folder, "check-done")
            model.place = .backup(id, .overview); try? await Task.sleep(for: .milliseconds(2000)); shoot(folder, "overview-checked")
            // Opens at one message, as a click in the search results does.
            if let chat = await s.chats(.messages).first(where: { $0.title == "Mara Lindqvist" }), let m = s.reader.messages(chat, book: await s.book()).dropFirst(2).first {
                model.pendingMessage = (chat.id, m); model.place = .backup(id, .messages); try? await Task.sleep(for: .milliseconds(4000)); shoot(folder, "opened-at-message")
            }
        }
        model.place = .library; hidePlayers = true; try? await Task.sleep(for: .milliseconds(150))
        model.place = .device(SampleDevice.ref.udid, .music); try? await Task.sleep(for: .milliseconds(1100))
        shoot(folder, "music-no-player")
        guard let b = model.backups.first(where: { $0.id == id }) else { return }
        await panel(folder, "sheet-encryption", EncryptionSheet(udid: "x", isOn: false), model)
        await panel(folder, "sheet-restore", RestoreSheet(udid: b.udid, name: b.deviceName), model)
        await panel(folder, "sheet-settings", SettingsView(), model)
        await panel(folder, "sheet-unlock", UnlockView(backup: b).frame(width: 640, height: 440), model)
        NSApp.terminate(nil)
    }
    private static func panel(_ folder: URL, _ name: String, _ view: some View, _ model: AppModel) async {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view.environment(model).tint(Theme.accent)))
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        shoot(folder, name, w)
        w.close()
    }
    private static func shoot(_ folder: URL, _ name: String, _ window: NSWindow? = nil) {
        guard let w = window ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        // Only used when already allowed, so this never triggers a permission prompt.
        if CGPreflightScreenCaptureAccess() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(w.windowNumber), folder.appending(path: name + ".png").path]
            if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { return } }
        }
        guard let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: name + ".png"))
    }
}
