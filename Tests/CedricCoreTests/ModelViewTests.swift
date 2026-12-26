import Foundation
import simd
import Testing
@testable import CedricCore

/// STL and 3MF: which files are models, what is read from them, and that a
/// damaged or hostile one ends in an error, never a crash.
@Suite struct ModelViewTests {
    typealias V = SIMD3<Float>

    // MARK: Files

    /// A box from the origin, as 12 triangles.
    static func box(_ x: Float, _ y: Float, _ z: Float) -> (vertices: [V], triangles: [[Int]]) {
        let v = (0..<8).map { V($0 & 1 == 0 ? 0 : x, $0 & 2 == 0 ? 0 : y, $0 & 4 == 0 ? 0 : z) }
        let quads = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return (v, quads.flatMap { [[$0[0], $0[1], $0[2]], [$0[0], $0[2], $0[3]]] })
    }

    static func binarySTL(_ m: (vertices: [V], triangles: [[Int]]), header: String = "made by a test", declared: Int? = nil) -> Data {
        var d = Data(header.utf8.prefix(80))
        d.append(Data(repeating: 0, count: 80 - d.count))
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(UInt32(declared ?? m.triangles.count).littleEndian)
        for t in m.triangles {
            for _ in 0..<3 { put(Float(0)) }
            for i in t { put(m.vertices[i].x); put(m.vertices[i].y); put(m.vertices[i].z) }
            put(UInt16(0))
        }
        return d
    }

    static func textSTL(_ m: (vertices: [V], triangles: [[Int]]), name: String = "box") -> String {
        "solid \(name)\n" + m.triangles.map { t in
            "  facet normal 0 0 0\n    outer loop\n" + t.map { "      vertex \(m.vertices[$0].x) \(m.vertices[$0].y) \(m.vertices[$0].z)\n" }.joined()
                + "    endloop\n  endfacet\n"
        }.joined() + "endsolid \(name)\n"
    }

    static func meshXML(_ m: (vertices: [V], triangles: [[Int]]), attributes: (Int) -> String = { _ in "" }) -> String {
        "<mesh><vertices>" + m.vertices.map { "<vertex x=\"\($0.x)\" y=\"\($0.y)\" z=\"\($0.z)\"/>" }.joined() + "</vertices><triangles>"
            + m.triangles.enumerated().map { "<triangle v1=\"\($1[0])\" v2=\"\($1[1])\" v3=\"\($1[2])\"\(attributes($0))/>" }.joined()
            + "</triangles></mesh>"
    }

    static func modelXML(_ resources: String, build: String, unit: String = "millimeter") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="\(unit)" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" \
        xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02" xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
        <!-- a > in a comment --><metadata name="Title">a &lt;box&gt;</metadata>
        <resources>\(resources)</resources><build>\(build)</build></model>
        """
    }

    static let rels = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" \
    Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
    """

    /// A zip of stored entries, made here so it works on iOS too.
    static func zip(_ files: [(String, String)]) -> Data {
        func crc(_ d: Data) -> UInt32 {
            var c: UInt32 = 0xFFFF_FFFF
            for b in d {
                c ^= UInt32(b)
                for _ in 0..<8 {
                    let low = c & 1
                    c >>= 1
                    if low == 1 { c ^= 0xEDB8_8320 }
                }
            }
            return ~c
        }
        var out = Data(), directory = Data()
        func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        for (name, text) in files {
            let body = Data(text.utf8), n = Data(name.utf8), at = out.count
            // One append at a time: older compilers give up on a long chain of +.
            var common = Data()
            for (value, bytes) in [(20, 2), (0, 2), (0, 2), (0, 4), (Int(crc(body)), 4), (body.count, 4), (body.count, 4), (n.count, 2), (0, 2)] as [(Int, Int)] {
                common.append(contentsOf: le(value, bytes))
            }
            out.append(contentsOf: le(0x0403_4B50, 4))
            for part in [common, n, body] { out.append(part) }
            directory.append(contentsOf: le(0x0201_4B50, 4))
            directory.append(contentsOf: le(20, 2))
            directory.append(common)
            for (value, bytes) in [(0, 2), (0, 2), (0, 2), (0, 4), (at, 4)] as [(Int, Int)] {
                directory.append(contentsOf: le(value, bytes))
            }
            directory.append(n)
        }
        let start = out.count
        out += directory
        for (value, bytes) in [(0x0605_4B50, 4), (0, 4), (files.count, 2), (files.count, 2), (directory.count, 4), (start, 4), (0, 2)] as [(Int, Int)] {
            out.append(contentsOf: le(value, bytes))
        }
        return out
    }

