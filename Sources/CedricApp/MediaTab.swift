import AppKit
import CedricAI
import CedricCore
import CoreMedia

/// AVKit's player view and AVFoundation's player, looked up at run time:
/// linking them would load 300 or more libraries on every launch for
/// tabs most sessions never open. (CoreMedia, for CMTime, is already there
/// through WebKit.) The player is reached by key-value coding and selectors.
@MainActor
enum AVKitRuntime {
    private static var loaded = false

    /// Whether AVKit is in the process (the check: not before a player tab).
    static var isInProcess: Bool { NSClassFromString("AVPlayerView") != nil }

    /// A player for `url` and its view, or nil if AVKit isn't there.
    /// `mimeType`: what the file is, when its name doesn't say so (the
    /// player goes by the extension and fails without one).
    static func makePlayer(_ url: URL, mimeType: String?) -> (view: NSView, player: NSObject)? {
        if !loaded {
            loaded = true
            _ = dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW)
            _ = dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_NOW)
        }
        guard let viewClass = NSClassFromString("AVPlayerView") as? NSView.Type,
              let asset = make("AVURLAsset", "URLAssetWithURL:options:", url as NSURL,
                               options(mimeType: mimeType)),
              let item = make("AVPlayerItem", "playerItemWithAsset:", asset),
              let player = make("AVPlayer", "playerWithPlayerItem:", item) else { return nil }
        let view = viewClass.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.setValue(player, forKey: "player")
        view.setValue(true, forKey: "showsFullScreenToggleButton")
        view.setValue(true, forKey: "allowsPictureInPicturePlayback")
        return (view, player)
    }

    /// The asset option saying what a file is. The key's value isn't its
    /// name, so it is read from the framework.
    private static func options(mimeType: String?) -> NSDictionary? {
        guard let mimeType, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AVURLAssetOverrideMIMETypeKey") else { return nil }
        return [symbol.load(as: NSString.self): mimeType]
    }

    /// `[className selector]`: one of AVFoundation's factory methods.
    private static func make(_ className: String, _ selector: String, _ a: NSObject, _ b: NSObject? = nil) -> NSObject? {
        guard let cls = NSClassFromString(className) as? NSObject.Type else { return nil }
        return (cls as AnyObject).perform(NSSelectorFromString(selector), with: a, with: b)?.takeUnretainedValue() as? NSObject
    }

    /// A CMTime property ("duration", "currentTime") in seconds; nil when it isn't a number yet.
    static func seconds(_ object: NSObject?, _ key: String) -> Double? {
        guard let v = object?.value(forKey: key) as? NSValue else { return nil }
        var t = CMTime.invalid
        v.getValue(&t, size: MemoryLayout<CMTime>.size)
        let s = CMTimeGetSeconds(t)
        return s.isFinite ? s : nil
    }

    static func seek(_ player: NSObject, to seconds: Double) {
        let sel = NSSelectorFromString("seekToTime:")
        guard player.responds(to: sel), let imp = player.method(for: sel) else { return }
        typealias Seek = @convention(c) (NSObject, Selector, CMTime) -> Void
        unsafeBitCast(imp, to: Seek.self)(player, sel, CMTimeMakeWithSeconds(seconds, preferredTimescale: 600))
    }
}

/// Calls back on the main thread when an object's key changes.
private final class KeyWatch: NSObject {
    private let object: NSObject
    private let key: String
    private let changed: @MainActor () -> Void

