import Foundation
import CDevice
import SatchelCore

private let label = "Satchel"

func foundation(_ p: plist_t?) -> Any? {
    guard let p else { return nil }
    var bytes: UnsafeMutablePointer<CChar>?, length: UInt32 = 0
    guard plist_to_bin(p, &bytes, &length) == PLIST_ERR_SUCCESS, let bytes else { return nil }
    defer { plist_mem_free(bytes) }
    return try? PropertyListSerialization.propertyList(from: Data(bytes: bytes, count: Int(length)), format: nil)
}

func explain(_ e: lockdownd_error_t) -> DeviceError {
    switch e {
    case LOCKDOWN_E_PASSWORD_PROTECTED: DeviceError("Unlock the device with its passcode, then try again.")
    case LOCKDOWN_E_PAIRING_DIALOG_RESPONSE_PENDING: DeviceError("Tap Trust on the device and enter its passcode.")
    case LOCKDOWN_E_USER_DENIED_PAIRING: DeviceError("This Mac isn’t trusted by the device. Reconnect it and tap Trust.")
    case LOCKDOWN_E_INVALID_HOST_ID, LOCKDOWN_E_MISSING_PAIR_RECORD, LOCKDOWN_E_INVALID_CONF, LOCKDOWN_E_PAIRING_FAILED: DeviceError("The device needs to trust this Mac. Unlock it, reconnect the cable and tap Trust.")
    case LOCKDOWN_E_INVALID_SERVICE: DeviceError("The device doesn’t offer this service. Some tools need Developer Mode.")
    default: DeviceError("The device didn’t respond as expected (lockdown error \(e.rawValue)).")
    }
}

public enum DeviceMonitor {
    public static func connected() -> [DeviceRef] {
        var list: UnsafeMutablePointer<idevice_info_t?>?, count: Int32 = 0
        guard idevice_get_device_list_extended(&list, &count) == IDEVICE_E_SUCCESS, let list else { return [] }
        defer { idevice_device_list_extended_free(list) }
        var found: [String: DeviceRef] = [:]
        for i in 0..<Int(count) {
            guard let d = list[i] else { continue }
            let udid = String(cString: d.pointee.udid), wifi = d.pointee.conn_type == CONNECTION_NETWORK
            // A cable beats Wi-Fi when both are available.
            if found[udid] == nil || !wifi { found[udid] = DeviceRef(udid: udid, isWiFi: wifi) }
        }
        return found.values.sorted { $0.udid < $1.udid }
    }

    /// Emits the current list right away and after every connect or disconnect.
    public static func changes() -> AsyncStream<[DeviceRef]> {
        AsyncStream { continuation in
            final class Box { let c: AsyncStream<[DeviceRef]>.Continuation; init(_ c: AsyncStream<[DeviceRef]>.Continuation) { self.c = c } }
            let box = Unmanaged.passRetained(Box(continuation))
            var context: idevice_subscription_context_t?
            idevice_events_subscribe(&context, { _, data in
                let box = Unmanaged<Box>.fromOpaque(data!).takeUnretainedValue()
                box.c.yield(DeviceMonitor.connected())
            }, box.toOpaque())
            continuation.yield(connected())
            nonisolated(unsafe) let held = context
            continuation.onTermination = { _ in if let held { idevice_events_unsubscribe(held) }; box.release() }
        }
    }
}

extension String { func appendingName(_ n: String) -> String { hasSuffix("/") ? self + n : self + "/" + n } }

/// File access over AFC. The protocol is strictly request/response, hence the lock.
final class AFCFiles: DeviceFiles, @unchecked Sendable {
    private let client: afc_client_t
    private let house: house_arrest_client_t?
    /// Keeps the connection alive for sessions handed out to views; nil for the one the device owns itself.
    private let owner: LiveDevice?
    private let lock = NSLock()
    private let root: String

    init(client: afc_client_t, owner: LiveDevice?, house: house_arrest_client_t? = nil, root: String = "") {
        self.client = client; self.owner = owner; self.house = house; self.root = root
    }
    deinit { afc_client_free(client); if let house { house_arrest_client_free(house) } }

