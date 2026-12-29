import Foundation
import Testing
@testable import CedricCore

/// Which line is whose, and which voices are one person.
@Suite struct SpeakersTests {
    typealias S = TranscriptText.Segment

    /// Words of half a second each, one after another from `start`.
    private func said(_ text: String, from start: Double) -> S {
        let words = text.split(separator: " ").enumerated().map { S(text: " " + $1, start: start + Double($0) / 2, end: start + Double($0 + 1) / 2) }
        return S(text: " " + text, start: start, end: start + Double(words.count) / 2, words: words)
    }

    @Test func aLineForEachSpeaker() {
        // One paragraph to the transcriber: nobody paused for two seconds.
        let t = Transcript([said("Shall we begin now?", from: 0), said("Yes, let us start.", from: 2), said("Then I go first.", from: 4)])
        #expect(t.lines.count == 1 && t.speakers == nil)
        let l = t.labeled([.init(speaker: 5, start: 0, end: 2), .init(speaker: 3, start: 2, end: 4), .init(speaker: 5, start: 4, end: 6)])
        #expect(l.lines == [.init(start: 0, text: "Shall we begin now?", speaker: 0), .init(start: 2, text: "Yes, let us start.", speaker: 1), .init(start: 4, text: "Then I go first.", speaker: 0)])
        #expect(l.speakers == ["", ""] && l.isUnsaved)
        #expect(l.text == "Speaker 1: Shall we begin now?\n\nSpeaker 2: Yes, let us start.\n\nSpeaker 1: Then I go first.\n")
    }

    /// A change heard a word late moves to the end of the sentence.
    @Test func sentencesStayWhole() {
        let t = Transcript([said("Shall we begin now? Yes, let us start.", from: 0)])
        for change in [1.5, 2, 2.5] {
            let l = t.labeled([.init(speaker: 0, start: 0, end: change), .init(speaker: 1, start: change, end: 4)])
            #expect(l.lines.map(\.text) == ["Shall we begin now?", "Yes, let us start."], "\(change)")
        }
    }

    @Test func aShortTurnIsNobodys() {
        let t = Transcript([said("Shall we begin now then?", from: 0), said("Yes.", from: 2.5), said("Then I will go first.", from: 3)])
        let turns: [SpeakerTurn] = [.init(speaker: 0, start: 0, end: 2.5), .init(speaker: 1, start: 2.5, end: 3), .init(speaker: 2, start: 3, end: 6)]
        let l = t.labeled(turns)
        #expect(l.lines.map(\.speaker) == [0, nil, 1] && l.lines.map(\.text) == ["Shall we begin now then?", "Yes.", "Then I will go first."])
        #expect(l.text.contains("\n\nYes.\n\n"))
        // One stray word inside a sentence is a mistake, not a turn.
        let one = Transcript([said("Shall we begin with the first item today or not", from: 0), said("No.", from: 8), said("We can do that next week.", from: 9)])
        let m = one.labeled([.init(speaker: 0, start: 0, end: 2), .init(speaker: 1, start: 2, end: 2.5), .init(speaker: 0, start: 2.5, end: 8), .init(speaker: 1, start: 8, end: 12)])
        #expect(m.lines.first?.text == "Shall we begin with the first item today or not" && m.lines.first?.speaker == 0)
    }

    @Test func oneSpeakerChangesNothing() {
        var t = Transcript([said("Shall we begin now?", from: 0)])
        t.isUnsaved = false
        for turns in [[], [SpeakerTurn(speaker: 0, start: 0, end: 2)]] {
            let l = t.labeled(turns)
            #expect(l.lines == t.lines && l.speakers == [] && !l.isUnsaved && l.text == t.text)
        }
    }

