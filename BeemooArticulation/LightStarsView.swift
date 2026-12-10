import SwiftUI

// MARK: - Config (from JSON payload)

/// "Light Up the Stars" (L level 1): every L the child says lights the next star of a constellation
/// and draws a glowing line to it. When the last star is lit the lines close into a picture
/// (a rocket) that glows. Same say-the-sound-to-make-something-happen pattern as the R coin game.
struct LightStarsConfig: Codable, Sendable {
    let backgroundAsset: String
    /// Star positions inside the constellation box, as fractions (0...1), in lighting order
    let stars: [StarPoint]
    /// Width / height of the constellation box
    let boxAspect: Double
    /// Draw a last line from the final star back to the first once all are lit
    let closeLoop: Bool?
    /// What BEEMOO says before / after
    let introText: String?
    let celebrationText: String?

    struct StarPoint: Codable, Sendable {
        let x: Double
        let y: Double
        /// Relative size, 1 = normal
        let size: Double?
    }
}

// MARK: - Screen view

struct LightStarsScreenView: View {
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
    /// When each star was lit (index = star index)
    @State private var litTimes: [Date] = []
    @State private var finishedAt: Date?
    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var start = Date()

    private var config: LightStarsConfig? { screen.lightStars }
    private var total: Int { config?.stars.count ?? 10 }
    private var soundId: String { screen.concept.lowercased() }
    private var mascot: String { screen.mascotAsset ?? "mascot/BEEMOO_02_Flying_Hovering.png" }

    var body: some View {
        GeometryReader { geo in
            let layout = LightStarsLayout(size: geo.size, boxAspect: CGFloat(config?.boxAspect ?? 0.8))
            ZStack(alignment: .topLeading) {
                if let config {
                    sky(config: config, layout: layout)
                }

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
                    Text("\(litTimes.count) / \(total)")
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
        .background {
            if let bg = config?.backgroundAsset {
                BeachMotionBackground(imageAsset: bg, motion: nil)
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/\(soundId)-sound")
            start = Date()
            say(config?.introText ?? screen.text ?? "Say the *L* sound to light up a star!") {
                withAnimation(.spring(duration: 0.35)) { showActionButton = true }
            }
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            phonemeDetector.stop()
        }
    }

    // MARK: - Sky (stars + lines), drawn every frame

    private func sky(config: LightStarsConfig, layout: LightStarsLayout) -> some View {
        let box = layout.boxRect
        return TimelineView(.animation(paused: reduceMotion && finishedAt == nil && litTimes.isEmpty)) { context in
            let now = context.date
            Canvas { ctx, _ in
                let pts = config.stars.map { CGPoint(x: box.minX + $0.x * box.width, y: box.minY + $0.y * box.height) }
                let unit = min(box.width, box.height)
                let t = now.timeIntervalSince(start)
                drawConstellation(ctx: ctx, pts: pts, config: config, unit: unit, now: now, t: t)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawConstellation(ctx: GraphicsContext, pts: [CGPoint], config: LightStarsConfig,
                                   unit: CGFloat, now: Date, t: Double) {
        let lineW = max(2, unit * 0.008)
        let lineDur = 0.45

        // Finished: soft glow filling the shape, pulsing
        if let fin = finishedAt {
            let a = min(1, now.timeIntervalSince(fin) / 0.8)
            let pulse = 0.5 + 0.5 * sin(t * 2.4)
            var shape = Path()
            shape.addLines(pts)
            shape.closeSubpath()
            ctx.fill(shape, with: .color(Color(hex: "7FD8FF").opacity(a * (0.12 + 0.1 * pulse))))
        }

        // Lines: segment i joins star i-1 to star i, drawing in after star i is lit
        var segments: [(CGPoint, CGPoint, Double)] = []
        for i in 1..<max(1, litTimes.count) where i < pts.count {
            let p = min(1, now.timeIntervalSince(litTimes[i]) / lineDur)
            segments.append((pts[i - 1], pts[i], p))
        }
        if let fin = finishedAt, config.closeLoop ?? true, pts.count > 2 {
            let p = min(1, max(0, (now.timeIntervalSince(fin) - 0.1) / lineDur))
            segments.append((pts[pts.count - 1], pts[0], p))
        }
        let glowBoost: Double = finishedAt.map { 1 + 0.6 * min(1, now.timeIntervalSince($0) / 0.8) } ?? 1
        ctx.drawLayer { glow in
            glow.addFilter(.blur(radius: lineW * 2.2))
            for (a, b, p) in segments where p > 0 {
                glow.stroke(segmentPath(a, b, p), with: .color(Color(hex: "6FD3FF").opacity(0.9)),
                            style: StrokeStyle(lineWidth: lineW * 3 * glowBoost, lineCap: .round))
            }
        }
        for (a, b, p) in segments where p > 0 {
            ctx.stroke(segmentPath(a, b, p), with: .color(.white.opacity(0.95)),
                       style: StrokeStyle(lineWidth: lineW, lineCap: .round))
        }

        // Stars
        for (i, pt) in pts.enumerated() {
            let base = unit * 0.045 * CGFloat(config.stars[i].size ?? 1)
            if i < litTimes.count {
                let age = now.timeIntervalSince(litTimes[i])
                // Pop: overshoot then settle, then a gentle twinkle
                let pop = age < 0.6 ? 1 + 0.9 * exp(-age * 7) * cos(age * 14) : 1
                let twinkle = 1 + 0.08 * sin(t * 3 + Double(i) * 1.7)
                let r = base * CGFloat(pop * twinkle) * (finishedAt != nil ? 1.12 : 1)
                // halo
                ctx.drawLayer { halo in
                    halo.addFilter(.blur(radius: r * 0.9))
                    halo.fill(Path(ellipseIn: CGRect(x: pt.x - r * 1.1, y: pt.y - r * 1.1, width: r * 2.2, height: r * 2.2)),
                              with: .color(Color(hex: "FFE680").opacity(0.85)))
                }
                ctx.fill(sparklePath(center: pt, radius: r * 1.25, inner: 0.3, rotation: 0),
                         with: .color(Color(hex: "FFF6C8")))
                ctx.fill(sparklePath(center: pt, radius: r * 0.75, inner: 0.35, rotation: .pi / 4),
                         with: .color(.white.opacity(0.9)))
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x - r * 0.28, y: pt.y - r * 0.28, width: r * 0.56, height: r * 0.56)),
                         with: .color(.white))
                // burst of sparkles when it lights
                if age < 0.9 {
                    let k = age / 0.9
                    for j in 0..<12 {
                        let ang = Double(j) / 12 * 2 * .pi + Double(i)
                        let dist = base * CGFloat(0.6 + 2.6 * (1 - pow(1 - k, 3)))
                        let s = base * CGFloat(0.22 * (1 - k))
                        let c = CGPoint(x: pt.x + cos(ang) * dist, y: pt.y + sin(ang) * dist)
                        ctx.fill(sparklePath(center: c, radius: s, inner: 0.35, rotation: 0),
                                 with: .color(Color(hex: j % 2 == 0 ? "FFF2A8" : "9BE6FF").opacity(1 - k)))
                    }
                }
            } else {
                // Dim, waiting star; the next one breathes so the child sees where the light goes
                let isNext = i == litTimes.count && phase == .playing
                let breathe = isNext ? 1 + 0.25 * (0.5 + 0.5 * sin(t * 4)) : 1 + 0.06 * sin(t * 2 + Double(i))
                let r = base * 0.55 * CGFloat(breathe)
                if isNext {
                    let ring = base * CGFloat(1.1 + 0.5 * (t.truncatingRemainder(dividingBy: 1.2) / 1.2))
                    let ringA = 0.5 * (1 - (t.truncatingRemainder(dividingBy: 1.2) / 1.2))
                    ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - ring, y: pt.y - ring, width: ring * 2, height: ring * 2)),
                               with: .color(.white.opacity(ringA)), lineWidth: 2)
                }
                ctx.fill(sparklePath(center: pt, radius: r * 1.3, inner: 0.32, rotation: 0),
                         with: .color(Color(hex: "B8C2E8").opacity(isNext ? 0.85 : 0.5)))
            }
        }
    }

