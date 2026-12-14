import SwiftUI

// MARK: - Farm sound games (F level 1)
// The child says the target sound (the phoneme detector listens); every sound moves the farm scene one step:
//   paintFence  – the next bare fence board gets painted, brushed on from the bottom up
//   eggBasket   – the hen fluffs up and lays an egg, which rolls down a ramp into the basket (which fills up)
//   sunflower   – the sunflower grows and a new petal unfolds around its smiling face
//   windmill    – (not used now) a gust of wind spins the windmill, which grinds a sack of flour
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
    let bladesSize: Double?            // (old, unused) blade picture width as a fraction of the tower's width
    let sailAsset: String?             // ONE sail pointing straight up; the bottom-centre of the picture is the hub
    let sailAspect: Double?            // width / height
    let sailLength: Double?            // sail length as a fraction of the tower's height
    let hubCapAsset: String?
    let hubCapSize: Double?            // diameter as a fraction of the tower's width
    let doorPoint: [Double]?           // where the flour sacks come out (fractions of the tower picture)
    let sackAsset: String?
    let sackAspect: Double?

    // sunflower: one petal opens per sound around a smiling centre on a growing stem
    let stemAsset: String?
    let stemAspect: Double?
    let stemTop: [Double]?             // where the flower head sits on the stem picture (fractions)
    let centerAsset: String?
    let petalAsset: String?
    let petalAspect: Double?

    // eggBasket (hen on a hay bale, egg rolls down a ramp)
    let henSitAsset: String?
    let henSitAspect: Double?
    let nestAsset: String?
    let nestAspect: Double?
    let nestFrontAsset: String?
    let haybaleAsset: String?
    let haybaleAspect: Double?
    let rampAsset: String?
    let rampSurface: [Double]?         // the rolling surface on the ramp picture: top x, y, bottom x, y (fractions)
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
                    // Pinned to the screen's size and top-left corner: a sparkle burst can never resize the scene
                    // and re-centre everything (that was the jump when an egg landed / the last board was painted)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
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
        case "sunflower":
            SunflowerScene(config: config, region: region, ages: ages, total: total, t: t, finished: fin,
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

/// The hen sits in a straw nest on a hay bale (right). Each sound: she fluffs her feathers and wiggles, rises a
/// little to show a new egg under her and settles back down, while the egg hops over the nest's rim, rolls down a
/// wooden ramp (turning as it rolls) and drops into the basket (left), where the eggs pile up.
private struct EggBasketScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]
    let total: Int
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    // One egg's journey, in seconds after the sound
    private let showAt = 0.7, hopStart = 1.15, rollStart = 1.5, rollEnd = 2.3, landAt = 2.7

    var body: some View {
        let R = region
        let ground = R.maxY - R.height * 0.02

        // Basket (left) and hay bale with its nest and hen (right)
        let basketH = R.height * 0.27
        let basketW = basketH * CGFloat(config.basketAspect ?? 0.9)
        let basket = CGRect(x: R.minX + R.width * 0.03, y: ground - basketH, width: basketW, height: basketH)
        let baleH = R.height * 0.33
        let baleW = baleH * CGFloat(config.haybaleAspect ?? 1.6)
        let bale = CGRect(x: R.maxX - baleW - R.width * 0.02, y: ground - baleH, width: baleW, height: baleH)
        let nestW = baleW * 0.8
        let nestH = nestW / CGFloat(config.nestAspect ?? 2.0)
        let nest = CGRect(x: bale.midX - nestW / 2, y: bale.minY + baleH * 0.16 - nestH, width: nestW, height: nestH)
        let henH = R.height * 0.36
        let henW = henH * CGFloat(config.henSitAspect ?? 1.1)
        let henBottom = nest.minY + nestH * 0.62

        let eggH = basketH * 0.23
        let eggW = eggH * CGFloat(config.eggAspect ?? 0.78)
        let inNest = CGPoint(x: nest.midX - nestW * 0.06, y: nest.minY + nestH * 0.24)

        // The ramp runs from the bale's top-left corner down to just above the basket's right rim
        let P = CGPoint(x: bale.minX + baleW * 0.06, y: bale.minY + baleH * 0.12)
        var Q = CGPoint(x: basket.maxX - basketW * 0.1, y: basket.minY + basketH * 0.36)
        Q.y = max(Q.y, P.y + 12)
        let surf = config.rampSurface ?? [0.95, 0.12, 0.05, 0.82]   // top x,y and bottom x,y on the ramp picture
        let rampW = (P.x - Q.x) / CGFloat(surf[0] - surf[2])
        let rampH = (Q.y - P.y) / CGFloat(surf[3] - surf[1])
        let ramp = CGRect(x: Q.x - rampW * CGFloat(surf[2]), y: P.y - rampH * CGFloat(surf[1]), width: rampW, height: rampH)
        let along = CGPoint(x: Q.x - P.x, y: Q.y - P.y)
        let len = max(1, hypot(along.x, along.y))
        let up = CGPoint(x: along.y / len, y: -along.x / len)            // surface normal, pointing up
        let onRamp = { (p: CGFloat) -> CGPoint in
            CGPoint(x: P.x + along.x * p + up.x * eggW * 0.5, y: P.y + along.y * p + up.y * eggW * 0.5)
        }
        let rollTurns = Double(len / (eggW * 0.5)) * 180 / .pi        // degrees turned rolling the whole ramp

        func slot(_ j: Int) -> CGPoint {
            // rows of 4, 3, 3, each row nestled a little higher into the gaps below
            let rows = [4, 3, 3]
            var row = 0, col = j
            while row < rows.count - 1 && col >= rows[row] { col -= rows[row]; row += 1 }
            let n = rows[min(row, rows.count - 1)]
            let inside = config.basketInside ?? [0.2, 0.8, 0.6]
            let x0 = basket.minX + basketW * CGFloat(inside[0]), x1 = basket.minX + basketW * CGFloat(inside[1])
            let span = (x1 - x0) * CGFloat(n) / 4
            let x = (x0 + x1) / 2 - span / 2 + span * (CGFloat(col) + 0.5) / CGFloat(n)
            return CGPoint(x: x, y: basket.minY + basketH * CGFloat(inside[2]) - CGFloat(row) * eggH * 0.5)
        }

        // The hen reacts to the newest sound: fluff + wiggle, then rise to show the egg, then settle
        let a = ages.last ?? 99
        let wiggleK = reduceMotion ? 0 : max(0, 1 - a / 0.7)
        let wiggle = sin(a * 30) * 6 * wiggleK
        let fluff = 1 + 0.07 * sin(min(1, a / 0.7) * .pi)
        let lift = henH * 0.2 * CGFloat(fSmooth(fSeg(a, 0.5, 0.85)) - fSmooth(fSeg(a, 1.15, 1.5)))
        let cheer: Double = finished.map { f in reduceMotion ? 0 : sin(f * 9) * 5 * max(0, 1 - f / 2) } ?? 0

        return ZStack(alignment: .topLeading) {
            // Basket: back, eggs inside (and falling in), front rim
            RemoteImage(filename: config.basketAsset ?? "")
                .frame(width: basket.width, height: basket.height)
                .position(x: basket.midX, y: basket.midY)
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] >= rollEnd {
                    let e = ages[i]
                    let pos: CGPoint = {
                        if e >= landAt { return slot(i) }
                        let p = CGFloat(fSeg(e, rollEnd, landAt))
                        let from = onRamp(1), to = slot(i)
                        return CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p * p - eggH * 0.4 * sin(p * .pi))
                    }()
                    let settle = e >= landAt ? 1 - 0.14 * sin(min(1, (e - landAt) / 0.35) * .pi) : 1
                    let spin = e >= landAt ? fNoise(i, 2) * 30 - 15 : -90 - rollTurns - (e - rollEnd) * 400
                    RemoteImage(filename: config.eggAsset ?? "")
                        .frame(width: eggW, height: eggH)
                        .rotationEffect(.degrees(spin))
                        .scaleEffect(x: 2 - settle, y: settle, anchor: .bottom)
                        .position(pos)
                }
            }
            if let front = config.basketFrontAsset {
                RemoteImage(filename: front)
                    .frame(width: basket.width, height: basket.height)
                    .position(x: basket.midX, y: basket.midY)
            }

            // Hay bale and the ramp
            RemoteImage(filename: config.haybaleAsset ?? "")
                .frame(width: bale.width, height: bale.height)
                .position(x: bale.midX, y: bale.midY)
            RemoteImage(filename: config.rampAsset ?? "")
                .frame(width: ramp.width, height: ramp.height)
                .position(x: ramp.midX, y: ramp.midY)

            // Nest back, the new egg under the hen, the hen, the nest's front rim
            RemoteImage(filename: config.nestAsset ?? "")
                .frame(width: nest.width, height: nest.height)
                .position(x: nest.midX, y: nest.midY)
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] >= showAt, ages[i] < hopStart {
                    let pop = CGFloat(0.4 + 0.6 * fSmooth(fSeg(ages[i], showAt, showAt + 0.25)))
                    RemoteImage(filename: config.eggAsset ?? "")
                        .frame(width: eggW, height: eggH)
                        .scaleEffect(pop, anchor: .bottom)
                        .position(inNest)
                }
            }
            RemoteImage(filename: config.henSitAsset ?? "")
                .frame(width: henW, height: henH)
                .scaleEffect(fluff, anchor: .bottom)
                .rotationEffect(.degrees(wiggle + cheer), anchor: .bottom)
                .position(x: nest.midX + nestW * 0.04, y: henBottom - henH / 2 - lift)
            if let nf = config.nestFrontAsset {
                RemoteImage(filename: nf)
                    .frame(width: nest.width, height: nest.height)
                    .position(x: nest.midX, y: nest.midY)
            }

            // Feathers puffing off the hen while she fluffs
            if a < 0.9, !reduceMotion {
                FeatherPuff(center: CGPoint(x: nest.midX, y: henBottom - henH * 0.55), radius: henW * 0.6, k: a / 0.9)
            }

            // Eggs hopping out of the nest and rolling down the ramp
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] >= hopStart, ages[i] < rollEnd {
                    let e = ages[i]
                    let pos: CGPoint = {
                        if e < rollStart {
                            let p = CGFloat(fSmooth(fSeg(e, hopStart, rollStart)))
                            let to = onRamp(0)
                            return CGPoint(x: inNest.x + (to.x - inNest.x) * p,
                                           y: inNest.y + (to.y - inNest.y) * p - sin(p * .pi) * eggH * 1.3)
                        }
                        let p = CGFloat(fSeg(e, rollStart, rollEnd))
                        return onRamp(p * p)                                    // speeds up as it rolls
                    }()
                    let spin: Double = e < rollStart
                        ? -90 * fSmooth(fSeg(e, hopStart, rollStart))
                        : -90 - rollTurns * pow(fSeg(e, rollStart, rollEnd), 2)
                    RemoteImage(filename: config.eggAsset ?? "")
                        .frame(width: eggW, height: eggH)
                        .rotationEffect(.degrees(spin))
                        .position(pos)
                }
            }

            // A little sparkle as each egg lands, and a big one at the end
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] >= landAt, ages[i] < landAt + 0.6 {
                    FarmSparkles(center: slot(i), radius: eggH * 0.9, k: (ages[i] - landAt) / 0.6, count: 8)
                }
            }
            if let f = finished, f < 2 {
                FarmSparkles(center: CGPoint(x: basket.midX, y: basket.minY + basketH * 0.4), radius: basketW, k: min(1, f / 1.6), count: 26)
            }
        }
    }
}

