import Foundation

/// Every message of some conversations, newest first, with the text folded into one block of bytes that can be scanned in milliseconds.
final class MessageIndex {
    private let entries: [(Conversation, Message)]
    private var bytes: [UInt8] = []
    /// Where each entry's text ends in `bytes`.
    private var ends: [Int] = []

    /// Ignores case and accents, so "sarbatori" finds "Sărbători".
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    init(_ list: [(Conversation, Message)]) {
        entries = list.filter { !$0.1.text.isEmpty }.sorted { $0.1.date > $1.1.date }
        ends.reserveCapacity(entries.count)
        for e in entries {
            bytes += Self.fold(e.1.text).utf8
            bytes.append(0) // Keeps a match from running into the next message.
            ends.append(bytes.count)
        }
    }

    func search(_ needle: String, limit: Int) -> [(Conversation, Message)] {
        let wanted = Array(Self.fold(needle).utf8)
        guard !wanted.isEmpty, !wanted.contains(0) else { return [] }
        var out: [(Conversation, Message)] = []
        bytes.withUnsafeBytes { all in
            var from = 0, entry = 0
            while out.count < limit, from < all.count, let hit = memmem(all.baseAddress! + from, all.count - from, wanted, wanted.count) {
                let at = all.baseAddress!.distance(to: UnsafeRawPointer(hit))
                while ends[entry] <= at { entry += 1 }
                out.append(entries[entry])
                from = ends[entry]
            }
        }
        return out
    }
}
