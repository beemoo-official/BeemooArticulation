import AVFoundation
import Foundation

/// One audio-session setup shared by music, voice and the microphone during games.
/// Switching the session's category back and forth interrupts any music that is playing,
/// so the mic sets play+record once and narration leaves it alone after that.
enum GameAudioSession {
    /// Whether we've already activated the session. setActive(true) blocks the main thread for a
    /// moment on a real iPhone, and it used to run every time the mic started listening and every
    /// time a voice line played, which showed up as lag. Now it runs once, and again only after
    /// something (a call, Siri, a media-services reset) has taken the audio away.
    private static var isActive = false
    private static var observing = false

    /// Play + record, through the loudspeaker. Applied only if it isn't already the active setup.
    static func activate() throws {
        observeInterruptions()
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord || s.mode != .default {
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            isActive = false
        }
        if !isActive {
            try s.setActive(true)
            isActive = true
        }
    }

    /// For narration/music: keep play+record if the mic already set it, otherwise plain playback.
    static func prepareForPlayback() {
        observeInterruptions()
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord {
            try? s.setCategory(.playback, mode: .spokenAudio)
            isActive = false
        }
        if !isActive {
            try? s.setActive(true)
            isActive = true
        }
    }

    private static func observeInterruptions() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { MainActor.assumeIsolated { isActive = false } }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { isActive = false }
        }
    }
}

/// Loops a music track from the backend (e.g. "music/silly_walks.m4a") for the length of a game.
/// The track is downloaded once and cached on disk. If something interrupts it (a call, Siri,
/// an audio route change), it picks up again.
final class BackgroundMusicPlayer {
    private var player: AVAudioPlayer?
    private var wantsToPlay = false
    private let volume: Float
    private var observers: [NSObjectProtocol] = []

    init(volume: Float = 0.35) {
        self.volume = volume
        Self.live.add(self)
    }

    // MARK: Ducking while the mic listens
    // Music from the phone's own speaker leaks into the mic and blurs short words, so while a word game
    // is listening, every playing track drops to a quarter of its volume, and comes back afterwards.

    private static var micListening = false
    private static let live = NSHashTable<BackgroundMusicPlayer>.weakObjects()

    /// Called by WordRecognizer when the mic starts / stops listening
    static func setMicListening(_ on: Bool) {
        guard on != micListening else { return }
        micListening = on
        for p in live.allObjects { p.applyVolume(fade: on ? 0.25 : 0.6) }
    }

    private var currentVolume: Float { Self.micListening ? volume * 0.25 : volume }

    private func applyVolume(fade: TimeInterval) {
        guard wantsToPlay, let player else { return }
        player.setVolume(currentVolume, fadeDuration: fade)
    }

    private static let enabledKey = "beemoo.musicEnabled"

    /// The Settings switch for game music. Saved, so the choice sticks between launches; on by default.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    func start(_ path: String, apiClient: APIClient) {
        guard Self.isEnabled else { return }
        wantsToPlay = true
        observeInterruptions()
        Task { @MainActor in
            guard let data = await Self.load(path, apiClient: apiClient),
                  self.wantsToPlay,
                  let player = try? AVAudioPlayer(data: data) else { return }
            // Start in play+record so the mic opening later doesn't switch modes mid-song.
            try? GameAudioSession.activate()
            player.numberOfLoops = -1          // loop forever
            player.volume = 0
            player.prepareToPlay()
            player.play()
            player.setVolume(self.currentVolume, fadeDuration: 1.0)
            self.player = player
        }
    }

    /// Restarts the loop if it was stopped by an interruption.
    func resumeIfNeeded() {
        guard wantsToPlay, let player, !player.isPlaying else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    func stop() {
        wantsToPlay = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        guard let player else { return }
        player.setVolume(0, fadeDuration: 0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { player.stop() }
        self.player = nil
    }

    private func observeInterruptions() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Give the session a moment to settle, then carry on.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.resumeIfNeeded() }
                }
            })
        }
    }

    private static func load(_ path: String, apiClient: APIClient) async -> Data? {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("beemoo-music", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cached = cacheDir.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_"))
        if let data = try? Data(contentsOf: cached) { MediaLog.cache(path); return data }
        guard let (data, response) = try? await MediaLog.fetch(apiClient.mediaURL(for: path)),
              let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else { return nil }
        try? data.write(to: cached, options: .atomic)
        return data
    }
}
