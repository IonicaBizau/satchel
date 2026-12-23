import Foundation
import AVFoundation
import ImageIO

public enum Ringtone {
    public static func make(from source: URL, start: Double, length: Double, to target: URL) async throws {
        guard let e = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else { throw CocoaError(.fileReadCorruptFile) }
        e.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: min(30, length), preferredTimescale: 600))
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await e.export(to: temp, as: .m4a)
        try? FileManager.default.removeItem(at: target)
        // An .m4r is an M4A file under another name.
        try FileManager.default.copyItem(at: temp, to: target)
    }
}

public enum Pictures {
    /// Re-encodes a photo and carries its metadata (date, place, camera) over.
    public static func jpeg(from source: URL, to target: URL, date: Date) throws {
        guard let s = CGImageSourceCreateWithURL(source as CFURL, nil), let d = CGImageDestinationCreateWithURL(target as CFURL, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImageFromSource(d, s, 0, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
        if date > .distantPast { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path) }
    }
}
