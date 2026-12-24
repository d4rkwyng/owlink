import UIKit
import CedricCore

extension EditorViewController {
    /// Replaces the whole text as the keyboard would, through UITextView. For
    /// the tests only: the system may change quotes in it, so the app
    /// itself writes through the text storage.
    func replaceAllText(with text: String) {
        guard let all = textView.textRange(from: textView.beginningOfDocument, to: textView.endOfDocument) else { return }
        let g = generation
        textView.replace(all, withText: text)
        if generation == g { textViewDidChange(textView) }
        // A whole-text replacement is the one edit that can leave large mode (as on the Mac).
        reevaluateWritingLarge()
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.scrollRangeToVisible(textView.selectedRange)
    }
}
