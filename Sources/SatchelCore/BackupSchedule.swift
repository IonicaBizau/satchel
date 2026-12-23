import Foundation

/// When to back up by itself. A time missed because the Mac slept or the device was away is made up for later.
public struct BackupSchedule: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable { case off, daily, weekly }
    public struct Attempts: Sendable, Equatable {
        public var slot: Date, count: Int, last: Date
        public init(slot: Date, count: Int, last: Date) { self.slot = slot; self.count = count; self.last = last }
    }
    public static let retryAfter: TimeInterval = 3600, maxAttempts = 3

    public var kind: Kind
    /// Minutes after midnight.
    public var minutes: Int
    /// 1 is Sunday, as in Calendar.
    public var weekday: Int
    /// Times before this don't count, so switching it on doesn't start a backup at once.
    public var since: Date
    public init(kind: Kind, minutes: Int, weekday: Int, since: Date) { self.kind = kind; self.minutes = minutes; self.weekday = weekday; self.since = since }

    private var parts: DateComponents { DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0, weekday: kind == .weekly ? weekday : nil) }

    public func next(after now: Date, calendar: Calendar = .current) -> Date? {
        kind == .off ? nil : calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
    }
    /// The latest scheduled time that has passed.
    public func lastDue(_ now: Date, calendar: Calendar = .current) -> Date? {
        guard kind != .off, let d = calendar.nextDate(after: now.addingTimeInterval(1), matching: parts, matchingPolicy: .nextTime, direction: .backward), d >= since else { return nil }
        return d
    }
    /// The scheduled time to back up for now, if any.
    public func due(_ now: Date, lastBackup: Date?, attempts: Attempts?, calendar: Calendar = .current) -> Date? {
        guard let slot = lastDue(now, calendar: calendar), (lastBackup ?? .distantPast) < slot else { return nil }
        if let a = attempts, a.slot == slot, a.count >= Self.maxAttempts || now.timeIntervalSince(a.last) < Self.retryAfter { return nil }
        return slot
    }
}
