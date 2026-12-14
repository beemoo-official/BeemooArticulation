import SwiftUI

// MARK: - Farm sound games (F level 1)
// The child says the target sound (the phoneme detector listens); every sound moves the farm scene one step:
//   paintFence  – the next bare fence board gets painted, brushed on from the bottom up
//   eggBasket   – the hen pops up, lays an egg, and it rolls into the basket (which fills up)
//   windmill    – a gust of wind blows from BEEMOO and spins the windmill; a little flag lights up per sound
// Same flow as Light Up the Stars: BEEMOO's intro → "Go!" → 10 sounds → celebration → "Continue".

struct FarmSoundConfig: Codable, Sendable {
    let kind: String
    let backgroundAsset: String
    let introText: String?
    let celebrationText: String?
    let steps: Int?                    // default 10

    // paintFence: the fence picture and each board's box in it (x0, y0, x1, y1 as fractions), left to right
    let fenceAsset: String?
    let fenceAspect: Double?
    let fenceBoards: [[Double]]?
    let paintColors: [String]?

    // eggBasket
    let henAsset: String?
    let henAspect: Double?
    let eggAsset: String?
    let eggAspect: Double?
    let basketAsset: String?
    let basketAspect: Double?
    let basketFrontAsset: String?
    let basketFrontRect: [Double]?     // x, y, w, h fractions of the basket picture
    let basketInside: [Double]?        // x0, x1 of the opening and the floor y (fractions)

    // windmill
    let towerAsset: String?
    let towerAspect: Double?
    let hubPoint: [Double]?            // where the blades attach, fractions of the tower picture
    let bladesAsset: String?
    let bladesSize: Double?            // blade picture width as a fraction of the tower's width
}

struct FarmSoundScreenView: View {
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
    /// When each step happened (one entry per sound the child made)
    @State private var stepTimes: [Date] = []
    @State private var finishedAt: Date?
    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var start = Date()

    private var config: FarmSoundConfig? { screen.farmSound }
    private var total: Int { config?.steps ?? 10 }
    private var soundId: String { screen.concept.lowercased() }
    private var mascot: String { screen.mascotAsset ?? FarmMapView.farmerBeemoo }

    var body: some View {
        GeometryReader { geo in
            let layout = LightStarsLayout(size: geo.size, boxAspect: 1.4)
            ZStack(alignment: .topLeading) {
                if let config {
                    TimelineView(.animation) { context in
                        scene(config: config, region: sceneRegion(layout: layout, size: geo.size), now: context.date)
                    }
                    .allowsHitTesting(false)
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
                            .background(Capsule().fill(Color(hex: "D64532")))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .position(x: sceneRegion(layout: layout, size: geo.size).midX,
                              y: geo.size.height - layout.margin - layout.buttonSize.height / 2)
                    .transition(.scale.combined(with: .opacity))
                }

                if phase == .playing {
                    Text("\(stepTimes.count) / \(total)")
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
            say(config?.introText ?? screen.text ?? "Say the *F* sound!") {
                withAnimation(.spring(duration: 0.35)) { showActionButton = true }
            }
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            phonemeDetector.stop()
        }
    }

    /// Everything right of BEEMOO's column, above the button row
    private func sceneRegion(layout: LightStarsLayout, size: CGSize) -> CGRect {
        let x = layout.columnRect.maxX + layout.gap
        let top = layout.chromeCenterY + 30
        let bottom = size.height - layout.margin - layout.buttonSize.height * 0.4
        return CGRect(x: x, y: top, width: size.width - layout.margin - x, height: bottom - top)
    }

    @ViewBuilder
    private func scene(config: FarmSoundConfig, region: CGRect, now: Date) -> some View {
        let t = now.timeIntervalSince(start)
        let ages = stepTimes.map { now.timeIntervalSince($0) }
        let fin = finishedAt.map { now.timeIntervalSince($0) }
        switch config.kind {
        case "paintFence":
            PaintFenceScene(config: config, region: region, ages: ages, total: total, t: t, finished: fin,
                            waiting: phase == .playing, reduceMotion: reduceMotion)
        case "eggBasket":
            EggBasketScene(config: config, region: region, ages: ages, total: total, t: t, finished: fin,
                           reduceMotion: reduceMotion)
        case "windmill":
            WindmillScene(config: config, region: region, ages: ages, total: total, t: t, finished: fin,
                          reduceMotion: reduceMotion)
        default:
            EmptyView()
        }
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
            guard phase == .playing, stepTimes.count < total else { return }
            nextStep()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                if phase == .playing && stepTimes.count < total { listen() }
            }
        }
    }

