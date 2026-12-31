import Foundation

/// The shapes in a 3MF file: meshes, repeated and nested parts with their
/// placement, parts kept in other files of the package (as Bambu Studio and
/// OrcaSlicer save them), plain colors, and the filament color those two
/// slicers give each part. Not read: textures, painted colors, slices,
/// lattices and slicers' other settings.
enum ThreeMFReader {
    static func read(_ data: Data, limits: ModelLimits, isCancelled: () -> Bool = { false }) throws -> ModelMesh {
        var z = OfficeLimits.standard
        z.maxFileBytes = limits.maxFileBytes
        z.maxPartBytes = limits.maxPartBytes
        z.maxInflatedBytes = limits.maxInflatedBytes
        z.maxDeclaredTotalBytes = max(limits.maxInflatedBytes * 2, z.maxDeclaredTotalBytes)
        do {
            let zip = try ZipArchive(data: data, limits: z)
            try zip.checkLimits()
            return try withoutActuallyEscaping(isCancelled) { try Package(zip: zip, limits: limits, isCancelled: $0).mesh() }
        } catch let e as OfficeLimitError {
            if case .tooLarge = e { throw ModelError.tooLarge }
            throw ModelError.damaged
        } catch is ZipArchive.ZipError { throw ModelError.damaged }
    }

    struct Component {
        var object: Int
        /// The part it is in; nil for the same one.
        var path: String?
        var transform: Transform
    }

    struct Object {
        var isOther = false
        var color: UInt32 = 0
        var positions: [Float] = []
        var indices: [UInt32] = []
        /// One for each triangle once any has its own color; 0: the object's.
        var colors: [UInt32] = []
        var components: [Component] = []
        var missing = 0
    }

    struct Part {
        var unit = "millimeter"
        var objects: [Int: Object] = [:]
        var items: [Component] = []
    }

    /// 3MF's 4×3 matrix, row vectors: p′ = p · M.
    struct Transform {
        var x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1), t = SIMD3<Float>(0, 0, 0)

        init() {}
        init?(_ v: [Float]) {
            guard v.count == 12, v.allSatisfy(ModelMesh.usable) else { return nil }
            x = SIMD3(v[0], v[1], v[2]); y = SIMD3(v[3], v[4], v[5]); z = SIMD3(v[6], v[7], v[8]); t = SIMD3(v[9], v[10], v[11])
        }

