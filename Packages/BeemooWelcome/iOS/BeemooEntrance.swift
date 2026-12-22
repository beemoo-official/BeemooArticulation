import SwiftUI
import RealityKit
import AVFoundation

enum GreetingAssets {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }
    static func url(_ name: String, _ ext: String) throws -> URL {
        guard let url = bundle.url(forResource:name,withExtension:ext) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }
    struct Take: Sendable {
        let motion: WelcomeMotion
        let idle: IdleTrack
        let skeleton: SkeletonTrack
        init() throws {
            let decoder = JSONDecoder()
            func read<T: Decodable>(_ name:String) throws -> T {
                try decoder.decode(T.self,from:Data(contentsOf:GreetingAssets.url(name,"json")))
            }
            idle = try read("Idle")
            skeleton = try read("Skeleton")
            motion = try read("Welcome")
            try idle.validate()
            _ = try skeleton.bindings()
            try motion.validate(idle:idle,skeleton:skeleton)
        }
    }
}

@MainActor private final class WelcomeTick: NSObject {
    weak var actor: WelcomeActor?
    @objc func update(_ link: CADisplayLink) {
        guard let actor else { link.invalidate(); return }
        actor.draw()
    }
}

@MainActor private final class WelcomeActor: ObservableObject {
    // Stage one actor while the app is already showing its splash screen.
    // Only the first welcome view can take ownership of its RealityKit entities.
    private static var staged: WelcomeActor?

    static func preload() {
        guard staged == nil else { return }
        let actor = WelcomeActor()
        staged = actor
        actor.frames.request(WelcomePlayback.entrance(at: 0, reduced: false))
        actor.prepare()
    }

    static func discardPreload() {
        staged?.preparation?.cancel()
        staged?.frames.clear()
        staged = nil
    }

    static func acquire(renderedOnly: Bool) -> WelcomeActor {
        if renderedOnly {
            let actor = WelcomeActor()
            actor.prepare(renderedOnly: true)
            return actor
        }
        if let ready = staged {
            staged = nil
            ready.rig = ready.readyRig
            if ready.rig != nil { ready.frames.clear() }
            return ready
        }
        let actor = WelcomeActor()
        actor.prepare()
        return actor
    }

    @Published private(set) var posterOnly = false
    @Published private(set) var renderedFrame: CGImage?
    private let frames = WelcomeFrameBuffer(folder: GreetingAssets.bundle.resourceURL ?? GreetingAssets.bundle.bundleURL)
    private var requestedFrame: WelcomePlayback.Frame?
    private var greetingEnabled = true
    var cropped: Bool {
        if case .idle = previousFrame { return true }
        return false
    }
    @Published private(set) var rig: BeemooRig?
    private var previousFrame: WelcomePlayback.Frame?
    var frameAlignment: CGFloat {
        if case .greeting(let index) = previousFrame {
            return WelcomeMotion.frameAlignment(index)
        }
        return 0.5
    }
    private var preparation: Task<Void, Never>?
    private var readyRig: BeemooRig?
    private var motion: WelcomeMotion?
    private var player: AVAudioPlayer?
    private var clock: CADisplayLink?
    private var start: CFTimeInterval?
    private var idleStart: CFTimeInterval?
    private var audioAttempted = false
    private var audioActive = false
    private var visible = false
    private var reduced = false
    private var played = false
    private var sound = true
    var widthRatio: Float = 1
    var prepareAudio: (@MainActor () -> Void)?

