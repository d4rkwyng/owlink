import SwiftUI
import CedricAI

/// Settings › Cedric AI › Online Service: which service, the person's key,
/// and the warning. Only its Allow button turns one on.
struct OnlineSetupView: View {
    /// Keeps the key and turns the service on; otherwise what is missing.
    let allow: (OnlineService, String, String) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var service: OnlineService
    @State private var address: String
    @State private var key = ""
    @State private var problem: String?

    init(settings: LocalAISettings, allow: @escaping (OnlineService, String, String) -> String?) {
        self.allow = allow
        _service = State(initialValue: settings.online)
        _address = State(initialValue: settings.onlineURL?.absoluteString ?? "")
    }

    private var url: URL? { service.address ?? OnlinePolicy.parse(address) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(String(localized: "Service"), selection: $service) {
                        ForEach(OnlineService.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("online.service")
                    if service == .other {
                        TextField("https://llm.example.com/v1", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel(String(localized: "Address"))
                    }
                    SecureField(service.needsKey ? String(localized: "API key") : String(localized: "API key, if it needs one"), text: $key)
                        .textContentType(.none).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("online.key")
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) }
                    else if let url, OnlineAccess.key(for: url) != nil { Text(String(localized: "A key is saved. Paste another to replace it.")) }
                }
                Section {
                    Label(url.map { OnlineAccess.warningTitle(service, at: $0) } ?? String(localized: "Send text to an online service?"),
                          systemImage: "exclamationmark.triangle.fill").font(.headline)
                    Text(OnlineAccess.warningMessage(service, at: url ?? URL(string: "https:")!))
                }
            }
            .onChange(of: service) { problem = nil }
            .navigationTitle(String(localized: "Online Service"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Allow")) {
                        problem = allow(service, address, key)
                        if problem == nil { dismiss() }
                    }
                    .accessibilityIdentifier("online.allow")
                }
            }
        }
    }
}