        func direction(_ p: SIMD3<Float>) -> SIMD3<Float> { x * p.x + y * p.y + z * p.z }
        func point(_ p: SIMD3<Float>) -> SIMD3<Float> { direction(p) + t }
        /// This one first, then `outer`.
        func then(_ outer: Transform) -> Transform {
            var r = Transform()
            r.x = outer.direction(x); r.y = outer.direction(y); r.z = outer.direction(z); r.t = outer.point(t)
            return r
        }
    }

    private final class Package {
        let zip: ZipArchive
        let limits: ModelLimits
        let isCancelled: () -> Bool
        /// By lowercase name with no leading slash (part names ignore case).
        let names: [String: ZipArchive.Entry]
        var parts: [String: Part] = [:]
        var parsedTriangles = 0

        var positions: [Float] = []
        var indices: [UInt32] = []
        var colors: [UInt32] = []
        var missing = 0
        var instances = 0
        /// The root model's name, and the slicer's colors for its objects.
        var main = ""
        var slicer = SlicerColors()

        init(zip: ZipArchive, limits: ModelLimits, isCancelled: @escaping () -> Bool) {
            self.zip = zip
            self.limits = limits
            self.isCancelled = isCancelled
            names = Dictionary(zip.entries.map { (Self.key($0.name), $0) }, uniquingKeysWith: { a, _ in a })
        }

        static func key(_ s: String) -> String { String(s.drop { $0 == "/" }).lowercased() }

        func rootName() throws -> String {
            if let e = names["_rels/.rels"], let xml = try? zip.contents(of: e), (try? SafeXML.screen(xml)) != nil {
                var target: String?
                try? XMLTags.each(xml) { tag in
                    guard !tag.isEnd, tag.isNamed("relationship"), target == nil else { return }
                    var type = "", to = ""
                    tag.attributes { name, value in
                        if tag.matches(name, "type") { type = tag.string(value) } else if tag.matches(name, "target") { to = tag.string(value) }
                    }
                    if type.hasSuffix("/3dmodel") { target = Self.key(to) }
                }
                if let target, names[target] != nil { return target }
            }
            if names["3d/3dmodel.model"] != nil { return "3d/3dmodel.model" }
            guard let any = names.keys.filter({ $0.hasSuffix(".model") }).min() else { throw ModelError.damaged }
            return any
        }

        func part(_ name: String) throws -> Part? {
            if let p = parts[name] { return p }
            guard let e = names[name] else { return nil }
            let xml = try zip.contents(of: e)
            if isCancelled() { throw ModelError.cancelled }
            let p = try ThreeMFReader.part(xml, budget: limits.maxTriangles - parsedTriangles, limits: limits, isCancelled: isCancelled)
            parsedTriangles += p.objects.values.reduce(0) { $0 + $1.indices.count / 3 }
            parts[name] = p
            return p
        }

        /// A slicer's settings file; nil when there is none to use. Only
        /// colors come from it, so a bad one never stops the model.
        func setting(_ name: String) -> Data? {
            guard let e = names[name], e.size <= SlicerColors.maxBytes else { return nil }
            return try? zip.contents(of: e)
        }

        func mesh() throws -> ModelMesh {
            let root = try rootName()
            guard let model = try part(root) else { throw ModelError.damaged }
            main = root
            slicer = SlicerColors(objects: setting("metadata/model_settings.config"), project: setting("metadata/project_settings.config"))
            // No build section: every object that isn't a piece of another.
            var items = model.items
            if items.isEmpty {
                let pieces = Set(model.objects.values.flatMap { $0.components.filter { $0.path == nil }.map(\.object) })
                items = model.objects.keys.filter { !pieces.contains($0) }.sorted().map { Component(object: $0, path: nil, transform: Transform()) }
            }
            for others in [false, true] where indices.isEmpty {
                // Slicers keep modifier volumes as "other": shown only if there is nothing else.
                instances = 0
                missing = 0
                for i in items { try add(i, in: root, under: Transform(), filament: 0, others: others, depth: 0) }
            }
            let units = ["micron": "µm", "millimeter": "mm", "centimeter": "cm", "inch": "in", "foot": "ft", "meter": "m"]
            let groups = group()
            return try ModelMesh(positions: positions, indices: indices, groups: groups, unit: units[model.unit] ?? "mm", missingTriangles: missing)
        }

        /// `filament`: the slicer's color for the part this is in; 0: none.
        func add(_ c: Component, in part: String, under outer: Transform, filament: UInt32, others: Bool, depth: Int) throws {
            instances += 1
            // Parts that contain each other, or doubling at every level.
            guard depth <= limits.maxComponentDepth, instances <= limits.maxInstances else { throw ModelError.tooLarge }
            if isCancelled() { throw ModelError.cancelled }
            let name = c.path.map(Self.key) ?? part
            guard let object = try self.part(name)?.objects[c.object] else { missing += 1; return }
            guard others || !object.isOther else { return }
            let m = c.transform.then(outer)
            // The slicer's settings number the build's objects, and the pieces of each.
            let filament = depth == 0 && name == main ? slicer.color(of: c.object) : filament
            for inner in object.components {
                let own = depth == 0 && name == main ? slicer.color(of: inner.object, in: c.object) : nil
                try add(inner, in: name, under: m, filament: own ?? filament, others: others, depth: depth + 1)
            }
            missing += object.missing
            guard !object.indices.isEmpty else { return }
            guard (indices.count + object.indices.count) / 3 <= limits.maxTriangles else {
                throw ModelError.tooManyTriangles(limit: limits.maxTriangles)
            }
            // The points too, as in one part: at most three for each triangle allowed.
            guard (positions.count + object.positions.count) / 9 <= limits.maxTriangles else {
                throw ModelError.tooManyTriangles(limit: limits.maxTriangles)
            }
            let base = UInt32(positions.count / 3)
            positions.reserveCapacity(positions.count + object.positions.count)
            var fits = true
            for v in stride(from: 0, to: object.positions.count, by: 3) {
                let p = m.point(SIMD3(object.positions[v], object.positions[v + 1], object.positions[v + 2]))
                fits = fits && ModelMesh.usable(p.x) && ModelMesh.usable(p.y) && ModelMesh.usable(p.z)
                positions.append(p.x); positions.append(p.y); positions.append(p.z)
            }
            guard fits else { positions.removeLast(object.positions.count); missing += object.indices.count / 3; return }
            indices.append(contentsOf: object.indices.lazy.map { $0 + base })
            let plain = object.color == 0 ? filament : object.color // the file's own color first
            if object.colors.isEmpty {
                colors.append(contentsOf: repeatElement(plain, count: object.indices.count / 3))
            } else {
                colors.append(contentsOf: object.colors.lazy.map { $0 == 0 ? plain : $0 })
            }
        }

        /// Puts each color's triangles together, one draw for each. Past 256
        /// colors (a painted scan) the rest get the viewer's own.
        func group() -> [ModelMesh.Group] {
            var counts: [UInt32: Int] = [:]
            for c in colors { counts[c, default: 0] += 1 }
            guard !counts.isEmpty else { return [] }
            let kept = counts.keys.filter { $0 != 0 }.sorted { (counts[$0]!, $1) > (counts[$1]!, $0) }.prefix(256)
            let slot = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($1, $0 + 1) })
            var sizes = [Int](repeating: 0, count: kept.count + 1)
            for (c, n) in counts { sizes[slot[c] ?? 0] += n * 3 }
            var starts = [Int](repeating: 0, count: sizes.count)
            for i in 1..<max(sizes.count, 1) { starts[i] = starts[i - 1] + sizes[i - 1] }
            if sizes.count > 1, !(sizes[0] == 0 && sizes.count == 2) {
                var next = starts
                var sorted = [UInt32](repeating: 0, count: indices.count)
                for t in 0..<colors.count {
                    let s = slot[colors[t]] ?? 0
                    for k in 0..<3 { sorted[next[s] + k] = indices[t * 3 + k] }
                    next[s] += 3
                }
                indices = sorted
            }
            return (0..<sizes.count).filter { sizes[$0] > 0 }.map { i in
                let c = i == 0 ? 0 : kept[i - 1]
                let rgb = SIMD3(Float(c >> 24 & 255), Float(c >> 16 & 255), Float(c >> 8 & 255)) / 255
                return ModelMesh.Group(color: i == 0 ? nil : rgb, start: starts[i], count: sizes[i])
            }
        }
    }

    /// Which filament Bambu Studio and OrcaSlicer print each object, or each
    /// piece of one, in (`model_settings.config`), and the filaments' colors
    /// (`project_settings.config`). They keep both out of the 3MF model.
    struct SlicerColors {
        static let maxBytes = 4 << 20
        private struct Piece: Hashable { var object: Int, part: Int? }
        /// From 1; an object with none of its own uses the first.
        private var filaments: [Piece: Int] = [:]
        private var colors: [UInt32] = []

        init() {}

        init(objects: Data?, project: Data?) {
            guard let objects, let project,
                  let settings = try? JSONSerialization.jsonObject(with: project) as? [String: Any],
                  let names = settings["filament_colour"] as? [Any], (try? SafeXML.screen(objects)) != nil else { return }
            var found: [Piece: Int] = [:]
            var object: Int?, part: Int?
            let whole: Void? = try? XMLTags.each(objects) { tag in
                if tag.isNamed("object") || tag.isNamed("part") {
                    let isPart = tag.isNamed("part")
                    var id: Int?
                    if !tag.isEnd, !tag.isEmpty { tag.attributes { n, v in if tag.matches(n, "id") { id = tag.integer(v) } } }
                    part = isPart ? id : nil
                    if !isPart {
                        object = id
                        if let id { found[Piece(object: id, part: nil)] = 1 }
                    }
                } else if !tag.isEnd, tag.isNamed("metadata"), let object {
                    var key = "", value: Int?
                    tag.attributes { n, v in
                        if tag.matches(n, "key") { key = tag.string(v) } else if tag.matches(n, "value") { value = tag.integer(v) }
                    }
                    // 0: as the object has it.
                    if key == "extruder", let value, value > 0 { found[Piece(object: object, part: part)] = value }
                }
            }
            guard whole != nil else { return }
            filaments = found
            colors = names.map { ($0 as? String).map(ThreeMFReader.color) ?? 0 }
        }

        /// 0: not known. With `object`, `id` is a piece of it: nil unless it has its own.
        func color(of id: Int) -> UInt32 { filaments[Piece(object: id, part: nil)].map(color(filament:)) ?? 0 }
        func color(of id: Int, in object: Int) -> UInt32? { filaments[Piece(object: object, part: id)].map(color(filament:)) }
        private func color(filament n: Int) -> UInt32 { n <= colors.count ? colors[n - 1] : 0 }
    }

    /// One `.model` part.
    static func part(_ xml: Data, budget: Int, limits: ModelLimits, isCancelled: () -> Bool = { false }) throws -> Part {
        try SafeXML.screen(xml)
        var part = Part()
        var palettes: [Int: [UInt32]] = [:]
        var palette: Int?
        var id: Int?
        var object = Object()
        /// The object's (then each triangle's) property group and index.
        var group: Int?, groupIndex = 0
        var triangles = 0, tags = 0
        var sawModel = false
        // A vertex we can't use still takes its number.
        var bad: Set<UInt32> = []

        func color(_ g: Int?, _ i: Int) -> UInt32 {
            guard let g, let p = palettes[g], p.indices.contains(i) else { return 0 }
            return p[i]
        }

        try XMLTags.each(xml) { tag in
            tags += 1
            if tags & 0xFFFF == 0, isCancelled() { throw ModelError.cancelled }
            if tag.isEnd {
                if tag.isNamed("object") {
                    if let id { part.objects[id] = object }
                    id = nil
                } else if tag.isNamed("basematerials") || tag.isNamed("colorgroup") { palette = nil }
                return
            }
            if tag.isNamed("vertex") {
                guard id != nil else { return }
                var x = Float.nan, y = Float.nan, z = Float.nan
                tag.attributes { n, v in
                    guard n.count == 1 else { return }
                    switch tag.bytes[n.lowerBound] {
                    case 0x78: x = tag.number(v) ?? .nan
                    case 0x79: y = tag.number(v) ?? .nan
                    case 0x7A: z = tag.number(v) ?? .nan
                    default: break
                    }
                }
                if !(ModelMesh.usable(x) && ModelMesh.usable(y) && ModelMesh.usable(z)) {
                    bad.insert(UInt32(object.positions.count / 3))
                    x = 0; y = 0; z = 0
                }
                object.positions.append(x); object.positions.append(y); object.positions.append(z)
                // Triangles are limited below; vertices no triangle uses must be too.
                guard object.positions.count / 9 <= limits.maxTriangles else { throw ModelError.tooManyTriangles(limit: limits.maxTriangles) }
            } else if tag.isNamed("triangle") {
                guard id != nil else { return }
                var a = -1, b = -1, c = -1, p1: Int?, pid: Int?
                tag.attributes { n, v in
                    if n.count == 2, tag.bytes[n.lowerBound] == 0x76 { // v1 v2 v3
                        switch tag.bytes[n.lowerBound + 1] {
                        case 0x31: a = tag.integer(v) ?? -1
                        case 0x32: b = tag.integer(v) ?? -1
                        case 0x33: c = tag.integer(v) ?? -1
                        default: break
                        }
                    } else if tag.matches(n, "p1") { p1 = tag.integer(v) } else if tag.matches(n, "pid") { pid = tag.integer(v) }
                }
                let count = object.positions.count / 3
                guard a >= 0, b >= 0, c >= 0, a < count, b < count, c < count,
                      bad.isEmpty || !(bad.contains(UInt32(a)) || bad.contains(UInt32(b)) || bad.contains(UInt32(c))) else {
                    object.missing += 1
                    return
                }
                triangles += 1
                guard triangles <= budget else { throw ModelError.tooManyTriangles(limit: limits.maxTriangles) }
                object.indices.append(UInt32(a)); object.indices.append(UInt32(b)); object.indices.append(UInt32(c))
                let own = p1 == nil && pid == nil ? 0 : color(pid ?? group, p1 ?? groupIndex)
                if own != 0, object.colors.isEmpty { object.colors = [UInt32](repeating: 0, count: object.indices.count / 3 - 1) }
                if own != 0 || !object.colors.isEmpty { object.colors.append(own) }
            } else if tag.isNamed("object") {
                object = Object()
                bad = []
                group = nil
                groupIndex = 0
                var n: Int?
                tag.attributes { name, v in
                    if tag.matches(name, "id") { n = tag.integer(v) }
                    else if tag.matches(name, "type") { object.isOther = tag.string(v) == "other" }
                    else if tag.matches(name, "pid") { group = tag.integer(v) }
                    else if tag.matches(name, "pindex") { groupIndex = tag.integer(v) ?? 0 }
                }
                object.color = color(group, groupIndex)
                id = tag.isEmpty ? nil : n
            } else if tag.isNamed("component") || tag.isNamed("item") {
                let inObject = tag.isNamed("component")
                guard inObject == (id != nil) else { return }
                var c = Component(object: -1, path: nil, transform: Transform())
                var ok = true
                tag.attributes { name, v in
                    if tag.matches(name, "objectid") { c.object = tag.integer(v) ?? -1 }
                    else if tag.matches(tag.local(name), "path") { c.path = tag.string(v) }
                    else if tag.matches(name, "transform") {
                        if let t = Transform(tag.numbers(v)) { c.transform = t } else { ok = false }
                    }
                }
                guard ok else { throw ModelError.damaged } // in the wrong place is worse than not shown
                if inObject { object.components.append(c) } else { part.items.append(c) }
                guard part.items.count <= limits.maxInstances, object.components.count <= limits.maxInstances else { throw ModelError.tooLarge }
            } else if tag.isNamed("basematerials") || tag.isNamed("colorgroup") {
                tag.attributes { name, v in if tag.matches(name, "id") { palette = tag.integer(v) } }
                if let palette { palettes[palette] = [] }
            } else if tag.isNamed("base") || tag.isNamed("color") {
                guard let palette else { return }
                var c: UInt32 = 0
                tag.attributes { name, v in
                    if tag.matches(name, "displaycolor") || tag.matches(name, "color") { c = ThreeMFReader.color(tag.string(v)) }
                }
                palettes[palette]?.append(c)
            } else if tag.isNamed("model") {
                sawModel = true
                tag.attributes { name, v in if tag.matches(name, "unit") { part.unit = tag.string(v).lowercased() } }
            }
        }
        guard sawModel else { throw ModelError.damaged }
        return part
    }

    /// `#RRGGBB` or `#RRGGBBAA` as 0xRRGGBBFF; 0 when it is neither.
    static func color(_ s: String) -> UInt32 {
        guard s.hasPrefix("#"), s.utf8.count == 7 || s.utf8.count == 9, let v = UInt32(s.dropFirst().prefix(6), radix: 16) else { return 0 }
        return v << 8 | 255
    }
}