    private func prepare(renderedOnly: Bool = false) {
        preparation = Task { [weak self] in
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try GreetingAssets.Take()
                }.value
                try Task.checkCancellation()
                self?.motion = data.motion
                guard self != nil, !renderedOnly else { return }
                let model = try await Entity(contentsOf: GreetingAssets.url("Beemoo", "usdz"))
                try Task.checkCancellation()
                guard self != nil else { return }
                let candidate = try BeemooRig(model: model, track: data.idle, skeleton: data.skeleton)
                guard candidate.hasFullSkeleton else { return }
                candidate.model.isEnabled = false
                self?.readyRig = candidate
                if self?.played == false { self?.frames.clear() }
            } catch {
                // A missing or incomplete rig can still play both rendered sequences.
            }
        }
    }

    private func showFrame(_ frame: WelcomePlayback.Frame) {
        guard requestedFrame != frame else { return }
        requestedFrame = frame
        frames.request(frame) { [weak self] frame, image in
            guard let self, self.visible, self.rig == nil else { return }
            guard let image else { self.posterOnly = true; return }
            self.previousFrame = frame
            self.renderedFrame = image
        }
    }

    func setGreetingEnabled(_ enabled: Bool) {
        greetingEnabled = enabled
        if !enabled {
            // Preserve the pose and clock even if the family advances mid-word.
            // Silence this take so the name preview always has the floor.
            audioAttempted = true
            if audioActive { player?.setVolume(0, fadeDuration: 0.12) }
        }
    }

    func configure(shown: Bool, reduced: Bool, sound: Bool) {
        self.sound = sound
        player?.volume = sound && greetingEnabled ? 1 : 0
        let changed = self.reduced != reduced
        self.reduced = reduced
        visible = shown
        if !shown {
            interrupt()
            clock?.invalidate()
            clock = nil
            rig?.animateIdle(false)
            frames.clear()
            requestedFrame = nil
        } else if !played && greetingEnabled {
            play()
        } else if start == nil {
            played = true
            rig?.model.isEnabled = true
            beginIdle()
        } else if changed {
            draw()
        }
    }

    private func runClock() {
        let rate = rig != nil && start == nil ? 30 : 60
        if let clock {
            clock.preferredFramesPerSecond = rate
            clock.isPaused = false
            return
        }
        let target = WelcomeTick()
        target.actor = self
        let link = CADisplayLink(target: target, selector: #selector(WelcomeTick.update(_:)))
        link.preferredFramesPerSecond = rate
        link.add(to: .main, forMode: .common)
        clock = link
    }

    func play() {
        guard visible, greetingEnabled, start == nil else { return }
        // Keep one renderer for a whole performance, including its idle loop.
        // An import finishing during the flight becomes available on replay.
        if rig == nil, let readyRig {
            rig = readyRig
            renderedFrame = nil
            previousFrame = nil
            requestedFrame = nil
            frames.clear()
        }
        played = true
        posterOnly = false
        rig?.animateIdle(false)
        idleStart = nil
        audioAttempted = false
        audioActive = false
        let offset = reduced ? WelcomeMotion.voiceLead : WelcomePlayback.firstVisibleTime
        start = CACurrentMediaTime() - offset
        draw()
        rig?.model.isEnabled = true
        runClock()
    }

    private func startAudio(at start: CFTimeInterval) {
        audioAttempted = true
        guard sound, greetingEnabled else { return }
        prepareAudio?()
        if player == nil, let url = try? GreetingAssets.url("Welcome", "wav") {
            player = try? AVAudioPlayer(contentsOf: url)
        }
        guard let player, abs(player.duration - WelcomePlayback.duration) < 0.01,
              player.prepareToPlay() else { return }
        player.volume = 1
        // The WAV includes the silent flight. Seek past time already shown.
        player.currentTime = CACurrentMediaTime() - start
        audioActive = player.play()
    }

    func interrupt() {
        guard start != nil else { return }
        player?.stop()
        audioActive = false
        start = nil
        beginIdle()
    }

    private func beginIdle() {
        idleStart = CACurrentMediaTime()
        if let rig {
            rig.beginIdle()
            rig.animateIdle(visible && !reduced)
        } else if visible {
            showFrame(.idle(0))
        }
        if visible && !reduced && !posterOnly { runClock() }
        else { clock?.isPaused = true }
    }

    func draw() {
        guard visible else { return }
        let now = CACurrentMediaTime()
        guard let start else {
            guard !reduced, let idleStart else { return }
            if let rig { rig.apply(.rest) }
            else { showFrame(.idle(WelcomePlayback.idleIndex(at: now - idleStart))) }
            return
        }
        var t = now - start
        if audioActive, let player {
            guard player.isPlaying else { interrupt(); return }
            t = player.currentTime
        }
        guard t < WelcomePlayback.duration else { interrupt(); return }
        if let rig, let motion {
            let pose = motion.sample(at: t, widthRatio: widthRatio, reduced: reduced)
            rig.present(pose.face, joints: pose.joints)
        } else {
            showFrame(WelcomePlayback.entrance(at: t, reduced: reduced))
        }
        // Let the first flight frames reach the screen before opening the audio device.
        if !audioAttempted && t >= 0.25 { startAudio(at: start) }
    }
}

