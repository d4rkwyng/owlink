import UIKit
import CedricCore

@MainActor
final class DailyWordCounter {
    static let shared = DailyWordCounter()
    static let changed = Notification.Name("OwlinkDailyWordsChanged")

    private let defaults: UserDefaults
    private var log: DailyWordLog
    /// Follows the device's time zone: "today" is where you are now, not where Owlink was started (astra-334).
    private let calendar: Calendar
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        log = DailyWordLog.load(now: now(), calendar: calendar, defaults: defaults)
    }

    var wordsToday: Int { log.wordsToday }
    var target: Int? { log.target }

    func rebaseline(key: String, words: Int?) {
        if let words { log.rebaseline(key: key, words: words) } else { log.drop(key) }
    }

    func note(key: String, words: Int?) {
        guard let words else { log.drop(key); return }
        let day = DailyWords.dayString(for: now(), calendar: calendar)
        let rolled = roll(to: day)
        if log.note(key: key, words: words, on: day) || rolled {
            DailyWordDefaults.setWords(log.wordsToday, on: log.day, defaults: defaults)
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    func rebaseOriginal(key: String, original: Int) {
        let day = DailyWords.dayString(for: now(), calendar: calendar)
        let rolled = roll(to: day)
        if log.rebaseOriginal(key: key, original: original, on: day) || rolled {
            DailyWordDefaults.setWords(log.wordsToday, on: log.day, defaults: defaults)
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    func drop(_ key: String) { log.drop(key) }

    func setTarget(_ target: Int?) {
        guard log.setTarget(target) else { return }
        DailyWordDefaults.setTarget(log.target, in: defaults)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func roll() {
        if roll(to: DailyWords.dayString(for: now(), calendar: calendar)) {
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    private func roll(to day: String) -> Bool {
        log.roll(to: day, stored: { DailyWordDefaults.words(on: $0, defaults: defaults) })
    }
}
