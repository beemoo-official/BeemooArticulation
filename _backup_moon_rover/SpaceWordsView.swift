import SwiftUI
import UIKit

// MARK: - Space word games (L levels 3–5)
// The word card sits on the left, like the R word games. Every word the child says (or the adult confirms / skips)
// moves the scene on the right one step:
//   feedAlien     – a hungry alien gets a space snack from its bowl, chomps it and grows a little
//   asteroidBlast – Beemoo's ship zaps the next asteroid in its way into sparkles
//   planetHop     – the astronaut kid hops to the next little planet, ending on the golden goal planet
// Word panel, listening meter, Skip, BEEMOO and narration are shared with the other word games (WordPracticeUI.swift).

struct SpaceWordsConfig: Codable, Sendable {
    let kind: String
    let backgroundAsset: String
    /// Background crop when it is wider/taller than the screen: 0.5 centered, 1 bottom-aligned
    let backgroundAnchorY: Double?
    let startButtonText: String?

    // feedAlien
    let alienAsset: String?
    let alienOpenAsset: String?
    let alienChewAsset: String?
    let alienAspect: Double?          // width / height
    let alienMouthX: Double?          // mouth position in the alien picture (fractions)
    let alienMouthY: Double?
    let bowlAsset: String?
    let bowlFrontAsset: String?       // the bowl's front rim only, drawn over the snacks
    let bowlAspect: Double?
    let snackAssets: [String]?

    // asteroidBlast
    let shipAsset: String?
    let shipAspect: Double?
    let shipMuzzleX: Double?          // laser tip in the ship picture (fractions)
    let shipMuzzleY: Double?
    let asteroidAssets: [String]?

    // planetHop
    let hopperAsset: String?
    let hopperAspect: Double?
    let planetAssets: [String]?
    let goalPlanetAsset: String?
}

// MARK: - Screen