    private func nextStep() {
        stepTimes.append(Date())
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        trialLogger.log(TrialRecord(
            id: UUID(), screenId: screen.n, activityId: activityId,
            concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
            stimulusId: "\(config?.kind ?? "farm")_\(stepTimes.count)", stimulusType: "sound",
            firstAttemptOutcome: "correct"
        ))
        if stepTimes.count >= total {
            phonemeDetector.stop()
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                finishedAt = Date()
                try? await Task.sleep(for: .milliseconds(1200))
                withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
                    phase = .celebration
                    bubbleVM = nil
                }
                try? await Task.sleep(for: .milliseconds(300))
                say(config?.celebrationText ?? "Wow! You did it!") {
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

// MARK: - Helpers

private func fSmooth(_ x: Double) -> Double { let k = min(1, max(0, x)); return k * k * (3 - 2 * k) }
private func fSeg(_ k: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (k - a) / (b - a))) }
private func fNoise(_ i: Int, _ salt: Int = 0) -> Double {
    let v = sin(Double(i * 127 + salt * 311) * 12.9898) * 43758.5453
    return v - floor(v)
}

/// A rect of the given aspect fitted inside `region` (bottom-aligned when `bottom` is true)
private func fit(_ aspect: CGFloat, in region: CGRect, maxHeightFraction: CGFloat = 1, bottom: Bool = true) -> CGRect {
    var h = min(region.height * maxHeightFraction, region.width / aspect)
    h = max(h, 1)
    let w = h * aspect
    let y = bottom ? region.maxY - h : region.midY - h / 2
    return CGRect(x: region.midX - w / 2, y: y, width: w, height: h)
}

/// Little celebratory burst
private struct FarmSparkles: View {
    let center: CGPoint
    let radius: CGFloat
    let k: Double
    let count: Int

    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            let colors = [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "9BE6FF"), Color(hex: "B6F28A")]
            for i in 0..<count {
                let ang = Double(i) / Double(count) * 2 * .pi + fNoise(i) * 0.5
                let dist = radius * CGFloat(0.3 + (1 - pow(1 - k, 3))) * CGFloat(0.7 + 0.5 * fNoise(i, 3))
                let s = radius * 0.09 * CGFloat(1 - k)
                let c = CGPoint(x: center.x + cos(ang) * dist, y: center.y + sin(ang) * dist)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - s, y: c.y - s, width: s * 2, height: s * 2)),
                         with: .color(colors[i % colors.count].opacity(1 - k)))
            }
        }
    }
}

// MARK: - Shared image loader (decode once, draw many times in a Canvas)

@Observable
private final class FarmImage {
    var image: UIImage?
    private var loading = false
    func load(_ asset: String, apiClient: APIClient) {
        guard image == nil, !loading else { return }
        loading = true
        if let cached = ImageCache.shared.image(for: asset) { image = cached; return }
        Task { @MainActor in
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(500 * attempt)) }
                guard let (data, response) = try? await URLSession.shared.data(from: apiClient.mediaURL(for: asset)),
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let img = UIImage(data: data) else { continue }
                ImageCache.shared.store(img, for: asset)
                self.image = img
                return
            }
        }
    }
}

// MARK: - Paint the Fence

