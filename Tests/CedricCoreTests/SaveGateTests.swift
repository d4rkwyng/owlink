import Testing
@testable import CedricCore

/// iOS save ordering (astra-51, fable-07): the decision the document asks before every save.
@Suite struct SaveGateTests {
    // MARK: astra-51 (autosave while Keep Mine / Use Theirs is pending)

    @Test func fixAutosaveHoldsWhileAConflictChoiceIsPending() {
        #expect(SaveGate.decide(trigger: .autosave, conflictPending: true, saveInFlight: false) == .holdForConflict)
    }

    @Test func fixAutosaveHoldsForAConflictEvenWhileASaveIsInFlight() {
        #expect(SaveGate.decide(trigger: .autosave, conflictPending: true, saveInFlight: true) == .holdForConflict)
    }

    @Test func guardAWaitingAutosaveDoesNotWriteOnceAConflictIsPending() {
        #expect(SaveGate.resave(after: [.autosave], conflictPending: true) == nil)
    }

    // MARK: fable-07 (overlapping saves)

    @Test func fixASaveWhileOneIsInFlightWaitsInsteadOfWriting() {
        #expect(SaveGate.decide(trigger: .explicit, conflictPending: false, saveInFlight: true) == .waitForInFlight)
        #expect(SaveGate.decide(trigger: .autosave, conflictPending: false, saveInFlight: true) == .waitForInFlight)
    }

    @Test func fixAWaitingExplicitSaveWritesAgainAfterTheInFlightOne() {
        #expect(SaveGate.resave(after: [.explicit], conflictPending: false) == .explicit)
    }

    @Test func fixAnExplicitSaveHoldsWhileAConflictChoiceIsPending() {
        #expect(SaveGate.decide(trigger: .explicit, conflictPending: true, saveInFlight: false) == .holdForConflict)
        #expect(SaveGate.decide(trigger: .explicit, conflictPending: true, saveInFlight: true) == .holdForConflict)
    }

    @Test func guardAWaitingExplicitSaveDoesNotWriteWhileAConflictChoiceIsPending() {
        #expect(SaveGate.resave(after: [.autosave, .explicit], conflictPending: true) == nil)
    }

    @Test func fixAWaitingAutosaveWritesAgainAfterTheInFlightOneWhenNoConflict() {
        #expect(SaveGate.resave(after: [.autosave], conflictPending: false) == .autosave)
    }

    // MARK: guards: normal saves still write

    @Test func guardAnAutosaveWithNoConflictStillWrites() {
        #expect(SaveGate.decide(trigger: .autosave, conflictPending: false, saveInFlight: false) == .write)
    }

    @Test func guardAnExplicitSaveWithNothingPendingStillWrites() {
        #expect(SaveGate.decide(trigger: .explicit, conflictPending: false, saveInFlight: false) == .write)
    }

    @Test func guardAnExplicitSaveWritesOnceTheConflictIsChosen() {
        #expect(SaveGate.decide(trigger: .explicit, conflictPending: false, saveInFlight: false) == .write)
    }

    @Test func fixAWaitingExplicitSaveBeatsAWaitingAutosaveOnceTheConflictIsChosen() {
        #expect(SaveGate.resave(after: [.autosave, .explicit], conflictPending: false) == .explicit)
    }

    @Test func guardNothingWaitingMeansNoResave() {
        #expect(SaveGate.resave(after: [], conflictPending: false) == nil)
    }
}