    private func full(_ p: String) -> String { root + (p.hasPrefix("/") ? p : "/" + p) }
    private func ok(_ e: afc_error_t, _ what: String) throws {
        guard e != AFC_E_SUCCESS else { return }
        switch e {
        case AFC_E_PERM_DENIED: throw DeviceError("iOS doesn’t allow \(what) here.")
        case AFC_E_OBJECT_NOT_FOUND: throw DeviceError("That item is no longer on the device.")
        case AFC_E_NO_SPACE_LEFT: throw DeviceError("The device is out of space.")
        case AFC_E_MUX_ERROR, AFC_E_NOT_ENOUGH_DATA: throw DeviceError("The connection to the device was lost.")
        default: throw DeviceError("\(what.capitalized) failed: \(String(cString: afc_strerror(e))).")
        }
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    /// Names only: one round trip, however large the folder.
    func names(_ path: String) throws -> [String] {
        try locked {
            var raw: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
            try ok(afc_read_directory(client, full(path), &raw), "reading")
            defer { afc_dictionary_free(raw) }
            var out: [String] = [], i = 0
            while let p = raw?[i] {
                i += 1
                let name = String(cString: p)
                if name != "." && name != ".." && !name.isEmpty { out.append(name) }
            }
            return out
        }
    }

    /// Size, kind and date: one round trip per file.
    func stat(_ path: String) -> DeviceFile? {
        locked {
            var node: plist_t?
            guard afc_get_file_info_plist(client, full(path), &node) == AFC_E_SUCCESS else { return nil }
            defer { plist_free(node) }
            let d = foundation(node) as? [String: Any] ?? [:]
            func number(_ k: String) -> Int64 { (d[k] as? NSNumber)?.int64Value ?? Int64(d[k] as? String ?? "") ?? 0 }
            return DeviceFile(path: path, isDirectory: d["st_ifmt"] as? String == "S_IFDIR", size: number("st_size"), modified: Date(timeIntervalSince1970: Double(number("st_mtime")) / 1e9))
        }
    }

    static func sorted(_ files: [DeviceFile]) -> [DeviceFile] {
        files.map { ($0, $0.name.lowercased()) }.sorted { ($0.0.isDirectory ? 0 : 1, $0.1) < ($1.0.isDirectory ? 0 : 1, $1.1) }.map(\.0)
    }
    func list(_ path: String) throws -> [DeviceFile] { Self.sorted(try names(path).compactMap { stat(path.appendingName($0)) }) }

    func download(_ path: String, to target: URL, progress: Progress) throws {
        var file: UInt64 = 0
        try locked { try ok(afc_file_open(client, full(path), AFC_FOPEN_RDONLY, &file), "reading") }
        defer { _ = locked { afc_file_close(client, file) } }
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let out = try FileHandle(forWritingTo: target)
        do {
            defer { try? out.close() }
            // Large requests matter: each one costs a round trip over USB.
            var buffer = Data(count: 1 << 20), total: Int64 = 0
            while true {
                var got: UInt32 = 0
                // Locked per block, so listing folders stays responsive during a long copy.
                try locked { try ok(buffer.withUnsafeMutableBytes { afc_file_read(client, file, $0.bindMemory(to: CChar.self).baseAddress, UInt32($0.count), &got) }, "reading") }
                if got == 0 { break }
                try out.write(contentsOf: buffer.prefix(Int(got)))
                total += Int64(got)
                guard progress(total) else { throw CancellationError() }
            }
        } catch { try? FileManager.default.removeItem(at: target); throw error }
    }

    func upload(_ source: URL, to path: String, progress: Progress) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var file: UInt64 = 0
        try locked { try ok(afc_file_open(client, full(path), AFC_FOPEN_WRONLY, &file), "writing") }
        var total: Int64 = 0
        do {
            defer { _ = locked { afc_file_close(client, file) } }
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
                var sent = 0
                while sent < data.count {
                    var n: UInt32 = 0
                    try locked { try ok(data.withUnsafeBytes { afc_file_write(client, file, $0.bindMemory(to: CChar.self).baseAddress! + sent, UInt32(data.count - sent), &n) }, "writing") }
                    guard n > 0 else { throw DeviceError("The device stopped accepting data.") }
                    sent += Int(n)
                }
                total += Int64(data.count)
                guard progress(total) else { throw CancellationError() }
            }
        } catch { _ = locked { afc_remove_path(client, full(path)) }; throw error }
    }

    func delete(_ path: String) throws { try locked { try ok(afc_remove_path_and_contents(client, full(path)), "deleting") } }
    func makeFolder(_ path: String) throws { try locked { try ok(afc_make_directory(client, full(path)), "creating a folder") } }
    func rename(_ path: String, to new: String) throws { try locked { try ok(afc_rename_path(client, full(path), full(new)), "renaming") } }
}