/// A bare wooden fence of 10 boards. Each sound: a paintbrush sweeps up the next board and paints it a bright
/// colour (the wood grain still shows through). The next board to paint glows softly; at the end the whole
/// rainbow fence shimmers and sparkles.
private struct PaintFenceScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]          // seconds since each board was painted
    let total: Int
    let t: Double
    let finished: Double?
    let waiting: Bool
    let reduceMotion: Bool

    @Environment(APIClient.self) private var apiClient
    @State private var fence = FarmImage()

    private let paintTime = 0.75
    private var colors: [Color] {
        (config.paintColors ?? ["F2545B", "F79A3E", "F6D33C", "7BC74D", "34C3A3", "3FA7E8", "6C72F0", "B169E8", "F26FB4", "F2545B"])
            .map { Color(hex: $0) }
    }

    var body: some View {
        let rect = fit(CGFloat(config.fenceAspect ?? 2.58), in: region.insetBy(dx: 0, dy: region.height * 0.06),
                       maxHeightFraction: 0.62)
        let boards: [CGRect] = (config.fenceBoards ?? []).map { b in
            CGRect(x: rect.minX + CGFloat(b[0]) * rect.width, y: rect.minY + CGFloat(b[1]) * rect.height,
                   width: CGFloat(b[2] - b[0]) * rect.width, height: CGFloat(b[3] - b[1]) * rect.height)
        }
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                guard let ui = fence.image else { return }
                let img = ctx.resolve(Image(uiImage: ui))
                // soft shadow on the grass
                ctx.fill(Path(ellipseIn: CGRect(x: rect.minX, y: rect.maxY - rect.height * 0.06,
                                                width: rect.width, height: rect.height * 0.12)),
                         with: .color(.black.opacity(0.15)))
                ctx.draw(img, in: rect)
                for (i, board) in boards.enumerated() where i < ages.count {
                    let p = fSmooth(ages[i] / paintTime)
                    let top = board.maxY - board.height * CGFloat(p)
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(CGRect(x: board.minX - 1, y: top, width: board.width + 2, height: board.maxY - top)))
                        layer.draw(img, in: rect)
                        layer.blendMode = .multiply
                        layer.fill(Path(rect), with: .color(colors[i % colors.count]))
                        layer.blendMode = .destinationIn
                        layer.draw(img, in: rect)
                    }
                    // a little glossy shine on fresh paint
                    if p > 0.95, let f = finished {
                        let shimmer = 0.5 + 0.5 * sin(f * 4 - Double(i) * 0.6)
                        ctx.drawLayer { layer in
                            layer.clip(to: Path(board))
                            layer.fill(Path(board), with: .color(.white.opacity(0.12 * shimmer)))
                        }
                    }
                }
                // the next board breathes so the child sees where the paint goes
                if waiting, ages.count < boards.count, finished == nil {
                    let b = boards[ages.count]
                    let a = 0.25 + 0.2 * sin(t * 4)
                    ctx.stroke(Path(roundedRect: b.insetBy(dx: -3, dy: -3), cornerRadius: 8),
                               with: .color(.white.opacity(a)), lineWidth: 4)
                }
            }
            .onAppear { if let a = config.fenceAsset { fence.load(a, apiClient: apiClient) } }

            // Brush sweeping up the board being painted
            if let i = ages.indices.last, ages[i] < paintTime + 0.25, i < boards.count {
                let b = boards[i]
                let p = fSmooth(ages[i] / paintTime)
                let wiggle = reduceMotion ? 0 : CGFloat(sin(ages[i] * 28)) * b.width * 0.18
                Paintbrush(color: colors[i % colors.count])
                    .frame(width: b.width * 0.9, height: b.width * 2.2)
                    .rotationEffect(.degrees(-20))
                    .position(x: b.midX + wiggle, y: b.maxY - b.height * CGFloat(p) - b.width * 0.6)
                    .opacity(ages[i] < paintTime ? 1 : max(0, 1 - (ages[i] - paintTime) / 0.25))
            }

            // Bouncing arrow over the next board
            if waiting, ages.count < boards.count, finished == nil {
                let b = boards[ages.count]
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: b.width * 0.45))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                    .position(x: b.midX, y: b.minY - b.width * 0.55 - (reduceMotion ? 0 : CGFloat(abs(sin(t * 4))) * b.width * 0.3))
            }

            if let f = finished, f < 2 {
                FarmSparkles(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width * 0.55, k: min(1, f / 1.6), count: 28)
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
        }
    }
}

/// A simple chunky paintbrush with wet paint on the bristles
private struct Paintbrush: View {
    let color: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: w * 0.2)
                    .fill(LinearGradient(colors: [Color(hex: "C98A4B"), Color(hex: "8E5A2B")], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.32, height: h * 0.55)
                RoundedRectangle(cornerRadius: w * 0.08)
                    .fill(LinearGradient(colors: [Color(hex: "E8E8EE"), Color(hex: "9DA0AE")], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.62, height: h * 0.14)
                    .offset(y: h * 0.52)
                UnevenRoundedRectangle(bottomLeadingRadius: w * 0.3, bottomTrailingRadius: w * 0.3)
                    .fill(color)
                    .frame(width: w * 0.66, height: h * 0.3)
                    .offset(y: h * 0.65)
            }
            .frame(width: w, height: h, alignment: .top)
        }
    }
}

// MARK: - Fill the Egg Basket

