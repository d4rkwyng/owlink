import AppKit
import CedricCore

/// In-process check of 3D model tabs (Scripts/model-check.sh).
///
///   CEDRIC_CHECK=model          opens an STL (binary and text) and a 3MF,
///                               turns and zooms, Open as Text, reload, a
///                               damaged file, typing beside a big model;
///                               ends by saving the session
///   CEDRIC_CHECK=modelrestore   after a relaunch with that session
@MainActor
extension DevChecks {
    static func modelCheck(_ name: String, _ app: AppDelegate) -> Bool {
        switch name {
        case "model": models(app)
        case "modelrestore": modelsRestore(app)
        default: return false
        }
        return true
    }

    /// A bumpy sheet of n × n squares, as a binary STL.
    nonisolated static func sheetSTL(_ n: Int) -> Data {
        var d = Data(count: 80)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(UInt32(n * n * 2))
        func corner(_ x: Int, _ y: Int) { put(Float(x)); put(Float(y)); put(5 * sinf(Float(x) * 20 / Float(n)) * cosf(Float(y) * 20 / Float(n))) }
        d.reserveCapacity(84 + n * n * 100)
        for y in 0..<n {
            for x in 0..<n {
                for t in [[(0, 0), (1, 0), (1, 1)], [(0, 0), (1, 1), (0, 1)]] {
                    put(Float(0)); put(Float(0)); put(Float(0))
                    for (a, b) in t { corner(x + a, y + b) }
                    put(UInt16(0))
                }
            }
        }
        return d
    }