    init(_ object: NSObject, _ key: String, _ changed: @escaping @MainActor () -> Void) {
        self.object = object
        self.key = key
        self.changed = changed
        super.init()
        object.addObserver(self, forKeyPath: key, options: [.initial], context: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let changed = changed
        DispatchQueue.main.async { MainActor.assumeIsolated { changed() } }
    }

    deinit { object.removeObserver(self, forKeyPath: key) }
}

/// One audio or video tab: macOS's own player (AVPlayerView: play, scrub,
/// volume, speed, full screen, Picture in Picture), in a window tabbed with
/// the editor's. The file's codec, size and tags are at its left. It opens paused, keeps playing while another tab is in
/// front, and stops when it closes. Never writes to the file.
///
/// Launch speed: AVKit is loaded, and the player made, only when the tab is
/// first shown.
///
/// Transcribe (the button under the player, or File › Transcribe to Text)
/// turns the speech in it into text on this Mac (MediaTranscriber), at the
/// left of the player, which stays usable meanwhile. The transcript is in
/// the session until it is saved, and closing the tab asks first.
@MainActor
final class MediaTabController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ViewerTab {
    let id: UUID
    var fileURL: URL
    private(set) var isLoaded = false
    private(set) var playerView: NSView?
    private(set) var player: NSObject?
    /// Why the file can't be played; nil while it can.
    private(set) var message: String?
    private(set) var isReady = false
    private var format: MediaFormat?
    private let state: MediaTabState
    private var statusWatch: KeyWatch?
    private var fileModified: Date?
    private var messageLabel: NSTextField?
    private let body = NSView()
    /// The codec, size and tags beside the player.
    private(set) lazy var details = DetailsBody(content: body)
    private var detailsRead: Task<Void, Never>?
    let statusBar = StatusBar()
    private var appearanceObserver: NSObjectProtocol?
    /// Transcribe, or Cancel while it runs. Hidden where macOS can't.
    let transcribeButton = NSButton(title: String(localized: "Transcribe"), target: nil, action: nil)
    let transcribeNote = NSTextField(labelWithString: "")
    private(set) var transcription: Task<Void, Never>?
    /// What was said, once transcribed.
    private(set) var transcript: Transcript?
    /// Checks: the answer to "save the transcript?", and where to save it, without showing a panel.
    static var answerForChecks: NSApplication.ModalResponse?
    static var saveURLForChecks: URL?
    /// Why the last transcription gave no text (checks).
    private(set) var transcriptionProblem: String?
    /// Checks: instead of MediaTranscriber.
    static var transcriberForChecks: (@Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Transcript)?
    /// Checks: instead of SpeakerFinder and its model.
    static var speakersForChecks: (@Sendable (URL) async throws -> [SpeakerTurn])?
    /// Checks: one in a folder of their own.
    static var speakerModel = SpeakerModel()

    var onClose: ((MediaTabController) -> Void)?

