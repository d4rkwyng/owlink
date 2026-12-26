import XCTest
import SwiftUI
import CedricCore
import CedricAI

/// Online services on iPhone and iPad: private info is asked about before anything is sent. The service is a closed
/// port on this device, never a real one, and the key stays in memory.
@MainActor
final class OnlineServiceTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows {
            w.rootViewController?.dismiss(animated: false)
            w.isHidden = true
        }
        windows = []
    }

    private func show(_ view: some View, _ size: CGSize = CGSize(width: 402, height: 874)) -> UIWindow {
        let w = UIWindow(frame: CGRect(origin: .zero, size: size))
        // SwiftUI draws, and an alert is presented, only in a window of the app's scene.
        w.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        XCTAssertNotNil(w.windowScene)
        w.frame = CGRect(origin: .zero, size: size)
        w.rootViewController = UIHostingController(rootView: view)
        w.makeKeyAndVisible()
        w.layoutIfNeeded()
        windows.append(w)
        return w
    }

    private func keep(_ w: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        XCTAssertGreaterThan(image.pngData()?.count ?? 0, 30_000, "\(name) is blank")
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(20)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    private func settings() throws -> LocalAISettings {
        // Where the app itself looks for the yes; only this address's is added, and removed again.
        let d = OnlineAccess.defaults()
        addTeardownBlock { OnlineAccess.forget(URL(string: "https://127.0.0.1:9/v1")!, in: OnlineAccess.defaults()) }
        var s = LocalAISettings()
        XCTAssertNotNil(OnlineAccess.setUp(.claude, address: "", key: "", in: &s, defaults: d), "a key is needed")
        XCTAssertNotEqual(s.backend, .online)
        XCTAssertNil(OnlineAccess.setUp(.other, address: "https://127.0.0.1:9/v1", key: "check-key", in: &s, defaults: d))
        XCTAssertEqual(s.backend, .online)
        XCTAssertFalse(s.automaticChecks)
        s.model = "check-model"
        return s
    }

    func testTheSetUpSaysWhereTextGoes() async {
        for (name, size) in [("online-setup-iphone", CGSize(width: 402, height: 874)), ("online-setup-ipad", CGSize(width: 1032, height: 1376))] {
            let w = show(OnlineSetupView(settings: LocalAISettings()) { _, _, _ in nil }, size)
            try? await Task.sleep(for: .milliseconds(500))
            keep(w, name)
        }
    }

    func testPrivateInfoIsAskedAboutBeforeItIsSent() async throws {
        let s = try settings()
        let text = "Dear Priya,\nmail priya@example.com or call (415) 555-0132.\n"
        let m = AskCedricModel(fileName: "letter.txt", language: .plain)
        m.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 1, fileName: "letter.txt", language: "plain") }
        m.documentNow = {
            AskCedricModel.DocumentNow(text: text as NSString, generation: 1, readOnly: false, large: false, lines: LineIndex(text as NSString))
        }
        m.settingsProvider = { s }
        let w = show(AskCedricView(model: m))

        m.ask("Who is this for?")
        await wait("the review shows") { m.onlineReview != nil }
        XCTAssertEqual(m.onlineReview?.items.map(\.text), ["priya@example.com", "(415) 555-0132"])
        await wait("the alert is up") { w.rootViewController?.presentedViewController is UIAlertController }
        let alert = w.rootViewController?.presentedViewController as? UIAlertController
        XCTAssertEqual(alert?.actions.map(\.title), ["Hide and Send", "Send Anyway", "Cancel"])
        try? await Task.sleep(for: .milliseconds(600))
        keep(w, "online-review")
        m.answerOnlineReview(.cancel)
        await wait("the question ends") { !m.running }
        XCTAssertTrue(m.entries.contains { $0.text == "Canceled; nothing was sent." }, "\(m.entries.map(\.text))")

        m.ask("Who is this for?")
        await wait("it asks again") { m.onlineReview != nil }
        m.abandonRunning()
        await wait("stopping closes it") { m.onlineReview == nil && !m.running }

        m.ask("Who is this for?")
        await wait("and again") { m.onlineReview != nil }
        m.answerOnlineReview(.hide)
        await wait("the send ends") { !m.running }
        XCTAssertTrue(m.entries.contains { $0.text.contains("couldn’t reach 127.0.0.1") }, "\(m.entries.map(\.text))")
    }
}
