import AppKit
import CedricCore

/// CEDRIC_OWL_CHECK_A11Y=1 (a one-line JSON file, CEDRIC_OPEN): keyboard and
/// VoiceOver access to the owl and his hint bubble (astra-717, astra-718,
/// astra-863, astra-864).
/// CEDRIC_OWL_CHECK_A11Y=cards (Ask Cedric on, the fake engine): Tab and
/// Shift-Tab reach an Ask card's buttons (astra-807).
@MainActor
enum OwlA11yCheck {
    static func check(_ ok: Bool, _ what: String) { OwlCheck.check(ok, what) }
    static func after(_ s: Double, _ f: @escaping @MainActor () -> Void) { OwlCheck.after(s, f) }

    static func name(_ r: NSResponder?) -> String {
        guard let r else { return "nil" }
        if let b = r as? NSButton { return "button(\(b.title))" }
        if let v = r as? NSView { return "\(type(of: v))" }
        return "\(type(of: r))"
    }

    static func menuItem(_ sel: Selector) -> NSMenuItem? {
        func find(_ m: NSMenu?) -> NSMenuItem? {
            for i in m?.items ?? [] {
                if i.action == sel { return i }
                if let f = find(i.submenu) { return f }
            }
            return nil
        }
        return find(NSApp.mainMenu)
    }

    /// The item's enabled state after the menu updates it, as when opened.
    static func enabled(_ sel: Selector) -> Bool? {
        guard let i = menuItem(sel) else { return nil }
        i.menu?.update()
        return i.isEnabled
    }

