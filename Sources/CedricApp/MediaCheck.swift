import AppKit
import CedricAI
import CedricCore

/// `CEDRIC_CHECK=media` (tools-check): a sound (a WAV written here), a
/// small movie and a damaged MP4, opened in the running app. AVKit isn't
/// loaded before the first player tab; a tab opens paused, plays, keeps
/// its place in the session, and stops when it closes; a text file with a
/// sound's name opens in the editor; no file is written.
@MainActor
extension DevChecks {
    /// 3 seconds of silence: 8 kHz, 16-bit, mono.
    private static var silence: Data {
        func le(_ n: UInt32, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        let count: UInt32 = 8_000 * 2 * 3
        var b = Array("RIFF".utf8) + le(36 + count, 4) + Array("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2)
        b += le(8_000, 4) + le(16_000, 4) + le(2, 2) + le(16, 2) + Array("data".utf8) + le(count, 4)
        return Data(b) + Data(count: Int(count))
    }

    /// 2 seconds of a 64×48 H.264 test pattern.
    private static let clip = Data(base64Encoded: "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANnbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAB9AAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAArZ0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAB9AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAEAAAAAwAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAfQAAAQAAABAAAAAAIubWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAoAAAAUABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAAB2W1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAZlzdGJsAAAAwXN0c2QAAAAAAAAAAQAAALFhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAMABIAAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAAN2F2Y0MBZAAK/+EAGWdkAAqscgREewEQAAADABAAAAMAoPEiWEYBAAdo6EODksiw/fj4AAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAABQwAAAAAAAAABhzdHRzAAAAAAAAAAEAAAAKAAAIAAAAABRzdHNzAAAAAAAAAAEAAAABAAAAOGN0dHMAAAAAAAAABQAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAoAAAABAAAAPHN0c3oAAAAAAAAAAAAAAAoAAAPwAAAAfAAAAEsAAAANAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAAFHN0Y28AAAAAAAAAAQAAA5cAAAA9dWR0YQAAADVtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAAhpbHN0AAAACGZyZWUAAAUUbWRhdAAAAq8GBf//q9xF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjUgcjMyMjIgYjM1NjA1YSAtIEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjUgLSBodHRwOi8vd3d3LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0xIHJlZj0xNiBkZWJsb2NrPTE6MDowIGFuYWx5c2U9MHgzOjB4MTMzIG1lPXVtaCBzdWJtZT0xMCBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3JhbmdlPTI0IGNocm9tYV9tZT0xIHRyZWxsaXM9MiA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz04IGJfcHlyYW1pZD0yIGJfYWRhcHQ9MiBiX2JpYXM9MCBkaXJlY3Q9MyB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWlnaHRwPTIga2V5aW50PTEwMCBrZXlpbnRfbWluPTUgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD02MCByYz1jcmYgbWJ0cmVlPTEgY3JmPTQwLjAgcWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjAwAIAAAAE5ZYiBAH/RVinYOB5z8nYkxkDpuTY0lm46pVZ8uwTMnFYVePiBG0JhV3jijpJ9cQAFSjOPkAeX8ElHinAH2OkUmyu2V36csE+IZfjN2xlryJl/VDQcBJkEhNQfji9H5XMJlOpN4WFxpFj1cgWABQtqLeY+/eiQk8cA2rHiMmZV7a4WA1k5rzLBYQjN8aWC1/OiaxaEbggGACswR6cuTIRIjhfNX3Rsd43Za6KOlaUugpDnRVmlhKX5EhRLfLrh24l4UBU20tn+hO0Dt+6K4r4kH4aWwe4BO5beMnVSbr41obVjy//F+T1szRS8r7LmfSUsZQeip02Z9CUELn4xfd4YUk5jK/I33ezoMUR4IL/EPzmTA658iN1hQA+p+EmQ8VGvDLpiZUYNmF4aC+uD4Qf4NT+aFpoc/9PpsQAAAHhBmgktiM/L+pNX3v/U8gLGgwGNnI3NSjwQRfkxiIQ52l6EZ6H6MrY6vAVJMBbKDvRLG4s+HQi8W9qP7lwuelLzE2SRNTIgsgAoGcah4RN9ezjScwV69LSLAr+SVQ789UaCE6AdifSuPeDfUl/aVDOayi8MF4SfX0AAAABHQZ4QhxJ/31V/HPzePbnyAxov9lEPkvkmDT//8gOJ/0Jdjmy8TNYIX+iQ8oH9TuMFX4i/AET1OdtIf40gkala2nf/j4iLGy0AAAAJAZ4YJojP6HI4AAAACAGeGE6Iz66BAAAACAGeGG6Iz66BAAAACAGeGK1Iz66BAAAACAGeGM1Iz66BAAAACAGeGO1Iz66AAAAACAGeGQ1Iz66A")!

    /// 0.2 seconds of AAC with a title, artist and album, for the snapshot.
    private static let tagged = Data(base64Encoded: "AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAAhmcmVlAAACsm1kYXTeAgBMYXZjNjMuMjQuMTAwAAKAqzQKArKY+d/fjTVwSTJ0ZIkSJEiBnZ2dnZ2dnZ2dnZ6ZDG/T30EltBI7O0jOzs7Ojs7Ozs7Ozs7Ozs7C2WKKKKKKKKKKKKKKIgAgARRRRRRRRRRRRRRERARRRERRRRRRERBAAIiiQgRRFFFEhEIQAhq1V1VqNWrVq1aoQhCtSAGqEIaq1Bq1atWrVDVqrWqCAANWqGrVXVWqAatWqurVq1atWrVqhq1QAAGrVq1atX5tWqueacOAAR6J3WPH/p/z9c/3+v3C1LU973PN5bWpalqWWpan6j+t/sfzhKFLUtwBHPWItkIo9Y9PHp58utR0Wu1wuDXMgvlQDBn99A+PjMAqFhQpYjKIfs0WWkzUmGGg9/eEfHxmGf3hDCeb+GBTwkvETRECohATWChYAWJgIphQLAisAgACgAZgBciEGIuALgAAqABcAAAIqAAAo4ABMjWo1kR4yKqnu+lVJckssZJEkSIgC1WwSrlDNMtVsEq5QzTLVbBKujK/RLk7B87viHsCF9QxzqTwtqCH85q5GRSFkd1JeR3Ul5HdSXkd1JeRiUg5GJSXkd1IORiUg5GJSDkeSTNHkkzgE4iN4Ti6zjeCICKA6uzqi6z7Ors6qJAOrs6qFu1etu1ersKJAOtu1ZWpWVqVkokAFZWpXXalZWpWVqVlZVZWVhZVYWVBZUAA4AEeNZHjwMzbXFtCSSSJJEkSIiAKoiSUqiJJSqIkeCRcpKslFohiW6izS3UV5LkizXMiXIXTgjOCM4XjOF4iITheLneKF+k+d4oBeKCLnfo5oz536Obo5og5ujm6KOjm6ObookoBXnbopaSiSgAKWlWlpVpaVaWFgAW11321132lXfaVd9lb2VvZW9lb2VvZW9lb2nW/AAADR21vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAAPoAAAAyAAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAIxdHJhawAAAFx0a2hkAAAAAwAAAAAAAAAAAAAAAQAAAAAAAAyAAAAAAAAAAAAAAAABAQAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAJGVkdHMAAAAcZWxzdAAAAAAAAAABAAAMgAAABAAAAQAAAAABqW1kaWEAAAAgbWRoZAAAAAAAAAAAAAAAAAAAPoAAABQAVcQAAAAAAC1oZGxyAAAAAAAAAABzb3VuAAAAAAAAAAAAAAAAU291bmRIYW5kbGVyAAAAAVRtaW5mAAAAEHNtaGQAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAARhzdGJsAAAAanN0c2QAAAAAAAAAAQAAAFptcDRhAAAAAAAAAAEAAAAAAAAAAAABABAAAAAAPoAAAAAAADZlc2RzAAAAAAOAgIAlAAEABICAgBdAFQAAAAAAXcAAAEKaBYCAgAUUCFblAAaAgIABAgAAABhzdHRzAAAAAAAAAAEAAAAFAAAEAAAAABxzdHNjAAAAAAAAAAEAAAABAAAABQAAAAEAAAAoc3RzegAAAAAAAAAAAAAABQAAAMoAAAApAAAAbwAAALMAAACVAAAAFHN0Y28AAAAAAAAAAQAAACwAAAAac2dwZAEAAAByb2xsAAAAAgAAAAH//wAAABxzYmdwAAAAAHJvbGwAAAABAAAABQAAAAEAAACidWR0YQAAAJptZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAG1pbHN0AAAAJKluYW0AAAAcZGF0YQAAAAEAAAAATmlnaHQgRmxpZ2h0AAAAIKlBUlQAAAAYZGF0YQAAAAEAAAAAU2FtYW50aGEAAAAhqWFsYgAAABlkYXRhAAAAAQAAAABPd2wgU29uZ3M=")!

    /// 0.3 seconds of Opus in Ogg.
    private static let taggedOgg = Data(base64Encoded: "T2dnUwACAAAAAAAAAACoxZAiAAAAAL/Y0GsBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAKjFkCIBAAAAuCxmYAFqT3B1c1RhZ3MGAAAAZmZtcGVnBAAAABQAAABlbmNvZGVyPUxhdmMgbGlib3B1cxIAAAB0aXRsZT1OaWdodCBGbGlnaHQPAAAAYXJ0aXN0PVNhbWFudGhhDwAAAGFsYnVtPU93bCBTb25nc09nZ1MABHg5AAAAAAAAqMWQIgIAAABW4qirEEU7NTM2NzU1NS0rKS0zKRl4ggG3bEck6gJGb/q2A4yBNNboXgHrG7Fe78l4GPIKsyFBzNGmn+GKm4ada4HqBJ7rQIorR1AoCdBGUwB0TbafesP0APl4oz/3rJiFA1wmClefivKNPWyFTMAT6kG2Yed3+3cUzFh1rzUSx/cLIQV4W+FGeLL14n2PtXj6aSnTy3iboxJRRQCs41GYKji0g6hW6TB0nhrGexW2HAoZKujtxJrXed12QHbrRqVe3fXoK6godLAFeJujEbQcv1IodRnasCQMLFEmQ2wP/wSPUIAsnB2KMauCHPrG51DMyfcD9Bzo4W1ogm/ieJujX3Wc/Ekzv3P65HmswkZtC+G5ijyGzXMs1tqRKZT9RJlcs2YbPyMvNwi9gmkitvelotULeJujF0vdtpSalnz9Lc4B2vhEFDOGTc49/+LsjDBa2g5mhNSexN9XyY7mmozwlURY12/8KZjEEnibo191nPxF716U6zPZRgK54xuxbBfTYzcppDxow6zfJhRpyylKReeJ2e4u6VNgSNelKdPLeJujElOqSE6SnKNRNGbhEXhgkT3zUNq3KZvUPJJNdaq1m0vpi1i62KKuD8DVXEJaMUYBzst4m6MSVs4f6gbO0YGHBhyVtYyIZudP5XdiEBrMRrELlkefrhYkoFLshmFfKvX1TOUTCf6hxEibo191nPxJDsbmQmhXAVPObvzlaTeCKwFDVt2rzJxCqzv5jw3IxQXtjdC91kibKtJTqkS4GycbBl8gf99khHWQpOxy3lsxiW92TOUq0DjRmP0R2+gddCJImysfdZz8SUoi6hHv1IWbgC07UaZ7fmvigXOQ0GuyYd/OZ5HzAn02hEibKtJTqkhOfAILa7ZKKdmd7M7vbpn0I9F0CH4mtPaxiSzYDcQV8AM3Zj7iEEibKx91nPxJSQVVKqKdVTs1oSswcBxLm5X5QwqpuofesNFEKoL7KhFOr1cOwkgZHk8vsEibKx91nPxJM7LPWroTQ0jSx0gN6RPfz5AZx3LTZnv85RDv9VA/JVuASAXTNfAR540b+idUa9XjcO7UjMVmo0G2IA==")!

    static func mediaCheck(_ app: AppDelegate) {
        func file(_ name: String, _ data: Data) -> URL {
            let u = dir.appendingPathComponent(name)
            try? data.write(to: u)
            return u
        }
        let wav = file("silence.wav", silence), noExt = file("movie-no-extension", clip)
        let bad = file("broken.mp4", Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [UInt8](repeating: 0, count: 200)))
        let song = file("song.m4a", tagged)
        let ogg = file("song.ogg", taggedOgg)
        let originals = [wav, noExt, song, ogg, bad].map { ($0, try? Data(contentsOf: $0)) }
        // Never the user's own models.
        MediaTabController.speakerModel = SpeakerModel(directory: dir.appendingPathComponent("Speakers"))
        var sound: MediaTabController?
        var movie: MediaTabController?
        // Before macOS 26 the bar with the button is hidden.
        func pressTranscribe() {
            guard let b = sound?.transcribeButton else { return }
            if MediaTranscriber.isSupportedOS { press(b) } else { b.performClick(nil) }
        }
        run([
            sync {
                expect(!AVKitRuntime.isInProcess, "AVKit isn't loaded before a player tab opens")
                let words = app.open(write("lyrics.mp3", "la la la\n"))
                expect(words?.text == "la la la\n" && app.mediaTabs.isEmpty, "a text file named .mp3 opens in the editor")
                expect(app.open(wav) == nil && app.mediaTabs.count == 1, "a WAV opens in a player tab")
                sound = app.mediaTabs.last
                expect(sound?.isPlaying == false, "it opens paused")
            },
            until("the sound is ready") { sound?.isReady == true },
            sync {
                let s = sound?.statusBar.position.stringValue ?? "-"
                expect(s == "Audio · WAV · 0:03 · 48 KB", "the status bar describes the sound", s)
            },
            until("the sound's details are at its left") { sound?.details.panel.isHidden == false },
            sync {
                let shown = sound!.details.panel.rows.map { "\($0.label): \($0.value)" }.joined(separator: ", ")
                expect(shown == "Format: WAV, Codec: Linear PCM, Sample rate: 8 kHz, Channels: Mono, Bit depth: 16-bit, Bit rate: 128 kbps, Length: 0:03, File size: 48 KB",
                       "they are the codec and sound format", shown)
                let panel = sound!.details.panel.frame, view = sound!.details.content.frame
                expect(panel.minX == 0 && view.minX == panel.maxX && view.maxX == sound!.details.bounds.maxX, "beside the player, not over it", "\(panel) \(view)")
                let window = sound!.window!, wide = window.frame
                window.setContentSize(NSSize(width: 500, height: 400))
                window.contentView?.layoutSubtreeIfNeeded()
                expect(sound!.details.panel.isHidden && sound!.details.content.frame.minX == 0, "a narrow tab is all player", "\(sound!.details.content.frame)")
                window.setFrame(wide, display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                expect(!sound!.details.panel.isHidden, "and a wide one has them again")
                sound?.play()
            },
            until("it plays") { (sound?.time ?? 0) > 0.2 },
            sync { app.open(noExt); movie = app.mediaTabs.last },
            until("the movie is ready") { movie?.isReady == true },
            sync {
                expect(movie !== sound && sound?.isPlaying == true, "the sound plays on behind another tab")
                let s = movie?.statusBar.position.stringValue ?? "-"
                expect(s.hasPrefix("Video · MP4 · 64×48 · 0:02"), "a movie without an extension is told by its bytes", s)
                expect(movie?.isPlaying == false, "the movie opens paused")
                sound?.pause()
            },
            // Snapshots can't show the picture (it is drawn by the GPU).
            until("the movie's first frame is on screen") { movie?.playerView?.value(forKey: "readyForDisplay") as? Bool == true },
            snapshot("media-movie.png"),
            sync {
                let m = movie!.details
                let shown = m.panel.rows.filter { $0.label != "Video bit rate" && $0.label != "File size" }.map { "\($0.label): \($0.value)" }.joined(separator: ", ")
                expect(shown == "Format: MP4, Dimensions: 64 × 48, Video codec: H.264, Frame rate: 5 fps, Length: 0:02", "a movie's details", shown)
                expect(!m.panel.isHidden && m.content.frame.minX == m.panel.frame.maxX, "at its left")
                let item = menuItem(action: #selector(MediaTabController.toggleFileDetails(_:)))
                expect(item.map(enabled) == true && item?.title == "Hide File Details", "View › Hide File Details", item?.title ?? "-")
                movie?.toggleFileDetails(nil)
                m.layoutSubtreeIfNeeded()
                expect(m.panel.isHidden && m.content.frame == m.bounds, "hides them")
                expect(item.map(enabled) == true && item?.title == "Show File Details", "and offers them again", item?.title ?? "-")
                movie?.toggleFileDetails(nil)
                m.layoutSubtreeIfNeeded()
                expect(!m.panel.isHidden, "and shows them again")
                let at = sound?.time ?? 0
                let saved = sound?.sessionTab.media?.time ?? -1
                expect(at > 0.2 && abs(saved - at) < 0.05, "the session keeps the place", "\(saved) at \(at)")
                let player = sound?.player
                sound?.play()
                sound?.window?.close()
                expect((player?.value(forKey: "rate") as? Double) == 0, "closing the tab stops the sound")
                expect(app.closedTabs.last?.media != nil, "the closed tab is remembered")
                app.reopenClosedTab(nil)
                sound = app.mediaTabs.last { $0.fileURL.lastPathComponent == "silence.wav" }
            },
            until("Reopen Closed Tab brings it back at its place, paused") {
                sound?.isReady == true && sound?.isPlaying == false && (sound?.time ?? 0) > 0.2
            },
            snapshot("media-sound.png"),
            sync {
                // A stand-in transcriber: CI's Macs have no speech model.
                MediaTabController.transcriberForChecks = { _, progress in
                    progress(0.5)
                    try await Task.sleep(for: .seconds(20))
                    return Transcript(lines: [.init(start: 0, text: "never")])
                }
                let item = menuItem(action: #selector(MediaTabController.openAsText(_:)))
                expect(item.map(enabled) == true && item?.title == "Transcribe to Text", "File › Transcribe to Text", item?.title ?? "-")
                sound?.openAsText(nil)
            },
            until("progress shows") { sound?.transcribeNote.stringValue == "Transcribing on this Mac, 50%" },
            sync {
                let x = sound!.transcribeButton.convert(sound!.transcribeButton.bounds, to: nil).minX
                expect(x < 40, "Cancel stays where Transcribe was, at the left", "x \(x)")
                pressTranscribe()
            },
            until("Cancel stops it") { sound?.transcription == nil && sound?.transcribeButton.title == "Transcribe" },
            sync {
                expect(sound?.transcript == nil && sound?.transcriptionProblem == nil, "a cancelled run shows nothing and says nothing")
                MediaTabController.transcriberForChecks = { _, _ in
                    Transcript([.init(text: "To be, or not to be.", start: 0, end: 2), .init(text: "That is the question.", start: 4, end: 6)])
                }
                pressTranscribe()
            },
            until("the transcript is beside the player") { sound?.details.transcript.isHidden == false },
            snapshot("media-transcript.png"),
            sync {
                let d = sound!.details, pane = d.transcript
                expect(pane.textView.string == "0:00\nTo be, or not to be.\n0:04\nThat is the question.\n", "each paragraph under its time", pane.textView.string)
                expect(d.panel.frame.minY == pane.frame.maxY && d.content.frame.minX == pane.frame.maxX && pane.frame.height >= d.bounds.height / 2,
                       "under the details, at the player's left", "\(d.panel.frame) \(pane.frame) \(d.content.frame)")
                Settings.shared.showFileDetails = false
                d.layoutSubtreeIfNeeded()
                expect(!pane.isHidden && pane.frame.height == d.bounds.height, "it stays when the details are hidden")
                Settings.shared.showFileDetails = true
                _ = pane.textView(pane.textView, clickedOnLink: NSNumber(value: 2), at: 21)
            },
            until("a time goes to that place in the sound") { abs((sound?.time ?? 0) - 2) < 0.3 },
            sync {
                // As the session writes and reads it (checks run with session saving off).
                let kept = sound.flatMap { try? JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode($0.sessionTab)) }?.media?.transcript
                expect(kept?.isUnsaved == true && kept?.text == "To be, or not to be.\n\nThat is the question.\n", "the session holds the unsaved transcript")
                MediaTabController.answerForChecks = .alertSecondButtonReturn
                sound?.window?.performClose(nil)
                expect(app.mediaTabs.contains { $0 === sound } && sound?.transcript?.isUnsaved == true, "Cancel keeps the tab open")
                pressTranscribe()
                expect(sound?.transcription == nil, "Transcribe Again asks too")
                MediaTabController.answerForChecks = .alertFirstButtonReturn
                MediaTabController.saveURLForChecks = wav
                sound?.window?.performClose(nil)
                expect(app.mediaTabs.contains { $0 === sound } && sound?.transcript?.isUnsaved == true, "a save that fails keeps the tab open and the recording as it was")
                let out = wav.deletingLastPathComponent().appendingPathComponent("said.txt")
                MediaTabController.saveURLForChecks = out
                sound?.saveDocument(nil)
                expect((try? String(contentsOf: out, encoding: .utf8)) == "To be, or not to be.\n\nThat is the question.\n" && sound?.transcript?.isUnsaved == false,
                       "File › Save writes it")
                MediaTabController.answerForChecks = nil
                MediaTabController.saveURLForChecks = nil
                let item = menuItem(action: #selector(MediaTabController.openAsText(_:)))
                expect(item.map(enabled) == true && item?.title == "Open Transcript in New Tab", "File › Open Transcript in New Tab", item?.title ?? "-")
                sound?.openAsText(nil)
                let t = app.tabs.first { $0.text == "To be, or not to be.\n\nThat is the question.\n" }
                expect(t?.doc.fileURL == nil && t?.doc.isDirty == true && t?.doc.displayName == "silence (transcript)", "untitled and unsaved, named after the file",
                       t?.doc.displayName ?? "-")
                MediaTabController.transcriberForChecks = { _, _ in Transcript(lines: []) }
                sound?.window?.makeKeyAndOrderFront(nil)
                // Nothing comes over the network without a yes.
                sound?.details.transcript.speakersButton.performClick(nil)
            },
            until("Speaker Names asks before the download") { sound?.window?.attachedSheet != nil },
            snapshot("media-speakers-ask.png"),
            sync { if let w = sound?.window, let s = w.attachedSheet { w.endSheet(s, returnCode: .alertSecondButtonReturn) } },
            until("Cancel leaves the transcript as it was") { sound?.transcription == nil && sound?.transcript?.speakers == nil && sound?.details.transcript.speakersButton.isHidden == false },
            sync {
                expect(sound?.transcriptionProblem == nil && !MediaTabController.speakerModel.isInstalled, "and gets nothing")
                MediaTabController.speakersForChecks = { _ in [SpeakerTurn(speaker: 7, start: 0, end: 2), SpeakerTurn(speaker: 2, start: 4, end: 6)] }
                sound?.details.transcript.speakersButton.performClick(nil)
            },
            until("the lines are labeled") { sound?.transcript?.speakers?.count == 2 },
            snapshot("media-speakers.png"),
            sync {
                let pane = sound!.details.transcript
                expect(pane.textView.string == "Speaker 1  0:00\nTo be, or not to be.\nSpeaker 2  0:04\nThat is the question.\n", "each line says who", pane.textView.string)
                expect(pane.speakersButton.isHidden && sound?.transcript?.isUnsaved == true, "it is a change to save")
                _ = pane.textView(pane.textView, clickedOnLink: "speaker-0", at: 0)
            },
            until("a click on a name asks for another") { sound?.window?.attachedSheet?.initialFirstResponder is NSTextField },
            sync {
                guard let w = sound?.window, let s = w.attachedSheet, let field = s.initialFirstResponder as? NSTextField else { return }
                expect(field.stringValue == "Speaker 1", "with the name it has", field.stringValue)
                field.stringValue = "Hamlet"
                w.endSheet(s, returnCode: .alertFirstButtonReturn)
            },
            until("the name changes") { sound?.transcript?.text == "Hamlet: To be, or not to be.\n\nSpeaker 2: That is the question.\n" },
            sync {
                expect(sound?.details.transcript.textView.string.hasPrefix("Hamlet  0:00\n") == true, "in the pane too")
                MediaTabController.speakersForChecks = nil
                sound?.openAsText(nil)
                sound?.window?.makeKeyAndOrderFront(nil)
                pressTranscribe()
            },
            until("no speech says so") { sound?.transcriptionProblem == "No speech was found in “silence.wav”." },
            sync {
                if let s = sound?.window?.attachedSheet { sound?.window?.endSheet(s) }
                expect(sound?.transcript?.lines.count == 2, "and the last transcript stays")
                // The recording is replaced on disk while it is transcribed again, by a transcriber that finishes all the same.
                MediaTabController.transcriberForChecks = { _, _ in
                    try? await Task.sleep(for: .seconds(1))
                    return Transcript(lines: [.init(start: 0, text: "of the old sound")])
                }
                expect(sound?.details.transcript.title.stringValue == "Transcript", "the transcript is this recording's")
                pressTranscribe()
                expect(sound?.transcription != nil, "transcribing again")
                try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: wav.path)
                sound?.reloadIfChangedOnDisk()
            },
            until("a changed recording stops it") { sound?.transcription == nil && sound?.isReady == true },
            sync {
                expect(sound?.transcript?.lines.count == 2, "what was made of the old sound isn't shown as the new one's")
                expect(sound?.details.transcript.title.stringValue == "Transcript of an earlier version" && sound?.details.transcript.speakersButton.isHidden == true,
                       "the transcript stays, and says it is of an earlier version", sound?.details.transcript.title.stringValue ?? "-")
                pressTranscribe()
            },
            until("Transcribe Again makes the new one") { sound?.transcript?.lines.first?.text == "of the old sound" },
            sync {
                expect(sound?.details.transcript.title.stringValue == "Transcript", "which is this recording's")
                MediaTabController.transcriberForChecks = nil
            },
            snapshot("media-transcript-again.png"),
            sync { app.open(song) },
            until("a song's tags are listed first") {
                app.mediaTabs.last?.details.panel.rows.prefix(3).map(\.value) == ["Night Flight", "Samantha", "Owl Songs"]
            },
            snapshot("media-song.png"),
            sync {
                let x = app.mediaTabs.last?.details.panel.valuesMinX ?? 0
                expect(x > 60 && x < 130, "the values are next to their labels", "x \(x)")
            },
            sync { app.open(ogg) },
            until("an Ogg file plays, or says which macOS it needs") {
                let t = app.mediaTabs.last
                return MediaFormat.ogg.isPlayable ? t?.isReady == true && t?.details.panel.rows.contains(FileDetailRow("Codec", "Opus")) == true
                    : t?.message?.contains("needs macOS 15.4") == true
            },
            sync { app.open(bad) },
            until("a damaged movie says so") { app.mediaTabs.last?.message?.contains("can’t be played") == true },
            sync { expect(app.mediaTabs.last?.details.panel.isHidden == true, "and has no details") },
            sync {
                for (u, data) in originals { expect((try? Data(contentsOf: u)) == data, "\(u.lastPathComponent) is unchanged on disk") }
            },
        ])
    }

    /// `CEDRIC_CHECK=transcribe` (Scripts/transcribe-check.sh): the files in
    /// CEDRIC_CHECK_MEDIA (one path per line; the first has speech) through
    /// Apple's own transcriber, which the media check stands in for. A file
    /// named mute… has no sound track. With CEDRIC_CHECK_ASK=1 the first
    /// language has no speech model here: Owlink asks, and Cancel downloads
    /// nothing. This check never presses Download.
    static func transcribeCheck(_ app: AppDelegate) {
        let files = (DevHooks.env["CEDRIC_CHECK_MEDIA"] ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        guard let first = files.first else { expect(false, "CEDRIC_CHECK_MEDIA names a file"); finish(); return }
        let originals = files.map { ($0, try? Data(contentsOf: $0)) }
        var tab: MediaTabController?
        func transcripts() -> [Transcript] { tab?.transcript.map { [$0] } ?? [] }
        func start(_ u: URL) -> [Step] {
            [sync { app.open(u); tab = app.mediaTabs.last },
             until("\(u.lastPathComponent) is ready") { tab?.isReady == true && tab?.fileURL.lastPathComponent == u.lastPathComponent },
             sync { press(tab!.transcribeButton) }]
        }
        MediaTabController.speakerModel = SpeakerModel(directory: dir.appendingPathComponent("Speakers"))
        var steps: [Step] = [sync { expect(MediaTabController.transcriberForChecks == nil, "no stand-in transcriber") }]
        if DevHooks.env["CEDRIC_CHECK_ASK"] == "1" {
            steps += start(first) + [
                until("Owlink asks before a download", timeout: 30) { tab?.window?.attachedSheet != nil },
                snapshot("transcribe-ask.png"),
                sync { if let s = tab?.window?.attachedSheet { tab?.window?.endSheet(s, returnCode: .alertSecondButtonReturn) } },
                until("Cancel ends it") { tab?.transcription == nil },
                sync { expect(transcripts().isEmpty && tab?.transcriptionProblem == nil, "nothing opens and nothing is said") },
            ]
        } else {
            steps += start(first) + [
                until("real progress shows", timeout: 30) { tab?.transcribeNote.stringValue.hasPrefix("Transcribing on this Mac") == true },
                sync { press(tab!.transcribeButton) },
                until("Cancel stops the real transcriber") { tab?.transcription == nil },
                sync { expect(transcripts().isEmpty && tab?.transcriptionProblem == nil, "a cancelled run opens nothing and says nothing") },
            ]
            for u in files {
                var began = Date()
                steps += start(u) + [
                    sync { began = Date() },
                    until("\(u.lastPathComponent) finishes", timeout: 60) { tab?.transcription == nil },
                    sync {
                        if u.lastPathComponent.hasPrefix("mute") {
                            expect(tab?.transcriptionProblem?.contains("no sound") == true && transcripts().isEmpty, "a movie without sound says so", tab?.transcriptionProblem ?? "-")
                            if let s = tab?.window?.attachedSheet { tab?.window?.endSheet(s) }
                            return
                        }
                        let t = transcripts().first
                        print(String(format: "check: transcript of %@ in %.1f s: ", u.lastPathComponent, Date().timeIntervalSince(began)) + (t?.text ?? tab?.transcriptionProblem ?? "-").replacingOccurrences(of: "\n", with: " / "))
                        expect(t?.text.lowercased().contains("text editor") == true, "\(u.lastPathComponent): the spoken words are beside the player")
                        expect(t?.isUnsaved == true, "\(u.lastPathComponent): not saved yet")
                    },
                ]
            }
            steps.append(snapshot("transcribe.png"))
        }
        steps.append(sync { for (u, data) in originals { expect((try? Data(contentsOf: u)) == data, "\(u.lastPathComponent) is unchanged on disk") } })
        run(steps)
    }
}
