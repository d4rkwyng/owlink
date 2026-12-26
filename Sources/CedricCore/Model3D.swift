import Foundation

/// A 3D model file the viewer can show. Read-only: nothing here writes.
public enum ModelFormat: String, Sendable, Equatable {
    /// Triangles as fixed 50-byte records.
    case stlBinary
    /// Triangles as words (`facet normal … vertex …`): a text file too.
    case stlText
    /// A zip of XML parts (3D Manufacturing Format).
    case threeMF

    /// How many bytes `forFile(url:)` reads.
    static let sniffLength = 1024

    /// A model by its name and what is in it; nil for anything else. Only
    /// `.stl` and `.3mf` files are looked at, so opening any other file
    /// costs one string comparison. `.stl` is also used for Windows
    /// certificate trust lists and EBU subtitles: those stay what they were.
    public static func forFile(url: URL) -> ModelFormat? {
        let ext = url.pathExtension.lowercased()
        guard ext == "stl" || ext == "3mf" else { return nil }
        if ext == "3mf" { return .threeMF } // damaged: the viewer says so
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: sniffLength), let size = try? h.seekToEnd() else { return nil }
        return stl(prefix: Array(head), fileSize: Int(clamping: size))
    }

    /// A 3MF under another name, by what is in the zip: iOS calls a second
    /// copy "stand.3mf 2". One renamed to `.zip` stays a zip.
    static func isThreeMF(url: URL) -> Bool {
        guard url.pathExtension.lowercased() != "zip", let zip = try? ZipArchive(url: url) else { return false }
        return zip.entries.contains { $0.name.lowercased() == "3d/3dmodel.model" }
    }

    /// The format of a file that `DocumentKind.detect` called a model.
    public static func forModel(url: URL) -> ModelFormat? {
        forFile(url: url) ?? (isThreeMF(url: url) ? .threeMF : nil)
    }

    /// Which kind of STL a file is, from its first bytes and its size. The
    /// size decides first: many binary files start with "solid" as well.
    static func stl(prefix: [UInt8], fileSize: Int) -> ModelFormat? {
        if let n = STLReader.declaredTriangles(prefix), n > 0 {
            let expected = STLReader.headerLength + n * STLReader.recordLength
            if fileSize == expected { return .stlBinary }
        }
        if isSTLText(prefix) { return .stlText }
        guard let n = STLReader.declaredTriangles(prefix), n > 0, n <= 50_000_000, prefix[0] != 0x30, // 0x30: DER
              prefix.contains(0), fileSize >= STLReader.headerLength + STLReader.recordLength else { return nil }
        // Cut short, or with something after the last triangle.
        let expected = STLReader.headerLength + n * STLReader.recordLength
        return fileSize < expected || fileSize - expected <= expected ? .stlBinary : nil
    }

    private static func isSTLText(_ prefix: [UInt8]) -> Bool {
        guard !prefix.contains(0) else { return false }
        let s = String(decoding: prefix, as: UTF8.self).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        guard s.hasPrefix("solid"), s.dropFirst(5).first.map({ $0.isWhitespace }) == true else { return false }
        return s.split(whereSeparator: \.isWhitespace).contains("facet")
    }
}

/// What the viewer will load. A file past a limit ends in a clear message,
/// never a crash or an out-of-memory kill.
public struct ModelLimits: Sendable, Equatable {
    public var maxFileBytes: Int
    /// Triangles shown, counting every copy of a repeated part.
    public var maxTriangles: Int
    /// The XML of one 3MF part, and of all of them, inflated.
    public var maxPartBytes: Int
    public var maxInflatedBytes: Int
    public var maxComponentDepth = 16
    public var maxInstances = 100_000

    public init(maxFileBytes: Int, maxTriangles: Int, maxPartBytes: Int, maxInflatedBytes: Int) {
        self.maxFileBytes = maxFileBytes
        self.maxTriangles = maxTriangles
        self.maxPartBytes = maxPartBytes
        self.maxInflatedBytes = maxInflatedBytes
    }

