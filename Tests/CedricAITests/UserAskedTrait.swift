import Foundation
import Testing
@testable import CedricAI

/// Runs each test it covers as something the user asked for (`BuiltInLoad.userAsked`), as Ask Cedric and Test
/// Connection run. For tests that call the client or an engine directly and are about something other than who asked:
/// unmarked work counts as automatic, and an automatic request with no consent check is not sent (`SendGate.mayPost`).
struct UserAskedTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await function() }
        try await BuiltInLoad.userAsked { try await function() }
    }
}

extension Trait where Self == UserAskedTrait {
    /// The requests this test makes are ones the user asked for.
    static var userAsked: Self { .init() }
}
