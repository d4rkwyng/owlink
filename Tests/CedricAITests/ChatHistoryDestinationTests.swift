import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-302 (0.7.3 privacy): the earlier Q&A of an Ask chat goes only to the destination it was asked at. On-device
/// Q&A (which can quote the document) is never sent to a server after a switch, and one server's never to another.
@Suite struct ChatHistoryDestinationTests {
    static let device = OwlChatDestination.device("builtIn")
    static let serverA = OwlChatDestination.server(URL(string: "http://192.168.1.5:1234/v1")!)
    static let serverB = OwlChatDestination.server(URL(string: "http://192.168.1.5:11434/v1")!)

    static func turns(_ n: Int, at destination: String?) -> [OwlChatEntry] {
        var h: [OwlChatEntry] = []
        for i in 1...n {
            h.append(OwlChatEntry(role: .user, text: "SECRET-Q\(i)", destination: destination))
            h.append(OwlChatEntry(role: .owl, text: "SECRET-A\(i)", destination: destination))
        }
        return h
    }

    static func messages(_ history: [OwlChatEntry], to destination: String) -> [OwlChatMessage] {
        let s = OwlDocumentSnapshot(text: "one\ntwo\n", generation: 1, fileName: "a.txt", language: "plain")
        let ctx = OwlChatContext.build(s, scope: .visible, budget: 6000)!
        return OwlPrompts.chatMessages(question: "now", context: ctx, language: "Plain", fileName: "a.txt", history: history,
                                       destination: destination, toolsOn: false, model: "x", server: OwlChatDestination.isServer(destination))
    }

    /// Everything but the system prompt and the final question: the earlier turns.
    static func earlierTurns(_ m: [OwlChatMessage]) -> [OwlChatMessage] { Array(m.dropFirst().dropLast()) }

    /// RED 1: on-device Q&A, then the request is for a server.
    @Test func onDeviceQAIsNotSentToAServer() {
        let m = Self.messages(Self.turns(2, at: Self.device), to: Self.serverA)
        #expect(Self.earlierTurns(m).isEmpty, "earlier turns sent to a server: \(Self.earlierTurns(m))")
    }

    /// RED 2: server A's Q&A, then the request is for server B (another port).
    @Test func oneServersQAIsNotSentToAnotherServer() {
        let m = Self.messages(Self.turns(2, at: Self.serverA), to: Self.serverB)
        #expect(Self.earlierTurns(m).isEmpty, "earlier turns sent to another server: \(Self.earlierTurns(m))")
    }

    /// RED 3: an entry with no tag (history from before the fix, or an append that did not tag) never goes to a server.
    @Test func anUntaggedEntryIsNeverSentToAServer() {
        let m = Self.messages(Self.turns(2, at: nil), to: Self.serverA)
        #expect(Self.earlierTurns(m).isEmpty, "untagged turns sent to a server: \(Self.earlierTurns(m))")
    }

