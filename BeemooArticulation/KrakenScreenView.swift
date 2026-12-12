import SwiftUI
import UIKit

// MARK: - Scare Off the Kraken Screen
// A kraken has its tentacles up around the pirate ship. Each word the child says makes it nervously pull one tentacle
// back under the sea; on the last word it gets a fright and sinks away, and the pirate cheers. Word panel, listening
// meter, Skip, BEEMOO and narration are shared with the other word games (WordPracticeUI.swift).

struct KrakenScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var phase: Phase = .intro
    @State private var currentStimulusIndex = 0
    @State private var trialId = UUID()
    @State private var showActionButton = false
    @State private var wordRecognizer = WordRecognizer()
    /// True while the current word is waiting to be said (or skipped). Guards against double triggers.
    @State private var awaitingWord = false

    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: any NarrationTrack = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var praise = PraisePlayer()
    @State private var music = BackgroundMusicPlayer()

    @State private var scene: KrakenState?
    @State private var frameDriver = FrameDriver()

    private var config: KrakenConfig? { screen.kraken }
    private var stimuli: [StimulusConfig] { screen.stimuli ?? [] }
    private var currentStimulus: StimulusConfig? {
        guard currentStimulusIndex < stimuli.count else { return nil }
        return stimuli[currentStimulusIndex]
    }

    enum Phase { case intro, climbing, complete }
    private var beemooCentered: Bool { phase == .intro }

    var body: some View {
        GeometryReader { geo in
            let layout = WordPracticeLayout(size: geo.size, cardHugsLeft: true)
            ZStack {
                sceneView

                beemooMascot(size: geo.size, layout: layout)

                if let vm = bubbleVM {
                    if beemooCentered {
                        WordPracticeIntroBubble(vm: vm, layout: layout)
                    } else {
                        WordPracticeBubble(vm: vm, layout: layout)
                    }
                }

                if showActionButton {
                    Button { startPulling() } label: {
                        Text("Scare it away!")
                            .font(.baloo2(layout.isCompact ? 22 : 26))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, layout.isCompact ? 10 : 14)
                            .background(Capsule().fill(Color.bmConceptGreen))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .position(x: layout.introBeemooCenter.x, y: layout.introButtonY)
                    .transition(.scale.combined(with: .opacity))
                }

                if phase == .climbing, let stimulus = currentStimulus {
                    WordPracticePanel(
                        stimulus: stimulus,
                        layout: layout,
                        recognizer: wordRecognizer,
                        awaitingWord: awaitingWord,
                        onSpeaker: {
                            // Pause listening while the app says the word, so it can't hear itself.
                            wordRecognizer.stop()
                            narrationTrack.speak(stimulus.targetWord, onWord: { _ in }, onFinish: {
                                if awaitingWord { listenForCurrentWord() }
                            })
                        },
                        onConfirm: { handleCorrect() }
                    )
                    WordPracticeSkipButton(layout: layout, enabled: awaitingWord) { handleSkip() }
                }
            }
            .onAppear { setUpScene(geo: geo, layout: layout) }
            .onChange(of: geo.size) { _, _ in fitScene(geo: geo, layout: WordPracticeLayout(size: geo.size, cardHugsLeft: true)) }
        }
        .background {   // shown only until the scene images have loaded
            LinearGradient(colors: [Color(red: 0.05, green: 0.35, blue: 0.62), Color(red: 0.02, green: 0.16, blue: 0.36)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
        .onAppear {
            praise.configure(apiClient: apiClient)
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient)
            // Music off in the word games for now: it leaks from the speaker into the mic and Apple
            // transcribes it as words ("now now now"). Restore this line to bring it back.
            // music.start("music/silly_walks.m4a", apiClient: apiClient)
            phase = .intro
            startIntroNarration()
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            praise.stop()
            wordRecognizer.stop()
            frameDriver.stop()
            music.stop()
        }
        .onChange(of: wordRecognizer.isListening) { _, _ in music.resumeIfNeeded() }
    }

    // MARK: - Scene

    private func setUpScene(geo: GeometryProxy, layout: WordPracticeLayout) {
        guard scene == nil, let config else { return }
        let state = KrakenState(config: config, steps: max(stimuli.count, 1))
        state.onReacted = { done in handleReacted(done: done) }
        scene = state
        fitScene(geo: geo, layout: layout)
        frameDriver.onFrame = { dt in state.tick(dt: dt) }
        frameDriver.start()
        Task { await state.preload(apiClient: apiClient) }
    }

    /// The scene is drawn edge to edge (under the safe areas); the whole kraken scene is fitted between the word card
    /// and the right edge of the safe area, whatever the device.
    private func fitScene(geo: GeometryProxy, layout: WordPracticeLayout) {
        guard let scene else { return }
        let insets = geo.safeAreaInsets
        let fullW = geo.size.width + insets.leading + insets.trailing
        let fullH = geo.size.height + insets.top + insets.bottom
        let gap: CGFloat = layout.isCompact ? 12 : 20
        scene.freeMinX = insets.leading + layout.cardMaxX + gap
        scene.freeMaxX = insets.leading + geo.size.width - gap
        scene.updateScreenSize(screenW: fullW, screenH: fullH)
    }

    @ViewBuilder
    private var sceneView: some View {
        if let scene, scene.isReady {
            TimelineView(.animation) { _ in
                Canvas { ctx, size in
                    drawScene(scene, in: &ctx, size: size)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }


    private func drawScene(_ m: KrakenState, in ctx: inout GraphicsContext, size: CGSize) {
        guard let background = m.backgroundImage, let ship = m.shipImage else { return }
        let screen = ctx
        var world = ctx
        world.scaleBy(x: m.zoom, y: m.zoom)
        world.translateBy(x: -m.camX, y: -m.camY)

        seaLayer(m, screen: screen, size: size, clip: nil) { w in
            w.draw(Image(uiImage: background), in: CGRect(x: m.bx, y: m.by, width: m.bw, height: m.bh))
        }

        // Back to front: the kraken's head, the tentacles behind the ship, the pirate, the ship, the tentacles in front.
        drawHead(m, in: world, screen: screen, size: size)
        drawTentacles(m, in: world, front: false, screen: screen, size: size)

        let cfg = m.config
        if let p = cfg.pirate, let img = (m.isGone ? m.cheerImage : m.pirateImage) ?? m.pirateImage {
            // the pirate on deck, behind the ship's side: worried, then jumping for joy once the kraken has gone
            let jump = m.isGone ? -abs(sin(m.clock * 5.2)) * 24 : 0
            let shiver = m.isGone ? 0 : 1.5 * sin(m.clock * 9)
            let h = CGFloat(p.h), w = h * img.size.width / max(img.size.height, 1)
            world.draw(Image(uiImage: img), in: CGRect(x: CGFloat(p.x + p.w / 2) - w / 2 + shiver, y: CGFloat(p.y) + jump, width: w, height: h))
        }

        // the ship rocks gently on the water, about the middle of its waterline (the bottom of its picture)
        let s = cfg.ship
        var shipCtx = world
        shipCtx.translateBy(x: CGFloat(s.x + s.w / 2), y: CGFloat(s.y + s.h) + 2 * sin(m.clock * 1.2))
        shipCtx.rotate(by: .radians(Double(0.008 * sin(m.clock * 0.9))))
        shipCtx.draw(Image(uiImage: ship), in: CGRect(x: -s.w / 2, y: -s.h, width: s.w, height: s.h))
        drawWater(m.shipWaterImage, cfg.shipWater, m, screen: screen, size: size)

        drawTentacles(m, in: world, front: true, screen: screen, size: size)

        // Splashes, ripples and bubbles
        for p in m.particles {
            var g = world
            g.opacity = Double(p.alpha)
            let r = p.radius
            switch p.kind {
            case .drop:
                let speed = max(hypot(p.vx, p.vy), 1)
                let len = min(speed * 0.022, r * 3)
                var streak = Path()
                streak.move(to: CGPoint(x: p.x - p.vx / speed * len, y: p.y - p.vy / speed * len))
                streak.addLine(to: CGPoint(x: p.x, y: p.y))
                g.stroke(streak, with: .color(Color(red: 0.88, green: 0.97, blue: 1).opacity(0.9)),
                         style: StrokeStyle(lineWidth: r * 1.6, lineCap: .round))
            case .bubble:
                let c = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                g.fill(c, with: .color(.white.opacity(0.25)))
                g.stroke(c, with: .color(.white.opacity(0.85)), lineWidth: max(1.2, r * 0.2))
            }
        }
    }

    /// The kraken's head peeking up out of the water: hidden below its waterline and fading into the sea just above it;
    /// blinking, then scared and sinking away at the end.
    private func drawHead(_ m: KrakenState, in world: GraphicsContext, screen: GraphicsContext, size: CGSize) {
        let pose = m.headPose()
        let blink = pose.scared ? nil : m.blinkFrame.flatMap { $0 < m.headBlinkImages.count ? m.headBlinkImages[$0] : nil }
        guard let img = (pose.scared ? m.headScaredImage : blink) ?? m.headImage else { return }
        let h = m.config.head
        // nothing of it shows below the bottom of its wave (that is all under water)
        let bottom = m.config.headWater.map { CGFloat($0.y + $0.h) - 2 } ?? CGFloat(h.y + h.h)
        var g = world
        g.clip(to: Path(CGRect(x: CGFloat(h.x) - 50, y: bottom - 4000, width: CGFloat(h.w) + 100, height: 4000)))
        g.draw(Image(uiImage: img), in: CGRect(x: CGFloat(h.x), y: CGFloat(h.y) + pose.down, width: CGFloat(h.w), height: CGFloat(h.h)))
        drawWater(m.headWaterImage, m.config.headWater, m, screen: screen, size: size)
    }

    /// A piece of the sea, cut out along a wave crest, drawn back in front of something coming out of the water.
    /// It goes through the same sea motion as the background, so it moves with the sea around it.
    private func drawWater(_ image: UIImage?, _ frame: KrakenConfig.Frame?, _ m: KrakenState, screen: GraphicsContext, size: CGSize) {
        guard let image, let f = frame else { return }
        let rect = CGRect(x: f.x, y: f.y, width: f.w, height: f.h)
        seaLayer(m, screen: screen, size: size, clip: rect) { w in
            w.draw(Image(uiImage: image), in: rect)
        }
    }

    /// Draws sea (world coordinates) through the sea-motion shader. `clip` (world) keeps the layer small.
    private func seaLayer(_ m: KrakenState, screen: GraphicsContext, size: CGSize, clip: CGRect?,
                          draw: (GraphicsContext) -> Void) {
        var c = screen
        if let r = clip {
            let pad: CGFloat = 12
            c.clip(to: Path(CGRect(x: (r.minX - m.camX) * m.zoom - pad, y: (r.minY - m.camY) * m.zoom - pad,
                                   width: r.width * m.zoom + pad * 2, height: r.height * m.zoom + pad * 2)))
        }
        c.drawLayer { layer in
            var w = layer
            if let shader = seaShader(m, size: size) {
                w.addFilter(.layerShader(shader, maxSampleOffset: CGSize(width: 10, height: 10)))
            }
            w.scaleBy(x: m.zoom, y: m.zoom)
            w.translateBy(x: -m.camX, y: -m.camY)
            draw(w)
        }
    }

    private func seaShader(_ m: KrakenState, size: CGSize) -> Shader? {
        guard !reduceMotion, let s = m.config.seaMotion else { return nil }
        return ShaderLibrary.krakenSea(
            .float4(Float(m.camX), Float(m.camY), Float(m.zoom), Float(m.clock)),
            .float4(Float(s.strength), Float(s.speed), Float(s.shade), 0),
            .float4(Float(s.horizonY), Float(s.nearY), 1672, 941),
            .float2(Float(size.width), Float(size.height))
        )
    }

    /// The tentacles on one side of the ship. Each is drawn in thin horizontal slices, each slice shifted sideways a
    /// little more towards the tip, so it waves like a living tentacle; it leans and sways about the point where it
    /// comes out of the water, and nothing of it shows below that line.
    private func drawTentacles(_ m: KrakenState, in world: GraphicsContext, front: Bool, screen: GraphicsContext, size: CGSize) {
        // farthest first (higher up the picture), so nearer tentacles and their waves are drawn over farther ones
        let order = m.config.tentacles.indices
            .filter { (m.config.tentacles[$0].front ?? false) == front && $0 < m.tentacleImages.count }
            .sorted { m.config.tentacles[$0].baseY < m.config.tentacles[$1].baseY }
        for i in order {
            let t = m.config.tentacles[i]
            guard let img = m.tentacleImages[i] else { continue }
            let pose = m.tentaclePose(i)
            let w = CGFloat(t.w), h = CGFloat(t.h)
            let baseX = CGFloat(t.baseX), baseY = CGFloat(t.baseY)
            if pose.down >= h + 50 { continue }                 // gone under

            let bottom = t.water.map { CGFloat($0.y + $0.h) - 2 } ?? baseY
            do {
                var g = world
                g.clip(to: Path(CGRect(x: baseX - w * 3, y: bottom - 4000, width: w * 6, height: 4000)))
                // (its flat bottom sits a little under the water, so the cut never shows)
                g.translateBy(x: baseX + pose.shake * 3, y: baseY + pose.down + h * 0.016)
                g.rotate(by: .radians(Double(pose.angle)))
                if t.flip ?? false { g.scaleBy(x: -1, y: 1) }

                let slices = i < m.tentacleSlices.count ? m.tentacleSlices[i] : []
                let n = CGFloat(KrakenState.sliceCount)
                if slices.isEmpty {
                    g.draw(Image(uiImage: img), in: CGRect(x: -w / 2, y: -h, width: w, height: h))
                }
                for (k, part) in slices.enumerated() {
                    // slice k runs from height k/n (water) to (k+1)/n (towards the tip)
                    let f0 = CGFloat(k) / n, f1 = CGFloat(k + 1) / n
                    let dx = m.bend(i, at: (f0 + f1) / 2) * ((t.flip ?? false) ? -1 : 1)
                    g.draw(Image(decorative: part, scale: 1), in: CGRect(x: -w / 2 + dx, y: -h * f1, width: w, height: h * (f1 - f0) + 1))
                }
            }
            drawWater(i < m.tentacleWaterImages.count ? m.tentacleWaterImages[i] : nil, t.water, m, screen: screen, size: size)
        }
    }

    // MARK: - BEEMOO

    private func beemooMascot(size: CGSize, layout: WordPracticeLayout) -> some View {
        RemoteImage(filename: screen.mascotAsset ?? "mascot/BEEMOO_02_Flying_Hovering.png")
            .scaledToFit()
            .frame(
                width: beemooCentered ? layout.introBeemooSize : layout.beemooSize,
                height: beemooCentered ? layout.introBeemooSize : layout.beemooSize
            )
            .position(beemooCentered ? layout.introBeemooCenter : layout.beemooCenter)
            .animation(.spring(duration: 0.6, bounce: 0.2), value: phase)
    }

    // MARK: - Word lifecycle
    // listen → word heard (or adult taps / Skip) → stop → a tentacle goes under → next word → listen again

    private func listenForCurrentWord() {
        guard phase == .climbing, let word = currentStimulus?.targetWord else { return }
        awaitingWord = true
        wordRecognizer.listen(for: word) { handleCorrect() }
    }

    private func handleCorrect() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "correct")
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        if !isFinalStep { praise.play() }
        scene?.react()
    }

    private func handleSkip() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "skip")
        scene?.react()
    }

    private var isFinalStep: Bool { currentStimulusIndex + 1 >= stimuli.count }

    /// Called by the model once a tentacle has gone under (`done` once the whole kraken has gone).
    private func handleReacted(done: Bool) {
        UIImpactFeedbackGenerator(style: done ? .medium : .soft).impactOccurred()
        if done { sfxPlayer.play("sfx/popEffect.mp3", from: apiClient) }
        Task {
            try? await Task.sleep(for: .milliseconds(done ? 0 : 150))
            advanceStimulus(reachedTop: done)
        }
    }

    private func advanceStimulus(reachedTop: Bool) {
        let next = currentStimulusIndex + 1
        if reachedTop || next >= stimuli.count {
            phase = .complete
            let vm = NarratedBubbleVM(markerText: "You did it!", narrationTrack: narrationTrack)
            vm.isNarrationOff = !settings.narrationEnabled
            bubbleVM = vm
            vm.startNarration()
            Task {
                try? await Task.sleep(for: .milliseconds(3000))   // let the pirate cheer
                onAdvance()
            }
            return
        }
        currentStimulusIndex = next
        trialId = UUID()
        listenForCurrentWord()
    }

    private func logTrial(stimulus: StimulusConfig, outcome: String) {
        trialLogger.log(TrialRecord(
            id: trialId, screenId: screen.n, activityId: activityId,
            concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
            stimulusId: stimulus.stimulusId, targetWord: stimulus.targetWord,
            targetPosition: stimulus.targetPosition, stimulusType: "word",
            firstAttemptOutcome: outcome
        ))
    }

    // MARK: - Narration

    private func startIntroNarration() {
        let text = screen.text ?? "Oh no, a kraken! Say the words to scare it away!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()
        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            withAnimation(.spring(duration: 0.35)) { showActionButton = true }
        }
    }

    private func startPulling() {
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .climbing
            showActionButton = false
        }
        let text = "Say the word!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            listenForCurrentWord()
        }
    }
}
