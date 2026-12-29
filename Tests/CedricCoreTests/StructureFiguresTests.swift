import Foundation
import Testing
@testable import CedricCore

@Suite struct StructureFiguresTests {
    private func ask(_ q: String, _ text: String, _ language: String, partial: Bool = true) -> StructureFigures.Figures? {
        StructureFigures.figures(for: q, in: text as NSString, lines: LineIndex(text as NSString), language: language, partial: partial)
    }

    private static let yaml = "version: 2\nservices:\n" + (1...40).map {
        "  svc-\($0):\n    image: app:\($0)\n    port: \(7000 + $0)\n    replicas: \($0 == 30 ? 12 : 1 + $0 % 3)\n    memory: \($0 == 31 ? "1Gi" : "512Mi")\n"
            + ($0 == 25 ? "    privileged: true\n" : "")
    }.joined() + "logging:\n  level: debug # for now\n"

    @Test func settingsAreCountedAndCompared() throws {
        let y = Self.yaml
        #expect(ask("How many services are there?", y, "yaml")?.text == "Number of services: 40. The first is svc-1, the last svc-40.")
        #expect(ask("Which service has the most replicas?", y, "yaml")?.text == "services › svc-30 (line 152) has the highest replicas of all 40 (replicas: 12).")
        #expect(ask("Which one has the most memory?", y, "yaml")?.text == "services › svc-31 (line 158) has the highest memory of all 40 (memory: 1Gi).")
        #expect(ask("Which service runs privileged?", y, "yaml")?.text == "services › svc-25 (line 128) has privileged: true.")
        #expect(ask("What is the log level set to?", y, "yaml")?.text.hasSuffix(" has level: debug.") == true)
        let named = try #require(ask("What port does svc-31 use?", y, "yaml"))
        #expect(named.text.hasPrefix("services › svc-31:\n154|   svc-31:\n") && named.text.contains("    port: 7031") && !named.text.contains("svc-32"))
        #expect(named.lines == IndexSet(154...158))
        // Seen whole, an entry needs no second copy; a count is still wrong too often to leave to the model.
        #expect(ask("What port does svc-31 use?", y, "yaml", partial: false) == nil)
        #expect(ask("How many services are there?", y, "yaml", partial: false) != nil)
        for q in ["What is this file for?", "Explain the file", "How many people work here?", "What port does svc-99 use?", "Is anything wrong here?"] {
            #expect(ask(q, y, "yaml") == nil, "\(q)")
        }
    }

    @Test func windowsLineBreaksChangeNothing() {
        let y = Self.yaml, crlf = y.replacingOccurrences(of: "\n", with: "\r\n")
        for q in ["How many services are there?", "Which service has the most replicas?", "What port does svc-31 use?", "What is the log level set to?"] {
            #expect(ask(q, crlf, "yaml") == ask(q, y, "yaml"), "\(q)")
        }
        let t = "# A\n\n- [ ] one\n- [x] two\n"
        #expect(ask("Which tasks are open?", t.replacingOccurrences(of: "\n", with: "\r\n"), "markdown") == ask("Which tasks are open?", t, "markdown"))
    }

    @Test func listsOfItemsAreNamed() {
        let y = "jobs:\n- name: build\n  steps: 4\n  env:\n    A: 1\n- name: test\n  steps: 9\nhosts:\n  - a.example\n  - b.example\nnote: |\n  steps: 100\n  jobs: none\n"
        #expect(ask("Which job has the most steps?", y, "yaml")?.text == "jobs › test (line 7) has the highest steps of all 2 (steps: 9).")
        #expect(ask("How many jobs are there?", y, "yaml")?.text == "Number of jobs: 2. The first is build, the last test.")
        #expect(ask("How many hosts?", y, "yaml")?.text == "Number of hosts: 2. The first is a.example, the last b.example.")
    }

    @Test func jsonIsReadWithItsStrings() {
        let j = "{\r\n" + (1...30).map { "  \"feature_\($0)\": { \"enabled\": \($0 == 20 ? "false" : "true"), \"owner\": \"team-\($0 % 5)\" }" }.joined(separator: ",\r\n")
            + ",\r\n  \"timeoutSeconds\": 45, \"say\": \"{ \\\"feature_99\\\": [\"\r\n}\r\n"
        #expect(ask("How many features are in this file?", j, "json")?.text == "Number of feature entries: 30. The first is feature_1, the last feature_30.")
        #expect(ask("Which features are disabled?", j, "json")?.text == "feature_20 (line 21) has enabled: false.\n29 have enabled: true.")
        #expect(ask("Who owns feature_17?", j, "json")?.text == "feature_17:\n18|   \"feature_17\": { \"enabled\": true, \"owner\": \"team-2\" },")
        #expect(ask("What is timeoutSeconds set to?", j, "json")?.lines == IndexSet([32]))
        // Broken off: nothing is counted.
        #expect(ask("How many features are in this file?", String(j.dropLast(4)), "json") == nil)
        #expect(ask("How many users?", "{\"users\":[{\"id\":7},{\"id\":9},{\"id\":11}]}", "json")?.text == "Number of users: 3. The first is 7, the last 11.")
    }