public final class LiveDevice: Device, @unchecked Sendable {
    public let ref: DeviceRef
    private let device: idevice_t
    private let lock = NSLock()
    private var media: AFCFiles?
    /// Further connections for work that is limited by round trips rather than bandwidth.
    private var extra: [AFCFiles] = []
    private var turn = 0
    private var springboard: sbservices_client_t?

    public init(_ ref: DeviceRef) throws {
        self.ref = ref
        var d: idevice_t?
        let options = idevice_options(rawValue: IDEVICE_LOOKUP_USBMUX.rawValue | IDEVICE_LOOKUP_NETWORK.rawValue)
        guard idevice_new_with_options(&d, ref.udid, options) == IDEVICE_E_SUCCESS, let d else { throw DeviceError("The device is no longer connected.") }
        device = d
    }
    deinit {
        // Services must close before the connection they run on.
        media = nil; extra = []
        if let springboard { sbservices_client_free(springboard) }
        idevice_free(device)
    }

    private func lockdown<T>(_ body: (lockdownd_client_t) throws -> T) throws -> T {
        var c: lockdownd_client_t?
        let e = lockdownd_client_new_with_handshake(device, &c, label)
        guard e == LOCKDOWN_E_SUCCESS, let c else { throw explain(e) }
        defer { lockdownd_client_free(c) }
        return try body(c)
    }

    public func info() throws -> DeviceInfo {
        var i = DeviceInfo()
        i.udid = ref.udid
        try lockdown { c in
            func domain(_ name: String?) -> [String: Any] {
                var p: plist_t?
                guard lockdownd_get_value(c, name, nil, &p) == LOCKDOWN_E_SUCCESS else { return [:] }
                defer { plist_free(p) }
                return foundation(p) as? [String: Any] ?? [:]
            }
            func bytes(_ d: [String: Any], _ k: String) -> Int64 { (d[k] as? NSNumber)?.int64Value ?? 0 }
            let main = domain(nil), disk = domain("com.apple.disk_usage"), battery = domain("com.apple.mobile.battery"), backup = domain("com.apple.mobile.backup")
            func text(_ k: String) -> String { main[k] as? String ?? "" }
            i.name = text("DeviceName"); i.productType = text("ProductType"); i.osVersion = text("ProductVersion"); i.build = text("BuildVersion")
            i.serial = text("SerialNumber"); i.phone = text("PhoneNumber"); i.imei = text("InternationalMobileEquipmentIdentity"); i.wifiAddress = text("WiFiAddress")
            i.modelNumber = text("ModelNumber"); i.regionInfo = text("RegionInfo")
            i.capacity = bytes(disk, "TotalDiskCapacity"); i.unused = bytes(disk, "AmountDataAvailable"); i.dataCapacity = bytes(disk, "TotalDataCapacity"); i.free = bytes(disk, "TotalDataAvailable")
            i.photos = bytes(disk, "PhotoUsage"); i.apps = bytes(disk, "MobileApplicationUsage")
            i.battery = Int(bytes(battery, "BatteryCurrentCapacity")); i.isCharging = battery["BatteryIsCharging"] as? Bool ?? false
            i.wifiEnabled = domain("com.apple.mobile.wireless_lockdown")["EnableWifiConnections"] as? Bool ?? false
            i.willEncrypt = backup["WillEncrypt"] as? Bool ?? false
        }
        // Battery wear is a bonus: not every iOS version reports it.
        try? diagnostics { c in
            var p: plist_t?
            guard diagnostics_relay_query_ioregistry_entry(c, nil, "IOPMPowerSource", &p) == DIAGNOSTICS_RELAY_E_SUCCESS else { return }
            defer { plist_free(p) }
            guard let r = (foundation(p) as? [String: Any])?["IORegistry"] as? [String: Any] else { return }
            i.cycleCount = (r["CycleCount"] as? NSNumber)?.intValue
            if let design = (r["DesignCapacity"] as? NSNumber)?.doubleValue, design > 0,
               let full = ((r["NominalChargeCapacity"] ?? r["AppleRawMaxCapacity"]) as? NSNumber)?.doubleValue {
                i.batteryHealth = min(100, Int((full / design * 100).rounded()))
            }
        }
        return i
    }

