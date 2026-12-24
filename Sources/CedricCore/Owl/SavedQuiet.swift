import Foundation

/// Quiet for 1 Hour as it is saved, so quitting (or an update's relaunch) doesn't end it. In the same start of the
/// Mac the rest is measured by the time that passed (`AutomaticSend.systemUptime`), whatever its clock was set to in
/// between; after a restart only the clock is left to go by, and it never makes Quiet longer than it was asked for.
public struct SavedQuiet: Equatable, Sendable {
    public var end: Date
    public var length: TimeInterval
    public var deadline: TimeInterval
    public var bootSession: String?

    public init(end: Date, length: TimeInterval, deadline: TimeInterval, bootSession: String?) {
        self.end = end
        self.length = length
        self.deadline = deadline
        self.bootSession = bootSession
    }

    public init?(_ saved: [String: Any]?) {
        guard let end = saved?["end"] as? Date, let length = saved?["length"] as? Double,
              let deadline = saved?["deadline"] as? Double, length.isFinite, deadline.isFinite else { return nil }
        self.init(end: end, length: length, deadline: deadline, bootSession: saved?["boot"] as? String)
    }

    public var dictionary: [String: Any] {
        var d: [String: Any] = ["end": end, "length": length, "deadline": deadline]
        d["boot"] = bootSession
        return d
    }

    /// What is left of it; nil: it is over.
    public func remaining(now: Date, uptime: TimeInterval, bootSession: String?) -> TimeInterval? {
        let sameStart = bootSession != nil && bootSession == self.bootSession
        let left = min(sameStart ? deadline - uptime : end.timeIntervalSince(now), length)
        return left > 0 ? left : nil
    }

    /// Different after every start of the Mac; nil: the system doesn't say.
    public static var currentBootSession: String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