    #if os(iOS)
    public static let standard = ModelLimits(maxFileBytes: 512 << 20, maxTriangles: 4_000_000, maxPartBytes: 256 << 20, maxInflatedBytes: 384 << 20)
    #else
    public static let standard = ModelLimits(maxFileBytes: 1 << 30, maxTriangles: 10_000_000, maxPartBytes: 768 << 20, maxInflatedBytes: 1 << 30)
    #endif
}

public enum ModelError: Error, Equatable {
    /// Not a model, or its structure is broken.
    case damaged
    /// Well formed, but with no triangles to show.
    case empty
    case tooManyTriangles(limit: Int)
    case tooLarge
    case cancelled
}

/// Triangles ready to draw.
public struct ModelMesh: Sendable, Equatable {
    /// A run of triangles in one color (nil: the viewer's own).
    public struct Group: Sendable, Equatable {
        /// Red, green, blue, 0…1.
        public var color: SIMD3<Float>?
        /// Into `indices`, or vertices when there are none.
        public var start: Int
        public var count: Int
    }

    /// x, y, z for each vertex.
    public var positions: [Float]
    /// Three for each triangle; empty when `positions` holds every
    /// triangle's own three corners in order (STL).
    public var indices: [UInt32]
    public var groups: [Group]
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>
    /// "mm", "in"…; nil when the file doesn't say (STL never does).
    public var unit: String?
    /// Triangles the file promised but that are missing or unusable.
    public var missingTriangles: Int

    public var triangleCount: Int { (indices.isEmpty ? positions.count / 3 : indices.count) / 3 }
    public var size: SIMD3<Float> { high - low }

    init(positions: [Float], indices: [UInt32] = [], groups: [Group]? = nil, unit: String? = nil, missingTriangles: Int = 0) throws {
        self.positions = positions
        self.indices = indices
        self.unit = unit
        self.missingTriangles = missingTriangles
        self.groups = groups ?? [Group(color: nil, start: 0, count: indices.isEmpty ? positions.count / 3 : indices.count)]
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        positions.withUnsafeBufferPointer { p in
            func take(_ v: Int) {
                let q = SIMD3(p[v * 3], p[v * 3 + 1], p[v * 3 + 2])
                lo = pointwiseMin(lo, q)
                hi = pointwiseMax(hi, q)
            }
            // Only corners in use: a stray vertex must not shrink the model.
            if indices.isEmpty { for v in 0..<(p.count / 3) { take(v) } } else { for i in indices { take(Int(i)) } }
        }
        low = lo
        high = hi
        guard triangleCount > 0 else { throw ModelError.empty }
    }

    /// A coordinate the viewer can work with: a number, and not so large
    /// that single precision overflows on the way to the screen.
    static func usable(_ v: Float) -> Bool { abs(v) < 1e15 } // false for NaN

    /// Reads a model file. Call it off the main thread; `isCancelled` is
    /// asked now and then.
    public static func load(url: URL, format: ModelFormat, limits: ModelLimits = .standard,
                            isCancelled: () -> Bool = { false }) throws -> ModelMesh {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= limits.maxFileBytes else { throw ModelError.tooLarge }
        // Read, not mapped: a slicer saving over the file while it is being
        // read would crash the app through a mapping.
        let data = try Data(contentsOf: url)
        if isCancelled() { throw ModelError.cancelled }
        switch format {
        case .stlBinary: return try STLReader.binary(data, limits: limits, isCancelled: isCancelled)
        case .stlText: return try STLReader.text(data, limits: limits, isCancelled: isCancelled)
        case .threeMF: return try ThreeMFReader.read(data, limits: limits, isCancelled: isCancelled)
        }
    }
}

/// STL, both kinds. The normals in the file are ignored (many programs
/// write zeros): the renderer works them out from the corners.
enum STLReader {
    static let headerLength = 84
    static let recordLength = 50

