import SwiftUI
import UIKit

// MARK: - Elephant River Hop Screen
// The child says each word; the elephant hops to the next stone. 9 stones, the 10th hop lands on the far bank.
// Word panel, listening meter, Skip, BEEMOO and narration are shared with MonkeyClimbScreenView (WordPracticeUI.swift).

struct RiverHopScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var phase: Phase = .intro
    @State private var currentStimulusIndex = 0
    @State private var hopsDone = 0
    @State private var trialId = UUID()
    @State private var showActionButton = false
    @State private var wordRecognizer = WordRecognizer()
    /// True while the current word is waiting to be said (or skipped). Guards against double triggers.
    @State private var awaitingWord = false

    @State private var bubbleVM: NarratedBubbleVM?
    /// BEEMOO's voice: pre-recorded clips (voice/beemoo/…), falling back to the system voice. Set on appear.
    @State private var narrationTrack: any NarrationTrack = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var praise = PraisePlayer()
    @State private var music = BackgroundMusicPlayer()

    // River + elephant physics scene (RiverHopModel.swift), stepped every frame by the display link
    @State private var river: RiverHopState?
    @State private var frameDriver = FrameDriver()

    private var config: RiverHopConfig? { screen.riverHop }
    private var stimuli: [StimulusConfig] { screen.stimuli ?? [] }
    private var currentStimulus: StimulusConfig? {
        guard currentStimulusIndex < stimuli.count else { return nil }
        return stimuli[currentStimulusIndex]
    }
    private var totalHops: Int { river?.hopCount ?? (config.map { $0.stones.count + 1 } ?? 1) }

    enum Phase { case intro, climbing, complete }
    private var beemooCentered: Bool { phase == .intro }

    var body: some View {
        GeometryReader { geo in
            let layout = WordPracticeLayout(size: geo.size)
            ZStack {
                // River, stones, elephant and splashes, drawn full-screen from the physics model
                riverScene

                // BEEMOO mascot
                beemooMascot(size: geo.size, layout: layout)

                // Speech bubble: beside the big BEEMOO (intro) or the small one (hopping)
                if let vm = bubbleVM {
                    if beemooCentered {
                        WordPracticeIntroBubble(vm: vm, layout: layout)
                    } else {
                        WordPracticeBubble(vm: vm, layout: layout)
                    }
                }

                // Start button (intro): under BEEMOO, in the same column
                if showActionButton {
                    Button { startHopping() } label: {
                        Text("Start hopping!")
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

                // Hopping: word panel + Skip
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
            .onChange(of: geo.size) { _, _ in fitScene(geo: geo, layout: WordPracticeLayout(size: geo.size)) }
        }
        .background {   // shown only until the scene images have loaded
            if screen.mascotAsset != nil {
                LinearGradient(colors: [Color(red: 0.36, green: 0.72, blue: 0.95), Color(red: 0.2, green: 0.75, blue: 0.82)],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            } else {
                JungleBackground()
            }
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

    // MARK: - River scene

    private func setUpScene(geo: GeometryProxy, layout: WordPracticeLayout) {
        guard river == nil, let config else { return }
        let state = RiverHopState(config: config)
        state.onLand = { reachedEnd in handleLanding(reachedEnd: reachedEnd) }
        river = state
        fitScene(geo: geo, layout: layout)
        frameDriver.onFrame = { dt in state.tick(dt: dt) }
        frameDriver.start()
        Task { await state.preload(apiClient: apiClient) }
    }

    /// The river is drawn edge to edge (under the safe areas), while the overlays stay inside them.
    /// Give the camera the full-screen size, and aim it at the middle of the area right of the word panel.
    private func fitScene(geo: GeometryProxy, layout: WordPracticeLayout) {
        guard let river else { return }
        let insets = geo.safeAreaInsets
        let fullW = geo.size.width + insets.leading + insets.trailing
        let fullH = geo.size.height + insets.top + insets.bottom
        let freeMinX = insets.leading + layout.columnMaxX
        let freeMaxX = insets.leading + geo.size.width
        river.anchorX = (freeMinX + freeMaxX) / 2 / max(fullW, 1)
        river.freeWidthFraction = (freeMaxX - freeMinX) / max(fullW, 1)
        river.updateScreenSize(screenW: fullW, screenH: fullH)
    }

    @ViewBuilder
    private var riverScene: some View {
        if let river, river.isReady {
            GeometryReader { geo in
                TimelineView(.animation) { _ in
                    ZStack {
                        backgroundLayer(river, size: geo.size)
                        Canvas { ctx, size in
                            drawForeground(river, in: &ctx, size: size)
                        }
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// The background (and drifting clouds), with the water/palms/ship shader when the level has motion.
    @ViewBuilder
    private func backgroundLayer(_ m: RiverHopState, size: CGSize) -> some View {
        let canvas = Canvas { ctx, size in drawBackground(m, in: &ctx, size: size) }
        if let motion = m.config.motion, let mask = m.motionMask, !reduceMotion {
            canvas.layerEffect(seaShader(m, motion: motion, mask: mask, size: size),
                               maxSampleOffset: CGSize(width: 40, height: 40))
        } else {
            canvas
        }
    }

    private func seaShader(_ m: RiverHopState, motion: SceneMotionConfig, mask: Image, size: CGSize) -> Shader {
        ShaderLibrary.seaSceneMotion(
            .float4(Float(size.width * m.anchorX), Float(size.height / 2), Float(m.camX), Float(m.camY)),
            .float(Float(m.zoom * (1 + m.punch))),
            .float2(Float(m.bw), Float(m.bh)),
            .float(Float(m.clock.truncatingRemainder(dividingBy: 3600))),
            .float4(Float(motion.oceanStrength), Float(motion.oceanSpeed), Float(motion.sparkle), Float(motion.swell)),
            .float4(Float(motion.palmSway), Float(motion.palmSpeed), 0, 0),
            .float4(Float(motion.shipBob), Float(motion.shipRock), Float(motion.shipSpeed), 0),
            .float4(Float(motion.horizonY), Float(motion.waterBottomY), Float(motion.shipPivotX), Float(motion.shipPivotY)),
            .image(mask),
            .float2(Float(size.width), Float(size.height))
        )
    }

    /// A context that draws in world units (pixels of the background) through the camera.
    private func worldContext(_ m: RiverHopState, _ ctx: GraphicsContext, size: CGSize) -> GraphicsContext {
        let zoom = m.zoom * (1 + m.punch)
        var world = ctx
        world.translateBy(x: size.width * m.anchorX, y: size.height / 2)
        world.scaleBy(x: zoom, y: zoom)
        world.translateBy(x: -m.camX, y: -m.camY)
        return world
    }

    private func drawBackground(_ m: RiverHopState, in ctx: inout GraphicsContext, size: CGSize) {
        guard let background = m.backgroundImage else { return }
        let world = worldContext(m, ctx, size: size)
        world.draw(Image(uiImage: background), in: CGRect(x: 0, y: 0, width: m.bw, height: m.bh))
        if let clouds = m.config.motion?.clouds {
            for (i, cloud) in clouds.enumerated() where i < m.cloudImages.count {
                guard let image = m.cloudImages[i] else { continue }
                let place = reduceMotion ? (x: CGFloat(cloud.x), alpha: CGFloat(1)) : m.cloudPlacement(i)
                guard place.alpha > 0 else { continue }
                var c = world
                c.opacity = Double(place.alpha)
                c.draw(Image(uiImage: image), in: CGRect(x: place.x, y: cloud.y, width: cloud.w, height: cloud.h))
            }
        }
    }

    /// Draws in world units (pixels of the river background) through the camera.
    /// The elephant is anchored at its feet, so squash, stretch and lean pivot on the stone.
    private func drawForeground(_ m: RiverHopState, in ctx: inout GraphicsContext, size: CGSize) {
        guard let stoneImage = m.stoneImage else { return }
        let world = worldContext(m, ctx, size: size)

        // Treasure chest (behind the hopper): soft shadow, glow once open, closed or open picture with a pop
        if let chest = m.config.chest, let closedImage = m.chestClosedImage {
            let c = chest.closed
            if let t = m.chestOpenTime, let openImage = m.chestOpenImage {
                let o = chest.open
                let glowAlpha = min(1, t * 3) * (0.55 + 0.15 * sin(t * 4))
                let center = CGPoint(x: chest.mouthX ?? (o.x + o.w * 0.5), y: chest.mouthY ?? (o.y + o.h * 0.4))
                let r = o.w * 0.95
                world.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                           with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.9, blue: 0.45).opacity(glowAlpha),
                                                                  Color(red: 1, green: 0.8, blue: 0.3).opacity(0)]),
                                                 center: center, startRadius: 0, endRadius: r))
                let pop = m.chestPop
                var g = world
                // pop about the chest's own bottom-center
                let base = CGPoint(x: chest.baseX ?? (o.x + o.w * 0.5), y: chest.baseY ?? (o.y + o.h))
                g.translateBy(x: base.x, y: base.y)
                g.scaleBy(x: pop, y: pop)
                g.draw(Image(uiImage: openImage), in: CGRect(x: o.x - base.x, y: o.y - base.y, width: o.w, height: o.h))
            } else {
                world.draw(Image(uiImage: closedImage), in: CGRect(x: c.x, y: c.y, width: c.w, height: c.h))
            }
        }

        // Ripples under the stones
        for r in m.ripples where r.age >= 0 {
            let u = r.age / r.lifetime
            let rx = 30 + u * 50, ry = 8 + u * 13
            world.stroke(
                Path(ellipseIn: CGRect(x: r.x - rx, y: r.y - ry, width: rx * 2, height: ry * 2)),
                with: .color(.white.opacity(Double(0.7 * (1 - u)))),
                lineWidth: 3 * (1 - u) + 0.5
            )
        }

        // Stones: the landing point (50% across, stoneLandingY down) sits on each stone position
        let sw = CGFloat(m.config.stoneWidth)
        let sh = sw * stoneImage.size.height / max(stoneImage.size.width, 1)
        let landingY = CGFloat(m.config.stoneLandingY)
        for (k, stone) in m.config.stones.enumerated() {
            let rect = CGRect(x: stone.x - sw / 2, y: stone.y - landingY * sh + m.stoneDip[k] + m.barrelBob(k),
                              width: sw, height: sh)
            world.draw(Image(uiImage: stoneImage), in: rect)
        }

        // Elephant
        let airborne = m.showsJumpFrame
        let pose = m.frame
        let frameImage: UIImage? = switch pose {
        case .jump: m.jumpImage
        case .fall: m.fallImage
        case .crouch: m.crouchImage
        case .stand: m.standImage
        }
        if let image = frameImage ?? m.standImage, let standImage = m.standImage {
            // With a crouch frame, the poses come from one sheet: draw each at its true size relative to standing.
            // Without one (the elephant), the jump frame is drawn 4% taller.
            let h = m.crouchImage != nil
                ? m.elephantHeight * image.size.height / max(standImage.size.height, 1)
                : m.elephantHeight * (airborne ? 1.04 : 1)
            let w = h * image.size.width / max(image.size.height, 1)
            let s = max(m.s, 0.01)
            let stone = m.index - 1
            let sink: CGFloat = (!airborne && stone >= 0 && stone < m.stoneDip.count)
                ? m.stoneDip[stone] + m.barrelBob(stone) : 0

            var elephant = world
            elephant.translateBy(x: m.pos.x, y: m.pos.y + sink)
            // Pitch about the body's middle, not the feet, so it tips like a real jump
            let pivotY = -h * 0.45
            elephant.translateBy(x: 0, y: pivotY)
            elephant.rotate(by: .radians(Double(m.lean)))
            elephant.translateBy(x: 0, y: -pivotY)
            // Squash and stretch about the feet, keeping the volume
            elephant.scaleBy(x: 1 / sqrt(s), y: s)
            // The feet (not the image center) go on the stone
            let anchorX = switch pose {
            case .jump: m.jumpAnchorX
            case .fall: m.fallAnchorX
            case .crouch: m.crouchAnchorX
            case .stand: m.standAnchorX
            }
            elephant.draw(Image(uiImage: image), in: CGRect(x: -w * anchorX, y: -h, width: w, height: h))
        }

        // Splash drops and confetti
        for d in m.drops {
            var p = world
            p.opacity = Double(d.alpha)
            p.translateBy(x: d.x, y: d.y)
            if d.isConfetti {
                p.rotate(by: .radians(Double(d.rotation)))
                p.fill(Path(CGRect(x: -d.radius, y: -d.radius * 0.5, width: d.radius * 2, height: d.radius)),
                       with: .color(Color(uiColor: d.color)))
            } else {
                p.fill(Path(ellipseIn: CGRect(x: -d.radius, y: -d.radius, width: d.radius * 2, height: d.radius * 2)),
                       with: .color(Color(uiColor: d.color)))
            }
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
    // listen → word heard (or adult taps / Skip) → stop → jump → landing → next word → listen again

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
        // On the last hop BEEMOO cheers when the elephant reaches the bank instead
        if !isFinalHop { praise.play() }
        hopElephant()
    }

    private func handleSkip() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "skip")
        hopElephant()
    }

    private var isFinalHop: Bool {
        guard let river else { return false }
        return river.index + 1 >= river.hopCount || currentStimulusIndex + 1 >= stimuli.count
    }

    private func hopElephant() {
        guard let river, river.phase == .idle, river.index < river.hopCount else { return }
        river.triggerHop()   // wind-up, arc, landing: all run in the physics model
    }

    /// Called by the physics model when the elephant's feet touch the next stone or the far bank.
    private func handleLanding(reachedEnd: Bool) {
        hopsDone = river?.index ?? hopsDone
        sfxPlayer.play("sfx/popEffect.mp3", from: apiClient)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        if reachedEnd && config?.chest != nil {
            Task {   // the chest bursts open a beat after the landing (RiverHopState.chestOpenAt)
                try? await Task.sleep(for: .milliseconds(300))
                sfxPlayer.play("sfx/popEffect.mp3", from: apiClient)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(reachedEnd ? 0 : 350))
            advanceStimulus()
        }
    }

    private func advanceStimulus() {
        let next = currentStimulusIndex + 1
        if next >= stimuli.count || hopsDone >= totalHops {
            phase = .complete
            let vm = NarratedBubbleVM(markerText: "You did it!", narrationTrack: narrationTrack)
            vm.isNarrationOff = !settings.narrationEnabled
            bubbleVM = vm
            vm.startNarration()
            Task {
                try? await Task.sleep(for: .milliseconds(2600))   // let the pull-back and confetti play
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
        let text = screen.text ?? "Help the elephant cross the river! Say the words!"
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

    private func startHopping() {
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .climbing
            showActionButton = false
        }
        river?.startHopping()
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
