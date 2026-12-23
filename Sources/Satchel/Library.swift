import SwiftUI
import SatchelCore

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if model.backups.isEmpty { empty } else {
                Page {
                    if model.needsDiskAccess { accessNote }
                    ForEach(groups, id: \.0) { udid, list in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                SectionTitle(list[0].deviceName)
                                Text(list[0].modelName).foregroundStyle(.secondary)
                                Spacer()
                                Text(list.count == 1 ? "1 backup" : "\(list.count) backups").foregroundStyle(.secondary)
                            }
                            Card(padding: 0) {
                                VStack(spacing: 0) {
                                    ForEach(list) { b in
                                        BackupRow(backup: b)
                                        if b.id != list.last?.id { Divider().padding(.leading, 58) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("All Backups")
        .navigationSubtitle(model.backups.isEmpty ? "" : "\(model.backups.filter { !$0.isSnapshot }.reduce(0) { $0 + (model.sizes[$1.id] ?? 0) }.bytes), not counting snapshots")
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refreshBackups() } } }
    }

    private var groups: [(String, [Backup])] {
        Dictionary(grouping: model.backups, by: \.udid).map { ($0.key, $0.value) }.sorted { $0.1[0].date > $1.1[0].date }
    }

    private var empty: some View {
        VStack(spacing: 18) {
            HStack(alignment: .bottom, spacing: -26) {
                DeviceShape(productType: "iPad", height: 170)
                DeviceShape(productType: "iPhone", height: 140)
            }.padding(.bottom, 10)
            Text("Connect an iPhone or iPad").font(.title.weight(.semibold))
            Text("Use a cable, unlock the device and tap Trust. Satchel can then back it up, and you can look through everything inside.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Explore Sample Backup") { Task { await model.openSample() } }.controlSize(.large).buttonStyle(.borderedProminent)
            if model.needsDiskAccess { accessNote.frame(maxWidth: 520).padding(.top, 14) }
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var accessNote: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "lock.shield").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show backups made by Finder").fontWeight(.medium)
                    Text("macOS protects that folder. Turn on Full Disk Access for Satchel, then reopen it.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
            }
        }
    }
}

struct BackupRow: View {
    let backup: Backup
    @Environment(AppModel.self) private var model
    @Local private var hovering = false
    var body: some View {
        Button { model.place = .backup(backup.id, .overview) } label: {
            HStack(spacing: 14) {
                Image(systemName: backup.isSnapshot ? "clock.arrow.circlepath" : "archivebox").font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(backup.date.formatted(date: .long, time: .shortened)).fontWeight(.medium)
                    Text([backup.isSnapshot ? "Snapshot" : backup.isSample ? "Sample" : "Latest", "iOS \(backup.osVersion)"].joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if backup.isEncrypted { Label("Encrypted", systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary) }
                Text(model.sizes[backup.id]?.bytes ?? "…").monospacedDigit().foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).contentShape(.rect).background(hovering ? Color.primary.opacity(0.04) : .clear)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
    }
}
