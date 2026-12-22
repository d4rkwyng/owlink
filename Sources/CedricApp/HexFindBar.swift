import AppKit
import CedricCore

/// The find bar in a tab showing a binary file as hex (astra-377). ⌘F
/// used to search the hidden, empty editor behind the hex view and report
/// 0 matches for text in the ASCII column. It now searches the file's
/// bytes (HexFind): the query as text, or as hex bytes when it reads as
/// hex. The hex view is read-only, so the bar shows no Replace.
extension EditorWindowController {
    /// The hex view is showing: Find searches its bytes.
    var findsInHex: Bool { hexPane != nil }

    func showHexFindBar() {
        guard let pane = hexPane else { return }
        findBar.isHidden = false
        findBar.showsReplace = false
        if hexFind == nil { hexFind = HexFindState() }
        // A selection of printable ASCII becomes the query, as a text selection does.
        if let sel = pane.hex.viewport.selection, sel.count < 200 {
            let bytes = pane.hex.source.bytes(offset: sel.lowerBound, count: Int(sel.count))
            if bytes.count == sel.count, bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
                findBar.findField.stringValue = String(decoding: bytes, as: UTF8.self)
            }
        }
        if window?.isKeyWindow == false { window?.makeKeyAndOrderFront(nil) }
        window?.makeFirstResponder(findBar.findField)
        findBar.findField.selectText(nil)
        runHexFind(step: nil)
    }

    func hideHexFindBar() {
        hexFind?.token?.cancel()
        hexFind = nil
        findBar.isHidden = true
        findBar.showsReplace = false
        if let hex = hexPane?.hex { window?.makeFirstResponder(hex) }
    }

    /// The bar's text or an option changed.
    func hexFindChanged() {
        runHexFind(step: nil)
    }

    /// ⌘G / ⇧⌘G, Return / ⇧Return, the chevrons.
    func hexFindStep(backwards: Bool) {
        if !isFindBarOpen || findBar.findField.stringValue.isEmpty { showFindBar(replace: false); return }
        runHexFind(step: backwards)
    }

    /// The file's bytes changed (reload, rename): search again, keep the selection.
    func hexFindFileChanged() {
        guard isFindBarOpen else { return }
        runHexFind(step: nil, select: false)
    }

    private func runHexFind(step backwards: Bool?, select: Bool = true) {
        guard let pane = hexPane, let state = hexFind else { return }
        state.token?.cancel()
        let query = findBar.findField.stringValue
        guard !query.isEmpty else {
            state.matches = []
            state.query = ""
            findBar.status.stringValue = ""
            return
        }
        let options = findBar.options
        // Its own reader: HexSource's page cache is for the main thread,
        // and the view reads through the tab's source while drawing.
        let url = pane.hex.source.url
        let token = FindCancelToken()
        state.token = token
        // Where to step from: the selection as it is now.
        let sel = pane.hex.viewport.selection
        let from: Int64 = backwards == true ? (sel?.lowerBound ?? 0) : (sel?.upperBound ?? 0)
        let cached = state.query == query && state.options == options && state.length == pane.hex.source.length
        Self.findQueue.async { [weak self] in
            let result: Result<HexFind.Result, Error>
            if cached {
                result = .success(HexFind.Result(matches: [], capped: false))
            } else if let source = try? HexSource(url: url) {
                result = Result { try HexFind.find(query, options: options, in: source, isCancelled: { token.isCancelled }) }
            } else {
                result = .success(HexFind.Result(matches: [], capped: false))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let state = self.hexFind, state.token === token, self.hexPane === pane else { return }
                    state.token = nil
                    if !cached {
                        switch result {
                        case .failure(let error):
                            state.matches = []
                            state.query = ""
                            if let f = error as? HexFind.Failure, f == .tooLargeForRegex {
                                self.findBar.status.stringValue = String(localized: "Regex search is limited to 256 MB in the hex view")
                            } else {
                                self.findBar.status.stringValue = String(localized: "Invalid pattern")
                            }
                            return
                        case .success(let found):
                            state.matches = found.matches
                            state.capped = found.capped
                            state.query = query
                            state.options = options
                            state.length = pane.hex.source.length
                        }
                    }
                    let n = state.matches.count
                    self.findBar.status.stringValue = state.capped ? String(localized: "More than \(n.formatted()) matches")
                        : n == 0 ? String(localized: "0 matches")
                        : n == 1 ? String(localized: "1 match") : String(localized: "\(n) matches")
                    guard select else { return }
                    if let backwards {
                        if let m = HexFind.step(state.matches, from: from, backwards: backwards) { pane.hex.select(m) } else { NSSound.beep() }
                    } else if let m = HexFind.step(state.matches, from: sel?.lowerBound ?? 0, backwards: false) {
                        pane.hex.select(m)
                    }
                }
            }
        }
    }
}

/// The hex find bar's last results.
@MainActor
final class HexFindState {
    var matches: [Range<Int64>] = []
    var capped = false
    var query = ""
    var options = FindOptions()
    var length: Int64 = -1
    var token: FindCancelToken?
}
