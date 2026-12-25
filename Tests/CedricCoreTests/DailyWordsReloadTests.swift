import Testing
import CedricCore

@Suite struct DailyWordsReloadTests {
    private let day = "2026-11-20"

    private var beforeReload: DailyWordLedger {
        DailyWordLedger(words: DailyWords(day: day, words: 10), counts: ["a": 100])
    }

    @Test func reloadCountArrivesBeforeNextNote() {
        var ledger = beforeReload.beginningBaseline(key: "a")
        ledger = ledger.rebasing(key: "a", original: 5000, on: day)
        #expect(ledger.words.words == 10)
        #expect(ledger.counts["a"] == 5000)

        ledger = ledger.noting(key: "a", current: 5003, on: day)
        #expect(ledger.words.words == 13)
    }

    @Test func noteBeforeReloadCountCreditsOnlyNewWordsOnce() {
        var ledger = beforeReload.beginningBaseline(key: "a")
        ledger = ledger.noting(key: "a", current: 5004, on: day)
        #expect(ledger.words.words == 10)
        #expect(ledger.counts["a"] == 5004)

        ledger = ledger.rebasing(key: "a", original: 5000, on: day)
        #expect(ledger.words.words == 14)
        #expect(ledger.counts["a"] == 5004)
        #expect(ledger.rebasing(key: "a", original: 5000, on: day) == ledger)
    }

    @Test func logKeepsPendingNoteAcrossMidnight() {
        let tomorrow = "2026-11-21"
        var log = DailyWordLog(ledger: beforeReload)
        log.beginBaseline(key: "a")
        let noted = log.note(key: "a", words: 5004, on: day)
        #expect(!noted)
        #expect(log.wordsToday == 10)

        let rolled = log.roll(to: tomorrow, stored: { _ in 0 })
        #expect(rolled)
        #expect(log.wordsToday == 0)
        let credited = log.rebaseOriginal(key: "a", original: 5000, on: tomorrow)
        #expect(credited)
        #expect(log.wordsToday == 4)
        let repeated = log.rebaseOriginal(key: "a", original: 5000, on: tomorrow)
        #expect(!repeated)
        #expect(log.wordsToday == 4)
    }

    @Test func firstOpenStillCreditsTypingBeforeCount() {
        var ledger = DailyWordLedger(words: DailyWords(day: day, words: 0))
        ledger = ledger.noting(key: "a", current: 12, on: day)
        #expect(ledger.words.words == 0)
        ledger = ledger.rebasing(key: "a", original: 5, on: day)
        #expect(ledger.words.words == 7)
        #expect(ledger.counts["a"] == 12)
    }

    @Test func beginningBaselineClearsOnlyTheReloadedDocument() {
        var ledger = beforeReload
        ledger.counts["b"] = 42
        ledger.appliedBaseline = ["a": 100, "b": 40]
        ledger = ledger.beginningBaseline(key: "a")
        #expect(ledger.counts == ["b": 42])
        #expect(ledger.appliedBaseline == ["b": 40])
        #expect(ledger.words == beforeReload.words)
    }

    @Test func synchronousReloadStillReplacesTheBaseline() {
        var ledger = beforeReload.rebaselined(key: "a", words: 5000)
        #expect(ledger.words.words == 10)
        #expect(ledger.counts["a"] == 5000)
        ledger = ledger.noting(key: "a", current: 5003, on: day)
        #expect(ledger.words.words == 13)
    }
}