    nonisolated static func pyramidSTL(height: Int) -> String {
        let c = ["0 0 0", "20 0 0", "20 30 0", "0 30 0", "10 15 \(height)"]
        return "solid pyramid\n" + [[0, 2, 1], [0, 3, 2], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]].map { t in
            "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(c[$0])\n" }.joined() + "endloop\nendfacet\n"
        }.joined() + "endsolid pyramid\n"
    }

    /// The same sheet as a 3MF's model part.
    nonisolated static func sheetXML(_ n: Int) -> String {
        var s = #"<?xml version="1.0" encoding="UTF-8"?><model unit="millimeter"><resources><object id="1"><mesh><vertices>"#
        for y in 0...n { for x in 0...n { s += "<vertex x=\"\(x)\" y=\"\(y)\" z=\"\(5 * sinf(Float(x) * 20 / Float(n)) * cosf(Float(y) * 20 / Float(n)))\"/>\n" } }
        s += "</vertices><triangles>"
        for y in 0..<n {
            for x in 0..<n {
                let a = y * (n + 1) + x, b = a + n + 1
                s += "<triangle v1=\"\(a)\" v2=\"\(a + 1)\" v3=\"\(b + 1)\"/>\n<triangle v1=\"\(a)\" v2=\"\(b + 1)\" v3=\"\(b)\"/>\n"
            }
        }
        return s + #"</triangles></mesh></object></resources><build><item objectid="1"/></build></model>"#
    }

    static let modelParts = [
        "[Content_Types].xml": #"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>"#,
        "_rels/.rels": #"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="r" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>"#,
        "3D/3dmodel.model": ##"<?xml version="1.0" encoding="UTF-8"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources><basematerials id="5"><base name="Orange" displaycolor="#FF8000"/></basematerials><object id="1" pid="5" pindex="0"><mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="0"/><vertex x="0" y="0" z="10"/></vertices><triangles><triangle v1="0" v2="2" v3="1"/><triangle v1="0" v2="1" v3="3"/><triangle v1="1" v2="2" v3="3"/><triangle v1="0" v2="3" v3="2"/></triangles></mesh></object></resources><build><item objectid="1"/><item objectid="1" transform="1 0 0 0 1 0 0 0 1 15 0 0"/></build></model>"##,
    ]

    static func models(_ app: AppDelegate) {
        let d = imageDir
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let text = d.appendingPathComponent("pyramid.stl"), big = d.appendingPathComponent("sheet.stl")
        let mf = d.appendingPathComponent("two.3mf"), bad = d.appendingPathComponent("bad.3mf"), bigMF = d.appendingPathComponent("sheet.3mf")
        try? pyramidSTL(height: 25).write(to: text, atomically: true, encoding: .utf8)
        try? sheetSTL(700).write(to: big) // 980,000 triangles, 49 MB
        try? Data("not a model".utf8).write(to: bad)
        expect(zipParts(mf, modelParts), "made a 3MF")
        var parts = modelParts
        parts["3D/3dmodel.model"] = sheetXML(700)
        expect(zipParts(bigMF, parts), "made a big 3MF")
        let originals = [text, big, mf, bad, bigMF].map { ($0, try? Data(contentsOf: $0)) }
        var start = Date()
        var typing: EditorWindowController?
        run([
            sync { app.open(text) },
            until("a text STL is shown in 3D") { app.modelTab(for: text)?.modelView.renderer != nil },
            sync {
                let t = app.modelTab(for: text)
                expect(t?.statusBar.position.stringValue.hasPrefix("STL model · 20 × 30 × 25 · 6 triangles") == true, "status: size and triangles",
                       t?.statusBar.position.stringValue ?? "-")
                expect(app.currentTab == nil && app.currentViewerTab === t, "it is a viewer tab")
                expect(t?.details.panel.rows.prefix(3).map(\.value) == ["STL (text)", "20 × 30 × 25", "6"] && t?.details.panel.isHidden == false, "its details are at its left",
                       "\(t?.details.panel.rows.map(\.value) ?? [])")
                t?.window?.contentView?.layoutSubtreeIfNeeded()
                t?.window?.displayIfNeeded()
                let f = t?.modelView.frames ?? 0
                t?.window?.displayIfNeeded()
                expect(t?.modelView.frames == f, "at rest, nothing is drawn")
                // The window's own way to draw, not only the renderer's: a
                // blank 3D tab passed every other step here (0.7.6, 0.7.7).
                t?.modelView.camera.orbit(dx: 5, dy: 0)
                t?.modelView.layer?.displayIfNeeded()
                expect((t?.modelView.frames ?? 0) > f, "a turn draws a new picture in the window")
                t?.modelView.camera = ModelCamera()
                let before = t?.modelView.camera
                t?.modelView.camera.orbit(dx: 40, dy: 10)
                t?.zoomIn(nil)
                expect(t?.modelView.camera != before && t?.statusBar.zoom.stringValue == "125%", "turns and zooms", t?.statusBar.zoom.stringValue ?? "-")
                t?.zoomToFit(nil)
                expect(t?.modelView.camera == before && t?.statusBar.zoom.stringValue == "100%", "Zoom to Fit goes back to the start")
                let item = menuItem(action: #selector(PDFTabController.openAsText(_:)))
                expect(item.map { t?.validateMenuItem($0) == true } == true, "Open as Text is on for a text STL")
                expect(t.map { tab in PDFTabController.disabledHere.allSatisfy { !tab.validateMenuItem(NSMenuItem(title: "", action: $0, keyEquivalent: "")) } } == true,
                       "Save and the editor's commands are off")
                t?.openAsText(nil)
            },
            until("Open as Text opens the file itself") { app.currentTab?.doc.fileURL?.lastPathComponent == "pyramid.stl" },
            sync {
                expect(app.currentTab?.text == pyramidSTL(height: 25), "with its text")
                expect(app.modelTab(for: text) != nil, "and the 3D tab stays")
                app.currentTab?.window?.close()
                // Saved again by another program.
                try? pyramidSTL(height: 50).write(to: text, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: text.path)
                app.modelTab(for: text)?.modelView.camera.orbit(dx: 30, dy: 0)
                app.modelTab(for: text)?.reloadIfChangedOnDisk()
            },
            until("a changed file is shown again") { app.modelTab(for: text)?.statusBar.position.stringValue.contains("× 50 ·") == true },
            sync {
                expect(app.modelTab(for: text)?.modelView.camera != ModelCamera(), "from the same side")
                try? originals[0].1?.write(to: text)
                app.modelTab(for: text)?.window?.close()
                expect(app.modelTab(for: text) == nil && app.closedTabs.last?.model != nil, "a closed 3D tab is remembered")
                app.reopenClosedTab(nil)
                expect(app.modelTab(for: text) != nil, "and Reopen Closed Tab brings it back")
                app.open(mf)
            },
            until("a 3MF is shown in 3D") { app.modelTab(for: mf)?.modelView.renderer != nil },
            sync {
                let t = app.modelTab(for: mf)
                expect(t?.statusBar.position.stringValue.hasPrefix("3MF model · 25 × 10 × 10 mm · 8 triangles") == true, "both copies, in mm",
                       t?.statusBar.position.stringValue ?? "-")
                expect(t?.validateMenuItem(NSMenuItem(title: "", action: #selector(PDFTabController.openAsText(_:)), keyEquivalent: "")) == false,
                       "no Open as Text for a 3MF")
                let out = DevEnvironment.values["CEDRIC_CHECK_OUT"].map { URL(fileURLWithPath: $0) } ?? d
                for (name, url) in [("model-3mf", mf), ("model-stl", text)] {
                    guard let v = app.modelTab(for: url)?.modelView, let i = v.renderer?.image(width: 900, height: 600, camera: v.camera, background: v.background) else { continue }
                    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
                }
                app.open(bad)
            },
            until("a damaged 3MF says so") { app.modelTab(for: bad)?.message != nil },
            sync {
                expect(app.modelTab(for: bad)?.message?.contains("damaged") == true, "in words", app.modelTab(for: bad)?.message ?? "-")
                app.modelTab(for: bad)?.window?.close()
                // A million triangles, with typing beside it.
                typing = app.makeTab(EditorDocument(untitledName: "Typing"), text: "")
                start = Date()
                app.open(big)
                let ms = Date().timeIntervalSince(start) * 1000
                expect(ms < 250, "opening a 49 MB STL returns at once", String(format: "%.1f ms", ms))
                typing?.window?.makeKeyAndOrderFront(nil)
                start = Date()
            },
            until("980,000 triangles are shown") { app.modelTab(for: big)?.modelView.renderer != nil },
            sync {
                print(String(format: "check: note: 49 MB, 980,000 triangles: ready in %.0f ms", Date().timeIntervalSince(start) * 1000))
                typing?.doc.markSaved()
                typing?.window?.close()
                app.modelTab(for: big)?.window?.close()
                start = Date()
                app.open(bigMF)
            },
            until("and as a 3MF", timeout: 20) { app.modelTab(for: bigMF)?.modelView.renderer != nil },
            sync {
                print(String(format: "check: note: the same as a 3MF: ready in %.0f ms", Date().timeIntervalSince(start) * 1000))
                app.modelTab(for: bigMF)?.window?.close()
                for (u, data) in originals { expect((try? Data(contentsOf: u)) == data, "\(u.lastPathComponent) is unchanged on disk") }
                app.modelTab(for: text)?.window?.makeKeyAndOrderFront(nil)
                app.saveSession()
                expect((app.store.load()?.allTabs ?? []).filter { $0.model != nil }.count == 2, "the session keeps the 3D tabs")
            },
        ])
    }

    static func modelsRestore(_ app: AppDelegate) {
        let front = app.modelTab(for: imageDir.appendingPathComponent("pyramid.stl"))
        let other = app.modelTab(for: imageDir.appendingPathComponent("two.3mf"))
        expect(front != nil && other != nil, "the 3D tabs come back")
        expect(front?.isLoaded == true && other?.isLoaded == false, "only the one in front is loaded (launch speed)")
        run([
            until("it is shown") { front?.modelView.renderer != nil },
            sync { other?.window?.makeKeyAndOrderFront(nil); other?.ensureLoaded() },
            until("and the other once it is in front") { other?.modelView.renderer != nil },
            sync {
                // As 0.7.5 saved it: a 3MF left open in a text tab.
                let old = imageDir.appendingPathComponent("old.3mf")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.copyItem(at: imageDir.appendingPathComponent("two.3mf"), to: old)
                let tab = app.restoreTab(SessionTab(path: old.path), into: nil)
                expect(tab is ModelTabController, "a 3MF saved as a text tab comes back in 3D")
                expect(app.modelTab(for: old) != nil && !app.tabs.contains { $0.doc.fileURL?.lastPathComponent == "old.3mf" }, "and only there")
            },
        ])
    }
}