    private func diagnostics(_ body: (diagnostics_relay_client_t) throws -> Void) throws {
        var c: diagnostics_relay_client_t?
        guard diagnostics_relay_client_start_service(device, &c, label) == DIAGNOSTICS_RELAY_E_SUCCESS, let c else { throw DeviceError("Couldn’t reach the device’s diagnostics service. Unlock it and try again.") }
        defer { diagnostics_relay_goodbye(c); diagnostics_relay_client_free(c) }
        try body(c)
    }

    // MARK: Files

    private func files() throws -> AFCFiles {
        lock.lock(); defer { lock.unlock() }
        if let media { return media }
        let f = try openFiles()
        media = f
        return f
    }
    private func openFiles() throws -> AFCFiles {
        var c: afc_client_t?
        guard afc_client_start_service(device, &c, label) == AFC_E_SUCCESS, let c else { throw DeviceError("Couldn’t open the device’s files. Unlock it and tap Trust if asked.") }
        return AFCFiles(client: c, owner: nil)
    }
    private func pool() throws -> [AFCFiles] {
        let main = try files()
        lock.lock(); defer { lock.unlock() }
        // The device may allow fewer; work simply spreads over what there is.
        while extra.count < 5, let f = try? openFiles() { extra.append(f) }
        return [main] + extra
    }