    /// No word is ever lost or moved, whatever the turns are.
    @Test func everyWordStays() {
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        for _ in 0..<300 {
            var at = 0.0
            let t = Transcript((0..<4).map { _ in
                let s = said((0...next(9)).map { "w\($0)\(next(4) == 0 ? "." : "")" }.joined(separator: " "), from: at)
                at = s.end + Double(next(5)) / 2
                return s
            })
            let turns = (0..<next(12)).map { _ in let s = Double(next(40)) / 2; return SpeakerTurn(speaker: next(3), start: s, end: s + Double(next(10)) / 2) }
            let l = t.labeled(turns)
            #expect(l.lines.map(\.text).joined(separator: " ") == t.lines.map(\.text).joined(separator: " "))
            #expect(l.lines.allSatisfy { $0.speaker.map { l.speakers!.indices.contains($0) } ?? true })
        }
    }

    @Test func aNameChangesEverywhere() throws {
        var t = Transcript(lines: [.init(start: 0, text: "A.", speaker: 0), .init(start: 1, text: "B.", speaker: 1), .init(start: 2, text: "C.", speaker: 0)], isUnsaved: false, speakers: ["", ""])
        t.rename(0, to: "Speaker 1")
        #expect(!t.isUnsaved, "the name it has")
        t.rename(0, to: "  Ada\nLovelace ")
        #expect(t.text == "Ada Lovelace: A.\n\nSpeaker 2: B.\n\nAda Lovelace: C.\n" && t.isUnsaved)
        t.rename(9, to: "Nobody")
        #expect(try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(t)) == t)
        t.rename(0, to: " ")
        #expect(t.name(0) == "Speaker 1")
        // Before speakers, and a damaged number.
        let old = try JSONDecoder().decode(Transcript.self, from: Data(#"{"lines":[{"start":0,"text":"A."},{"text":"B.","speaker":7}],"isUnsaved":true}"#.utf8))
        #expect(old.speakers == nil && old.text == "A.\n\nB.\n")
    }

    // MARK: Voices

    private func voice(_ window: Int, _ person: Int, clear: Bool = true, noise: Float = 0.1, active: Range<Int> = 0..<10) -> SpeakerGrouping.Voice {
        var v = [Float](repeating: 0, count: 8)
        v[person] = 1
        v[7] = noise * Float(window % 3 - 1)
        return .init(window: window, active: (0..<10).map(active.contains), isClear: clear, print: SpeakerGrouping.unit(v), features: v.map { $0 * 20 })
    }
    private let spread: [Float] = Array(repeating: 4, count: 8)

    @Test func theSameVoiceIsOnePerson() {
        let order = [0, 0, 1, 1, 2, 0, 2, 1, 0, 0, 2, 2]
        let voices = order.enumerated().map { voice($0, $1) } + [voice(12, 1, clear: false)]
        let who = SpeakerGrouping.people(voices, spread: spread)
        #expect(Set(who).count == 3 && zip(order, who).allSatisfy { a in zip(order, who).allSatisfy { ($0.0 == a.0) == ($0.1 == a.1) } })
        #expect(who[12] == who[2], "a short one joins the nearest")
        #expect(SpeakerGrouping.people([], spread: spread).isEmpty && SpeakerGrouping.people([voice(0, 3)], spread: spread) == [0])
    }

    @Test func voicesHeardTogetherAreDifferentPeople() {
        #expect(SpeakerGrouping.apart([[0.9, 0.8], [0.95, 0.1]]) == [1, 0])
        #expect(SpeakerGrouping.apart([[0.9], [0.8]]) == [0, 0], "unless there is only one")
    }

    @Test func turnsAreWhatMostWindowsHeard() {
        // Ten-second windows a second apart; the first person has the first half.
        let voices = (0..<3).flatMap { w in [voice(w, 0, active: 0..<(5 - w)), voice(w, 1, active: (5 - w)..<10)] }
        let turns = SpeakerGrouping.turns(voices, people: [0, 1, 0, 1, 0, 1], step: 1, length: 10, duration: 12)
        #expect(turns == [.init(speaker: 0, start: 0, end: 5), .init(speaker: 1, start: 5, end: 12)])
        #expect(SpeakerGrouping.turns([], people: [], step: 1, length: 10, duration: 12).isEmpty)
        #expect(SpeakerGrouping.turns(voices, people: [0, 1, 0, 1, 0, 1], step: 1, length: 10, duration: 0).isEmpty)
    }
}