/// A walk over the tags of an XML part: names and attributes, no text. A
/// model has millions of `<vertex>` and `<triangle>` tags, and XMLParser
/// makes a dictionary of strings for each. Run `SafeXML.screen` first; no
/// entity is ever expanded but the five built in.
struct XMLTags {
    let bytes: UnsafeBufferPointer<UInt8>
    private let scan: ByteScanner
    private(set) var isEnd = false
    /// `<name/>`: no end tag follows.
    private(set) var isEmpty = false
    private var name = 0..<0
    private var body = 0..<0

    /// Throws `ModelError.damaged` when the XML stops in the middle.
    static func each(_ xml: Data, _ visit: (XMLTags) throws -> Void) throws {
        try xml.withUnsafeBytes { raw in try each(raw.bindMemory(to: UInt8.self), visit) }
    }

    private static func each(_ b: UnsafeBufferPointer<UInt8>, _ visit: (XMLTags) throws -> Void) throws {
        var tag = XMLTags(bytes: b, scan: ByteScanner(b))
        let n = b.count
        var i = 0, depth = 0
        func skip(past end: StaticString, from: Int) throws -> Int {
            let k = end.utf8CodeUnitCount
            var j = from
            while j + k <= n {
                if (0..<k).allSatisfy({ b[j + $0] == end.utf8Start[$0] }) { return j + k }
                j += 1
            }
            throw ModelError.damaged
        }
        func has(_ s: StaticString, at p: Int) -> Bool {
            p + s.utf8CodeUnitCount <= n && (0..<s.utf8CodeUnitCount).allSatisfy { b[p + $0] == s.utf8Start[$0] }
        }
        while i < n {
            guard b[i] == 0x3C else { i += 1; continue }
            i += 1
            guard i < n else { throw ModelError.damaged }
            if b[i] == 0x3F { i = try skip(past: "?>", from: i); continue }
            if b[i] == 0x21 {
                if has("!--", at: i) { i = try skip(past: "-->", from: i + 3) }
                else if has("![CDATA[", at: i) { i = try skip(past: "]]>", from: i + 8) }
                else { throw ModelError.damaged }
                continue
            }
            tag.isEnd = b[i] == 0x2F
            if tag.isEnd { i += 1 }
            let start = i
            while i < n, b[i] != 0x3E, b[i] != 0x2F, !ByteScanner.isSpace(b[i]) { i += 1 }
            tag.name = start..<i
            var quote: UInt8 = 0
            while i < n, quote != 0 || b[i] != 0x3E { // a ">" may be inside quotes
                if quote != 0 { if b[i] == quote { quote = 0 } } else if b[i] == 0x22 || b[i] == 0x27 { quote = b[i] }
                i += 1
            }
            guard i < n else { throw ModelError.damaged }
            tag.isEmpty = !tag.isEnd && b[i - 1] == 0x2F
            tag.body = tag.name.upperBound..<max(tag.name.upperBound, tag.isEmpty ? i - 1 : i)
            i += 1
            if tag.isEnd { depth -= 1 } else if !tag.isEmpty { depth += 1 }
            guard depth >= 0 else { throw ModelError.damaged }
            try visit(tag)
        }
        guard depth == 0 else { throw ModelError.damaged }
    }

