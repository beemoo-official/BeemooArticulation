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
    /// How much recent audio each check looks at. Shorter = old sounds drop out faster.
    private let windowSeconds = 1.0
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
        inferenceToken += 1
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

    /// True while a model run is in progress; a new run is never started on top of one.
    private var inferenceInFlight = false
    /// Bumped by stop(), so a result that arrives after stopping is ignored.
    private var inferenceToken = 0

    /// Everything a background model run needs, copied so it never touches this object's state.
    nonisolated private struct InferenceJob: Sendable {
        let samples: [Float]
        let inputLength: Int
        let sampleRate: Double
        let vocabSize: Int
        let padIdx: Int
        let targetIndices: Set<Int>
        let vocab: [Int: String]
    }

    nonisolated private struct InferenceResult: Sendable {
        let detectionCount: Int
        let nonPadFrames: Int
        let topSummary: String
        /// Frames where R holds a strong share of the model's non-silence belief (see `rShareThreshold`)
        let rBurstFrames: Int
        /// Highest R share seen in any single frame (0...1)
        let maxRShare: Float
        /// How long the model run took, in milliseconds
        let millis: Int
    }

    // MARK: - Generous R/S check
    //
    // For every 20 ms frame the model gives a probability for each of its ~390 sounds plus a
    // "nothing new" (pad) class. Instead of only looking at the single top guess, we ask: of the
    // probability that is NOT "nothing new", how much goes to the target sound's variants?
    // That is the frame's "R share". A good "arrr" spends its first part on the vowel, which used
    // to count against it; now we only need a short burst of strong R share anywhere in the window.

    /// A frame counts toward a burst when the target's share of the non-pad probability is at least this.
    nonisolated static let rShareThreshold: Float = 0.30
    /// Ignore frames where the model is almost sure nothing is being said (pad probability above this).
    nonisolated static let padCeiling: Float = 0.97
    /// How many such frames (20 ms each) are needed. 2 frames = 40 ms of R: generous.
    nonisolated static let burstFramesNeeded = 2

    /// Runs on the main actor every 0.25 s, but only gathers the audio; the heavy model run happens
    /// off the main thread so animations keep drawing smoothly while the mic is listening.
    private func runInference() {
        guard let model, !detected, !inferenceInFlight else { return }

        // Use the last 1.5 seconds — enough context for the model to classify,
        // but short enough to be responsive to what the child just said
        let recent = Array(audioBuffer.suffix(Int(sampleRate * windowSeconds)))
        guard !recent.isEmpty else { return }

        // Check if there's enough energy to bother (skip pure silence)
        let rms = vDSP.rootMeanSquare(recent)
        if rms < 0.0005 {
            print("⏳ PhonemeDetector: too quiet (rms \(String(format: "%.4f", rms))), skipping")
            return
        }

        guard vocab.values.contains(targetPhoneme) else {
            print("❌ PhonemeDetector: phoneme '\(targetPhoneme)' not in vocab")
            return
        }

        let job = InferenceJob(
            samples: recent,
            inputLength: inputLength,
            sampleRate: sampleRate,
            vocabSize: vocabSize,
            padIdx: vocab.first(where: { $0.value == "<pad>" })?.key ?? -1,
            targetIndices: targetIndices,
            vocab: vocab
        )
        inferenceInFlight = true
        let token = inferenceToken
        nonisolated(unsafe) let backgroundModel = model

        Task.detached(priority: .userInitiated) { [weak self] in
            let result = PhonemeDetector.analyze(model: backgroundModel, job: job)
            await MainActor.run {
                guard let self else { return }
                self.inferenceInFlight = false
                guard token == self.inferenceToken, self.isListening, !self.detected, let result else { return }
                self.apply(result)
            }
        }
    }

    /// The model run itself. Never runs on the main thread.
    nonisolated private static func analyze(model: MLModel, job: InferenceJob) -> InferenceResult? {
        let started = Date()
        var input = job.samples
        let mean = vDSP.mean(input)
        vDSP.add(-mean, input, result: &input)
        var std = vDSP.rootMeanSquare(input)
        if std < 1e-6 { std = 1 }
        vDSP.divide(input, std, result: &input)

        // Zero-pad to the model's fixed 10-second input
        if input.count < job.inputLength {
            input.append(contentsOf: [Float](repeating: 0, count: job.inputLength - input.count))
        }

        guard let mlArray = try? MLMultiArray(shape: [1, NSNumber(value: job.inputLength)], dataType: .float32) else {
            print("❌ PhonemeDetector: failed to create MLMultiArray")
            return nil
        }
        // One bulk copy instead of 160,000 individual NSNumber writes
        input.withUnsafeBufferPointer { src in
            mlArray.dataPointer.assumingMemoryBound(to: Float.self)
                .update(from: src.baseAddress!, count: job.inputLength)
        }

        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["audio": mlArray]),
              let prediction = try? model.prediction(from: features) else {
            print("❌ PhonemeDetector: model prediction failed")
            return nil
        }
        guard let logits = prediction.featureValue(for: "logp")?.multiArrayValue else {
            print("❌ PhonemeDetector: no 'logp' output from model")
            return nil
        }

        let totalFrames = logits.shape[1].intValue
        // Only check frames that correspond to our 2-second audio window (not zero-padding)
        let audioFrames = min(Int(Double(job.samples.count) / job.sampleRate / 0.02), totalFrames)
        let checkFrames = max(1, audioFrames)

        // Read the scores straight from memory when they're float32 (the normal case)
        let frameStride = logits.strides[1].intValue
        let classStride = logits.strides[2].intValue
        let floatPtr: UnsafeMutablePointer<Float>? = logits.dataType == .float32
            ? logits.dataPointer.assumingMemoryBound(to: Float.self) : nil

        var detectionCount = 0
        var nonPadFrames = 0
        var topPhonemes: [String: Int] = [:]
        var rBurstFrames = 0
        var maxRShare: Float = 0
        var row = [Float](repeating: 0, count: job.vocabSize)

        for frame in 0..<checkFrames {
            // Read this frame's scores
            for p in 0..<job.vocabSize {
                if let floatPtr {
                    row[p] = floatPtr[frame * frameStride + p * classStride]
                } else {
                    row[p] = logits[frame * job.vocabSize + p].floatValue
                }
            }
            // Top guess (old rule)
            var maxVal: Float = -Float.infinity
            var maxIdx = 0
            for p in 0..<job.vocabSize where row[p] > maxVal {
                maxVal = row[p]
                maxIdx = p
            }
            let phonemeName = job.vocab[maxIdx] ?? "?\(maxIdx)"
            topPhonemes[phonemeName, default: 0] += 1
            if maxIdx != job.padIdx {
                nonPadFrames += 1
                if job.targetIndices.contains(maxIdx) { detectionCount += 1 }
            }

            // Probabilities (softmax, safe whether the model outputs log-probs or raw scores)
            var total: Float = 0
            var target: Float = 0
            var pad: Float = 0
            for p in 0..<job.vocabSize {
                let e = expf(row[p] - maxVal)
                total += e
                if p == job.padIdx { pad = e } else if job.targetIndices.contains(p) { target += e }
            }
            guard total > 0 else { continue }
            let padProb = pad / total
            guard padProb < PhonemeDetector.padCeiling else { continue }
            let nonPad = total - pad
            let share = nonPad > 0 ? target / nonPad : 0
            maxRShare = max(maxRShare, share)
            if share >= PhonemeDetector.rShareThreshold { rBurstFrames += 1 }
        }

        let sorted = topPhonemes.sorted { $0.value > $1.value }.prefix(6)
        let topStr = sorted.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        let millis = Int(Date().timeIntervalSince(started) * 1000)
        return InferenceResult(detectionCount: detectionCount, nonPadFrames: nonPadFrames, topSummary: topStr,
                               rBurstFrames: rBurstFrames, maxRShare: maxRShare, millis: millis)
    }

    /// Back on the main actor: same decision rules as before.
    private func apply(_ result: InferenceResult) {
        let detectionCount = result.detectionCount
        let nonPadFrames = result.nonPadFrames
        let ratio = nonPadFrames > 0 ? Float(detectionCount) / Float(nonPadFrames) : 0

        print("📊 PhonemeDetector: '\(targetPhoneme)' burst \(result.rBurstFrames) frames, max share \(String(format: "%.0f", result.maxRShare * 100))%, top-guess \(detectionCount)/\(nonPadFrames) (\(String(format: "%.0f", ratio * 100))%) | \(result.millis) ms | top: \(result.topSummary)")

        // Generous: a short burst of strong R share anywhere in the last second,
        // or the old top-guess rule (kept as a fallback so nothing that passed before fails now).
        let burst = result.rBurstFrames >= Self.burstFramesNeeded
        let oldRule = ratio > 0.15 && detectionCount >= 1
        let isActive = burst || oldRule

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
            // CPU only: on a real iPhone, `.all` sends the model to the Neural Engine/GPU, whose
            // compiler rejects one of its transpose layers ("axes in perm tensor must be unique")
            // and the first prediction crashes the app. The simulator always runs on CPU, which is
            // why this never showed up there. The model is small, so CPU keeps up easily.
            config.computeUnits = .cpuOnly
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
        "s": ["s", "s.", "s:", "sʲ", "s̪", "s̪ː", "s^", "sx", "ɕ", "ɕʲ", "ʃ"],
        "r": [
            // Pure R consonant
            "ɹ", "ɹ.", "ɻ", "r", "r.", "rʲ", "r̝", "r̝̊", "r̩",
            // R-colored vowels
            "ɚ", "ɜ", "ɜː", "ɝ",
            // Vowel+R combinations (the model's main output for "errr")
            "əɜ", "ɑːɹ", "ɔːɹ", "ɛɹ", "ɪɹ", "ʊɹ", "oːɹ",
            // Schwa-R variants
            "ər1", "ər2", "ər4", "ər5", "ərɜ",
            // Other vowel+R-colored combinations
            "ɑɜ", "aɜ", "oɜ", "uɜ", "iɜ", "yɜ", "uəɜ", "aɪɚ",
            "aiɜ", "eiɜ", "ouɜ", "ɑuɜ",
            // Rounded vowels the model uses for sustained "errr"
            "ʉ", "øː", "ø",
        ],
        "l": ["l", "l̩", "lː", "l.", "l:"],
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