struct SpaceWordsScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case intro, playing, complete }

    @State private var phase: Phase = .intro
    @State private var currentStimulusIndex = 0
    @State private var trialId = UUID()
    @State private var showActionButton = false
    @State private var wordRecognizer = WordRecognizer()
    @State private var awaitingWord = false

    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: any NarrationTrack = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var praise = PraisePlayer()
    @State private var music = BackgroundMusicPlayer()

    /// Steps the scene has completed, and when the current step started animating
    @State private var step = 0
    @State private var reactStart: Date?
    /// When the current step's target (e.g. the next asteroid) started coming in
    @State private var stepStartedAt: Date?
    @State private var finishedAt: Date?
    @State private var start = Date()

    private var config: SpaceWordsConfig? { screen.spaceWords }
    private var stimuli: [StimulusConfig] { screen.stimuli ?? [] }
    private var total: Int { max(stimuli.count, 1) }
    private var currentStimulus: StimulusConfig? {
        guard currentStimulusIndex < stimuli.count else { return nil }
        return stimuli[currentStimulusIndex]
    }
    private var beemooCentered: Bool { phase == .intro }

    /// How long one step's animation runs before the next word is shown
    private var reactDuration: Double {
        switch config?.kind {
        case "feedAlien": return 1.6
        case "asteroidBlast": return 1.3
        default: return 1.05
        }
    }

    var body: some View {
        GeometryReader { geo in
            let layout = WordPracticeLayout(size: geo.size, cardHugsLeft: true)
            let gap: CGFloat = layout.isCompact ? 12 : 20
            let region = CGRect(x: layout.cardMaxX + gap, y: 0,
                                width: max(1, geo.size.width - layout.cardMaxX - gap * 2), height: geo.size.height)
            ZStack {
                if let config {
                    TimelineView(.animation) { context in
                        sceneView(config: config, region: region, size: geo.size, now: context.date)
                    }
                    .allowsHitTesting(false)
                }

                beemooMascot(layout: layout)

                if let vm = bubbleVM {
                    if beemooCentered {
                        WordPracticeIntroBubble(vm: vm, layout: layout)
                    } else {
                        WordPracticeBubble(vm: vm, layout: layout)
                    }
                }

                if showActionButton {
                    Button { startPlaying() } label: {
                        Text(config?.startButtonText ?? "Let's go!")
                            .font(.baloo2(layout.isCompact ? 22 : 26))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, layout.isCompact ? 10 : 14)
                            .background(Capsule().fill(Color(hex: "1E9BE0")))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .position(x: layout.introBeemooCenter.x, y: layout.introButtonY)
                    .transition(.scale.combined(with: .opacity))
                }

                if phase == .playing, let stimulus = currentStimulus {
                    WordPracticePanel(
                        stimulus: stimulus,
                        layout: layout,
                        recognizer: wordRecognizer,
                        awaitingWord: awaitingWord,
                        onSpeaker: {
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
        }
        .background {
            if config?.kind == "asteroidBlast", let bg = config?.backgroundAsset {
                // Flying: the starfield scrolls past (mirrored tiles, so there is no seam)
                TimelineView(.animation(paused: reduceMotion)) { context in
                    ScrollingSpaceBackground(asset: bg, offset: travel(at: context.date))
                }
                .ignoresSafeArea()
            } else if let bg = config?.backgroundAsset {
                BeachMotionBackground(imageAsset: bg, motion: nil, anchorY: CGFloat(config?.backgroundAnchorY ?? 0.5))
                    .ignoresSafeArea()
            } else {
                Color(hex: "0B1033").ignoresSafeArea()
            }
        }
        .onAppear {
            start = Date()
            praise.configure(apiClient: apiClient)
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient)
            // Music off in the word games for now: it leaks from the speaker into the mic and Apple
            // transcribes it as words ("now now now"). Restore this line to bring it back.
            // music.start("music/silly_walks.m4a", apiClient: apiClient)
            startIntroNarration()
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            praise.stop()
            wordRecognizer.stop()
            music.stop()
        }
        .onChange(of: wordRecognizer.isListening) { _, _ in music.resumeIfNeeded() }
    }

    // MARK: - Scene dispatch

    @ViewBuilder
    private func sceneView(config: SpaceWordsConfig, region: CGRect, size: CGSize, now: Date) -> some View {
        // Progress of the step being animated (0...1), or nil when idle
        let k: Double? = reactStart.map { min(1, now.timeIntervalSince($0) / reactDuration) }
        let t = now.timeIntervalSince(start)
        switch config.kind {
        case "feedAlien":
            FeedAlienScene(config: config, region: region, step: step, k: k, t: t,
                           finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "asteroidBlast":
            AsteroidBlastScene(config: config, region: region, size: size, step: step, total: total, k: k, t: t,
                               sinceStep: stepStartedAt.map { now.timeIntervalSince($0) },
                               travel: travel(at: now),
                               finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        default:
            PlanetHopScene(config: config, region: region, step: step, total: total, k: k, t: t,
                           finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        }
    }

    /// How far the ship has flown (points), for the scrolling space layers: a slow cruise, a burst of speed
    /// after each asteroid is cleared, and a big boost as it blasts off at the end.
    private func travel(at now: Date) -> CGFloat {
        let t = now.timeIntervalSince(start)
        var d = 22 * t
        let perBlast = 160.0
        d += Double(step) * perBlast
        if let rs = reactStart {
            let k = min(1, now.timeIntervalSince(rs) / reactDuration)
            d += perBlast * smooth(seg(k, 0.25, 1))
        }
        if let f = finishedAt.map({ now.timeIntervalSince($0) }) {
            d += 900 * pow(f, 2)
        }
        return CGFloat(d)
    }

    // MARK: - BEEMOO

    private func beemooMascot(layout: WordPracticeLayout) -> some View {
        RemoteImage(filename: screen.mascotAsset ?? "mascot/BEEMOO_02_Flying_Hovering.png")
            .scaledToFit()
            .frame(width: beemooCentered ? layout.introBeemooSize : layout.beemooSize,
                   height: beemooCentered ? layout.introBeemooSize : layout.beemooSize)
            .position(beemooCentered ? layout.introBeemooCenter : layout.beemooCenter)
            .animation(.spring(duration: 0.6, bounce: 0.2), value: phase)
    }

    // MARK: - Word lifecycle
    // listen → word heard (or adult taps / Skip) → stop → the scene takes a step → next word → listen again

    private func listenForCurrentWord() {
        guard phase == .playing, let word = currentStimulus?.targetWord else { return }
        awaitingWord = true
        wordRecognizer.listen(for: word, alsoAccept: currentStimulus?.alsoAccept ?? []) { handleCorrect() }
    }

    private var isFinalStep: Bool { currentStimulusIndex + 1 >= stimuli.count }

    private func handleCorrect() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "correct")
        sfxPlayer.play("sfx/correct.mp3", from: apiClient)
        if !isFinalStep { praise.play() }
        react()
    }

    private func handleSkip() {
        guard awaitingWord, let stimulus = currentStimulus else { return }
        awaitingWord = false
        wordRecognizer.stop()
        logTrial(stimulus: stimulus, outcome: "skip")
        react()
    }

    private func react() {
        reactStart = Date()
        Task {
            try? await Task.sleep(for: .seconds(reactDuration))
            reactStart = nil
            step += 1
            let done = step >= total
            UIImpactFeedbackGenerator(style: done ? .medium : .soft).impactOccurred()
            if done {
                finishedAt = Date()
                sfxPlayer.play("sfx/popEffect.mp3", from: apiClient)
                finish()
            } else {
                stepStartedAt = Date()
                currentStimulusIndex += 1
                trialId = UUID()
                listenForCurrentWord()
            }
        }
    }

    private func finish() {
        phase = .complete
        let vm = NarratedBubbleVM(markerText: "You did it!", narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        bubbleVM = vm
        vm.startNarration()
        Task {
            try? await Task.sleep(for: .milliseconds(3200))   // let the finale play
            onAdvance()
        }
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
        let vm = NarratedBubbleVM(markerText: screen.text ?? "Say the words!", narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        bubbleVM = vm
        vm.startNarration()
        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            withAnimation(.spring(duration: 0.35)) { showActionButton = true }
        }
    }

    private func startPlaying() {
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .playing
            showActionButton = false
        }
        stepStartedAt = Date()
        let vm = NarratedBubbleVM(markerText: "Say the word!", narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        bubbleVM = vm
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

// MARK: - Shared helpers

private func smooth(_ x: Double) -> Double {
    let k = min(1, max(0, x))
    return k * k * (3 - 2 * k)
}

private func seg(_ k: Double, _ a: Double, _ b: Double) -> Double {
    min(1, max(0, (k - a) / (b - a)))
}

/// Deterministic 0..1 noise
private func noise(_ i: Int, _ salt: Int = 0) -> Double {
    let v = sin(Double(i * 127 + salt * 311) * 12.9898) * 43758.5453
    return v - floor(v)
}

private struct Sparkles: View {
    let center: CGPoint
    let radius: CGFloat
    let k: Double          // 0...1 burst progress
    let count: Int
    let colors: [Color]

    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            for i in 0..<count {
                let ang = Double(i) / Double(count) * 2 * .pi + noise(i) * 0.5
                let dist = radius * CGFloat(0.3 + 1.0 * (1 - pow(1 - k, 3))) * CGFloat(0.7 + 0.5 * noise(i, 3))
                let s = radius * 0.09 * CGFloat(1 - k) * CGFloat(0.6 + 0.8 * noise(i, 5))
                let c = CGPoint(x: center.x + cos(ang) * dist, y: center.y + sin(ang) * dist)
                var p = Path()
                for j in 0..<8 {
                    let a = Double(j) * .pi / 4 - .pi / 2
                    let rr = j % 2 == 0 ? s : s * 0.35
                    let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
                    if j == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                p.closeSubpath()
                ctx.fill(p, with: .color(colors[i % colors.count].opacity(1 - k)))
            }
        }
    }
}

// MARK: - Feed the Alien

private struct FeedAlienScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    private var snacks: [String] { config.snackAssets ?? [] }

    var body: some View {
        let alienH = region.height * 0.6
        let alienW = alienH * CGFloat(config.alienAspect ?? 0.84)
        let growth = 1 + 0.025 * CGFloat(step)
        let alienBottom = region.minY + region.height * 0.93
        let alienCX = region.maxX - alienW * 0.55
        let bowlW = min(region.width * 0.36, region.height * 0.45)
        let bowlH = bowlW / CGFloat(config.bowlAspect ?? 1.8)
        let bowlCX = region.minX + bowlW * 0.62
        let bowlBottom = region.minY + region.height * 0.95
        let bowlRect = CGRect(x: bowlCX - bowlW / 2, y: bowlBottom - bowlH, width: bowlW, height: bowlH)
        // Snacks rest in the bowl's opening
        let restY = bowlRect.minY + bowlH * 0.3
        let snackSize = bowlW * 0.34

        // Animation phases of the current step
        let kk = k ?? 0
        let opening = k != nil && kk < 0.5
        let chewing = k != nil && kk >= 0.5
        let fly = seg(kk, 0.12, 0.5)
        let chewK = seg(kk, 0.5, 1)
        let face = chewing ? (config.alienChewAsset ?? "") : opening ? (config.alienOpenAsset ?? "") : (config.alienAsset ?? "")

        // Alien motion: idle bob, a lean toward the snack, chewing wobble, celebration hops
        var bob = CGFloat(reduceMotion ? 0 : sin(t * 2.2) * 3)
        var squash: CGFloat = 1
        var tilt = 0.0
        if opening { tilt = -6 * smooth(seg(kk, 0, 0.2)) }
        if chewing {
            squash = 1 + 0.06 * CGFloat(sin(chewK * .pi * 6)) * CGFloat(1 - chewK)
            tilt = -6 * (1 - smooth(chewK * 3))
        }
        if let f = finished {
            let hop = abs(sin(f * 5))
            bob -= CGFloat(hop) * region.height * 0.06
            squash = 1 + 0.05 * CGFloat(cos(f * 10))
        }
        let scaleX = growth / sqrt(squash)
        let scaleY = growth * squash
        let mouth = CGPoint(x: alienCX - alienW / 2 + alienW * CGFloat(config.alienMouthX ?? 0.52),
                            y: alienBottom - alienH * growth + alienH * growth * CGFloat(config.alienMouthY ?? 0.42) + bob)

        return ZStack(alignment: .topLeading) {
            // Bowl, the snacks waiting in it, then its front rim over their bottoms
            RemoteImage(filename: config.bowlAsset ?? "")
                .scaledToFit()
                .frame(width: bowlRect.width, height: bowlRect.height)
                .position(x: bowlRect.midX, y: bowlRect.midY)

            ForEach(Array(waitingSnacks.enumerated()), id: \.offset) { idx, snackIndex in
                let n = waitingSnacks.count
                let spread = bowlW * 0.5
                let x = bowlCX + (n <= 1 ? 0 : (CGFloat(idx) / CGFloat(n - 1) - 0.5) * spread)
                let lift = idx == n - 1 ? CGFloat(0) : bowlH * 0.04 * CGFloat(idx % 2)
                RemoteImage(filename: snacks.isEmpty ? "" : snacks[snackIndex % snacks.count])
                    .scaledToFit()
                    .frame(width: snackSize * 0.8, height: snackSize * 0.8)
                    .rotationEffect(.degrees(Double(idx * 23 % 40) - 20))
                    .position(x: x, y: restY - lift)
            }

            RemoteImage(filename: config.bowlFrontAsset ?? "")
                .scaledToFit()
                .frame(width: bowlRect.width, height: bowlRect.height)
                .position(x: bowlRect.midX, y: bowlRect.midY)

            // Alien
            RemoteImage(filename: face)
                .scaledToFit()
                .frame(width: alienW, height: alienH)
                .scaleEffect(x: scaleX, y: scaleY, anchor: .bottom)
                .rotationEffect(.degrees(tilt), anchor: .bottom)
                .position(x: alienCX, y: alienBottom - alienH / 2 + bob)

            // The snack being fed: hops out of the bowl and arcs into the alien's open mouth
            if k != nil, fly < 1, !snacks.isEmpty {
                let from = CGPoint(x: bowlCX, y: restY)
                let p = smooth(fly)
                let x = from.x + (mouth.x - from.x) * CGFloat(p)
                let arc = region.height * 0.28 * CGFloat(sin(p * .pi))
                let y = from.y + (mouth.y - from.y) * CGFloat(p) - arc
                RemoteImage(filename: snacks[step % snacks.count])
                    .scaledToFit()
                    .frame(width: snackSize, height: snackSize)
                    .scaleEffect(1 - 0.55 * CGFloat(p))
                    .rotationEffect(.degrees(360 * p))
                    .position(x: x, y: y)
            }

            // Crumbs of delight while it chews
            if chewing {
                Sparkles(center: mouth, radius: alienW * 0.35, k: chewK, count: 10,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "9BE6FF")])
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }

            // Finale: hearts float up around the happy alien
            if let f = finished {
                ForEach(0..<6, id: \.self) { i in
                    let rise = CGFloat(min(1, f / 2.2))
                    let x = alienCX + (CGFloat(noise(i)) - 0.5) * alienW * 1.2
                    let y = alienBottom - alienH * growth * (0.6 + 0.7 * rise) - CGFloat(i) * 8
                    Image(systemName: "heart.fill")
                        .font(.system(size: alienW * 0.16))
                        .foregroundStyle(Color(hex: i % 2 == 0 ? "FF6FA8" : "FFB3D1"))
                        .opacity(Double(1 - rise) * min(1, f * 4))
                        .position(x: x, y: y)
                }
            }
        }
    }

    /// Snacks still in the bowl (at most 4 shown), the next one to be fed last so it sits in front
    private var waitingSnacks: [Int] {
        let flying = k != nil ? 1 : 0
        let first = step + flying
        let remaining = max(0, 10 - first)
        let shown = min(remaining, 4)
        return (0..<shown).reversed().map { first + $0 }
    }
}

// MARK: - Asteroid Blast

/// The space background, scrolling right to left. The picture is made to repeat seamlessly (its left and
/// right edges blend into each other), so copies are simply laid side by side. Each copy is snapped to whole
/// pixels and overlaps the next by one point, so no hairline ever shows where two copies meet.
/// The picture is decoded once and drawn twice per frame.
private struct ScrollingSpaceBackground: View {
    let asset: String
    let offset: CGFloat

    @Environment(APIClient.self) private var apiClient
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "0B1033")))
            guard let image, image.size.height > 0 else { return }
            let h = size.height
            let w = (h * image.size.width / image.size.height * displayScale).rounded() / displayScale
            guard w > 1 else { return }
            let resolved = ctx.resolve(Image(uiImage: image))
            let shift = offset.truncatingRemainder(dividingBy: w)
            var x = (-shift * displayScale).rounded() / displayScale
            while x < size.width {
                ctx.draw(resolved, in: CGRect(x: x, y: 0, width: w + 1, height: h))
                x += w
            }
        }
        .task(id: asset) { await load() }
    }

    private func load() async {
        if let cached = ImageCache.shared.image(for: asset) { image = cached; return }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500 * attempt)) }
            guard let (data, response) = try? await URLSession.shared.data(from: apiClient.mediaURL(for: asset)),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let img = UIImage(data: data) else { continue }
            ImageCache.shared.store(img, for: asset)
            image = img
            return
        }
    }
}