/// Place in the illustration slot above the welcome title. Tapping replays the greeting.
public struct BeemooEntrance: View {
    private let sound: Bool
    private let greetingEnabled: Bool
    private let prepareAudio: (@MainActor () -> Void)?
    @StateObject private var actor: WelcomeActor
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var shown = false

    /// Warm the first view during existing startup work without starting playback.
    public static func preload() { WelcomeActor.preload() }
    public static func discardPreload() { WelcomeActor.discardPreload() }

    public init(sound: Bool = true, useRenderedFrames: Bool = false, greetingEnabled: Bool = true,
                prepareAudio: (@MainActor () -> Void)? = nil) {
        self.sound = sound
        self.greetingEnabled = greetingEnabled
        self.prepareAudio = prepareAudio
        _actor = StateObject(wrappedValue: WelcomeActor.acquire(renderedOnly: useRenderedFrames))
    }

    public var body: some View {
        GeometryReader { box in
            let frameWidth = min(box.size.width, box.size.height * 946 / 880)
            let stageWidth = actor.rig == nil ? frameWidth : box.size.width
            ZStack {
                if let rig = actor.rig {
                    RealityView { content in
                        content.camera = .virtual
                        let camera = Entity()
                        let distance: Float = 8
                        let fov: Float = 360 / .pi * atan(1.28 * 880 / 946 / (2*distance))
                        camera.components.set(PerspectiveCameraComponent(near:0.1,far:16,
                            fieldOfViewInDegrees:fov,fieldOfViewOrientation:.vertical))
                        camera.look(at:[0,0.515,0],from:[0,0.798,distance],relativeTo:nil)
                        content.add(camera)
                        for (pos,strength): (SIMD3<Float>,Float) in [([-1.4,2.8,2.6],1180),([2,1.5,1.3],490)] {
                            let light = DirectionalLight()
                            light.light.intensity = strength
                            light.look(at:.zero,from:pos,relativeTo:nil)
                            content.add(light)
                        }
                        content.add(rig.model)
                    } placeholder: { Color.clear }
                }
                if let frame = actor.renderedFrame, !actor.posterOnly {
                    // The hover frames omit only the transparent outer margins.
                    Image(decorative: frame, scale: 1)
                        .resizable().scaledToFit()
                        .frame(width: actor.cropped ? frameWidth * 510 / 946 : frameWidth)
                        .transaction { $0.animation = nil }
                }
                if actor.posterOnly, let url = try? GreetingAssets.url("WelcomePoster","png"),
                   let poster = UIImage(contentsOfFile:url.path) {
                    Image(uiImage:poster).resizable().scaledToFit()
                }
            }
            .frame(width:stageWidth,height:box.size.height)
            .offset(x:(box.size.width - stageWidth) * actor.frameAlignment)
            .onChange(of:box.size,initial:true) {
                actor.widthRatio = Float(box.size.width/max(1,box.size.height))*880/946
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { actor.play() }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(actor.posterOnly ? "Beemoo" : "Replay Beemoo’s greeting")
        .accessibilityAddTraits(actor.posterOnly ? .isImage : .isButton)
        .accessibilityAction { actor.play() }
        .onAppear {
            actor.setGreetingEnabled(greetingEnabled)
            actor.prepareAudio = prepareAudio
            shown = true
            refresh()
        }
        .onDisappear { shown = false; refresh() }
        .onChange(of:greetingEnabled) { actor.setGreetingEnabled(greetingEnabled) }
        .onChange(of:phase) { refresh() }
        .onChange(of:reduced) { refresh() }
        .onChange(of:sound) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                actor.interrupt()
            }
        }
    }
    private func refresh() {
        actor.configure(shown:shown && phase == .active,reduced:reduced,sound:sound)
    }
}