/// A hen on her nest (right) and a basket (left). Each sound: the hen bounces up with a flap, an egg pops out,
/// rolls through the air into the basket and settles in the growing pile (between the basket's back wall and
/// its front, so it sits inside).
private struct EggBasketScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]
    let total: Int
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    private let flight = 0.9

    var body: some View {
        let henH = region.height * 0.48
        let henW = henH * CGFloat(config.henAspect ?? 1.05)
        let hen = CGRect(x: region.maxX - henW, y: region.maxY - henH - region.height * 0.06, width: henW, height: henH)
        let basketH = region.height * 0.42
        let basketW = basketH * CGFloat(config.basketAspect ?? 1.2)
        let basket = CGRect(x: region.minX + region.width * 0.08, y: region.maxY - basketH - region.height * 0.04,
                            width: basketW, height: basketH)
        let eggH = basketH * 0.21
        let eggW = eggH * CGFloat(config.eggAspect ?? 0.78)
        let inside = config.basketInside ?? [0.18, 0.82, 0.5]
        func slot(_ j: Int) -> CGPoint {
            // rows of 4, 3, 3 — each row nestles a little higher, offset into the gaps below
            let rows = [4, 3, 3]
            var row = 0, col = j
            while row < rows.count - 1 && col >= rows[row] { col -= rows[row]; row += 1 }
            let n = rows[min(row, rows.count - 1)]
            let x0 = basket.minX + basket.width * CGFloat(inside[0]), x1 = basket.minX + basket.width * CGFloat(inside[1])
            let span = (x1 - x0) * CGFloat(n) / 4
            let x = (x0 + x1) / 2 - span / 2 + span * (CGFloat(col) + 0.5) / CGFloat(n)
            return CGPoint(x: x, y: basket.minY + basket.height * CGFloat(inside[2]) - CGFloat(row) * eggH * 0.5)
        }
        let landed = ages.filter { $0 >= flight }.count
        let last = ages.last
        let hop: CGFloat = {
            guard let a = last, a < 0.5, !reduceMotion else { return 0 }
            return CGFloat(sin(a / 0.5 * .pi)) * henH * 0.18
        }()
        let squash: CGFloat = { guard let a = last, a < 0.5 else { return 1 }; return 1 + 0.08 * CGFloat(sin(a / 0.5 * .pi * 2)) }()
        let idle = reduceMotion ? 0 : CGFloat(sin(t * 2.2)) * 2

        return ZStack(alignment: .topLeading) {
            // Basket back, eggs in it, basket front
            RemoteImage(filename: config.basketAsset ?? "")
                .frame(width: basket.width, height: basket.height)
                .position(x: basket.midX, y: basket.midY)
            ForEach(0..<total, id: \.self) { j in
                RemoteImage(filename: config.eggAsset ?? "")
                    .frame(width: eggW, height: eggH)
                    .rotationEffect(.degrees(fNoise(j, 2) * 30 - 15))
                    .position(slot(j))
                    .opacity(j < landed ? 1 : 0)
            }
            if let front = config.basketFrontAsset, let fr = config.basketFrontRect, fr.count == 4 {
                RemoteImage(filename: front)
                    .frame(width: basket.width * CGFloat(fr[2]), height: basket.height * CGFloat(fr[3]))
                    .position(x: basket.minX + basket.width * CGFloat(fr[0] + fr[2] / 2),
                              y: basket.minY + basket.height * CGFloat(fr[1] + fr[3] / 2))
            }

            // Hen
            RemoteImage(filename: config.henAsset ?? "")
                .frame(width: hen.width, height: hen.height)
                .scaleEffect(x: 1 / squash, y: squash, anchor: .bottom)
                .position(x: hen.midX, y: hen.midY - hop - idle)

            // Eggs in flight: out from under the hen, arcing left into their slot
            ForEach(ages.indices, id: \.self) { i in
                if ages[i] < flight, i < total {
                    let p = CGFloat(fSmooth(ages[i] / flight))
                    let from = CGPoint(x: hen.minX + hen.width * 0.25, y: hen.maxY - eggH * 0.6)
                    let to = slot(i)
                    let lift = sin(p * .pi) * region.height * 0.35
                    RemoteImage(filename: config.eggAsset ?? "")
                        .frame(width: eggW, height: eggH)
                        .rotationEffect(.degrees(Double(p) * -540))
                        .position(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p - lift)
                }
            }
            // a pop of sparkles where each egg lands
            ForEach(ages.indices, id: \.self) { i in
                if ages[i] >= flight, ages[i] < flight + 0.6, i < total {
                    FarmSparkles(center: slot(i), radius: eggH * 0.9, k: (ages[i] - flight) / 0.6, count: 8)
                        .frame(width: region.maxX + 200, height: region.maxY + 200)
                }
            }
            if let f = finished, f < 2 {
                FarmSparkles(center: CGPoint(x: basket.midX, y: basket.minY), radius: basket.width, k: min(1, f / 1.6), count: 26)
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
        }
    }
}