    static func threeMF(_ resources: String, build: String, unit: String = "millimeter", others: [(String, String)] = []) -> Data {
        zip([("_rels/.rels", rels), ("3D/3dmodel.model", modelXML(resources, build: build, unit: unit))] + others)
    }

    static let limits = ModelLimits(maxFileBytes: 1 << 24, maxTriangles: 1000, maxPartBytes: 1 << 22, maxInflatedBytes: 1 << 23)

    static func with<T>(_ data: Data, named name: String, _ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return try body(url)
    }

    static func read(_ d: Data) throws -> ModelMesh { try ThreeMFReader.read(d, limits: limits) }

    // MARK: Which files

    @Test func modelsOpenInTheModelViewer() throws {
        let b = Self.box(1, 2, 3)
        let cases: [(String, Data, DocumentKind, Bool)] = [
            ("a.stl", Self.binarySTL(b), .model, false),
            ("A.STL", Self.binarySTL(b), .model, false),
            // Many programs start a binary file's header with "solid".
            ("solid.stl", Self.binarySTL(b, header: "solid facet x"), .model, false),
            ("cut.stl", Self.binarySTL(b).dropLast(60), .model, false),
            ("text.stl", Data(Self.textSTL(b).utf8), .model, true),
            ("a.3mf", Self.threeMF("", build: ""), .model, false),
            ("broken.3mf", Data("not a zip".utf8), .model, false),
            // The same bytes under a text name stay text.
            ("text.txt", Data(Self.textSTL(b).utf8), .text, false),
            // Other things named .stl: text, subtitles, a certificate trust list.
            ("notes.stl", Data("solid advice for the week\n".utf8), .text, false),
            ("empty.stl", Data(), .text, false),
            ("subtitles.stl", Data(("850STL25.01" + String(repeating: " ", count: 2000)).utf8), .text, false),
        ]
        for (name, data, kind, asText) in cases {
            try Self.with(data, named: name) { url in
                #expect(DocumentKind.detect(url: url) == kind, "\(name)")
                let plan = ViewerPlan.plan(url: url)
                #expect(plan.primary == (kind == .model ? .model : .editor), "\(name)")
                #expect(plan.canOpenAsText == asText, "\(name)")
            }
        }
        let der = Data([0x30, 0x82, 0x10, 0]) + Data(repeating: 1, count: 76) + Data([9, 0, 0, 0]) + Data(repeating: 0, count: 4000)
        try Self.with(der, named: "authroot.stl") { #expect(DocumentKind.detect(url: $0) != .model) }
    }

    /// A 3MF is a zip, so only its name keeps it out of the zip list.
    @Test func a3MFOpensIn3DAndTheSameBytesNamedZipAreListed() throws {
        let bytes = Self.threeMF("", build: "")
        #expect(OfficeFormat.isZip(Array(bytes.prefix(8))))
        try Self.with(bytes, named: "part.3MF") { #expect(ViewerPlan.plan(url: $0).primary == .model) }
        try Self.with(bytes, named: "part.zip") { #expect(ViewerPlan.plan(url: $0).primary == .archive) }
    }

    /// iOS names a second copy of a type it doesn't know "a.3mf 2".
    @Test func a3MFUnderAnotherNameIsToldByWhatIsInIt() throws {
        for name in ["stand.3mf 2", "stand"] {
            try Self.with(Self.threeMF("", build: ""), named: name) { url in
                #expect(DocumentKind.detect(url: url) == .model, "\(name)")
                #expect(ViewerPlan.plan(url: url).primary == .model, "\(name)")
                #expect(ModelFormat.forModel(url: url) == .threeMF, "\(name)")
            }
        }
        try Self.with(Self.zip([("notes.txt", "hello")]), named: "notes.3mf 2") { url in
            #expect(DocumentKind.detect(url: url) == .archive)
        }
    }

    @Test func aModelTabIsAViewerAndSurvivesTheSession() throws {
        let tab = SessionTab(path: "/a.stl", model: OfficeTabState())
        #expect(tab.isViewer)
        let back = try JSONDecoder().decode(SessionTab.self, from: try JSONEncoder().encode(tab))
        #expect(back.model != nil)
    }

    // MARK: STL

    @Test func binaryAndTextSTLGiveTheSameModel() throws {
        let b = Self.box(20, 30.5, 5)
        let binary = try STLReader.binary(Self.binarySTL(b), limits: Self.limits)
        let text = try STLReader.text(Data(Self.textSTL(b, name: "vertex facet 1 2 3").utf8), limits: Self.limits)
        #expect(binary == text)
        #expect(binary.triangleCount == 12)
        #expect(binary.low == V(0, 0, 0) && binary.high == V(20, 30.5, 5))
        #expect(binary.unit == nil && binary.missingTriangles == 0)
        #expect(ModelText.size(binary) == "20 × \(30.5.formatted()) × 5")
    }

    @Test func textSTLTakesUppercaseCRLFAndExponents() throws {
        let s = "SOLID\r\nFACET NORMAL 0 0 1\r\nOUTER LOOP\r\nVERTEX -1.5e1 +2.5E-1 0\r\nVERTEX 1e0 .5 0\r\nVERTEX 1. 2 0\r\nENDLOOP\r\nENDFACET\r\nENDSOLID"
        let m = try STLReader.text(Data(s.utf8), limits: Self.limits)
        #expect(m.positions == [-15, 0.25, 0, 1, 0.5, 0, 1, 2, 0])
    }

    @Test func numbersMatchTheStandardLibrary() {
        for s in ["0", "-0", "3.14159265", "1e-7", "123456789.125", "-2.5E+3", "1e30", "0.000000000000000000001", "99999999999999999999999", "1e-60", "7."] {
            var bytes = Array(s.utf8)
            let v = bytes.withUnsafeMutableBufferPointer { ByteScanner(UnsafeBufferPointer($0)).number(0..<$0.count) }
            #expect(v == Float(Double(s.hasSuffix(".") ? s + "0" : s)!), "\(s)")
        }
        for s in ["", "-", ".", "e5", "1e", "1x", "nan", "inf", "1,5", "1 2"] {
            let v = Array(s.utf8).withUnsafeBufferPointer { ByteScanner($0).number(0..<$0.count) }
            #expect(v == nil, "\(s)")
        }
    }

    @Test func aCutOffSTLShowsWhatIsThereAndSaysSo() throws {
        let b = Self.box(1, 1, 1)
        let m = try STLReader.binary(Self.binarySTL(b).dropLast(60), limits: Self.limits)
        #expect(m.triangleCount == 10 && m.missingTriangles == 2)
        #expect(ModelText.missing(m) != nil)
        let text = Self.textSTL(b)
        let cut = try STLReader.text(Data(text[..<text.range(of: "vertex", options: .backwards)!.lowerBound].utf8), limits: Self.limits)
        #expect(cut.triangleCount == 11 && cut.missingTriangles == 1)
    }

    @Test func unusableCornersAreLeftOut() throws {
        var b = Self.box(1, 1, 1)
        b.vertices[7] = V(.nan, 1, 1)
        let m = try STLReader.binary(Self.binarySTL(b), limits: Self.limits)
        #expect(m.triangleCount + m.missingTriangles == 12 && m.missingTriangles > 0)
        let finite = m.positions.allSatisfy { $0.isFinite }
        #expect(finite)
        b.vertices = b.vertices.map { _ in V(.infinity, 0, 0) }
        #expect(throws: ModelError.empty) { try STLReader.binary(Self.binarySTL(b), limits: Self.limits) }
    }

    @Test func limitsAndCancelStopAnSTL() throws {
        let b = Self.box(1, 1, 1)
        var small = Self.limits
        small.maxTriangles = 11
        #expect(throws: ModelError.tooManyTriangles(limit: 11)) { try STLReader.binary(Self.binarySTL(b), limits: small) }
        #expect(throws: ModelError.tooManyTriangles(limit: 11)) { try STLReader.text(Data(Self.textSTL(b).utf8), limits: small) }
        // A count that lies doesn't reserve memory for it.
        let lie = try STLReader.binary(Self.binarySTL(b, declared: 0xFFFF_FFFF), limits: Self.limits)
        #expect(lie.triangleCount == 12)
        #expect(throws: ModelError.cancelled) { try STLReader.binary(Self.binarySTL(b), limits: Self.limits, isCancelled: { true }) }
        small.maxFileBytes = 100
        _ = try Self.with(Self.binarySTL(b), named: "a.stl") { url in
            #expect(throws: ModelError.tooLarge) { try ModelMesh.load(url: url, format: .stlBinary, limits: small) }
        }
    }

    // MARK: 3MF

    @Test func a3MFKeepsItsUnitAndPlacesEachItem() throws {
        let mesh = Self.meshXML(Self.box(1, 2, 3))
        let d = Self.threeMF("<object id=\"4\" type=\"model\">\(mesh)</object>",
                             build: "<item objectid=\"4\"/><item objectid=\"4\" transform=\"0 1 0 -1 0 0 0 0 1 10 0 0\"/>", unit: "inch")
        let m = try Self.read(d)
        #expect(m.triangleCount == 24 && m.unit == "in" && m.missingTriangles == 0)
        // The copy: turned a quarter around Z, then moved 10 along X.
        #expect(m.low == V(0, 0, 0) && m.high == V(10, 2, 3))
        #expect(m.groups == [.init(color: nil, start: 0, count: 72)])
        let loaded = try Self.with(d, named: "a.3mf") { try ModelMesh.load(url: $0, format: .threeMF, limits: Self.limits) }
        #expect(loaded == m)
    }

    @Test func componentsInOtherPartsAreFound() throws {
        // As Bambu Studio saves: the root model only points at the meshes.
        let inner = Self.modelXML("<object id=\"1\">\(Self.meshXML(Self.box(1, 1, 1)))</object>", build: "")
        let d = Self.threeMF("""
            <object id="2"><components><component p:path="/3D/Objects/Object_1.model" objectid="1" transform="2 0 0 0 2 0 0 0 2 1 0 0"/></components></object>
            """, build: "<item objectid=\"2\" transform=\"1 0 0 0 1 0 0 0 1 0 5 0\"/>", others: [("3D/Objects/object_1.model", inner)])
        let m = try Self.read(d)
        #expect(m.triangleCount == 12)
        #expect(m.low == V(1, 5, 0) && m.high == V(3, 7, 2))
    }

    @Test func modifierVolumesAreLeftOutUnlessTheyAreAll() throws {
        let part = "<object id=\"1\">\(Self.meshXML(Self.box(1, 1, 1)))</object>"
        let modifier = "<object id=\"2\" type=\"other\">\(Self.meshXML(Self.box(9, 9, 9)))</object>"
        let both = "<item objectid=\"1\"/><item objectid=\"2\"/>"
        #expect(try Self.read(Self.threeMF(part + modifier, build: both)).high == V(1, 1, 1))
        #expect(try Self.read(Self.threeMF(modifier, build: "<item objectid=\"2\"/>")).high == V(9, 9, 9))
    }

    @Test func colorsBecomeOneGroupEach() throws {
        let colors = """
        <basematerials id="7"><base name="Red" displaycolor="#FF0000"/><base name="Blue" displaycolor="#0000FFFF"/></basematerials>\
        <m:colorgroup id="8"><m:color color="#00FF00"/></m:colorgroup>
        """
        let mesh = Self.meshXML(Self.box(1, 1, 1)) { $0 == 0 ? " pid=\"8\" p1=\"0\"" : $0 < 4 ? " p1=\"1\"" : "" }
        let m = try Self.read(Self.threeMF(colors + "<object id=\"1\" pid=\"7\" pindex=\"0\">\(mesh)</object>", build: "<item objectid=\"1\"/>"))
        #expect(Dictionary(uniqueKeysWithValues: m.groups.map { ($0.color!, $0.count) }) == [V(1, 0, 0): 24, V(0, 0, 1): 9, V(0, 1, 0): 3])
        #expect(m.groups.reduce(0) { $0 + $1.count } == m.indices.count)
        let green = m.groups.first { $0.color == V(0, 1, 0) }!
        #expect(Array(m.indices[green.start..<(green.start + 3)]) == [0, 2, 3])
    }

    /// Bambu Studio and OrcaSlicer keep colors out of the model: a filament
    /// number for each object or piece, and the filaments' colors elsewhere.
    static func sliced(_ settings: String, filaments: String = ##"["#0ACC38", "#FFFFFF", "#102030FF"]"##, resources: String? = nil) -> Data {
        let piece = { (id: Int) in Self.modelXML("<object id=\"\(id)\">\(Self.meshXML(Self.box(1, 1, 1)))</object>", build: "") }
        let two = """
        <object id="3"><components><component p:path="/3D/Objects/a.model" objectid="1"/><component p:path="/3D/Objects/b.model" objectid="2"/></components></object>\
        <object id="4"><components><component p:path="/3D/Objects/a.model" objectid="1"/></components></object>
        """
        return threeMF(resources ?? two, build: "<item objectid=\"3\"/><item objectid=\"4\" transform=\"1 0 0 0 1 0 0 0 1 5 0 0\"/>",
                       others: [("3D/Objects/a.model", piece(1)), ("3D/Objects/b.model", piece(2)),
                                ("Metadata/model_settings.config", settings),
                                ("Metadata/project_settings.config", "{\"layer_height\": \"0.2\", \"filament_colour\": \(filaments)}")])
    }

    static func triangles(_ m: ModelMesh) -> [V?: Int] { Dictionary(uniqueKeysWithValues: m.groups.map { ($0.color, $0.count / 3) }) }

    static let settings = """
    <?xml version="1.0" encoding="UTF-8"?>
    <config><object id="3"><metadata key="name" value="Lid &amp; base"/><metadata key="extruder" value="2"/>\
    <part id="1" subtype="normal_part"><metadata key="extruder" value="0"/></part>\
    <part id="2" subtype="normal_part"><metadata key="extruder" value="3"/></part></object>\
    <object id="4"><metadata key="name" value="No filament said"/></object></config>
    """

    @Test func aSlicersFilamentColorsAreShown() throws {
        let m = try Self.read(Self.sliced(Self.settings))
        let dark = V(16, 32, 48) / 255
        // Object 3 is white but for its second piece; object 4 is in the first filament.
        #expect(Self.triangles(m) == [V(1, 1, 1): 12, dark: 12, V(10, 204, 56) / 255: 12])
    }

    @Test func theModelsOwnColorWinsOverTheSlicers() throws {
        let red = "<basematerials id=\"7\"><base name=\"R\" displaycolor=\"#FF0000\"/></basematerials>"
        let mesh = Self.meshXML(Self.box(1, 1, 1))
        let m = try Self.read(Self.sliced(Self.settings, resources: red + "<object id=\"3\" pid=\"7\" pindex=\"0\">\(mesh)</object><object id=\"4\">\(mesh)</object>"))
        #expect(Self.triangles(m) == [V(1, 0, 0): 12, V(10, 204, 56) / 255: 12])
    }

    /// Only colors are lost, never the model.
    @Test func badSlicerSettingsLeaveTheModelPlain() throws {
        let one = "<config><object id=\"3\"><metadata key=\"extruder\" value=\"9\"/></object></config>"
        let bad: [(String, String)] = [
            (Self.settings, "[1, null, {}]"), (Self.settings, "\"#FFFFFF\""), (Self.settings, "[]"), (Self.settings, "["), (Self.settings, "[\"red\"]"),
            (one, "[\"#FFFFFF\"]"), ("<config><object id=\"3\">", "[\"#FFFFFF\"]"), ("", "[\"#FFFFFF\"]"),
            ("<!DOCTYPE a><config></config>", "[\"#FFFFFF\"]"), ("<config><object id=\"77\"/></config>", "[\"#FFFFFF\"]"),
        ]
        for (settings, filaments) in bad {
            let m = try Self.read(Self.sliced(settings, filaments: filaments))
            #expect(Self.triangles(m) == [nil: 36], "\(settings) \(filaments)")
        }
    }

    @Test func badTrianglesAreCountedNotDrawn() throws {
        var b = Self.box(1, 1, 1)
        b.triangles[0] = [0, 1, 8]
        b.triangles[1] = [0, 1, 4_294_967_296]
        let m = try Self.read(Self.threeMF("<object id=\"1\">\(Self.meshXML(b))</object>", build: "<item objectid=\"1\"/>"))
        #expect(m.triangleCount == 10 && m.missingTriangles == 2)
    }

    @Test func hostile3MFsEndInAnError() {
        let mesh = Self.meshXML(Self.box(1, 1, 1))
        let item = "<item objectid=\"1\"/>"
        func component(_ n: Int, times: Int = 1) -> String {
            "<components>" + String(repeating: "<component objectid=\"\(n)\"/>", count: times) + "</components>"
        }
        // Parts inside each other, and ten copies at each of ten levels.
        #expect(throws: ModelError.tooLarge) { try Self.read(Self.threeMF("<object id=\"1\">\(component(1))</object>", build: item)) }
        let levels = (1...10).map { "<object id=\"\($0)\">\(component($0 + 1, times: 10))</object>" }.joined()
        #expect(throws: ModelError.tooManyTriangles(limit: 1000)) {
            try Self.read(Self.threeMF(levels + "<object id=\"11\">\(mesh)</object>", build: item))
        }
        #expect(throws: ModelError.tooLarge) { try Self.read(Self.threeMF(levels, build: item)) }
        #expect(throws: ModelError.empty) { try Self.read(Self.threeMF("", build: "")) }
        #expect(throws: ModelError.damaged) { try Self.read(Data("PK not a zip at all, but long enough".utf8)) }
        #expect(throws: ModelError.damaged) { try Self.read(Self.zip([("hello.txt", "hi")])) }
        for xml in ["<model><resources>", "<model", "</model>", "<html></html>", "", "<!DOCTYPE model [<!ENTITY a \"b\">]><model></model>",
                    "<model><build><item objectid=\"1\" transform=\"1 0 0\"/></build></model>", "<model a=\"", "<model><!-- "] {
            #expect(throws: ModelError.damaged, "\(xml)") { try Self.read(Self.zip([("3D/3dmodel.model", xml)])) }
        }
    }

    /// Any cut or changed byte: an error or a model, never a trap.
    @Test func damagedFilesNeverTrap() throws {
        let b = Self.box(1, 2, 3)
        let xml = Array(Self.modelXML("<object id=\"1\">\(Self.meshXML(b))</object>", build: "<item objectid=\"1\"/>").utf8)
        let text = Array(Self.textSTL(b).utf8), binary = Array(Self.binarySTL(b))
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            for source in [xml, text, binary] {
                var d = source
                for _ in 0..<Int.random(in: 1...6, using: &rng) { d[Int.random(in: 0..<d.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
                d.removeLast(Int.random(in: 0..<d.count, using: &rng) / 2)
                _ = try? ThreeMFReader.part(Data(d), budget: 1000, limits: Self.limits)
                _ = try? STLReader.text(Data(d), limits: Self.limits)
                _ = try? STLReader.binary(Data(d), limits: Self.limits)
            }
        }
    }

    // MARK: Camera and drawing

    @Test func theCameraFitsTheModelAndKeepsItInView() {
        for aspect: Float in [0.4, 1, 2.5] {
            for (dx, dy): (Float, Float) in [(0, 0), (100, 40), (-300, -900), (50, 900)] {
                var c = ModelCamera()
                c.orbit(dx: dx, dy: dy)
                let m = c.matrices(aspect: aspect)
                #expect(abs(simd_determinant(m.view) - 1) < 1e-4)
                // Points on the unit sphere, where a model's corners are.
                for p in [V(1, 0, 0), V(0, -1, 0), V(0, 0, 1), V(-0.577, 0.577, -0.577)] {
                    let q: SIMD4<Float> = m.projection * (m.view * SIMD4<Float>(p, 1))
                    let n = SIMD3(q.x, q.y, q.z) / q.w
                    #expect(abs(n.x) <= 1 && abs(n.y) <= 1 && n.z >= 0 && n.z <= 1, "\(aspect) \(dx) \(dy) \(p) \(n)")
                }
            }
        }
        var c = ModelCamera()
        for _ in 0..<100 { c.pan(dx: 500, dy: 500, height: 300, aspect: 1); c.magnify(by: 0.5) }
        #expect(simd_length(c.target) <= 2.001 && c.zoom == ModelCamera.zoomRange.lowerBound)
        c.magnify(by: .nan)
        c.orbit(dx: .infinity, dy: 0)
        #expect(c.zoom.isFinite && c.yaw.isFinite)
    }

    /// Dragging right brings the left side around; dragging down shows the top.
    @Test func theModelFollowsThePointer() {
        let front = V(cos(ModelCamera().yaw), sin(ModelCamera().yaw), 0)
        func onScreen(_ p: V, _ c: ModelCamera) -> SIMD2<Float> {
            let m = c.matrices(aspect: 1)
            let q: SIMD4<Float> = m.projection * (m.view * SIMD4<Float>(p, 1))
            return SIMD2(q.x, q.y) / q.w
        }
        var c = ModelCamera()
        let before = onScreen(front, c)
        c.orbit(dx: 20, dy: 0)
        #expect(onScreen(front, c).x > before.x)
        c = ModelCamera()
        c.orbit(dx: 0, dy: 20)
        #expect(onScreen(front, c).y < before.y)
        c = ModelCamera()
        c.pan(dx: 30, dy: 0, height: 300, aspect: 1)
        #expect(abs(onScreen(V(0, 0, 0), c).x - 0.2) < 0.01) // 30 of 150 points
        c = ModelCamera()
        c.pan(dx: 0, dy: 30, height: 300, aspect: 1)
        #expect(onScreen(V(0, 0, 0), c).y < 0)
    }

    /// A black part still shows its shape: its top and sides differ. A
    /// white one stands out from a white page.
    @Test(arguments: ["#000000", "#FFFFFF"]) func blackAndWhiteModelsCanBeSeen(hex: String) throws {
        let color = "<basematerials id=\"7\"><base name=\"B\" displaycolor=\"\(hex)\"/></basematerials>"
        let m = try Self.read(Self.threeMF(color + "<object id=\"1\" pid=\"7\" pindex=\"0\">\(Self.meshXML(Self.box(1, 1, 1)))</object>", build: "<item objectid=\"1\"/>"))
        let r: ModelRenderer
        do { r = try ModelRenderer(mesh: m) } catch ModelRenderer.Failure.noMetal { return } // a machine with no GPU
        let page: V = hex == "#000000" ? V(0, 0, 0) : V(1, 1, 1)
        let image = try #require(r.image(width: 200, height: 200, camera: ModelCamera(), background: page))
        let d = try #require(image.dataProvider?.data as Data?)
        var shades: [UInt8: Int] = [:]
        for y in 0..<200 {
            for x in 0..<200 {
                let o = y * image.bytesPerRow + x * 4
                shades[d[o + 2], default: 0] += 1
            }
        }
        let sides = shades.filter { $0.value > 500 }.keys
        // The page, the top and the sides, each well apart.
        var steps: [UInt8] = []
        for shade in sides.sorted() where steps.last.map({ shade - $0 > 4 }) ?? true { steps.append(shade) }
        #expect(steps.count == 3, "\(shades)")
        let gaps = steps.indices.dropFirst().map { Int(steps[$0]) - Int(steps[$0 - 1]) }
        #expect(gaps.allSatisfy { $0 >= (hex == "#000000" ? 12 : 30) }, "\(steps)")
    }

    @Test func aModelIsDrawnInItsColor() throws {
        let mesh = Self.meshXML(Self.box(1, 1, 1))
        let red = "<basematerials id=\"7\"><base name=\"R\" displaycolor=\"#FF0000\"/></basematerials><object id=\"1\" pid=\"7\" pindex=\"0\">\(mesh)</object>"
        let models = [try Self.read(Self.threeMF(red, build: "<item objectid=\"1\"/>")),
                      try STLReader.binary(Self.binarySTL(Self.box(4, 4, 4)), limits: Self.limits)]
        for (i, m) in models.enumerated() {
            let r: ModelRenderer
            do { r = try ModelRenderer(mesh: m) } catch ModelRenderer.Failure.noMetal { return } // a machine with no GPU
            let image = try #require(r.image(width: 200, height: 120, camera: ModelCamera(), background: V(0, 0, 1)))
            let d = try #require(image.dataProvider?.data as Data?)
            func pixel(_ x: Int, _ y: Int) -> [UInt8] { let o = y * image.bytesPerRow + x * 4; return [d[o + 2], d[o + 1], d[o]] }
            #expect(pixel(2, 2) == [0, 0, 255], "the background")
            let c = pixel(100, 60)
            #expect(i == 0 ? c[0] > 60 && c[1] == 0 && c[2] == 0 : c[0] > 60 && c[1] > 60 && c[2] < 255, "the model: \(c)")
        }
    }
}
