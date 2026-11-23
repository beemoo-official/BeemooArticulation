import CoreML
import AVFoundation
import Accelerate

/// Detects isolated speech sounds (phonemes) using the PhonemeCTC CoreML model.
///
/// Usage:
///   let detector = PhonemeDetector()
///   detector.startListening(for: "ɹ") { detector.stop(); /* R detected! */ }
@Observable
final class PhonemeDetector {
    private(set) var isListening = false
    private(set) var detected = false
    /// In continuous mode, true while the target phoneme is actively being heard right now
    private(set) var isPhonemeActive = false

    private var model: MLModel?
    private var engine: AVAudioEngine?
    private var targetPhoneme = ""
    private var onDetected: (() -> Void)?
    private var vocab: [Int: String] = [:]
    private var audioBuffer: [Float] = []
    private var checkTimer: Timer?

    private let sampleRate: Double = 16000
    private let inputLength = 160_000  // 10 seconds at 16kHz
    private let framesPerWindow = 499
    private let vocabSize = 392

    init() {
        loadVocab()
    }

    private var continuousMode = false
    private var onContinuousChange: ((Bool) -> Void)?

    // MARK: - Public API

    /// All vocab indices that count as a match for the current target
    private var targetIndices: Set<Int> = []

    /// Continuous mode: `onChange` is called with `true` when the phoneme starts being heard,
    /// `false` when it stops. `isPhonemeActive` reflects the current state.
    /// Does NOT auto-stop — keeps listening until `stop()` is called.
    func startContinuousListening(for phoneme: String, onChange: @escaping (Bool) -> Void) {
        continuousMode = true
        onContinuousChange = onChange
        startListening(for: phoneme) {
            // In continuous mode, the one-shot callback isn't used
        }
    }

    func startListening(for phoneme: String, onDetected: @escaping () -> Void) {
        stop()
        audioBuffer = []
        targetPhoneme = phoneme
        self.onDetected = onDetected
        detected = false

        if model == nil { loadModel() }
        guard model != nil else {
            print("❌ PhonemeDetector: no model loaded, cannot listen")
            return
        }

        // Build set of all vocab indices that match (including long/geminate variants)
        targetIndices = []
        let allVariants: [String]
        if let variants = Self.soundToPhonemes.first(where: { $0.value.contains(phoneme) })?.value {
            allVariants = variants
        } else {
            allVariants = [phoneme]
        }
        for variant in allVariants {
            if let idx = vocab.first(where: { $0.value == variant })?.key {
                targetIndices.insert(idx)
            }
        }
        guard !targetIndices.isEmpty else {
            print("❌ PhonemeDetector: '\(phoneme)' (variants: \(allVariants)) NOT FOUND in vocab")
            return
        }
        print("🎤 PhonemeDetector: listening for '\(phoneme)' (variants: \(allVariants.filter { v in vocab.values.contains(v) }), indices: \(targetIndices))")

        do {
            try GameAudioSession.activate()

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
                print("❌ PhonemeDetector: invalid audio format (channels: \(hwFormat.channelCount), rate: \(hwFormat.sampleRate))")
                return
            }

            print("🎤 PhonemeDetector: hw format = \(hwFormat.sampleRate)Hz, \(hwFormat.channelCount)ch")

            guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
                print("❌ PhonemeDetector: cannot create target format")
                return
            }
            let converter = AVAudioConverter(from: hwFormat, to: targetFormat)
            converter?.primeMethod = .none

            audioBuffer = []

            inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { @Sendable [weak self] buffer, _ in
                guard let self, let converter else { return }

                let ratio = self.sampleRate / hwFormat.sampleRate
                let frameCount = AVAudioFrameCount(Double(buffer.frameLength) * ratio)
                guard frameCount > 0,
                      let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCount) else { return }

                var error: NSError?
                converter.convert(to: converted, error: &error) { _, outStatus in
                    outStatus.pointee = .haveData
                    return buffer
                }

