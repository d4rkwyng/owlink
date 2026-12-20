#if CEDRIC_CHECKS
import AppKit
import CedricCore
import CedricAI

/// CEDRIC_OWL_CHECK_RESOURCES=1 (Scripts/owl-check-bundle.sh): run from a
/// bundled Owlink.app, check that the resources the app ships are where the
/// app looks for them: the owl art resolves under
/// Bundle.main.resourceURL/Owl and every pose and strip the owl plays loads,
/// and the model catalog is in the bundle with its default model. Prints
/// "owlresources: ok|FAIL ..." lines and returns the exit code.
///
/// Check builds only (#if CEDRIC_CHECKS): a true --release binary does not
/// contain this switch. It covers the lookup code through a CHECKS-release
/// build, not the release binary itself, and not the AI or chat sections.
@MainActor
enum OwlResourcesCheck {
    static func run() -> Int32 {
        var failures = 0
        func report(_ ok: Bool, _ what: String) {
            print("owlresources: \(ok ? "ok  " : "FAIL") \(what)")
            if !ok { failures += 1 }
        }
        let problems = OwlArt.bundleProblems()
        report(problems.isEmpty, "owl art resolves in the bundle and every pose and strip loads")
        for p in problems { print("owlresources: FAIL   \(p)") ; failures += 1 }

        let base = Bundle.main.resourceURL?.standardizedFileURL.path ?? "(no Resources)"
        if let url = ModelCatalog.bundledURL() {
            report(url.standardizedFileURL.path.hasPrefix(base + "/"), "AI/models.json resolves in the bundle (\(url.path))")
        } else {
            report(false, "AI/models.json found")
        }
        if let catalog = ModelCatalog.bundled(includingIOSOnly: false) {
            let flagged = catalog.models.first(where: \.isDefault)
            report(flagged != nil, "the model catalog has a model marked default (\(flagged?.id ?? "none"))")
        } else {
            report(false, "the model catalog loads")
        }
        print("owlresources: \(failures == 0 ? "PASS" : "FAILED (\(failures))")")
        fflush(stdout)
        return failures == 0 ? 0 : 1
    }
}
#endif