    /// The triangle count a binary STL declares after its 80-byte header.
    static func declaredTriangles<D: RandomAccessCollection>(_ d: D) -> Int? where D.Element == UInt8 {
        guard d.count >= headerLength else { return nil }
        let i = d.index(d.startIndex, offsetBy: 80)
        return (0..<4).reduce(0) { $0 | Int(d[d.index(i, offsetBy: $1)]) << (8 * $1) }
    }

    static func binary(_ data: Data, limits: ModelLimits, isCancelled: () -> Bool = { false }) throws -> ModelMesh {
        guard let declared = declaredTriangles(data) else { throw ModelError.damaged }
        let there = min(declared, (data.count - headerLength) / recordLength)
        guard there <= limits.maxTriangles else { throw ModelError.tooManyTriangles(limit: limits.maxTriangles) }
        var used = 0
        var cancelled = false
        let positions = [Float](unsafeUninitializedCapacity: there * 9) { out, count in
            data.withUnsafeBytes { raw in
                for t in 0..<there {
                    if t & 0xFFFF == 0, isCancelled() { cancelled = true; return }
                    let at = headerLength + t * recordLength + 12 // past the normal
                    var ok = true
                    for k in 0..<9 {
                        let v = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + k * 4, as: UInt32.self)))
                        ok = ok && ModelMesh.usable(v)
                        out.initializeElement(at: used * 9 + k, to: v)
                    }
                    if ok { used += 1 }
                }
            }
            count = used * 9
        }
        if cancelled { throw ModelError.cancelled }
        return try ModelMesh(positions: positions, missingTriangles: declared - used)
    }

    static func text(_ data: Data, limits: ModelLimits, isCancelled: () -> Bool = { false }) throws -> ModelMesh {
        var positions: [Float] = []
        positions.reserveCapacity(min(data.count / 28, limits.maxTriangles * 9))
        var missing = 0
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var s = ByteScanner(raw.bindMemory(to: UInt8.self))
            var corners = 0, words = 0
            var ok = true
            func endFacet() {
                guard corners > 0 else { return }
                if corners != 3 || !ok { positions.removeLast(corners * 3); missing += 1 }
                corners = 0
                ok = true
            }
            while let word = s.word() {
                words += 1
                if words & 0xFFFF == 0, isCancelled() { throw ModelError.cancelled }
                if s.matches(word, "vertex") {
                    if corners == 3 { endFacet() } // no `endfacet` between
                    for _ in 0..<3 {
                        let v = s.word().flatMap { s.number($0) } ?? .nan
                        ok = ok && ModelMesh.usable(v)
                        positions.append(v)
                    }
                    corners += 1
                } else if s.matches(word, "facet") || s.matches(word, "endfacet") {
                    endFacet()
                    guard positions.count / 9 <= limits.maxTriangles else { throw ModelError.tooManyTriangles(limit: limits.maxTriangles) }
                } else if s.matches(word, "solid") || s.matches(word, "endsolid") {
                    endFacet()
                    s.skipLine() // a name may be any words at all
                }
            }
            endFacet()
        }
        guard positions.count / 9 <= limits.maxTriangles else { throw ModelError.tooManyTriangles(limit: limits.maxTriangles) }
        return try ModelMesh(positions: positions, missingTriangles: missing)
    }
}

/// Words and numbers out of bytes, never reading past the end.
struct ByteScanner {
    let bytes: UnsafeBufferPointer<UInt8>
    var at = 0

    init(_ b: UnsafeBufferPointer<UInt8>) { bytes = b }