/// Beemoo's ship flies through space (the background scrolls past). One asteroid at a time tumbles in
/// from the right and hovers in front of the ship; each word zaps it into chunks and sparkles and the ship
/// speeds on. After the last one the ship blasts off out of the screen.
private struct AsteroidBlastScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let size: CGSize
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    /// Seconds since the current asteroid started coming in (nil before the game starts)
    let sinceStep: Double?
    let travel: CGFloat
    let finished: Double?
    let reduceMotion: Bool

    private var rocks: [String] { config.asteroidAssets ?? [] }
    private let arriveTime = 1.5

    // Ship: big, left of center, with room for its engine flame clear of the word card
    private var shipW: CGFloat { min(region.width * 0.46, region.height * 0.8) }
    private var shipH: CGFloat { shipW / CGFloat(config.shipAspect ?? 1.56) }
    private var rockSize: CGFloat { min(region.height * 0.42, region.width * 0.34) }
    /// Where the asteroid stops to hover
    private var hoverPoint: CGPoint {
        CGPoint(x: region.minX + region.width * 0.78, y: region.midY - region.height * 0.04)
    }

    var body: some View {
        let kk = k ?? 0
        let bob = CGFloat(reduceMotion ? 0 : sin(t * 1.8) * 5)
        let recoil = k != nil ? CGFloat(sin(seg(kk, 0, 0.2) * .pi)) * shipW * 0.03 : 0
        // Finale: a short wind-up, then the ship blasts off out of the right of the screen
        let fin = finished ?? 0
        let windUp = finished != nil ? CGFloat(sin(min(1, fin / 0.35) * .pi)) * shipW * 0.04 : 0
        let blast = finished != nil ? CGFloat(pow(max(0, fin - 0.35), 2)) * size.width * 1.6 : 0
        let shipPos = CGPoint(x: region.minX + shipW * 0.74 - recoil - windUp + blast,
                              y: region.midY + region.height * 0.06 + bob - blast * 0.08)
        let shipScale: CGFloat = 1
        let muzzle = CGPoint(x: shipPos.x - shipW / 2 + shipW * CGFloat(config.shipMuzzleX ?? 0.99),
                             y: shipPos.y - shipH / 2 + shipH * CGFloat(config.shipMuzzleY ?? 0.62))
        let rock = asteroidPosition()
        let hit = k != nil ? seg(kk, 0.18, 0.75) : 0

        return ZStack(alignment: .topLeading) {
            // Scenery: small dim asteroids drifting by far away (never targets)
            ForEach(0..<3, id: \.self) { i in
                let span = size.width + 200
                let x = size.width + 100 - ((travel * 1.6 + CGFloat(i) * span / 3).truncatingRemainder(dividingBy: span))
                let y = size.height * CGFloat(0.15 + 0.3 * noise(i, 8) + (i == 1 ? 0.5 : 0))
                if !rocks.isEmpty {
                    RemoteImage(filename: rocks[i % rocks.count])
                        .scaledToFit()
                        .frame(width: rockSize * 0.22, height: rockSize * 0.22)
                        .rotationEffect(.degrees(t * 12 + Double(i) * 80))
                        .opacity(0.5)
                        .position(x: x, y: y)
                }
            }

            // Near layer: passing stars and speed streaks, faster than the background
            Canvas { ctx, sz in
                drawSpaceDust(ctx: ctx, size: sz)
            }
            .frame(width: size.width, height: size.height)

            // The current asteroid: tumbles in, hovers, bursts when hit
            if let rock, !rocks.isEmpty, step < total, !(k != nil && hit > 0) {
                RemoteImage(filename: rocks[step % rocks.count])
                    .scaledToFit()
                    .frame(width: rockSize, height: rockSize)
                    .rotationEffect(.degrees(rockSpin))
                    .position(rock)
            }

            if k != nil, hit > 0, let rock, !rocks.isEmpty {
                ForEach(0..<8, id: \.self) { i in
                    let ang = Double(i) / 8 * 2 * .pi + noise(step, i)
                    let d = rockSize * CGFloat(0.12 + 1.0 * (1 - pow(1 - hit, 2)))
                    RemoteImage(filename: rocks[(step + i) % rocks.count])
                        .scaledToFit()
                        .frame(width: rockSize * 0.28, height: rockSize * 0.28)
                        .rotationEffect(.degrees(hit * 420 * (i % 2 == 0 ? 1 : -1)))
                        .opacity(1 - hit)
                        .position(x: rock.x + cos(ang) * d - CGFloat(hit) * rockSize * 0.4, y: rock.y + sin(ang) * d)
                }
                Sparkles(center: rock, radius: rockSize * 1.1, k: hit, count: 18,
                         colors: [Color(hex: "FFF2A8"), Color(hex: "9BE6FF"), Color(hex: "FF9ED2")])
                    .frame(width: size.width, height: size.height)
                Circle()
                    .fill(RadialGradient(colors: [.white, Color(hex: "9BE6FF").opacity(0.6), .clear],
                                         center: .center, startRadius: 0, endRadius: rockSize * 0.7))
                    .frame(width: rockSize * 1.4, height: rockSize * 1.4)
                    .opacity(1 - seg(kk, 0.18, 0.4))
                    .position(rock)
            }

            // Laser beam from the ship's nose to the asteroid
            if k != nil, kk < 0.3, let rock {
                let a = 1 - seg(kk, 0.15, 0.3)
                Canvas { ctx, _ in
                    var p = Path()
                    p.move(to: muzzle)
                    p.addLine(to: rock)
                    ctx.drawLayer { g in
                        g.addFilter(.blur(radius: 6))
                        g.stroke(p, with: .color(Color(hex: "FF4FD8").opacity(0.9 * a)), lineWidth: 14)
                    }
                    ctx.stroke(p, with: .color(Color(hex: "FFB3F0").opacity(a)), lineWidth: 6)
                    ctx.stroke(p, with: .color(.white.opacity(a)), lineWidth: 2.5)
                }
                .frame(width: size.width, height: size.height)
            }

            // Engine flame (behind the ship) and the ship
            Canvas { ctx, _ in
                let boost = 1 + (k != nil ? 0.8 * sin(seg(kk, 0.2, 1) * .pi) : 0) + (finished != nil ? 1.5 : 0)
                let engine = CGPoint(x: shipPos.x - shipW * shipScale * 0.46, y: shipPos.y + shipH * shipScale * 0.06)
                let flick = 1 + 0.15 * sin(t * 31) + 0.07 * sin(t * 53)
                let len = shipW * shipScale * 0.2 * CGFloat(flick * boost)
                let half = shipH * shipScale * 0.13
                var p = Path()
                p.move(to: CGPoint(x: engine.x, y: engine.y - half))
                p.addQuadCurve(to: CGPoint(x: engine.x - len, y: engine.y), control: CGPoint(x: engine.x - len * 0.5, y: engine.y - half * 1.1))
                p.addQuadCurve(to: CGPoint(x: engine.x, y: engine.y + half), control: CGPoint(x: engine.x - len * 0.5, y: engine.y + half * 1.1))
                p.closeSubpath()
                ctx.drawLayer { g in
                    g.addFilter(.blur(radius: 6))
                    g.fill(p, with: .color(Color(hex: "4FC3FF").opacity(0.8)))
                }
                ctx.fill(p, with: .color(Color(hex: "BDEBFF").opacity(0.95)))
            }
            .frame(width: size.width, height: size.height)

            RemoteImage(filename: config.shipAsset ?? "")
                .scaledToFit()
                .frame(width: shipW, height: shipH)
                .scaleEffect(shipScale)
                .position(shipPos)
        }
    }

    /// The current asteroid: flies in from off the right edge, then hovers with a gentle bob
    private func asteroidPosition() -> CGPoint? {
        guard let since = sinceStep, step < total, finished == nil else { return nil }
        let a = smooth(min(1, since / arriveTime))
        let ease = 1 - pow(1 - a, 2)
        let startX = size.width + rockSize
        let hover = hoverPoint
        let wob = reduceMotion ? 0 : CGFloat(sin(t * 1.2 + Double(step))) * region.height * 0.025
        return CGPoint(x: startX + (hover.x - startX) * CGFloat(ease),
                       y: hover.y - region.height * 0.12 * CGFloat(1 - ease) + wob)
    }

    private var rockSpin: Double {
        t * (14 + 10 * noise(step, 7)) + 360 * noise(step, 1)
    }

    /// Small stars and faint speed streaks rushing past, faster than the background (parallax)
    private func drawSpaceDust(ctx: GraphicsContext, size sz: CGSize) {
        let span = sz.width + 40
        for i in 0..<36 {
            let speed = 2.5 + 2.0 * noise(i, 2)
            let x = sz.width + 20 - (travel * CGFloat(speed) + CGFloat(noise(i, 3)) * span).truncatingRemainder(dividingBy: span)
            let y = CGFloat(noise(i, 4)) * sz.height
            let r = CGFloat(0.8 + 1.6 * noise(i, 5))
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                     with: .color(.white.opacity(0.45 + 0.4 * noise(i, 6))))
        }
        for i in 0..<10 {
            let speed = 6.0 + 3.0 * noise(i, 12)
            let x = sz.width + 60 - (travel * CGFloat(speed) + CGFloat(noise(i, 13)) * (span + 120)).truncatingRemainder(dividingBy: span + 120)
            let y = CGFloat(noise(i, 14)) * sz.height
            let len = CGFloat(30 + 50 * noise(i, 15))
            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + len, y: y))
            ctx.stroke(p, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }
}

