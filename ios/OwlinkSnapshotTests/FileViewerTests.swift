import UniformTypeIdentifiers
import XCTest
import UIKit
import QuickLook
import PDFKit
import CedricCore

/// The read-only file viewers (PDF, image, Office, .xlsx): what opens
/// where, the grid for a workbook, and that viewing never changes the file.
@MainActor
final class FileViewerTests: XCTestCase {
    private var dir: URL!
    private var windows: [UIWindow] = []

    // Hand-zipped minimal parts (the simulator has no /usr/bin/zip to run).
    private static let xlsxBase64 = "UEsDBBQAAAAIAG1pgV0G8pnQggAAAKEAAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbCWOSQ7CMAxFrxJlTx1YsEBJuqDcgAtYkTuITEoMKrcnoUv7/e9nPe7Biw+VuqVo5HlQcrT6+c1URSOxGrky5xtAdSsFrEPKFBuZUwnIbSwLZHQvXAguSl3BpcgU+cT9hrR6ohnfnsVjb+vD0upS3I9cVxmJOfvNITcMnYLV8H/C/gBQSwMEFAAAAAgAbWmBXfozwkVuAAAAigAAAA8AAAB4bC93b3JrYm9vay54bWw1jUEOwjAMBL8S+QG4cOCAkty58QXTGlK1jiM7EjyfqqKn1c6stPGjtjxVl/CVtXqC0nu7IfpYWMhP2rhu5qUm1Ldqb/RmTJMX5i4rXobhikJzhRx35v8MlYQTPGwe2SHs7D4lOAPmiMcUj//8A1BLAwQUAAAACABtaYFdYEiOeWkAAACJAAAAFAAAAHhsL3NoYXJlZFN0cmluZ3MueG1sZc4xDsIwDIXhq1Q9QF0xMCDjIwBXsIJLIsVpFFuix28QQ4eO//eWh2Y+bJqL3cfoXm8AFqIo27RWKX1Z1qbsPdsHrDbht0UR1wyXeb6CciojoSVCpwerIDgh/Ppvr5bCCZ/ffBD0D7QDUEsDBBQAAAAIAG1pgV1qQU0jjgAAAP4AAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sXY9RCgIhEIavIh5gR416CBWKLiJmGa26jLLb8TMJkX2b+b+Zjxm5JXxn71whnzDHrKgvZTkDZOtdMHlKi4uVPBIGU2qLT8gLOnNvS2EGwdgJgnlFqmXLbqYYLTFtBBXlNbW/4sIpKYrm2q+aSVi1BPtn15HxzqA6ukh0kRiGxU4kWnqYjjsJDJdBf1l/AVBLAQIUAxQAAAAIAG1pgV0G8pnQggAAAKEAAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgAbWmBXfozwkVuAAAAigAAAA8AAAAAAAAAAAAAAIABswAAAHhsL3dvcmtib29rLnhtbFBLAQIUAxQAAAAIAG1pgV1gSI55aQAAAIkAAAAUAAAAAAAAAAAAAACAAU4BAAB4bC9zaGFyZWRTdHJpbmdzLnhtbFBLAQIUAxQAAAAIAG1pgV1qQU0jjgAAAP4AAAAYAAAAAAAAAAAAAACAAekBAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwUGAAAAAAQABAAGAQAArQIAAAAA"
    private static let docxBase64 = "UEsDBBQAAAAIAG1pgV0G8pnQggAAAKEAAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbCWOSQ7CMAxFrxJlTx1YsEBJuqDcgAtYkTuITEoMKrcnoUv7/e9nPe7Biw+VuqVo5HlQcrT6+c1URSOxGrky5xtAdSsFrEPKFBuZUwnIbSwLZHQvXAguSl3BpcgU+cT9hrR6ohnfnsVjb+vD0upS3I9cVxmJOfvNITcMnYLV8H/C/gBQSwMEFAAAAAgAbWmBXVKYXIWCAAAAxwAAABEAAAB3b3JkL2RvY3VtZW50LnhtbG2OwQrCMBBEfyX0A9ziwUOIOXv3C2KytoHNbkgiqX9vI4ggXt4wzDCM6TqIfyTkprZEXHU/T2trWQNUv2Jy9SAZec/uUpJruy0LdCkhF/FYa+QlERzn+QTJRZ6s6fom4Tk0D5SBZi9IJEo6GRh2sLyZf5tX9MJBUWT804XPPHyv2xdQSwECFAMUAAAACABtaYFdBvKZ0IIAAAChAAAAEwAAAAAAAAAAAAAAgAEAAAAAW0NvbnRlbnRfVHlwZXNdLnhtbFBLAQIUAxQAAAAIAG1pgV1SmFyFggAAAMcAAAARAAAAAAAAAAAAAACAAbMAAAB3b3JkL2RvY3VtZW50LnhtbFBLBQYAAAAAAgACAIAAAABkAQAAAAA="

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func xlsx() throws -> URL { try write("budget.xlsx", XCTUnwrap(Data(base64Encoded: Self.xlsxBase64))) }
    private func docx() throws -> URL { try write("letter.docx", XCTUnwrap(Data(base64Encoded: Self.docxBase64))) }
    private func pdf() throws -> URL {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { ctx in
            ctx.beginPage()
            "Hello PDF".draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
        }
        return try write("paper.pdf", data)
    }
    /// Page 1 says "alpha", page 2 says "needle" twice (once more, upper case).
    private func twoPagePDF(name: String = "two.pdf") throws -> URL {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { ctx in
            ctx.beginPage()
            "alpha page one".draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            ctx.beginPage()
            "needle on page two".draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            "NEEDLE again".draw(at: CGPoint(x: 20, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
        return try write(name, data)
    }
    private func png() throws -> URL {
        let data = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return try write("photo.png", data)
    }

    /// 2 seconds of a 64×48 H.264 test pattern.
    private static let clipBase64 = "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"

    /// A second of silence: 8 kHz, 16-bit, mono.
    private func wav() throws -> URL {
        func le(_ n: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        var b = Array("RIFF".utf8) + le(16_036, 4) + Array("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2)
        b += le(8_000, 4) + le(16_000, 4) + le(2, 2) + le(16, 2) + Array("data".utf8) + le(16_000, 4)
        return try write("silence.wav", Data(b) + Data(count: 16_000))
    }

    /// A zip of `count` tiny stored parts (named like the Office parts first): over the viewers' entry cap.
    private func zipWithManyEntries(_ count: Int, first: [String]) -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16((v >> 16) & 0xFFFF) }
        var out = Data(), central = Data()
        let names = first + (0..<count).map { "media/f\($0).bin" }
        for name in names {
            let n = Array(name.utf8), body: [UInt8] = [0x78]
            let offset = out.count
            out.append(contentsOf: u32(0x0403_4B50) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0x21) + u32(0) + u32(1) + u32(1) + u16(n.count) + u16(0) + n + body)
            central.append(contentsOf: u32(0x0201_4B50) + u16(20) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0x21) + u32(0) + u32(1) + u32(1)
                           + u16(n.count) + u16(0) + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + n)
        }
        let cd = out.count
        out.append(central)
        out.append(contentsOf: u32(0x0605_4B50) + u16(0) + u16(0) + u16(names.count) + u16(names.count) + u32(central.count) + u32(cd) + u16(0))
        return out
    }

    /// Two stored files, "hello.txt" and "b.txt", both saying "hello", with their CRC.
    private func goodZip() -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16((v >> 16) & 0xFFFF) }
        let body = Array("hello".utf8), crc = 0x3610_A686
        var out: [UInt8] = [], central: [UInt8] = []
        for name in ["hello.txt", "b.txt"].map({ Array($0.utf8) }) {
            let offset = out.count
            let common = u16(0) + u16(0) + u16(0) + u16(0x21) + u32(crc) + u32(5) + u32(5) + u16(name.count) + u16(0)
            out += u32(0x0403_4B50) + u16(20) + common + name + body
            central += u32(0x0201_4B50) + u16(20) + u16(20) + common + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + name
        }
        return Data(out + central + u32(0x0605_4B50) + u16(0) + u16(0) + u16(2) + u16(2) + u32(central.count) + u32(out.count) + u16(0))
    }

    /// Writes with a modification date long ago, so any rewrite shows.
    private func writeOld(_ name: String, _ data: Data) throws -> URL {
        let url = try write(name, data)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: url.path)
        return url
    }

    private func show(_ url: URL, size: CGSize = CGSize(width: 820, height: 1180)) -> FileViewerController {
        let plan = ViewerPlan.plan(url: url)
        let viewer = FileViewerController(url: url, plan: plan, scope: SecurityScope(url))
        let nav = UINavigationController(rootViewController: viewer)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return viewer
    }

    private func stamp(_ url: URL) throws -> (Data, Date?) {
        (try Data(contentsOf: url), try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }

    func testClassificationMatchesTheMacForEveryViewerKind() throws {
        let cases: [(URL, ViewerPlan.Primary, DocumentKind)] = [
            (try xlsx(), .sheetGrid, .office), (try docx(), .quickLook, .office),
            (try pdf(), .quickLook, .pdf), (try png(), .quickLook, .image),
            (try write("stuff.zip", zipWithManyEntries(3, first: ["a.txt"])), .archive, .archive),
            (try wav(), .quickLook, .media),
        ]
        for (url, primary, kind) in cases {
            let plan = ViewerPlan.plan(url: url)
            XCTAssertEqual(plan.primary, primary, url.lastPathComponent)
            XCTAssertEqual(plan.kind, kind, url.lastPathComponent)
            XCTAssertEqual(plan.kind, DocumentKind.detect(url: url), url.lastPathComponent)
        }
        let note = try write("a.txt", Data("hello".utf8))
        XCTAssertEqual(ViewerPlan.plan(url: note).primary, .editor)
        let unknown = try write("mystery.bin", Data([0, 1, 2, 3, 0, 0, 0xFF, 0xFE, 0, 0, 0, 0]))
        XCTAssertEqual(ViewerPlan.plan(url: unknown).primary, .editor, "an unknown binary still reaches the binary notice")
    }

    /// A zip lists its contents, opens a folder in it and extracts; the zip is not changed.
    /// astra-197: a Pages, Numbers, Keynote or RTFD document that is a folder was grayed out in the file browser.
    func testTheBrowserOffersDocumentsThatAreFolders() throws {
        for ext in ["pages", "numbers", "key", "rtfd"] {
            let type = try XCTUnwrap(UTType(filenameExtension: ext, conformingTo: .package), ext)
            XCTAssertTrue(TextDocument.browsableTypes.contains { type.conforms(to: $0) }, "\(ext): \(type.identifier)")
        }
        // A folder that is only a folder stays one to go into.
        XCTAssertFalse(TextDocument.browsableTypes.contains { UTType.folder.conforms(to: $0) })
    }

    func testZipListsItsContentsAndExtracts() async throws {
        let url = try writeOld("stuff.zip", zipWithManyEntries(3, first: ["a.txt"]))
        let before = try stamp(url)
        let viewer = show(url)
        let list = try XCTUnwrap(viewer.zip)
        for _ in 0..<100 where list.nodes.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(list.nodes.map(\.name), ["a.txt", "media"])
        list.tableView(list.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        let inner = try XCTUnwrap(viewer.navigationController?.viewControllers.last as? ZipListController)
        XCTAssertEqual(inner.nodes.map(\.name), ["f0.bin", "f1.bin", "f2.bin"])
        viewer.navigationController?.popViewController(animated: false)

        var got: [URL] = []
        ZipSession.pickerForTests = { got = $0 }
        defer { ZipSession.pickerForTests = nil }
        // Its bodies have no CRC: all of them are damaged, and say so.
        list.extractAll()
        for _ in 0..<100 where list.session.work != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(got.isEmpty)
        XCTAssertNil(list.session.work)
        let after = try stamp(url)
        XCTAssertEqual(before.0, after.0)
        XCTAssertEqual(before.1, after.1)

        let good = show(try write("budget.zip", goodZip()))
        let files = try XCTUnwrap(good.zip)
        for _ in 0..<100 where files.nodes.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        // A small zip is done before a progress alert is up: every round must end.
        for round in 1...20 {
            got = []
            files.extractAll()
            for _ in 0..<100 where got.isEmpty && files.session.work != nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(got.map(\.lastPathComponent), ["budget"], "round \(round): \(files.session.lastProblem ?? "no error")")
            guard let made = got.first else { return }
            XCTAssertEqual(try Data(contentsOf: made.appendingPathComponent("hello.txt")), Data("hello".utf8))
            files.session.done()
            XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
        }
        XCTAssertNil(good.presentedViewController)
    }

    /// A damaged zip says so and lists nothing.
    func testDamagedZipSaysSo() async throws {
        let whole = zipWithManyEntries(3, first: ["a.txt"])
        let list = try XCTUnwrap(show(try write("broken.zip", whole.dropLast(30))).zip)
        for _ in 0..<100 where list.problem == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(list.problem)
        XCTAssertTrue(list.nodes.isEmpty)
    }

    func testASoundPlaysInQuickLookAndIsNeverWritten() throws {
        let url = try wav()
        let before = try stamp(url)
        let viewer = show(url)
        XCTAssertNotNil(viewer.quickLook)
        XCTAssertEqual(viewer.kindName, "Audio or video")
        let after = try stamp(url)
        XCTAssertEqual(after.0, before.0)
        XCTAssertEqual(after.1, before.1)
    }

    /// iPad has room beside Quick Look for the codec and sound format; iPhone doesn't.
    func testASoundsDetailsAreBesideItOnIPad() async throws {
        let viewer = show(try wav(), size: CGSize(width: 1180, height: 820))
        viewer.navigationController?.traitOverrides.horizontalSizeClass = .regular
        for _ in 0..<100 where viewer.fileDetails == nil { try await Task.sleep(for: .milliseconds(50)) }
        let details = try XCTUnwrap(viewer.fileDetails), quickLook = try XCTUnwrap(viewer.quickLook)
        viewer.view.setNeedsLayout()
        viewer.view.layoutIfNeeded()
        XCTAssertEqual(details.rows.map(\.value), ["WAV", "Linear PCM", "8 kHz", "Mono", "16-bit", "128 kbps", "0:01", "16 KB"])
        XCTAssertFalse(details.isHidden)
        XCTAssertGreaterThanOrEqual(details.frame.minY, viewer.view.safeAreaInsets.top)
        XCTAssertEqual(quickLook.view.frame.minX, details.frame.maxX, accuracy: 0.5)
        XCTAssertEqual(quickLook.view.frame.maxX, viewer.view.bounds.maxX, accuracy: 0.5)
        // Quick Look draws its player a moment after it appears.
        try await Task.sleep(for: .seconds(2))
        // The layer, not drawHierarchy: that is blank with Quick Look's player, which another process draws.
        let image = UIGraphicsImageRenderer(bounds: viewer.view.bounds).image { viewer.view.layer.render(in: $0.cgContext) }
        let shot = XCTAttachment(image: image)
        shot.name = "file-details-ipad"
        shot.lifetime = .keepAlways
        add(shot)

        let phone = show(try wav(), size: CGSize(width: 390, height: 844))
        for _ in 0..<100 where phone.fileDetails == nil { try await Task.sleep(for: .milliseconds(50)) }
        phone.view.layoutIfNeeded()
        XCTAssertEqual(phone.fileDetails?.isHidden, true)
        XCTAssertEqual(phone.quickLook?.view.frame, phone.view.bounds)
    }

    /// A movie, an image and a 3D model have theirs too, and the ••• menu hides them.
    func testEveryPictureHasItsDetailsAndTheMenuHidesThem() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "showFileDetails") }
        let movie = try write("clip.mp4", XCTUnwrap(Data(base64Encoded: Self.clipBase64)))
        let stl = try write("one.stl", Data("solid a\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 10 0 0\nvertex 0 20 0\nendloop\nendfacet\nendsolid a\n".utf8))
        let ogg = try write("song.ogg", XCTUnwrap(Data(base64Encoded: "T2dnUwACAAAAAAAAAACoxZAiAAAAAL/Y0GsBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAKjFkCIBAAAAuCxmYAFqT3B1c1RhZ3MGAAAAZmZtcGVnBAAAABQAAABlbmNvZGVyPUxhdmMgbGlib3B1cxIAAAB0aXRsZT1OaWdodCBGbGlnaHQPAAAAYXJ0aXN0PVNhbWFudGhhDwAAAGFsYnVtPU93bCBTb25nc09nZ1MABHg5AAAAAAAAqMWQIgIAAABW4qirEEU7NTM2NzU1NS0rKS0zKRl4ggG3bEck6gJGb/q2A4yBNNboXgHrG7Fe78l4GPIKsyFBzNGmn+GKm4ada4HqBJ7rQIorR1AoCdBGUwB0TbafesP0APl4oz/3rJiFA1wmClefivKNPWyFTMAT6kG2Yed3+3cUzFh1rzUSx/cLIQV4W+FGeLL14n2PtXj6aSnTy3iboxJRRQCs41GYKji0g6hW6TB0nhrGexW2HAoZKujtxJrXed12QHbrRqVe3fXoK6godLAFeJujEbQcv1IodRnasCQMLFEmQ2wP/wSPUIAsnB2KMauCHPrG51DMyfcD9Bzo4W1ogm/ieJujX3Wc/Ekzv3P65HmswkZtC+G5ijyGzXMs1tqRKZT9RJlcs2YbPyMvNwi9gmkitvelotULeJujF0vdtpSalnz9Lc4B2vhEFDOGTc49/+LsjDBa2g5mhNSexN9XyY7mmozwlURY12/8KZjEEnibo191nPxF716U6zPZRgK54xuxbBfTYzcppDxow6zfJhRpyylKReeJ2e4u6VNgSNelKdPLeJujElOqSE6SnKNRNGbhEXhgkT3zUNq3KZvUPJJNdaq1m0vpi1i62KKuD8DVXEJaMUYBzst4m6MSVs4f6gbO0YGHBhyVtYyIZudP5XdiEBrMRrELlkefrhYkoFLshmFfKvX1TOUTCf6hxEibo191nPxJDsbmQmhXAVPObvzlaTeCKwFDVt2rzJxCqzv5jw3IxQXtjdC91kibKtJTqkS4GycbBl8gf99khHWQpOxy3lsxiW92TOUq0DjRmP0R2+gddCJImysfdZz8SUoi6hHv1IWbgC07UaZ7fmvigXOQ0GuyYd/OZ5HzAn02hEibKtJTqkhOfAILa7ZKKdmd7M7vbpn0I9F0CH4mtPaxiSzYDcQV8AM3Zj7iEEibKx91nPxJSQVVKqKdVTs1oSswcBxLm5X5QwqpuofesNFEKoL7KhFOr1cOwkgZHk8vsEibKx91nPxJM7LPWroTQ0jSx0gN6RPfz5AZx3LTZnv85RDv9VA/JVuASAXTNfAR540b+idUa9XjcO7UjMVmo0G2IA==")))
        XCTAssertEqual(ViewerPlan.plan(url: ogg).kind, .media)
        for (url, first) in [(ogg, ["Night Flight", "Samantha", "Owl Songs", "Ogg", "Opus"]), (movie, ["MP4", "64 × 48", "H.264", "5 fps"]), (try png(), ["PNG"]), (stl, ["STL (text)", "10 × 20 × 0", "1"])] {
            let name = url.lastPathComponent
            let viewer = show(url, size: CGSize(width: 1180, height: 820))
            viewer.navigationController?.traitOverrides.horizontalSizeClass = .regular
            for _ in 0..<100 where viewer.fileDetails == nil { try await Task.sleep(for: .milliseconds(50)) }
            let details = try XCTUnwrap(viewer.fileDetails, name)
            let content = try XCTUnwrap(viewer.quickLook?.view ?? viewer.modelViewer?.view, name)
            viewer.view.setNeedsLayout()
            viewer.view.layoutIfNeeded()
            XCTAssertEqual(Array(details.rows.prefix(first.count).map(\.value)), first, name)
            XCTAssertFalse(details.isHidden, name)
            XCTAssertEqual(content.frame.minX, details.frame.maxX, accuracy: 0.5, name)
            viewer.toggleFileDetails()
            XCTAssertTrue(details.isHidden, name)
            XCTAssertEqual(content.frame, viewer.view.bounds, name)
            viewer.toggleFileDetails()
            XCTAssertFalse(details.isHidden, name)
            try await Task.sleep(for: .seconds(1))
            let image = UIGraphicsImageRenderer(bounds: viewer.view.bounds).image { viewer.view.layer.render(in: $0.cgContext) }
            let shot = XCTAttachment(image: image)
            shot.name = "file-details-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    private static let words = Transcript(lines: [.init(start: 0, text: "To be, or not to be."), .init(start: 2, text: "That is the question.")])

    /// On iPad it is under the file's details; saving, and leaving without, both settle it.
    func testATranscriptIsBesideTheRecordingAndIsNeverLostSilently() async throws {
        FileViewerController.transcriberForTests = { _ in Self.words }
        defer { FileViewerController.transcriberForTests = nil; FileViewerController.transcriptPickerForTests = nil }
        let url = try wav()
        defer { TranscriptStore.remove(for: url) }
        let viewer = show(url, size: CGSize(width: 1180, height: 820))
        viewer.navigationController?.traitOverrides.horizontalSizeClass = .regular
        for _ in 0..<100 where viewer.fileDetails == nil { try await Task.sleep(for: .milliseconds(50)) }
        viewer.transcribe()
        for _ in 0..<100 where viewer.transcript == nil { try await Task.sleep(for: .milliseconds(50)) }
        viewer.view.setNeedsLayout()
        viewer.view.layoutIfNeeded()
        let beside = try XCTUnwrap(viewer.transcriptView), details = try XCTUnwrap(viewer.fileDetails)
        XCTAssertEqual(beside.textView.text, "0:00\nTo be, or not to be.\n0:02\nThat is the question.\n")
        XCTAssertFalse(beside.isHidden)
        XCTAssertEqual(beside.frame.minY, details.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(details.frame.height, details.fittingHeight(width: details.frame.width), accuracy: 0.5, "every row shows when there is room")
        XCTAssertEqual(viewer.quickLook?.view.frame.minX ?? 0, beside.frame.maxX, accuracy: 0.5)
        XCTAssertTrue(viewer.navigationController?.topViewController === viewer)
        try await Task.sleep(for: .seconds(2))
        let image = UIGraphicsImageRenderer(bounds: viewer.view.bounds).image { viewer.view.layer.render(in: $0.cgContext) }
        let shot = XCTAttachment(image: image)
        shot.name = "transcript-ipad"
        shot.lifetime = .keepAlways
        add(shot)

        // Kept on disk: the app may end here, and opening the recording again brings it back.
        XCTAssertEqual(show(url).transcript, Self.words)
        // Done asks.
        viewer.done()
        let ask = try XCTUnwrap(viewer.navigationController?.presentedViewController as? UIAlertController ?? viewer.presentedViewController as? UIAlertController)
        XCTAssertEqual(ask.actions.map(\.title), ["Save…", "Don’t Save", "Cancel"])
        ask.dismiss(animated: false)
        // Saved: the file has the words, and nothing is kept or asked any more.
        var saved: String?
        FileViewerController.transcriptPickerForTests = { saved = try? String(contentsOf: $0, encoding: .utf8); XCTAssertEqual($0.lastPathComponent, "silence (transcript).txt") }
        viewer.saveTranscript()
        XCTAssertEqual(saved, "To be, or not to be.\n\nThat is the question.\n")
        XCTAssertNotNil(TranscriptStore.kept(for: url), "not until a place was picked")
        viewer.documentPicker(UIDocumentPickerViewController(forExporting: [url], asCopy: true), didPickDocumentsAt: [url])
        XCTAssertNil(TranscriptStore.kept(for: url))
        XCTAssertEqual(viewer.transcript?.isUnsaved, false)
    }

    func testATranscriptHasItsOwnScreenOnIPhone() async throws {
        FileViewerController.transcriberForTests = { _ in Transcript(lines: [.init(start: 0, text: "To be, or not to be.")]) }
        defer { FileViewerController.transcriberForTests = nil }
        let url = try wav()
        defer { TranscriptStore.remove(for: url) }
        let viewer = show(url, size: CGSize(width: 390, height: 844))
        viewer.transcribe()
        for _ in 0..<100 where !(viewer.navigationController?.topViewController is TranscriptScreen) { try await Task.sleep(for: .milliseconds(50)) }
        let screen = try XCTUnwrap(viewer.navigationController?.topViewController as? TranscriptScreen)
        XCTAssertEqual(screen.transcriptView.textView.text, "0:00\nTo be, or not to be.\n")
        XCTAssertFalse(screen.transcriptView.noteLabel.isHidden)
        XCTAssertNil(viewer.recognitionStrip)
        XCTAssertNil(viewer.failure)
    }

    /// Labels where the words are, a name that changes everywhere, and both kept on disk.
    func testSpeakersAreNamedOnIPadAndIPhone() async throws {
        FileViewerController.transcriberForTests = { _ in
            Transcript([.init(text: "To be, or not to be.", start: 0, end: 2), .init(text: " That is the question.", start: 2, end: 4), .init(text: " Is it?", start: 6.5, end: 8)])
        }
        defer { FileViewerController.transcriberForTests = nil; FileViewerController.speakersForTests = nil }
        for (name, size) in [("ipad", CGSize(width: 1180, height: 820)), ("iphone", CGSize(width: 390, height: 844))] {
            FileViewerController.speakersForTests = nil
            let url = try wav()
            defer { TranscriptStore.remove(for: url) }
            let viewer = show(url, size: size)
            viewer.navigationController?.traitOverrides.horizontalSizeClass = name == "ipad" ? .regular : .compact
            viewer.transcribe()
            for _ in 0..<100 where viewer.transcript == nil { try await Task.sleep(for: .milliseconds(50)) }
            let view = try XCTUnwrap(name == "ipad" ? viewer.transcriptView : (viewer.navigationController?.topViewController as? TranscriptScreen)?.transcriptView, name)
            XCTAssertFalse(view.speakersButton.isHidden, name)
            XCTAssertNil(viewer.transcript?.speakers, "nobody asked for names yet")

            // Cancelled: as it was.
            FileViewerController.speakersForTests = { _ in try await Task.sleep(for: .seconds(20)); return [] }
            view.speakersButton.sendActions(for: .touchUpInside)
            XCTAssertTrue(viewer.speakerSearch.isRunning, name)
            view.speakersButton.sendActions(for: .touchUpInside)
            for _ in 0..<100 where view.speakersButton.title(for: .normal) != "Speaker Names" { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(view.speakersButton.title(for: .normal), "Speaker Names", name)
            XCTAssertNil(viewer.transcript?.speakers, name)

            FileViewerController.speakersForTests = { _ in [.init(speaker: 4, start: 0, end: 2), .init(speaker: 1, start: 2, end: 4), .init(speaker: 4, start: 6, end: 8)] }
            view.speakersButton.sendActions(for: .touchUpInside)
            for _ in 0..<100 where viewer.transcript?.speakers == nil { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(view.textView.text, "Speaker 1  0:00\nTo be, or not to be.\nSpeaker 2  0:02\nThat is the question.\nSpeaker 1  0:06\nIs it?\n", name)
            XCTAssertTrue(view.speakersButton.isHidden, name)
            viewer.rename(0, to: "Hamlet")
            XCTAssertEqual(view.textView.text, "Hamlet  0:00\nTo be, or not to be.\nSpeaker 2  0:02\nThat is the question.\nHamlet  0:06\nIs it?\n", name)
            XCTAssertEqual(TranscriptStore.kept(for: url)?.text, "Hamlet: To be, or not to be.\n\nSpeaker 2: That is the question.\n\nHamlet: Is it?\n", name)
            try await Task.sleep(for: .seconds(1))
            let top = try XCTUnwrap(viewer.navigationController?.topViewController?.view)
            let shot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: top.bounds).image { top.layer.render(in: $0.cgContext) })
            shot.name = "speakers-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    /// hunt30-03: the same recording in two folders has a transcript each; a moved one keeps its own.
    func testTwoCopiesOfARecordingKeepTheirOwnTranscripts() throws {
        let fm = FileManager.default, a = try wav(), dir = a.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "-other", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let b = dir.appendingPathComponent(a.lastPathComponent)
        try fm.copyItem(at: a, to: b)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for u in [a, b] { try fm.setAttributes([.modificationDate: date], ofItemAtPath: u.path) }
        defer { for u in [a, b] { TranscriptStore.remove(for: u) } }
        func words(_ s: String) -> Transcript { Transcript(lines: [.init(start: 0, text: s)]) }
        XCTAssertTrue(TranscriptStore.keep(words("one"), for: a))
        XCTAssertNil(TranscriptStore.kept(for: b))
        XCTAssertTrue(TranscriptStore.keep(words("two"), for: b))
        XCTAssertEqual(TranscriptStore.kept(for: a)?.lines.first?.text, "one")
        TranscriptStore.remove(for: b)
        XCTAssertNil(TranscriptStore.kept(for: b))
        XCTAssertEqual(TranscriptStore.kept(for: a)?.lines.first?.text, "one", "Don’t Save on one leaves the other's")
        // Moved: still found, changed and removed there.
        let deeper = dir.appendingPathComponent("deeper", isDirectory: true)
        try fm.createDirectory(at: deeper, withIntermediateDirectories: true)
        let c = deeper.appendingPathComponent(a.lastPathComponent)
        try fm.moveItem(at: a, to: c)
        XCTAssertEqual(TranscriptStore.kept(for: c)?.lines.first?.text, "one")
        XCTAssertTrue(TranscriptStore.keep(words("three"), for: c))
        XCTAssertEqual(TranscriptStore.kept(for: c)?.lines.first?.text, "three")
        TranscriptStore.remove(for: c)
        XCTAssertNil(TranscriptStore.kept(for: c), "nothing of it is left under the old place")
    }

    /// hunt30-05: Cancel on the strip Speaker Names shows while Apple's speech model downloads.
    func testCancelOnTheStripStopsSpeakerNames() async throws {
        FileViewerController.transcriberForTests = { _ in Self.words }
        FileViewerController.speakersForTests = { _ in try await Task.sleep(for: .seconds(20)); return [] }
        defer { FileViewerController.transcriberForTests = nil; FileViewerController.speakersForTests = nil }
        let url = try wav()
        defer { TranscriptStore.remove(for: url) }
        TranscriptStore.keep(Self.words, for: url)
        let viewer = show(url)
        viewer.findSpeakers()
        XCTAssertTrue(viewer.speakerSearch.isRunning)
        viewer.showStrip("Downloading")
        func button(_ v: UIView) -> UIButton? { (v as? UIButton) ?? v.subviews.lazy.compactMap(button).first }
        try XCTUnwrap(viewer.recognitionStrip.flatMap(button)).sendActions(for: .primaryActionTriggered)
        for _ in 0..<40 where viewer.recognitionStrip != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(viewer.speakerSearch.isRunning)
        XCTAssertNil(viewer.recognitionStrip)
        XCTAssertNil(viewer.transcript?.speakers, "the transcript is as it was")
    }

    func testCancellingATranscriptionShowsNothing() async throws {
        FileViewerController.transcriberForTests = { _ in try await Task.sleep(for: .seconds(20)); return Self.words }
        defer { FileViewerController.transcriberForTests = nil }
        let viewer = show(try wav())
        viewer.transcribe()
        XCTAssertNotNil(viewer.recognitionStrip)
        viewer.recognition.cancel()
        for _ in 0..<100 where viewer.isExtracting { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(viewer.isExtracting)
        XCTAssertNil(viewer.recognitionStrip)
        XCTAssertNil(viewer.failure)
        XCTAssertTrue(viewer.navigationController?.topViewController === viewer)
    }

    private static let textSTL = "solid p\n" + [["0 0 0", "20 0 0", "0 30 0"], ["0 0 0", "20 0 0", "10 15 25"], ["20 0 0", "0 30 0", "10 15 25"]].map {
        "facet normal 0 0 0\nouter loop\n" + $0.map { "vertex \($0)\n" }.joined() + "endloop\nendfacet\n"
    }.joined() + "endsolid p\n"

    func testAnSTLIsShownIn3DAndNeverWritten() async throws {
        let url = try writeOld("part.stl", Data(Self.textSTL.utf8))
        let before = try stamp(url)
        let viewer = show(url)
        XCTAssertEqual(viewer.plan.primary, .model)
        let model = try XCTUnwrap(viewer.modelViewer)
        for _ in 0..<100 where model.modelView.renderer == nil && model.problem == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.facts.text, "20 × 30 × 25 · 3 triangles")
        for _ in 0..<40 where model.modelView.frames == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThan(model.modelView.frames, 0, "it is drawn")
        // Turned: drawn again. At rest: not.
        let drawn = model.modelView.frames
        model.modelView.camera.orbit(dx: 30, dy: 5)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(model.modelView.frames, drawn)
        let rest = model.modelView.frames
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.modelView.frames, rest)
        let after = try stamp(url)
        XCTAssertEqual(after.0, before.0)
        XCTAssertEqual(after.1, before.1)
    }

    func testADamagedModelSaysSo() async throws {
        let viewer = show(try write("bad.3mf", Data("not a model".utf8)))
        let model = try XCTUnwrap(viewer.modelViewer)
        for _ in 0..<100 where model.problem == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.messageLabel.text?.contains("damaged") == true, model.messageLabel.text ?? "-")
        XCTAssertFalse(viewer.plan.canOpenAsText)
    }

    func testWorkbookShowsItsFirstSheetInTheGridWithAReadOnlyNote() async throws {
        let url = try xlsx()
        let viewer = show(url)
        for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let grid = try XCTUnwrap(viewer.grid)
        XCTAssertEqual(grid.data.rows, [["Name", "Price"], ["Owl", "3.5"]])
        let note = viewer.banner.text ?? ""
        XCTAssertTrue(note.contains("Converted from Excel, read-only"), note)
        XCTAssertTrue(note.contains("Prices"), note)
        XCTAssertNil(viewer.failure)
    }

    /// astra-178: Share sends the file as it is now, so a workbook changed since it was read is shown first.
    func testShareShowsAChangedWorkbookBeforeItIsSent() async throws {
        let url = try xlsx()
        let viewer = show(url)
        for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let renders = try XCTUnwrap(viewer.grid).renders
        viewer.share()
        for _ in 0..<100 where viewer.sharesForTests == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.sharesForTests, 1, "unchanged: shared at once")
        XCTAssertEqual(viewer.grid?.renders, renders)
        // Another app saves it.
        try Data(contentsOf: url).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        viewer.share()
        for _ in 0..<100 where viewer.grid?.renders == renders { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThan(viewer.grid?.renders ?? 0, renders, "read again")
        XCTAssertEqual(viewer.sharesForTests, 1, "not sent before it was shown")
        viewer.share()
        for _ in 0..<100 where viewer.sharesForTests == 1 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.sharesForTests, 2, "the version on screen is sent")
    }

    /// hunt30-27: the file changed while its first sheet was being read, and the old cells came up as the new version.
    func testAnOlderReadNeverShowsUnderTheNewVersion() async throws {
        let viewer = show(try xlsx())
        // The first read is done and waits for the main thread, which this test holds; the next one can't start yet.
        FileViewerController.sheetQueue.sync {}
        FileViewerController.sheetQueue.suspend()
        viewer.showChangedWorkbook()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(viewer.grid?.data.rows ?? [], [], "the old version's cells")
        XCTAssertNil(viewer.workbook, "the old version's sheets")
        FileViewerController.sheetQueue.resume()
        for _ in 0..<100 where viewer.grid?.data.rows.isEmpty ?? true { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.grid?.data.rows, [["Name", "Price"], ["Owl", "3.5"]])
        XCTAssertNotNil(viewer.workbook)
    }

    func testViewingNeverChangesTheOriginals() async throws {
        for url in [try xlsx(), try docx(), try pdf(), try png()] {
            let before = try stamp(url)
            let viewer = show(url)
            try await Task.sleep(for: .milliseconds(800))
            if viewer.plan.canOpenAsText { viewer.openAsText(); try await Task.sleep(for: .milliseconds(500)) }
            viewer.close()
            try await Task.sleep(for: .milliseconds(300))
            let after = try stamp(url)
            XCTAssertEqual(after.0, before.0, "\(url.lastPathComponent) bytes")
            XCTAssertEqual(after.1, before.1, "\(url.lastPathComponent) modification date")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(),
                           ["budget.xlsx", "letter.docx", "paper.pdf", "photo.png"].filter { name in
                               FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) }.sorted(),
                           "no sidecar files")
        }
    }

    func testDocxOpensAsReadOnlyText() async throws {
        let viewer = show(try docx())
        viewer.openAsText()
        for _ in 0..<100 where !(viewer.navigationController?.topViewController is ReadOnlyTextController) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try XCTUnwrap(viewer.navigationController?.topViewController as? ReadOnlyTextController)
        text.loadViewIfNeeded()
        XCTAssertEqual(text.textView.text, "Hello owl\nSecond line\n")
        XCTAssertFalse(text.textView.isEditable)
    }

    func testPDFTextIsOfferedAndReadOnly() async throws {
        let viewer = show(try pdf())
        XCTAssertTrue(viewer.plan.canOpenAsText)
        XCTAssertNotNil(viewer.navigationItem.rightBarButtonItem)
    }

    func testTextPDFOpensAsText() async throws {
        let viewer = show(try pdf())
        viewer.openAsText()
        for _ in 0..<100 where !(viewer.navigationController?.topViewController is ReadOnlyTextController) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try XCTUnwrap(viewer.navigationController?.topViewController as? ReadOnlyTextController)
        text.loadViewIfNeeded()
        XCTAssertTrue(text.textView.text.contains("Hello PDF"))
    }

    func testImageOnlyPDFSaysNoTextLayer() async throws {
        let png = try Data(contentsOf: png())
        let image = try XCTUnwrap(UIImage(data: png))
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { ctx in
            ctx.beginPage()
            image.draw(in: CGRect(x: 10, y: 10, width: 280, height: 280))
        }
        let viewer = show(try write("scan.pdf", data))
        viewer.openAsText()
        // No text layer, so recognition runs; a plain picture has no words.
        for _ in 0..<400 where viewer.failure == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(viewer.failure?.contains("no text could be recognized") == true,
                      "got \(viewer.failure ?? "nil"), extracting \(viewer.isExtracting), presented \(String(describing: viewer.presentedViewController))")
        XCTAssertFalse(viewer.navigationController?.topViewController is ReadOnlyTextController)
    }

    /// A scan of `pages` pages, each a picture of large text (no text layer).
    private func scannedPDF(pages: Int) throws -> URL {
        let page = CGRect(x: 0, y: 0, width: 600, height: 800)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            for n in 1...pages {
                let picture = UIGraphicsImageRenderer(size: page.size).image { _ in
                    UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: page.size))
                    "Owl page \(n)".draw(at: CGPoint(x: 40, y: 300), withAttributes: [.font: UIFont.systemFont(ofSize: 64)])
                }
                ctx.beginPage()
                picture.draw(in: page)
            }
        }
        return try write("long-scan.pdf", data)
    }

    /// In the PDFKit viewer the progress strip sits over the PDF view (in
    /// front of it, inside the viewer's own view), not behind it.
    func testRecognitionStripSitsOverThePDFView() async throws {
        let viewer = show(try scannedPDF(pages: 30))
        let pdfView = try XCTUnwrap(viewer.pdfViewer?.view, "a PDF opens in the PDFKit viewer")
        viewer.openAsText()
        for _ in 0..<200 where viewer.recognitionStrip == nil { try await Task.sleep(for: .milliseconds(20)) }
        let strip = try XCTUnwrap(viewer.recognitionStrip, "the strip shows while pages are read")
        XCTAssertTrue(strip.superview === viewer.view)
        let order = viewer.view.subviews
        XCTAssertGreaterThan(try XCTUnwrap(order.firstIndex(of: strip)), try XCTUnwrap(order.firstIndex(of: pdfView)))
        viewer.recognition.cancel()
    }

    /// Popping the viewer stops a running recognition promptly, rather than
    /// letting it read the rest of a long scan in the background.
    func testLeavingTheViewerCancelsRecognition() async throws {
        let url = try scannedPDF(pages: 40)
        let plan = ViewerPlan.plan(url: url)
        let viewer = FileViewerController(url: url, plan: plan, scope: SecurityScope(url))
        let nav = UINavigationController(rootViewController: UIViewController())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        windows.append(window)
        nav.pushViewController(viewer, animated: false)
        window.layoutIfNeeded()
        viewer.openAsText()
        let task = try XCTUnwrap(viewer.recognition.current, "recognition should be running")
        for _ in 0..<100 where viewer.recognitionStrip == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(viewer.recognitionStrip?.superview, "the progress strip shows while pages are read")
        nav.popViewController(animated: false)
        window.layoutIfNeeded()
        let start = ContinuousClock.now
        await task.value
        let took = ContinuousClock.now - start
        XCTAssertTrue(task.isCancelled)
        XCTAssertFalse(viewer.recognition.isRunning)
        XCTAssertLessThan(took, .seconds(60), "40 pages were left unread; the task must stop after the page in flight, not read them all")
    }

    /// A short scan: the progress strip goes away and the recognised text
    /// opens with the "may contain errors" note above it.
    func testScannedPDFOpensRecognisedTextWithANote() async throws {
        let viewer = show(try scannedPDF(pages: 2))
        viewer.openAsText()
        var text: ReadOnlyTextController?
        for _ in 0..<400 {
            text = viewer.navigationController?.topViewController as? ReadOnlyTextController
            if text != nil || viewer.failure != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = try XCTUnwrap(text, "got \(viewer.failure ?? "nothing")")
        shown.loadViewIfNeeded()
        XCTAssertTrue(shown.textView.text.contains("Owl page 1"), shown.textView.text)
        XCTAssertTrue(shown.textView.text.contains("Owl page 2"), shown.textView.text)
        XCTAssertTrue(shown.noteLabel.text?.contains("may contain errors") == true)
        XCTAssertNil(viewer.recognitionStrip)
        XCTAssertFalse(viewer.isExtracting)
    }

    /// Dropping the handle (the viewer being freed) cancels its task.
    func testDroppingTheRecognitionHandleCancelsItsTask() async throws {
        var handle: RecognitionHandle? = RecognitionHandle()
        let task = Task.detached {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        }
        handle?.set(task)
        handle = nil
        await task.value
        XCTAssertTrue(task.isCancelled)
    }

    // MARK: Read-only proof

    /// Every way into a viewer, for every viewer type: the grid, "Open as
    /// Text" (docx, pdf) and Quick Look. Afterwards the source has the
    /// same bytes and the same modification date, and nothing sits beside it.
    func testEveryViewerPathLeavesBytesAndModificationDateAlone() async throws {
        let want = Date(timeIntervalSince1970: 1_000_000_000)
        let files: [URL] = [
            try writeOld("budget.xlsx", XCTUnwrap(Data(base64Encoded: Self.xlsxBase64))),
            try writeOld("letter.docx", XCTUnwrap(Data(base64Encoded: Self.docxBase64))),
            try writeOld("paper.pdf", Data(contentsOf: try pdf())),
            try writeOld("photo.png", Data(contentsOf: try png())),
        ]
        let listing = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        for url in files {
            let before = try stamp(url)
            XCTAssertEqual(before.1, want, "\(url.lastPathComponent) fixture date")
            let viewer = show(url)
            try await Task.sleep(for: .milliseconds(600))
            if viewer.plan.primary == .sheetGrid {
                for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertGreaterThan(viewer.grid?.renders ?? 0, 0, "\(url.lastPathComponent) grid rendered")
            }
            if viewer.plan.canOpenAsText {
                viewer.openAsText()
                for _ in 0..<100 where !(viewer.navigationController?.topViewController is ReadOnlyTextController) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertTrue(viewer.navigationController?.topViewController is ReadOnlyTextController, "\(url.lastPathComponent) text view")
                viewer.navigationController?.popViewController(animated: false)
            }
            viewer.presentQuickLook()
            try await Task.sleep(for: .milliseconds(600))
            viewer.close()
            try await Task.sleep(for: .milliseconds(300))
            let after = try stamp(url)
            XCTAssertEqual(after.0, before.0, "\(url.lastPathComponent) bytes")
            XCTAssertEqual(after.1, want, "\(url.lastPathComponent) modification date")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), listing, "no sidecar files")
    }

    /// Quick Look is the viewer's own delegate, and the delegate turns
    /// editing and markup off, for the embedded and the presented controller.
    func testQuickLookEditingIsDisabled() async throws {
        for url in [try docx(), try pdf(), try png(), try xlsx()] {
            let viewer = show(url)
            // The grid is read off the main thread: wait for it, then present, then wait for the presentation.
            if viewer.plan.primary == .sheetGrid {
                for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertGreaterThan(viewer.grid?.renders ?? 0, 0, "\(url.lastPathComponent) grid rendered")
            }
            viewer.presentQuickLook()
            for _ in 0..<100 where viewer.presentedQuickLook?.presentingViewController == nil { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNotNil(viewer.presentedQuickLook?.presentingViewController, "\(url.lastPathComponent) Quick Look presented")
            var controllers: [QLPreviewController] = []
            if let embedded = viewer.quickLook { controllers.append(embedded) }
            if let presented = viewer.presentedQuickLook { controllers.append(presented) }
            XCTAssertFalse(controllers.isEmpty, url.lastPathComponent)
            for ql in controllers {
                let delegate = try XCTUnwrap(ql.delegate, url.lastPathComponent)
                XCTAssertTrue(delegate === viewer, url.lastPathComponent)
                XCTAssertEqual(delegate.previewController?(ql, editingModeFor: url as NSURL), .disabled, url.lastPathComponent)
            }
            XCTAssertEqual(viewer.previewController(QLPreviewController(), editingModeFor: url as NSURL), .disabled)
        }
    }

    // MARK: PDFKit viewer

    private func pdfViewer(_ url: URL) async throws -> (FileViewerController, PDFViewerController) {
        let viewer = show(url)
        let pdf = try XCTUnwrap(viewer.pdfViewer, "a PDF opens in the PDFKit viewer")
        for _ in 0..<100 where pdf.document == nil && pdf.problem == nil { try await Task.sleep(for: .milliseconds(50)) }
        viewer.view.layoutIfNeeded()
        return (viewer, pdf)
    }

    func testPDFOpensInThePDFKitViewerNotQuickLook() async throws {
        let (viewer, pdf) = try await pdfViewer(try twoPagePDF())
        XCTAssertNil(viewer.quickLook, "no embedded Quick Look")
        XCTAssertNil(viewer.presentedQuickLook)
        XCTAssertEqual(pdf.document?.pageCount, 2)
        XCTAssertTrue(pdf.pdfView.document === pdf.document)
        XCTAssertEqual(pdf.pdfView.displayMode, .singlePageContinuous)
        XCTAssertEqual(pdf.pdfView.displayDirection, .vertical)
        XCTAssertTrue(pdf.pdfView.autoScales)
        XCTAssertEqual(pdf.pdfView.accessibilityIdentifier, "viewer.pdf.view")
        XCTAssertFalse(pdf.pdfView.isHidden)
        XCTAssertGreaterThan(pdf.pdfView.frame.height, viewer.view.bounds.height * 0.5)
        // Other kinds still use Quick Look.
        XCTAssertNotNil(show(try png()).quickLook)
        XCTAssertNil(show(try png()).pdfViewer)
    }

    func testPDFSearchFindsAWordOnPageTwoAndStepsThroughMatches() async throws {
        let (_, pdf) = try await pdfViewer(try twoPagePDF())
        pdf.toggleFindBar()
        XCTAssertTrue(pdf.isFindBarVisible)
        XCTAssertEqual(pdf.searchBar.searchTextField.accessibilityIdentifier, "viewer.pdf.search")
        pdf.search("needle")
        for _ in 0..<100 where pdf.isSearching || pdf.matches.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(pdf.matches.count, 2, "case-insensitive: needle and NEEDLE")
        let page = try XCTUnwrap(pdf.matches.first?.pages.first)
        XCTAssertEqual(pdf.document?.index(for: page), 1, "on page 2")
        XCTAssertEqual(pdf.pdfView.highlightedSelections?.count, 2)
        XCTAssertEqual(pdf.countLabel.text, "1 of 2")
        pdf.goToNextMatch()
        XCTAssertEqual(pdf.countLabel.text, "2 of 2")
        pdf.goToNextMatch()
        XCTAssertEqual(pdf.countLabel.text, "1 of 2", "wraps")
        pdf.goToPreviousMatch()
        XCTAssertEqual(pdf.currentMatch, 1)
        pdf.search("zzzz")
        for _ in 0..<100 where pdf.isSearching { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(pdf.matches.isEmpty)
        XCTAssertEqual(pdf.countLabel.text, "No matches")
        pdf.search("")
        XCTAssertNil(pdf.pdfView.highlightedSelections)
        pdf.toggleFindBar()
        XCTAssertFalse(pdf.isFindBarVisible)
    }

    /// Popping the viewer mid-search cancels PDFKit's find, so no match
    /// callback lands after the viewer is gone.
    func testLeavingThePDFViewerMidSearchCancelsTheFind() async throws {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { ctx in
            for i in 0..<400 {
                ctx.beginPage()
                "needle \(i) on a long page".draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        let url = try write("long.pdf", data)
        let viewer = FileViewerController(url: url, plan: ViewerPlan.plan(url: url), scope: SecurityScope(url))
        let nav = UINavigationController(rootViewController: UIViewController())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        windows.append(window)
        nav.pushViewController(viewer, animated: false)
        window.layoutIfNeeded()
        let pdf = try XCTUnwrap(viewer.pdfViewer)
        for _ in 0..<100 where pdf.document == nil { try await Task.sleep(for: .milliseconds(50)) }
        let doc = try XCTUnwrap(pdf.document)
        pdf.search("needle")
        XCTAssertTrue(doc.isFinding, "the find is still running when the viewer is left")
        nav.popViewController(animated: false)
        window.layoutIfNeeded()
        XCTAssertFalse(doc.isFinding)
        XCTAssertFalse(pdf.isSearching)
        let count = pdf.matches.count
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(pdf.matches.count, count, "no matches arrive after leaving")
        XCTAssertLessThan(count, 400)
    }

    func testPDFMenuHasNoQuickLookButKeepsShareAndOpenAsText() async throws {
        let (viewer, pdf) = try await pdfViewer(try twoPagePDF())
        XCTAssertNotNil(pdf.document)
        let titles = (viewer.navigationItem.rightBarButtonItem?.menu?.children ?? []).map(\.title)
        XCTAssertFalse(titles.contains("Open in Quick Look"), "\(titles)")
        XCTAssertTrue(titles.contains("Share"), "\(titles)")
        XCTAssertTrue(titles.contains("Open as Text"), "\(titles)")
        let ids = (viewer.navigationItem.rightBarButtonItems ?? []).compactMap(\.accessibilityIdentifier)
        XCTAssertEqual(ids, ["viewer.more", "viewer.pdf.thumbnails.toggle", "viewer.pdf.search.toggle"])
        XCTAssertTrue((viewer.navigationItem.rightBarButtonItems ?? []).allSatisfy { $0.accessibilityLabel?.isEmpty == false })
    }

    func testPDFThumbnailStripTogglesAndBarsStayReachable() async throws {
        let (viewer, pdf) = try await pdfViewer(try twoPagePDF())
        XCTAssertFalse(pdf.isThumbnailsVisible)
        XCTAssertTrue(pdf.thumbnailView.pdfView === pdf.pdfView)
        XCTAssertEqual(pdf.thumbnailView.accessibilityIdentifier, "viewer.pdf.thumbnails")
        let toggle = try XCTUnwrap(viewer.navigationItem.rightBarButtonItems?.first { $0.accessibilityIdentifier == "viewer.pdf.thumbnails.toggle" })
        let action = try XCTUnwrap(toggle.primaryAction)
        action.performWithSender(toggle, target: nil)
        XCTAssertTrue(pdf.isThumbnailsVisible)
        viewer.view.layoutIfNeeded()
        XCTAssertGreaterThan(pdf.thumbnailView.frame.width, 50)
        XCTAssertTrue(viewer.navigationItem.rightBarButtonItems?.first { $0.accessibilityIdentifier == "viewer.pdf.thumbnails.toggle" }?.isSelected == true)
        pdf.toggleThumbnails()
        XCTAssertFalse(pdf.isThumbnailsVisible)
        // No full-screen mode: Done and the navigation bar stay.
        let nav = try XCTUnwrap(viewer.navigationController)
        XCTAssertFalse(nav.isNavigationBarHidden)
        XCTAssertFalse(nav.hidesBarsOnTap)
        XCTAssertEqual(viewer.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "viewer.done")
        XCTAssertNil(viewer.presentedViewController)
    }

    func testPDFViewerIsReadOnly() async throws {
        let want = Date(timeIntervalSince1970: 1_000_000_000)
        let url = try writeOld("ro.pdf", Data(contentsOf: try twoPagePDF()))
        let before = try stamp(url)
        let listing = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        let (viewer, pdf) = try await pdfViewer(url)
        XCTAssertFalse(pdf.pdfView.isInMarkupMode)
        pdf.toggleFindBar()
        pdf.search("needle")
        for _ in 0..<100 where pdf.isSearching || pdf.matches.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        pdf.toggleThumbnails()
        viewer.openAsText()
        for _ in 0..<100 where !(viewer.navigationController?.topViewController is ReadOnlyTextController) { try await Task.sleep(for: .milliseconds(50)) }
        viewer.close()
        try await Task.sleep(for: .milliseconds(300))
        let after = try stamp(url)
        XCTAssertEqual(after.0, before.0, "bytes")
        XCTAssertEqual(after.1, want, "modification date")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), listing, "no sidecar files")
    }

    func testLockedPDFAsksForAPasswordAndUnlocks() async throws {
        let plain = try twoPagePDF(name: "plain.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: plain))
        let lockedURL = dir.appendingPathComponent("locked.pdf")
        XCTAssertTrue(doc.write(to: lockedURL, withOptions: [.userPasswordOption: "owl", .ownerPasswordOption: "owl"]))
        let viewer = show(lockedURL)
        let pdf = try XCTUnwrap(viewer.pdfViewer)
        for _ in 0..<100 where !pdf.isLocked { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(pdf.isLocked)
        XCTAssertNil(pdf.document, "nothing shown while locked")
        XCTAssertTrue(pdf.problem?.contains("password protected") == true, pdf.problem ?? "nil")
        let root = try XCTUnwrap(viewer.navigationController)
        func top() -> UIViewController { var t: UIViewController = root; while let n = t.presentedViewController { t = n }; return t }
        let alert = try XCTUnwrap(top() as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.title), ["Cancel", "Unlock"])
        XCTAssertTrue(alert.textFields?.first?.isSecureTextEntry == true)
        // (Presentation animations don't finish in the test window, so the re-prompt isn't inspected.)
        pdf.attemptUnlock("wrong")
        XCTAssertNil(pdf.document, "a wrong password doesn't unlock")
        XCTAssertTrue(pdf.isLocked)
        XCTAssertEqual(pdf.problem?.contains("password protected"), true)
        pdf.attemptUnlock("owl")
        XCTAssertEqual(pdf.document?.pageCount, 2)
        XCTAssertNil(pdf.problem)
        // opus-30: Open as Text said the file on screen was password protected. (Its text is checked in
        // PDFTextExtractionTests: nothing is pushed here while the password alert above is still coming up.)
        viewer.openAsText()
        XCTAssertTrue(viewer.isExtracting)
        for _ in 0..<200 where viewer.isExtracting { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(viewer.isExtracting)
        XCTAssertNil(viewer.failure)
    }

    func testUnreadablePDFSaysSoWithoutCrashing() async throws {
        let (viewer, pdf) = try await pdfViewer(try write("broken.pdf", Data("%PDF-1.4 not really".utf8)))
        XCTAssertNil(pdf.document)
        XCTAssertNotNil(pdf.problem)
        let titles = (viewer.navigationItem.rightBarButtonItem?.menu?.children ?? []).map(\.title)
        XCTAssertTrue(titles.contains("Open in Quick Look"), "Quick Look is the fallback when the PDF can't be shown: \(titles)")
    }

    // MARK: Limits

    func testOversizedWorkbookSaysTooLargeAndOffersQuickLook() async throws {
        let url = try writeOld("huge.xlsx", zipWithManyEntries(OfficeLimits.standard.maxEntries + 1, first: ["xl/workbook.xml"]))
        let before = try stamp(url)
        let viewer = show(url)
        for _ in 0..<100 where viewer.tooLarge == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.tooLarge, .tooLarge(.entries))
        XCTAssertTrue(viewer.banner.text?.contains("too large to preview") ?? false, viewer.banner.text ?? "nil")
        XCTAssertTrue(viewer.banner.text?.contains("Quick Look") ?? false)
        XCTAssertNotNil(viewer.navigationItem.rightBarButtonItem, "the Open in Quick Look menu is still there")
        let alert = try XCTUnwrap(viewer.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.title), ["Open in Quick Look", "Not Now"])
        let after = try stamp(url)
        XCTAssertEqual(after.0, before.0)
        XCTAssertEqual(after.1, before.1)
    }

    func testOversizedDocxOpenAsTextSaysTooLarge() async throws {
        let url = try writeOld("huge.docx", zipWithManyEntries(OfficeLimits.standard.maxEntries + 1, first: ["word/document.xml"]))
        let viewer = show(url)
        viewer.openAsText()
        for _ in 0..<100 where viewer.tooLarge == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.tooLarge, .tooLarge(.entries))
        XCTAssertFalse(viewer.navigationController?.topViewController is ReadOnlyTextController)
        XCTAssertTrue(viewer.presentedViewController is UIAlertController)
    }

    // MARK: Layout and menu

    /// The grid sits under the banner and fills the rest, on a phone and on an iPad.
    func testSheetGridFillsTheScreenUnderTheBanner() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 820, height: 1180)] {
            let viewer = show(try xlsx(), size: size)
            for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
            viewer.view.layoutIfNeeded()
            let grid = try XCTUnwrap(viewer.grid, "\(size)")
            let bounds = viewer.view.bounds
            XCTAssertGreaterThan(grid.data.rows.count, 1, "\(size) more than the header row")
            XCTAssertGreaterThanOrEqual(grid.view.frame.minY, viewer.banner.frame.maxY - 0.5, "\(size) grid starts below the banner")
            XCTAssertLessThan(viewer.banner.frame.minY, bounds.height * 0.25, "\(size) banner at the top")
            XCTAssertGreaterThan(grid.view.frame.height, bounds.height * 0.5, "\(size) grid height \(grid.view.frame.height) of \(bounds.height)")
            XCTAssertEqual(grid.view.frame.maxY, bounds.maxY, accuracy: 1, "\(size) grid reaches the bottom")
        }
    }

    /// The sheet's grid is placed by constraints inside a grid that a parent
    /// sizes by constraints (the app's hosting: a navigation controller). A
    /// subview of the grid left on autoresizing (the default for a view made
    /// in code) adds required `minY/height/width == 0` constraints, and the
    /// grid's own `note` label did: it pinned the safe-area guide's bottom to
    /// the grid's top, so the banner took all the height and the grid shrank
    /// to a strip with only its header row, on the device and the simulator.
    /// Which constraint UIKit breaks in such a conflict is not stable, so
    /// this checks the cause (no autoresizing constraints in the grid) as
    /// well as the frames, and keeps the table's rows in room.
    func testSheetGridHasNoAutoresizingConstraintsAndKeepsItsRows() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 820, height: 1180)] {
            let viewer = show(try xlsx(), size: size)
            for _ in 0..<100 where viewer.grid?.renders ?? 0 == 0 { try await Task.sleep(for: .milliseconds(50)) }
            viewer.view.layoutIfNeeded()
            let grid = try XCTUnwrap(viewer.grid, "\(size)")
            XCTAssertGreaterThan(grid.data.rows.count, 1, "\(size) more than the header row")
            XCTAssertFalse(grid.note.translatesAutoresizingMaskIntoConstraints, "\(size) the grid's note is placed by constraints")
            let stray = grid.view.constraints.filter { NSStringFromClass(type(of: $0)).contains("AutoresizingMask") }
            XCTAssertTrue(stray.isEmpty, "\(size) autoresizing constraints inside the grid: \(stray)")
            let safe = viewer.view.safeAreaLayoutGuide.layoutFrame
            XCTAssertLessThan(viewer.banner.frame.height, 100, "\(size) banner is as tall as its text, not \(viewer.banner.frame.height)")
            XCTAssertEqual(viewer.banner.frame.minY, safe.minY + 6, accuracy: 1, "\(size) banner at the top of the safe area")
            XCTAssertEqual(grid.view.frame.minY, viewer.banner.frame.maxY + 6, accuracy: 1, "\(size) grid right under the banner")
            XCTAssertGreaterThan(grid.view.frame.height, viewer.view.bounds.height * 0.7, "\(size) grid height \(grid.view.frame.height)")
            XCTAssertGreaterThan(grid.table.frame.height, grid.headerForTesting.frame.height * 3, "\(size) data rows have room: table \(grid.table.frame)")
        }
    }

    /// Every viewer's "…" menu has Share and Open in Quick Look (not a PDF); Open as Text where there is text.
    func testEveryViewerHasTheSameMenu() throws {
        let deck = try write("deck.pptx", Data([0x50, 0x4B, 3, 4, 0, 0, 0, 0]))
        for url in [try xlsx(), try docx(), try pdf(), try png(), deck] {
            let viewer = show(url)
            let titles = (viewer.navigationItem.rightBarButtonItem?.menu?.children ?? []).map(\.title)
            XCTAssertTrue(titles.contains("Share"), "\(url.lastPathComponent) \(titles)")
            // A PDF is shown by Owlink's own PDFKit viewer (deliberate change): no Open in Quick Look there.
            XCTAssertEqual(titles.contains("Open in Quick Look"), !viewer.plan.isPDF, "\(url.lastPathComponent) \(titles)")
            XCTAssertEqual(titles.contains("Open as Text"), viewer.plan.canOpenAsText, "\(url.lastPathComponent) \(titles)")
        }
    }

    func testTheNoteAboveAPDFsTextSaysWhatWasRecognizedAndWhatWasLeftOut() {
        func note(_ read: Int, _ count: Int, recognized: Bool = true) -> String {
            FileViewerController.recognizedNote(RecognisedPDFText(text: "x", pagesRead: read, pageCount: count, hasRecognisedText: recognized))
        }
        let mayBeWrong = "Text recognized from scanned pages, may contain errors."
        XCTAssertEqual(note(3, 3), mayBeWrong)
        XCTAssertEqual(note(200, 512), mayBeWrong + " Scanned pages after page 200 of 512 weren’t read.")
        XCTAssertEqual(note(2, 4, recognized: false), "Scanned pages after page 2 of 4 weren’t read.")
        XCTAssertEqual(note(0, 4, recognized: false), "The scanned pages weren’t read.")
    }

    /// "No text on its pages" was said even when most of the pages weren't read.
    func testAScanWithNoTextSaysWhichPagesWereRead() {
        let all = FileViewerController.nothingRecognized("scan.pdf", pagesRead: 3, pageCount: 3)
        XCTAssertEqual(all, "“scan.pdf” is a scan, and no text could be recognized on its pages.")
        let some = FileViewerController.nothingRecognized("scan.pdf", pagesRead: 200, pageCount: 512)
        XCTAssertEqual(some, "“scan.pdf” is a scan, and no text could be recognized on its first 200 pages. The other 312 weren’t read.")
    }

    func testTooLargeMessageIsOneCleanSentenceAndTheGridIsHidden() async throws {
        let url = try writeOld("huge.xlsx", zipWithManyEntries(OfficeLimits.standard.maxEntries + 1, first: ["xl/workbook.xml"]))
        let viewer = show(url)
        for _ in 0..<100 where viewer.tooLarge == nil { try await Task.sleep(for: .milliseconds(50)) }
        let text = try XCTUnwrap(viewer.failure)
        XCTAssertTrue(text.hasPrefix("This workbook is too large to preview here (more than 5,000 parts)."), text)
        XCTAssertFalse(text.contains("entries"), text)
        XCTAssertEqual(text.components(separatedBy: "too large to preview").count, 2, "said once: \(text)")
        XCTAssertEqual(viewer.banner.text, text)
        XCTAssertTrue(viewer.grid?.view.isHidden ?? false)
    }
}