    private func details(_ paths: [String]) throws -> [DeviceFile] {
        let pool = try pool()
        var found = [DeviceFile?](repeating: nil, count: paths.count)
        found.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: pool.count) { n in
                // Every connection writes only its own slots.
                for i in stride(from: n, to: paths.count, by: pool.count) { out[i] = pool[n].stat(paths[i]) }
            }
        }
        return found.compactMap { $0 }
    }

    public func list(_ path: String) throws -> [DeviceFile] {
        let names = try files().names(path)
        return names.count < 24 ? try files().list(path) : AFCFiles.sorted(try details(names.map { path.appendingName($0) }))
    }

    public func photos(known: [String: DeviceFile], found: ([DeviceFile]) -> Bool) throws {
        let f = try files()
        for folder in try f.names("/DCIM").filter({ !$0.hasPrefix(".") }).sorted(by: >) {
            guard let names = try? f.names("/DCIM/" + folder) else { continue }
            let paths = names.filter(PhotoKinds.contains).map { "/DCIM/\(folder)/\($0)" }
            let old = paths.compactMap { known[$0] }
            let new = try details(paths.filter { known[$0] == nil })
            guard found(old + new) else { throw CancellationError() }
        }
    }

    public func thumbnail(_ path: String, to: URL) -> Bool {
        guard path.hasPrefix("/DCIM/"), let pool = try? pool() else { return false }
        lock.lock(); turn += 1; let f = pool[turn % pool.count]; lock.unlock()
        // iOS keeps a small JPEG of every photo and video under this fixed name.
        return (try? f.download("/PhotoData/Thumbnails/V2\(path)/5005.JPG", to: to) { _ in !Task.isCancelled }) != nil
    }
    public func download(_ path: String, to: URL, progress: Progress) throws { try files().download(path, to: to, progress: progress) }
    public func upload(_ source: URL, to path: String, progress: Progress) throws { try files().upload(source, to: path, progress: progress) }
    public func delete(_ path: String) throws { try files().delete(path) }
    public func makeFolder(_ path: String) throws { try files().makeFolder(path) }
    public func rename(_ path: String, to: String) throws { try files().rename(path, to: to) }

    public func appFiles(_ app: String) throws -> DeviceFiles {
        var h: house_arrest_client_t?
        guard house_arrest_client_start_service(device, &h, label) == HOUSE_ARREST_E_SUCCESS, let h else { throw DeviceError("Couldn’t open app documents. Unlock the device and try again.") }
        var reply: plist_t?
        let sent = house_arrest_send_command(h, "VendDocuments", app) == HOUSE_ARREST_E_SUCCESS && house_arrest_get_result(h, &reply) == HOUSE_ARREST_E_SUCCESS
        let answer = foundation(reply) as? [String: Any] ?? [:]
        plist_free(reply)
        var c: afc_client_t?
        guard sent, answer["Error"] == nil, afc_client_new_from_house_arrest_client(h, &c) == AFC_E_SUCCESS, let c else {
            house_arrest_client_free(h)
            throw DeviceError("This app doesn’t share its documents.")
        }
        return AFCFiles(client: c, owner: self, house: h, root: "/Documents")
    }

    public func crashReports() throws -> DeviceFiles {
        let service = try lockdown { c -> lockdownd_service_descriptor_t in
            var s: lockdownd_service_descriptor_t?
            let e = lockdownd_start_service(c, "com.apple.crashreportcopymobile", &s)
            guard e == LOCKDOWN_E_SUCCESS, let s else { throw explain(e) }
            return s
        }
        defer { lockdownd_service_descriptor_free(service) }
        var c: afc_client_t?
        guard afc_client_new(device, service, &c) == AFC_E_SUCCESS, let c else { throw DeviceError("Couldn’t open crash reports.") }
        return AFCFiles(client: c, owner: self)
    }

    // MARK: Apps

    private func installer<T>(_ body: (instproxy_client_t) throws -> T) throws -> T {
        var c: instproxy_client_t?
        guard instproxy_client_start_service(device, &c, label) == INSTPROXY_E_SUCCESS, let c else { throw DeviceError("Couldn’t reach the app installer. Unlock the device and try again.") }
        defer { instproxy_client_free(c) }
        return try body(c)
    }

    private func options(_ d: [String: Any]) throws -> plist_t? {
        let data = try PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0)
        var p: plist_t?
        _ = data.withUnsafeBytes { plist_from_memory($0.bindMemory(to: CChar.self).baseAddress, UInt32(data.count), &p, nil) }
        return p
    }

    public func apps(withSizes: Bool) throws -> [DeviceApp] {
        try installer { c in
            // Asking only for what's shown makes this several times faster.
            let o = try options(["ApplicationType": "User", "ReturnAttributes": ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "UIFileSharingEnabled", "CFBundleDocumentTypes", "UIBackgroundModes", "NSCameraUsageDescription", "NSMicrophoneUsageDescription"] + (withSizes ? ["StaticDiskUsage", "DynamicDiskUsage"] : [])])
            defer { plist_free(o) }
            var p: plist_t?
            guard instproxy_browse(c, o, &p) == INSTPROXY_E_SUCCESS else { throw DeviceError("Couldn’t list the installed apps.") }
            defer { plist_free(p) }
            return (foundation(p) as? [[String: Any]] ?? []).compactMap { a in
                guard let id = a["CFBundleIdentifier"] as? String else { return nil }
                func n(_ k: String) -> Int64 { (a[k] as? NSNumber)?.int64Value ?? 0 }
                return DeviceApp(id: id, name: (a["CFBundleDisplayName"] ?? a["CFBundleName"]) as? String ?? id, version: a["CFBundleShortVersionString"] as? String ?? "",
                                 appBytes: n("StaticDiskUsage"), dataBytes: n("DynamicDiskUsage"), sharesFiles: a["UIFileSharingEnabled"] as? Bool ?? false,
                                 playsAudio: PlayerMusic.isPlayer(id, a))
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public func icon(_ app: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if springboard == nil { sbservices_client_start_service(device, &springboard, label) }
        guard let springboard else { return nil }
        var png: UnsafeMutablePointer<CChar>?, size: UInt64 = 0
        guard sbservices_get_icon_pngdata(springboard, app, &png, &size) == SBSERVICES_E_SUCCESS, let png else { return nil }
        defer { free(png) }
        return Data(bytes: png, count: Int(size))
    }

    /// SpringBoard request that libimobiledevice has no function for.
    private func springBoard(_ request: [String: Any]) throws -> [String: Any] {
        let service = try lockdown { c -> lockdownd_service_descriptor_t in
            var s: lockdownd_service_descriptor_t?
            let e = lockdownd_start_service(c, "com.apple.springboardservices", &s)
            guard e == LOCKDOWN_E_SUCCESS, let s else { throw explain(e) }
            return s
        }
        defer { lockdownd_service_descriptor_free(service) }
        var c: property_list_service_client_t?
        guard property_list_service_client_new(device, service, &c) == PROPERTY_LIST_SERVICE_E_SUCCESS, let c else { throw DeviceError("Couldn’t reach the home screen service.") }
        defer { property_list_service_client_free(c) }
        let p = try options(request)
        defer { plist_free(p) }
        var reply: plist_t?
        guard property_list_service_send_binary_plist(c, p) == PROPERTY_LIST_SERVICE_E_SUCCESS,
              property_list_service_receive_plist_with_timeout(c, &reply, 15000) == PROPERTY_LIST_SERVICE_E_SUCCESS else { throw DeviceError("The home screen service didn’t answer.") }
        defer { plist_free(reply) }
        return foundation(reply) as? [String: Any] ?? [:]
    }

    public func wallpaper(lockScreen: Bool) throws -> Data {
        // The preview request covers both screens; the older one only knows the home screen.
        let preview = try? springBoard(["command": "getWallpaperPreviewImage", "wallpaperName": lockScreen ? "lockscreen" : "homescreen"])
        if let d = preview?["pngData"] as? Data, !d.isEmpty { return d }
        guard !lockScreen, let d = try springBoard(["command": "getHomeScreenWallpaperPNGData"])["pngData"] as? Data, !d.isEmpty else { throw DeviceError("This device doesn’t share its wallpaper.") }
        return d
    }

    public func homeLayout() throws -> HomeLayout {
        var c: sbservices_client_t?
        guard sbservices_client_start_service(device, &c, label) == SBSERVICES_E_SUCCESS, let c else { throw DeviceError("Couldn’t reach the home screen service. Unlock the device and try again.") }
        defer { sbservices_client_free(c) }
        var state: plist_t?
        guard sbservices_get_icon_state(c, &state, "2") == SBSERVICES_E_SUCCESS else { throw DeviceError("The home screen layout isn’t available.") }
        defer { plist_free(state) }
        return HomeLayout(state: foundation(state))
    }

    /// Install and uninstall report back on a library thread; this turns that into a plain blocking call.
    private final class Job {
        let done = DispatchSemaphore(value: 0)
        var error: String?
        var percent: (Int) -> Void = { _ in }
    }
    private static let jobCallback: instproxy_status_cb_t = { _, status, data in
        guard let data, let d = foundation(status) as? [String: Any] else { return }
        let job = Unmanaged<Job>.fromOpaque(data).takeUnretainedValue()
        if let p = d["PercentComplete"] as? Int { job.percent(p) }
        if let e = d["Error"] as? String { job.error = d["ErrorDescription"] as? String ?? e; job.done.signal() }
        else if d["Status"] as? String == "Complete" { job.done.signal() }
    }
    private func run(_ job: Job, _ start: (instproxy_client_t, UnsafeMutableRawPointer) -> instproxy_error_t) throws {
        try installer { c in
            guard start(c, Unmanaged.passUnretained(job).toOpaque()) == INSTPROXY_E_SUCCESS else { throw DeviceError("The device refused the request.") }
            // Freeing the client joins the library's thread, so `job` can't be used after this scope.
            guard job.done.wait(timeout: .now() + 900) == .success else { throw DeviceError("The device took too long to answer.") }
        }
        if let e = job.error { throw DeviceError(e) }
    }

    public func install(_ ipa: URL, status: @escaping (Int) -> Void) throws {
        let f = try files(), remote = "/PublicStaging/\(UUID().uuidString).ipa"
        try? f.makeFolder("/PublicStaging")
        try f.upload(ipa, to: remote) { _ in !Task.isCancelled }
        defer { try? f.delete(remote) }
        let job = Job(); job.percent = status
        try run(job) { instproxy_install($0, String(remote.dropFirst()), nil, Self.jobCallback, $1) }
    }
    public func uninstall(_ app: String) throws { try run(Job()) { instproxy_uninstall($0, app, nil, Self.jobCallback, $1) } }

    // MARK: Tools

    public func setName(_ name: String) throws {
        try lockdown { c in
            let e = lockdownd_set_value(c, nil, "DeviceName", plist_new_string(name))
            guard e == LOCKDOWN_E_SUCCESS else { throw explain(e) }
        }
    }

    public func setWiFi(_ on: Bool) throws {
        try lockdown { c in
            let e = lockdownd_set_value(c, "com.apple.mobile.wireless_lockdown", "EnableWifiConnections", plist_new_bool(on ? 1 : 0))
            guard e == LOCKDOWN_E_SUCCESS else { throw explain(e) }
        }
    }

    public func power(_ action: PowerAction) throws {
        try diagnostics { c in
            let none = diagnostics_relay_action_t(rawValue: 0)
            let e = switch action {
            case .restart: diagnostics_relay_restart(c, none)
            case .shutDown: diagnostics_relay_shutdown(c, none)
            case .sleep: diagnostics_relay_sleep(c)
            }
            guard e == DIAGNOSTICS_RELAY_E_SUCCESS else { throw DeviceError("The device refused to \(action.rawValue.lowercased()).") }
        }
    }

    public func screenshot() throws -> Data {
        var c: screenshotr_client_t?
        guard screenshotr_client_start_service(device, &c, label) == SCREENSHOTR_E_SUCCESS, let c else {
            throw DeviceError("iOS only allows this with Developer Mode on and a developer disk image mounted; from iOS 17 it isn’t available over this connection.")
        }
        defer { screenshotr_client_free(c) }
        var data: UnsafeMutablePointer<CChar>?, size: UInt64 = 0
        guard screenshotr_take_screenshot(c, &data, &size) == SCREENSHOTR_E_SUCCESS, let data else { throw DeviceError("The device didn’t return a picture.") }
        defer { free(data) }
        return Data(bytes: data, count: Int(size))
    }

    public func console(_ line: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) throws {
        var c: syslog_relay_client_t?
        guard syslog_relay_client_start_service(device, &c, label) == SYSLOG_RELAY_E_SUCCESS, let c else { throw DeviceError("Couldn’t open the device console. Unlock it and try again.") }
        defer { syslog_relay_client_free(c) }
        var buffer = [CChar](repeating: 0, count: 65536), pending: [UInt8] = []
        while !isCancelled() {
            var got: UInt32 = 0
            let e = syslog_relay_receive_with_timeout(c, &buffer, UInt32(buffer.count), &got, 250)
            if e != SYSLOG_RELAY_E_SUCCESS && e != SYSLOG_RELAY_E_TIMEOUT { throw DeviceError("The console connection ended.") }
            for b in buffer.prefix(Int(got)) {
                if b == 10 { if !pending.isEmpty { line(String(decoding: pending, as: UTF8.self)); pending.removeAll(keepingCapacity: true) } }
                else if b != 0 { pending.append(UInt8(bitPattern: b)) }
            }
        }
    }
}