    private func segmentPath(_ a: CGPoint, _ b: CGPoint, _ p: Double) -> Path {
        var path = Path()
        path.move(to: a)
        path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p))
        return path
    }

    /// Four-pointed twinkle star
    private func sparklePath(center c: CGPoint, radius r: CGFloat, inner: CGFloat, rotation: Double) -> Path {
        var p = Path()
        for k in 0..<8 {
            let ang = rotation + Double(k) * .pi / 4 - .pi / 2
            let rr = k % 2 == 0 ? r : r * inner
            let pt = CGPoint(x: c.x + cos(ang) * rr, y: c.y + sin(ang) * rr)
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    // MARK: - BEEMOO column

    private func beemooColumn(layout: LightStarsLayout) -> some View {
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
            guard phase == .playing, litTimes.count < total else { return }
            lightNext()
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if phase == .playing && litTimes.count < total { listen() }
            }
        }
    }

    private func lightNext() {
        litTimes.append(Date())
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        trialLogger.log(TrialRecord(
            id: UUID(), screenId: screen.n, activityId: activityId,
            concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
            stimulusId: "star_\(litTimes.count)", stimulusType: "sound",
            firstAttemptOutcome: "correct"
        ))
        if litTimes.count >= total {
            phonemeDetector.stop()
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                finishedAt = Date()
                try? await Task.sleep(for: .milliseconds(1200))
                withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
                    phase = .celebration
                    bubbleVM = nil
                }
                try? await Task.sleep(for: .milliseconds(300))
                say(config?.celebrationText ?? "Wow! You lit up all the stars. It's a rocket!") {
                    withAnimation(.spring(duration: 0.35)) { showActionButton = true }
                }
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

// MARK: - Layout

struct LightStarsLayout {
    let size: CGSize
    let boxAspect: CGFloat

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

    /// The constellation sits in the sky right of BEEMOO, clear of the counter
    var boxRect: CGRect {
        let regionX = columnRect.maxX + gap
        let regionW = size.width - margin - regionX
        let top = belowChrome
        let regionH = size.height * 0.78 - top
        let h = min(regionH, regionW / boxAspect)
        let w = h * boxAspect
        return CGRect(x: regionX + (regionW - w) / 2, y: top + (regionH - h) / 2, width: w, height: h)
    }

    var buttonSize: CGSize {
        let h = min(max(size.height * 0.1, 48), isCompact ? 64 : 88)
        return CGSize(width: h * 2.4, height: h)
    }
    var buttonFontSize: CGFloat { buttonSize.height * 0.5 }
    var buttonCenter: CGPoint { CGPoint(x: boxRect.midX, y: min(size.height - margin - buttonSize.height / 2, boxRect.maxY + buttonSize.height * 0.9)) }
}
