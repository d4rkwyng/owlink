import Foundation
import Testing
@testable import CedricCore

/// astra-358: the iOS export test drives the script for real; the Mac's export has no test target, so its use is read here.
@Suite struct PDFFitTests {
    @Test func bothExportsFitThePageBeforeItIsMeasured() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["Sources/CedricApp/MarkdownExport.swift", "ios/Owlink/MarkdownExportIOS.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let fit = try #require(source.range(of: "\\(PDFFit.script)"), "\(file)")
            let measure = try #require(source.range(of: "documentElement.scrollHeight"))
            #expect(fit.lowerBound < measure.lowerBound)
            // And both keep a heading with its text (ios-pdf-heading-01).
            #expect(source.contains("\\(PageBreaks.blocksScript)") && source.contains("PageBreaks.keepingHeadings("), "\(file)")
        }
    }
}
