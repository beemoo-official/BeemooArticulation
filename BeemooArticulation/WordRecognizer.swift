import AVFoundation
import Speech

/// Once a second while listening, prints whether mic audio is flowing and how loud it is
private final class MicDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers = 0, peak: Float = 0, last = Date(), loggedConvertError = false
    func note(level: Float, word: String) {
        lock.lock(); defer { lock.unlock() }
        buffers += 1
        peak = max(peak, level)
        guard Date().timeIntervalSince(last) >= 1 else { return }
        print("🎤 WordRecognizer: mic audio flowing for \"\(word)\" — \(buffers) chunks, loudest \(Int(peak * 100))%")
        buffers = 0; peak = 0; last = Date()
    }
    func convertFailed(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        guard !loggedConvertError else { return }
        loggedConvertError = true
        print("❌ WordRecognizer: audio conversion failed: \(error)")
    }
}

/// Box so the converter's input block can remember it already handed over this buffer
private final class HandedOver: @unchecked Sendable { var done = false }

/// Listens for one target word using iOS 26 SpeechAnalyzer (on-device, ~4x more accurate than
/// the old SFSpeechRecognizer). Falls back to manual mode if permissions are denied or the
/// speech model isn't available.
///
/// `listen(for:alsoAccept:onMatch:)` → hears the word (or one of its sound-alike spellings) → stops → calls `onMatch`.
/// Every transcript is printed to the console ("🎤 heard …") so a missed word can be diagnosed, and every
/// failure is printed ("❌ WordRecognizer: …") with the reason.
@Observable
final class WordRecognizer {
    enum Mode { case speech, manual }

    private(set) var isListening = false
    private(set) var mode: Mode = .speech
    private(set) var lastHeard = ""
    private(set) var level: Float = 0

    private var engine: AVAudioEngine?
    private var session = 0
    private var target = ""
    /// The target plus any sound-alike spellings it may be written down as (e.g. "mail" → "male")
    private var accepted: [String] = []
    private var onMatch: (() -> Void)?
    private var listeningTask: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    /// True once speech can't work at all on this screen (permission denied, unsupported phone)
    private var manualIsPermanent = false
    private var consecutiveFailures = 0

    init() {}

    // MARK: - Public API

    func listen(for word: String, alsoAccept: [String] = [], onMatch: @escaping () -> Void) {
        stop()
        target = word.lowercased()
        accepted = [target] + alsoAccept.map { $0.lowercased() }
        lastHeard = ""
        self.onMatch = onMatch
        // After a one-off failure, try the mic again for this new word (but don't hammer a broken
        // setup: after 3 failures in a row, stay on the adult button for the rest of the screen)
        if mode == .manual, !manualIsPermanent, consecutiveFailures < 3 { mode = .speech }
        guard mode == .speech else { return }
        let token = session
        Self.requestPermissions { [weak self] granted in
            guard let self, token == self.session else { return }
            guard granted else {
                self.fail("speech recognition or microphone permission not granted (check Settings → BEEMOO)", permanent: true)
                return
            }
            self.startSession(token: token)
        }
    }

    func stop() {
        session += 1
        listeningTask?.cancel()
        listeningTask = nil
        stopEngine()
        onMatch = nil
    }

    // MARK: - SpeechAnalyzer session

    /// Set once Apple's English speech model is confirmed on the phone, so the check runs once per launch
    private static var speechModelReady = false

    private func startSession(token: Int) {
        guard token == session else { return }

        listeningTask = Task { [weak self] in
            guard let self else { return }
            var step = "setting up the audio session"

            do {
                try GameAudioSession.activate()

                // Create transcriber + analyzer
                // Volatile (live, partial) results: words arrive WHILE the child is speaking, instead of only
                // once Apple decides a sentence is finished (which it can hold back for a long time)
                let transcriber = DictationTranscriber(
                    locale: Locale(identifier: "en-US"),
                    contentHints: [.shortForm],
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults],
                    attributeOptions: []
                )

                // Apple's English speech model belongs to iOS and is shared with dictation. It is downloaded
                // once per phone, only if it is missing; afterwards this check is instant and works offline.
                if !Self.speechModelReady {
                    step = "checking the English speech model"
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        print("🎤 WordRecognizer: English speech model missing — downloading it (one time)…")
                        step = "downloading the English speech model"
                        try await request.downloadAndInstall()
                        print("🎤 WordRecognizer: English speech model installed")
                    }
                    Self.speechModelReady = true
                }
                guard token == self.session else { return }

                step = "choosing the audio format"
                guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    self.fail("no audio format available for the speech model", permanent: true)
                    return
                }

                let analyzer = SpeechAnalyzer(modules: [transcriber])

                // Tell Apple which word we expect (plus its sound-alikes), so a lone "olive" is weighed
                // toward "olive" instead of any word or name in English ("Ali"). Not fatal if refused.
                do {
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = self.accepted
                    try await analyzer.setContext(context)
                } catch {
                    print("🎤 WordRecognizer: couldn't set the expected word, listening without it (\(error.localizedDescription))")
                }

