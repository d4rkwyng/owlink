import Foundation

/// `cedric --check <file> ...`: the offline checks (the ones Check
/// Document lists) run on files from the command line, without opening a
/// window and without AI. Nothing is sent anywhere and no file is changed.
///
/// Exit status: 0 no findings, 1 findings, 2 a file could not be checked
/// or the command was wrong.
public enum OfflineCheckCLI {
    public struct Outcome: Sendable, Equatable {
        public var output: String
        public var errors: String
        public var status: Int32
    }

    public static let usage = """
    usage: cedric --check [--json] <file> ...
      Runs Owlink's offline checks on each file and lists the findings by line.
      No window, no AI, nothing sent, nothing changed.
      Exit status: 0 no findings, 1 findings, 2 a file could not be checked.
    """

    /// Findings listed per file, at most.
    public static let maxListed = 500

    /// Runs the checks for the arguments after `--check`.
    public static func run(arguments: [String], currentDirectory: String = FileManager.default.currentDirectoryPath) -> Outcome {
        var json = false
        var paths: [String] = []
        var noMoreFlags = false
        for a in arguments {
            if !noMoreFlags {
                if a == "--" { noMoreFlags = true; continue }
                if a == "--json" { json = true; continue }
                if a == "-h" || a == "--help" { return Outcome(output: usage, errors: "", status: 0) }
                if a.hasPrefix("--") {
                    return Outcome(output: "", errors: "cedric --check: unknown option \(a)\n" + usage, status: 2)
                }
            }
            paths.append(a)
        }
        guard !paths.isEmpty else { return Outcome(output: "", errors: usage, status: 2) }
        var out: [String] = [], errs: [String] = []
        var anyFindings = false, anyError = false
        var jsonFiles: [[String: Any]] = []
        for p in paths {
            let url = URL(fileURLWithPath: p, relativeTo: URL(fileURLWithPath: currentDirectory, isDirectory: true)).standardizedFileURL
            switch check(url: url, shown: p) {
            case .failure(let why):
                anyError = true
                errs.append("cedric --check: \(p): \(why)")
                if json { jsonFiles.append(["file": p, "error": why]) }
            case .success(let result):
                if !result.report.findings.isEmpty { anyFindings = true }
                if json { jsonFiles.append(result.json) } else { out.append(result.text) }
            }
        }
        if json {
            let data = (try? JSONSerialization.data(withJSONObject: ["files": jsonFiles], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            out.append(String(decoding: data, as: UTF8.self))
        }
        let status: Int32 = anyError ? 2 : anyFindings ? 1 : 0
        return Outcome(output: out.isEmpty ? "" : out.joined(separator: "\n") + "\n",
                       errors: errs.isEmpty ? "" : errs.joined(separator: "\n") + "\n", status: status)
    }

    struct FileResult {
        var report: OwlChecks.Report
        var text: String
        var json: [String: Any]
    }
    enum Checked {
        case success(FileResult)
        case failure(String)
    }

    static func check(url: URL, shown: String) -> Checked {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .failure("no such file") }
        if isDir.boolValue { return .failure("is a folder") }
        guard let data = try? Data(contentsOf: url) else { return .failure("could not be read") }
        guard let decoded = TextCodec.decodeForOpen(data), !decoded.looksBinary else { return .failure("not a text file") }
        let text = decoded.text
        let name = url.lastPathComponent
        let language = LanguageDetector.detect(fileName: name, content: text)
        var facts = OwlDocumentFacts(isWholeDocument: true, lineEnding: decoded.lineEnding, mixedLineEndings: decoded.mixedLineEndings,
                                     hasUTF8BOM: decoded.encoding == .utf8BOM)
        let folder = url.deletingLastPathComponent()
        facts.fileExists = OwlFileProbe(exists: { rel in
            guard !rel.isEmpty, !rel.hasPrefix("/") else { return nil }
            let target = folder.appendingPathComponent(rel.removingPercentEncoding ?? rel).standardizedFileURL.path
            return FileManager.default.fileExists(atPath: target)
        })
        let snap = OwlDocumentSnapshot(text: text, generation: 0, fileName: name, language: language.rawValue, facts: facts)
        let report = OwlChecks.run(snap)
        var lines: [String] = []
        let n = report.findings.count
        var head = "\(shown): "
        if n == 0 {
            head += report.whole ? "no problems found." : "no problems found in lines \(report.firstLine)-\(report.lastLine) (the file is too long to check whole)."
        } else {
            head += "\(n) finding\(n == 1 ? "" : "s")"
            if !report.whole { head += " in lines \(report.firstLine)-\(report.lastLine) (the file is too long to check whole)" }
        }
        lines.append(head)
        for f in report.findings.prefix(maxListed) { lines.append("\(shown):\(f.line): \(f.rule): \(f.message)") }
        if n > maxListed { lines.append("\(shown): (\(n - maxListed) more not listed)") }
        let json: [String: Any] = [
            "file": shown,
            "whole": report.whole,
            "findings": report.findings.map { f -> [String: Any] in
                var d: [String: Any] = ["line": f.line, "rule": f.rule, "message": f.message]
                if let r = f.replacement { d["replacement"] = r }
                return d
            },
        ]
        return .success(FileResult(report: report, text: lines.joined(separator: "\n"), json: json))
    }
}
