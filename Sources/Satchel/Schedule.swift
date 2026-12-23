import SwiftUI
import ServiceManagement
import SatchelCore
import SatchelDevice

extension BackupSchedule {
    static var current: BackupSchedule {
        let d = UserDefaults.standard
        return BackupSchedule(kind: Kind(rawValue: d.string(forKey: "scheduleKind") ?? "") ?? .off, minutes: d.integer(forKey: "scheduleMinutes"), weekday: d.integer(forKey: "scheduleWeekday"), since: Date(timeIntervalSinceReferenceDate: d.double(forKey: "scheduleSince")))
    }
    /// With automatic backups on, closing the window leaves the app in the menu bar.
    @MainActor static var keepsRunning: Bool { !Launch.isCapturing && (current.kind != .off || UserDefaults.standard.bool(forKey: "autoBackup")) }
}

extension AppModel {
    /// Looks every half minute whether a backup is due. Cheap, and unlike one long timer it isn't confused by sleep or clock changes.
    func watchSchedule() async {
        while !Task.isCancelled {
            runDue()
            try? await Task.sleep(for: .seconds(30))
        }
    }
    private func runDue() {
        let s = BackupSchedule.current
        guard s.kind != .off else { return }
        for r in refs where r != SampleDevice.ref && infos[r.udid] != nil && jobs[r.udid] == nil {
            let last = backups.first { $0.udid == r.udid && !$0.isSnapshot && $0.url.deletingLastPathComponent().path == backupFolder.path }?.date
            guard let slot = s.due(.now, lastBackup: last, attempts: attempts[r.udid]) else { continue }
            let before = attempts[r.udid].flatMap { $0.slot == slot ? $0.count : nil } ?? 0
            attempts[r.udid] = .init(slot: slot, count: before + 1, last: .now)
            backUp(r.udid, full: false, scheduled: true)
        }
    }
}

struct ScheduleSettings: View {
    @AppStorage("scheduleKind") private var kind = BackupSchedule.Kind.off
    @AppStorage("scheduleMinutes") private var minutes = 1200
    @AppStorage("scheduleWeekday") private var weekday = 1
    @AppStorage("scheduleSince") private var since = 0.0
    @Local private var atLogin = SMAppService.mainApp.status == .enabled
    @Local private var problem = ""

    private var time: Binding<Date> {
        Binding { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0); minutes = (c.hour ?? 20) * 60 + (c.minute ?? 0)
        }
    }
    var body: some View {
        Section {
            Picker("Back up on a schedule", selection: $kind) { Text("Off").tag(BackupSchedule.Kind.off); Text("Every day").tag(BackupSchedule.Kind.daily); Text("Every week").tag(BackupSchedule.Kind.weekly) }
            if kind == .weekly {
                // In the order the user's region starts its week.
                let first = Calendar.current.firstWeekday
                Picker("Day", selection: $weekday) { ForEach(0..<7, id: \.self) { i in let d = (first - 1 + i) % 7 + 1; Text(Calendar.current.standaloneWeekdaySymbols[d - 1]).tag(d) } }
            }
            if kind != .off {
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                if let n = BackupSchedule(kind: kind, minutes: minutes, weekday: weekday, since: .distantPast).next(after: .now) { LabeledContent("Next backup", value: n.formatted(date: .complete, time: .shortened)) }
            }
            Toggle("Open Satchel when I log in", isOn: $atLogin)
            if !problem.isEmpty { Text(problem).foregroundStyle(Theme.warning) }
        } footer: {
            Text("iOS asks for the passcode on the device each time, so pick a time when you’re near it. Satchel sends a notification, waits 10 minutes and tries again up to twice, an hour apart. If the Mac is asleep or the device is away, the backup runs once both are back. Satchel stays in the menu bar when its window is closed.")
        }
        .onChange(of: [kind.rawValue, "\(minutes)", "\(weekday)"]) { since = Date.now.timeIntervalSinceReferenceDate; if kind != .off { Notice.prepare() } }
        .onChange(of: atLogin) {
            let wanted = atLogin
            guard wanted != (SMAppService.mainApp.status == .enabled) else { return }
            do { try wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister(); problem = "" }
            catch { problem = "macOS didn’t allow that: \(error.localizedDescription)"; atLogin = !wanted }
        }
    }
}

/// Contents of the menu bar item.
struct StatusMenu: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        let real = model.refs.filter { $0 != SampleDevice.ref }
        ForEach(real) { r in
            let name = model.infos[r.udid]?.name ?? "New device"
            if let j = model.jobs[r.udid] {
                Text(j.phase == .passcode ? "\(name): enter the passcode on it" : j.percent > 0 ? "\(name): \(j.title.lowercased()), \(Int(j.percent))%" : "\(name): \(j.title.lowercased())…")
                Button("Stop") { let t = j.tool; Task.detached { t.cancel() } }
            } else { Button("Back Up \(name) Now") { model.backUp(r.udid, full: false) }.disabled(model.infos[r.udid] == nil) }
        }
        if real.isEmpty { Text("No device connected") }
        if !model.scheduleNote.isEmpty { Text(model.scheduleNote) }
        if let n = BackupSchedule.current.next(after: .now) { Text("Next backup: \(n.formatted(.dateTime.weekday(.wide).hour().minute()))") }
        Divider()
        Button("Open Satchel") { openWindow(id: "main"); NSApp.activate() }
        Button("Settings…") { openSettings(); NSApp.activate() }
        Divider()
        Button("Quit Satchel") { NSApp.terminate(nil) }
    }
}
