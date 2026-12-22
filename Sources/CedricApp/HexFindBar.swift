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
        searchHex(select: true)
    }

    func hideHexFindBar() {
        hexFind?.stop()
        hexFind = nil
        findBar.isHidden = true
        findBar.showsReplace = false
        if let hex = hexPane?.hex { window?.makeFirstResponder(hex) }
    }

    /// The bar's text or an option changed: search after a short pause in
    /// typing, as in a text tab.
    func hexFindChanged() {
        searchHex(after: 0.15, select: true)
    }

    /// ⌘G / ⇧⌘G, Return / ⇧Return, the chevrons.
    func hexFindStep(backwards: Bool) {
        if !isFindBarOpen || findBar.findField.stringValue.isEmpty { showFindBar(replace: false); return }
        guard let state = hexFind else { return }
        // A press while a search runs waits for it: each press moves once,
        // and none starts a big file's search over.
        let current = state.query == findBar.findField.stringValue && state.options == findBar.options
        state.presses.append(backwards)
        if current, state.token != nil, state.pause == nil { return }
        if current, state.results != nil { nextHexStep() } else { searchHex(select: false) }
    }

    /// The view shows other bytes now (a reload, a rename): the matches are
    /// searched for again, the selection stays.
    func hexFindFileChanged() {
        guard let state = hexFind, isFindBarOpen else { return }
        state.presses = []
        searchHex(after: 0.15, select: false)
    }

    /// Finds every match, off the main thread. `select`: then the first one
    /// at or after the selection, unless the user has selected something else meanwhile.
    private func searchHex(after pause: TimeInterval = 0, select: Bool) {
        guard let pane = hexPane, let state = hexFind else { return }
        state.stop()
        state.results = nil
        if select { state.presses = [] }
        let query = findBar.findField.stringValue, options = findBar.options
        state.query = query
        state.options = options
        guard !query.isEmpty else { findBar.status.stringValue = ""; return }
        let started = pane.hex.viewport.selection
        let token = FindCancelToken()
        state.token = token
        let start = DispatchWorkItem { [weak self] in
            guard let self, let state = self.hexFind, state.token === token else { return }
            state.pause = nil
            // Its own reader: HexSource's page cache is for the main thread,
            // and the view reads through the tab's source while drawing.
            guard let reader = pane.hex.source.reader() else { state.token = nil; self.findBar.status.stringValue = ""; NSSound.beep(); return }
            FindJob.start(token: token, on: Self.findQueue, work: {
                try HexFind.find(query, options: options, in: reader, isCancelled: { token.isCancelled })
            }, deliver: { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self, let state = self.hexFind, state.token === token, self.hexPane === pane else { return }
                    state.token = nil
                    switch result {
                    case .failure(let error):
                        self.hexFindFailed(error)
                    case .success(let found):
                        state.results = found
                        let n = found.matches.count
                        self.findBar.status.stringValue = found.capped ? String(localized: "More than \(n.formatted()) matches")
                            : n == 1 ? String(localized: "1 match") : String(localized: "\(n) matches")
                        if select, pane.hex.viewport.selection == started,
                           let m = HexFind.step(found.matches, from: started?.lowerBound ?? 0, backwards: false) {
                            pane.hex.select(m)
                        }
                        self.nextHexStep()
                    }
                }
            })
        }
        state.pause = start
        if pause > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: start) } else { start.perform() }
    }

    /// The oldest press waiting, from the selection as it is now.
    private func nextHexStep() {
        guard let pane = hexPane, let state = hexFind, let found = state.results, !state.presses.isEmpty else { return }
        let backwards = state.presses.removeFirst()
        let sel = pane.hex.viewport.selection
        let from = (backwards ? sel?.lowerBound : sel?.upperBound) ?? 0
        guard found.capped else {
            if let m = HexFind.step(found.matches, from: from, backwards: backwards) { pane.hex.select(m) } else { NSSound.beep() }
            nextHexStep()
            return
        }
        // More matches than the list holds: the next one may need a search.
        guard let reader = pane.hex.source.reader() else { NSSound.beep(); return }
        let query = state.query, options = state.options
        let token = FindCancelToken()
        state.token = token
        FindJob.start(token: token, on: Self.findQueue, work: {
            try HexFind.step(query, options: options, in: reader, found: found, from: from, backwards: backwards, isCancelled: { token.isCancelled })
        }, deliver: { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, let state = self.hexFind, state.token === token, self.hexPane === pane else { return }
                state.token = nil
                switch result {
                case .failure(let error):
                    self.hexFindFailed(error)
                case .success(let m):
                    // The user selected something else meanwhile: theirs stays.
                    guard pane.hex.viewport.selection == sel else { state.presses = []; return }
                    if let m { pane.hex.select(m) } else { NSSound.beep() }
                    self.nextHexStep()
                }
            }
        })
    }

    private func hexFindFailed(_ error: Error) {
        hexFind?.presses = []
        switch error {
        case HexFind.Failure.tooLargeForRegex:
            findBar.status.stringValue = String(localized: "Regex search is limited to 256 MB in the hex view")
        case HexFind.Failure.invalidPattern:
            findBar.status.stringValue = String(localized: "Invalid pattern")
        default:
            findBar.status.stringValue = FindEngine.message(for: error) ?? ""
        }
    }
}

/// The hex find bar's search and its results.
@MainActor
final class HexFindState {
    /// What was searched for last, and what it found (nil: not finished, or it failed).
    var query = ""
    var options = FindOptions()
    var results: HexFind.Result?
    /// The search waiting out a typing pause, then the one running.
    var pause: DispatchWorkItem?
    var token: FindCancelToken?
    /// Find Next / Previous presses waiting for a search (true: backwards).
    var presses: [Bool] = []

    func stop() {
        pause?.cancel()
        pause = nil
        token?.cancel()
        token = nil
    }
}