    init(fileURL: URL, id: UUID = UUID(), state: MediaTabState = MediaTabState()) {
        self.id = id
        self.fileURL = fileURL
        self.state = state
        transcript = state.transcript
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "CedricEditor"
        window.minSize = NSSize(width: 420, height: 240)
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        for b in [statusBar.languageButton, statusBar.encodingButton, statusBar.lineEndingButton] { b.isHidden = true }
        transcribeButton.bezelStyle = .rounded
        transcribeButton.controlSize = .small
        transcribeButton.target = self
        transcribeButton.action = #selector(transcribeButtonPressed(_:))
        transcribeNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        transcribeNote.textColor = .secondaryLabelColor
        transcribeNote.lineBreakMode = .byTruncatingTail
        transcribeNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The note takes the spare width, so the button stays at the left.
        transcribeNote.setContentHuggingPriority(.init(1), for: .horizontal)
        transcribeButton.setContentHuggingPriority(.required, for: .horizontal)
        let bar = NSStackView(views: [transcribeButton, transcribeNote])
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.alignment = .centerY
        bar.isHidden = !Self.canTranscribe
        let stack = NSStackView(views: [details, bar, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        details.setContentHuggingPriority(.init(1), for: .vertical)
        details.transcript.onTime = { [weak self] seconds in
            if let player = self?.player { AVKitRuntime.seek(player, to: seconds) }
        }
        details.transcript.onSpeaker = { [weak self] in self?.askForName(of: $0) }
        details.transcript.speakersButton.target = self
        details.transcript.speakersButton.action = #selector(findSpeakers(_:))
        details.transcript.saveButton.target = self
        details.transcript.saveButton.action = #selector(saveDocumentAs(_:))
        window.contentView = stack
        window.title = fileURL.lastPathComponent
        window.representedURL = fileURL
        window.tab.toolTip = fileURL.path
        statusBar.position.stringValue = String(localized: "Audio or video")
        applyAppearance()
        appearanceObserver = NotificationCenter.default.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var palette: EditorPalette { Settings.shared.palette(for: window?.effectiveAppearance) }

    func applyAppearance() {
        window?.appearance = Settings.shared.windowAppearance
        statusBar.background = NSColor(hex: palette.statusBar)
        body.wantsLayer = true
        body.layer?.backgroundColor = NSColor(hex: palette.gutterBackground).cgColor
        details.panel.apply(palette)
        details.transcript.apply(palette)
    }

    // MARK: Loading

    func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        showTranscript()
        load(at: state.time)
    }

    /// Makes the player, at `time`, paused.
    private func load(at time: Double?) {
        unload()
        fileModified = modificationDate
        format = detectFormat()
        if format?.isPlayable == false {
            showMessage(String(localized: "“\(fileURL.lastPathComponent)” can’t be played: Ogg audio needs macOS 15.4 or later."))
            return
        }
        let named = MediaFormat.forExtension(fileURL.lastPathComponent)
        guard let made = AVKitRuntime.makePlayer(fileURL, mimeType: format == named ? nil : format?.mimeType) else {
            showMessage(String(localized: "macOS’s player isn’t available, so “\(fileURL.lastPathComponent)” can’t be played."))
            return
        }
        made.view.frame = body.bounds
        made.view.autoresizingMask = [.width, .height]
        body.addSubview(made.view)
        playerView = made.view
        player = made.player
        if let time { AVKitRuntime.seek(made.player, to: time) }
        // Space plays and pauses.
        window?.makeFirstResponder(made.view)
        if let item = made.player.value(forKey: "currentItem") as? NSObject {
            statusWatch = KeyWatch(item, "status") { [weak self, weak item] in
                guard let self, let item, item === self.player?.value(forKey: "currentItem") as? NSObject else { return }
                self.itemStatusChanged(item)
            }
        }
    }

    /// AVPlayerItem.Status: 0 unknown, 1 ready to play, 2 failed.
    private func itemStatusChanged(_ item: NSObject) {
        switch item.value(forKey: "status") as? Int {
        case 1:
            isReady = true
            transcribeButton.isEnabled = true
            let size = (item.value(forKey: "presentationSize") as? NSValue)?.sizeValue ?? .zero
            var parts = [size.width > 0 ? String(localized: "Video") : String(localized: "Audio")]
            if let f = format { parts.append(f.displayName) }
            if size.width > 0 { parts.append("\(Int(size.width))×\(Int(size.height))") }
            let seconds = AVKitRuntime.seconds(item, "duration")
            let bytes = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            if let d = seconds.flatMap(MediaInfoText.duration) { parts.append(d) }
            if let bytes { parts.append(ImageInfoText.fileSize(bytes)) }
            statusBar.position.stringValue = parts.joined(separator: " · ")
            if size.width > 0 {
                details.show(videoDetails(item, size).rows(format: format, seconds: seconds, fileBytes: bytes), palette: palette)
            } else {
                showDetails(of: item, seconds: seconds, fileBytes: bytes)
            }
        case 2:
            let name = fileURL.lastPathComponent
            unload()
            showMessage(String(localized: "“\(name)” can’t be played. It may be damaged, protected, or in a format macOS doesn’t play."))
        default: break
        }
    }

    /// An audio file has no picture: its details go at the left of the
    /// player. Read off the main thread; what can't be read is left out.
    private func showDetails(of item: NSObject, seconds: Double?, fileBytes: Int64?) {
        let url = fileURL, format = format
        detailsRead?.cancel()
        detailsRead = Task { [weak self, weak item] in
            let read = await Task.detached(priority: .userInitiated) { AudioDetails.read(url, format: format) }.value
            guard let self, let item, !Task.isCancelled, item === self.player?.value(forKey: "currentItem") as? NSObject else { return }
            self.details.show((read ?? AudioDetails()).rows(format: format, seconds: seconds, fileBytes: fileBytes), palette: self.palette, minimumWidth: 640)
        }
    }

    /// The movie's codecs and frame rate, from the tracks the player has
    /// already loaded.
    private func videoDetails(_ item: NSObject, _ size: NSSize) -> VideoDetails {
        var d = VideoDetails(width: Int(size.width), height: Int(size.height))
        let tracks = (item.value(forKey: "tracks") as? [NSObject] ?? []).compactMap { $0.value(forKey: "assetTrack") as? NSObject }
        func first(_ type: String) -> NSObject? { tracks.first { $0.value(forKey: "mediaType") as? String == type } }
        func format(_ track: NSObject) -> CMFormatDescription? {
            guard let all = track.value(forKey: "formatDescriptions") as? [AnyObject], let one = all.first,
                  CFGetTypeID(one) == CMFormatDescriptionGetTypeID() else { return nil }
            return unsafeDowncast(one, to: CMFormatDescription.self)
        }
        if let picture = first("vide") {
            d.setPicture(format(picture), frameRate: (picture.value(forKey: "nominalFrameRate") as? NSNumber)?.doubleValue ?? 0,
                         bitRate: (picture.value(forKey: "estimatedDataRate") as? NSNumber)?.doubleValue ?? 0)
        }
        if let sound = first("soun") { d.setSound(format(sound)) }
        return d
    }

    private func detectFormat() -> MediaFormat? {
        var prefix = Data()
        if let h = try? FileHandle(forReadingFrom: fileURL) {
            prefix = (try? h.read(upToCount: DocumentKind.prefixLength)) ?? Data()
            try? h.close()
        }
        return MediaFormat.detect(prefix) ?? MediaFormat.forExtension(fileURL.lastPathComponent)
    }

    private func showMessage(_ text: String) {
        message = text
        let label = NSTextField(wrappingLabelWithString: text)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 15)
        label.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
        messageLabel = label
    }

    /// Stops playback and lets the player go.
    private func unload() {
        transcribeButton.isEnabled = false
        statusWatch = nil
        isReady = false
        message = nil
        messageLabel?.removeFromSuperview()
        messageLabel = nil
        pause()
        playerView?.setValue(nil, forKey: "player")
        playerView?.removeFromSuperview()
        playerView = nil
        detailsRead?.cancel()
        detailsRead = nil
        details.show([], palette: palette)
        player = nil
    }

    // MARK: Playback

    var isPlaying: Bool { (player?.value(forKey: "rate") as? Double ?? 0) != 0 }
    /// Where playback is, in seconds.
    var time: Double? { AVKitRuntime.seconds(player, "currentTime") }

    func play() { player?.perform(NSSelectorFromString("play")) }
    func pause() { player?.perform(NSSelectorFromString("pause")) }

    private var modificationDate: Date? {
        var url = fileURL
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Another app changed the file: read it again at the same place. Not
    /// while it plays; the next look finds it.
    func reloadIfChangedOnDisk() {
        guard isLoaded, !isPlaying, let known = fileModified, let mod = modificationDate, mod != known else { return }
        // What is being made is of the old sound, and so is the transcript, which stays: it may be the only copy (hunt30-04).
        transcription?.cancel()
        if transcript != nil {
            transcript?.isOfEarlierRecording = true
            showTranscript()
            transcriptChanged()
        }
        load(at: time)
    }

    var sessionTab: SessionTab {
        SessionTab(id: id, path: fileURL.path, untitledName: nil, media: MediaTabState(time: player == nil ? state.time : time, transcript: transcript))
    }

    // MARK: Transcribing

    static var canTranscribe: Bool { MediaTranscriber.isSupportedOS || transcriberForChecks != nil }

    @objc private func transcribeButtonPressed(_ sender: Any?) {
        if let transcription { transcription.cancel(); return }
        guard mayLoseTranscript(String(localized: "Transcribing again replaces it."), without: String(localized: "Replace")) else { return }
        startTranscribing()
    }

    /// File › Transcribe to Text (Open as Text's place in the menu). Once
    /// there is a transcript: that, in a new untitled tab, to edit.
    @objc func openAsText(_ sender: Any?) {
        guard let transcript else { startTranscribing(); return }
        let base = (fileURL.lastPathComponent as NSString).deletingPathExtension
        (NSApp.delegate as? AppDelegate)?.openExtractedText(transcript.text, named: Self.transcriptName(base), asFileNamed: "transcript.txt")
        // That tab holds the text now, and keeps it as any unsaved text.
        self.transcript?.isUnsaved = false
        transcriptChanged()
    }

    static func transcriptName(_ base: String) -> String { String(localized: "\(base) (transcript)") }

    private func startTranscribing() {
        guard Self.canTranscribe, isReady, transcription == nil else { NSSound.beep(); return }
        transcriptionProblem = nil
        transcribeButton.title = String(localized: "Cancel")
        transcribeNote.stringValue = String(localized: "Getting ready to transcribe…")
        let url = fileURL, mimeType = mimeType
        transcription = Task { [weak self] in
            let result: Result<Transcript, any Error>
            do { result = .success(try await Self.transcribe(url, mimeType: mimeType, tab: self)) } catch { result = .failure(error) }
            self?.finishTranscription(Task.isCancelled ? .failure(CancellationError()) : result, url: url)
        }
    }

    /// What the file is, when its name says something else.
    private var mimeType: String? { format == MediaFormat.forExtension(fileURL.lastPathComponent) ? nil : format?.mimeType }

    private static func transcribe(_ url: URL, mimeType: String?, tab: MediaTabController?) async throws -> Transcript {
        let progress: @Sendable (Double) -> Void = { [weak tab] done in
            DispatchQueue.main.async { MainActor.assumeIsolated { tab?.showProgress(done) } }
        }
        if let fake = transcriberForChecks { return try await fake(url, progress) }
        let locale: Locale
        switch await MediaTranscriber.availability() {
        case .ready(let l): locale = l
        case .needsDownload(let l):
            guard await tab?.askToDownload(l) == true else { throw CancellationError() }
            tab?.transcribeNote.stringValue = String(localized: "Downloading the speech model from Apple…")
            try await MediaTranscriber.download(l)
            locale = l
        case .osTooOld: throw Problem(text: String(localized: "Transcribing needs macOS 26 or later on Apple silicon."))
        case .unsupportedDevice: throw Problem(text: String(localized: "This Mac can’t transcribe speech."))
        case .unsupportedLanguage: throw Problem(text: String(localized: "macOS can’t transcribe any of your preferred languages (System Settings › General › Language & Region)."))
        }
        try Task.checkCancellation()
        return try await MediaTranscriber.transcribe(url, mimeType: mimeType, locale: locale, progress: progress)
    }

    private struct Problem: Error { let text: String }

    private func showProgress(_ done: Double) {
        guard transcription != nil else { return }
        transcribeNote.stringValue = String(localized: "Transcribing on this Mac, \(Int(done * 100))%")
    }

    /// The model is the only thing that ever comes over the network; ask first.
    private func askToDownload(_ locale: Locale) async -> Bool {
        let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        let a = NSAlert()
        a.messageText = String(localized: "Download the speech model for \(language)?")
        a.informativeText = String(localized: "macOS gets it from Apple once. Transcribing then happens on this Mac, and your recording isn’t sent anywhere.")
        a.addButton(withTitle: String(localized: "Download"))
        a.addButton(withTitle: String(localized: "Cancel"))
        guard let window, window.isVisible else { return false }
        return await a.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    private func finishTranscription(_ result: Result<Transcript, any Error>, url: URL) {
        transcription = nil
        showTranscribeTitle()
        transcribeNote.stringValue = ""
        let name = url.lastPathComponent
        let problem: String
        switch result {
        case .success(let words) where !words.isEmpty:
            transcript = words
            showTranscript()
            transcriptChanged()
            // The words are there already; the names follow, once someone has asked for them before.
            if Self.hasSpeakerModel { findSpeakers(nil) }
            return
        case .success: problem = String(localized: "No speech was found in “\(name)”.")
        case .failure(is CancellationError): return
        case .failure(let e as Problem): problem = e.text
        case .failure(TranscriptionError.noAudio): problem = String(localized: "“\(name)” has no sound to transcribe.")
        case .failure(let e as TranscriptionError) where e == .unreadable: problem = String(localized: "The sound in “\(name)” couldn’t be read.")
        case .failure(let e): problem = String(localized: "“\(name)” couldn’t be transcribed (\(e.localizedDescription)).")
        }
        tell(problem)
    }

    private func tell(_ problem: String) {
        transcriptionProblem = problem
        let a = NSAlert()
        a.messageText = problem
        if let window, window.isVisible { a.beginSheetModal(for: window) }
    }

    // MARK: Who speaks

    private static var hasSpeakerModel: Bool { speakersForChecks != nil || speakerModel.isInstalled }

    /// Speaker Names: labels the transcript's lines. The first time, it asks
    /// before it gets the model. The transcript stays as it is meanwhile, and
    /// if anything goes wrong.
    @objc private func findSpeakers(_ sender: Any?) {
        guard transcription == nil, isReady, let words = transcript, words.speakers == nil, words.isOfEarlierRecording != true else { NSSound.beep(); return }
        transcriptionProblem = nil
        transcribeButton.title = String(localized: "Cancel")
        details.transcript.speakersButton.isEnabled = false
        let url = fileURL, mimeType = mimeType
        transcription = Task { [weak self] in
            let result: Result<Transcript, any Error>
            do { result = .success(try await Self.label(words, url, mimeType: mimeType, tab: self)) } catch { result = .failure(error) }
            self?.finishSpeakers(Task.isCancelled ? .failure(CancellationError()) : result)
        }
    }

    private static func label(_ words: Transcript, _ url: URL, mimeType: String?, tab: MediaTabController?) async throws -> Transcript {
        if !hasSpeakerModel { try await getSpeakerModel(for: tab) }
        var words = words
        if words.segments.isEmpty {
            // From an earlier session, which keeps the text but not each word's time.
            words = try await transcribe(url, mimeType: mimeType, tab: tab)
        }
        let say: @Sendable (Double) -> Void = { [weak tab] done in
            DispatchQueue.main.async { MainActor.assumeIsolated { tab?.note(String(localized: "Finding who speaks on this Mac, \(Int(done * 100))%")) } }
        }
        say(0)
        if let fake = speakersForChecks { return words.labeled(try await fake(url)) }
        return words.labeled(try await SpeakerFinder.turns(in: url, mimeType: mimeType, model: speakerModel, progress: say))
    }

    private static func getSpeakerModel(for tab: MediaTabController?) async throws {
        let model = speakerModel
        guard let window = tab?.window, window.isVisible else { throw CancellationError() }
        let a = NSAlert()
        a.messageText = String(localized: "Download the speaker model?")
        a.informativeText = String(localized: "Owlink gets it from huggingface.co once (\(ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file))). It tells voices apart on this Mac, and your recording isn’t sent anywhere.")
        a.addButton(withTitle: String(localized: "Download"))
        a.addButton(withTitle: String(localized: "Cancel"))
        guard await a.beginSheetModal(for: window) == .alertFirstButtonReturn else { throw CancellationError() }
        do {
            try await model.download { [weak tab] done in
                DispatchQueue.main.async { MainActor.assumeIsolated { tab?.note(String(localized: "Downloading the speaker model, \(Int(done * 100))%")) } }
            }
        } catch let e as ModelDownloadError {
            throw Problem(text: String(localized: "The speaker model couldn’t be downloaded.") + " " + e.message)
        }
    }

    /// Beside the button, while something runs.
    private func note(_ text: String) {
        if transcription != nil { transcribeNote.stringValue = text }
    }

    private func finishSpeakers(_ result: Result<Transcript, any Error>) {
        transcription = nil
        details.transcript.speakersButton.isEnabled = true
        transcribeNote.stringValue = ""
        defer { showTranscribeTitle() }
        switch result {
        case .success(let new) where new.speakers?.isEmpty == false:
            transcript = new
            showTranscript()
            transcriptChanged()
        case .success:
            transcript?.speakers = []
            showTranscript()
            transcriptChanged()
            transcribeNote.stringValue = String(localized: "One speaker, so no names are needed.")
        case .failure(is CancellationError): break
        case .failure(let e as Problem): tell(e.text)
        case .failure(let e): tell(String(localized: "The speakers couldn’t be told apart (\(e.localizedDescription)). The transcript is unchanged."))
        }
    }

    private func askForName(of speaker: Int) {
        guard let window, window.isVisible, window.attachedSheet == nil, let transcript, transcript.speakers?.indices.contains(speaker) == true else { return }
        let a = NSAlert()
        a.messageText = String(localized: "Who is \(transcript.name(speaker))?")
        a.informativeText = String(localized: "The name changes everywhere in this transcript.")
        let field = NSTextField(string: transcript.name(speaker))
        field.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        field.setAccessibilityLabel(String(localized: "Name"))
        a.accessoryView = field
        a.addButton(withTitle: String(localized: "Rename"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            self.transcript?.rename(speaker, to: field.stringValue)
            self.showTranscript()
            self.transcriptChanged()
        }
    }

    // MARK: The transcript

    private func showTranscribeTitle() {
        transcribeButton.title = transcript == nil ? String(localized: "Transcribe") : String(localized: "Transcribe Again")
    }

    private func showTranscript() {
        details.show(transcript, palette: palette)
        window?.isDocumentEdited = transcript?.isUnsaved == true
        if transcription == nil { showTranscribeTitle() }
    }

    private func transcriptChanged() {
        window?.isDocumentEdited = transcript?.isUnsaved == true
        (NSApp.delegate as? AppDelegate)?.scheduleSessionSave()
    }

    /// The transcript as a text file, beside the recording unless another
    /// place is picked. False when it wasn't saved.
    @discardableResult
    private func saveTranscript() -> Bool {
        guard let transcript else { NSSound.beep(); return false }
        let url: URL
        if DevEnvironment.checksEnabled, let known = Self.saveURLForChecks {
            url = known
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = Self.transcriptName((fileURL.lastPathComponent as NSString).deletingPathExtension) + ".txt"
            panel.directoryURL = fileURL.deletingLastPathComponent()
            panel.isExtensionHidden = false
            guard panel.runModal() == .OK, let picked = panel.url else { return false }
            url = picked
        }
        do {
            // Never over the recording itself.
            guard url.standardizedFileURL != fileURL.standardizedFileURL else { throw CocoaError(.fileWriteFileExists) }
            try DocumentWrite.write(Data(transcript.text.utf8), to: url)
        } catch {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = String(localized: "The transcript couldn’t be saved.")
            a.informativeText = error.localizedDescription
            if !DevEnvironment.checksEnabled { a.runModal() }
            return false
        }
        self.transcript?.isUnsaved = false
        transcriptChanged()
        return true
    }

    /// Asks before an unsaved transcript goes. True when it may.
    private func mayLoseTranscript(_ why: String, without: String) -> Bool {
        guard transcript?.isUnsaved == true else { return true }
        let a = NSAlert()
        a.messageText = String(localized: "Save the transcript of “\(fileURL.lastPathComponent)”?")
        a.informativeText = why
        a.addButton(withTitle: String(localized: "Save…"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.addButton(withTitle: without)
        window?.makeKeyAndOrderFront(nil)
        let known = DevEnvironment.checksEnabled ? Self.answerForChecks : nil
        switch known ?? a.runModal() {
        case .alertFirstButtonReturn: return saveTranscript()
        case .alertThirdButtonReturn:
            // Still on the closed list, but it no longer counts as unsaved.
            transcript?.isUnsaved = false
            transcriptChanged()
            return true
        default: return false
        }
    }

    // MARK: Window

    @objc func openInDefaultApp(_ sender: Any?) {
        pause()
        AppDelegate.openInDefaultApp(fileURL)
    }

    @objc func closeWindow(_ sender: Any?) {
        guard let w = window else { return }
        (NSApp.delegate as? AppDelegate)?.closeDocumentWindows(in: w)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Quitting keeps the transcript in the session, so only a tab's own close asks.
        (NSApp.delegate as? AppDelegate)?.shouldCloseDocumentWindow(sender)
            ?? mayLoseTranscript(String(localized: "It isn’t in a file yet."), without: String(localized: "Don’t Save"))
    }

    func windowWillClose(_ notification: Notification) {
        appearanceObserver.map { NotificationCenter.default.removeObserver($0) }
        appearanceObserver = nil
        onClose?(self)
        transcription?.cancel()
        unload()
        details.stop()
        window?.delegate = nil
        window?.contentView = NSView()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        loadIfShown()
        (NSApp.delegate as? AppDelegate)?.viewerTabShown(self)
        (NSApp.delegate as? AppDelegate)?.folderSidebarFollow(self)
    }
    func windowDidBecomeMain(_ notification: Notification) { loadIfShown() }
    func windowDidChangeOcclusionState(_ notification: Notification) { loadIfShown() }

    private func loadIfShown() {
        guard !isLoaded else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isLoaded, let w = self.window, w.isVisible,
                  w.tabGroup.map({ $0.selectedWindow === w }) ?? true else { return }
            self.ensureLoaded()
        }
    }

    // MARK: Menus

    @objc func toggleFileDetails(_ sender: Any?) { Settings.shared.showFileDetails.toggle() }

    @objc func pickLanguageMenu(_ sender: Any?) {}
    @objc func pickEncodingMenu(_ sender: Any?) {}
    @objc func pickLineEndingMenu(_ sender: Any?) {}
    @objc func togglePreview(_ sender: Any?) {}
    @objc func showReplace(_ sender: Any?) {}
    @objc func saveDocument(_ sender: Any?) { saveTranscript() }
    @objc func saveDocumentAs(_ sender: Any?) { saveTranscript() }
    @objc func findInFilesMenu(_ sender: Any?) {}
    @objc func zoomIn(_ sender: Any?) {}
    @objc func zoomOut(_ sender: Any?) {}
    @objc func zoomReset(_ sender: Any?) {}

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        if action == #selector(saveDocument(_:)) { return transcript?.isUnsaved == true }
        if action == #selector(saveDocumentAs(_:)) { return transcript != nil }
        if PDFTabController.disabledHere.contains(action) { item.state = .off; return false }
        switch action {
        case #selector(toggleFileDetails(_:)): return details.validate(item)
        case #selector(openAsText(_:)):
            item.title = transcript == nil ? String(localized: "Transcribe to Text") : String(localized: "Open Transcript in New Tab")
            if transcript != nil { return true }
            return Self.canTranscribe && isReady && transcription == nil
        case #selector(openInDefaultApp(_:)):
            item.title = AppDelegate.openInTitle(fileURL)
            return AppDelegate.defaultApp(for: fileURL) != nil
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomReset(_:)): return false
        default: return true
        }
    }
}

// MARK: - App: opening player tabs

extension AppDelegate {
    /// Opens an audio or video file in a player tab, or focuses the tab that has it.
    @discardableResult
    func openMedia(_ url: URL) -> MediaTabController? {
        let std = url.standardizedFileURL
        if let existing = mediaTabs.first(where: { $0.fileURL.standardizedFileURL == std }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let blank = replaceableBlankTab
        let tab = makeMediaTab(MediaTabController(fileURL: std))
        tab.ensureLoaded()
        blank?.window?.close()
        noteRecent(std)
        return tab
    }

    @discardableResult
    func makeMediaTab(_ tab: MediaTabController, in group: NSWindow? = nil, newWindow: Bool = false, show: Bool = true,
                      tabIndex: Int? = nil) -> MediaTabController {
        tab.onClose = { [weak self] t in
            self?.releaseWaiters(for: t.id)
            guard let self, !self.terminating else { return }
            let last = self.isClosingLastDocument(t.window)
            self.mediaTabs.removeAll { $0 === t }
            self.rememberClosedViewer(t)
            if last { self.quitAfterLastClose() }
        }
        mediaTabs.append(tab)
        if let window = tab.window { placeViewerWindow(window, in: group, newWindow: newWindow, show: show, tabIndex: tabIndex) }
        return tab
    }
}
