import AppKit
import CedricCore

/// Double-click (or Open) in a zip's list: a file Owlink can show opens in
/// a tab. Text opens as an unsaved tab named after the file, so an edit is
/// never saved into a copy that goes away; the rest opens in its viewer,
/// from a read-only copy that goes when the tab closes (ZipItemCopies).
extension ZipTabController {
    /// Where a file from the list was opened.
    enum OpenedItem {
        case viewer(URL)
        case text(UUID)
    }

    /// The clicked row, or the selected one from the keyboard.
    var clickedNode: ZipNode? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        return row < 0 ? nil : outline.item(atRow: row) as? ZipNode
    }

    @objc func openClickedRow(_ sender: Any?) {
        // A double-click on a column's title.
        if sender is NSOutlineView, outline.clickedRow < 0 { return }
        guard let node = clickedNode else { return }
        open(node)
    }

    func open(_ node: ZipNode) {
        if node.isDirectory {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
            return
        }
        guard let app = NSApp.delegate as? AppDelegate, let contents else { return }
        if let window = openedWindow(node, app) { window.makeKeyAndOrderFront(nil); return }
        guard !isBusy else { NSSound.beep(); return }
        if let problem = node.problem {
            let (title, detail) = ZipText.cantShow(node.name, problem)
            alert(title, detail)
            return
        }
        let folder: URL
        do { folder = try app.zipCopies.newFolder() } catch { cantOpen(error); return }
        showProgress(of: node.size, String(localized: "Opening “\(node.name)”…"))
        extraction = ZipExtraction.start(ZipExtractor(contents, zip: fileURL), nodes: [node], named: node.name, into: folder,
                                         progress: { [weak self] in self?.progress.doubleValue = Double($0) },
                                         done: { [self] in extractedToOpen($0, node, folder, app) })
        updateButtons()
    }

    private func openedWindow(_ node: ZipNode, _ app: AppDelegate) -> NSWindow? {
        switch opened[ObjectIdentifier(node)] {
        case .viewer(let url): return app.viewerTab(for: url)?.window
        case .text(let id): return app.tabs.first { $0.doc.id == id }?.window
        case nil: return nil
        }
    }

    private func extractedToOpen(_ result: Result<ZipExtractor.Result, any Error>, _ node: ZipNode, _ folder: URL, _ app: AppDelegate) {
        extraction = nil
        guard app.zipTabs.contains(where: { $0 === self }), case .success(let r) = result, let copy = r.created.first else {
            app.zipCopies.remove(folder)
            openEnded()
            if case .failure(let error) = result { cantOpen(error) }
            return
        }
        app.zipCopies.protect(copy)
        let read = LoadProgress()
        reading = read
        DispatchQueue.global(qos: .userInitiated).async {
            let kind = DocumentKind.detect(url: copy)
            let text = kind == .text ? Result { try AppDelegate.readInBackground(copy, progress: read) } : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.show(node, copy, text, stopped: read.isCancelled, app) }
            }
        }
    }

    /// `text` nil: a file for one of the viewers.
    private func show(_ node: ZipNode, _ copy: URL, _ text: Result<AppDelegate.BackgroundRead, any Error>?, stopped: Bool, _ app: AppDelegate) {
        reading = nil
        openEnded()
        guard !stopped, app.zipTabs.contains(where: { $0 === self }) else { app.zipCopies.remove(copy); return }
        guard let text else {
            app.open(copy)
            // It couldn't be opened, and has said so.
            if app.viewerTab(for: copy) == nil { app.zipCopies.remove(copy) } else { opened[ObjectIdentifier(node)] = .viewer(copy) }
            return
        }
        app.zipCopies.remove(copy)
        switch text {
        case .success(let read) where read.decoded.looksBinary:
            let (title, detail) = ZipText.cantShow(node.name, nil)
            alert(title, detail)
        case .success(let read): opened[ObjectIdentifier(node)] = .text(app.openTextFromZip(read, named: node.name).doc.id)
        case .failure(let error): cantOpen(error)
        }
    }

    private func openEnded() {
        statusBar.counts.stringValue = contents.map { ZipText.summary(files: $0.fileCount, size: $0.size) } ?? ""
        updateButtons()
    }

    private func cantOpen(_ error: any Error) {
        guard window?.isVisible == true, let (title, detail) = ZipText.failure(error) else { return }
        alert(title, detail)
    }
}

extension AppDelegate {
    /// A text file from a zip: an unsaved tab with the file's name, language
    /// and encoding. ⌘S asks where to save it.
    func openTextFromZip(_ read: BackgroundRead, named name: String) -> EditorWindowController {
        let open = tabs.filter { $0.doc.fileURL == nil }.map(\.doc.untitledName)
        let doc = EditorDocument(untitledName: UntitledNames.next(open: open, file: name))
        doc.namedLikeFile = true
        doc.apply(read.decoded)
        doc.languageChoice = read.language
        let tab = makeTab(doc, text: read.decoded.text, prepared: read.prepared)
        doc.markDirtyFromSession()
        tab.updateTitle()
        OwlHub.shared.documentOpened(tab)
        return tab
    }
}