/// A few soft feathers drifting off the hen as she fluffs up
private struct FeatherPuff: View {
    let center: CGPoint
    let radius: CGFloat
    let k: Double
    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            for i in 0..<7 {
                let ang = -Double.pi * (0.15 + 0.7 * fNoise(i, 5))
                let d = radius * CGFloat(0.5 + 0.6 * k) * CGFloat(0.7 + 0.4 * fNoise(i, 6))
                let c = CGPoint(x: center.x + cos(ang) * d, y: center.y + sin(ang) * d + CGFloat(k * k) * radius * 0.3)
                let w = radius * 0.12, h = radius * 0.05
                var f = ctx
                f.translateBy(x: c.x, y: c.y)
                f.rotate(by: .degrees(fNoise(i, 7) * 180 + k * 120))
                f.fill(Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)),
                       with: .color((i % 2 == 0 ? Color.white : Color(hex: "F3D9A4")).opacity(0.9 * (1 - k))))
            }
        }
    }
}

// MARK: - Make the Windmill Spin

/// A windmill beside BEEMOO. Each sound is a gust of wind: swirling air lines blow from BEEMOO across to the
/// sails, which pick up speed and then slowly coast down; the mill grinds a sack of flour that hops out of its
/// door onto a growing stack (10 sounds, 10 sacks: 4, 3, 2, 1). At the end the sails whirl and the stack sparkles.
/// The four sails are one sail picture drawn four times around the hub, so they always turn about the true centre.
private struct WindmillScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]
    let total: Int
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    // Each gust: speed rises quickly (rate r), then fades (rate d); one gust turns the sails ~2 full turns
    private let d = 1.3, r = 7.0
    private var gustPeak: Double { 720 / (1 / d - 1 / (d + r)) }
    private func turned(_ a: Double) -> Double { gustPeak * ((1 - exp(-d * a)) / d - (1 - exp(-(d + r) * a)) / (d + r)) }
    private func speed(_ a: Double) -> Double { gustPeak * (1 - exp(-r * a)) * exp(-d * a) }

    private let sackAt = 0.9, sackHop = 0.7

    var body: some View {
        let R = region
        let ground = R.maxY - R.height * 0.02
        let towerH = R.height * 0.86
        let towerW = towerH * CGFloat(config.towerAspect ?? 0.576)
        let tower = CGRect(x: R.minX + R.width * 0.36 - towerW / 2, y: ground - towerH, width: towerW, height: towerH)
        let hubF = config.hubPoint ?? [0.505, 0.276]
        let hub = CGPoint(x: tower.minX + towerW * CGFloat(hubF[0]), y: tower.minY + towerH * CGFloat(hubF[1]))
        let sailLen = towerH * CGFloat(config.sailLength ?? 0.42)
        let sailW = sailLen * CGFloat(config.sailAspect ?? 0.48)
        let capD = towerW * CGFloat(config.hubCapSize ?? 0.26)
        let door = CGPoint(x: tower.minX + towerW * CGFloat(config.doorPoint?[0] ?? 0.5),
                           y: tower.minY + towerH * CGFloat(config.doorPoint?[1] ?? 0.9))

        // Flour sacks stack to the right of the mill: 4, 3, 2, 1
        let spaceRight = R.maxX - tower.maxX - R.width * 0.02
        var sackH = R.height * 0.17
        var sackW = sackH * CGFloat(config.sackAspect ?? 0.85)
        if sackW * 4.1 > spaceRight { sackW = spaceRight / 4.1; sackH = sackW / CGFloat(config.sackAspect ?? 0.85) }
        let stackLeft = tower.maxX + R.width * 0.01 + (spaceRight - sackW * 4.1) / 2
        func slot(_ j: Int) -> CGPoint {
            let rows = [4, 3, 2, 1]
            var row = 0, col = j
            while row < rows.count - 1 && col >= rows[row] { col -= rows[row]; row += 1 }
            let x = stackLeft + sackW * 1.02 * (CGFloat(col) + 0.5 + CGFloat(row) * 0.5)
            return CGPoint(x: x, y: ground - sackH / 2 - CGFloat(row) * sackH * 0.74)
        }

        // Sail angle and speed: a slow idle turn plus every gust, plus a whirl at the end
        var angle = reduceMotion ? 0 : t * 8
        var spd = 0.0
        for a in ages { angle += turned(a); spd += speed(a) }
        if let f = finished { let ramp = min(1, f / 0.8); angle += 1000 * max(0, f - 0.4 * ramp); spd += 1000 * ramp }
        let blur = reduceMotion ? 0 : min(16, spd * 0.018)
        let creak = reduceMotion ? 0 : sin(t * 11) * 0.6 * min(1, spd / 900)
        let gust = ages.last.flatMap { $0 < 1.3 ? $0 / 1.3 : nil }

        return ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.towerAsset ?? "")
                .frame(width: tower.width, height: tower.height)
                .rotationEffect(.degrees(creak), anchor: .bottom)
                .position(x: tower.midX, y: tower.midY)

            // A faint trailing copy when the sails are fast reads as motion blur
            if blur > 3 {
                sails(angle: angle - blur, hub: hub, len: sailLen, w: sailW).opacity(0.3)
            }
            sails(angle: angle, hub: hub, len: sailLen, w: sailW)
            RemoteImage(filename: config.hubCapAsset ?? "")
                .frame(width: capD, height: capD)
                .rotationEffect(.degrees(angle))
                .position(hub)

            // Flour sacks: hop out of the door onto the stack
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] >= sackAt {
                    let p = CGFloat(fSeg(ages[i], sackAt, sackAt + sackHop))
                    let to = slot(i)
                    let pos = CGPoint(x: door.x + (to.x - door.x) * CGFloat(fSmooth(Double(p))),
                                      y: door.y + (to.y - door.y) * p - sin(p * .pi) * sackH * 0.9)
                    let landed = ages[i] - sackAt - sackHop
                    let squash = landed > 0 && landed < 0.3 ? 1 - 0.12 * sin(landed / 0.3 * .pi) : 1
                    RemoteImage(filename: config.sackAsset ?? "")
                        .frame(width: sackW, height: sackH)
                        .scaleEffect(x: 2 - squash, y: squash, anchor: .bottom)
                        .scaleEffect(0.45 + 0.55 * p)
                        .rotationEffect(.degrees(Double(1 - p) * -25 + (p >= 1 ? fNoise(i, 4) * 8 - 4 : 0)))
                        .position(pos)
                    if landed > 0 && landed < 0.5 {
                        FarmSparkles(center: CGPoint(x: to.x, y: to.y + sackH * 0.4), radius: sackW * 0.7, k: landed / 0.5, count: 7)
                    }
                }
            }

            // The gust: swirling air lines from BEEMOO across to the sails
            if let g = gust, !reduceMotion {
                WindStreaks(from: CGPoint(x: R.minX - R.width * 0.05, y: hub.y + sailLen * 0.15), to: hub, k: g)
            }

            if let f = finished, f < 2.2 {
                FarmSparkles(center: slot(Swift.min(total, 10) - 1), radius: sackW * 2.6, k: min(1, f / 1.8), count: 28)
            }
        }
    }

    private func sails(angle: Double, hub: CGPoint, len: CGFloat, w: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<4, id: \.self) { k in
                RemoteImage(filename: config.sailAsset ?? "")
                    .frame(width: w, height: len)
                    .rotationEffect(.degrees(angle + Double(k) * 90), anchor: .bottom)
                    .position(x: hub.x, y: hub.y - len / 2)
            }
        }
    }
}

