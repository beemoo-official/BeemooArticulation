import SwiftUI

/// "Fire the Cannons" (R level): the child holds a growling R, the fuse burns while they do,
/// and when it reaches the cannon it fires and sinks the floating target. One cannonball per shot.
/// The adult can tap the button to confirm a correct R at any time.
struct CannonFireScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum ScreenPhase { case intro, playing, celebration }

    @State private var screenPhase: ScreenPhase = .intro
    @State private var game: CannonFireState?
    @State private var frameDriver = FrameDriver()
    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var praise = PraisePlayer()
    @State private var showGo = false

    private var config: CannonFireConfig? { screen.cannonFire }
    private let beemooAsset = "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png"

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let full = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                              height: geo.size.height + insets.top + insets.bottom)
            if let config {
                let layout = makeLayout(full: full, insets: insets, config: config)
                ZStack(alignment: .topLeading) {
                    scene(layout: layout)
                        .ignoresSafeArea()

                    beemooColumn(layout: layout)
                    actionButton(layout: layout)
                }
                .onAppear { setUp(config: config, layout: layout) }
                .onChange(of: geo.size) { _, _ in game?.layout = layout }
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/r-sound")
            praise.configure(apiClient: apiClient)
        }
        .onDisappear {
            frameDriver.stop()
            phonemeDetector.stop()
            narrationTrack.stop()
            praise.stop()
        }
    }

    private func makeLayout(full: CGSize, insets: EdgeInsets, config: CannonFireConfig) -> CannonLayout {
        var layout = CannonLayout(full: full, insets: insets, config: config)
        if let crate = game?.crate, crate.size.width > 0 { layout.crateAspect = crate.size.height / crate.size.width }
        if let target = game?.targetImages.first, target.size.width > 0 { layout.targetAspect = target.size.height / target.size.width }
        return layout
    }

    // MARK: - Scene (one Canvas, redrawn every frame)

    @ViewBuilder
    private func scene(layout L: CannonLayout) -> some View {
        if let game, game.isReady {
            TimelineView(.animation(paused: reduceMotion && game.phase == .aiming && !game.isBurning)) { _ in
                Canvas { ctx, _ in
                    draw(game, layout: L, in: &ctx)
                }
            }
            .allowsHitTesting(false)
        } else if let bg = config?.backgroundAsset {
            RemoteImage(filename: bg).scaledToFill()
        }
    }

    private func draw(_ g: CannonFireState, layout L: CannonLayout, in ctx: inout GraphicsContext) {
        let shake = g.shakeOffset(L)
        ctx.translateBy(x: shake.width, y: shake.height)

        if let bg = g.background { ctx.draw(Image(uiImage: bg), in: L.sceneRect) }

        // Target: floats on the water; clipped at the waterline so it can sink and rise
        if let target = g.currentTarget {
            let tw = L.targetWidth, th = tw * target.size.height / max(target.size.width, 1)
            let floating: CGFloat = (g.phase == .aiming || g.phase == .firing || g.phase == .flying) ? 1 : 0
            let bob = sin(g.time * 1.7) * tw * 0.025 * floating
            let drop = (1 - g.targetRise) * th * 1.05 + g.targetSink * th * 1.05
            let base = CGPoint(x: L.targetCenterX, y: L.waterline + th * 0.06 + bob + drop)
            let tilt = g.targetTilt + g.jolt * 0.28 + sin(g.time * 1.2) * 0.035 * floating
            ctx.drawLayer { t in
                t.clip(to: Path(CGRect(x: -2000, y: -2000, width: 6000, height: L.waterline + 2000 + 1)))
                t.translateBy(x: base.x, y: base.y)
                t.rotate(by: .radians(Double(tilt)))
                t.draw(Image(uiImage: target), in: CGRect(x: -tw / 2, y: -th, width: tw, height: th))
            }
            // A soft ripple ring where it meets the water
            if g.targetSink < 0.95 && g.targetRise > 0.05 {
                let rw = tw * (1.15 + 0.06 * sin(g.time * 2.4)), rh = tw * 0.13
                ctx.stroke(Path(ellipseIn: CGRect(x: L.targetCenterX - rw / 2, y: L.waterline - rh / 2, width: rw, height: rh)),
                           with: .color(.white.opacity(0.35)), lineWidth: max(1.5, tw * 0.015))
            }
        }

        drawParticles(g, layout: L, behindDeck: true, in: &ctx)

        if let deck = g.deck { ctx.draw(Image(uiImage: deck), in: L.sceneRect) }

        // Cannon, rolling back on recoil
        if let cannon = g.cannon {
            let off = g.cannonOffset(L)
            let r = L.cannonRect.offsetBy(dx: off.width, dy: off.height)
            let pivot = CGPoint(x: r.midX, y: r.maxY)
            ctx.drawLayer { c in
                c.translateBy(x: pivot.x, y: pivot.y)
                c.rotate(by: .radians(Double(g.cannonKick)))
                c.translateBy(x: -pivot.x, y: -pivot.y)
                c.draw(Image(uiImage: cannon), in: r)
            }
            drawFuse(g, layout: L, in: &ctx)
        }

        drawParticles(g, layout: L, behindDeck: false, in: &ctx)

        // The cannonball in flight
        if g.phase == .flying, let ball = g.ball {
            let p = g.ballPosition(L), s = g.ballSize(L)
            ctx.draw(Image(uiImage: ball), in: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s))
        }

        drawCrate(g, layout: L, in: &ctx)
    }

    /// Burnt rope from the tip to the spark, and the spark itself (bright while the R is heard)
    private func drawFuse(_ g: CannonFireState, layout L: CannonLayout, in ctx: inout GraphicsContext) {
        guard g.phase == .aiming || g.phase == .firing else { return }
        let pts = g.fusePoints(L)
        guard pts.count > 1 else { return }
        let s = L.cannonRect.width
        if g.fuse > 0 {
            var burnt = Path()
            burnt.move(to: pts[0])
            let steps = 24
            for i in 1...steps {
                burnt.addLine(to: CannonFireState.point(along: pts, at: g.fuse * CGFloat(i) / CGFloat(steps)))
            }
            ctx.stroke(burnt, with: .color(Color(red: 0.18, green: 0.12, blue: 0.08).opacity(0.85)),
                       style: StrokeStyle(lineWidth: s * 0.03, lineCap: .round, lineJoin: .round))
        }
        let p = CannonFireState.point(along: pts, at: g.fuse)
        let burning = g.isBurning
        let pulse = 1 + 0.2 * sin(g.time * (burning ? 30 : 4))
        let glow = s * (burning ? 0.08 : 0.035) * pulse
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - glow, y: p.y - glow, width: glow * 2, height: glow * 2)),
                 with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.95, blue: 0.6), Color.orange.opacity(burning ? 0.7 : 0.4), .clear]),
                                       center: p, startRadius: 0, endRadius: glow))
        let core = s * (burning ? 0.014 : 0.009)
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - core, y: p.y - core, width: core * 2, height: core * 2)), with: .color(.white))
    }

    private func drawParticles(_ g: CannonFireState, layout L: CannonLayout, behindDeck: Bool, in ctx: inout GraphicsContext) {
        for p in g.particles where p.behindDeck == behindDeck {
            let t = p.life / p.maxLife
            var c = ctx
            switch p.kind {
            case .spark:
                c.opacity = Double(1 - t)
                let r = max(p.size, 0.5)
                c.fill(Path(ellipseIn: CGRect(x: p.pos.x - r, y: p.pos.y - r, width: r * 2, height: r * 2)),
                       with: .color(Color(red: 1, green: 0.85, blue: 0.3)))
            case .bubble:
                c.opacity = Double(0.8 * (1 - t))
                c.stroke(Path(ellipseIn: CGRect(x: p.pos.x - p.size / 2, y: p.pos.y - p.size / 2, width: p.size, height: p.size)),
                         with: .color(.white), lineWidth: max(1, p.size * 0.15))
            default:
                let img: UIImage?
                switch p.kind {
                case .smoke: img = g.smoke; c.opacity = Double(0.9 * (1 - t))
                case .flash: img = g.flash; c.opacity = Double(1 - t * t)
                case .splash: img = g.splash; c.opacity = Double(1 - t * t)
                case .splinter: img = g.splinter; c.opacity = Double(t < 0.7 ? 1 : (1 - t) / 0.3)
                default: img = nil
                }
                guard let img else { continue }
                let w = p.size, h = w * img.size.height / max(img.size.width, 1)
                c.translateBy(x: p.pos.x, y: p.pos.y)
                c.rotate(by: .radians(Double(p.rot)))
                c.draw(Image(uiImage: img), in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            }
        }
    }

    /// The crate with the cannonballs that are left, stacked 4-3-2-1; the top ball goes first.
    private func drawCrate(_ g: CannonFireState, layout L: CannonLayout, in ctx: inout GraphicsContext) {
        let r = L.crateRect
        if let ball = g.ball {
            let d = r.width * 0.17
            var slots: [CGPoint] = []
            for (row, n) in [4, 3, 2, 1].enumerated() {
                for i in 0..<n {
                    slots.append(CGPoint(x: r.midX + (CGFloat(i) - CGFloat(n - 1) / 2) * d * 0.95,
                                         y: r.minY + r.height * 0.38 - CGFloat(row) * d * 0.8))
                }
            }
            for p in slots.prefix(min(g.shotsRemaining, slots.count)) {
                ctx.draw(Image(uiImage: ball), in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
            }
        }
        if let crate = g.crate { ctx.draw(Image(uiImage: crate), in: r) }
    }

    // MARK: - HUD

    private func beemooColumn(layout L: CannonLayout) -> some View {
        let col = L.columnRect.offsetBy(dx: -L.insets.leading, dy: -L.insets.top)
        return VStack(alignment: .leading, spacing: L.isCompact ? 4 : 12) {
            Spacer(minLength: 0)
            if let vm = bubbleVM {
                NarratedBubble(vm: vm, contentWidth: col.width, fontSize: L.bubbleFontSize)
            }
            RemoteImage(filename: beemooAsset)
                .scaledToFit()
                .frame(maxWidth: L.beemooMaxSize, maxHeight: L.beemooMaxSize)
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
        }
        .frame(width: col.width, height: col.height, alignment: .bottom)
        .position(x: col.midX, y: col.midY)
    }

    @ViewBuilder
    private func actionButton(layout L: CannonLayout) -> some View {
        let size = L.buttonSize
        let center = CGPoint(x: L.buttonCenter.x - L.insets.leading, y: L.buttonCenter.y - L.insets.top)
        if screenPhase == .intro && showGo {
            Button { startPlaying() } label: {
                Text("Go!")
                    .font(.baloo2(size * 0.42))
                    .foregroundStyle(.white)
                    .frame(width: size * 1.8, height: size * 0.8)
                    .background(Capsule().fill(Color(hex: "E9503F")))
                    .bmRaisedShadow()
            }
            .buttonStyle(.plain)
            .position(center)
            .transition(.scale.combined(with: .opacity))
        } else if screenPhase == .playing, let game {
            let hearing = game.isBurning
            Button { game.adultConfirm() } label: {
                ZStack {
                    Circle().fill(Color(hex: "E2393B"))
                    Circle().stroke(Color.bmYellow, lineWidth: size * 0.07)
                    Image(systemName: "mic.fill")
                        .font(.system(size: size * 0.42, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: size, height: size)
                .overlay {
                    Circle()
                        .stroke(Color.bmYellow.opacity(hearing ? 0.9 : 0.35), lineWidth: 3)
                        .scaleEffect(hearing ? 1.25 : 1.1)
                        .animation(.easeInOut(duration: 0.25), value: hearing)
                }
                .bmRaisedShadow()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("They said R: fire the cannon")
            .position(center)
        }
    }

    // MARK: - Flow

    private func setUp(config: CannonFireConfig, layout: CannonLayout) {
        guard game == nil else { return }
        let g = CannonFireState(config: config)
        g.layout = layout
        g.onFire = { sfxPlayer.play("sfx/popEffect.mp3", from: apiClient) }
        g.onHit = { shot, byTap in handleHit(shot: shot, byTap: byTap) }
        g.onFinished = { startCelebration() }
        game = g
        frameDriver.onFrame = { dt in
            // The fuse only burns while BEEMOO is quiet and the R is heard right now
            let narrating = !(bubbleVM?.narrationFinished ?? true)
            g.rHeard = screenPhase == .playing && !narrating && phonemeDetector.isPhonemeActive
            g.tick(dt: dt)
        }
        frameDriver.start()
        Task {
            await g.preload(apiClient: apiClient)
            g.layout = makeLayout(full: layout.full, insets: layout.insets, config: config)
        }
        startIntroNarration()
    }

    private func startIntroNarration() {
        speak("Arrr! Say *R* to fire the cannon!") {
            withAnimation(.spring(duration: 0.35)) { showGo = true }
        }
    }

    private func startPlaying() {
        withAnimation(.spring(duration: 0.4)) {
            showGo = false
            screenPhase = .playing
        }
        game?.begin()
        speak("Say *R*!") {}
        phonemeDetector.startContinuousListening(for: PhonemeDetector.soundToPhoneme["r"] ?? "ɹ") { _ in }
    }

    private func handleHit(shot: Int, byTap: Bool) {
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        praise.play()
        trialLogger.log(TrialRecord(
            id: UUID(), screenId: screen.n, activityId: activityId,
            concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
            stimulusId: "cannon_shot_\(shot)", stimulusType: "sound",
            firstAttemptOutcome: byTap ? "adult_confirmed" : "correct"
        ))
    }

    private func startCelebration() {
        phonemeDetector.stop()
        withAnimation { screenPhase = .celebration }
        speak("Great job! You hit every target!") {
            Task {
                try? await Task.sleep(for: .milliseconds(1200))
                onAdvance()
            }
        }
    }

    private func speak(_ text: String, then done: @escaping () -> Void) {
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        bubbleVM = vm
        vm.startNarration()
        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            done()
        }
    }
}
