import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image file as it was when it was copied. Other formats of it are made only when something pastes one, and from
/// these bytes: the file may be another picture by then (astra-498).
public final class CopiedImage: Sendable {
    public let data: Data
    /// The file's own type ("public.jpeg"); nil: not an image ImageIO knows.
    public let type: String?

    /// Read into memory, not mapped: a file written over in place would change under a mapping.
    public convenience init(contentsOf url: URL) throws { self.init(try Data(contentsOf: url)) }

    public init(_ data: Data) {
        self.data = data
        type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    /// The first picture as PNG or TIFF, turned the way it is shown.
    public func converted(to type: UTType) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        var add: [CFString: Any] = [:]
        if let o = props?[kCGImagePropertyOrientation] { add[kCGImagePropertyOrientation] = o }
        CGImageDestinationAddImage(dest, img, add as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
