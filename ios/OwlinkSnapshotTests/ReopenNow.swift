import UIKit
import CedricCore

extension EditorViewController {
    /// Reopen with Encoding with the file read here and now. For the tests only: the app reads it off the main thread.
    @discardableResult
    func reopen(with e: TextEncoding) -> Bool { reopen(with: e, data: document.bytesForReopen()) }
}
