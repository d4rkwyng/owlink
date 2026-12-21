import Foundation
import Testing
@testable import CedricCore

@Suite struct FindMagicFalsePositiveTests {
    private func searchAndPlan(_ data: Data, query: String) throws -> ([FileSearchResult], FileSearchSummary, ReplacePlan) {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let root = dir.resolvingSymlinksInPath()
        let url = root.appendingPathComponent("sample.txt")
        try data.write(to: url)

        var results: [FileSearchResult] = []
        let summary = try FileSearch(.init(root: root, query: query)).run { results.append($0) }
        // Plan independently so even a file skipped by Find reaches Replace.
        let candidate = FileReplace.Candidate(url: url, relativePath: url.lastPathComponent, searchStamp: DiskStamp.of(url))
        let plan = try FileReplace.plan(ReplaceQuery(query: query, template: "thread"), root: root, candidates: [candidate])
        return (results, summary, plan)
    }

    private func checkFormat(_ data: Data, _ expected: ImageFormat?) {
        let prefix = data.prefix(32)
        #expect(ImageFormat.detect(prefix) == expected)
        #expect(ImageFormat.detect(prefix, fileSize: data.count) == expected)
    }

    private func checkText(_ text: String, lastLine: Int, columns: [[Int]], offsets: [Int]) throws {
        let data = Data(text.utf8)
        checkFormat(data, nil)
        let (results, summary, plan) = try searchAndPlan(data, query: "needle")
        #expect(summary.skippedBinary == 0)
        #expect(summary.results == 2)
        #expect(results.map(\.line) == [2, lastLine])
        #expect(results.map(\.column) == [1, columns[1][0]])
        #expect(results.map { $0.ranges.map { $0.location + 1 } } == columns)
        let ranges = offsets.map { NSRange(location: $0, length: 6) }
        #expect(results.flatMap(\.matchRanges) == ranges)
        #expect(plan.skipped.isEmpty)
        #expect(plan.files.map(\.relativePath) == ["sample.txt"])
        let edits = try #require(plan.files.first).edits
        #expect(edits.count == 3)
        #expect(edits.map(\.range) == ranges)
        #expect(edits.last?.line == lastLine)
        let last = try #require(edits.last)
        #expect(NSMaxRange(last.range) == text.utf16.count)
    }

    @Test("FIX - A plain-text file starting 'icns ' is searched by Find and planned by Replace")
    func fixICNSProse() throws {
        try checkText("icns notes\nneedle one needle two\nmiddle line\nlast line has needle",
                      lastLine: 4, columns: [[1, 12], [15]], offsets: [11, 22, 59])
    }

    @Test("FIX - A plain-text file with 'ftypheic' at byte 4 is searched by Find and planned by Replace")
    func fixHEICProse() throws {
        try checkText("the ftypheic is a word\nneedle needle\nend needle",
                      lastLine: 3, columns: [[1, 8], [5]], offsets: [23, 30, 41])
    }

    @Test("GUARD - A real icns header is still an image")
    func guardICNS() throws {
        for type in ["ic07", "ic10"] {
            let header = Data("icns".utf8) + Data([0, 0, 0, 22])
            let data = header + Data(type.utf8) + Data([0, 0, 0, 14]) + Data("needle".utf8)
            checkFormat(data, .icns)
            let (results, summary, plan) = try searchAndPlan(data, query: "needle")
            // Both big-endian lengths contain NUL bytes, so Find skips the file.
            #expect(summary.skippedBinary == 1)
            #expect(results.isEmpty)
            #expect(plan.skipped.map(\.reason) == [.binary])
            #expect(plan.files.isEmpty)
        }
    }

    @Test("GUARD - A real HEIC ftyp box is still an image")
    func guardHEIC() throws {
        let boxes: [(Data, ImageFormat)] = [
            (Data([0, 0, 0, 24]) + Data("ftypheic\0\0\0\0mif1heic".utf8), .heic),
            (Data([0, 0, 0, 16]) + Data("ftypheic\0\0\0\0".utf8), .heic),
            (Data([0, 0, 0, 16]) + Data("ftypmif1\0\0\0\0".utf8), .heif),
            (Data([0, 0, 0, 16]) + Data("ftypavif\0\0\0\0".utf8), .avif),
        ]
        for (data, format) in boxes {
            checkFormat(data, format)
            let (_, _, plan) = try searchAndPlan(data, query: "ftyp")
            #expect(plan.skipped.map(\.reason) == [.binary])
            #expect(plan.files.isEmpty)
        }
    }

    @Test("GUARD - PNG, JPEG and GIF magic are still detected")
    func guardSignatures() throws {
        checkFormat(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), .png)
        checkFormat(Data([0xFF, 0xD8, 0xFF]), .jpeg)
        checkFormat(Data("GIF89a".utf8), .gif)
        for text in ["icns", "icns\n", "icnsxx"] {
            checkFormat(Data(text.utf8), nil)
        }
        let (results, summary, _) = try searchAndPlan(Data("icnsxx".utf8), query: "icns")
        #expect(summary.skippedBinary == 0)
        #expect(results.map(\.text) == ["icnsxx"])
        #expect(ImageFormat.detect(Data("icns".utf8) + Data([0, 0, 0x10, 0])) == .icns)
    }

    @Test("GUARD - A declared length larger than the file is not an image")
    func guardLengths() {
        let icon = Data("icns".utf8) + Data([0, 0x10, 0, 0]) + Data("ic07".utf8) + Data(count: 8)
        let box = Data([0, 0, 3, 0xE8]) + Data("ftypheic\0\0\0\0mif1heic".utf8)
        #expect(ImageFormat.detect(icon) == .icns)
        #expect(ImageFormat.detect(box) == .heic)
        for data in [icon, box] {
            #expect(ImageFormat.detect(data, fileSize: data.count) == nil)
        }
        #expect([icon, box].filter(FileReplace.hasBinaryMagic).isEmpty)
        checkFormat(Data("icns".utf8) + Data([0, 0, 0, 7]), nil)
        for size: UInt8 in [12, 18] {
            checkFormat(Data([0, 0, 0, size]) + Data("ftypheic\0\0\0\0mif1heic".utf8), nil)
        }
    }
}
