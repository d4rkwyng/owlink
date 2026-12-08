import Foundation
import Testing
@testable import CedricCore

/// Save as Encoding on a followed tab (batch E, 2026-12-07). The app call site
/// is AppKit; these cover the decision it asks Core for, not the call order.
@Suite struct FollowConversionTests {
    @Test func refusedConversionKeepsFollow_FIX() {
        #expect(!FollowConversion.stopsFollow(text: "caf\u{E9} \u{2603}", converting: .latin1),
                "a conversion the text can't survive must not stop Follow")
    }

    @Test func acceptedConversionStopsFollow_GUARD() {
        #expect(FollowConversion.stopsFollow(text: "caf\u{E9}", converting: .latin1))
        #expect(FollowConversion.stopsFollow(text: "caf\u{E9} \u{2603}", converting: .utf8))
    }
}