    /// RED 4: the same switch through the runner: what the engine is handed has no earlier turns.
    @Test func theRunnerSendsNoEarlierTurnsToAServerEngine() async throws {
        let engine = Recording(destination: Self.serverB)
        let s = OwlDocumentSnapshot(text: "one\ntwo\n", generation: 1, fileName: "a.txt", language: "plain")
        let ctx = OwlChatContext.build(s, scope: .visible, budget: 6000)!
        let req = OwlChatRequest(question: "now", context: ctx, snapshot: s,
                                 history: Self.turns(2, at: Self.serverA) + Self.turns(1, at: Self.device) + Self.turns(1, at: nil),
                                 useTools: false, prose: true)
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        let sent = engine.sent
        #expect(!sent.isEmpty)
        for m in sent { #expect(Self.earlierTurns(m).isEmpty, "sent: \(Self.earlierTurns(m))") }
    }

    /// GUARD: the same destination keeps the last two Q&As, as before.
    @Test func theSameServerKeepsTheLastTwoQAs() {
        let m = Self.messages(Self.turns(4, at: Self.serverA), to: Self.serverA)
        #expect(Self.earlierTurns(m) == [.user("SECRET-Q3"), .assistant("SECRET-A3"), .user("SECRET-Q4"), .assistant("SECRET-A4")])
    }

    @Test func theSameOnDeviceEngineKeepsTheLastTwoQAs() {
        let m = Self.messages(Self.turns(3, at: Self.device), to: Self.device)
        #expect(Self.earlierTurns(m) == [.user("SECRET-Q2"), .assistant("SECRET-A2"), .user("SECRET-Q3"), .assistant("SECRET-A3")])
    }

    /// GUARD: a server's Q&A, then back on a device, is not sent to the other engine either (equal destinations only).
    @Test func aServersQAIsNotSentToADevice() {
        let m = Self.messages(Self.turns(2, at: Self.serverA), to: Self.device)
        #expect(Self.earlierTurns(m).isEmpty)
    }

    /// GUARD: after a switch, only the turns asked at the new destination go; the others stay in the transcript.
    @Test func onlyTheTurnsAskedAtThisDestinationAreSent() {
        let h = Self.turns(1, at: Self.device) + [OwlChatEntry(role: .user, text: "at-server", destination: Self.serverA),
                                                  OwlChatEntry(role: .owl, text: "server-answer", destination: Self.serverA)]
        #expect(Self.earlierTurns(Self.messages(h, to: Self.serverA)) == [.user("at-server"), .assistant("server-answer")])
    }

    /// GUARD: an untagged entry is still sent to an on-device engine (nothing leaves the Mac).
    @Test func anUntaggedEntryStillGoesToADevice() {
        let m = Self.messages(Self.turns(1, at: nil), to: Self.device)
        #expect(Self.earlierTurns(m) == [.user("SECRET-Q1"), .assistant("SECRET-A1")])
    }

    /// GUARD: the divider note is a note entry: never in a request, at any destination.
    @Test func theDividerNoteIsNeverSent() {
        let note = OwlChatEntry(role: .note, text: "Earlier conversation stays on this Mac", destination: Self.serverA)
        let h = Self.turns(1, at: Self.serverA) + [note]
        for d in [Self.serverA, Self.serverB, Self.device] {
            let all = Self.messages(h, to: d)
            for m in all {
                switch m {
                case .user(let t), .assistant(let t), .system(let t): #expect(!t.contains("Earlier conversation"))
                default: break
                }
            }
        }
    }

    /// GUARD: server tags are normalized: case, an explicit default port, the path.
    @Test func serverTagsAreNormalized() {
        let a = OwlChatDestination.server(URL(string: "HTTP://Mac.Local/v1")!)
        let b = OwlChatDestination.server(URL(string: "http://mac.local:80/v1")!)
        #expect(a == b)
        #expect(a != OwlChatDestination.server(URL(string: "https://mac.local/v1")!))
        #expect(a != OwlChatDestination.server(URL(string: "http://mac.local:8080/v1")!))
        #expect(OwlChatDestination.of(LocalAISettings(backend: .lmStudio, baseURL: URL(string: "http://192.168.1.5:1234/v1")!)) == Self.serverA)
    }

    /// RED 5: the note when the destination changes, and what it must not say.
    @Test func theDividerNoteWordingAndWhen() {
        let toServer = OwlChatDestination.dividerNote(previous: Self.device, current: Self.serverA)
        #expect(toServer == "Earlier conversation stays on this Mac")
        let between = OwlChatDestination.dividerNote(previous: Self.serverA, current: Self.serverB)
        #expect(between == "Earlier conversation not sent to 192.168.1.5")
        #expect(OwlChatDestination.dividerNote(previous: Self.serverA, current: Self.serverA) == nil)
        #expect(OwlChatDestination.dividerNote(previous: nil, current: Self.serverA) == "Earlier conversation stays on this Mac")
        for note in [toServer, between].compactMap({ $0 }) {
            #expect(!note.localizedCaseInsensitiveContains("delet") && !note.localizedCaseInsensitiveContains("cleared")
                    && !note.localizedCaseInsensitiveContains("removed"))
        }
    }

