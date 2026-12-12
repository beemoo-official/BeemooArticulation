import SwiftUI
import UIKit

// MARK: - Raise the Anchor Screen
// The child says each word; the anchor is hauled up one step through a tall underwater scene, past the reef
// and its sea creatures, until it breaks the surface beside the ship. Word panel, listening meter, Skip,
// BEEMOO and narration are shared with the other word games (WordPracticeUI.swift).

struct AnchorRaiseScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient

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

    @State private var scene: AnchorRaiseState?
    @State private var frameDriver = FrameDriver()

    private var config: AnchorRaiseConfig? { screen.anchorRaise }
    private var stimuli: [StimulusConfig] { screen.stimuli ?? [] }
    private var currentStimulus: StimulusConfig? {
        guard currentStimulusIndex < stimuli.count else { return nil }
        return stimuli[currentStimulusIndex]
    }

    enum Phase { case intro, climbing, complete }
    private var beemooCentered: Bool { phase == .intro }

    var body: some View {
        GeometryReader { geo in
            let layout = WordPracticeLayout(size: geo.size)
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
                        Text("Pull the anchor!")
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
            .onChange(of: geo.size) { _, _ in fitScene(geo: geo, layout: WordPracticeLayout(size: geo.size)) }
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
        let state = AnchorRaiseState(config: config, steps: max(stimuli.count, 1))
        state.onArrive = { top in handleArrive(reachedTop: top) }
        scene = state
        fitScene(geo: geo, layout: layout)
        frameDriver.onFrame = { dt in state.tick(dt: dt) }
        frameDriver.start()
        Task { await state.preload(apiClient: apiClient) }
    }

    /// The scene is drawn edge to edge (under the safe areas); the chain hangs in the middle of the area right of the word panel.
    private func fitScene(geo: GeometryProxy, layout: WordPracticeLayout) {
        guard let scene else { return }
        let insets = geo.safeAreaInsets
        let fullW = geo.size.width + insets.leading + insets.trailing
        let fullH = geo.size.height + insets.top + insets.bottom
        let freeMinX = insets.leading + layout.columnMaxX
        let freeMaxX = insets.leading + geo.size.width
        scene.anchorScreenX = (freeMinX + freeMaxX) / 2 / max(fullW, 1)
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

    private func drawScene(_ m: AnchorRaiseState, in ctx: inout GraphicsContext, size: CGSize) {
        guard let background = m.backgroundImage, let anchor = m.anchorImage else { return }
        var world = ctx
        world.scaleBy(x: m.zoom, y: m.zoom)
        world.translateBy(x: -m.camX, y: -m.camY)

        if let wide = m.wideTopImage, let f = m.config.wideTop {
            world.draw(Image(uiImage: wide), in: CGRect(x: f.x, y: f.y, width: f.w, height: f.h))
        }
        world.draw(Image(uiImage: background), in: CGRect(x: 0, y: 0, width: m.bw, height: m.bh))

        drawCreatures(m, in: world, front: false)

        // Chain: links hang straight up from the anchor's eye, off the top of the screen (or into the hawse hole).
        // The bottom link threads through the eye and is drawn with the anchor, below; these are the ones above it,
        // alternating face-on and edge-on.
        let ringX = m.chainX, ringY = m.ringY
        let linkLen: CGFloat = 34, linkW: CGFloat = 20
        let topVisible = max(m.camY - 60, CGFloat(m.config.chainTopY ?? -1_000_000))
        let eyeLink = Self.eyeLink
        var y = ringY + eyeLink.bottom - linkLen / 2 - linkLen * 0.78
        var k = 1          // the eye link is edge-on, so the one above it is face-on
        while y > topVisible {
            // links fade into the dark of the hawse hole near the top of the chain
            var w = world
            w.opacity = chainOpacity(m, atWorldY: y)
            let rect = CGRect(x: ringX - linkW / 2, y: y - linkLen / 2, width: linkW, height: linkLen)
            if k % 2 == 1 {
                let ring = Path(roundedRect: rect, cornerRadius: linkW / 2)
                w.stroke(ring, with: .color(Color(red: 0.22, green: 0.24, blue: 0.27)), lineWidth: 7)
                w.stroke(ring, with: .color(Color(red: 0.55, green: 0.58, blue: 0.62)), lineWidth: 2.5)
            } else {
                let bar = Path(roundedRect: CGRect(x: ringX - 3.5, y: y - linkLen / 2, width: 7, height: linkLen), cornerRadius: 3.5)
                w.fill(bar, with: .color(Color(red: 0.3, green: 0.32, blue: 0.36)))
                w.fill(Path(CGRect(x: ringX - 1, y: y - linkLen / 2 + 4, width: 2, height: linkLen - 8)),
                           with: .color(Color(red: 0.62, green: 0.65, blue: 0.7)))
            }
            y -= linkLen * 0.78
            k += 1
        }

        // Anchor: hangs from its ring and swings a little. Near the top, the part still under the waterline is
        // tinted with the sea's colour (strongest right under the surface), so it looks like it is in the water
        // rather than pasted on top of it.
        let aw = m.anchorW, ah = m.anchorH
        let s = m.surfaceY
        let anchorRect = CGRect(x: -aw * CGFloat(m.config.ringX), y: -ah * CGFloat(m.config.ringY), width: aw, height: ah)
        world.drawLayer { layer in
            var a = layer
            a.translateBy(x: ringX, y: ringY)
            a.rotate(by: .radians(Double(m.swing * 0.12)))
            a.draw(Image(uiImage: anchor), in: anchorRect)
            drawEyeLink(in: a, opacity: chainOpacity(m, atWorldY: ringY + eyeLink.bottom - eyeLink.length / 2))
            if let hole = m.config.hole, m.anchorTop < CGFloat(hole.y + hole.r) {
                // the part that has gone into the hawse hole is in its shadow
                var shade = layer
                shade.blendMode = .sourceAtop
                let r = CGFloat(hole.r)
                shade.fill(Path(ellipseIn: CGRect(x: CGFloat(hole.x) - r, y: CGFloat(hole.y) - r, width: r * 2, height: r * 2)),
                           with: .radialGradient(Gradient(colors: [.black.opacity(0.75), .black.opacity(0.55), .black.opacity(0)]),
                                                 center: CGPoint(x: CGFloat(hole.x), y: CGFloat(hole.y)), startRadius: 0, endRadius: r))
            }
            if m.anchorTop < s + 260 {
                var tint = layer
                tint.blendMode = .sourceAtop
                let sea = Color(red: 0.07, green: 0.55, blue: 0.72)
                tint.fill(Path(CGRect(x: ringX - aw * 1.5, y: s, width: aw * 3, height: ah * 2)),
                          with: .linearGradient(Gradient(colors: [sea.opacity(0.62), sea.opacity(0)]),
                                                startPoint: CGPoint(x: 0, y: s), endPoint: CGPoint(x: 0, y: s + 240)))
            }
        }

        // Water streaming off the anchor: from the parts that are out while it is half out, and off the flukes
        // and crown for a moment after it comes clear
        drawStreams(m, in: world)

        // The waterline, drawn live so it can swell, cling to the anchor and slosh
        drawSurface(m, in: world, size: size)

        drawCreatures(m, in: world, front: true)

        // The pirate pops up on deck behind the railing and jumps for joy (or, without a deck view, pops up in place)
        if m.phase == .finale, let cheerImage = m.cheerImage, let f = m.config.cheer {
            var c = world
            if m.config.deckView != nil {
                let t = m.pirateTime
                if t > 0 {
                    // he is behind the ship's side: nothing of him shows below the top of the hull
                    if let r = m.config.railing {
                        c.clip(to: Path(CGRect(x: r.x, y: r.y - 2000, width: r.w, height: r.h + 2000)))
                    }
                    let rise = easeOutBack(min(1, t / 0.45))
                    let jump = t > 0.45 ? -abs(sin((t - 0.45) * 5.2)) * 26 : 0
                    c.translateBy(x: f.x + f.w / 2, y: f.y + f.h + (1 - rise) * f.h * 0.55 + jump)
                    c.draw(Image(uiImage: cheerImage), in: CGRect(x: -f.w / 2, y: -f.h, width: f.w, height: f.h))
                }
            } else {
                let t = m.finaleTime
                let rise = min(1, t / 0.45)
                let bounce = 1 + 0.12 * exp(-5 * t) * sin(14 * t)
                c.opacity = Double(rise)
                c.translateBy(x: f.x + f.w / 2, y: f.y + f.h + (1 - rise) * 40)
                c.scaleBy(x: bounce, y: bounce)
                c.draw(Image(uiImage: cheerImage), in: CGRect(x: -f.w / 2, y: -f.h, width: f.w, height: f.h))
            }
        }
        // the railing in front of him
        if let railing = m.railingImage, let r = m.config.railing {
            world.draw(Image(uiImage: railing), in: CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        }

        // Bubbles, sand, splash and confetti
        let confettiColors: [Color] = [
            Color(red: 0.96, green: 0.72, blue: 0.04), Color(red: 1, green: 0.56, blue: 0.69),
            Color(red: 0.49, green: 0.81, blue: 0.29), Color(red: 0.5, green: 0.83, blue: 0.95),
        ]
        for p in m.particles {
            var g = world
            g.opacity = Double(p.alpha)
            let r = p.radius
            switch p.kind {
            case .bubble:
                let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                g.fill(circle, with: .color(.white.opacity(0.18)))
                g.stroke(circle, with: .color(.white.opacity(0.75)), lineWidth: max(1.2, r * 0.22))
                g.fill(Path(ellipseIn: CGRect(x: p.x - r * 0.45, y: p.y - r * 0.55, width: r * 0.5, height: r * 0.4)),
                       with: .color(.white.opacity(0.9)))
            case .sand:
                g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                       with: .color(Color(red: 0.86, green: 0.76, blue: 0.55).opacity(0.55)))
            case .drop:
                // a short streak along the way it is moving, like a falling drop of water
                let speed = max(hypot(p.vx, p.vy), 1)
                let len = min(speed * 0.022, r * 3)
                var streak = Path()
                streak.move(to: CGPoint(x: p.x - p.vx / speed * len, y: p.y - p.vy / speed * len))
                streak.addLine(to: CGPoint(x: p.x, y: p.y))
                g.stroke(streak, with: .color(Color(red: 0.88, green: 0.97, blue: 1).opacity(0.85)),
                         style: StrokeStyle(lineWidth: r * 1.6, lineCap: .round))
                g.fill(Path(ellipseIn: CGRect(x: p.x - r * 0.35, y: p.y - r * 0.35, width: r * 0.7, height: r * 0.7)),
                       with: .color(.white))
            case .foam:
                g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r * 0.45 + m.surface.offset(at: p.x), width: r * 2, height: r * 0.9)),
                       with: .color(.white.opacity(0.8)))
            case .ripple:
                // a flat ring on the surface (we see the sea almost edge-on)
                let rr = p.radius + p.vx * max(p.age, 0)
                let ring = Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr * 0.13, width: rr * 2, height: rr * 0.26))
                g.stroke(ring, with: .color(.white.opacity(0.8)), lineWidth: 2.2)
            case .confetti:
                g.translateBy(x: p.x, y: p.y)
                g.rotate(by: .radians(Double(p.rotation)))
                g.fill(Path(CGRect(x: -r, y: -r * 0.5, width: r * 2, height: r)), with: .color(confettiColors[p.colorIndex]))
            }
        }
    }

    /// The bottom chain link, always edge-on (a straight bar): it runs down in front of the anchor's eye and its end
    /// dips into the eye's hole, so it reads as threaded through. Positions are relative to the anchor's hanging point
    /// (the centre of the eye's hole), in world px for a 130-wide anchor: the hole is about 8 px across each way from
    /// the centre, the ring about 19.5.
    static let eyeLink = (bottom: CGFloat(2), length: CGFloat(34), width: CGFloat(7))

    /// Draws the bottom link in the anchor's own (swinging) coordinates, in front of the eye, with a soft shadow.
    private func drawEyeLink(in a: GraphicsContext, opacity: Double) {
        let l = Self.eyeLink
        let rect = CGRect(x: -l.width / 2, y: l.bottom - l.length, width: l.width, height: l.length)
        var link = a
        link.opacity = opacity
        link.fill(Path(roundedRect: rect.offsetBy(dx: 1.5, dy: 2), cornerRadius: l.width / 2), with: .color(.black.opacity(0.28)))
        link.fill(Path(roundedRect: rect, cornerRadius: l.width / 2), with: .color(Color(red: 0.3, green: 0.32, blue: 0.36)))
        link.fill(Path(CGRect(x: -1, y: rect.minY + 4, width: 2, height: rect.height - 8)),
                  with: .color(Color(red: 0.62, green: 0.65, blue: 0.7)))
    }

    /// How see-through the chain is at a height: it fades into the dark of the hawse hole near its top.
    private func chainOpacity(_ m: AnchorRaiseState, atWorldY y: CGFloat) -> Double {
        guard let top = m.config.chainTopY else { return 1 }
        return Double(min(1, max(0, (y - CGFloat(top)) / 45)))
    }

    /// The waterline seen edge-on: a band of water that follows `m.surface`, a bright top edge, and a lighter
    /// underside (what you see looking up at the surface from just below it).
    private func drawSurface(_ m: AnchorRaiseState, in world: GraphicsContext, size: CGSize) {
        let s = m.surfaceY
        let z = max(m.zoom, 0.01)
        guard s > m.camY - 60, s < m.camY + size.height / z + 60 else { return }   // only when it's on screen
        let x0 = m.camX - 10, x1 = m.camX + size.width / z + 10
        var pts: [CGPoint] = []
        var x = x0
        while x <= x1 { pts.append(CGPoint(x: x, y: s + m.surface.offset(at: x))); x += 5 }
        pts.append(CGPoint(x: x1, y: s + m.surface.offset(at: x1)))

        let water = Color(red: 0.36, green: 0.80, blue: 0.93)
        var body = Path()
        body.move(to: CGPoint(x: x0, y: s + 16))
        for p in pts { body.addLine(to: p) }
        body.addLine(to: CGPoint(x: x1, y: s + 16))
        body.closeSubpath()
        world.fill(body, with: .linearGradient(Gradient(colors: [water.opacity(0.9), water.opacity(0.75), water.opacity(0)]),
                                                startPoint: CGPoint(x: 0, y: s - 24), endPoint: CGPoint(x: 0, y: s + 16)))

        var line = Path()
        line.addLines(pts)
        var under = world
        under.translateBy(x: 0, y: 5)
        under.stroke(line, with: .color(Color(red: 0.75, green: 0.95, blue: 1).opacity(0.55)), lineWidth: 3)
        world.stroke(line, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
    }

    /// Ribbons of water running off the anchor down into the sea.
    private func drawStreams(_ m: AnchorRaiseState, in world: GraphicsContext) {
        let s = m.surfaceY
        let afterFree = m.brokeFree ? max(0, 1 - (m.clock - m.brokeFreeTime) / 1.6) : 0
        guard m.isCrossingSurface || afterFree > 0 else { return }
        let strength = m.isCrossingSurface ? 1 : afterFree
        let angle = m.swing * 0.12
        let tips: [(CGFloat, CGFloat)] = [(0.06, 0.73), (0.94, 0.73), (0.5, 0.98), (0.28, 0.85), (0.72, 0.85)]
        for (i, tip) in tips.enumerated() {
            // where the tip is, swinging with the anchor about its ring
            let lx = (tip.0 - CGFloat(m.config.ringX)) * m.anchorW, ly = (tip.1 - CGFloat(m.config.ringY)) * m.anchorH
            let tx = m.chainX + lx * cos(angle) - ly * sin(angle)
            let ty = m.ringY + lx * sin(angle) + ly * cos(angle)
            let bottom = s + m.surface.offset(at: tx)
            guard ty < bottom - 3 else { continue }
            let wob = 2.5 * sin(m.clock * 13 + CGFloat(i) * 1.7)
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: tx, y: ty))
            ribbon.addQuadCurve(to: CGPoint(x: tx + wob, y: bottom), control: CGPoint(x: tx - wob, y: (ty + bottom) / 2))
            world.stroke(ribbon, with: .color(Color(red: 0.8, green: 0.95, blue: 1).opacity(0.6 * strength)),
                         style: StrokeStyle(lineWidth: 1 + 5 * strength, lineCap: .round))
            world.stroke(ribbon, with: .color(.white.opacity(0.7 * strength)),
                         style: StrokeStyle(lineWidth: 0.5 + 1.5 * strength, lineCap: .round))
        }
    }

    /// Ease out with a little overshoot (the pirate popping up).
    private func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.6, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }

    private func drawCreatures(_ m: AnchorRaiseState, in world: GraphicsContext, front: Bool) {
        guard let creatures = m.config.creatures else { return }
        for (i, c) in creatures.enumerated() where (c.front ?? false) == front && i < m.creatureImages.count {
            guard let image = m.creatureImages[i] else { continue }
            let w = CGFloat(c.w), h = w * image.size.height / max(image.size.width, 1)
            for pose in m.creaturePoses(i) {
                var g = world
                g.translateBy(x: pose.x, y: pose.y)
                g.rotate(by: .radians(Double(pose.tilt)))
                g.scaleBy(x: pose.flip ? -pose.scale : pose.scale, y: pose.scale)
                g.draw(Image(uiImage: image), in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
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
    // listen → word heard (or adult taps / Skip) → stop → haul the anchor up → arrive → next word → listen again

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
        scene?.triggerRise()
    }

    private func handleSkip() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "skip")
        scene?.triggerRise()
    }

    private var isFinalStep: Bool { currentStimulusIndex + 1 >= stimuli.count }

    /// Called by the model when a haul finishes (`reachedTop` on the last one).
    private func handleArrive(reachedTop: Bool) {
        UIImpactFeedbackGenerator(style: reachedTop ? .medium : .soft).impactOccurred()
        if reachedTop { sfxPlayer.play("sfx/popEffect.mp3", from: apiClient) }
        Task {
            try? await Task.sleep(for: .milliseconds(reachedTop ? 0 : 250))
            advanceStimulus(reachedTop: reachedTop)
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
                try? await Task.sleep(for: .milliseconds(3500))   // let the cheering and the confetti play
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
        let text = screen.text ?? "Help the pirate pull up the anchor! Say the words!"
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
