// macOS only: runs the release scripts with Process (not on iOS).
#if os(macOS)
import Foundation
import Testing

/// .github/workflows/release.yml: the `candidate` job builds from a commit
/// (by hand, no tag, no release); the `release` job runs on a tag and only
/// attaches that candidate's files to a draft. The release job's checkout
/// is refs/tags/<TAG> exactly, and its "Check the tag" step (run here under
/// bash, with a stub `gh` answering the GitHub API) refuses a manual run
/// whose input is a branch, a commit or a tag that doesn't exist.
@Suite(.offPool) struct ReleaseWorkflowTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let workflow = (try? String(contentsOf: root.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)) ?? ""

    /// The release job (the second job in the file), from its `release:` key on.
    static let releaseJob: String = {
        let parts = workflow.components(separatedBy: "\n  release:\n")
        return parts.count == 2 ? "  release:\n" + parts[1] : ""
    }()
    /// The candidate job: from `candidate:` up to the release job.
    static let candidateJob: String = {
        let parts = workflow.components(separatedBy: "\n  candidate:\n")
        return parts.count == 2 ? parts[1].components(separatedBy: "\n  release:\n")[0] : ""
    }()

    /// The `run: |` block of the step named `name`, unindented.
    static func runBlock(of name: String) -> String? {
        let lines = workflow.components(separatedBy: "\n")
        guard let n = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "- name: \(name)" }),
              let r = lines[n...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "run: |" })
        else { return nil }
        var body: [String] = []
        var indent: Int?
        for line in lines[(r + 1)...] {
            let lead = line.prefix { $0 == " " }.count
            if line.trimmingCharacters(in: .whitespaces).isEmpty { body.append(""); continue }
            if indent == nil { indent = lead }
            guard lead >= indent! else { break }
            body.append(String(line.dropFirst(indent!)))
        }
        return body.joined(separator: "\n")
    }

    @Test func theCheckoutIsTheTagRefNotWhateverTheInputNames() {
        #expect(Self.workflow.contains("ref: refs/tags/${{ env.TAG }}"))
        #expect(!Self.workflow.contains("ref: ${{ env.TAG }}"))
        #expect(Self.workflow.contains("- name: Check the checkout is the tag"))
        // Still a draft, attached to that tag.
        #expect(Self.workflow.contains("draft: true"))
        #expect(Self.workflow.contains("tag_name: ${{ env.TAG }}"))
    }

    /// Runs the step with TAG and the event; `tags` are the refs the stub
    /// API has (anything else is a 404, as GitHub's git/ref is).
    static func check(tag: String, event: String = "workflow_dispatch", ref: String = "refs/heads/main",
                      tags: [String]) throws -> (Int32, String) {
        let script = try #require(runBlock(of: "Check the tag"))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("owlink-wf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // gh api repos/OWNER/REPO/git/ref/tags/NAME --jq .ref
        let gh = """
            #!/bin/bash
            path=$2; name=${path#*/git/ref/tags/}
            for t in \(tags.map { "'\($0)'" }.joined(separator: " ")); do
                [ "$t" = "$name" ] && { echo "refs/tags/$t"; exit 0; }
            done
            echo '{"message":"Not Found"}' >&2; exit 1
            """
        try gh.write(to: tmp.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.appendingPathComponent("gh").path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-e", "-c", script]
        p.environment = ["PATH": "\(tmp.path):/usr/bin:/bin", "TAG": tag, "GITHUB_EVENT_NAME": event,
                         "GITHUB_REF": ref, "GITHUB_REPOSITORY": "owner/repo", "GH_TOKEN": "unused"]
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func anExistingTagPasses() throws {
        let (rc, out) = try Self.check(tag: "v0.6.1", tags: ["v0.6.1"])
        #expect(rc == 0, "\(out)")
        let (rc2, out2) = try Self.check(tag: "v0.6.1-rc1", event: "push", ref: "refs/tags/v0.6.1-rc1", tags: ["v0.6.1-rc1"])
        #expect(rc2 == 0, "\(out2)")
    }

    @Test func aBranchACommitOrAMissingTagIsRefused() throws {
        for (tag, why) in [("main", "a branch"), ("9176eff31d5ef02e9248b508034fe678ab00b7ba", "a commit"),
                           ("v0.6.1", "a tag that doesn't exist (maybe a branch named v0.6.1)"),
                           ("v0.6.1;rm", "not a tag name"), ("", "empty")] {
            let (rc, out) = try Self.check(tag: tag, tags: ["v0.6.0", "v0.6.10"])
            #expect(rc != 0, "\(why): \(out)")
        }
    }

    @Test func aPushMustBeThatVeryTag() throws {
        let (rc, out) = try Self.check(tag: "v0.6.1", event: "push", ref: "refs/heads/v0.6.1", tags: ["v0.6.1"])
        #expect(rc != 0, "\(out)")
    }

    // MARK: - Candidate and release jobs

    @Test func theTagJobRebuildsAndResignsNothing() {
        let job = Self.releaseJob
        #expect(!job.isEmpty)
        for forbidden in ["secrets.", "release.sh", "release-dmg.sh", "notarytool", "sign_update", "appcast-item.sh", "Scripts/test.sh", "swift build"] {
            #expect(!job.contains(forbidden), "release job mentions \(forbidden)")
        }
        #expect(job.contains("Scripts/release-candidate.sh attach \"$TAG\" \"$CANDIDATE_RUN\" candidate"))
        #expect(job.contains("candidate/Owlink-*.dmg") && job.contains("body_path: candidate/release-notes.md"))
        #expect(job.contains("draft: true"))
    }

    @Test func verifyOnlySkipsEveryReleaseWrite() throws {
        let job = Self.releaseJob
        #expect(job.contains("verify_only:") || Self.workflow.contains("verify_only:"))
        #expect(Self.workflow.contains("type: boolean"))
        #expect(job.contains("VERIFY_ONLY: ${{ inputs.verify_only }}"))
        // Every step after the attach step that writes (the upload) or reports
        // (summary) is skipped under verify_only; the guards stay unconditional.
        // Under verify_only both published-release guards and every release-write
        // step are skipped (nothing in that mode can write, so a tag whose
        // release is already published can be dry-run); without it, all run.
        let lines = job.components(separatedBy: "\n")
        let skipped = Self.guardNames + ["Summary", "Upload to the release"]
        for name in skipped {
            let n = try #require(lines.firstIndex(of: "      - name: \(name)"))
            #expect(lines[n + 1] == "        if: ${{ !inputs.verify_only }}", "\(name)")
        }
        // Every other step (check the tag, checkout, attach) is unconditional,
        // and no skipped step is anything but the guards, the summary and the upload.
        let conditioned = lines.enumerated().filter { $0.element.hasPrefix("        if:") }.map { lines[$0.offset - 1] }
        #expect(Set(conditioned) == Set(skipped.map { "      - name: \($0)" }), "\(conditioned)")
        // The only writer in the job is the upload, and it is among the skipped.
        #expect(job.components(separatedBy: "action-gh-release").count == 2)
    }

    @Test func theCandidateJobReleasesNothingAndGatesTheSourceAndStaples() {
        let job = Self.candidateJob
        #expect(!job.isEmpty)
        for forbidden in ["action-gh-release", "gh release", "create-release", "contents: write", "git tag", "git push"] {
            // the summary text may show the tag command as an echo line
            #expect(!job.components(separatedBy: "\n").contains { !$0.contains("echo") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && $0.contains(forbidden) }, "candidate job has \(forbidden)")
        }
        // Eligibility is judged by origin/main's copy of the script, not the dispatched ref's.
        #expect(job.contains("git show \"refs/remotes/origin/main:Scripts/$f\""))
        #expect(job.contains("\"$MAIN_RC\" source \"$CANDIDATE_VERSION\" \"$CANDIDATE_SHA\" \"$VERIFY_STAMP\""))
        #expect(!job.contains("Scripts/release-candidate.sh source"))
        #expect(job.contains("\"$MAIN_RC\" ancestry \"$CANDIDATE_SHA\"") && job.contains("\"$MAIN_RC\" tag-guard \"$TAG\" \"$CANDIDATE_SHA\""))
        #expect(job.contains("\"$MAIN_RC\" notes \"$TAG\" dist") && job.contains("\"$MAIN_RC\" stage dist candidate"))
        #expect(job.contains("ref: ${{ inputs.candidate_sha }}") && job.contains("fetch-depth: 0"))
        #expect(job.contains("xcrun stapler validate \"$W/zip/Owlink.app\""))
        #expect(job.contains("xcrun stapler validate \"dist/Owlink-${VERSION_BASE}.dmg\""))
        #expect(job.contains("xcrun stapler validate \"$W/dmg/Owlink.app\""))
        #expect(job.contains("name: candidate-${{ inputs.version }}") && job.contains("retention-days: 14"))
        #expect(job.contains("--description-file dist/release-notes.html") && !job.contains("--notes-url"))
        // The inputs reach shell steps only through env, never pasted into a script.
        #expect(!job.components(separatedBy: "\n").contains { $0.contains("${{ inputs.") && !$0.contains(": ${{ inputs.") && !$0.contains("-${{ inputs.version }}") && !$0.contains("v${{ inputs.version }}") })
    }

    // MARK: - A published release is refused

    static let guardNames = ["Refuse a published release", "Refuse a published release (again, right before the upload)"]

    /// The steps' first lines ("- name: X" or "- uses: X"), in file order.
    static var stepHeads: [String] {
        releaseJob.components(separatedBy: "\n").filter { $0.hasPrefix("      - ") }.map { String($0.dropFirst(8)) }
    }

    @Test func theGuardRunsEarlyAndAgainRightBeforeTheUpload() throws {
        let heads = Self.stepHeads
        let early = try #require(heads.firstIndex(of: "name: \(Self.guardNames[0])"))
        let late = try #require(heads.firstIndex(of: "name: \(Self.guardNames[1])"))
        let upload = try #require(heads.firstIndex(of: "name: Upload to the release"))
        let tagCheck = try #require(heads.firstIndex(of: "name: Check the tag"))
        let checkout = try #require(heads.firstIndex(where: { $0.hasPrefix("uses: actions/checkout@") }))
        let build = try #require(heads.firstIndex(of: "name: Find and verify the candidate"))
        // Early: once TAG is known to be a tag, before the candidate is fetched.
        #expect(tagCheck < early && early < checkout && early < build)
        // Late: the very last step before the upload, which is the last step.
        #expect(late == upload - 1)
        #expect(upload == heads.count - 1)

        // The upload is the only thing that creates or changes a release,
        // and both guards are above it.
        let lines = Self.releaseJob.components(separatedBy: "\n")
        let code = lines.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let writers = code.filter {
            $0.element.contains("action-gh-release") || $0.element.contains("gh release")
                || $0.element.contains("upload-release-asset") || $0.element.contains("create-release")
                || ($0.element.contains("gh api") && ["-X", "--method", "-f ", "-F ", "--field", "--input"].contains(where: $0.element.contains))
        }
        #expect(writers.count == 1, "\(writers.map(\.element))")
        let lateLine = try #require(lines.firstIndex(of: "      - name: \(Self.guardNames[1])"))
        let earlyLine = try #require(lines.firstIndex(of: "      - name: \(Self.guardNames[0])"))
        for w in writers { #expect(earlyLine < lateLine && lateLine < w.offset, "\(w.element)") }

        // Both guards are the same script, with the workflow's token, and
        // neither is conditional or allowed to fail.
        let a = try #require(Self.runBlock(of: Self.guardNames[0]))
        let b = try #require(Self.runBlock(of: Self.guardNames[1]))
        #expect(a == b)
        #expect(a.contains("gh api -i \"repos/$GITHUB_REPOSITORY/releases/tags/$TAG\""))
        #expect(a.contains("--jq '\(Self.draftFilter)'"))
        for name in Self.guardNames {
            let n = try #require(lines.firstIndex(of: "      - name: \(name)"))
            let step = lines[(n + 1)...].prefix { !$0.hasPrefix("      - ") && !$0.hasPrefix("      #") }
            #expect(step.contains("          GH_TOKEN: ${{ github.token }}"), "\(name)")
            // The only step-level condition allowed: skipped by verify_only (which cannot write).
            #expect(!step.contains { $0.contains("if:") && !$0.hasPrefix("          ") && $0 != "        if: ${{ !inputs.verify_only }}" }, "\(name)")
            #expect(!step.contains { $0.contains("continue-on-error") }, "\(name)")
        }
    }

    /// The guards' --jq filter. Only a JSON boolean becomes draft=true or
    /// draft=false: gh prints a string "true" and the boolean true alike.
    static let draftFilter = #"if (.draft | type) == "boolean" then "draft=\(.draft)" else "draft=not-a-boolean" end"#

    /// What gh 2.105 prints on stdout for a 2xx `body` with `draftFilter`
    /// (checked against the real gh): nil where its jq fails (invalid JSON,
    /// indexing a string, number or array), and gh exits 1.
    static func ghPrints(_ body: String) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed]) else { return nil }
        if value is NSNull { return "draft=not-a-boolean" }
        guard let object = value as? [String: Any] else { return nil }
        if let draft = object["draft"] as? NSNumber, CFGetTypeID(draft) == CFBooleanGetTypeID() { return "draft=\(draft.boolValue)" }
        return "draft=not-a-boolean"
    }

    /// What the stub `gh` answers for the release of the tag, as
    /// `gh api -i … --jq <draftFilter>` prints it (gh 2.105): the status
    /// line, the headers, a blank line, then the filtered body (the raw
    /// body for an HTTP error, with exit 1 and "gh: … (HTTP nnn)" on stderr).
    enum ReleaseAnswer {
        case http(Int, String, body: String)
        /// No HTTP answer at all (no network, no token): stderr and exit 1.
        case noAnswer
        /// Exit 0 with this exact stdout.
        case raw(String)

        static let missing = ReleaseAnswer.http(404, "Not Found", body: #"{"message":"Not Found","status":"404"}"#)
        static let draft = ReleaseAnswer.http(200, "OK", body: #"{"tag_name":"v0.6.2","draft":true}"#)
        static let published = ReleaseAnswer.http(200, "OK", body: #"{"tag_name":"v0.6.2","draft":false}"#)
    }

    /// Runs the guard step `name` for `tag` against the stub. The stub
    /// fails (exit 97) on any call but the one GET the guard makes.
    static func guardRun(_ answer: ReleaseAnswer, step name: String, tag: String = "v0.6.2") throws -> (Int32, String) {
        let script = try #require(runBlock(of: name))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("owlink-wf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let reply: String
        switch answer {
        case .http(let code, let reason, let body):
            // A 2xx prints the filter's output; an HTTP error, the raw body.
            let filtered = code < 400 ? ghPrints(body) : body
            try (filtered ?? "").write(to: tmp.appendingPathComponent("body"), atomically: true, encoding: .utf8)
            reply = """
                printf 'HTTP/2.0 \(code) \(reason)\\n'
                printf 'Content-Type: application/json; charset=utf-8\\r\\nX-Github-Request-Id: 1234:200:404\\r\\n\\r\\n'
                \(filtered == nil ? "echo 'gh: jq: error' >&2; exit 1" : #"cat "$(dirname "$0")/body"; echo"#)
                [ \(code) -lt 400 ] || { echo 'gh: \(reason) (HTTP \(code))' >&2; exit 1; }
                exit 0
                """
        case .noAnswer:
            reply = "echo 'error connecting to api.github.com' >&2; exit 1"
        case .raw(let text):
            try text.write(to: tmp.appendingPathComponent("body"), atomically: true, encoding: .utf8)
            reply = "cat \"$(dirname \"$0\")/body\"; exit 0"
        }
        try draftFilter.write(to: tmp.appendingPathComponent("filter"), atomically: true, encoding: .utf8)
        let gh = """
            #!/bin/bash
            [ $# = 5 ] && [ "$1 $2 $3 $4" = "api -i repos/owner/repo/releases/tags/\(tag) --jq" ] && [ "$5" = "$(cat "$(dirname "$0")/filter")" ] || { echo "stub gh: unexpected call: $*" >&2; exit 97; }
            [ "$GH_TOKEN" = stub-token ] || { echo "stub gh: no token" >&2; exit 97; }
            \(reply)
            """
        try gh.write(to: tmp.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.appendingPathComponent("gh").path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-e", "-c", script]   // Actions runs a step's script with bash -e
        p.environment = ["PATH": "\(tmp.path):/usr/bin:/bin", "TAG": tag, "GITHUB_REPOSITORY": "owner/repo", "GH_TOKEN": "stub-token"]
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test(arguments: ReleaseWorkflowTests.guardNames) func noReleaseForTheTagPasses(step: String) throws {
        let (rc, out) = try Self.guardRun(.missing, step: step)
        #expect(rc == 0, "\(out)")
        #expect(!out.contains("::error::"), "\(out)")
        #expect(!out.contains("unexpected call"), "\(out)")
    }

    @Test(arguments: ReleaseWorkflowTests.guardNames) func aDraftReleasePasses(step: String) throws {
        let (rc, out) = try Self.guardRun(.draft, step: step)
        #expect(rc == 0, "\(out)")
        #expect(!out.contains("::error::"), "\(out)")
        let (rc2, out2) = try Self.guardRun(.draft, step: step, tag: "v0.7.0-rc1")
        #expect(rc2 == 0, "\(out2)")
    }

    @Test(arguments: ReleaseWorkflowTests.guardNames) func aPublishedReleaseFailsTheJob(step: String) throws {
        let (rc, out) = try Self.guardRun(.published, step: step)
        #expect(rc == 1, "\(out)")
        #expect(out.contains("::error::The release for v0.6.2 is already published"), "\(out)")
    }

    /// Anything that is neither "no release" nor a clear true/false fails
    /// closed, with an ::error:: line that is not the "published" one.
    @Test(arguments: ReleaseWorkflowTests.guardNames) func anyOtherAnswerFailsClosed(step: String) throws {
        let cases: [(String, ReleaseAnswer)] = [
            ("403", .http(403, "Forbidden", body: #"{"message":"Resource not accessible by integration"}"#)),
            ("401", .http(401, "Unauthorized", body: #"{"message":"Bad credentials"}"#)),
            ("429", .http(429, "Too Many Requests", body: "{}")),
            ("500", .http(500, "Internal Server Error", body: "")),
            ("502 with an HTML body", .http(502, "Bad Gateway", body: "<html>true</html>")),
            ("a 404 body that ends in true", .http(404, "Not Found", body: "true")),
            ("no network", .noAnswer),
            ("200 with no draft field", .http(200, "OK", body: "null")),
            ("200 with an empty body", .http(200, "OK", body: "")),
            ("200 with a JSON string, not an object", .http(200, "OK", body: "\"false\"")),
            ("200 with draft the string \"true\"", .http(200, "OK", body: #"{"draft":"true"}"#)),
            ("200 with draft the string \"false\"", .http(200, "OK", body: #"{"draft":"false"}"#)),
            ("200 with draft missing", .http(200, "OK", body: #"{"tag_name":"v0.6.2"}"#)),
            ("200 with draft null", .http(200, "OK", body: #"{"draft":null}"#)),
            ("200 with draft 1", .http(200, "OK", body: #"{"draft":1}"#)),
            ("200 with True", .http(200, "OK", body: "True")),
            // A draft answer counts only with status 200: any other 2xx is not
            // the answer the guard expects, so it fails closed too.
            ("201 with draft true", .http(201, "Created", body: #"{"draft":true}"#)),
            ("exit 0 with no output", .raw("")),
            ("exit 0 with only a value, no status line", .raw("true\n")),
            ("exit 0 with a 404 status line", .raw("HTTP/2.0 404 Not Found\n\r\n{}\n")),
            ("exit 0 with a 301", .raw("HTTP/2.0 301 Moved Permanently\n\r\ntrue\n")),
            ("a status line that isn't first", .raw("true\nHTTP/2.0 200 OK\n\r\ntrue\n")),
        ]
        for (why, answer) in cases {
            let (rc, out) = try Self.guardRun(answer, step: step)
            if why == "a 404 body that ends in true" {
                // Still a 404 from GitHub: there is no release.
                #expect(rc == 0, "\(why): \(out)")
                continue
            }
            #expect(rc == 1, "\(why): \(out)")
            #expect(out.contains("::error::Could not tell whether the release for v0.6.2 is published"), "\(why): \(out)")
            #expect(!out.contains("already published"), "\(why): \(out)")
        }
    }
}
#endif