    private init(bytes: UnsafeBufferPointer<UInt8>, scan: ByteScanner) { self.bytes = bytes; self.scan = scan }

    /// The name after any `m:` prefix.
    func local(_ r: Range<Int>) -> Range<Int> {
        for i in r where bytes[i] == 0x3A { return (i + 1)..<r.upperBound }
        return r
    }

    @inline(__always) func isNamed(_ s: StaticString) -> Bool { scan.matches(name, s) || scan.matches(local(name), s) }
    @inline(__always) func matches(_ r: Range<Int>, _ s: StaticString) -> Bool { scan.matches(r, s) }
    func number(_ r: Range<Int>) -> Float? { scan.number(r) }

    func integer(_ r: Range<Int>) -> Int? {
        guard !r.isEmpty, r.count <= 10 else { return nil }
        var v = 0
        for i in r {
            guard bytes[i] >= 0x30, bytes[i] <= 0x39 else { return nil }
            v = v * 10 + Int(bytes[i] - 0x30)
        }
        return v <= Int(UInt32.max) ? v : nil
    }

    func numbers(_ r: Range<Int>) -> [Float] {
        var s = ByteScanner(UnsafeBufferPointer(rebasing: bytes[r]))
        var out: [Float] = []
        while out.count < 13, let w = s.word() { out.append(s.number(w) ?? .nan) }
        return out
    }

    func string(_ r: Range<Int>) -> String {
        let s = String(decoding: bytes[r], as: UTF8.self)
        guard s.contains("&") else { return s }
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    @inline(__always) func attributes(_ visit: (_ name: Range<Int>, _ value: Range<Int>) -> Void) {
        var i = body.lowerBound
        let end = body.upperBound
        while true {
            while i < end, ByteScanner.isSpace(bytes[i]) { i += 1 }
            let start = i
            while i < end, bytes[i] != 0x3D, !ByteScanner.isSpace(bytes[i]) { i += 1 }
            let name = start..<i
            while i < end, ByteScanner.isSpace(bytes[i]) { i += 1 }
            guard i < end, bytes[i] == 0x3D else { return }
            i += 1
            while i < end, ByteScanner.isSpace(bytes[i]) { i += 1 }
            guard i < end, bytes[i] == 0x22 || bytes[i] == 0x27 else { return }
            let quote = bytes[i]
            i += 1
            let from = i
            while i < end, bytes[i] != quote { i += 1 }
            guard i < end else { return }
            visit(name, from..<i)
            i += 1
        }
    }
}
