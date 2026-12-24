import Foundation

/// Random access to a file's bytes for the hex view (a file that looks
/// binary, `TextCodec.looksBinary`). Nothing is decoded and the file is
/// never read whole: `bytes(offset:count:)` reads 64 KB pages with `pread`
/// from a descriptor kept open, so a 500 MB file costs what the rows on
/// screen cost. Read-only (opened O_RDONLY). Main-thread use only; the
/// page cache is not locked.
public final class HexSource: @unchecked Sendable {
    public static let bytesPerRow = 16
    /// The most bytes Copy takes from a selection (as hex it is three
    /// times that in text).
    public static let maxCopyBytes = 16 * 1024 * 1024
    static let pageSize = 64 * 1024

    public private(set) var url: URL
    private var fd: Int32
    public private(set) var length: Int64
    private var pageStart: Int64 = -1
    private var page: [UInt8] = []

    public init(url: URL) throws {
        self.url = url
        (fd, length) = try Self.openRegular(url)
    }

    private init(url: URL, fd: Int32, length: Int64) {
        self.url = url
        self.fd = fd
        self.length = length
    }

    deinit { close(fd) }

    /// A second reader of the file this one has open, for another thread
    /// (Find): the same bytes the view shows, whatever is at the path by now.
    /// Its own descriptor and page cache; nil when out of descriptors.
    public func reader() -> HexSource? {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        return copy >= 0 ? HexSource(url: url, fd: copy, length: length) : nil
    }

    /// The whole file as Latin-1, one UTF-16 unit for each byte (a regex search).
    func latin1String() -> NSString? {
        bytes(offset: 0, count: Int(length)).withUnsafeBytes {
            NSString(bytes: $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, length: $0.count, encoding: String.Encoding.isoLatin1.rawValue)
        }
    }

    private static func openRegular(_ url: URL) throws -> (Int32, Int64) {
        let (fd, st) = try openStat(url)
        return (fd, Int64(st.st_size))
    }

    private static func openStat(_ url: URL) throws -> (Int32, stat) {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw TextCodec.readError(url, errno) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { let e = errno; close(fd); throw TextCodec.readError(url, e) }
        guard st.st_mode & S_IFMT == S_IFREG else { close(fd); throw TextCodec.notRegularFile(url) }
        return (fd, st)
    }

    /// Opens the file again (it was replaced or changed): the new length,
    /// no stale page. On failure the old descriptor stays.
    /// Returns the stamp of the file now opened, from the new descriptor.
    @discardableResult
    public func reopen() throws -> DiskStamp {
        let (new, st) = try Self.openStat(url)
        close(fd)
        fd = new
        length = Int64(st.st_size)
        pageStart = -1
        page = []
        return DiskStamp(st)
    }

    /// The file was renamed or moved (the folder sidebar): read it at its
    /// new path from now on (astra-375). The descriptor follows the file, so
    /// while it still names the same file it is kept, with its cached page;
    /// otherwise (another file is at the new path, or the old descriptor no
    /// longer names a file there) the new path is opened and the cache
    /// dropped. Returns the new length, or nil when the new path can't be
    /// opened: then the old descriptor and URL stay.
    @discardableResult
    public func retarget(_ newURL: URL) -> Int64? {
        if newURL.standardizedFileURL == url.standardizedFileURL { return length }
        var opened = stat()
        let sameFile = fstat(fd, &opened) == 0 && {
            var named = stat()
            return stat(newURL.path, &named) == 0 && named.st_dev == opened.st_dev && named.st_ino == opened.st_ino
        }()
        if sameFile {
            url = newURL
            return length
        }
        guard let (new, st) = try? Self.openStat(newURL) else { return nil }
        close(fd)
        fd = new
        url = newURL
        length = Int64(st.st_size)
        pageStart = -1
        page = []
        return length
    }

    /// Tests only: how many bytes `read` has taken from the file.
    private(set) var bytesRead = 0

    public var rowCount: Int64 { (length + Int64(Self.bytesPerRow) - 1) / Int64(Self.bytesPerRow) }