    static func waitBubble(_ owl: OwlController, up: Bool = true, timeout: Double = 20, _ then: @escaping @MainActor () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if (owl.bubble != nil) == up || Date() > deadline { then(); return }
            after(0.25) { poll() }
        }
        poll()
    }

    // MARK: The owl and the bubble

    static func run(_ tab: EditorWindowController, out: String) {
        guard let window = tab.window, let owl = tab.owl else { check(false, "a tab with the owl"); OwlCheck.finish(out); return }
        // astra-863: the owl is in the accessibility tree, as a button.
        check(owl.owl.isAccessibilityElement(), "the owl is an accessibility element")
        check(owl.owl.accessibilityRole() == .button, "the owl's role is button")
        var tree: [AnyObject] = []
        func walk(_ e: AnyObject, _ depth: Int) {
            guard depth < 12 else { return }
            tree.append(e)
            for k in e.accessibilityChildren?() ?? [] { walk(k as AnyObject, depth + 1) }
        }
        walk(window, 0)
        check(tree.contains { $0 === owl.owl }, "the owl is in the window's accessibility tree (\(tree.count) elements)")
        // astra-717 / astra-863: VoiceOver's press opens his popover.
        let pressed = owl.owl.accessibilityPerformPress()
        after(0.5) {
            check(pressed && owl.popoverShown, "VoiceOver press on the owl opens his popover")
            owl.closePopover()
            // astra-717: Space on the owl, once it has keyboard focus, presses it.
            if window.makeFirstResponder(owl.owl), window.firstResponder === owl.owl {
                owl.owl.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: " ",
                                                      charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
                after(0.5) {
                    check(owl.popoverShown, "Space on the focused owl opens his popover")
                    owl.closePopover()
                    window.makeFirstResponder(tab.textView)
                    bubble(tab, owl, window, out: out)
                }
            } else {
                print("owlcheck: (Full Keyboard Access off: the owl isn't a keyboard focus stop; menu routes checked below)")
                bubble(tab, owl, window, out: out)
            }
        }
    }

    static func bubble(_ tab: EditorWindowController, _ owl: OwlController, _ window: NSWindow, out: String) {
        waitBubble(owl) {
            guard let b = owl.bubble else {
                check(false, "the owl offers a hint bubble"); OwlCheck.finish(out); return
            }
            check(true, "the owl offers a hint bubble")
            // astra-874: a named group.
            check(b.isAccessibilityElement() && b.accessibilityRole() == .group && b.accessibilityLabel() == b.hint.title,
                  "the bubble is a named accessibility group")
            // astra-718: announced with title and detail.
            check(owl.lastAnnouncement == b.announcement && owl.lastAnnouncement?.hasPrefix(b.hint.title) == true,
                  "the bubble is announced (\(owl.lastAnnouncement ?? "nil"))")
            check((owl.owl.accessibilityValue() as? String)?.contains(b.hint.title) == true, "the owl's value says a hint is waiting")
            check(menuItem(#selector(AppDelegate.fixOwlHintMenu(_:))) != nil && menuItem(#selector(AppDelegate.dismissOwlHintMenu(_:))) != nil
                  && menuItem(#selector(AppDelegate.showOwlHintMenu(_:))) != nil && menuItem(#selector(AppDelegate.toggleOwlQuietMenu(_:))) != nil
                  && menuItem(#selector(AppDelegate.showOwlOptionsMenu(_:))) != nil,
                  "the Cedric menu has Cedric's Options, Quiet for 1 Hour, Show Hint, Fix Hint and Dismiss Hint")
            check(enabled(#selector(AppDelegate.fixOwlHintMenu(_:))) == true && enabled(#selector(AppDelegate.dismissOwlHintMenu(_:))) == true,
                  "Fix Hint and Dismiss Hint are enabled while the bubble is up")
            check(enabled(#selector(AppDelegate.showOwlHintMenu(_:))) == false, "Show Hint is off while the bubble is up")

            // astra-864 (s9 F4): Return with a non-default button focused
            // presses that button, not the default Fix it.
            let before = tab.text
            guard let other = b.notNowButton, other !== b.defaultActionButton else {
                check(false, "the bubble has a non-default button"); OwlCheck.finish(out); return
            }
            check(window.makeFirstResponder(other), "a non-default bubble button (\(other.title)) takes focus")
            after(0.1) {
                check(b.defaultActionButton?.keyEquivalent == "", "the default's Return key equivalent steps aside while \(other.title) has focus")
                OwlCheck.key(window, "\r", code: 36, [])
                after(0.4) {
                    check(tab.text == before, "Return with \(other.title) focused does not apply the default Fix it")
                    check(owl.bubble == nil, "and presses \(other.title): the bubble closes")
                    window.makeFirstResponder(tab.textView)
                    NSApp.sendAction(#selector(AppDelegate.showOwlHintMenu(_:)), to: nil, from: nil)
                    waitBubble(owl, timeout: 10) {
                        guard let again = owl.bubble, let notNow = again.notNowButton else {
                            check(false, "Show Hint shows the hint again after Return on \(other.title)"); OwlCheck.finish(out); return
                        }
                        window.makeFirstResponder(notNow)
                        after(0.1) {
                            window.makeFirstResponder(tab.textView)
                            after(0.1) {
                                check(owl.bubble?.defaultActionButton?.keyEquivalent == "\r",
                                      "the default's Return comes back once no other bubble button has focus")
                                escape(tab, owl, window, out: out)
                            }
                        }
                    }
                }
            }
        }
    }

    static func escape(_ tab: EditorWindowController, _ owl: OwlController, _ window: NSWindow, out: String) {
        check(owl.bubble != nil, "the bubble is still up before Escape")
            // astra-718 / astra-864: Escape dismisses the bubble.
            OwlCheck.key(window, "\u{1b}", code: 53, [])
            after(0.3) {
                check(owl.bubble == nil, "Escape dismisses the hint bubble")
                // Escape with no bubble does nothing to the text.
                let text = tab.text
                OwlCheck.key(window, "\u{1b}", code: 53, [])
                check(tab.text == text, "Escape with no bubble leaves the text alone")
                menus(tab, owl, window, out: out)
            }
    }

    static func menus(_ tab: EditorWindowController, _ owl: OwlController, _ window: NSWindow, out: String) {
        check(enabled(#selector(AppDelegate.dismissOwlHintMenu(_:))) == false && enabled(#selector(AppDelegate.fixOwlHintMenu(_:))) == false,
              "Fix Hint and Dismiss Hint are off with no bubble")
        check(enabled(#selector(AppDelegate.showOwlHintMenu(_:))) == true, "Show Hint is on with no bubble and a recent hint")
        NSApp.sendAction(#selector(AppDelegate.showOwlHintMenu(_:)), to: nil, from: nil)
        waitBubble(owl, timeout: 10) {
            check(owl.bubble != nil, "Cedric › Show Hint shows the last hint again")
            // Cedric › Dismiss Hint: Not now.
            NSApp.sendAction(#selector(AppDelegate.dismissOwlHintMenu(_:)), to: nil, from: nil)
            after(0.3) {
                check(owl.bubble == nil, "Cedric › Dismiss Hint closes the bubble")
                NSApp.sendAction(#selector(AppDelegate.showOwlHintMenu(_:)), to: nil, from: nil)
                waitBubble(owl, timeout: 10) {
                    let before = tab.text
                    let sent = NSApp.sendAction(#selector(AppDelegate.fixOwlHintMenu(_:)), to: nil, from: nil)
                    after(0.4) {
                        check(tab.text != before && owl.bubble == nil, "Cedric › Fix Hint applies the hint's default action")
                        tab.undoManager?.undo()
                        tab.textView.undoManager?.undo()
                        check(tab.text == before, "one undo takes the fix back")
                        options(tab, owl, window, out: out)
                    }
                }
            }
        }
    }

    static func options(_ tab: EditorWindowController, _ owl: OwlController, _ window: NSWindow, out: String) {
        // astra-863: the popover from the menu.
        NSApp.sendAction(#selector(AppDelegate.showOwlOptionsMenu(_:)), to: nil, from: nil)
        after(0.5) {
            check(owl.popoverShown, "Cedric › Cedric's Options opens the owl's popover")
            let sent2 = NSApp.sendAction(#selector(AppDelegate.showOwlOptionsMenu(_:)), to: nil, from: nil)
            after(0.3) {
                check(!owl.popoverShown, "Cedric › Cedric's Options again closes it")
                // astra-717: Quiet for 1 Hour / Resume Hints from the menu.
                let quietItem = menuItem(#selector(AppDelegate.toggleOwlQuietMenu(_:)))
                quietItem?.menu?.update()
                check(quietItem?.title == String(localized: "Quiet for 1 Hour"), "the Quiet item says Quiet for 1 Hour (\(quietItem?.title ?? "nil"))")
                NSApp.sendAction(#selector(AppDelegate.toggleOwlQuietMenu(_:)), to: nil, from: nil)
                check(OwlHub.shared.coordinator.isQuiet, "Cedric › Quiet for 1 Hour turns Quiet on")
                // astra-724: his state is spoken, and so is the change.
                check(owl.owl.accessibilityValue() as? String == String(localized: "Quiet") && owl.lastAnnouncement == String(localized: "Cedric is quiet for 1 hour."),
                      "VoiceOver hears that he is quiet (\(owl.owl.accessibilityValue() ?? "nil"), \(owl.lastAnnouncement ?? "nil"))")
                quietItem?.menu?.update()
                check(quietItem?.title == String(localized: "Resume Hints"), "the Quiet item then says Resume Hints (\(quietItem?.title ?? "nil"))")
                NSApp.sendAction(#selector(AppDelegate.toggleOwlQuietMenu(_:)), to: nil, from: nil)
                check(!OwlHub.shared.coordinator.isQuiet, "Cedric › Resume Hints turns Quiet off")
                check(owl.owl.accessibilityValue() as? String != String(localized: "Quiet") && owl.lastAnnouncement == String(localized: "Cedric gives hints again."),
                      "VoiceOver hears that hints are back (\(owl.lastAnnouncement ?? "nil"))")
                OwlCheck.finish(out)
            }
        }
    }

    // MARK: Ask Cedric's cards (astra-807)

    static func runCards(_ tab: EditorWindowController, out: String) {
        guard let window = tab.window else { check(false, "the check could not go on"); OwlCheck.finish(out); return }
        OwlCheck.key(window, "/", code: 44, [.command, .option])
        after(0.5) {
            guard let chat = tab.owlChat, chat.isShown else { check(false, "Ask Cedric opens"); OwlCheck.finish(out); return }
            let snap = chat.snapshot()
            let long = (1...30).map { "// line \($0) of a long replacement that needs Show all" }.joined(separator: "\n")
            let edits = [("for i in items", "for item in items", "clearer name"),
                         ("var t = 0", "var t = 0\n" + long, "a long change")]
            let ps = edits.compactMap { try? OwlEditProposal.anchored(find: $0.0, replace: $0.1, reason: $0.2, in: snap).get() }
            chat.showProposals(ps)
            after(0.5) {
                let p = chat.panel
                check(chat.cards.count == 2, "two cards (\(chat.cards.count))")
                let showAll = chat.cards.flatMap { [$0.showAllButton!] }.filter { !$0.isHiddenOrHasHiddenAncestor }
                check(!showAll.isEmpty, "a card shows Show all")
                let wanted = chat.cards.flatMap { [$0.showAllButton!, $0.applyButton!, $0.skipButton!] }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled }
                check(wanted.allSatisfy(\.canBecomeKeyView), "every shown, enabled card button can take keyboard focus (\(wanted.count) buttons)")

                // Tab and Shift-Tab as real key events through the panel,
                // which moves the focus itself. The loop is left as the app
                // built it: recalculating it here hid that the cards were
                // never in it.
                @MainActor func walk(back: Bool) -> (reached: [NSResponder], seen: [String], question: Bool) {
                    p.makeFirstResponder(chat.input)
                    var reached: [NSResponder] = [], seen: [String] = [], question = false
                    for _ in 0..<40 {
                        OwlCheck.key(p, back ? "\u{19}" : "\t", code: 48, back ? [.shift] : [])
                        guard let r = p.firstResponder else { break }
                        reached.append(r)
                        seen.append(name(r))
                        if r === chat.input.currentEditor() { question = true }
                    }
                    return (reached, seen, question)
                }
                @MainActor func walkBoth(_ wanted: [NSButton], _ when: String) {
                    for back in [false, true] {
                        let w = walk(back: back)
                        let missed = wanted.filter { b in !w.reached.contains { $0 === b } }
                        check(missed.isEmpty, "\(back ? "Shift-Tab" : "Tab") reaches every card button\(when) (missed: \(missed.map(\.title)))")
                        // Neither shows the focus nor does anything with Space (astra-876).
                        check(!w.reached.contains { $0 === p || $0 is NSScroller }, "\(back ? "Shift-Tab" : "Tab") never stops on the panel itself or a scroll bar\(when)")
                        check(w.question, "\(back ? "Shift-Tab" : "Tab") comes back to the question\(when)")
                        print("owlcheck: walk\(when), \(back ? "back" : "forward"): \(w.seen)"); fflush(stdout)
                    }
                }
                walkBoth(wanted, "")

                // Space on Show all opens the change; Apply is in reach then.
                if let long = chat.cards.first(where: { !$0.showAllButton.isHiddenOrHasHiddenAncestor }) {
                    // One name each (a label beside the title was read as "Apply, Apply the change…"),
                    // and the dimmed Apply says why (astra-808).
                    for (b, verb) in [(long.applyButton!, "Apply"), (long.skipButton!, "Skip")] {
                        let said = b.accessibilityTitle() ?? "", label = b.accessibilityLabel() ?? ""
                        // Unset, the label reads as the button's text here; VoiceOver gets only the title.
                        check(said.contains("line") && (label == said || label == b.title), "\(verb) has one name with its lines (\(said) / \(label))")
                    }
                    check(!long.applyButton.isEnabled && (long.applyButton.accessibilityHelp() ?? "").contains("Show all"),
                          "the dimmed Apply says to open Show all first (\(long.applyButton.accessibilityHelp() ?? "none"))")
                    p.makeFirstResponder(long.showAllButton)
                    OwlCheck.key(p, " ", code: 49, [])
                    check(long.showAllButton.isHidden && long.applyButton.isEnabled, "Space on Show all opens the change and turns Apply on")
                    check((long.applyButton.accessibilityHelp() ?? "").isEmpty, "Apply's reason goes once it works")
                    walkBoth(chat.cards.flatMap { [$0.applyButton!, $0.skipButton!] }, " after Show all")
                }

                // Tab inside a card's before/after text moves on.
                if let d = chat.cards.first?.diffView {
                    p.makeFirstResponder(d)
                    d.doCommand(by: #selector(NSResponder.insertTab(_:)))
                    check(p.firstResponder !== d, "Tab in a card's before/after text moves on (to \(name(p.firstResponder)))")
                }
                OwlCheck.finish(out)
            }
        }
    }
}





