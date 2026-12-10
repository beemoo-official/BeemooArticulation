import CoreML
import UIKit

/// The speech model (PhonemeCTC, ~305 MB on disk) loaded ONCE for the whole app and shared by every
/// `PhonemeDetector`. Before this, each game screen's detector loaded its own copy, so a level with three
/// "say the sound" games could hold several copies at once and iOS killed the app for using too much memory.
///
/// Rules (see the BEEMOO Memory Management Plan):
/// - Nothing outside this file calls `MLModel(contentsOf:)` for PhonemeCTC.
/// - The model is loaded the first time a detector needs it (same moment as before), then kept.
/// - On a memory warning it is released ONLY when no detector has used it for a few seconds and no model
///   run is in progress; the next detector to listen simply loads it again.
/// - Model runs go through `predictionLock`, so two detectors (e.g. one screen finishing while the next
///   starts) never run the shared model at the same instant.
final class PhonemeModelStore {
    static let shared = PhonemeModelStore()

    /// Serializes `prediction(from:)` on the shared model. Held only for the model call itself.
    nonisolated static let predictionLock = NSLock()

    private var cached: MLModel?
    /// Model runs started but not yet finished (they finish on the main actor)
    private var runsInFlight = 0
    /// Last time any detector was listening or running the model
    private var lastUsed = Date.distantPast
    /// A memory warning only releases the model after it has been idle at least this long
    private let idleBeforeRelease: TimeInterval = 5
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseIfIdle() }
        }
    }

    var isLoaded: Bool { cached != nil }

    /// The shared model, loading it on first use. Nil only if the model file is missing or broken.
    func model() -> MLModel? {
        if let cached { return cached }
        cached = Self.load()
        return cached
    }

    /// A detector is listening right now (called every check, even when the room is quiet)
    func markInUse() { lastUsed = Date() }

    func runStarted() {
        runsInFlight += 1
        lastUsed = Date()
    }

    func runFinished() {
        runsInFlight = max(0, runsInFlight - 1)
        lastUsed = Date()
    }

    private func releaseIfIdle() {
        guard cached != nil else { return }
        let idle = Date().timeIntervalSince(lastUsed)
        guard runsInFlight == 0, idle >= idleBeforeRelease else {
            print("⚠️ PhonemeModelStore: memory warning, model in use (runs: \(runsInFlight), idle \(String(format: "%.1f", idle)) s) - keeping it")
            return
        }
        cached = nil
        print("🧹 PhonemeModelStore: memory warning, released the idle speech model")
    }

    private static func load() -> MLModel? {
        guard let url = Bundle.main.url(forResource: "PhonemeCTC", withExtension: "mlmodelc") else {
            print("❌ PhonemeModelStore: PhonemeCTC.mlmodelc not found in bundle")
            return nil
        }
        do {
            let config = MLModelConfiguration()
            // CPU only: on a real iPhone, `.all` sends the model to the Neural Engine/GPU, whose
            // compiler rejects one of its transpose layers ("axes in perm tensor must be unique")
            // and the first prediction crashes the app. The simulator always runs on CPU, which is
            // why this never showed up there.
            config.computeUnits = .cpuOnly
            let model = try MLModel(contentsOf: url, configuration: config)
            print("✅ PhonemeModelStore: speech model loaded once for the whole app (\(url.lastPathComponent))")
            return model
        } catch {
            print("❌ PhonemeModelStore: failed to load model: \(error)")
            return nil
        }
    }
}
