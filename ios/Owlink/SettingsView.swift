import SwiftUI
import CedricCore
import CedricAI

/// What the AI engines can do here, for Settings and messages.
enum AIStatus {
    static let noEngineMessage = String(localized: "No AI engine is ready. Turn on Apple Intelligence, download a built-in model (on a device) or set up a server on your network in Settings › Cedric AI.")
    static let chooseModelMessage = String(localized: "Your server has no model that Cedric picks on his own. In Settings › Cedric AI, tap Test Connection, then choose a model.")

    static let chooseOnlineModelMessage = String(localized: "No model is chosen for the online service. In Settings › Cedric AI, tap Test Connection, then choose a model.")

    /// What to say when no engine could be made with `settings`.
    static func noEngine(for settings: LocalAISettings?) async -> String {
        guard let settings, await OwlChatEngines.needsModelChoice(settings: settings) else { return noEngineMessage }
        if settings.backend == .online { return chooseOnlineModelMessage }
        return chooseModelMessage
    }

    static var device: ModelCatalog.Device {
        UIDevice.current.userInterfaceIdiom == .pad
            ? .iPad(physicalMemory: ProcessInfo.processInfo.physicalMemory) : .iPhone
    }

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// The Apple Intelligence row: "Available", or why not.
    static var appleLine: String {
        let s = AppleFoundationModelsProvider.status
        if s == .available { return String(localized: "Available, on this device") }
        return s.message ?? String(localized: "Not available")
    }

    static func describe(_ e: Error) -> String {
        switch e {
        case let stopped as OwlAskStopped: return stopped.reason
        case let online as OnlineAIError: return online.message
        case LocalAIError.timedOut: return String(localized: "The model took too long to answer.")
        case LocalAIError.cutOff: return String(localized: "The answer was cut off before it finished.")
        case LocalAIError.cutAtLimit: return String(localized: "The answer was cut off at the model’s length limit.")
        case LocalAIError.serverError(let m):
            return m.isEmpty ? String(localized: "The AI server reported an error.") : String(localized: "The AI server reported an error: \(m)")
        case LocalAIError.badToolCall: return String(localized: "The model sent a tool call Owlink could not read, so nothing was run.")
        case LocalAIError.endpointNotLocal: return String(localized: "The AI address isn’t on the local network.")
        case LocalAIError.http(404): return String(localized: "The AI server couldn’t find the model it was asked for (404). Check the address and the model in Settings › Cedric AI.")
        case LocalAIError.redirectRefused(true): return String(localized: "The AI server redirects from https to http, so Owlink didn’t send your text on. Check the server’s address.")
        case LocalAIError.redirectRefused(false): return String(localized: "The AI server redirects to another address, so Owlink didn’t send your text on. Check the server’s address.")
        case LocalAIError.http(let c): return String(localized: "The AI server answered with an error (\(c)).")
        case BuiltInError.promptTooLong: return String(localized: "Too much text for this model: select less and ask again.")
        case BuiltInError.notInstalled: return String(localized: "No model downloaded yet: download one in Settings › Cedric AI.")
        case BuiltInError.loadFailed(let why): return why
        default: return String(localized: "Something went wrong: \(String(String(describing: e).prefix(160)))")
        }
    }

    static func backendTitle(_ b: LocalAISettings.Backend) -> String {
        switch b {
        case .apple: return "Apple Intelligence"
        case .builtIn: return String(localized: "Built-in Model")
        case .custom, .lmStudio, .ollama: return String(localized: "Server on Network")
        case .online: return String(localized: "Online Service")
        }
    }
}

