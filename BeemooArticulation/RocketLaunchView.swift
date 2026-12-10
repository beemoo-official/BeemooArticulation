import SwiftUI

// MARK: - Config (from JSON payload)

/// "Rocket Launch" (L level 1): a rocket waits on a launch pad on the moon. Every L the child says
/// ignites it and it blasts off out of the top of the screen; then the next rocket (a new color)
/// flies down and lands on the pad. Same say-the-sound-to-make-something-happen pattern as the R cannons.
struct RocketLaunchConfig: Codable, Sendable {
    let backgroundAsset: String
    let rocketAsset: String
    let rocketImageWidth: Double
    let rocketImageHeight: Double
    let padAsset: String
    let padImageWidth: Double
    let padImageHeight: Double
    /// Pad top surface (where the rocket stands), as a fraction of the pad image height
    let padSurfaceY: Double
    /// Nozzle width as a fraction of the rocket image width
    let nozzleWidth: Double
    /// Hue shifts (degrees) for each launch; the count is the number of launches
    let rocketHues: [Double]
    let introText: String?
    let celebrationText: String?
}

// MARK: - Screen view

struct RocketLaunchScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case intro, playing, celebration }

    @State private var phase: Phase = .intro
    @State private var showActionButton = false
    /// Rocket currently on (or arriving at) the pad
    @State private var rocketIndex = 0
    @State private var launched = 0
    @State private var launchStart: Date?
    @State private var arriveStart: Date?
    /// Every launch leaves a smoke cloud that keeps drifting and thinning after the rocket is gone
    @State private var smokeLaunches: [Date] = []
    @State private var queued = false
    @State private var start = Date()

    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()

    private var config: RocketLaunchConfig? { screen.rocketLaunch }
    private var total: Int { config?.rocketHues.count ?? 10 }
    private var soundId: String { screen.concept.lowercased() }
    private var mascot: String { screen.mascotAsset ?? "mascot/BEEMOO_02_Flying_Hovering.png" }

    // Launch timing (seconds)
    private let ignite = 0.55        // flames build, rocket shakes on the pad
    private let flyOff = 1.25        // time from liftoff until it is well above the screen
    private let hatchOpen = 0.4      // hatch in the pad opens
    private let rise = 1.15          // next rocket rides the elevator up
    private let hatchClose = 0.35    // hatch closes under it
    private var arrive: Double { hatchOpen + rise + hatchClose }
    private let smokeLife = 3.6      // how long a puff takes to drift away and fade out

    var body: some View {
        GeometryReader { geo in
            if let config {
                let layout = RocketLaunchLayout(size: geo.size, config: config)
                ZStack(alignment: .topLeading) {
                    stage(config: config, layout: layout)
                    beemooColumn(layout: layout)

                    if showActionButton {
                        Button {
                            if phase == .intro { startPlaying() } else { onAdvance() }
                        } label: {
                            Text(phase == .intro ? "Go!" : "Continue")
                                .font(.baloo2(layout.buttonFontSize))
                                .foregroundStyle(.white)
                                .frame(width: layout.buttonSize.width, height: layout.buttonSize.height)
                                .background(Capsule().fill(Color(hex: "1E9BE0")))
                                .bmRaisedShadow()
                        }
                        .buttonStyle(.plain)
                        .position(layout.buttonCenter)
                        .transition(.scale.combined(with: .opacity))
                    }

                    if phase == .playing {
                        Text("\(launched) / \(total)")
                            .font(.nunito(layout.isCompact ? 14 : 17, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.black.opacity(0.4)))
                            .fixedSize()
                            .position(x: geo.size.width - layout.edgeInset - 60, y: layout.chromeCenterY)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .background {
            if let bg = config?.backgroundAsset {
                BeachMotionBackground(imageAsset: bg, motion: nil, anchorY: 1)
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/\(soundId)-sound")
            start = Date()
            say(config?.introText ?? screen.text ?? "Say the *L* sound to launch the rocket!") {
                withAnimation(.spring(duration: 0.35)) { showActionButton = true }
            }
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            phonemeDetector.stop()
        }
    }

    // MARK: - Stage

    private func stage(config: RocketLaunchConfig, layout: RocketLaunchLayout) -> some View {
        TimelineView(.animation) { context in
            let now = context.date
            let pose = rocketPose(now: now, layout: layout)
            ZStack(alignment: .topLeading) {
                // The moon under the pad: its shadow, and the glow of the engine fire on the ground
                Canvas { ctx, _ in drawGround(ctx: ctx, pose: pose, layout: layout) }
                    .allowsHitTesting(false)

                padImage(config: config, layout: layout)
                    .overlay {
                        // Lit from above: the legs and underside sit in the pad's own shade
                        LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.45),
                                               .init(color: .black.opacity(0.33), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .mask { padImage(config: config, layout: layout) }
                    }
                    .position(x: layout.padRect.midX, y: layout.padRect.midY)

                // Moon dust banked up around each foot, so the legs stand in the ground, not on it
                Canvas { ctx, _ in drawFootDust(ctx: ctx, layout: layout) }
                    .allowsHitTesting(false)

                // Behind the rocket: the hatch, the jet and the far half of the fire on the deck
                Canvas { ctx, _ in
                    drawHatch(ctx: ctx, open: pose.hatch, layout: layout)
                    drawFlame(ctx: ctx, pose: pose, layout: layout, now: now, half: .back)
                }
                .allowsHitTesting(false)

                if pose.visible {
                    let top = layout.rocketCenter.y + pose.dy - layout.rocketSize.height / 2
                    // Where the deck sits on the rocket, as a fraction of its height from the top
                    let deck = (layout.surfaceY - top) / layout.rocketSize.height
                    ZStack(alignment: .topLeading) {
                        rocketImage(config: config, layout: layout)
                            .overlay {
                                if pose.shadow > 0.01 {
                                    // Dark down in the shaft, fading to full light above the deck
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black.opacity(0), location: deck - 0.45),
                                            .init(color: .black.opacity(0.35 * Double(pose.shadow)), location: deck - 0.12),
                                            .init(color: .black.opacity(0.75 * Double(pose.shadow)), location: deck + 0.04),
                                        ],
                                        startPoint: .top, endPoint: .bottom
                                    )
                                    .mask { rocketImage(config: config, layout: layout) }
                                }
                            }
                            .position(x: layout.rocketCenter.x + pose.dx, y: layout.rocketCenter.y + pose.dy)
                    }
                    .frame(width: layout.size.width, height: layout.size.height)
                    .mask {
                        // While riding up through the hatch, only what's inside the opening (at its
                        // current size) or above the deck shows
                        if pose.inHatch {
                            HatchMask(hole: layout.hatchRect(open: pose.hatch))
                        } else {
                            Rectangle()
                        }
                    }
                }

                // The near lip of the hatch passes in front of a rocket coming up through it
                if pose.inHatch {
                    Canvas { ctx, _ in drawHatchLip(ctx: ctx, open: pose.hatch, layout: layout) }
                        .allowsHitTesting(false)
                }

                // In front of the rocket: the near half of the fire, then the smoke
                Canvas { ctx, _ in
                    drawFlame(ctx: ctx, pose: pose, layout: layout, now: now, half: .front)
                    drawSmoke(ctx: ctx, layout: layout, now: now)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func rocketImage(config: RocketLaunchConfig, layout: RocketLaunchLayout) -> some View {
        RemoteImage(filename: config.rocketAsset)
            .scaledToFit()
            .hueRotation(.degrees(config.rocketHues[min(rocketIndex, config.rocketHues.count - 1)]))
            .colorMultiply(Self.sceneTint)
            .frame(width: layout.rocketSize.width, height: layout.rocketSize.height)
    }

    private func padImage(config: RocketLaunchConfig, layout: RocketLaunchLayout) -> some View {
        RemoteImage(filename: config.padAsset)
            .scaledToFit()
            .colorMultiply(Self.sceneTint)
            .frame(width: layout.padRect.width, height: layout.padRect.height)
    }

    /// A touch of the scene's blue-violet light on the props, so they sit in the same world
    private static let sceneTint = Color(red: 0.93, green: 0.91, blue: 1.0)
    /// Moon surface color around the pad (sampled from the background)
    private static let groundColor = Color(red: 135 / 255, green: 110 / 255, blue: 190 / 255)
    private static let groundLight = Color(red: 155 / 255, green: 130 / 255, blue: 206 / 255)

    // MARK: - Ground

    private func drawGround(ctx: GraphicsContext, pose: Pose, layout: RocketLaunchLayout) {
        let pad = layout.padRect
        // Soft shadow under the whole pad, a little toward the back-right (light from the upper left)
        ctx.drawLayer { sh in
            sh.addFilter(.blur(radius: pad.height * 0.06))
            let body = CGRect(x: pad.minX + pad.width * 0.01, y: pad.minY + pad.height * 0.68,
                              width: pad.width * 1.1, height: pad.height * 0.38)
            sh.fill(Path(ellipseIn: body), with: .color(Color(red: 0.1, green: 0.06, blue: 0.24).opacity(0.62)))
            // Darker contact shadow right under each foot
            for f in layout.feet {
                let r = CGRect(x: f.x - pad.width * 0.09, y: f.y - pad.height * 0.04,
                               width: pad.width * 0.18, height: pad.height * 0.075)
                sh.fill(Path(ellipseIn: r), with: .color(Color(red: 0.08, green: 0.04, blue: 0.2).opacity(0.8)))
            }
        }
        // Engine fire lights up the ground around the pad while the rocket is close to it
        let near = max(0, min(1, 1 + pose.dy / (layout.rocketSize.height * 1.5)))
        let glow = pose.flame * near
        if glow > 0.05 {
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: pad.height * 0.2))
                let r = CGRect(x: pad.midX - pad.width * 0.85, y: pad.maxY - pad.height * 0.45,
                               width: pad.width * 1.7, height: pad.height * 0.8)
                g.fill(Path(ellipseIn: r), with: .color(Color(hex: "FF8A30").opacity(0.45 * Double(glow))))
            }
        }
    }

    private func drawFootDust(ctx: GraphicsContext, layout: RocketLaunchLayout) {
        let pad = layout.padRect
        ctx.drawLayer { d in
            d.addFilter(.blur(radius: max(0.8, pad.height * 0.012)))
            for (i, f) in layout.feet.enumerated() {
                let s: CGFloat = i == 1 ? 1 : 0.8     // the front foot is nearer the camera
                let rw = pad.width * 0.11 * s, rh = pad.height * 0.05 * s
                d.fill(Path(ellipseIn: CGRect(x: f.x - rw, y: f.y - rh * 0.6, width: rw * 2, height: rh * 1.4)),
                       with: .color(Self.groundColor))
                d.fill(Path(ellipseIn: CGRect(x: f.x - rw * 0.75, y: f.y - rh * 0.75, width: rw * 1.5, height: rh * 0.75)),
                       with: .color(Self.groundLight.opacity(0.8)))
            }
        }
    }

    private struct Pose {
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        /// 0 = no flame, 1 = full launch flame
        var flame: CGFloat = 0
        var visible = true
        /// 0 = hatch shut, 1 = fully open
        var hatch: CGFloat = 0
        /// Rocket is coming up through the hatch (clip it to the opening)
        var inHatch = false
        /// How strongly the shaft's shadow darkens the rocket (0...1)
        var shadow: CGFloat = 0
    }

    /// Height above the pad (points) at time `tau` after ignition
    private func liftHeight(_ tau: Double, layout: RocketLaunchLayout) -> CGFloat {
        let s = max(0, tau - ignite)
        let distance = layout.size.height + layout.rocketSize.height * 1.4
        return distance * CGFloat(pow(s / flyOff, 2))
    }

    private func rocketPose(now: Date, layout: RocketLaunchLayout) -> Pose {
        var p = Pose()
        let t = now.timeIntervalSince(start)
        if let ls = launchStart {
            let tau = now.timeIntervalSince(ls)
            if tau < ignite {
                let k = tau / ignite
                p.flame = CGFloat(0.25 + 0.75 * k)
                let shake = reduceMotion ? 0 : CGFloat(2.5 * k)
                p.dx = shake * CGFloat(sin(tau * 90))
                p.dy = shake * 0.4 * CGFloat(cos(tau * 77))
            } else {
                p.flame = 1
                p.dy = -liftHeight(tau, layout: layout)
                p.visible = tau < ignite + flyOff + 0.2
            }
        } else if let ar = arriveStart {
            let a = now.timeIntervalSince(ar)
            // Park the rocket so its nose is below the bottom edge of the opening: nothing shows
            // until it actually starts to rise
            let below = layout.rocketSize.height + layout.hatchRect(open: 1).height * 0.5 + 6
            if a < hatchOpen {
                p.hatch = CGFloat(smooth(a / hatchOpen))
                p.dy = below
                p.inHatch = true
                p.shadow = 1
            } else if a < hatchOpen + rise {
                let k = (a - hatchOpen) / rise
                // Ease out with a tiny overshoot, like an elevator settling
                let c = 1.4
                let e = 1 + (c + 1) * pow(k - 1, 3) + c * pow(k - 1, 2)
                p.hatch = 1
                p.dy = below * CGFloat(1 - e)
                p.inHatch = true
                p.shadow = CGFloat(1 - smooth((k - 0.55) / 0.45))
            } else {
                let k = min(1, (a - hatchOpen - rise) / hatchClose)
                p.hatch = CGFloat(1 - smooth(k))
            }
        } else if launched >= total {
            // The last rocket has gone: the pad stays empty
            p.visible = false
        } else {
            // Idle: tiny pilot glow, the rocket waits
            p.flame = phase == .playing ? CGFloat(0.06 + 0.03 * sin(t * 6)) : 0
        }
        return p
    }

    private func smooth(_ x: Double) -> Double {
        let k = min(1, max(0, x))
        return k * k * (3 - 2 * k)
    }

    // MARK: - Hatch

    /// The near half of the hatch's metal rim, drawn over the rising rocket so the edge it comes
    /// up behind reads as the lip of the opening
    private func drawHatchLip(ctx: GraphicsContext, open: CGFloat, layout: RocketLaunchLayout) {
        guard open > 0.01 else { return }
        let r = layout.hatchRect(open: open)
        let rim = r.insetBy(dx: -r.width * 0.06, dy: -r.height * 0.1)
        func half(_ e: CGRect) -> [CGPoint] {
            (0...24).map { i in
                let a = Double(i) / 24 * .pi
                return CGPoint(x: e.midX + e.width / 2 * CGFloat(cos(a)), y: e.midY + e.height / 2 * CGFloat(sin(a)))
            }
        }
        var lip = Path()
        lip.addLines(half(rim))
        lip.addLines(half(r).reversed())
        lip.closeSubpath()
        ctx.fill(lip, with: .linearGradient(
            Gradient(colors: [Color(hex: "B5BACB"), Color(hex: "7D8296")]),
            startPoint: CGPoint(x: r.midX, y: r.midY), endPoint: CGPoint(x: r.midX, y: rim.maxY)))
        var inner = Path()
        inner.addLines(half(r))
        ctx.stroke(inner, with: .color(Color(hex: "2A2F45").opacity(0.8)), lineWidth: 1.2)
        var outer = Path()
        outer.addLines(half(rim))
        ctx.stroke(outer, with: .color(Color(hex: "5E6377")), lineWidth: 1.5)
    }

    private func drawHatch(ctx: GraphicsContext, open: CGFloat, layout: RocketLaunchLayout) {
        guard open > 0.01 else { return }
        let r = layout.hatchRect(open: open)
        // Metal rim, then the dark shaft with a glow at the bottom
        let rim = r.insetBy(dx: -r.width * 0.06, dy: -r.height * 0.1)
        ctx.fill(Path(ellipseIn: rim), with: .color(Color(hex: "8A8FA3")))
        ctx.stroke(Path(ellipseIn: rim), with: .color(Color(hex: "5E6377")), lineWidth: 1.5)
        ctx.fill(Path(ellipseIn: r), with: .linearGradient(
            Gradient(colors: [Color(hex: "0B0E1E"), Color(hex: "1F2A55")]),
            startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY)))
        let glow = r.insetBy(dx: r.width * 0.25, dy: r.height * 0.25).offsetBy(dx: 0, dy: r.height * 0.12)
        ctx.drawLayer { g in
            g.addFilter(.blur(radius: r.height * 0.2))
            g.fill(Path(ellipseIn: glow), with: .color(Color(hex: "4FC3FF").opacity(0.55 * Double(open))))
        }
    }

    enum Half { case back, front }

    /// The jet out of the nozzle. When the nozzle is close to the deck the fire can't go down, so
    /// it splashes and spreads out across the round pad and licks over its rim. The far half of
    /// that splash is drawn behind the rocket and the near half in front of it.
    private func drawFlame(ctx: GraphicsContext, pose: Pose, layout: RocketLaunchLayout, now: Date, half: Half) {
        guard pose.flame > 0.01, pose.visible else { return }
        let t = now.timeIntervalSince(start)
        let nozzle = CGPoint(x: layout.nozzle.x + pose.dx, y: layout.nozzle.y + pose.dy - layout.rocketSize.height * 0.02)
        let w = layout.nozzleWidth
        let flicker = 1 + 0.12 * sin(t * 37) + 0.06 * sin(t * 61)
        let want = layout.rocketSize.height * 0.75 * pose.flame * CGFloat(flicker)
        let gap = max(0, layout.surfaceY - nozzle.y)
        let jet = min(want, gap + w * 0.25)
        // How much fire is left over to spread out on the deck
        let spread = want > 0 ? min(1, max(0, (want - gap) / want)) * min(1, pose.flame * 1.2) : 0

        if half == .back {
            if jet > 1 { drawJet(ctx: ctx, nozzle: nozzle, width: w, length: jet, reachesDeck: spread > 0.05) }
        }
        guard spread > 0.03 else { return }

        // Fire spread out on the deck (an ellipse, flattened by the camera angle)
        let center = CGPoint(x: nozzle.x, y: layout.surfaceY)
        let maxRx = layout.deckRadiusX
        let wob = CGFloat(1 + 0.05 * sin(t * 23) + 0.04 * sin(t * 41))
        let rx = (w * 0.55 + (maxRx - w * 0.55) * spread) * wob
        let ry = rx * layout.deckAspect
        ctx.drawLayer { layer in
            let clip = half == .back
                ? CGRect(x: 0, y: 0, width: layout.size.width, height: center.y)
                : CGRect(x: 0, y: center.y, width: layout.size.width, height: layout.size.height)
            layer.clip(to: Path(clip))
            func ring(_ s: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - rx * s, y: center.y - ry * s, width: rx * s * 2, height: ry * s * 2))
            }
            layer.drawLayer { glow in
                glow.addFilter(.blur(radius: ry * 0.5))
                glow.fill(ring(1.15), with: .color(Color(hex: "FF6A10").opacity(0.7)))
            }
            layer.fill(ring(1.0), with: .color(Color(hex: "FF8A1F").opacity(0.95)))
            layer.fill(ring(0.72), with: .color(Color(hex: "FFD23F")))
            layer.fill(ring(0.4), with: .color(Color(hex: "FFF8DC")))

            // Tongues of fire around the rim, licking up and outward
            do {
                let n = 9
                for i in 0..<n {
                    let ang = Double(i) / Double(n) * .pi * 2 + t * 0.6
                    let isFront = sin(ang) > 0
                    if (half == .front) != isFront { continue }
                    let ex = center.x + rx * 0.92 * CGFloat(cos(ang))
                    let ey = center.y + ry * 0.92 * CGFloat(sin(ang))
                    let lick = CGFloat(0.5 + 0.5 * sin(t * 19 + Double(i) * 2.1))
                    let len = ry * (0.9 + 1.1 * lick) * spread
                    let out = CGFloat(cos(ang)) * len * 0.6
                    var p = Path()
                    let bw = rx * 0.16
                    p.move(to: CGPoint(x: ex - bw, y: ey))
                    p.addQuadCurve(to: CGPoint(x: ex + out, y: ey - len),
                                   control: CGPoint(x: ex - bw * 0.6 + out * 0.3, y: ey - len * 0.55))
                    p.addQuadCurve(to: CGPoint(x: ex + bw, y: ey),
                                   control: CGPoint(x: ex + bw * 0.6 + out * 0.3, y: ey - len * 0.55))
                    p.closeSubpath()
                    layer.fill(p, with: .color(Color(hex: i % 2 == 0 ? "FF9A2A" : "FFC23A").opacity(0.9)))
                }
            }
        }
    }

    private func drawJet(ctx: GraphicsContext, nozzle: CGPoint, width w: CGFloat, length: CGFloat, reachesDeck: Bool) {
        // A pointed teardrop in the air; a flared column once it is pressed against the deck
        func flame(width: CGFloat, length: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: nozzle.x - width / 2, y: nozzle.y))
            if reachesDeck {
                p.addQuadCurve(to: CGPoint(x: nozzle.x - width * 0.75, y: nozzle.y + length),
                               control: CGPoint(x: nozzle.x - width * 0.55, y: nozzle.y + length * 0.6))
                p.addLine(to: CGPoint(x: nozzle.x + width * 0.75, y: nozzle.y + length))
                p.addQuadCurve(to: CGPoint(x: nozzle.x + width / 2, y: nozzle.y),
                               control: CGPoint(x: nozzle.x + width * 0.55, y: nozzle.y + length * 0.6))
            } else {
                p.addQuadCurve(to: CGPoint(x: nozzle.x, y: nozzle.y + length),
                               control: CGPoint(x: nozzle.x - width * 0.62, y: nozzle.y + length * 0.45))
                p.addQuadCurve(to: CGPoint(x: nozzle.x + width / 2, y: nozzle.y),
                               control: CGPoint(x: nozzle.x + width * 0.62, y: nozzle.y + length * 0.45))
            }
            p.closeSubpath()
            return p
        }
        ctx.drawLayer { glow in
            glow.addFilter(.blur(radius: w * 0.35))
            glow.fill(flame(width: w * 1.5, length: length * 1.05), with: .color(Color(hex: "FF7A1A").opacity(0.75)))
        }
        ctx.fill(flame(width: w * 1.05, length: length), with: .color(Color(hex: "FF8A1F")))
        ctx.fill(flame(width: w * 0.75, length: length * (reachesDeck ? 1 : 0.72)), with: .color(Color(hex: "FFD23F")))
        ctx.fill(flame(width: w * 0.42, length: length * (reachesDeck ? 1 : 0.42)), with: .color(Color(hex: "FFF8DC")))
    }

    /// Smoke puffs: a billowing cloud on the pad during ignition and liftoff, then a trail behind
    /// the rocket. Every puff is computed from its launch time, so nothing per-puff is stored, and
    /// the cloud keeps drifting, growing and thinning out long after the rocket has gone.
    private func drawSmoke(ctx: GraphicsContext, layout: RocketLaunchLayout, now: Date) {
        let unit = layout.rocketSize.width
        var puffs: [(CGPoint, CGFloat, Double)] = []   // center, radius, opacity

        for (li, ls) in smokeLaunches.enumerated() {
            let tau = now.timeIntervalSince(ls)
            for i in 0..<40 {
                let spawn = 0.1 + Double(i) * 0.035
                let age = tau - spawn
                guard age > 0, age < smokeLife else { continue }
                let k = age / smokeLife
                let seed = Double(i * 7 + li * 131) * 12.9898
                let rand = CGFloat((sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1)).magnitude
                let rand2 = CGFloat((sin(seed * 1.7) * 24634.6345).truncatingRemainder(dividingBy: 1)).magnitude
                let side: CGFloat = i % 2 == 0 ? 1 : -1
                // Where the nozzle was when this puff came out
                let originY = layout.nozzle.y - liftHeight(spawn, layout: layout)
                let onPad = spawn < ignite + 0.3
                let out = CGFloat(1 - pow(1 - min(1, k * 2.2), 2))       // rushes out, then slows
                let drift = CGFloat(k) * unit * 0.35                       // keeps drifting slowly
                let x: CGFloat
                let y: CGFloat
                if onPad {
                    // Billows sideways along the deck and over the rim, then rises lazily
                    let reach = layout.deckRadiusX * (0.7 + 0.9 * rand)
                    x = layout.nozzle.x + side * (reach * out + drift)
                    y = originY - unit * (0.08 + 0.25 * rand2) * out - unit * 0.5 * CGFloat(k * k)
                } else {
                    // Trail: hangs in the air where the rocket passed, spreading a little
                    x = layout.nozzle.x + side * unit * 0.3 * rand * out + (rand2 - 0.5) * drift
                    y = originY + unit * 0.25 * out
                }
                let r = unit * (0.16 + 0.42 * CGFloat(pow(k, 0.6))) * (0.8 + 0.4 * rand)
                // Fade in quickly, then thin out gradually
                let fadeIn = min(1, age / 0.12)
                let alpha = 0.82 * fadeIn * pow(1 - k, 1.6)
                puffs.append((CGPoint(x: x, y: y), r, alpha))
            }
        }
        guard !puffs.isEmpty else { return }
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: unit * 0.06))
            for (c, r, a) in puffs {
                layer.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                           with: .color(Color(hex: "E3E1EE").opacity(a)))
                layer.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.55, y: c.y - r * 0.75, width: r * 1.1, height: r * 1.0)),
                           with: .color(.white.opacity(a * 0.6)))
            }
        }
    }

    // MARK: - BEEMOO column

    private func beemooColumn(layout: RocketLaunchLayout) -> some View {
        VStack(alignment: .leading, spacing: layout.columnSpacing) {
            Spacer(minLength: 0)
            if let vm = bubbleVM {
                NarratedBubble(vm: vm, contentWidth: layout.columnRect.width)
            }
            RemoteImage(filename: mascot)
                .scaledToFit()
                .frame(maxWidth: layout.beemooMaxSize, maxHeight: layout.beemooMaxSize)
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
        }
        .frame(width: layout.columnRect.width, height: layout.columnRect.height, alignment: .bottom)
        .position(x: layout.columnRect.midX, y: layout.columnRect.midY)
    }

    // MARK: - Flow

    private func startPlaying() {
        withAnimation(.spring(duration: 0.4)) {
            showActionButton = false
            phase = .playing
        }
        listen()
    }

    private func listen() {
        let target = PhonemeDetector.soundToPhoneme[soundId] ?? soundId
        phonemeDetector.startListening(for: target) { [self] in
            guard phase == .playing else { return }
            if launchStart == nil && arriveStart == nil { launch() } else { queued = true }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if phase == .playing && launched < total { listen() }
            }
        }
    }

    private func launch() {
        guard launched < total else { return }
        queued = false
        launchStart = Date()
        smokeLaunches.append(launchStart!)
        launched += 1
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        trialLogger.log(TrialRecord(
            id: UUID(), screenId: screen.n, activityId: activityId,
            concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
            stimulusId: "rocket_launch_\(launched)", stimulusType: "sound",
            firstAttemptOutcome: "correct"
        ))
        let isLast = launched >= total
        if isLast { phonemeDetector.stop() }
        Task {
            try? await Task.sleep(for: .seconds(smokeLife + 2))
            smokeLaunches.removeAll { Date().timeIntervalSince($0) > smokeLife + 1.5 }
        }
        Task {
            try? await Task.sleep(for: .seconds(ignite + flyOff + 0.25))
            launchStart = nil
            if isLast {
                finish()
                return
            }
            rocketIndex += 1
            arriveStart = Date()
            try? await Task.sleep(for: .seconds(arrive))
            arriveStart = nil
            try? await Task.sleep(for: .milliseconds(150))
            if queued && phase == .playing { launch() }
        }
    }

    private func finish() {
        withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
            phase = .celebration
            bubbleVM = nil
        }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            say(config?.celebrationText ?? "Blast off! You launched all the rockets!") {
                withAnimation(.spring(duration: 0.35)) { showActionButton = true }
            }
        }
    }

    private func say(_ text: String, then: @escaping () -> Void) {
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        bubbleVM = vm
        vm.startNarration()
        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            then()
        }
    }
}