/// Curly lines of wind travelling from `from` to `to`
private struct WindStreaks: View {
    let from: CGPoint
    let to: CGPoint
    let k: Double
    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            let dx = to.x - from.x, dy = to.y - from.y
            for i in 0..<5 {
                let delay = Double(i) * 0.07
                let p = CGFloat(min(1, max(0, (k - delay) / 0.75)))
                guard p > 0, p < 1 else { continue }
                let off = CGFloat(i - 2) * 22
                let len: CGFloat = 130
                var path = Path()
                for s in 0...24 {
                    let q = CGFloat(s) / 24
                    let along = p - (1 - q) * len / max(1, abs(dx))
                    let x = from.x + dx * along
                    let y = from.y + dy * along + off + sin((along * 9 + CGFloat(i)) * .pi) * 7
                    if s == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                // a little curl at the head of every other line
                if i % 2 == 0 {
                    let hx = from.x + dx * p, hy = from.y + dy * p + off
                    path.addArc(center: CGPoint(x: hx, y: hy - 8), radius: 8, startAngle: .degrees(90), endAngle: .degrees(-200), clockwise: true)
                }
                let fade = Double(min(1, p * 4) * min(1, (1 - p) * 3))
                ctx.stroke(path, with: .color(.white.opacity(0.85 * fade)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

// MARK: - Grow the Sunflower

/// A sunflower in its pot. Each sound unfolds one more petal around the smiling centre (the newest one swings
/// open into place), and the stem grows a little taller; at the end the flower sways happily in a burst of sparkles.
private struct SunflowerScene: View {
    let config: FarmSoundConfig
    let region: CGRect
    let ages: [Double]
    let total: Int
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        // petals so far, the newest still opening (fractional)
        let grown = ages.prefix(total).reduce(0.0) { $0 + fSmooth(fSeg($1, 0.1, 0.8)) }
        let growth = 0.82 + 0.18 * CGFloat(grown / Double(max(total, 1)))
        let stemH = region.height * 0.8 * growth
        let stemW = stemH * CGFloat(config.stemAspect ?? 0.58)
        let stem = CGRect(x: region.midX - stemW / 2, y: region.maxY - stemH, width: stemW, height: stemH)
        let topF = config.stemTop ?? [0.5, 0.03]
        let head = CGPoint(x: stem.minX + stemW * CGFloat(topF[0]), y: stem.minY + stemH * CGFloat(topF[1]))
        let centerD = region.height * 0.2
        let petalL = centerD * 0.95
        let petalW = petalL * CGFloat(config.petalAspect ?? 0.53)
        let newest = ages.last ?? 99
        let pulse = newest < 0.5 ? 0.08 * sin(newest / 0.5 * .pi) : 0
        let sway = finished.map { reduceMotion ? 0 : sin($0 * 5) * 6 } ?? (reduceMotion ? 0 : sin(t * 1.5) * 2)

        return ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.stemAsset ?? "")
                .frame(width: stem.width, height: stem.height)
                .position(x: stem.midX, y: stem.midY)
            ZStack {
                ForEach(0..<total, id: \.self) { i in
                    let p = min(1, max(0, grown - Double(i)))
                    RemoteImage(filename: config.petalAsset ?? "")
                        .frame(width: petalW, height: petalL)
                        .scaleEffect(CGFloat(p < 1 ? 0.2 + 0.8 * p + 0.15 * sin(p * .pi) : 1), anchor: .bottom)
                        .offset(y: -(centerD * 0.42 + petalL / 2))
                        .rotationEffect(.degrees(Double(i) / Double(total) * 360 + (p < 1 ? (1 - p) * -25 : 0)))
                        .opacity(p > 0 ? 1 : 0)
                }
                RemoteImage(filename: config.centerAsset ?? "")
                    .frame(width: centerD, height: centerD)
                    .scaleEffect(1 + pulse)
            }
            .rotationEffect(.degrees(sway))
            .position(head)

            // a little sparkle at the tip of each new petal
            ForEach(ages.indices, id: \.self) { i in
                if i < total, ages[i] > 0.5, ages[i] < 1.1 {
                    let ang = Double(i) / Double(total) * 2 * .pi - .pi / 2
                    let tip = CGPoint(x: head.x + cos(ang) * (centerD * 0.42 + petalL), y: head.y + sin(ang) * (centerD * 0.42 + petalL))
                    FarmSparkles(center: tip, radius: petalL * 0.5, k: (ages[i] - 0.5) / 0.6, count: 8)
                }
            }
            if let f = finished, f < 2 {
                FarmSparkles(center: head, radius: centerD * 2.2, k: min(1, f / 1.6), count: 26)
            }
        }
    }
}