// MARK: - Planet Hop

private struct PlanetHopScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    private var planets: [String] { config.planetAssets ?? [] }

    /// Planet i in "world" space: x spaced out to the right, y gently up and down
    private func planetCenter(_ i: Int) -> CGPoint {
        let spacing = region.width * 0.42
        let wave = CGFloat(i % 2 == 0 ? 0.08 : -0.08) + CGFloat(noise(i, 4) - 0.5) * 0.06
        return CGPoint(x: CGFloat(i) * spacing, y: region.midY + region.height * (0.12 + wave))
    }
    private func planetSize(_ i: Int) -> CGFloat {
        i == total ? region.height * 0.42 : region.height * (0.26 + 0.04 * CGFloat(noise(i, 9)))
    }

    var body: some View {
        let kk = k ?? 0
        let jumping = k != nil
        // Camera: the kid's planet sits a third of the way across; it eases forward during a hop
        let camStep = Double(step) + (jumping ? smooth(seg(kk, 0.1, 1)) : 0)
        let camX = region.minX + region.width * 0.28 - CGFloat(camStep) * region.width * 0.42
        let hopperH = region.height * 0.3
        let hopperW = hopperH * CGFloat(config.hopperAspect ?? 0.43)

        // Where the kid stands: on top of planet `step`, or flying to `step + 1`
        let from = top(of: step)
        let to = top(of: step + 1)
        let air = seg(kk, 0.15, 0.78)
        var pos = from
        var squashY: CGFloat = 1
        var spin = 0.0
        if jumping {
            if kk < 0.15 {
                squashY = 1 - 0.18 * CGFloat(sin(seg(kk, 0, 0.15) * .pi))
            } else if kk < 0.78 {
                let p = smooth(air)
                pos = CGPoint(x: from.x + (to.x - from.x) * CGFloat(p),
                              y: from.y + (to.y - from.y) * CGFloat(p) - region.height * 0.32 * CGFloat(sin(air * .pi)))
                squashY = 1.06
                spin = 12 * sin(air * .pi)
            } else {
                pos = to
                squashY = 1 - 0.16 * CGFloat(sin(seg(kk, 0.78, 1) * .pi))
            }
        }
        var cheer: CGFloat = 0
        if let f = finished {
            cheer = CGFloat(abs(sin(f * 5))) * region.height * 0.08
        }

        return ZStack(alignment: .topLeading) {
            ForEach(0...total, id: \.self) { i in
                let c = planetCenter(i)
                let s = planetSize(i)
                let x = camX + c.x
                if x > region.minX - s && x < region.maxX + s * 2 {
                    // the planet just landed on dips a little
                    let landed = jumping && i == step + 1 && kk > 0.78
                    let dip = landed ? CGFloat(sin(seg(kk, 0.78, 1) * .pi)) * s * 0.05 : 0
                    let float = CGFloat(reduceMotion ? 0 : sin(t * 1.3 + Double(i))) * 3
                    RemoteImage(filename: i == total ? (config.goalPlanetAsset ?? "") : (planets.isEmpty ? "" : planets[i % planets.count]))
                        .scaledToFit()
                        .frame(width: s, height: s)
                        .position(x: x, y: c.y + dip + float)
                        .opacity(x < region.minX - s * 0.2 ? 0.0 : 1)
                }
            }

            // Goal glow
            let goal = planetCenter(total)
            Circle()
                .fill(RadialGradient(colors: [Color(hex: "FFE680").opacity(0.45), .clear], center: .center,
                                     startRadius: 0, endRadius: planetSize(total) * 0.9))
                .frame(width: planetSize(total) * 1.8, height: planetSize(total) * 1.8)
                .position(x: camX + goal.x, y: goal.y)

            // The astronaut kid
            RemoteImage(filename: config.hopperAsset ?? "")
                .scaledToFit()
                .frame(width: hopperW, height: hopperH)
                .scaleEffect(x: 1 / sqrt(squashY), y: squashY, anchor: .bottom)
                .rotationEffect(.degrees(spin), anchor: .bottom)
                .position(x: camX + pos.x, y: pos.y - hopperH / 2 - cheer)

            if let f = finished {
                Sparkles(center: CGPoint(x: camX + goal.x, y: goal.y - planetSize(total) * 0.4),
                         radius: planetSize(total) * 1.2, k: min(1, f / 1.6), count: 18,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "9BE6FF")])
                    .frame(width: region.maxX + 300, height: region.maxY + 300)
            }
        }
    }

    /// Standing point on top of planet i (world x, screen y)
    private func top(of i: Int) -> CGPoint {
        let c = planetCenter(min(i, total))
        let s = planetSize(min(i, total))
        // Planets are round; the kid stands a bit into the top so the boots sit on the surface
        return CGPoint(x: c.x, y: c.y - s * 0.4)
    }
}