    /// RED 6: "Auto" resolves to server X after the question was added (tagged from the settings, here the device).
    /// The pending question and answer are re-tagged server:X (`OwlChatStore.retagLast` calls `retagTrailing`);
    /// when the destination then switches to server Y, they are not sent to Y.
    @Test func theRetagFollowsTheResolvedEngineAndStopsAtASwitch() {
        let earlier = Self.turns(1, at: Self.device)
        let pending = [OwlChatEntry(role: .user, text: "PENDING-Q", destination: Self.device),
                       OwlChatEntry(role: .owl, text: "PENDING-A", destination: Self.device)]
        let retagged = OwlChatDestination.retagTrailing(earlier + pending, to: Self.serverA)
        #expect(retagged.suffix(2).map(\.destination) == [Self.serverA, Self.serverA])
        #expect(retagged.prefix(2).map(\.destination) == [Self.device, Self.device], "earlier turns keep their own tag")
        #expect(Self.earlierTurns(Self.messages(retagged, to: Self.serverA)) == [.user("PENDING-Q"), .assistant("PENDING-A")])
        let toB = Self.messages(retagged, to: Self.serverB)
        #expect(Self.earlierTurns(toB).isEmpty, "sent to server B: \(Self.earlierTurns(toB))")
    }

    /// RED 7 (Mac parity): a question and answer added before the engine is known are tagged pending, not with the
    /// settings' destination: when the engine is never made (no engine, a failed make, Stop) they match no server.
    @Test func entriesAddedBeforeTheEngineResolvesMatchNoServer() {
        var h = Self.turns(1, at: Self.device)
        h = OwlChatDestination.appending(OwlChatEntry(role: .user, text: "PENDING-Q"), to: h, current: Self.serverA)
        h = OwlChatDestination.appending(OwlChatEntry(role: .owl, text: ""), to: h, current: Self.serverA)
        #expect(h.suffix(2).map(\.destination) == [OwlChatDestination.pending, OwlChatDestination.pending])
        for server in [Self.serverA, Self.serverB] {
            let sent = Self.earlierTurns(Self.messages(h, to: server))
            #expect(sent.isEmpty, "pending entries sent to \(server): \(sent)")
        }
    }

    /// After the engine resolves (server A), the pending pair is A's and only A's.
    @Test func thePendingPairBecomesTheResolvedServers() {
        var h = OwlChatDestination.appending(OwlChatEntry(role: .user, text: "PENDING-Q"), to: [], current: Self.serverB)
        h = OwlChatDestination.appending(OwlChatEntry(role: .owl, text: "PENDING-A"), to: h, current: Self.serverB)
        h = OwlChatDestination.retagTrailing(h, to: Self.serverA)
        #expect(Self.earlierTurns(Self.messages(h, to: Self.serverA)) == [.user("PENDING-Q"), .assistant("PENDING-A")])
        #expect(Self.earlierTurns(Self.messages(h, to: Self.serverB)).isEmpty)
    }

    /// GUARD: the note still shows when a question follows one asked elsewhere (it uses the settings' destination).
    @Test func theDividerNoteStillComesBeforeTheQuestion() {
        let h = OwlChatDestination.appending(OwlChatEntry(role: .user, text: "q"), to: Self.turns(1, at: Self.device), current: Self.serverA)
        #expect(h.dropLast().last?.role == .note && h.dropLast().last?.text == "Earlier conversation stays on this Mac")
    }

    /// A question still pending (never answered) says nothing about where the earlier conversation was: no note.
    @Test func aPendingQuestionAsksForNoNote() {
        #expect(OwlChatDestination.dividerNote(previous: OwlChatDestination.pending, current: Self.serverA) == nil)
    }

    /// The script check adds the question, then the scan, then the answer: the re-tag reaches the question across the scan.
    @Test func theRetagReachesTheQuestionAcrossAScanLine() {
        let h = [OwlChatEntry(role: .user, text: "q", destination: OwlChatDestination.pending),
                 OwlChatEntry(role: .scan, text: "scan"), OwlChatEntry(role: .owl, text: "", destination: OwlChatDestination.pending)]
        let r = OwlChatDestination.retagTrailing(h, to: Self.serverA)
        #expect(r.map(\.destination) == [Self.serverA, nil, Self.serverA])
    }

    final class Recording: OwlChatEngine, @unchecked Sendable {
        let destination: String
        private let lock = NSLock()
        private var log: [[OwlChatMessage]] = []
        init(destination: String) { self.destination = destination }
        var usesServer: Bool { OwlChatDestination.isServer(destination) }
        var title: String { "Recording" }
        var scoreKey: String { "recording" }
        var contextBudget: Int { 100_000 }
        var sent: [[OwlChatMessage]] { lock.withLock { log } }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            lock.withLock { log.append(messages) }
            return .answer("Fine.")
        }
    }
}
