import AppKit
import CedricAI

/// Settings › Cedric › Where the AI runs › Online service: which service, the
/// person's key, and the warning. Only its Allow button turns one on.
@MainActor
final class OnlineSetupSheet: NSObject {
    let alert = NSAlert()
    let servicePopup = NSPopUpButton()
    let addressField = NSTextField()
    let keyField = NSSecureTextField()
    let problem = NSTextField(wrappingLabelWithString: "")
    private var settings: LocalAISettings
    private let form = NSStackView()
    private let removable: Bool

    init(settings: LocalAISettings) {
        self.settings = settings
        removable = settings.backend == .online && OnlineAccess.key(for: settings.baseURL) != nil
        super.init()
        for s in OnlineService.allCases { servicePopup.addItem(withTitle: s.title) }
        servicePopup.selectItem(at: OnlineService.allCases.firstIndex(of: settings.online) ?? 0)
        servicePopup.target = self
        servicePopup.action = #selector(serviceChanged)
        servicePopup.setAccessibilityLabel(String(localized: "Service"))
        addressField.placeholderString = "https://llm.example.com/v1"
        addressField.stringValue = settings.onlineURL?.absoluteString ?? ""
        addressField.setAccessibilityLabel(String(localized: "Address"))
        keyField.setAccessibilityLabel(String(localized: "API key"))
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        for v in [servicePopup, addressField, keyField, problem] {
            form.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: 300).isActive = true
        }
        alert.alertStyle = .warning
        // Return is Cancel's: allowing takes a deliberate click.
        alert.addButton(withTitle: String(localized: "Allow")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        if removable { alert.addButton(withTitle: String(localized: "Remove Key")).keyEquivalent = "" }
        update()
    }

    var service: OnlineService { OnlineService.allCases[max(0, servicePopup.indexOfSelectedItem)] }

    @objc private func serviceChanged() { problem.stringValue = ""; update() }

    private func update() {
        let url = service.address ?? OnlinePolicy.parse(addressField.stringValue)
        alert.messageText = url.map { OnlineAccess.warningTitle(service, at: $0) } ?? String(localized: "Send text to an online service?")
        alert.informativeText = OnlineAccess.warningMessage(service, at: url ?? URL(string: "https:")!)
        addressField.isHidden = service != .other
        problem.isHidden = problem.stringValue.isEmpty
        let saved = url.flatMap { OnlineAccess.key(for: $0) } != nil
        keyField.placeholderString = saved ? String(localized: "API key (saved; paste to replace)")
            : service.needsKey ? String(localized: "API key") : String(localized: "API key, if it needs one")
        form.frame.size = form.fittingSize
        alert.accessoryView = form
        alert.layout()
    }

    /// `done` gets the new settings, or nil for Cancel. A missing key or address shows the sheet again, saying so.
    func begin(on window: NSWindow, done: @escaping @MainActor (LocalAISettings?) -> Void) {
        alert.window.initialFirstResponder = keyField
        alert.beginSheetModal(for: window) { [self] response in
            MainActor.assumeIsolated {
                switch response {
                case .alertFirstButtonReturn:
                    if let why = OnlineAccess.setUp(service, address: addressField.stringValue, key: keyField.stringValue,
                                                    in: &settings, defaults: AIStore.defaults) {
                        problem.stringValue = why
                        update()
                        alert.window.orderOut(nil)
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.begin(on: window, done: done) } }
                    } else {
                        keyField.stringValue = ""
                        done(settings)
                    }
                case .alertThirdButtonReturn:
                    OnlineAccess.remove(from: &settings, defaults: AIStore.defaults)
                    done(settings)
                default:
                    keyField.stringValue = ""
                    done(nil)
                }
            }
        }
    }
}
