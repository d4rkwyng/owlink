import AppKit

extension NSView {
    /// VoiceOver says `text` now: for a result that appears without taking the focus.
    func announce(_ text: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