    @Test func settingsThatOccurOnceAreListed() {
        let y = Self.yaml + "  retention_days: 14\n  motto: be good\n"
        #expect(StructureFigures.others(in: y as NSString, lines: LineIndex(y as NSString), language: "yaml", outside: 1...150)
                == .init(text: "205| logging › level: debug\n206| logging › retention_days: 14\n207| logging › motto: \"be good\"",
                         lines: IndexSet(205...207)))
        #expect(StructureFigures.others(in: y as NSString, lines: LineIndex(y as NSString), language: "yaml", outside: 1...207) == nil)
        let many = (1...40).map { "key_\($0): \($0)\n" }.joined()
        #expect(StructureFigures.others(in: many as NSString, lines: LineIndex(many as NSString), language: "yaml", outside: 1...2) == nil)
    }

    /// What Owlink takes out of a file is hidden like the file's own text.
    @Test func aPasswordIsHiddenWhole() throws {
        func masked(_ q: String, _ text: String, _ language: String) throws -> String {
            SecretMask.Session().mask(try #require(ask(q, text, language)).text)
        }
        #expect(try masked("What is the secret?", "a:\n  secret: \"hunter2 hunter2X\"\n", "yaml") == "a (line 2) has secret: \"[secret-1]\".")
        #expect(try masked("What is the password?", "{\"db\": {\"password\": \"hunter2hunter2X\"}}", "json") == "db (line 1) has password: [secret-1].")
        // Never the "key" of an item as its name: without its label it isn't recognized.
        #expect(try !masked("How many users?", "{\"users\":[{\"key\":\"hunter2hunter2X\"},{\"key\":\"hunter3hunter3X\"}]}", "json").contains("hunter"))
    }

    @Test func iniSections() {
        let t = "; x\n[server one]\nport = 80\ntimeout=5\n[server two]\nport = 81 # y\ntimeout=50\n"
        #expect(ask("Which server has the highest timeout?", t, "ini")?.text == "server two (line 7) has the highest timeout of all 2 (timeout: 50).")
        #expect(ask("How many servers?", t, "ini")?.text == "Number of server entries: 2. The first is server one, the last server two.")
    }

    @Test func openTasksAreFound() throws {
        let t = (1...60).map { "## Meeting \($0), week \($0 % 9)\n\n- [\([20, 44].contains($0) ? " " : "x")] Task \($0)\n" }.joined(separator: "\n") + "\n```\n- [ ] not a task\n```\n"
        let f = try #require(ask("Which to-dos are still open?", t, "markdown"))
        #expect(f.text == "Tasks in all of the document: 2 open ([ ]), 58 done ([x]).\nOpen:\n79| - [ ] Task 20 (under \"Meeting 20, week 2\")\n175| - [ ] Task 44 (under \"Meeting 44, week 8\")")
        #expect(f.lines == IndexSet([79, 175]))
        #expect(ask("How many tasks are not done?", t, "markdown") == f)
        #expect(ask("Which tasks are done?", t, "markdown")?.text.contains("\nDone:\n3| - [x] Task 1 (") == true)
        #expect(ask("How many meetings are in these notes?", t, "markdown")?.text
                == "Number of meeting headings: 60. The first is \"Meeting 1, week 1\", the last \"Meeting 60, week 6\".")
        #expect(ask("How many sections?", t, "markdown")?.text == "The document has 60 headings: 60 of level 2.")
        #expect(ask("Which tasks are open?", "No boxes here.", "markdown") == nil)
        #expect(ask("What did we decide?", t, "markdown") == nil)
    }

    /// "What did we decide about the catalog?" looks for the catalog: the note says "Decision: …", never "decide".
    @Test func theVerbOfTheQuestionIsNotLookedFor() {
        #expect(OwlAbsence.searchTerms(question: "What did we decide about the catalog?") == ["catalog"])
        #expect(OwlAbsence.searchTerms(question: "What was agreed about the refund policy?") == ["refund", "policy"])
    }

    @Test func aLargeFileIsReadQuickly() {
        let y = "services:\n" + (1...60_000).map { "  svc-\($0):\n    port: \($0)\n    image: registry/app:\($0)\n" }.joined()
        let start = ContinuousClock.now
        #expect(ask("How many services are there?", y, "yaml")?.text.contains("services: 60,000") == true)
        #expect(ContinuousClock.now - start < .seconds(10))
        print("structure: \(y.utf16.count) units in \(ContinuousClock.now - start)")
    }
}
