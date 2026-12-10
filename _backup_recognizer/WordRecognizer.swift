import AVFoundation
import Speech

/// Listens for one target word using iOS 26 SpeechAnalyzer (on-device, ~4x more accurate than
/// the old SFSpeechRecognizer). Falls back to manual mode if permissions are denied or the
/// speech model isn't available.
///
/// `listen(for:alsoAccept:onMatch:)` → hears the word (or one of its sound-alike spellings) → stops → calls `onMatch`.
/// Every transcript is printed to the console ("🎤 heard …") so a missed word can be diagnosed.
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

    init() {}

    // MARK: - Public API

    func listen(for word: String, alsoAccept: [String] = [], onMatch: @escaping () -> Void) {
        stop()
        target = word.lowercased()
        accepted = [target] + alsoAccept.map { $0.lowercased() }
        lastHeard = ""
        self.onMatch = onMatch
        guard mode == .speech else { return }
        let token = session
        Self.requestPermissions { [weak self] granted in
            guard let self, token == self.session else { return }
            guard granted else { self.mode = .manual; return }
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

    private func startSession(token: Int) {
        guard token == session else { return }

        listeningTask = Task { [weak self] in
            guard let self else { return }

            do {
                try GameAudioSession.activate()

                // Create transcriber + analyzer
                let transcriber = DictationTranscriber(locale: Locale(identifier: "en-US"), preset: .shortDictation)
                guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    await MainActor.run { self.mode = .manual }
                    return
                }

                let analyzer = SpeechAnalyzer(modules: [transcriber])

                // Set up audio engine
                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let hwFormat = inputNode.outputFormat(forBus: 0)
                guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
                    await MainActor.run { self.mode = .manual }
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

                inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { @Sendable [weak self] buffer, _ in
                    // Level metering
                    let lvl = Self.normalizedLevel(of: buffer)
                    Task { @MainActor in
                        guard let self, self.isListening else { return }
                        self.level = lvl > self.level ? lvl : self.level * 0.8 + lvl * 0.2
                    }

                    // Convert and yield
                    if let converter {
                        let ratio = analyzerFormat.sampleRate / hwFormat.sampleRate
                        let frameCount = AVAudioFrameCount(Double(buffer.frameLength) * ratio)
                        guard frameCount > 0,
                              let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: frameCount) else { return }
                        var error: NSError?
                        converter.convert(to: converted, error: &error) { _, outStatus in
                            outStatus.pointee = .haveData
                            return buffer
                        }
                        if error == nil, converted.frameLength > 0 {
                            continuation.yield(AnalyzerInput(buffer: converted))
                        }
                    } else {
                        continuation.yield(AnalyzerInput(buffer: buffer))
                    }
                }

                engine.prepare()
                try engine.start()

                await MainActor.run {
                    self.engine = engine
                    self.isListening = true
                }

                // Feed audio to analyzer and consume results
                try await analyzer.start(inputSequence: stream)

                for try await result in transcriber.results {
                    guard token == self.session else { break }
                    let text = String(result.text.characters)
                    let matched = self.accepted.contains { Self.transcript(text, contains: $0) }
                    if !text.isEmpty {
                        print("🎤 WordRecognizer: heard \"\(text)\" (want \"\(self.target)\") → \(matched ? "match" : "no match")")
                    }

                    await MainActor.run {
                        if !text.isEmpty { self.lastHeard = text }
                        if matched {
                            let callback = self.onMatch
                            self.stop()
                            callback?()
                        }
                    }

                    if matched { break }
                }

            } catch {
                await MainActor.run {
                    // If SpeechAnalyzer fails, fall back to manual
                    if !Task.isCancelled {
                        self.mode = .manual
                    }
                }
            }
        }
    }

    private func stopEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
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
