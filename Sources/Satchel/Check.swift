import SwiftUI
import SatchelCore

/// Results of backup checks, kept between launches.
enum CheckStore {
    private static let file = URL.homeDirectory.appending(path: "Library/Application Support/Satchel/checks.json")
    static func load() -> [String: BackupCheck] { (try? JSONDecoder().decode([String: BackupCheck].self, from: Data(contentsOf: file))) ?? [:] }
    static func save(_ all: [String: BackupCheck]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(all) else { return }
        try? d.write(to: file, options: .atomic)
        // It lists file names from the backup.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

struct CheckView: View {
    let session: BackupSession
    @Environment(AppModel.self) private var model
    @Local private var progress: Double?
    @Local private var work: Task<Void, Never>?
    var body: some View {
        let result = model.check(session.backup)
        Page {
            HStack(spacing: 18) {
                Image(systemName: progress != nil ? "hourglass" : result == nil ? "checklist" : result!.isGood ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 40)).foregroundStyle(result?.isGood == false && progress == nil ? Theme.warning : Theme.accent).frame(width: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress != nil ? "Checking…" : result?.summary ?? "Not checked yet").font(.title2.weight(.semibold))
                    if let progress { ProgressView(value: progress).frame(maxWidth: 320) }
                    else if let r = result { Text("\(r.files.formatted()) files and \(r.databases) databases checked, \(r.checked.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary).monospacedDigit() }
                    else { Text("Confirms that every file is there in full and that the main databases open.").foregroundStyle(.secondary) }
                }
                Spacer()
                if progress != nil { Button("Stop") { work?.cancel() } } else { Button(result == nil ? "Check Now" : "Check Again") { start() }.buttonStyle(.borderedProminent) }
            }
            if let r = result, progress == nil {
                if !r.isGood {
                    Text(r.isFinished ? "Make a new backup. If the problems stay, choose a full backup from the More menu on the device’s page, and check the disk." : "Make a new backup before relying on this one.").fixedSize(horizontal: false, vertical: true)
                }
                if !r.problems.isEmpty {
                    SectionTitle("Problems")
                    Card(padding: 0) {
                        LazyVStack(spacing: 0) {
                            ForEach(r.problems) { p in
                                HStack(spacing: 14) {
                                    Text(p.kind.rawValue).fontWeight(.medium).frame(width: 90, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 1) { Text((p.path as NSString).lastPathComponent).lineLimit(1); Text(p.domain + "/" + p.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                                    Spacer(minLength: 0)
                                }.padding(.horizontal, 14).padding(.vertical, 7)
                                Divider()
                            }
                            if r.problemCount > r.problems.count { Text("and \((r.problemCount - r.problems.count).formatted()) more").foregroundStyle(.secondary).padding(10) }
                        }
                    }
                }
            }
            Text("iOS doesn’t store checksums in backups. A file that kept its length but was altered on the disk can only be noticed inside the main databases, such as Messages, WhatsApp and Photos.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear { work?.cancel() }
    }
    private func start() {
        let r = session.reader, b = session.backup
        progress = 0
        work = Task {
            do {
                let c = try await offMain { try r.check { p in Task { @MainActor in if progress != nil { progress = p } }; return !Task.isCancelled } }
                model.remember(c, for: b)
            } catch is CancellationError {} catch { model.error = error.localizedDescription }
            progress = nil
        }
    }
}