// MARK: - Make the Windmill Spin

/// A windmill on the hill. Each sound: a gust of wind blows across from BEEMOO and the sails spin hard, then
/// slowly coast; a little flag on a string along the bottom lights up per sound. At the end it whirls fast.
private struct WindmillScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]
    let total: Int
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        let towerAspect = CGFloat(config.towerAspect ?? 0.55)
        let towerH = region.height * 0.8
        let towerW = towerH * towerAspect
        let tower = CGRect(x: region.midX + region.width * 0.08 - towerW / 2, y: region.maxY - towerH - region.height * 0.04,
                           width: towerW, height: towerH)
        let hubF = config.hubPoint ?? [0.5, 0.22]
        let hub = CGPoint(x: tower.minX + tower.width * CGFloat(hubF[0]), y: tower.minY + tower.height * CGFloat(hubF[1]))
        let bladesD = tower.width * CGFloat(config.bladesSize ?? 1.6)
        // Spin angle: a slow idle turn, plus each gust adds a burst that eases off (integrated speed)
        let gust = 540.0, decay = 1.6
        var angle = reduceMotion ? 0 : t * 12
        for a in ages { angle += gust * (1 - exp(-a * decay)) }
        if let f = finished { angle += 900 * f }
        let blowing = ages.last.map { $0 < 1.0 } ?? false

        return ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.towerAsset ?? "")
                .frame(width: tower.width, height: tower.height)
                .position(x: tower.midX, y: tower.midY)
            RemoteImage(filename: config.bladesAsset ?? "")
                .frame(width: bladesD, height: bladesD)
                .rotationEffect(.degrees(angle))
                .position(hub)

            // Wind gust streaks blowing in from the left towards the sails
            if blowing, let a = ages.last {
                WindStreaks(from: CGPoint(x: region.minX, y: hub.y), to: hub, k: a / 1.0)
                    .frame(width: region.maxX + 100, height: region.maxY + 100)
            }

            // Bunting: one flag per sound, lighting up in turn
            let y0 = region.maxY - region.height * 0.06
            let x0 = region.minX + region.width * 0.04, x1 = tower.minX - region.width * 0.03
            ForEach(0..<total, id: \.self) { i in
                let x = x0 + (x1 - x0) * (CGFloat(i) + 0.5) / CGFloat(total)
                let lit = i < ages.count
                let pop = lit && ages[i] < 0.5 ? 1 + 0.4 * CGFloat(sin(ages[i] / 0.5 * .pi)) : 1
                FlagShape()
                    .fill(lit ? Color(hex: ["F2545B", "F79A3E", "F6D33C", "7BC74D", "3FA7E8"][i % 5]) : Color.white.opacity(0.45))
                    .frame(width: region.height * 0.07, height: region.height * 0.08)
                    .scaleEffect(pop)
                    .position(x: x, y: y0 - region.height * 0.04 + sin(CGFloat(i) / CGFloat(max(1, total - 1)) * .pi) * region.height * 0.03)
            }

            if let f = finished, f < 2 {
                FarmSparkles(center: hub, radius: bladesD * 0.7, k: min(1, f / 1.6), count: 26)
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
        }
    }
}

private struct FlagShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

private struct WindStreaks: View {
    let from: CGPoint
    let to: CGPoint
    let k: Double
    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            for i in 0..<6 {
                let off = CGFloat(i - 3) * 16
                let p = CGFloat(min(1, k * 1.4 - Double(i) * 0.05))
                guard p > 0 else { continue }
                let head = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + off + (to.y - from.y) * p)
                let tail = CGPoint(x: head.x - 90, y: head.y)
                var path = Path()
                path.move(to: tail)
                path.addQuadCurve(to: head, control: CGPoint(x: (tail.x + head.x) / 2, y: head.y - 14 * sin(CGFloat(i))))
                ctx.stroke(path, with: .color(.white.opacity(0.75 * (1 - k))), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
        }
    }
}