    /// Up to `count` bytes from `offset`; fewer at the end of the file
    /// (or if the file shrank under us), none past it.
    public func bytes(offset: Int64, count: Int) -> [UInt8] {
        guard offset >= 0, offset < length, count > 0 else { return [] }
        let n = Int(min(Int64(count), length - offset))
        if n >= Self.pageSize { return read(at: offset, count: n) }
        let end = offset + Int64(n)
        if !(pageStart >= 0 && offset >= pageStart && end <= pageStart + Int64(page.count)) {
            let start = offset - offset % Int64(Self.pageSize)
            page = read(at: start, count: Int(min(Int64(Self.pageSize), length - start)))
            pageStart = start
            // A request that straddles the page's end is read directly.
            if end > start + Int64(page.count) { return read(at: offset, count: n) }
        }
        let from = Int(offset - pageStart)
        guard from < page.count else { return [] }
        return Array(page[from..<min(page.count, from + n)])
    }

    private func read(at offset: Int64, count: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var done = 0
        while done < count {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, count - done, off_t(offset) + off_t(done)) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            done += n
        }
        if done < count { buffer.removeSubrange(done...) }
        bytesRead += done
        return buffer
    }

    // MARK: Text

    private static let digits = Array("0123456789ABCDEF".utf8)

    /// "48 65 6C 6C 6F": uppercase hex pairs, a space between.
    public static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out: [UInt8] = []
        for b in bytes {
            if !out.isEmpty { out.append(0x20) }
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The byte as the ASCII column shows it: printable ASCII as itself,
    /// anything else a dot.
    public static func asciiCharacter(_ b: UInt8) -> Character {
        b >= 0x20 && b < 0x7F ? Character(UnicodeScalar(b)) : "."
    }

    /// Width in hex digits of the offset column for a file this long:
    /// 8, or 16 past 4 GiB.
    public static func offsetDigits(forLength length: Int64) -> Int { length > 0xFFFF_FFFF ? 16 : 8 }

    public static func offsetString(_ offset: Int64, digits: Int) -> String {
        let h = String(offset, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, digits - h.count)) + h
    }

    /// One dump row, as `hexdump -C` lays it out: "00000010  48 65 ...  |Hello|".
    public func dumpLine(row: Int64) -> String {
        let bytes = bytes(offset: row * Int64(Self.bytesPerRow), count: Self.bytesPerRow)
        var hex = ""
        for i in 0..<Self.bytesPerRow {
            if i == 8 { hex += " " }
            hex += i < bytes.count ? Self.hexString([bytes[i]]) + " " : "   "
        }
        let ascii = String(bytes.map { Self.asciiCharacter($0) })
        return Self.offsetString(row * Int64(Self.bytesPerRow), digits: Self.offsetDigits(forLength: length)) + "  " + hex + " |" + ascii + "|"
    }

    /// Why a selection isn't copied (the clipboard then stays as it was).
    public enum CopyFailure: Error, Equatable, Sendable {
        /// More than `maxCopyBytes`.
        case tooLarge
        /// The file was cut short: some of the selected bytes are gone.
        case shrunk
    }

    /// The selected bytes for the clipboard: hex pairs, or the characters
    /// the ASCII column shows. All of them, or why not.
    public func copyString(of range: Range<Int64>, ascii: Bool) -> Result<String, CopyFailure> {
        let r = range.clamped(to: 0..<length)
        guard r.count <= Self.maxCopyBytes else { return .failure(.tooLarge) }
        let b = bytes(offset: r.lowerBound, count: Int(r.count))
        guard b.count == Int(r.count) else { return .failure(.shrunk) }
        return .success(ascii ? String(b.map { Self.asciiCharacter($0) }) : Self.hexString(b))
    }

    /// The selected bytes as hex pairs, or nil when they can't be copied.
    public func hexString(of range: Range<Int64>) -> String? { try? copyString(of: range, ascii: false).get() }

    /// The selected bytes as the ASCII column shows them.
    public func asciiString(of range: Range<Int64>) -> String? { try? copyString(of: range, ascii: true).get() }

    /// Go to Offset's input: decimal ("4096"), or hex with a `0x` or `$`
    /// prefix ("0x1000", "$1000"); underscores and spaces are ignored.
    /// Nil when it isn't a number or lies at or past the end of the file.
    public static func parseOffset(_ text: String, length: Int64) -> Int64? {
        var s = text.filter { $0 != "_" && !$0.isWhitespace }.lowercased()
        var radix = 10
        if s.hasPrefix("0x") { s.removeFirst(2); radix = 16 } else if s.hasPrefix("$") { s.removeFirst(); radix = 16 }
        guard !s.isEmpty, s.allSatisfy({ $0.isNumber && $0.isASCII || (radix == 16 && ("a"..."f").contains($0)) }),
              let v = Int64(s, radix: radix), v >= 0, v < length else { return nil }
        return v
    }
}