                guard error == nil, converted.frameLength > 0,
                      let samples = converted.floatChannelData?[0] else { return }

                let count = Int(converted.frameLength)
                let newSamples = Array(UnsafeBufferPointer(start: samples, count: count))

                Task { @MainActor in
                    self.audioBuffer.append(contentsOf: newSamples)
                    if self.audioBuffer.count > self.inputLength {
                        self.audioBuffer = Array(self.audioBuffer.suffix(self.inputLength))
                    }
                }
            }

            engine.prepare()
            try engine.start()
            self.engine = engine
            isListening = true
            print("✅ PhonemeDetector: audio engine started, listening...")

            checkTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self, self.isListening else { return }
                let bufferSamples = self.audioBuffer.count
                let bufferSeconds = Double(bufferSamples) / self.sampleRate
                if bufferSamples > Int(self.sampleRate * 0.2) {
                    print("🔍 PhonemeDetector: running inference (\(String(format: "%.1f", bufferSeconds))s of audio)")
                    self.runInference()
                } else {
                    print("⏳ PhonemeDetector: waiting for audio (\(bufferSamples) samples)")
                }
            }

        } catch {
            print("❌ PhonemeDetector: failed to start audio engine: \(error)")
        }
    }

    func stop() {
        checkTimer?.invalidate()
        checkTimer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isListening = false
        isPhonemeActive = false
        audioBuffer = []
        onDetected = nil
        continuousMode = false
        onContinuousChange = nil
    }

    // MARK: - Inference

    private func runInference() {
        guard let model, !detected else { return }

        // Only use the last 2 seconds of audio — this is what the child just said,
        // not accumulated background noise from minutes ago
        let recentSamples = Int(sampleRate * 2.0)
        var input = Array(audioBuffer.suffix(recentSamples))

        // Check if there's enough energy to bother (skip pure silence)
        let rms = vDSP.rootMeanSquare(input)
        if rms < 0.005 {
            print("⏳ PhonemeDetector: too quiet (rms \(String(format: "%.4f", rms))), skipping")
            return
        }

        let mean = vDSP.mean(input)
        vDSP.add(-mean, input, result: &input)
        var std = vDSP.rootMeanSquare(input)
        if std < 1e-6 { std = 1 }
        vDSP.divide(input, std, result: &input)

        // Zero-pad to 10 seconds
        if input.count < inputLength {
            input.append(contentsOf: [Float](repeating: 0, count: inputLength - input.count))
        }

        guard let mlArray = try? MLMultiArray(shape: [1, NSNumber(value: inputLength)], dataType: .float32) else {
            print("❌ PhonemeDetector: failed to create MLMultiArray")
            return
        }
        for i in 0..<inputLength {
            mlArray[i] = NSNumber(value: input[i])
        }

        guard let prediction = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": mlArray])) else {
            print("❌ PhonemeDetector: model prediction failed")
            return
        }

        guard let logits = prediction.featureValue(for: "logp")?.multiArrayValue else {
            print("❌ PhonemeDetector: no 'logp' output from model")
            return
        }

        guard let targetIdx = vocab.first(where: { $0.value == targetPhoneme })?.key else {
            print("❌ PhonemeDetector: phoneme '\(targetPhoneme)' not in vocab")
            return
        }

        let totalFrames = logits.shape[1].intValue
        // Only check frames that correspond to our 2-second audio window (not zero-padding)
        let actualSamples = min(audioBuffer.count, Int(sampleRate * 2.0))
        let audioFrames = min(Int(Double(actualSamples) / sampleRate / 0.02), totalFrames)
        let checkFrames = max(1, audioFrames)

        let padIdx = vocab.first(where: { $0.value == "<pad>" })?.key ?? -1

        var detectionCount = 0
        var nonPadFrames = 0
        var topPhonemes: [String: Int] = [:]

        for frame in 0..<checkFrames {
            var maxVal: Float = -Float.infinity
            var maxIdx = 0
            for p in 0..<vocabSize {
                let idx = frame * vocabSize + p
                let val = logits[idx].floatValue
                if val > maxVal {
                    maxVal = val
                    maxIdx = p
                }
            }

            let phonemeName = vocab[maxIdx] ?? "?\(maxIdx)"
            topPhonemes[phonemeName, default: 0] += 1

            if maxIdx == padIdx { continue }

            nonPadFrames += 1
            // Count ALL variant indices as a match
            if targetIndices.contains(maxIdx) {
                detectionCount += 1
            }
        }

        let ratio = nonPadFrames > 0 ? Float(detectionCount) / Float(nonPadFrames) : 0

        let sorted = topPhonemes.sorted { $0.value > $1.value }.prefix(6)
        let topStr = sorted.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        print("📊 PhonemeDetector: target '\(targetPhoneme)' = \(detectionCount)/\(nonPadFrames) non-pad (\(String(format: "%.0f", ratio * 100))%) | top: \(topStr)")

        let isActive = ratio > 0.15 && detectionCount >= 1

        if continuousMode {
            // Update continuous state
            if isActive != isPhonemeActive {
                isPhonemeActive = isActive
                onContinuousChange?(isActive)
                print(isActive ? "🟢 PhonemeDetector: '\(targetPhoneme)' ACTIVE" : "🔴 PhonemeDetector: '\(targetPhoneme)' inactive")
            }
            // Don't stop — keep listening
        } else {
            // One-shot mode: stop on first detection
            if isActive {
                print("✅ PhonemeDetector: DETECTED '\(targetPhoneme)' (\(detectionCount) frames, \(String(format: "%.0f", ratio * 100))%)")
                detected = true
                audioBuffer = []
                let callback = onDetected
                stop()
                callback?()
            }
        }
    }

    // MARK: - Model loading

    private func loadModel() {
        guard let url = Bundle.main.url(forResource: "PhonemeCTC", withExtension: "mlmodelc") else {
            print("❌ PhonemeDetector: PhonemeCTC.mlmodelc not found in bundle")
            return
        }
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            model = try MLModel(contentsOf: url, configuration: config)
            print("✅ PhonemeDetector: model loaded from \(url.lastPathComponent)")
        } catch {
            print("❌ PhonemeDetector: failed to load model: \(error)")
        }
    }

    private func loadVocab() {
        guard let url = Bundle.main.url(forResource: "phoneme_vocab", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: Int].self, from: data) else {
            print("❌ PhonemeDetector: phoneme_vocab.json not found or invalid")
            return
        }
        vocab = Dictionary(uniqueKeysWithValues: dict.map { ($0.value, $0.key) })
        print("✅ PhonemeDetector: \(vocab.count) phonemes loaded from vocab")
    }

    // MARK: - Phoneme mapping helpers

    /// Maps a sound ID to ALL IPA variants the model might output for that sound.
    /// Some phonemes have long/geminate variants (e.g. "s" and "s.") that should both count.
    static let soundToPhonemes: [String: [String]] = [
        "s": ["s", "s.", "s:"],
        "r": ["ɹ", "ɹ.", "ɹ:", "ɻ", "r", "r.", "ɚ", "ɚ.", "ɜː", "ɝ", "ɝ.", "ɜ", "ɜ.", "ɑːɹ", "ɑɹ", "ɔːɹ", "ɛɹ", "ɪɹ", "aɹ", "oɹ", "ʉ", "øː", "ø", "y"],
        "l": ["l", "l.", "l:"],
        "sh": ["ʃ", "ʃ.", "ʃ:"],
        "ch": ["tʃ", "tʃ."],
        "th": ["θ", "θ.", "θ:"],
        "j": ["dʒ", "dʒ."],
        "k": ["k", "k.", "k:"],
    ]

    /// Convenience: returns the primary IPA symbol for a sound
    static let soundToPhoneme: [String: String] = [
        "s": "s",
        "r": "ɹ",
        "l": "l",
        "sh": "ʃ",
        "ch": "tʃ",
        "th": "θ",
        "j": "dʒ",
        "k": "k",
    ]
}
