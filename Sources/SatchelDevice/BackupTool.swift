import Foundation
import SatchelCore

public enum BackupProgress {
    /// "[=====     ]  42% Finished" → 42
    public static func percent(_ line: String) -> Double? {
        guard line.contains("% Finished"), let end = line.firstIndex(of: "%") else { return nil }
        return Double(line[..<end].split { !"0123456789.".contains($0) }.last ?? "")
    }
}

/// Runs libimobiledevice's backup program, which speaks the full mobilebackup2 protocol. A separate process also means
/// that a stuck transfer can always be stopped without taking the app down.
public final class BackupTool: @unchecked Sendable {
    public enum Job: Sendable {
        case backup(full: Bool)
        case restore(source: String, password: String?, settings: Bool, system: Bool, removeOthers: Bool, skipApps: Bool)
        case enableEncryption(String), disableEncryption(String), changePassword(old: String, new: String)
    }
    public enum Event: Sendable { case percent(Double), needsPasscode, status(String) }

    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false
    public init() {}

    public static func locate() -> URL? {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/idevicebackup2")
        return ([bundled] + ["/opt/homebrew/bin/idevicebackup2", "/usr/local/bin/idevicebackup2"].map { URL(fileURLWithPath: $0) })
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Asks the tool to stop; it tells the device first, which keeps the previous backup usable.
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.interrupt() }
    }

    /// Blocks until finished.
    public func run(_ job: Job, device: DeviceRef, folder: URL, events: @escaping (Event) -> Void) throws {
        guard let tool = Self.locate() else { throw DeviceError("The backup component is missing from the app. Rebuild it with scripts/build-app.sh.") }
        var args = ["-u", device.udid] + (device.isWiFi ? ["-n"] : [])
        var env = ProcessInfo.processInfo.environment
        // Passwords travel in the environment: arguments are visible to every process on the Mac.
        switch job {
        case .backup(let full): args += ["backup"] + (full ? ["--full"] : [])
        case .restore(let source, let password, let settings, let system, let remove, let skipApps):
            if source != device.udid { args += ["-s", source] }
            args += ["restore"] + (settings ? ["--settings"] : []) + (system ? ["--system"] : []) + (remove ? ["--remove"] : []) + (skipApps ? ["--skip-apps"] : [])
            env["BACKUP_PASSWORD"] = password
        case .enableEncryption(let p): args += ["encryption", "on"]; env["BACKUP_PASSWORD"] = p; env["BACKUP_PASSWORD_NEW"] = p
        case .disableEncryption(let p): args += ["encryption", "off"]; env["BACKUP_PASSWORD"] = p
        case .changePassword(let old, let new): args += ["changepw"]; env["BACKUP_PASSWORD"] = old; env["BACKUP_PASSWORD_NEW"] = new
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Spotlight would otherwise index hundreds of thousands of files with meaningless names, during the backup.
        let marker = folder.appending(path: ".metadata_never_index")
        if !FileManager.default.fileExists(atPath: marker.path) { FileManager.default.createFile(atPath: marker.path, contents: nil) }
        process.executableURL = tool
        process.arguments = args + [folder.path]
        process.environment = env

        // A pseudo-terminal keeps progress flowing; through a pipe it would arrive in 4 KB lumps.
        var master: Int32 = 0, slave: Int32 = 0
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw DeviceError("Couldn’t start the backup component.") }
        let output = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        process.standardOutput = output; process.standardError = output; process.standardInput = FileHandle.nullDevice
        lock.lock()
        do {
            if cancelled { throw CancellationError() }
            try process.run()
        } catch { lock.unlock(); close(master); close(slave); throw error }
        lock.unlock()
        close(slave)
        defer { close(master) }

        var recent: [String] = [], pending: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 8192)
        func handle(_ raw: String) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }
            if let p = BackupProgress.percent(line) { events(.percent(p)); return }
            if line.contains("passcode") { events(.needsPasscode) } else if !line.hasPrefix("[") { events(.status(line)) }
            recent.append(line); if recent.count > 40 { recent.removeFirst() }
        }
        while true {
            let n = read(master, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            for b in buffer[0..<n] {
                if b == 10 || b == 13 { handle(String(decoding: pending, as: UTF8.self)); pending.removeAll(keepingCapacity: true) } else { pending.append(b) }
            }
        }
        handle(String(decoding: pending, as: UTF8.self))
        process.waitUntilExit()
        if cancelled { throw CancellationError() }
        guard process.terminationStatus == 0, !recent.contains(where: { $0.contains("Failed") }) else { throw DeviceError(Self.explain(recent)) }
    }

    static func explain(_ lines: [String]) -> String {
        let all = lines.joined(separator: "\n")
        if all.contains("Error Code 105") || all.contains("Insufficient free disk space") { return "The iPhone or iPad says this backup is larger than the free space on the disk. Free up space, or choose an external disk in Satchel’s settings." }
        if all.contains("Error Code 208") || all.localizedCaseInsensitiveContains("device locked") { return "The device was locked. Unlock it, keep it awake and try again." }
        if all.localizedCaseInsensitiveContains("find my") || all.contains("Error Code 211") { return "Turn off Find My on the device before restoring." }
        if all.contains("Could not connect to lockdownd") { return "The device isn’t ready. Unlock it and tap Trust." }
        let useful = lines.last { $0.localizedCaseInsensitiveContains("error") || $0.contains("Failed") || $0.contains("Aborting") } ?? lines.last
        return useful ?? "The backup component stopped unexpectedly."
    }
}
