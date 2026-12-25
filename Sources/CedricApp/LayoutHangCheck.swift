import AppKit
import CedricCore

/// CEDRIC_CHECK=layouthang: edits and undos handled with no layout between them, as when keys queued up while the Mac was
/// busy. TextKit (macOS 15, 26 and 27) looped forever when it was then asked what is at a point below the text's end.
/// The actions are sent directly: as key events to an active app they come a turn apart, and nothing hangs.
@MainActor
extension DevChecks {
    nonisolated(unsafe) private static var mainThreadSeen = Date()

    static func layoutHangCheck(_ app: AppDelegate) {
        let start = "hello world\nTitle line\na\nb\nc\n"
        let beats = Timer(timeInterval: 0.1, repeats: true) { _ in mainThreadSeen = Date() }
        RunLoop.main.add(beats, forMode: .common)
        mainThreadSeen = Date()
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                if Date().timeIntervalSince(mainThreadSeen) > 10 {
                    FileHandle.standardOutput.write(Data("check: FAIL the main thread hangs\n".utf8))
                    _exit(3)
                }
            }
        }
        func perform(_ mods: NSEvent.ModifierFlags) {
            guard let item = menuItem("z", mods), let action = item.action, let w = frontWindow else { expect(false, "Undo and Redo are in the menu"); return }
            (w.firstResponder ?? w).tryToPerform(action, with: item)
        }
        func undo() { perform([.command]) }
        func redo() { perform([.command, .shift]) }
        func send(_ command: Selector) { NSApp.sendAction(command, to: nil, from: nil) }

        // The shortest way there.
        let tab = app.open(write("undo.md", start))!
        sized(tab)
        var steps: [Step] = [
            sync {
                focus(tab)
                guard let end = endOf("Title line", in: tab) else { return }
                tab.textView.setSelectedRange(NSRange(location: end, length: 0))
                send(#selector(AppDelegate.markdownTableMenu(_:)))
                expect(tab.text != start, "Insert Table changes the text")
                undo()
                expect(tab.text == start, "Undo is done at once", tab.text.debugDescription)
            },
            sync {
                selectText("world", in: tab)
                send(#selector(AppDelegate.markdownImageMenu(_:)))
                undo()
            },
            sync {},
            sync {
                expect(tab.text == start, "two commands, each undone at once, don't hang", tab.text.debugDescription)
                let all = NSRange(location: 0, length: (start as NSString).length)
                expect(tab.textView.visibleCharacterRange == all, "all of a short text is visible", "\(String(describing: tab.textView.visibleCharacterRange))")
            },
        ]

        // Editing in bursts, seeded.
        let commands = [#selector(AppDelegate.markdownBoldMenu(_:)), #selector(AppDelegate.markdownTableMenu(_:)),
                        #selector(AppDelegate.markdownImageMenu(_:)), #selector(AppDelegate.markdownQuoteMenu(_:)),
                        #selector(AppDelegate.markdownCodeBlockMenu(_:)), #selector(AppDelegate.markdownBulletListMenu(_:)),
                        #selector(AppDelegate.markdownBodyMenu(_:))]
        for n in 5...6 {
            var seed = UInt64(n)
            func pick(_ n: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Int((seed >> 33) % UInt64(n))
            }
            steps.append { next in
                let burst = app.open(write("burst\(n).md", start))!
                sized(burst)
                focus(burst)
                @MainActor func go(_ left: Int) {
                    if left == 0 { expect(true, "editing in bursts (\(n)) doesn't hang"); next(); return }
                    let len = (burst.text as NSString).length
                    switch pick(12) {
                    case 0...2: undo()
                    case 3: redo()
                    case 4: key("\r")
                    case 5, 6: key("x")
                    case 7:
                        let at = pick(len + 1)
                        burst.textView.setSelectedRange(NSRange(location: at, length: min(pick(8), len - at)))
                    default: send(commands[pick(commands.count)])
                    }
                    if left > 1, pick(3) != 0 { go(left - 1); return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20 + pick(280))) { go(left - 1) }
                }
                go(120)
            }
        }

        // A long text: what is visible is what the points at the view's top and bottom are in.
        steps += [
            sync {
                let long = app.open(write("long.md", (1...3000).map { "Line \($0) of a longer text.\n" }.joined()))!
                sized(long)
                focus(long)
                long.textView.scrollRangeToVisible((long.text as NSString).range(of: "Line 1500 "))
            },
            sync {
                guard let tv = app.tabs.first(where: { $0.doc.fileURL?.lastPathComponent == "long.md" })?.textView, let tlm = tv.textLayoutManager,
                      let r = tv.visibleCharacterRange,
                      let a = tlm.textLayoutFragment(for: CGPoint(x: 0, y: tv.visibleRect.minY - tv.textContainerOrigin.y)),
                      let b = tlm.textLayoutFragment(for: CGPoint(x: 0, y: tv.visibleRect.maxY - tv.textContainerOrigin.y))
                else { expect(false, "a long text has a visible range"); return }
                let top = tv.offset(of: a.rangeInElement.location), bottom = tv.offset(of: b.rangeInElement.endLocation)
                expect(top > 0 && r.location <= top && NSMaxRange(r) >= bottom, "in a long text, from the view's top to its bottom", "\(r), \(top) to \(bottom)")
                expect(r.length < 30_000, "and not the rest of it", "\(r)")
                var n = 0
                let t = CACurrentMediaTime()
                for _ in 0..<2000 { n += tv.visibleCharacterRange?.length ?? 0 }
                print(String(format: "check: layouthang visible range %.4f ms", (CACurrentMediaTime() - t) / 2))
                expect(n > 0, "asked 2,000 times")
            },
        ]
        run(steps)
    }
}