/// Where the hex view is: the top row, the selection. The arithmetic of
/// the view (scrolling, the scroller's knob, moving the caret), apart from
/// the drawing, so it is tested.
public struct HexViewport: Equatable, Sendable {
    public var length: Int64
    public var visibleRows: Int
    public private(set) var topRow: Int64 = 0
    /// The selection's fixed end and moving end, byte offsets; nil: none.
    public private(set) var anchor: Int64?
    public private(set) var head: Int64?

    public init(length: Int64, visibleRows: Int) {
        self.length = length
        self.visibleRows = max(1, visibleRows)
    }

    public var rowCount: Int64 { (length + 15) / 16 }
    public var maxTopRow: Int64 { max(0, rowCount - Int64(visibleRows)) }

    public mutating func scroll(byRows n: Int64) { topRow = min(max(0, topRow + n), maxTopRow) }
    public mutating func scroll(toRow r: Int64) { topRow = min(max(0, r), maxTopRow) }

    /// The scroller's value (0...1) and knob size (0...1).
    public var scrollerValue: Double { maxTopRow == 0 ? 0 : Double(topRow) / Double(maxTopRow) }
    public var knobProportion: Double { rowCount == 0 ? 1 : min(1, Double(visibleRows) / Double(rowCount)) }
    public mutating func scroll(toScrollerValue v: Double) {
        topRow = min(max(0, Int64((v * Double(maxTopRow)).rounded())), maxTopRow)
    }

    /// Selects `offset` alone and brings it into view; centered when it
    /// was off screen.
    public mutating func select(_ offset: Int64, extending: Bool = false) {
        guard length > 0 else { return }
        let o = min(max(0, offset), length - 1)
        if extending, anchor != nil { head = o } else { anchor = o; head = o }
        reveal(o)
    }

    /// Go to Offset: selects the byte and centers its row when it is off screen.
    public mutating func goTo(_ offset: Int64) {
        guard length > 0 else { return }
        let o = min(max(0, offset), length - 1)
        anchor = o
        head = o
        let row = o / 16
        if row < topRow || row >= topRow + Int64(visibleRows) { scroll(toRow: row - Int64(visibleRows) / 2) }
    }

    private mutating func reveal(_ o: Int64) {
        let row = o / 16
        if row < topRow { topRow = row } else if row >= topRow + Int64(visibleRows) { scroll(toRow: row - Int64(visibleRows) + 1) }
    }

    /// The selected bytes, nil with no selection.
    public var selection: Range<Int64>? {
        guard let a = anchor, let h = head else { return nil }
        return min(a, h)..<(max(a, h) + 1)
    }

    public mutating func selectAll() {
        guard length > 0 else { return }
        anchor = 0
        head = length - 1
    }

    /// The caret moved by `delta` bytes (±1, ±16, a page).
    public mutating func move(by delta: Int64, extending: Bool) {
        guard length > 0 else { return }
        select((head ?? topRow * 16) + delta, extending: extending)
    }

    /// Selects the bytes `range` (a find match) and brings its start into
    /// view, centered when it was off screen.
    public mutating func select(_ range: Range<Int64>) {
        guard length > 0, !range.isEmpty else { return }
        let lo = min(max(0, range.lowerBound), length - 1)
        let hi = min(max(lo, range.upperBound - 1), length - 1)
        anchor = lo
        head = hi
        let row = lo / 16
        if row < topRow || row >= topRow + Int64(visibleRows) { scroll(toRow: row - Int64(visibleRows) / 2) }
    }

    /// The file changed length (reopened): the same view, clamped.
    public mutating func setLength(_ n: Int64) {
        length = n
        topRow = min(topRow, maxTopRow)
        if n == 0 { anchor = nil; head = nil; return }
        anchor = anchor.map { min($0, n - 1) }
        head = head.map { min($0, n - 1) }
    }
}
