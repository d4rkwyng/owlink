import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CedricCore

/// astra-498: an image copied, then replaced on disk, pasted as the new picture.
@Suite struct CopiedImageTests {
    private func picture(_ red: CGFloat, type: UTType = .jpeg, orientation: Int? = nil) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: red, green: 0, blue: 1 - red, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        let props = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), props)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }
    private func isRed(_ data: Data) throws -> Bool {
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil)), img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return px[0] > px[2]
    }

    @Test(arguments: [false, true])
    func whatIsPastedIsWhatWasCopied(inPlace: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-tests-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let red = try picture(1)
        try red.write(to: url)
        let copied = try CopiedImage(contentsOf: url)
        if inPlace {
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: 0); try h.write(contentsOf: picture(0)); try h.close()
        } else { try picture(0).write(to: url, options: .atomic) }
        #expect(copied.type == UTType.jpeg.identifier && copied.data == red)
        for type in [UTType.png, .tiff] {
            let out = try #require(copied.converted(to: type))
            #expect(try isRed(out), "\(type.identifier): the new file's picture")
            #expect(CopiedImage(out).type == type.identifier)
        }
    }

    /// GUARD: a photo keeps the way it is turned, and a file that is no image gives nothing.
    @Test func orientationIsKeptAndNonsenseIsNil() throws {
        let png = try #require(CopiedImage(try picture(1, orientation: 6)).converted(to: .tiff))
        let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyOrientation] as? Int == 6)
        #expect(CopiedImage(Data("no image".utf8)).converted(to: .png) == nil)
    }

    @Test func theImageTabUsesIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/ImageTab.swift"), encoding: .utf8)
        #expect(source.contains("try? CopiedImage(contentsOf: fileURL)") && !source.contains("ImagePasteProvider(url:"))
    }
}