// MARK: - Hatch mask

/// Everything above the hatch's center line, plus the near half of the opening: a rocket rising
/// through the hatch appears to come up out of the pad.
private struct HatchMask: Shape {
    let hole: CGRect

    func path(in rect: CGRect) -> Path {
        // One outline (no overlapping shapes, so nothing cancels out): across the top, down to the
        // hatch's center line, around the near half of the opening, and back up
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: hole.midY))
        p.addLine(to: CGPoint(x: hole.maxX, y: hole.midY))
        let steps = 24
        for i in 1...steps {
            let a = Double(i) / Double(steps) * .pi            // 0 → π along the near side
            p.addLine(to: CGPoint(x: hole.midX + hole.width / 2 * CGFloat(cos(a)),
                                  y: hole.midY + hole.height / 2 * CGFloat(sin(a))))
        }
        p.addLine(to: CGPoint(x: rect.minX, y: hole.midY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Layout

struct RocketLaunchLayout {
    let size: CGSize
    let config: RocketLaunchConfig

    var isCompact: Bool { size.height < 600 }
    var margin: CGFloat { isCompact ? 10 : 24 }
    var gap: CGFloat { isCompact ? 8 : 20 }
    var edgeInset: CGFloat { 14 }
    var chromeCenterY: CGFloat { edgeInset + 22 }
    private var belowChrome: CGFloat { edgeInset + 44 + (isCompact ? 6 : 14) }

    var columnWidth: CGFloat { min(max(size.width * 0.27, 190), 340) }
    var columnRect: CGRect {
        CGRect(x: margin, y: belowChrome, width: columnWidth, height: size.height - belowChrome - margin)
    }
    var columnSpacing: CGFloat { isCompact ? 4 : 12 }
    var beemooMaxSize: CGFloat { min(columnWidth * 0.85, size.height * 0.42) }

    private var regionX: CGFloat { columnRect.maxX + gap }
    private var regionW: CGFloat { size.width - margin - regionX }

    /// Pad stands on the moon surface near the bottom of the screen
    var padRect: CGRect {
        let w = min(regionW * 0.62, size.height * 0.62)
        let h = w * CGFloat(config.padImageHeight / config.padImageWidth)
        let bottom = size.height * 0.94
        return CGRect(x: regionX + (regionW - w) / 2, y: bottom - h, width: w, height: h)
    }
    var surfaceY: CGFloat { padRect.minY + padRect.height * CGFloat(config.padSurfaceY) }

    var rocketSize: CGSize {
        let w = padRect.width * 0.36
        return CGSize(width: w, height: w * CGFloat(config.rocketImageHeight / config.rocketImageWidth))
    }
    var rocketCenter: CGPoint { CGPoint(x: padRect.midX, y: surfaceY - rocketSize.height / 2) }
    var nozzle: CGPoint { CGPoint(x: padRect.midX, y: surfaceY) }
    var nozzleWidth: CGFloat { rocketSize.width * CGFloat(config.nozzleWidth) }
    /// Half-width of the pad's flat deck, and its height/width ratio as seen from the camera
    var deckRadiusX: CGFloat { padRect.width * 0.43 }
    var deckAspect: CGFloat { 0.27 }
    /// Bottom-center of each pad foot (left, front, right), from the pad picture
    var feet: [CGPoint] {
        [(0.085, 0.875), (0.5, 0.995), (0.915, 0.875)].map {
            CGPoint(x: padRect.minX + padRect.width * $0.0, y: padRect.minY + padRect.height * $0.1)
        }
    }

    /// The opening in the middle of the deck the next rocket rises out of
    func hatchRect(open: CGFloat) -> CGRect {
        let w = rocketSize.width * 1.12 * open
        let h = w * deckAspect
        return CGRect(x: nozzle.x - w / 2, y: surfaceY - h / 2, width: w, height: h)
    }

    var buttonSize: CGSize {
        let h = min(max(size.height * 0.1, 48), isCompact ? 64 : 88)
        return CGSize(width: h * 2.4, height: h)
    }
    var buttonFontSize: CGFloat { buttonSize.height * 0.5 }
    var buttonCenter: CGPoint {
        CGPoint(x: padRect.midX, y: max(belowChrome + buttonSize.height / 2, rocketCenter.y - rocketSize.height / 2 - buttonSize.height * 0.9))
    }
}