                // Set up audio engine. (No voice processing / echo cancellation: on this setup its mic unit
                // fails with "auou/vpio render err -1" and delivers no audio at all.)
                step = "starting the microphone"
                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let hwFormat = inputNode.outputFormat(forBus: 0)
                guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
                    self.fail("the microphone reported no audio format (\(hwFormat))", permanent: false)
                    return
                }

                // Build converter if formats differ
                let converter: AVAudioConverter?
                if hwFormat.sampleRate != analyzerFormat.sampleRate || hwFormat.channelCount != analyzerFormat.channelCount {
                    converter = AVAudioConverter(from: hwFormat, to: analyzerFormat)
                    converter?.primeMethod = .none
                } else {
                    converter = nil
                }

                // Build async stream of AnalyzerInput for the analyzer
                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
                let diag = MicDiagnostics()
                let word = self.target

                inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { @Sendable [weak self] buffer, _ in
                    // Level metering
                    let lvl = Self.normalizedLevel(of: buffer)
                    diag.note(level: lvl, word: word)
                    Task { @MainActor in
                        guard let self, self.isListening else { return }
                        self.level = lvl > self.level ? lvl : self.level * 0.8 + lvl * 0.2
                    }

                    // Convert and yield
                    if let converter {
                        let ratio = analyzerFormat.sampleRate / hwFormat.sampleRate
                        let frameCount = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
                        guard frameCount > 0,
                              let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: frameCount) else { return }
                        // Hand this chunk of mic audio to the converter exactly ONCE. (Handing it over every time
                        // the converter asks for more fed the speech engine repeated, stuttering audio.)
                        let handedOver = HandedOver()
                        var error: NSError?
                        converter.convert(to: converted, error: &error) { _, outStatus in
                            if handedOver.done {
                                outStatus.pointee = .noDataNow
                                return nil
                            }
                            handedOver.done = true
                            outStatus.pointee = .haveData
                            return buffer
                        }
                        if let error {
                            diag.convertFailed(error)
                        } else if converted.frameLength > 0 {
                            continuation.yield(AnalyzerInput(buffer: converted))
                        }
                    } else {
                        continuation.yield(AnalyzerInput(buffer: buffer))
                    }
                }

                engine.prepare()
                try engine.start()
                print("🎤 WordRecognizer: listening for \"\(self.target)\" (mic \(Int(hwFormat.sampleRate)) Hz → speech \(Int(analyzerFormat.sampleRate)) Hz)")

                guard token == self.session else {
                    inputNode.removeTap(onBus: 0)
                    engine.stop()
                    continuation.finish()
                    return
                }
                self.engine = engine
                self.analyzer = analyzer
                self.inputContinuation = continuation
                self.isListening = true
                BackgroundMusicPlayer.setMicListening(true)   // music down while the mic listens
                self.consecutiveFailures = 0

                // Feed audio to analyzer and consume results
                step = "starting speech recognition"
                try await analyzer.start(inputSequence: stream)

                step = "listening"
                for try await result in transcriber.results {
                    guard token == self.session else { break }
                    // Apple's top guess plus its other candidate transcripts: the right word is often 2nd or 3rd
                    let text = String(result.text.characters)
                    let candidates = [text] + result.alternatives.map { String($0.characters) }.filter { $0 != text }
                    let matched = candidates.contains { heard in self.accepted.contains { Self.transcript(heard, contains: $0) } }
                    if !text.isEmpty {
                        let others = candidates.dropFirst().map { "\"\($0)\"" }.joined(separator: ", ")
                        print("🎤 WordRecognizer: heard \"\(text)\"\(others.isEmpty ? "" : " (also: \(others))") (want \"\(self.target)\") → \(matched ? "match" : "no match")")
                        self.lastHeard = text
                    }
                    if matched {
                        let callback = self.onMatch
                        self.stop()
                        callback?()
                        break
                    }
                }
                if token == self.session {
                    print("❌ WordRecognizer: speech results ended without hearing \"\(self.target)\"")
                }

            } catch {
                // Cancelled because the word was heard, skipped, or the screen closed: not a failure
                guard !Task.isCancelled, token == self.session else { return }
                self.fail("\(step) failed: \(error.localizedDescription) [\(error)]", permanent: false)
            }
        }
    }

    /// Something went wrong. The adult "They said it" button takes over for this word. A one-off
    /// failure (`permanent: false`) is retried on the next word; a permanent one (no permission,
    /// no speech support on this phone) keeps the button for the rest of the screen.
    private func fail(_ reason: String, permanent: Bool) {
        print("❌ WordRecognizer: \(reason) — switching to the adult \"They said it\" button\(permanent ? "" : " for this word")")
        stopEngine()
        consecutiveFailures += 1
        manualIsPermanent = manualIsPermanent || permanent
        mode = .manual
    }

    private func stopEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        // Close the listening session properly, so a fresh one starts cleanly for the next word
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        if isListening { BackgroundMusicPlayer.setMicListening(false) }   // music back up
        isListening = false
        level = 0
    }

    // MARK: - Helpers

    /// Whole-word match, so "bus" doesn't match "business"; also accepts a plural ("buses").
    static func transcript(_ heard: String, contains word: String) -> Bool {
        let words = heard.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        return words.contains(word) || words.contains(word + "s") || words.contains(word + "es")
    }

    nonisolated private static func normalizedLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        let db = 20 * log10(max(sqrt(sum / Float(n)), 1e-6))
        return min(max((db + 50) / 40, 0), 1)
    }

    nonisolated private static func requestPermissions(_ done: @escaping @Sendable @MainActor (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
            guard status == .authorized else {
                Task { @MainActor in done(false) }
                return
            }
            AVAudioApplication.requestRecordPermission { @Sendable granted in
                Task { @MainActor in done(granted) }
            }
        }
    }
}
