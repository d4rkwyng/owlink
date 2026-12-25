import Foundation
import Testing
@testable import CedricCore

/// Path globs use shell rules: `*`, `?`, and `[...]` never match a "/".
/// `**/` is handled by FileSearch.glob itself and still matches any depth.
@Suite struct FileSearchGlobTests {
    func makeTree(_ files: [String: String]) throws -> URL {
        let root = tempDir()
        let fm = FileManager.default
        for (rel, body) in files {
            let u = root.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: u, atomically: true, encoding: .utf8)
        }
        return root
    }

    func search(_ o: FileSearchOptions) throws -> ([FileSearchResult], FileSearchSummary) {
        var out: [FileSearchResult] = []
        let summary = try FileSearch(o).run { out.append($0) }
        return (out, summary)
    }

    @Test func globPathStarDoesNotMatchSlash() {
        #expect(FileSearch.glob("src/*.md", "src/a/b.md") == false)
    }

    @Test func globPathStarMatchesAFileInThatDirectory() {
        #expect(FileSearch.glob("src/*.md", "src/notes.md"))
    }

    @Test func globPathBareStarMatchesAFileName() {
        #expect(FileSearch.glob("*.swift", "a.swift"))
    }

    @Test func globPathDoubleStarMatchesNestedAndTopLevel() {
        #expect(FileSearch.glob("**/*.md", "a/b/c.md"))
        #expect(FileSearch.glob("**/*.md", "c.md"))
    }

    @Test func globPathDoubleStarStopsAtTheNextSlash() {
        #expect(FileSearch.glob("**/src/*.md", "x/src/n.md"))
        #expect(FileSearch.glob("**/src/*.md", "x/src/d/n.md") == false)
    }

    /// astra-892: a `**` further in was a plain `*`.
    @Test func aDoubleStarInTheMiddleOrAtTheEndCrossesFolders() {
        for path in ["build/a.o", "build/x/a.o", "build/x/y/a.o"] {
            #expect(FileSearch.glob("build/**/*.o", path), "\(path)")
            #expect(FileSearch.glob("build/**", path), "\(path)")
            #expect(FileSearch.glob("**/build/**/*.o", "lib/" + path), "\(path)")
        }
        for path in ["build", "src/a.o", "build/x/a.c", "x/build/a.o", "build.o"] {
            #expect(!FileSearch.glob("build/**/*.o", path), "\(path)")
        }
        #expect(!FileSearch.glob("build/**", "build"))
        #expect(FileSearch.glob("a/**/b/**/c", "a/x/b/y/z/c"))
        #expect(!FileSearch.glob("a/**/b/**/c", "a/x/y/c"))
        // Many of them take no longer than one.
        let deep = Array(repeating: "a", count: 200).joined(separator: "/")
        #expect(!FileSearch.glob(Array(repeating: "**/a", count: 30).joined(separator: "/") + "/x/**/b", deep))
    }

    @Test func globPathQuestionAndClassMatchOneCharacter() {
        #expect(FileSearch.glob("file?.[ch]", "file1.h"))
    }

    @Test func globPathQuestionDoesNotMatchSlash() {
        #expect(FileSearch.glob("a?b", "a/b") == false)
    }

    @Test func globPathBracketDoesNotMatchSlash() {
        #expect(FileSearch.glob("a[/]b", "a/b") == false)
        #expect(FileSearch.glob("a[^x]b", "a/b") == false)
    }

    /// Include "src/*.md" matches src/notes.md and not a file under a deeper folder.
    @Test func globPathIncludeStarReturnsOnlyTheNamedDirectory() throws {
        let root = try makeTree([
            "src/notes.md": "needle\n",
            "src/deep/n.md": "needle\n",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let (rs, _) = try search(FileSearchOptions(root: root, query: "needle", include: ["src/*.md"]))
        #expect(rs.map(\.relativePath) == ["src/notes.md"])
    }

    /// A glob with no "/" is matched against the file name, so "*.swift" finds src/b.swift.
    @Test func globPathIncludeWithoutSlashMatchesNestedFileName() throws {
        let root = try makeTree([
            "a.swift": "needle\n",
            "src/b.swift": "needle\n",
            "src/notes.md": "needle\n",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let (rs, _) = try search(FileSearchOptions(root: root, query: "needle", include: ["*.swift"]))
        #expect(rs.map(\.relativePath) == ["a.swift", "src/b.swift"])
    }
}