    @inline(__always) static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || (b >= 0x09 && b <= 0x0D) }

    /// The next run of bytes between white space.
    mutating func word() -> Range<Int>? {
        while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
        let start = at
        while at < bytes.count, !Self.isSpace(bytes[at]) { at += 1 }
        return start < at ? start..<at : nil
    }

    mutating func skipLine() {
        while at < bytes.count, bytes[at] != 0x0A, bytes[at] != 0x0D { at += 1 }
    }

    /// ASCII, ignoring case (`name` is lowercase letters).
    @inline(__always) func matches(_ r: Range<Int>, _ name: StaticString) -> Bool {
        let n = name.utf8CodeUnitCount
        guard r.count == n else { return false }
        let p = name.utf8Start
        for i in 0..<n where bytes[r.lowerBound + i] | 0x20 != p[i] { return false }
        return true
    }

    /// A decimal number that fills `r`; nil for anything else. The same in
    /// every locale, unlike strtod.
    func number(_ r: Range<Int>) -> Float? {
        var i = r.lowerBound
        let end = r.upperBound
        while i < end, Self.isSpace(bytes[i]) { i += 1 }
        var negative = false
        if i < end, bytes[i] == 0x2D || bytes[i] == 0x2B { negative = bytes[i] == 0x2D; i += 1 }
        var mantissa: UInt64 = 0
        var exponent = 0, digits = 0
        var point = false
        while i < end {
            let b = bytes[i]
            if b >= 0x30, b <= 0x39 {
                digits += 1
                if mantissa < 100_000_000_000_000_000 {
                    mantissa = mantissa * 10 + UInt64(b - 0x30)
                    if point { exponent -= 1 }
                } else if !point { exponent += 1 }
            } else if b == 0x2E, !point { point = true } else { break }
            i += 1
        }
        guard digits > 0 else { return nil }
        if i < end, bytes[i] | 0x20 == 0x65 { // e
            i += 1
            var minus = false
            if i < end, bytes[i] == 0x2D || bytes[i] == 0x2B { minus = bytes[i] == 0x2D; i += 1 }
            var e = 0, any = false
            while i < end, bytes[i] >= 0x30, bytes[i] <= 0x39 { e = min(e * 10 + Int(bytes[i] - 0x30), 9999); any = true; i += 1 }
            guard any else { return nil }
            exponent += minus ? -e : e
        }
        while i < end, Self.isSpace(bytes[i]) { i += 1 }
        guard i == end else { return nil }
        var v = Double(mantissa)
        if exponent != 0, mantissa != 0 {
            if exponent < 0, exponent >= -22 { v /= Self.powers[-exponent] }
            else if exponent > 0, exponent <= 22 { v *= Self.powers[exponent] }
            else { v *= pow(10, Double(exponent)) }
        }
        return Float(negative ? -v : v)
    }

    private static let powers: [Double] = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
                                           1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]
}

/// The viewer's words: size, triangle count, what went wrong.
public enum ModelText {
    /// "20 × 30.5 × 5 mm"; without a unit when the file has none.
    public static func size(_ m: ModelMesh) -> String {
        let s = m.size
        let n = [s.x, s.y, s.z].map { v in
            Double(v).formatted(.number.precision(v < 1 ? .significantDigits(0...3) : .fractionLength(0...2)))
        }.joined(separator: " × ")
        return m.unit.map { n + " " + $0 } ?? n
    }

    public static func triangles(_ n: Int) -> String {
        n == 1 ? String(localized: "1 triangle") : String(localized: "\(n.formatted()) triangles")
    }

    /// Why part of the model isn't there; nil when all of it is.
    public static func missing(_ m: ModelMesh) -> String? {
        guard m.missingTriangles > 0 else { return nil }
        return m.missingTriangles == 1 ? String(localized: "1 triangle couldn’t be read")
            : String(localized: "\(m.missingTriangles.formatted()) triangles couldn’t be read")
    }

    public static func failure(_ error: any Error, fileName: String) -> String {
        switch error {
        case ModelError.empty: return String(localized: "“\(fileName)” has no 3D shapes to show.")
        case ModelError.tooManyTriangles(let limit):
            return String(localized: "“\(fileName)” is too detailed to show here: it has more than \(limit.formatted()) triangles.")
        case ModelError.tooLarge: return String(localized: "“\(fileName)” is too large to show here.")
        case ModelError.damaged: return String(localized: "“\(fileName)” is damaged or isn’t a 3D model.")
        case let e as CocoaError: return e.localizedDescription
        default: return String(localized: "“\(fileName)” can’t be shown in 3D on this device.")
        }
    }
}