/// Settings: the editor (font size, theme, wrap, Cedric's hints) and
/// Cedric AI (off by default; Apple Intelligence's availability; the
/// built-in models on a device; a LAN server).
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.Key.fontSize) private var fontSize = AppSettings.defaultFontSize
    @AppStorage(AppSettings.Key.fontName) private var fontName = ""
    @AppStorage(AppSettings.Key.wrap) private var wrap = true
    @AppStorage(AppSettings.Key.lineNumbers) private var lineNumbers = true
    @AppStorage(AppSettings.Key.showInvisibles) private var showInvisibles = MenuToggleSetting.showInvisibles.defaultValue
    @AppStorage(AppSettings.Key.showContextBar) private var showContextBar = true
    @AppStorage(AppSettings.Key.autoCloseBrackets) private var autoCloseBrackets = true
    @AppStorage(AppSettings.Key.indentWithTabs) private var indentWithTabs = false
    @AppStorage(AppSettings.Key.tabWidth) private var tabWidth = 4
    @AppStorage(AppSettings.Key.highlightOccurrences) private var highlightOccurrences = true
    @AppStorage(AppSettings.Key.owlHints) private var owlHints = true
    @AppStorage(AppSettings.Key.owlStyleTips) private var owlStyleTips = false
    @AppStorage(AppSettings.Key.theme) private var theme = EditorTheme.system.rawValue
    @AppStorage(AppSettings.Key.saveAutomatically) private var saveAutomatically = true
    @AppStorage(AppSettings.Key.openReadOnly) private var openReadOnly = AppSettings.openReadOnlyDefault
    /// Read as launch reads it (`AppSettings.reopenFilesFromLastSession`,
    /// the Mac's `SessionReopenPolicy.shouldReopen(in:)`): unset is on, and
    /// a `-reopenFilesFromLastSession NO` launch argument (a string, which
    /// an `@AppStorage` Bool read as unset, so on) shows off.
    @State private var settingUpOnline = false
    @State private var reopenFilesFromLastSession = AppSettings.reopenFilesFromLastSession
    @AppStorage(AppSettings.Key.styleCheck) private var styleCheck = false
    @AppStorage(AppSettings.Key.readableWidthDefault) private var readableWidthDefault = false
    @AppStorage(AppSettings.Key.useProseFont) private var useProseFont = false
    /// Unset reads as on, as in `AppSettings`.
    @AppStorage(AppSettings.Key.checkSpellingWhileTyping) private var checkSpellingWhileTyping = true
    @AppStorage(AppSettings.Key.checkGrammarInProse) private var checkGrammarInProse = true
    @AppStorage(AppSettings.Key.proseFontName) private var proseFontName = ""
    @AppStorage(AppSettings.Key.proseFontSize) private var proseFontSize = ProseFont.defaultSize
    @State private var styleExtra = ""
    @State private var styleExcept = ""
    @State private var readableColumns = AppSettings.readableColumns
    @State private var ai = AIStore.load()
    @State private var showAutomaticServerNotice = false
    @State private var address = ""
    @State private var testResult: String?
    /// What the server listed at the last Test Connection, to choose from.
    @State private var serverModels: [String] = []
    @State private var testRuns = AIResultCurrency.Latest()
    @StateObject private var models = ModelsModel()

    private var defaultIndentWidth: Int {
        Indentation(usesTabs: indentWithTabs, width: tabWidth > 0 ? tabWidth : 4).width
    }

    private var indentWidthOptions: [Int] {
        Indentation.widths.contains(defaultIndentWidth)
            ? Indentation.widths
            : Indentation.widths + [defaultIndentWidth]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(String(localized: "Font"), selection: $fontName) {
                        ForEach(AppSettings.editorFontChoices(current: fontName), id: \.name) { item in
                            Text(item.title).tag(item.name)
                        }
                    }
                    .accessibilityIdentifier("settings.font")
                    Stepper(value: $fontSize, in: AppSettings.fontSizes, step: 1) {
                        HStack {
                            Text(String(localized: "Font Size"))
                            Spacer()
                            Text(String(localized: "\(Int(fontSize)) pt")).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .accessibilityIdentifier("settings.fontSize")
                    Picker(String(localized: "Theme"), selection: $theme) {
                        ForEach(EditorTheme.allCases, id: \.rawValue) { t in Text(t.displayName).tag(t.rawValue) }
                    }
                    .accessibilityIdentifier("settings.theme")
                    Picker(String(localized: "Default indent"), selection: Binding(
                        get: { indentWithTabs },
                        set: { usesTabs in
                            AppSettings.defaultIndentation = Indentation(usesTabs: usesTabs, width: AppSettings.defaultIndentation.width)
                        }
                    )) {
                        Text(String(localized: "Spaces")).tag(false)
                        Text(String(localized: "Tabs")).tag(true)
                    }
                    .accessibilityLabel(String(localized: "Default indent"))
                    .accessibilityIdentifier("settings.defaultIndent")
                    Picker(String(localized: "Indent width"), selection: Binding(
                        get: { defaultIndentWidth },
                        set: { width in
                            AppSettings.defaultIndentation = Indentation(usesTabs: AppSettings.defaultIndentation.usesTabs, width: width)
                        }
                    )) {
                        ForEach(indentWidthOptions, id: \.self) { width in Text("\(width)").tag(width) }
                    }
                    .accessibilityIdentifier("settings.indentWidth")
                    Toggle(String(localized: "Wrap Lines"), isOn: $wrap)
                    Toggle(String(localized: "Show Line Numbers"), isOn: $lineNumbers)
                        .accessibilityIdentifier("settings.lineNumbers")
                    Toggle(String(localized: "Show invisibles"), isOn: $showInvisibles)
                        .accessibilityIdentifier("settings.showInvisibles")
                    Toggle(String(localized: "Show Context Bar"), isOn: $showContextBar)
                        .accessibilityIdentifier("settings.contextBar")
                    Toggle(String(localized: "Auto-close brackets and quotes"), isOn: $autoCloseBrackets)
                        .accessibilityIdentifier("settings.autoCloseBrackets")
                    Toggle(String(localized: "Highlight occurrences"), isOn: $highlightOccurrences)
                        .accessibilityIdentifier("settings.highlightOccurrences")
                    Toggle(String(localized: "Cedric’s Hints"), isOn: $owlHints)
                    Toggle(String(localized: "Style tips in code"), isOn: $owlStyleTips)
                        .accessibilityIdentifier("settings.styleTips")
                } header: {
                    Text(String(localized: "Editor"))
                } footer: {
                    Text(String(localized: "For new files and files that don't indent yet; a file's own indentation wins."))
                }
                .onChange(of: fontName) { AppSettings.fontName = fontName.isEmpty ? nil : fontName }
                .onChange(of: fontSize) { AppSettings.post() }
                .onChange(of: wrap) { AppSettings.post() }
                .onChange(of: lineNumbers) { AppSettings.post() }
                .onChange(of: showInvisibles) { AppSettings.post() }
                .onChange(of: showContextBar) { AppSettings.post() }
                .onChange(of: autoCloseBrackets) { AppSettings.post() }
                .onChange(of: highlightOccurrences) { AppSettings.post() }
                .onChange(of: owlHints) { AppSettings.post() }
                .onChange(of: owlStyleTips) { AppSettings.post() }
                .onChange(of: theme) { AppSettings.post() }

                Section {
                    Toggle(String(localized: "Save Automatically"), isOn: $saveAutomatically)
                        .accessibilityIdentifier("settings.saveAutomatically")
                    Toggle(String(localized: "Open Files Read-Only"), isOn: $openReadOnly)
                        .accessibilityIdentifier("settings.openReadOnly")
                } header: {
                    Text(String(localized: "Saving"))
                } footer: {
                    Text(String(localized: "Save Automatically on: changes are saved to the file as you work. Off: the file changes only when you tap Save, and closing asks first. Either way, while a file has unsaved changes, Owlink keeps a copy of the text on this device (not in backups) to offer after a crash. Saving the changes, or choosing Don’t Save, deletes the copy. If a save fails and you close anyway, the copy is kept and offered the next time you open the file.\n\nOpen Files Read-Only: files open for reading, and you tap Edit to change them (Done goes back). Files that look binary always open read-only.\n\nOwlink keeps previous versions on this device for up to 7 days: up to 10 recent copies and the version before Owlink first saved after opening or reloading. Automatic saves are copied at most once a minute, and older copies may be removed to limit storage. Restore Previous Version in the document’s menu."))
                }
                .onChange(of: saveAutomatically) { AppSettings.post() }
                .onChange(of: openReadOnly) { AppSettings.post() }

                Section {
                    Toggle(String(localized: "Reopen files from last session"), isOn: Binding(
                        get: { reopenFilesFromLastSession },
                        set: {
                            reopenFilesFromLastSession = AppSettings.setReopenFilesFromLastSession($0, in: AppSettings.defaults)
                            WindowDocuments.settingChanged()
                        }))
                        .accessibilityIdentifier("settings.reopenFilesFromLastSession")
                } footer: {
                    Text(String(localized: "On: the document you had open opens again when Owlink starts, if the file is still there; if it’s gone, Owlink shows the document browser. Off: Owlink starts at the document browser. Unsaved text after a crash is offered either way."))
                }

                Section {
                    Toggle(String(localized: "Use a prose font for Markdown and plain text"), isOn: $useProseFont)
                        .accessibilityIdentifier("settings.useProseFont")
                    Picker(String(localized: "Prose font"), selection: $proseFontName) {
                        Text(String(localized: "System Font (SF Pro)")).tag("")
                        Text(String(localized: "New York (System Serif)")).tag(ProseFont.systemSerif)
                        Section {
                            ForEach(Self.proseFontFamilies, id: \.name) { item in
                                Text(item.family).tag(item.name)
                            }
                        }
                    }
                    .disabled(!useProseFont)
                    .accessibilityIdentifier("settings.proseFont")
                    Stepper(value: $proseFontSize, in: ProseFont.sizeRange, step: 1) {
                        HStack {
                            Text(String(localized: "Prose font size"))
                            Spacer()
                            Text(String(localized: "\(Int(proseFontSize)) pt")).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .disabled(!useProseFont)
                    .accessibilityIdentifier("settings.proseFontSize")
                    Toggle(String(localized: "Check spelling while typing"), isOn: $checkSpellingWhileTyping)
                        .accessibilityIdentifier("settings.checkSpellingWhileTyping")
                    Toggle(String(localized: "Check grammar in prose"), isOn: $checkGrammarInProse)
                        .disabled(!checkSpellingWhileTyping)
                        .accessibilityIdentifier("settings.checkGrammar")
                    Toggle(String(localized: "Style Check"), isOn: $styleCheck)
                        .accessibilityIdentifier("settings.styleCheck")
                    TextField(String(localized: "Also flag"), text: $styleExtra)
                        .disabled(!styleCheck)
                        .accessibilityIdentifier("settings.styleExtra")
                    TextField(String(localized: "Never flag"), text: $styleExcept)
                        .disabled(!styleCheck)
                        .accessibilityIdentifier("settings.styleExceptions")
                    Toggle(String(localized: "Readable Width"), isOn: $readableWidthDefault)
                        .accessibilityIdentifier("settings.readableWidth")
                    Stepper(value: $readableColumns, in: ReadableWidth.columnRange) {
                        HStack {
                            Text(String(localized: "Column Width"))
                            Spacer()
                            Text("\(readableColumns)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .accessibilityIdentifier("settings.readableColumns")
                } header: {
                    Text(String(localized: "Writing"))
                } footer: {
                    Text(String(localized: "Prose fonts apply to Markdown and plain text only; code keeps the monospaced Font Size in Editor. Changing Font Size (zoom) changes both.\n\nSpelling and grammar use the system’s checker: on for Markdown and plain text, off for code and data files. The system marks the whole document, including code blocks in Markdown.\n\nStyle Check points out filler words, redundancies (“past history”) and clichés in Markdown and plain text, one at a time, never in code. Offline, no AI. Off until you turn it on. Separate phrases with commas. Ignore on a hint adds that phrase to Never flag.\n\nReadable Width centers the text in a column while lines wrap. Off until you turn it on. The document menu switches the open file and keeps that choice; this switch is the default for every other file."))
                }
                .onChange(of: useProseFont) { AppSettings.useProseFont = useProseFont }
                .onChange(of: proseFontName) { AppSettings.proseFontName = proseFontName.isEmpty ? nil : proseFontName }
                .onChange(of: proseFontSize) { AppSettings.proseFontSize = proseFontSize }
                .onChange(of: checkSpellingWhileTyping) { AppSettings.post() }
                .onChange(of: checkGrammarInProse) { AppSettings.post() }
                .onChange(of: styleCheck) { AppSettings.post() }
                .onChange(of: styleExtra) { writeStylePhrases() }
                .onChange(of: styleExcept) { writeStylePhrases() }
                .onChange(of: readableWidthDefault) { AppSettings.post() }
                .onChange(of: readableColumns) { AppSettings.readableColumns = readableColumns }

                Section {
                    LabeledContent(String(localized: "Apple Intelligence"), value: AIStatus.appleLine)
                        .accessibilityIdentifier("settings.appleStatus")
                    Picker(String(localized: "Engine"), selection: Binding(get: { ai.backend.usesLocalServer ? .custom : ai.backend },
                                                                           set: { b in
                        // Turned on only in its setup, under the warning.
                        if b == .online { settingUpOnline = true; return }
                        change { $0.selectBackend(b) }
                        if ai.backend.usesLocalServer { address = ai.shownAddress }
                    })) {
                        ForEach([LocalAISettings.Backend.apple, .builtIn, .custom, .online], id: \.self) { b in
                            Text(AIStatus.backendTitle(b)).tag(b)
                        }
                    }
                    .accessibilityIdentifier("settings.engine")
                    Toggle(String(localized: "Use Cedric AI"), isOn: Binding(get: { ai.enabled }, set: { on in
                        if on, ai.backend == .online, !OnlineAccess.isReady(ai, defaults: .standard) { settingUpOnline = true; return }
                        change { $0.enabled = on }
                    }))
                        .accessibilityIdentifier("settings.aiEnabled")
                    Toggle(String(localized: "Check automatically"),
                           isOn: Binding(get: { ai.automaticChecks }, set: setAutomaticChecks))
                        .disabled(!ai.enabled || ai.backend == .online)
                        .accessibilityHint(String(localized: "While on, also when a file opens."))
                        .accessibilityIdentifier("settings.automaticChecks")
                } header: {
                    Text(String(localized: "Cedric AI"))
                } footer: {
                    Text(String(localized: "Off by default. Cedric’s offline hints never need it. Ask Cedric uses Apple Intelligence or the built-in model on this device, or a server on your network if you set one up. Nothing goes to the internet unless you set up an online service, which is off by default and not recommended."))
                    if ai.backend.usesLocalServer {
                        Text(String(localized: "Automatic checks are off by default for servers on your network. Review the notice before turning them on."))
                    }
                }

                if ai.backend == .online { onlineSection }

                if ai.backend.usesLocalServer {
                    Section {
                        TextField("http://192.168.1.20:1234/v1", text: $address)
                            .accessibilityLabel(String(localized: "Server address"))
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { _ = applyAddress() }
                        Button(String(localized: "Test Connection")) { if applyAddress() { test() } }
                        if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
                        if !modelChoices.isEmpty {
                            Picker(String(localized: "Model"), selection: Binding(get: { ai.model ?? "" }, set: { id in
                                change { $0.model = id.isEmpty ? nil : id }
                            })) {
                                Text(String(localized: "Automatic")).tag("")
                                ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                            }
                            .accessibilityIdentifier("settings.serverModel")
                        }
                    } header: {
                        Text(String(localized: "Server on Your Network"))
                    } footer: {
                        Text(LocalAISettings.privacyNote)
                    }
                }

                if ai.backend == .builtIn { builtInSection }

                Section(String(localized: "About")) {
                    LabeledContent(String(localized: "Version"), value: Self.version)
                    Text(String(localized: "Owlink doesn’t collect anything. It uses the network to download a model you ask for, and to reach a server on your network or an online service you set up. Automatic checks send text to your own server only after you confirm, and never to an online service."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(String(localized: "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "Done")) { commitAddressAndDismiss() } } }
            .alert(LocalAISettings.consentTitle(server: automaticServerName),
                   isPresented: $showAutomaticServerNotice) {
                Button(String(localized: "Confirm")) {
                    LocalAISettings.recordServerConsent(in: .standard, for: ai.baseURL)
                    change { $0.automaticChecks = true }
                }
                Button(String(localized: "Cancel"), role: .cancel) { reloadAI() }
            } message: {
                Text(LocalAISettings.consentMessage(server: automaticServerName))
            }
            .sheet(isPresented: $settingUpOnline) {
                OnlineSetupView(settings: ai) { service, address, key in
                    let problem = change { OnlineAccess.setUp(service, address: address, key: key, in: &$0, defaults: .standard) }
                    if problem == nil { test() }
                    return problem
                }
            }
            .sheet(item: $models.confirm) { request in
                ModelLicenceSheet(confirmation: request.confirmation) {
                    models.startIfUnchanged(request.model)
                }
            }
            .alert(String(localized: "Couldn’t load the model license"), isPresented: $models.missingLicence) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(String(localized: "The bundled license text is missing. No download was started."))
            }
            .onAppear {
                address = ai.backend.usesLocalServer ? ai.shownAddress : ""
                if styleExtra.isEmpty { styleExtra = AppSettings.styleCheckExtra.joined(separator: ", ") }
                if styleExcept.isEmpty { styleExcept = AppSettings.styleCheckExceptions.joined(separator: ", ") }
            }
            .onReceive(NotificationCenter.default.publisher(for: AppSettings.changed)) { _ in
                reloadAI()
                // "Ignore this word" appends an exception while this screen is closed
                // or open. Don't overwrite a phrase still being typed.
                let stored = AppSettings.styleCheckExceptions
                if AppSettings.phrases(styleExcept) != stored { styleExcept = stored.joined(separator: ", ") }
            }
        }
    }

    private static let proseFontFamilies: [(family: String, name: String)] = {
        UIFont.familyNames
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .compactMap { family in AppSettings.regularFontName(forFamily: family).map { (family, $0) } }
    }()

    @ViewBuilder private var onlineSection: some View {
        Section {
            LabeledContent(String(localized: "Service"), value: ai.online == .other ? ai.online.company(at: ai.baseURL) : ai.online.title)
            Button(String(localized: "Test Connection")) { test() }
            if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
            if !modelChoices.isEmpty {
                Picker(String(localized: "Model"), selection: Binding(get: { ai.model ?? "" }, set: { id in
                    change { $0.model = id.isEmpty ? nil : id }
                })) {
                    Text(String(localized: "Choose a model")).tag("")
                    ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("settings.onlineModel")
            }
            Button(String(localized: "Change Service or Key…")) { settingUpOnline = true }
                .accessibilityIdentifier("settings.onlineSetUp")
            if OnlineAccess.key(for: ai.baseURL) != nil {
                Button(String(localized: "Remove Key"), role: .destructive) {
                    change { OnlineAccess.remove(from: &$0, defaults: .standard) }
                    testResult = nil
                    serverModels = []
                }
                .accessibilityIdentifier("settings.onlineRemoveKey")
            }
        } header: {
            Text(String(localized: "Online Service"))
        } footer: {
            Text(ai.privacyNoteOnline)
        }
    }

    @ViewBuilder private var builtInSection: some View {
        Section {
            if let reason = BuiltInEngine().unavailableReason {
                Text(reason).foregroundStyle(.secondary).accessibilityIdentifier("settings.builtInStatus")
            }
            ForEach(models.offers) { offer in
                let m = offer.model
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(m.name).foregroundStyle(offer.isGreyed ? .secondary : .primary)
                            Text(m.shortDescription + " · " + m.license + (offer.windowLabel.map { " · " + $0 } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                            if m.id == models.recommendedID {
                                Text(String(localized: "Recommended for this device")).font(.caption).foregroundStyle(.tint)
                            }
                            if let why = offer.reason {
                                Text(why).font(.caption).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("settings.model.needsMore.\(m.id)")
                            }
                        }
                        Spacer()
                        modelButton(offer)
                    }
                    if let f = models.states[m.id]?.fraction { ProgressView(value: f) }
                    if case .failed(let e) = models.states[m.id] { Text(e.message).font(.caption).foregroundStyle(.red) }
                }
            }
            // Off by default: opening a file never loads the model (0.5.3).
            Toggle(String(localized: "Load model at launch"),
                   isOn: Binding(get: { ai.loadModelAtLaunch }, set: { on in change { $0.loadModelAtLaunch = on } }))
                .disabled(!ai.enabled || BuiltInEngine().unavailableReason != nil)
                .accessibilityIdentifier("settings.loadModelAtLaunch")
            Text(LocalAISettings.loadModelAtLaunchNote).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text(String(localized: "Built-in Models"))
        } footer: {
            Text(String(localized: "Downloaded from Hugging Face only when you tap Download, checked against its SHA-256, and kept out of iCloud backups. Runs on this device only.")
                 + "\n" + models.budget.footerLine
                 + " " + String(localized: "Greyed models need more memory than this device allows."))
        }
    }

    @ViewBuilder private func modelButton(_ offer: ModelOffer) -> some View {
        let m = offer.model
        // `BuiltInPlatform.runtime` is nil only where no model runtime is compiled in (the Simulator).
        let download = offer.downloadButton(runtimeAvailable: BuiltInPlatform.runtime != nil)
        switch models.states[m.id] ?? .notDownloaded {
        case .installed:
            Menu(String(localized: "Installed")) {
                // A model that no longer fits (an OS update can shrink the limit) stays, flagged; it can be deleted.
                if !offer.isGreyed { Button(String(localized: "Use This Model")) { change { $0.selectBackend(.builtIn); $0.model = m.id } } }
                Button(String(localized: "Delete"), role: .destructive) { models.delete(m) }
            }
        case .downloading:
            Button(String(localized: "Pause")) { models.pause(m) }
        case .verifying:
            ProgressView()
        case .paused:
            Menu(String(localized: "Paused")) {
                if download != .none { Button(String(localized: "Resume")) { models.resume(m) }.disabled(download == .disabled) }
                // The part already here can be gigabytes (astra-755).
                Button(String(localized: "Delete Download"), role: .destructive) { models.discard(m) }
            }
        case .failed where models.leftAPart(m):
            Menu(String(localized: "Failed")) {
                if download != .none { Button(String(localized: "Try Again")) { models.requestDownload(m) }.disabled(download == .disabled) }
                Button(String(localized: "Delete Download"), role: .destructive) { models.discard(m) }
            }
        case .notDownloaded, .failed:
            // No Download button for a model that can never load here.
            if download != .none { Button(String(localized: "Download")) { models.requestDownload(m) }.disabled(download == .disabled) }
        }
    }

    /// Writes the comma-separated fields when they differ from what is stored.
    private func writeStylePhrases() {
        let extra = AppSettings.phrases(styleExtra)
        if extra != AppSettings.styleCheckExtra { AppSettings.styleCheckExtra = extra }
        let except = AppSettings.phrases(styleExcept)
        if except != AppSettings.styleCheckExceptions { AppSettings.styleCheckExceptions = except }
    }

    /// One change by the user, made to the settings as saved now: another window's Settings may have changed them.
    @discardableResult
    private func change<R>(_ edit: (inout LocalAISettings) -> R) -> R {
        let result = LocalAISettings.change(&ai, in: .standard, load: { AIStore.load(from: $0) }, edit)
        AppSettings.post()
        return result
    }

    /// The AI settings were changed, maybe in another window: show them, but not over an address being typed.
    /// Not while the server notice is up: Confirm is for the server it names.
    private func reloadAI() {
        let now = AIStore.load()
        guard !showAutomaticServerNotice, now != ai else { return }
        func shown(_ s: LocalAISettings) -> String { s.backend.usesLocalServer ? s.shownAddress : "" }
        if address == shown(ai) { address = shown(now) }
        ai = now
    }

    private var automaticServerName: String {
        ai.consentServerName ?? ""
    }

    private func setAutomaticChecks(_ enabled: Bool) {
        if LocalAISettings.shouldShowAutomaticServerNotice(
            backend: ai.backend, automaticChecks: enabled,
            acknowledged: LocalAISettings.hasServerConsent(for: ai.baseURL, in: .standard)) {
            showAutomaticServerNotice = true
            return
        }
        change { $0.automaticChecks = enabled }
    }

    /// The chosen model stays in the list when the server hasn't been asked, or no longer has it.
    private var modelChoices: [String] {
        guard let chosen = ai.model, !chosen.isEmpty, !serverModels.contains(chosen) else { return serverModels }
        return [chosen] + serverModels
    }

    /// False when the typed address was rejected: nothing may be tested then (the old server is not the one typed).
    private func applyAddress() -> Bool {
        switch change({ ServerAddressDraft.commit(address, into: &$0) }) {
        case .applied:
            // A typed password or token goes from the field once it is taken.
            if ServerLogin(LocalAISettings.parseEndpoint(address))?.hasSecret == true { address = ai.shownAddress }
            return true
        case .rejected(let why): testResult = why; return false
        case .unchanged: return true
        }
    }

    /// Done: the address typed in the field counts even if Return was never pressed.
    private func commitAddressAndDismiss() {
        // Asked of the address this window shows, so that an old one left in the field isn't put back.
        var shown = ai
        if case .applied = ServerAddressDraft.commitOnDone(address, into: &shown) {
            change { _ = ServerAddressDraft.commit(address, into: &$0) }
        }
        dismiss()
    }

    private func test() {
        testResult = String(localized: "Testing…")
        serverModels = []
        let engine = AIEngines.engine(for: ai)
        let started = ai
        let run = testRuns.begin()
        Task {
            // The address (or engine) changed while it ran: its answer is the old server's (astra-783).
            let tested = await AIResultCurrency.connectionReport(started: started, now: { ai }, test: { await engine.test(model: started.model) })
            guard testRuns.isLatest(run) else { return }   // a newer test owns the result line (astra F5)
            guard let r = tested else {
                testResult = String(localized: "Your AI settings changed. Test Connection again.")
                return
            }
            if case .serverError(let why)? = r.error, started.backend == .online {
                testResult = why
            } else if let e = r.error {
                testResult = AIStatus.describe(e)
            } else {
                serverModels = r.models.filter { !$0.isEmbedding }.map(\.id)
                testResult = String(localized: "Connected: \(r.models.count) models, \(Int(r.latency * 1000)) ms.")
                if started.backend == .online {
                    if ai.model == nil { testResult? += " " + String(localized: "Choose a model below.") }
                } else if let pick = r.suggested {
                    testResult? += " " + String(localized: "Suggested: \(pick.id).")
                } else if !serverModels.isEmpty, ai.model == nil {
                    testResult? += " " + String(localized: "Cedric picks none of these on his own. Choose a model below.")
                }
            }
        }
    }

    /// "Owlink 0.3.0": the marketing version only. The build number is
    /// for App Store Connect, not for people (TestFlight still shows it).
    static var version: String { "Owlink \(CedricVersion.string)" }
}

extension BuiltInModel: @retroactive Hashable {
    public func hash(into h: inout Hasher) { h.combine(id) }
}

/// The built-in models offered on this device and their download states.
@MainActor
final class ModelsModel: ObservableObject {
    @Published var states: [String: ModelDownloadState] = [:]
    @Published var confirm: ModelLicenceRequest?
    @Published var missingLicence = false
    @Published private(set) var offers: [ModelOffer]
    let budget: DeviceMemoryBudget
    private let catalog: ModelCatalog?
    let recommendedID: String?
    private let store: ModelStore
    private let downloader: ModelDownloader
    private let host: BuiltInModelHost
    private let observation = UUID()

    /// One downloader for each models folder, whatever windows show Settings: with one of its own, a second window
    /// (or Settings opened again) showed a running download as paused, and downloaded it a second time (astra-64).
    private static var downloaders: [String: ModelDownloader] = [:]

    private static func downloader(for store: ModelStore) -> ModelDownloader {
        let key = store.directory.standardizedFileURL.path
        if let known = downloaders[key] { return known }
        let new = ModelDownloader(store: store)
        downloaders[key] = new
        return new
    }

    /// `store`, `host`: tests pass their own.
    init(store: ModelStore = ModelStore(), host: BuiltInModelHost = .shared) {
        self.store = store
        self.host = host
        let downloader = Self.downloader(for: store)
        self.downloader = downloader
        let catalog = ModelCatalog.bundled()
        self.catalog = catalog
        budget = DeviceMemoryBudget.coldLaunch
        offers = catalog?.offers(on: AIStatus.device, budget: budget) ?? []
        recommendedID = catalog?.recommended(on: AIStatus.device, budget: budget)?.id
        Task {
            await downloader.addObserver(observation) { [weak self] id, state in
                Task { @MainActor in self?.states[id] = state }
            }
            // Every catalog model, not only the offered ones: an installed model
            // that is no longer offered keeps its row, with Delete (AA-06).
            var installed: Set<String> = []
            for m in catalog?.models ?? [] {
                let s = await downloader.state(of: m)
                // A running download may have reported something newer meanwhile.
                if states[m.id] == nil { states[m.id] = s }
                if s == .installed { installed.insert(m.id) }
            }
            offers = catalog?.offers(on: AIStatus.device, budget: budget, installed: installed) ?? []
        }
    }

    deinit {
        let (downloader, observation) = (downloader, observation)
        Task { await downloader.removeObserver(observation) }
    }

    func requestDownload(_ m: BuiltInModel) {
        Task {
            let state = await downloader.state(of: m)
            states[m.id] = state
            switch state {
            case .notDownloaded, .failed:
                guard let confirmation = m.licenseConfirmation() else {
                    missingLicence = true
                    return
                }
                confirm = ModelLicenceRequest(model: m, confirmation: confirmation)
            case .paused: await start(m)
            default: break
            }
        }
    }

    func startIfUnchanged(_ m: BuiltInModel) {
        Task {
            let state = await downloader.state(of: m)
            states[m.id] = state
            switch state {
            case .notDownloaded, .failed: await start(m)
            default: break
            }
        }
    }

    func resume(_ m: BuiltInModel) {
        Task {
            let state = await downloader.state(of: m)
            states[m.id] = state
            if case .paused = state { await start(m) }
        }
    }

    private func start(_ m: BuiltInModel) async {
        do { try await downloader.start(m) }
        catch let e as ModelDownloadError { states[m.id] = .failed(e) }
        catch { states[m.id] = .failed(.io(error.localizedDescription)) }
    }

    func pause(_ m: BuiltInModel) { Task { await downloader.pause(m) } }

    func leftAPart(_ m: BuiltInModel) -> Bool { store.failedWithPart(states[m.id] ?? .notDownloaded, m) }

    /// Gives up a paused or failed download: the part already here goes.
    func discard(_ m: BuiltInModel) { Task { await downloader.cancel(m) } }

    func delete(_ m: BuiltInModel) {
        Task {
            // In memory: it goes too, as on the Mac, or its space and memory stay taken for minutes (astra-752).
            if await host.loadedPath == store.fileURL(for: m) { await host.unload() }
            do {
                try await downloader.delete(m)
                states[m.id] = .notDownloaded
            } catch {
                states[m.id] = .failed(.io(error.localizedDescription))
            }
        }
    }
}

/// Settings' host: says when it has gone, however it went.
final class SettingsHost: UIHostingController<SettingsView> {
    var onGone: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            let gone = onGone
            onGone = nil
            gone?()
        }
    }
}
