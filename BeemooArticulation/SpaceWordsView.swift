import SwiftUI
import UIKit

// MARK: - Space word games (L levels 3–5)
// The word card sits on the left, like the R word games. Every word the child says (or the adult confirms / skips)
// moves the scene on the right one step:
//   feedAlien     – a hungry alien gets a space snack from its bowl, chomps it and grows a little
//   asteroidBlast – Beemoo's ship zaps the next asteroid in its way into sparkles
//   moonRover     – the rover drives to the next snack; its claw crane grabs it and drops it into the basket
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

    // moonRover (also uses snackAssets)
    let roverAsset: String?
    let roverAspect: Double?          // width / height
    let roverWheelAsset: String?      // just the tyre ring, spun over each painted wheel
    let roverBasketFrontAsset: String? // the basket's front wall, drawn over the snacks inside it
    let craneArmAssets: [String]?     // crane arm segment cut in 3: left joint, stretchable middle, right joint
    let craneClawBodyAsset: String?   // claw without its fingers
    let craneFingerAssets: [String]?  // left and right finger, same canvas as the body, animated to pinch
    let snackGripAngles: [Double]?    // how far (degrees) the claw fingers close on each snack before touching it

    // harvestCarrots (farm)
    let carrotAsset: String?
    let carrotAspect: Double?
    let soilAsset: String?
    let soilAspect: Double?
    let soilTopY: Double?             // where the soil's surface is, fraction of the soil picture's height
    let crateAsset: String?
    let crateAspect: Double?
    let crateFrontAsset: String?
    let crateFrontRect: [Double]?     // x, y, w, h fractions of the crate picture
    let crateInside: [Double]?        // x0, x1 of the opening and the floor y (fractions)

    // buildScarecrow (farm): one full picture per dressing stage (stages.count == pieces.count + 1); each piece is
    // cut out of its stage picture and flies from the dress-up box (the crate) to its rect on the scarecrow
    let scarecrowStages: [String]?
    let scarecrowAspect: Double?
    let scarecrowPieces: [String]?
    let scarecrowIcons: [String]?         // compact icons for the board (same order as the pieces)
    let scarecrowPieceRects: [[Double]]?  // x, y, w, h fractions of the stage picture, one per piece

    // harvestField + feedAnimals (farm): the same crops, in the same order, are picked and then fed
    let harvestCrops: [FarmCrop]?
    let scarecrowAsset: String?           // the finished scarecrow, standing guard over the field
    let wagonAsset: String?
    let wagonAspect: Double?
    let wagonFrontAsset: String?
    let wagonInside: [Double]?            // x0, x1 of the wagon's box and the y crops rest at (fractions)
    let crowUpAsset: String?
    let crowDownAsset: String?
    let crowAspect: Double?
    let crowSteps: [Int]?                 // which words (0-based) a crow tries to steal the crop on
    let farmAnimals: [FarmAnimal]?

    // growSunflower (farm)
    let stemAsset: String?
    let stemAspect: Double?
    let stemTop: [Double]?            // where the flower head sits on the stem picture (fractions)
    let centerAsset: String?
    let petalAsset: String?
    let petalAspect: Double?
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
        case "harvestCarrots": return 1.9
        case "growSunflower": return 1.3
        case "buildScarecrow": return 1.7
        case "harvestField": return 2.0
        case "feedAnimals": return 2.2
        case "moonRover": return 4.0   // drive up, crane reaches down, grabs, swings over, drops it in the basket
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
        case "moonRover":
            MoonRoverScene(config: config, region: region, size: size, step: step, total: total, k: k, t: t,
                           finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "harvestCarrots":
            HarvestCarrotsScene(config: config, region: region, step: step, total: total, k: k, t: t,
                                finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "harvestField":
            HarvestFieldScene(config: config, region: region, step: step, total: total, k: k, t: t,
                              finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "feedAnimals":
            FeedAnimalsScene(config: config, region: region, step: step, total: total, k: k, t: t,
                             sinceStep: stepStartedAt.map { now.timeIntervalSince($0) } ?? t,
                             finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "buildScarecrow":
            ScarecrowScene(config: config, region: region, step: step, total: total, k: k, t: t,
                           finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        case "growSunflower":
            GrowSunflowerScene(config: config, region: region, step: step, total: total, k: k, t: t,
                               finished: finishedAt.map { now.timeIntervalSince($0) }, reduceMotion: reduceMotion)
        default:
            EmptyView()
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

// MARK: - Moon Rover

/// The astronaut kid drives the moon rover. Each word = drive up to the next snack, reach down with the claw crane,
/// grab it, swing it over the cockpit and drop it into the cargo basket, which fills up as the child goes. After the
/// last snack the rover drives off with a full basket. Everything is computed from time (no stored animation state).
///
/// The numbers below are measured from the art (`moon_rover_v2.png` and the crane pieces); if the art changes,
/// re-measure them.
private struct MoonRoverScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let size: CGSize
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    // MARK: Art measurements (fractions of the rover picture's width / height)

    private let wheels: [CGPoint] = [CGPoint(x: 0.2248, y: 0.8222), CGPoint(x: 0.5236, y: 0.8242), CGPoint(x: 0.8286, y: 0.8206)]
    private let wheelRingSize: CGFloat = 0.2801      // tyre-ring picture, fraction of rover width
    private let wheelRadius: CGFloat = 0.1376        // tyre radius, fraction of rover width
    private let rearWheelX: CGFloat = 0.2248, frontWheelX: CGFloat = 0.8286
    private let turret = CGPoint(x: 0.8754, y: 0.434)                     // crane base pivot
    private let basketFrontRect = CGRect(x: 0, y: 0.3354, width: 0.2818, height: 0.2754)
    private let basketCenterX: CGFloat = 0.1425
    private let basketFloorY: CGFloat = 0.447
    private let basketRimY: CGFloat = 0.320

    // Crane pieces (pixels in their own pictures)
    private let armH: CGFloat = 247, armJointY: CGFloat = 125
    private let armLeftW: CGFloat = 232, armLeftJoint: CGFloat = 122       // first joint
    private let armRightW: CGFloat = 235, armRightJoint: CGFloat = 110     // second joint
    private let armJointDiameter: CGFloat = 210
    private let clawSize = CGSize(width: 561, height: 598), clawJoint = CGPoint(x: 285, y: 100)
    private let clawJointDiameter: CGFloat = 190
    /// Where a held snack's centre sits between the fingers
    private let clawHold = CGPoint(x: 282.5, y: 470)
    /// The fingers turn on their bolts; the right finger is the mirror image of the left
    private let fingerPivotL = CGPoint(x: 195, y: 321), fingerPivotR = CGPoint(x: 370, y: 321)

    // MARK: Timeline of one step (fractions of the step animation)

    private let driveEnd = 0.36
    private let reachEnd = 0.48, grabAt = 0.51, gripEnd = 0.53, liftStart = 0.54, liftEnd = 0.62, overEnd = 0.71, dropEnd = 0.79
    private let releaseAt = 0.80, openEnd = 0.83, landAt = 0.87, backStart = 0.84, backMid = 0.92

    // MARK: Sizes

    private var snacks: [String] { config.snackAssets ?? [] }
    private var roverH: CGFloat { region.height * 0.42 }
    private var roverW: CGFloat { roverH * CGFloat(config.roverAspect ?? 1.248) }
    private var spacing: CGFloat { region.width * 0.35 }
    private var snackSize: CGFloat { roverW * 0.165 }   // fits inside the open claw
    private var basketSnack: CGFloat { roverW * 0.12 }
    private var armScale: CGFloat { roverW * 0.15 / armJointDiameter }    // arm picture px -> points
    private var armLength: CGFloat { roverW * 0.47 }                      // joint to joint
    private var clawScale: CGFloat { armJointDiameter * armScale / clawJointDiameter }
    /// The rover's centre on screen when parked
    private var homeX: CGFloat { region.minX + roverW * 0.5 }
    private var groundBase: CGFloat { region.maxY - region.height * 0.17 }

    // MARK: World

    private func stopX(_ i: Int) -> CGFloat { CGFloat(i) * spacing }
    /// Resting crane pose (shoulder, forearm angles in degrees, before the rover's tilt)
    private let restAngles = (-75.0, -15.0)
    /// How far in front of the turret the claw hangs when the crane is resting
    private var restReach: CGFloat {
        armLength * CGFloat(cos(restAngles.0 * .pi / 180) + cos(restAngles.1 * .pi / 180))
    }
    /// Snack i waits exactly under the resting claw when the rover parks at stop i + 1, so the claw only has to
    /// drop straight down onto it
    private func snackX(_ i: Int) -> CGFloat { stopX(i + 1) + roverW * (turret.x - 0.5) + restReach }

    private func groundY(_ wx: CGFloat) -> CGFloat {
        let u = Double(wx / max(region.height, 1))
        let h = 0.016 * sin(u * 2.3) + 0.010 * sin(u * 5.1 + 1.7) + 0.004 * sin(u * 12.0 + 0.4)
        return groundBase + region.height * CGFloat(h)
    }

    private func roverWX(_ kk: Double) -> CGFloat {
        stopX(step) + spacing * CGFloat(smooth(seg(kk, 0, driveEnd)))
    }

    var body: some View {
        let kk = k ?? 0
        let moving = k != nil
        let fin = finished ?? 0

        var rx = moving ? roverWX(kk) : stopX(step)
        let camWX = moving ? stopX(step) + spacing * CGFloat(smooth(seg(kk, 0.04, driveEnd + 0.06))) : stopX(step)
        if finished != nil { rx += CGFloat(pow(max(0, fin - 0.5), 2)) * size.width * 0.9 }
        let toScreen: (CGFloat) -> CGFloat = { wx in wx - camWX + homeX }
        let wheelSpin = Double(rx / max(roverW * wheelRadius, 1)) * 180 / .pi

        // Speed (for dust) and acceleration (for the slight braking lean)
        let dk = 0.01
        let v = moving ? (roverWX(min(1, kk + dk)) - roverWX(max(0, kk - dk))) / CGFloat(2 * dk) / spacing : 0
        let acc = moving ? (roverWX(min(1, kk + dk)) - 2 * roverWX(kk) + roverWX(max(0, kk - dk))) / CGFloat(dk * dk) / spacing : 0
        let finSpeed: CGFloat = finished != nil ? min(1, CGFloat(max(0, fin - 0.5)) * 1.5) : 0
        let speed = min(1, abs(v) / 2.8 + finSpeed)

        // No bouncing: the rover sits on the ground under its wheels and tilts with the slope, plus a slight
        // realistic lean when pulling away / braking
        let rearY = groundY(rx + roverW * (rearWheelX - 0.5))
        let frontY = groundY(rx + roverW * (frontWheelX - 0.5))
        let slope = Double(atan2(frontY - rearY, roverW * (frontWheelX - rearWheelX))) * 180 / .pi
        let pitch = reduceMotion ? 0 : max(-2.5, min(2.5, -Double(acc) * 0.09))
        let bottom = CGPoint(x: toScreen(rx), y: (rearY + frontY) / 2 + roverH * 0.01)
        let tilt = slope + pitch
        let tr = tilt * .pi / 180

        // Rover picture point (fractions) -> screen, following the tilt; and back
        func roverPoint(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
            let lx = (fx - 0.5) * roverW, ly = (fy - 1) * roverH
            return CGPoint(x: bottom.x + lx * CGFloat(cos(tr)) - ly * CGFloat(sin(tr)),
                           y: bottom.y + lx * CGFloat(sin(tr)) + ly * CGFloat(cos(tr)))
        }
        func toLocal(_ p: CGPoint) -> CGPoint {   // screen -> points inside the rover frame (top-left origin)
            let dx = p.x - bottom.x, dy = p.y - bottom.y
            let lx = dx * CGFloat(cos(tr)) + dy * CGFloat(sin(tr)), ly = -dx * CGFloat(sin(tr)) + dy * CGFloat(cos(tr))
            return CGPoint(x: lx + roverW / 2, y: ly + roverH)
        }

        // MARK: Crane pose
        let base = roverPoint(turret.x, turret.y)
        let L = armLength
        let c = clawScale
        func ik(_ target: CGPoint) -> (Double, Double) {   // elbow-up two-joint solve, angles in degrees
            let dx = Double(target.x - base.x), dy = Double(target.y - base.y)
            let d = min(max(hypot(dx, dy), Double(L) * 0.2), Double(L) * 1.998)
            let a = atan2(dy, dx), al = acos(min(1, d / (2 * Double(L))))
            var best: (Double, Double, Double)? = nil
            for t1 in [a - al, a + al] {
                let ex = Double(base.x) + Double(L) * cos(t1), ey = Double(base.y) + Double(L) * sin(t1)
                let t2 = atan2(dy + Double(base.y) - ey, dx + Double(base.x) - ex)
                if best == nil || ey < best!.0 { best = (ey, t1, t2) }
            }
            return (best!.1 * 180 / .pi, best!.2 * 180 / .pi)
        }
        let rest = (restAngles.0 + tilt, restAngles.1 + tilt)
        let over = (-105.0 + tilt, -135.0 + tilt)
        let groundSnack = CGPoint(x: toScreen(snackX(step)), y: groundY(snackX(step)) - snackSize / 2)
        func wristOf(_ p: (Double, Double)) -> CGPoint {
            CGPoint(x: base.x + L * CGFloat(cos(p.0 * .pi / 180) + cos(p.1 * .pi / 180)),
                    y: base.y + L * CGFloat(sin(p.0 * .pi / 180) + sin(p.1 * .pi / 180)))
        }
        func lerpPoint(_ a: CGPoint, _ b: CGPoint, _ p: Double) -> CGPoint {
            let q = CGFloat(smooth(p)); return CGPoint(x: a.x + (b.x - a.x) * q, y: a.y + (b.y - a.y) * q)
        }
        let restWrist = wristOf(rest)
        // Grab: the open claw's fingers around the snack, straight below where it hangs at rest
        let holdOffset = CGPoint(x: (clawHold.x - clawJoint.x) * c, y: (clawHold.y - clawJoint.y) * c)
        let grabWrist = CGPoint(x: groundSnack.x - holdOffset.x, y: groundSnack.y - holdOffset.y)
        let grab = ik(grabWrist)
        // Back up to resting height, straight above the snack
        let raisedWrist = CGPoint(x: grabWrist.x, y: restWrist.y)
        let raised = ik(raisedWrist)
        let dropPoint = roverPoint(basketCenterX, basketRimY)
        let drop = ik(CGPoint(x: dropPoint.x - holdOffset.x, y: dropPoint.y - snackSize * 0.65 - holdOffset.y))

        var pose = rest
        if moving && step < total {
            if kk < driveEnd { pose = rest }
            // straight down onto the snack (the wrist moves on a vertical line; the joints follow)
            else if kk < reachEnd { pose = ik(lerpPoint(restWrist, grabWrist, seg(kk, driveEnd, reachEnd))) }
            else if kk < liftStart { pose = grab }
            // straight back up with it
            else if kk < liftEnd { pose = ik(lerpPoint(grabWrist, raisedWrist, seg(kk, liftStart, liftEnd))) }
            // then swing over the cockpit
            else if kk < overEnd { pose = blend(raised, over, seg(kk, liftEnd, overEnd)) }
            else if kk < dropEnd { pose = blend(over, drop, seg(kk, overEnd, dropEnd)) }
            else if kk < backStart { pose = drop }
            else if kk < backMid { pose = blend(drop, over, seg(kk, backStart, backMid)) }
            else { pose = blend(over, rest, seg(kk, backMid, 1)) }
        }
        let elbow = CGPoint(x: base.x + L * CGFloat(cos(pose.0 * .pi / 180)), y: base.y + L * CGFloat(sin(pose.0 * .pi / 180)))
        let wrist = CGPoint(x: elbow.x + L * CGFloat(cos(pose.1 * .pi / 180)), y: elbow.y + L * CGFloat(sin(pose.1 * .pi / 180)))
        let holding = moving && kk >= grabAt && kk < releaseAt && step < total
        let held = CGPoint(x: wrist.x + holdOffset.x, y: wrist.y + holdOffset.y)
        // Fingers: close onto the snack until they touch its edge, hold, then open to let it drop
        var fingerAngle = 0.0
        if moving && step < total && kk >= reachEnd {
            let grip = gripAngle(snackIndex: step)
            fingerAngle = kk < releaseAt ? grip * smooth(seg(kk, reachEnd, gripEnd)) : grip * (1 - smooth(seg(kk, releaseAt, openEnd)))
        }

        // MARK: Basket
        let landed = moving && kk >= landAt && step < total
        let inBasket = min(total, step + (landed ? 1 : 0))
        func slot(_ j: Int) -> CGPoint {      // where snack j rests in the basket (points inside the rover frame)
            let col = CGFloat(j % 3) - 1, layer = CGFloat(j / 3)
            return CGPoint(x: roverW * (basketCenterX + col * 0.055),
                           y: roverH * basketFloorY - roverW * (0.06 + layer * 0.05))
        }
        // The snack falling from the claw into the basket (points inside the rover frame)
        var falling: CGPoint? = nil
        if moving && step < total && kk >= releaseAt && kk < landAt {
            let p = CGFloat(pow(seg(kk, releaseAt, landAt), 2))   // gravity: speeds up as it falls
            let from = toLocal(held), to = slot(step)
            falling = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p)
        }
        let fallScale: CGFloat = falling == nil ? 1 : 1 - (1 - basketSnack / snackSize) * CGFloat(seg(kk, releaseAt, landAt))

        return ZStack(alignment: .topLeading) {
            MoonGround(size: size, camWX: camWX, homeX: homeX, region: region, groundY: groundY)
                .allowsHitTesting(false)

            // Snacks waiting on the ground (always present, shown or hidden, so pictures never reload mid-game)
            ForEach(0..<total, id: \.self) { i in
                let onGround = i > step || (i == step && !(moving && kk >= grabAt))
                let x = toScreen(snackX(i))
                let gy = groundY(snackX(i))
                let bob = reduceMotion ? 0 : CGFloat(sin(t * 3 + Double(i))) * snackSize * 0.04
                let show = onGround && x < size.width + snackSize && !snacks.isEmpty
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: "FFE680").opacity(0.55), .clear], center: .center,
                                             startRadius: 0, endRadius: snackSize * 0.9))
                        .frame(width: snackSize * 1.8, height: snackSize * 1.8)
                    RemoteImage(filename: snacks.isEmpty ? "" : snacks[i % snacks.count])
                        .scaledToFit()
                        .frame(width: snackSize, height: snackSize)
                }
                .position(x: x, y: gy - snackSize * 0.5 + bob)
                .opacity(show ? 1 : 0)
            }

            if moving || finished != nil {
                RoverDust(speed: speed, t: t, seedStep: step, reduceMotion: reduceMotion,
                          rear: roverPoint(rearWheelX, 0.97), front: roverPoint(frontWheelX, 0.97), size: roverH)
            }

            Ellipse().fill(.black.opacity(0.28))
                .frame(width: roverW * 0.85, height: roverH * 0.07)
                .position(x: bottom.x, y: (rearY + frontY) / 2 + roverH * 0.015)

            // Rover: picture, spinning tyres, snacks in the basket, then the basket's front wall over them
            ZStack(alignment: .topLeading) {
                RemoteImage(filename: config.roverAsset ?? "")
                    .frame(width: roverW, height: roverH)
                if let wheel = config.roverWheelAsset {
                    ForEach(0..<wheels.count, id: \.self) { i in
                        RemoteImage(filename: wheel)
                            .frame(width: roverW * wheelRingSize, height: roverW * wheelRingSize)
                            .rotationEffect(.degrees(wheelSpin))
                            .position(x: roverW * wheels[i].x, y: roverH * wheels[i].y)
                    }
                }
                ForEach(0..<total, id: \.self) { j in
                    RemoteImage(filename: snacks.isEmpty ? "" : snacks[j % snacks.count])
                        .scaledToFit()
                        .frame(width: basketSnack, height: basketSnack)
                        .rotationEffect(.degrees(noise(j, 5) * 40 - 20))
                        .position(slot(j))
                        .opacity(j < inBasket ? 1 : 0)
                }
                RemoteImage(filename: step < total && !snacks.isEmpty ? snacks[step % snacks.count] : (snacks.first ?? ""))
                    .scaledToFit()
                    .frame(width: snackSize * fallScale, height: snackSize * fallScale)
                    .position(falling ?? .zero)
                    .opacity(falling == nil ? 0 : 1)
                if let front = config.roverBasketFrontAsset {
                    RemoteImage(filename: front)
                        .frame(width: roverW * basketFrontRect.width, height: roverH * basketFrontRect.height)
                        .position(x: roverW * basketFrontRect.midX, y: roverH * basketFrontRect.midY)
                }
            }
            .frame(width: roverW, height: roverH, alignment: .topLeading)
            .rotationEffect(.degrees(tilt), anchor: .bottom)
            .position(x: bottom.x, y: bottom.y - roverH / 2)

            // Claw crane on the front turret
            if let arm = config.craneArmAssets, arm.count == 3 {
                CraneSegment(assets: arm, from: base, angle: pose.0, length: L, scale: armScale)
                CraneSegment(assets: arm, from: elbow, angle: pose.1, length: L, scale: armScale)
            }
            // The snack being carried sits behind the claw so the fingers wrap around it
            RemoteImage(filename: step < total && !snacks.isEmpty ? snacks[step % snacks.count] : (snacks.first ?? ""))
                .scaledToFit()
                .frame(width: snackSize, height: snackSize)
                .position(held)
                .opacity(holding ? 1 : 0)
            if let body = config.craneClawBodyAsset, let fingers = config.craneFingerAssets, fingers.count == 2 {
                let clawCenter = CGPoint(x: wrist.x + (clawSize.width / 2 - clawJoint.x) * c,
                                         y: wrist.y + (clawSize.height / 2 - clawJoint.y) * c)
                RemoteImage(filename: fingers[0])
                    .frame(width: clawSize.width * c, height: clawSize.height * c)
                    .rotationEffect(.degrees(-fingerAngle),
                                    anchor: UnitPoint(x: fingerPivotL.x / clawSize.width, y: fingerPivotL.y / clawSize.height))
                    .position(clawCenter)
                RemoteImage(filename: fingers[1])
                    .frame(width: clawSize.width * c, height: clawSize.height * c)
                    .rotationEffect(.degrees(fingerAngle),
                                    anchor: UnitPoint(x: fingerPivotR.x / clawSize.width, y: fingerPivotR.y / clawSize.height))
                    .position(clawCenter)
                RemoteImage(filename: body)
                    .frame(width: clawSize.width * c, height: clawSize.height * c)
                    .position(clawCenter)
            }

            // Sparkles when a snack lands in the basket, and a big burst at the end
            if moving, kk > landAt {
                Sparkles(center: roverPoint(basketCenterX, basketRimY), radius: roverH * 0.35, k: seg(kk, landAt, 0.98),
                         count: 10, colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "9BE6FF")])
                    .frame(width: size.width, height: size.height)
            }
            if let f = finished, f < 1.6 {
                Sparkles(center: roverPoint(0.45, 0.3), radius: roverH * 1.1, k: min(1, f / 1.4), count: 20,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "9BE6FF")])
                    .frame(width: size.width, height: size.height)
            }
        }
    }

    /// How far (degrees) the fingers turn before they touch snack i. Measured from the art (each snack's real
    /// outline against the fingers, at this snack-to-claw size), so the claw pinches it exactly.
    private func gripAngle(snackIndex i: Int) -> Double {
        let angles = config.snackGripAngles ?? []
        return angles.isEmpty ? 18 : angles[i % angles.count]
    }

    /// Blend two joint poses, each angle along its shortest way round
    private func blend(_ a: (Double, Double), _ b: (Double, Double), _ p: Double) -> (Double, Double) {
        let q = smooth(p)
        func lerpAngle(_ x: Double, _ y: Double) -> Double {
            var d = (y - x).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 } else if d < -180 { d += 360 }
            return x + d * q
        }
        return (lerpAngle(a.0, b.0), lerpAngle(a.1, b.1))
    }
}

/// One crane arm segment: the arm picture is cut into a left joint, a plain middle and a right joint, so the middle
/// can stretch to any length without squashing the round joints. Rotates around its first joint.
private struct CraneSegment: View {
    let assets: [String]      // left, middle, right
    let from: CGPoint         // first joint, on screen
    let angle: Double         // degrees
    let length: CGFloat       // joint to joint, points
    let scale: CGFloat        // arm picture px -> points

    var body: some View {
        let lpx = length / scale
        let w = (122 + lpx + 125) * scale, h = 247 * scale
        ZStack(alignment: .topLeading) {
            RemoteImage(filename: assets[1])
                .frame(width: max(1, (lpx - 220 + 4) * scale), height: h)
                .offset(x: (122 + 110 - 2) * scale)
            RemoteImage(filename: assets[0])
                .frame(width: 232 * scale, height: h)
            RemoteImage(filename: assets[2])
                .frame(width: 235 * scale, height: h)
                .offset(x: (122 + lpx - 110) * scale)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 122 * scale / w, y: 125.0 / 247.0))
        .position(x: from.x + w / 2 - 122 * scale, y: from.y + h / 2 - 125 * scale)
    }
}

/// The moon's surface: a grey rolling ground with craters and pebbles, plus a darker range of far hills that
/// moves slower (parallax). Drawn a little past every edge so it also fills the space under the word card.
private struct MoonGround: View {
    let size: CGSize
    let camWX: CGFloat
    let homeX: CGFloat
    let region: CGRect
    let groundY: (CGFloat) -> CGFloat

    var body: some View {
        let pad: CGFloat = 80
        Canvas { ctx, sz in
            ctx.translateBy(x: pad, y: pad)
            let left: CGFloat = -pad, right = size.width + pad, bottomY = size.height + pad
            let wx: (CGFloat) -> CGFloat = { x in x + camWX - homeX }

            // Far hills (move at 35% speed)
            var hills = Path()
            hills.move(to: CGPoint(x: left, y: bottomY))
            var x = left
            while x <= right {
                let u = Double((x + camWX * 0.35) / max(region.height, 1))
                let y = groundY(0) - region.height * CGFloat(0.13 + 0.05 * sin(u * 1.7) + 0.025 * sin(u * 4.3 + 2))
                hills.addLine(to: CGPoint(x: x, y: y))
                x += 10
            }
            hills.addLine(to: CGPoint(x: right, y: bottomY))
            hills.closeSubpath()
            ctx.fill(hills, with: .linearGradient(Gradient(colors: [Color(hex: "7D7F96"), Color(hex: "55576E")]),
                                                  startPoint: CGPoint(x: 0, y: groundY(0) - region.height * 0.2),
                                                  endPoint: CGPoint(x: 0, y: groundY(0))))

            // Main ground
            var ground = Path()
            ground.move(to: CGPoint(x: left, y: bottomY))
            x = left
            while x <= right {
                ground.addLine(to: CGPoint(x: x, y: groundY(wx(x))))
                x += 6
            }
            ground.addLine(to: CGPoint(x: right, y: bottomY))
            ground.closeSubpath()
            ctx.fill(ground, with: .linearGradient(Gradient(colors: [Color(hex: "C9CAD6"), Color(hex: "8E90A3")]),
                                                   startPoint: CGPoint(x: 0, y: groundY(0) - 10),
                                                   endPoint: CGPoint(x: 0, y: bottomY)))

            // Bright rim along the top edge
            var rim = Path()
            x = left
            rim.move(to: CGPoint(x: x, y: groundY(wx(x))))
            while x <= right { x += 6; rim.addLine(to: CGPoint(x: x, y: groundY(wx(x)))) }
            ctx.stroke(rim, with: .color(.white.opacity(0.45)), lineWidth: 2)

            // Craters and pebbles, placed in world cells so they scroll with the ground
            let cell: CGFloat = max(region.height * 0.5, 60)
            let first = Int(floor(wx(left) / cell)) - 1, last = Int(ceil(wx(right) / cell)) + 1
            for c in first...last {
                let cx = (CGFloat(c) + CGFloat(noise(c, 21))) * cell - camWX + homeX
                let depth = CGFloat(0.06 + noise(c, 22) * 0.6) * (size.height - groundY(0) + pad)
                let cy = groundY(wx(cx)) + depth
                let w = cell * CGFloat(0.25 + noise(c, 23) * 0.35) * (0.6 + depth / max(size.height, 1))
                let h = w * 0.28
                let rect = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
                ctx.fill(Path(ellipseIn: rect), with: .color(Color(hex: "6F7187").opacity(0.55)))
                ctx.fill(Path(ellipseIn: rect.insetBy(dx: w * 0.08, dy: h * 0.2).offsetBy(dx: w * 0.03, dy: h * 0.12)),
                         with: .color(Color(hex: "A9AABB").opacity(0.7)))
                // a pebble or two
                let px = cx + CGFloat(noise(c, 24) - 0.5) * cell * 0.8
                let pr = cell * CGFloat(0.02 + noise(c, 25) * 0.03)
                let py = groundY(wx(px)) + CGFloat(noise(c, 26)) * (size.height - groundY(0)) * 0.7 + pr
                ctx.fill(Path(ellipseIn: CGRect(x: px - pr, y: py - pr * 0.7, width: pr * 2, height: pr * 1.4)),
                         with: .color(Color(hex: "75778C")))
            }
        }
        .frame(width: size.width + pad * 2, height: size.height + pad * 2)
        .position(x: size.width / 2, y: size.height / 2)
    }
}

/// Puffs of moon dust behind the wheels. Each puff is born on a fixed rhythm, drifts back and up, grows and fades.
private struct RoverDust: View {
    let speed: CGFloat
    let t: Double
    let seedStep: Int
    let reduceMotion: Bool
    let rear: CGPoint
    let front: CGPoint
    let size: CGFloat

    var body: some View {
        Canvas { ctx, _ in
            guard speed > 0.05, !reduceMotion else { return }
            let life = 0.6
            for wheel in [rear, front] {
                for j in 0..<8 {
                    let age = (t + Double(j) * life / 8).truncatingRemainder(dividingBy: life) / life   // 0...1
                    let jitter = noise(j + seedStep * 8, wheel == rear ? 31 : 32)
                    let x = wheel.x - CGFloat(age) * size * 0.9 * speed - size * 0.05
                    let y = wheel.y - CGFloat(age) * size * (0.25 + 0.2 * CGFloat(jitter))
                    let r = size * (0.04 + 0.12 * CGFloat(age))
                    let a = (1 - age) * 0.45 * Double(speed)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(Color(hex: "D9DAE4").opacity(a)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Harvest the Carrots

/// A row of carrots planted in soil (only their leafy tops show). Each word: the next carrot wobbles, pops out
/// of the ground with a puff of dirt, and arcs into the crate, where the carrots pile up.
private struct HarvestCarrotsScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        let kk = k ?? 0
        let carrotAspect = CGFloat(config.carrotAspect ?? 0.5)
        let soilAspect = CGFloat(config.soilAspect ?? 3)
        // Crate bottom-right, soil row across the rest
        let crateH = region.height * 0.34
        let crateW = crateH * CGFloat(config.crateAspect ?? 1.2)
        let crate = CGRect(x: region.maxX - crateW, y: region.maxY - crateH - region.height * 0.04, width: crateW, height: crateH)
        let soilW = region.width - crateW * 0.95
        let soilH = min(soilW / soilAspect, region.height * 0.3)
        let soil = CGRect(x: region.minX, y: region.maxY - soilH - region.height * 0.02, width: soilW, height: soilH)
        let surfaceY = soil.minY + soil.height * CGFloat(config.soilTopY ?? 0.3)
        let carrotH = min(region.height * 0.36, soilW / CGFloat(total) / carrotAspect * 1.25)
        let carrotW = carrotH * carrotAspect
        let showing = carrotH * 0.32           // how much of a planted carrot shows (its leaves)
        func plantX(_ i: Int) -> CGFloat { soil.minX + soil.width * (CGFloat(i) + 0.5) / CGFloat(total) }
        // pile slots inside the crate
        let inside = config.crateInside ?? [0.15, 0.85, 0.55]
        func slot(_ j: Int) -> CGPoint {
            let perRow = 4, col = j % perRow, row = j / perRow
            let x0 = crate.minX + crate.width * CGFloat(inside[0]), x1 = crate.minX + crate.width * CGFloat(inside[1])
            let x = x0 + (x1 - x0) * (CGFloat(col) + 0.5 + (row % 2 == 0 ? 0 : 0.35)) / CGFloat(perRow)
            let y = crate.minY + crate.height * CGFloat(inside[2]) - CGFloat(row) * carrotH * 0.16
            return CGPoint(x: x, y: y)
        }
        let picked = step + ((k != nil && kk >= 0.85 && step < total) ? 1 : 0)

        return ZStack(alignment: .topLeading) {
            // Planted carrots (behind the soil, so only their tops show), the next one wiggles
            ForEach(0..<total, id: \.self) { i in
                let isNext = i == step && k == nil && finished == nil
                let wig = isNext && !reduceMotion ? sin(t * 9) * 6 : 0
                RemoteImage(filename: config.carrotAsset ?? "")
                    .scaledToFit()
                    .frame(width: carrotW, height: carrotH)
                    .rotationEffect(.degrees(wig), anchor: .bottom)
                    .position(x: plantX(i), y: surfaceY - showing + carrotH / 2)
                    .opacity(i > step || (i == step && !(k != nil && kk > 0.18)) ? 1 : 0)
            }
            RemoteImage(filename: config.soilAsset ?? "")
                .frame(width: soil.width, height: soil.height)
                .position(x: soil.midX, y: soil.midY)

            // Crate back, carrots in it, crate front
            RemoteImage(filename: config.crateAsset ?? "")
                .frame(width: crate.width, height: crate.height)
                .position(x: crate.midX, y: crate.midY)
            ForEach(0..<total, id: \.self) { j in
                RemoteImage(filename: config.carrotAsset ?? "")
                    .scaledToFit()
                    .frame(width: carrotW * 0.8, height: carrotH * 0.8)
                    .rotationEffect(.degrees(70 + noise(j, 3) * 40))
                    .position(slot(j))
                    .opacity(j < picked ? 1 : 0)
            }
            if let front = config.crateFrontAsset, let fr = config.crateFrontRect, fr.count == 4 {
                RemoteImage(filename: front)
                    .frame(width: crate.width * CGFloat(fr[2]), height: crate.height * CGFloat(fr[3]))
                    .position(x: crate.minX + crate.width * CGFloat(fr[0] + fr[2] / 2),
                              y: crate.minY + crate.height * CGFloat(fr[1] + fr[3] / 2))
            }

            // The carrot being pulled: wobble (0–0.18), pops up (0.18–0.45), arcs into the crate (0.45–0.85)
            if let _ = k, step < total {
                let start = CGPoint(x: plantX(step), y: surfaceY - showing + carrotH / 2)
                let popped = CGPoint(x: start.x, y: surfaceY - carrotH * 0.62)
                let end = slot(step)
                let (pos, rot): (CGPoint, Double) = {
                    if kk < 0.18 { return (start, reduceMotion ? 0 : sin(kk * 120) * 8) }
                    if kk < 0.45 {
                        let p = CGFloat(smooth(seg(kk, 0.18, 0.45)))
                        return (CGPoint(x: start.x, y: start.y + (popped.y - start.y) * p), 0)
                    }
                    let p = CGFloat(seg(kk, 0.45, 0.85))
                    let lift = sin(p * .pi) * region.height * 0.28
                    return (CGPoint(x: popped.x + (end.x - popped.x) * p, y: popped.y + (end.y - popped.y) * p - lift),
                            Double(p) * (70 + noise(step, 3) * 40))
                }()
                RemoteImage(filename: config.carrotAsset ?? "")
                    .scaledToFit()
                    .frame(width: carrotW, height: carrotH)
                    .scaleEffect(kk < 0.45 ? 1 : 1 - 0.2 * CGFloat(seg(kk, 0.45, 0.85)))
                    .rotationEffect(.degrees(rot))
                    .position(pos)
                    .opacity(kk < 0.85 ? 1 : 0)
                // puff of dirt as it comes out
                DirtPuff(center: CGPoint(x: start.x, y: surfaceY), size: carrotW, k: seg(kk, 0.18, 0.6))
                    .frame(width: region.maxX + 100, height: region.maxY + 100)
            }

            if let f = finished, f < 1.8 {
                Sparkles(center: CGPoint(x: crate.midX, y: crate.minY), radius: crate.width * 0.8, k: min(1, f / 1.5), count: 18,
                         colors: [Color(hex: "FFE680"), Color(hex: "FFB347"), Color(hex: "B6F28A")])
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
        }
    }
}

private struct DirtPuff: View {
    let center: CGPoint
    let size: CGFloat
    let k: Double
    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            for i in 0..<10 {
                let ang = -Double.pi * (0.1 + 0.8 * Double(i) / 9)
                let d = size * CGFloat(0.3 + 1.1 * k) * CGFloat(0.7 + 0.6 * noise(i, 9))
                let r = size * CGFloat(0.09 + 0.06 * noise(i, 4)) * CGFloat(1 - k * 0.6)
                let c = CGPoint(x: center.x + cos(ang) * d, y: center.y + sin(ang) * d + CGFloat(k * k) * size * 0.6)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                         with: .color(Color(hex: "8B5A2B").opacity(0.85 * (1 - k))))
            }
        }
    }
}

// MARK: - Grow the Sunflower

/// A sunflower stem in a pot with a smiling seed centre. Each word: a new petal unfolds around the centre (and
/// the stem grows a little). With all petals out the sunflower blooms: it bobs happily and sparkles.
private struct GrowSunflowerScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        let kk = k ?? 0
        let grown = Double(step) + (k != nil ? smooth(seg(kk, 0.1, 0.8)) : 0)       // petals so far (fractional)
        let stemAspect = CGFloat(config.stemAspect ?? 0.45)
        let growth = 0.82 + 0.18 * CGFloat(grown / Double(max(total, 1)))
        let stemH = region.height * 0.78 * growth
        let stemW = stemH * stemAspect
        let stem = CGRect(x: region.midX - stemW / 2, y: region.maxY - stemH, width: stemW, height: stemH)
        let topFrac = config.stemTop ?? [0.5, 0.02]
        let head = CGPoint(x: stem.minX + stem.width * CGFloat(topFrac[0]), y: stem.minY + stem.height * CGFloat(topFrac[1]))
        let centerD = region.height * 0.2
        let petalL = centerD * 0.95
        let petalW = petalL * CGFloat(config.petalAspect ?? 0.4)
        let bob = finished.map { reduceMotion ? 0 : sin($0 * 5) * 6 } ?? (reduceMotion ? 0 : sin(t * 1.5) * 2)

        return ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.stemAsset ?? "")
                .frame(width: stem.width, height: stem.height)
                .position(x: stem.midX, y: stem.midY)
            ZStack {
                // petals, each fully out, or unfolding (the newest)
                ForEach(0..<total, id: \.self) { i in
                    let p = min(1, max(0, grown - Double(i)))
                    let ang = Double(i) / Double(total) * 360
                    RemoteImage(filename: config.petalAsset ?? "")
                        .frame(width: petalW, height: petalL)
                        .scaleEffect(CGFloat(p < 1 ? 0.2 + 0.8 * p + 0.15 * sin(p * .pi) : 1), anchor: .bottom)
                        .offset(y: -(centerD * 0.42 + petalL / 2))
                        .rotationEffect(.degrees(ang + (p < 1 ? (1 - p) * -25 : 0)))
                        .opacity(p > 0 ? 1 : 0)
                }
                RemoteImage(filename: config.centerAsset ?? "")
                    .frame(width: centerD, height: centerD)
                    .scaleEffect(1 + (k != nil ? 0.08 * sin(seg(kk, 0.1, 0.5) * .pi) : 0))
            }
            .rotationEffect(.degrees(bob))
            .position(head)

            if let _ = k, step < total, kk > 0.6 {
                let ang = Double(step) / Double(total) * 2 * .pi - .pi / 2
                let tip = CGPoint(x: head.x + cos(ang) * (centerD * 0.42 + petalL), y: head.y + sin(ang) * (centerD * 0.42 + petalL))
                Sparkles(center: tip, radius: petalL * 0.5, k: seg(kk, 0.6, 1), count: 8,
                         colors: [Color(hex: "FFE680"), Color(hex: "FFFFFF"), Color(hex: "B6F28A")])
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
            if let f = finished, f < 2 {
                Sparkles(center: head, radius: centerD * 2.2, k: min(1, f / 1.6), count: 24,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "B6F28A")])
                    .frame(width: region.maxX + 200, height: region.maxY + 200)
            }
        }
    }
}

// MARK: - Build a Scarecrow (farm)

/// The scarecrow stands firmly in the field (he never sways or moves). Beside him a wooden board holds all ten
/// pieces (straw, head, shirt, overalls, face, hat, bandana, gloves, patches, sunflower), two columns of five,
/// like the pirate and astronaut games. The next piece glows; each word it flies from the board along an arc,
/// growing into the exact spot it belongs and blending into the worn piece as it lands, with a star poof.
/// Used pieces stay dimmed on the board with a green check.
private struct ScarecrowScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    private let landAt = 0.72

    var body: some View {
        let R = region
        let stages = config.scarecrowStages ?? []
        let pieces = config.scarecrowPieces ?? []
        let icons = config.scarecrowIcons ?? pieces
        let rects = config.scarecrowPieceRects ?? []
        let n = min(pieces.count, icons.count, rects.count)

        // Board (left) and scarecrow (right)
        let boardH = R.height * 0.8
        let boardW = min(R.width * 0.36, boardH * 0.5)
        let board = CGRect(x: R.minX + R.width * 0.03, y: R.minY + (R.height - boardH) * 0.55, width: boardW, height: boardH)
        let cell = min(boardW / 2, boardH / 5)
        let iconSize = cell * 0.82
        func slot(_ i: Int) -> CGPoint {
            CGPoint(x: board.minX + boardW * (i < 5 ? 0.27 : 0.73), y: board.minY + boardH * (0.1 + 0.8 * (CGFloat(i % 5) + 0.5) / 5))
        }
        let aspect = CGFloat(config.scarecrowAspect ?? 0.667)
        let areaX = board.maxX + R.width * 0.03
        let areaW = R.maxX - areaX - R.width * 0.02
        var sh = R.height * 0.92
        if sh * aspect > areaW { sh = areaW / aspect }
        let sw = sh * aspect
        let ground = R.maxY - R.height * 0.02
        let crow = CGRect(x: areaX + (areaW - sw) / 2, y: ground - sh, width: sw, height: sh)
        func target(_ j: Int) -> CGRect {
            guard j < rects.count, rects[j].count == 4 else { return CGRect(x: crow.midX, y: crow.midY, width: 1, height: 1) }
            let r = rects[j]
            return CGRect(x: crow.minX + sw * CGFloat(r[0]), y: crow.minY + sh * CGFloat(r[1]),
                          width: sw * CGFloat(r[2]), height: sh * CGFloat(r[3]))
        }

        let kk = k ?? 0
        let animating = k != nil
        let landed = animating && kk >= landAt
        let shown = max(0, min(stages.count - 1, step + (landed ? 1 : 0)))
        let flyingIndex: Int? = animating && !landed && step < n ? step : nil
        let pulse: CGFloat = reduceMotion ? 1 : CGFloat(0.94 + 0.12 * (sin(t * 4.5) + 1) / 2)

        return ZStack(alignment: .topLeading) {
            // The wooden board with all the pieces
            FarmPieceBoard()
                .frame(width: board.width, height: board.height)
                .position(x: board.midX, y: board.midY)
            ForEach(0..<n, id: \.self) { i in
                let used = i < step || i == flyingIndex || (i == step && landed)
                let isNext = i == step && !animating && finished == nil
                ZStack {
                    if isNext {
                        Circle()
                            .fill(RadialGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.45), Color.white.opacity(0)],
                                                 center: .center, startRadius: 0, endRadius: iconSize * 0.62))
                            .overlay(Circle().strokeBorder(Color(hex: "F2A900"), lineWidth: max(2.5, iconSize * 0.05)))
                            .shadow(color: Color(hex: "F2A900").opacity(0.8), radius: 6)
                            .frame(width: iconSize * 1.15, height: iconSize * 1.15)
                            .scaleEffect(pulse)
                    }
                    RemoteImage(filename: icons[i])
                        .frame(width: iconSize, height: iconSize)
                        .scaleEffect(isNext ? 1.1 : 1)
                        .opacity(i == flyingIndex ? 0 : (used ? 0.3 : 1))
                    if used && i != flyingIndex {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: iconSize * 0.32, weight: .bold))
                            .foregroundStyle(.white, Color(hex: "2FAE5B"))
                            .offset(x: iconSize * 0.36, y: iconSize * 0.3)
                    }
                }
                .position(slot(i))
            }

            // The scarecrow: rooted to the spot, one picture per stage
            if shown < stages.count {
                RemoteImage(filename: stages[shown])
                    .frame(width: crow.width, height: crow.height)
                    .position(x: crow.midX, y: crow.midY)
            }

            // The piece in flight: icon on the board -> grows along an arc into its exact spot, blending into the
            // worn cut-out so it lands looking exactly like the next stage picture
            if let i = flyingIndex {
                let p = smooth(seg(kk, 0.04, landAt))
                let start = slot(i), end = target(i)
                let control = CGPoint(x: (start.x + end.midX) / 2, y: min(start.y, end.midY) - R.height * 0.2)
                let u = CGFloat(1 - p), tt = CGFloat(p)
                let x = u * u * start.x + 2 * u * tt * control.x + tt * tt * end.midX
                let y = u * u * start.y + 2 * u * tt * control.y + tt * tt * end.midY
                let g = CGFloat(smooth(p))
                let pop = 1 + 0.1 * CGFloat(sin(.pi * p))
                // the icon is square; the worn piece has its own shape
                let w = (iconSize + (end.width - iconSize) * g) * pop
                let h = (iconSize + (end.height - iconSize) * g) * pop
                let blend = smooth(seg(p, 0.55, 1))
                ZStack {
                    RemoteImage(filename: icons[i])
                        .scaledToFit()
                        .frame(width: w, height: h)
                        .opacity(1 - min(max((blend - 0.35) / 0.65, 0), 1))
                    RemoteImage(filename: pieces[i])
                        .frame(width: w, height: h)
                        .opacity(blend)
                }
                .rotationEffect(.degrees(sin(.pi * p) * 10))
                .shadow(color: .black.opacity(0.25 * (1 - blend)), radius: 8, y: 6)
                .position(x: x, y: y)
            }

            // Star poof where it lands
            if landed, step < n {
                let to = target(step)
                Sparkles(center: CGPoint(x: to.midX, y: to.midY), radius: max(to.width, to.height) * 0.6 + sw * 0.1,
                         k: seg(kk, landAt, 1), count: 12,
                         colors: [Color(hex: "FFE680"), Color(hex: "FFFFFF"), Color(hex: "B6F28A")])
            }

            // Finale: he stays put; a big sparkle and hearts float up around him
            if let f = finished {
                Sparkles(center: CGPoint(x: crow.midX, y: crow.minY + sh * 0.35), radius: sw * 0.9, k: min(1, f / 2), count: 26,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "B6F28A")])
                if !reduceMotion {
                    ForEach(0..<8, id: \.self) { i in
                        let rise = CGFloat((f * 0.55 + noise(i, 3)).truncatingRemainder(dividingBy: 1))
                        Text(i % 2 == 0 ? "💛" : "⭐️")
                            .font(.system(size: sh * 0.06))
                            .opacity(Double(1 - rise) * min(1, f / 0.4))
                            .position(x: crow.midX + (CGFloat(noise(i)) - 0.5) * sw * 1.3,
                                      y: crow.minY + sh * 0.55 - rise * sh * 0.55)
                    }
                }
            }
        }
    }
}

/// A rustic wooden board for the scarecrow's pieces: planks, a darker frame and a few nails
private struct FarmPieceBoard: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let r = min(w, h) * 0.08
            ZStack {
                RoundedRectangle(cornerRadius: r)
                    .fill(LinearGradient(colors: [Color(hex: "D79A5A"), Color(hex: "B97A3E")], startPoint: .top, endPoint: .bottom))
                // plank seams
                ForEach(1..<4, id: \.self) { i in
                    Rectangle()
                        .fill(Color(hex: "8A5426").opacity(0.45))
                        .frame(width: max(1.5, w * 0.012), height: h * 0.94)
                        .position(x: w * CGFloat(i) / 4, y: h / 2)
                }
                RoundedRectangle(cornerRadius: r)
                    .strokeBorder(Color(hex: "6B3F1C"), lineWidth: max(3, w * 0.035))
                ForEach(0..<4, id: \.self) { i in
                    Circle()
                        .fill(Color(hex: "5A5A5A"))
                        .frame(width: w * 0.045, height: w * 0.045)
                        .position(x: i % 2 == 0 ? w * 0.09 : w * 0.91, y: i < 2 ? h * 0.04 + w * 0.05 : h * 0.96 - w * 0.05)
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
        }
    }
}

// MARK: - Farm: shared pieces for the harvest and feeding games

/// One crop: its picture (leafy top up), width/height, and where its leaves meet the vegetable (fraction from the top)
struct FarmCrop: Codable, Sendable {
    let asset: String
    let aspect: Double
    let neck: Double
}

/// One animal: standing picture + mouth-open picture (same framing), width/height, size relative to the scene,
/// and where its mouth is (fractions of the picture)
struct FarmAnimal: Codable, Sendable {
    let asset: String
    let eatAsset: String
    let aspect: Double
    let size: Double
    let mouthX: Double
    let mouthY: Double
}

/// Brown clods flying out of the ground
private struct DirtBurst: View {
    let center: CGPoint
    let radius: CGFloat
    let k: Double
    var body: some View {
        Canvas { ctx, _ in
            guard k > 0, k < 1 else { return }
            for i in 0..<12 {
                let ang = -Double.pi * (0.1 + 0.8 * noise(i, 11))
                let v = radius * CGFloat(0.6 + 0.8 * noise(i, 12))
                let x = center.x + cos(ang) * v * CGFloat(k)
                let y = center.y + sin(ang) * v * CGFloat(k) + radius * 1.6 * CGFloat(k * k)
                let s = radius * 0.09 * CGFloat(0.6 + noise(i, 13)) * CGFloat(1 - k * 0.5)
                ctx.fill(Path(ellipseIn: CGRect(x: x - s, y: y - s, width: s * 2, height: s * 2)),
                         with: .color(Color(hex: i % 3 == 0 ? "6B4426" : "8A5A33").opacity(1 - k)))
            }
        }
    }
}

/// Where crop j rests in the wagon (rows of 5, the second row higher and offset)
private func wagonSlot(_ j: Int, wagon: CGRect, inside: [Double]) -> CGPoint {
    let row = j / 5, col = j % 5
    let x0 = wagon.minX + wagon.width * CGFloat(inside[0]), x1 = wagon.minX + wagon.width * CGFloat(inside[1])
    let x = x0 + (x1 - x0) * (CGFloat(col) + 0.5 + (row == 0 ? 0 : 0.35)) / 5.35
    return CGPoint(x: x, y: wagon.minY + wagon.height * CGFloat(inside[2]) - CGFloat(row) * wagon.height * 0.12)
}

/// The wagon with the crops that are in it (between its back and its front panel)
private struct FarmWagon: View {
    let config: SpaceWordsConfig
    let wagon: CGRect
    let crops: [FarmCrop]
    let present: (Int) -> Bool
    let cropH: CGFloat
    var body: some View {
        let inside = config.wagonInside ?? [0.22, 0.92, 0.30]
        ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.wagonAsset ?? "")
                .frame(width: wagon.width, height: wagon.height)
                .position(x: wagon.midX, y: wagon.midY)
            ForEach(crops.indices, id: \.self) { j in
                if present(j) {
                    let c = crops[j]
                    let p = wagonSlot(j, wagon: wagon, inside: inside)
                    RemoteImage(filename: c.asset)
                        .frame(width: cropH * CGFloat(c.aspect), height: cropH)
                        .rotationEffect(.degrees(noise(j, 21) * 50 - 25))
                        .position(p)
                }
            }
            if let front = config.wagonFrontAsset {
                RemoteImage(filename: front)
                    .frame(width: wagon.width, height: wagon.height)
                    .position(x: wagon.midX, y: wagon.midY)
            }
        }
    }
}

// MARK: - Harvest the Field (farm)

/// The scarecrow the child built stands guard behind two rows of vegetables; the farm wagon waits on the right.
/// Each word: the next crop wiggles, yanks out of the ground (stretching, with a burst of dirt) and arcs into the
/// wagon, which bounces. On a few words a cheeky crow swoops in for the crop, the scarecrow shakes, and the crow
/// gets a fright and flaps away. At the end the scarecrow dances and the full wagon sparkles.
private struct HarvestFieldScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        let R = region
        let crops = config.harvestCrops ?? []
        let n = min(total, crops.count)
        let ground = R.maxY - R.height * 0.03

        // Wagon (right)
        let wagonW = min(R.width * 0.40, R.height * 0.62)
        let wagonH = wagonW / CGFloat(config.wagonAspect ?? 1.6)
        let wagon = CGRect(x: R.maxX - wagonW - R.width * 0.02, y: ground - wagonH, width: wagonW, height: wagonH)

        // Two soil rows (left), the back one smaller and higher
        let rowsRight = wagon.minX - R.width * 0.01
        let frontW = rowsRight - R.minX - R.width * 0.02
        let soilAspect = CGFloat(config.soilAspect ?? 5.4) / 1.6          // drawn a little taller than the picture
        let frontRow = CGRect(x: R.minX + R.width * 0.02, y: ground - frontW / soilAspect, width: frontW, height: frontW / soilAspect)
        let backW = frontW * 0.88
        let backRow = CGRect(x: frontRow.minX + (frontW - backW) * 0.6, y: frontRow.minY - backW / soilAspect * 0.6,
                             width: backW, height: backW / soilAspect)
        let soilTop = CGFloat(config.soilTopY ?? 0.15)

        // Scarecrow, standing in the field behind the rows
        let scH = R.height * 0.62
        let scW = scH * CGFloat(config.scarecrowAspect ?? 0.667)
        let scarecrow = CGRect(x: frontRow.minX + frontW * 0.3 - scW / 2, y: backRow.minY + backRow.height * 0.55 - scH,
                               width: scW, height: scH)

        // Crop slots: back row holds crops 0–4, front row 5–9
        let cropH = frontRow.height * 1.45
        func inGround(_ j: Int) -> (CGPoint, CGFloat) {   // where crop j's neck sits, and its height
            let row = j < 5 ? backRow : frontRow
            let scale: CGFloat = j < 5 ? 0.88 : 1
            let h = cropH * scale
            let x = row.minX + row.width * (0.12 + 0.76 * CGFloat(j % 5) / 4)
            // the neck sits a little above the soil so the top of the vegetable peeks out
            return (CGPoint(x: x, y: row.minY + row.height * (soilTop + 0.08) - h * 0.08), h)
        }

        let kk = k ?? 0
        let animating = k != nil
        let crowStep = (config.crowSteps ?? [2, 5, 8]).contains(step) && animating
        // Crop timeline (a crow visit pushes the pull a little later)
        let d = crowStep ? 0.22 : 0.0
        let wiggleEnd = 0.25 + d, yankEnd = 0.42 + d, landAt = 0.84
        let inWagonH = wagonH * 0.55

        // Scarecrow motion: idle sway, a shake to scare the crow, a dance at the end
        let scShake: Double = crowStep && kk > 0.16 && kk < 0.4 ? sin((kk - 0.16) / 0.24 * .pi * 5) * 7 : 0
        let scDance: Double = finished.map { f in reduceMotion ? 0 : sin(f * 8) * 8 * min(1, f / 0.4) } ?? 0
        let scHop: CGFloat = finished.map { f in reduceMotion ? 0 : CGFloat(abs(sin(f * 8))) * scH * 0.04 } ?? 0
        let wagonBounce: CGFloat = animating && kk > landAt ? CGFloat(sin((kk - landAt) / (1 - landAt) * .pi)) * 0.05 : 0

        return ZStack(alignment: .topLeading) {
            // Scarecrow
            RemoteImage(filename: config.scarecrowAsset ?? "")
                .frame(width: scarecrow.width, height: scarecrow.height)
                .rotationEffect(.degrees((reduceMotion ? 0 : sin(t * 1.3) * 1.2) + scShake + scDance), anchor: .bottom)
                .offset(y: -scHop)
                .position(x: scarecrow.midX, y: scarecrow.midY)

            // Back row: crops still in the ground, then the soil over their roots
            ZStack(alignment: .topLeading) {
                ForEach(0..<min(5, n), id: \.self) { j in
                    if j > step || (j == step && !(animating && kk >= yankEnd)) {
                        groundCrop(j, crops: crops, at: inGround(j), kk: kk, active: j == step && animating, wiggleEnd: wiggleEnd, yankEnd: yankEnd)
                    }
                }
            }
            .mask(alignment: .topLeading) { Rectangle().frame(height: max(1, backRow.maxY - 2)) }
            RemoteImage(filename: config.soilAsset ?? "")
                .frame(width: backRow.width, height: backRow.height)
                .position(x: backRow.midX, y: backRow.midY)
            // Front row
            ZStack(alignment: .topLeading) {
                ForEach(5..<max(5, n), id: \.self) { j in
                    if j > step || (j == step && !(animating && kk >= yankEnd)) {
                        groundCrop(j, crops: crops, at: inGround(j), kk: kk, active: j == step && animating, wiggleEnd: wiggleEnd, yankEnd: yankEnd)
                    }
                }
            }
            .mask(alignment: .topLeading) { Rectangle().frame(height: max(1, frontRow.maxY - 2)) }
            RemoteImage(filename: config.soilAsset ?? "")
                .frame(width: frontRow.width, height: frontRow.height)
                .position(x: frontRow.midX, y: frontRow.midY)

            // Wagon with everything picked so far (and the new crop once it lands)
            FarmWagon(config: config, wagon: wagon, crops: Array(crops.prefix(n)),
                      present: { j in j < step || (j == step && animating && kk >= landAt) }, cropH: inWagonH)
                .scaleEffect(x: 1 + wagonBounce * 0.5, y: 1 - wagonBounce, anchor: .bottom)

            // The crop flying from its hole to the wagon
            if animating, step < n, kk >= yankEnd, kk < landAt {
                let g = inGround(step); let neck = g.0; let h = g.1
                let c = crops[step]
                let p = CGFloat(smooth(seg(kk, yankEnd, landAt)))
                let out = CGPoint(x: neck.x, y: neck.y - h * 0.15)                 // where the yank left it
                let to = wagonSlot(step, wagon: wagon, inside: config.wagonInside ?? [0.22, 0.92, 0.30])
                let x = out.x + (to.x - out.x) * p
                let y = out.y + (to.y - out.y) * p - sin(p * .pi) * R.height * 0.3
                let hh = h + (inWagonH - h) * p
                RemoteImage(filename: c.asset)
                    .frame(width: hh * CGFloat(c.aspect), height: hh)
                    .rotationEffect(.degrees(Double(p) * (noise(step, 21) * 50 - 25 + 360)))
                    .position(x: x, y: y)
            }

            // Dirt bursting out of the hole as the crop pops out
            if animating, step < n, kk >= wiggleEnd - 0.05, kk < yankEnd + 0.3 {
                let g = inGround(step); let neck = g.0; let h = g.1
                DirtBurst(center: neck, radius: h * 0.6, k: seg(kk, wiggleEnd - 0.05, yankEnd + 0.3))
            }

            // Sparkle in the wagon as it lands
            if animating, step < n, kk >= landAt {
                let to = wagonSlot(step, wagon: wagon, inside: config.wagonInside ?? [0.22, 0.92, 0.30])
                Sparkles(center: to, radius: inWagonH * 0.8, k: seg(kk, landAt, 1), count: 8,
                         colors: [Color(hex: "FFE680"), Color(hex: "FFFFFF"), Color(hex: "B6F28A")])
            }

            // The crow: swoops in for the crop, gets a fright when the scarecrow shakes, flaps away
            if crowStep, step < n {
                let g = inGround(step); let neck = g.0; let h = g.1
                crow(kk: kk, target: CGPoint(x: neck.x + h * 0.25, y: neck.y - h * 0.85), R: R)
            }

            if let f = finished, f < 2.4 {
                Sparkles(center: CGPoint(x: wagon.midX, y: wagon.minY + wagon.height * 0.3), radius: wagon.width * 0.7,
                         k: min(1, f / 1.8), count: 26,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "B6F28A")])
            }
        }
    }

    /// A crop in the ground: leaves (and the vegetable's shoulders) above the soil, the rest hidden by the soil drawn
    /// after it. The active one wiggles, then yanks upward with a stretch.
    @ViewBuilder
    private func groundCrop(_ j: Int, crops: [FarmCrop], at: (CGPoint, CGFloat), kk: Double, active: Bool,
                            wiggleEnd: Double, yankEnd: Double) -> some View {
        let c = crops[j]
        let neck = at.0
        let h = at.1
        let w = h * CGFloat(c.aspect)
        let sway = reduceMotion ? 0 : sin(t * 1.7 + Double(j) * 1.3) * 2
        let wig = active && kk < wiggleEnd ? sin(kk * 70) * 9 * seg(kk, 0, wiggleEnd) : 0
        let yank = active ? CGFloat(smooth(seg(kk, wiggleEnd, yankEnd))) : 0
        let stretch = active && kk >= wiggleEnd ? 1 + 0.16 * sin(Double(yank) * .pi) : 1
        // centre of the picture when the neck sits at the soil, raised by the yank
        let cy = neck.y + h * (0.5 - CGFloat(c.neck)) - yank * h * (1 - CGFloat(c.neck) + 0.15)
        RemoteImage(filename: c.asset)
            .frame(width: w, height: h)
            .scaleEffect(x: 2 - stretch, y: stretch, anchor: .bottom)
            .rotationEffect(.degrees(sway + wig), anchor: UnitPoint(x: 0.5, y: c.neck))
            .position(x: neck.x, y: cy)
    }

    @ViewBuilder
    private func crow(kk: Double, target: CGPoint, R: CGRect) -> some View {
        let crowW = R.height * 0.17
        let crowH = crowW / CGFloat(config.crowAspect ?? 1.2)
        let start = CGPoint(x: R.maxX + crowW, y: R.minY + R.height * 0.12)
        let exit = CGPoint(x: R.maxX + crowW * 1.5, y: R.minY - crowH)
        let flap = Int(t * 9) % 2 == 0
        if kk < 0.2 {
            // swooping in
            let p = CGFloat(smooth(seg(kk, 0, 0.2)))
            RemoteImage(filename: flap ? (config.crowUpAsset ?? "") : (config.crowDownAsset ?? ""))
                .frame(width: crowW, height: crowH)
                .rotationEffect(.degrees(-12 * Double(1 - p)))
                .position(x: start.x + (target.x - start.x) * p, y: start.y + (target.y - start.y) * p + sin(p * .pi) * R.height * 0.08)
        } else if kk < 0.32 {
            // fright: jumps, a "!" pops over its head
            let p = seg(kk, 0.2, 0.32)
            let jump = CGFloat(sin(p * .pi)) * crowH * 0.5
            RemoteImage(filename: config.crowUpAsset ?? "")
                .frame(width: crowW, height: crowH)
                .position(x: target.x, y: target.y - jump)
            Text("!")
                .font(.system(size: crowH * 0.7, weight: .black, design: .rounded))
                .foregroundStyle(Color(hex: "E8442E"))
                .scaleEffect(0.5 + 0.5 * CGFloat(min(1, p * 3)))
                .position(x: target.x + crowW * 0.1, y: target.y - crowH * 1.1 - jump)
        } else if kk < 0.62 {
            // flaps away the way it came, facing right now
            let p = CGFloat(seg(kk, 0.32, 0.62))
            RemoteImage(filename: flap ? (config.crowUpAsset ?? "") : (config.crowDownAsset ?? ""))
                .frame(width: crowW, height: crowH)
                .scaleEffect(x: -1, y: 1)
                .rotationEffect(.degrees(-18))
                .position(x: target.x + (exit.x - target.x) * p, y: target.y + (exit.y - target.y) * p * p)
        }
    }
}

// MARK: - Feed the Animals (farm)

/// The full wagon from the harvest stands on the left. One by one the farm animals trot in from the right; each word
/// the crop meant for that animal hops out of the wagon into its open mouth, it munches happily (hearts), then
/// trots off and the next one comes. At the end the whole gang comes back together for a happy hop.
private struct FeedAnimalsScene: View {
    let config: SpaceWordsConfig
    let region: CGRect
    let step: Int
    let total: Int
    let k: Double?
    let t: Double
    let sinceStep: Double
    let finished: Double?
    let reduceMotion: Bool

    var body: some View {
        let R = region
        let crops = config.harvestCrops ?? []
        let animals = config.farmAnimals ?? []
        let n = min(total, crops.count, animals.count)
        let ground = R.maxY - R.height * 0.04

        let wagonW = min(R.width * 0.42, R.height * 0.62)
        let wagonH = wagonW / CGFloat(config.wagonAspect ?? 1.6)
        let wagon = CGRect(x: R.minX + R.width * 0.02, y: ground - wagonH, width: wagonW, height: wagonH)
        let inside = config.wagonInside ?? [0.22, 0.92, 0.30]
        let inWagonH = wagonH * 0.55

        let kk = k ?? 0
        let animating = k != nil
        let hopAt = 0.05, biteAt = 0.38, leaveAt = 0.72

        // The animal at the trough spot (right of the wagon)
        let standX = wagon.maxX + (R.maxX - wagon.maxX) * 0.45

        return ZStack(alignment: .topLeading) {
            FarmWagon(config: config, wagon: wagon, crops: Array(crops.prefix(n)),
                      present: { j in j > step || (j == step && !(animating && kk >= hopAt)) }, cropH: inWagonH)

            if finished == nil, step < n {
                let a = animals[step]
                let h = R.height * 0.5 * CGFloat(a.size)
                let w = h * CGFloat(a.aspect)
                // trot in (from the right) when this word comes up; trot off after eating
                let arrive = reduceMotion ? 1 : smooth(min(1, sinceStep / 0.9))
                let leave = animating ? smooth(seg(kk, leaveAt, 1)) : 0
                let x = standX + (R.maxX + w - standX) * CGFloat(1 - arrive) + (R.maxX + w - standX) * CGFloat(leave)
                let moving = arrive < 1 || leave > 0
                let gait = moving && !reduceMotion ? t * 14 : 0
                let bob = moving ? CGFloat(abs(sin(gait))) * h * 0.05 : 0
                let eating = animating && kk >= biteAt - 0.12 && kk < biteAt
                let chew = animating && kk >= biteAt && kk < leaveAt
                let munch = chew && !reduceMotion ? 1 + 0.05 * sin((kk - biteAt) * 60) : 1
                let center = CGPoint(x: x, y: ground - h / 2 - bob)
                RemoteImage(filename: eating ? a.eatAsset : a.asset)
                    .frame(width: w, height: h)
                    .scaleEffect(x: (leave > 0 ? -1 : 1) / munch, y: munch, anchor: .bottom)
                    .rotationEffect(.degrees(moving ? sin(gait) * 3 : 0), anchor: .bottom)
                    .position(center)

                // the crop hopping from the wagon into the open mouth
                if animating, kk >= hopAt, kk < biteAt {
                    let c = crops[step]
                    let mouth = CGPoint(x: center.x - w / 2 + w * CGFloat(a.mouthX), y: center.y - h / 2 + h * CGFloat(a.mouthY))
                    let from = wagonSlot(step, wagon: wagon, inside: inside)
                    let p = CGFloat(smooth(seg(kk, hopAt, biteAt)))
                    let cx = from.x + (mouth.x - from.x) * p
                    let cy = from.y + (mouth.y - from.y) * p - sin(p * .pi) * R.height * 0.25
                    let ch = inWagonH * (1 - 0.25 * p)
                    RemoteImage(filename: c.asset)
                        .frame(width: ch * CGFloat(c.aspect), height: ch)
                        .rotationEffect(.degrees(Double(p) * 330))
                        .position(x: cx, y: cy)
                }
                // munch crumbs + hearts
                if chew {
                    let mouth = CGPoint(x: center.x - w / 2 + w * CGFloat(a.mouthX), y: center.y - h / 2 + h * CGFloat(a.mouthY))
                    DirtBurst(center: mouth, radius: h * 0.18, k: seg(kk, biteAt, biteAt + 0.25))
                    ForEach(0..<3, id: \.self) { i in
                        let rise = CGFloat(seg(kk, biteAt + Double(i) * 0.06, leaveAt))
                        Text("💛")
                            .font(.system(size: h * 0.12))
                            .opacity(Double(rise > 0 ? 1 - rise : 0))
                            .position(x: center.x + (CGFloat(i) - 1) * w * 0.2, y: center.y - h * 0.5 - rise * h * 0.5)
                    }
                }
            }

            // Finale: everyone comes back and hops together
            if let f = finished {
                let m = min(n, animals.count)
                ForEach(0..<m, id: \.self) { i in
                    let a = animals[i]
                    let row = i % 2
                    let h = R.height * 0.27 * CGFloat(a.size) * (row == 0 ? 0.88 : 1)
                    let w = h * CGFloat(a.aspect)
                    let left = wagon.maxX + R.width * 0.02
                    let x = left + (R.maxX - left) * (CGFloat(i / 2) + 0.5 + (row == 0 ? 0.25 : 0)) / CGFloat((m + 1) / 2)
                    let y = ground - (row == 0 ? R.height * 0.12 : 0) - h / 2
                    let arrive = smooth(min(1, max(0, (f - Double(i) * 0.08) / 0.6)))
                    let hop = reduceMotion ? 0 : CGFloat(abs(sin(f * 7 + Double(i)))) * h * 0.12
                    RemoteImage(filename: a.asset)
                        .frame(width: w, height: h)
                        .position(x: x + (R.maxX + w - x) * CGFloat(1 - arrive), y: y - hop)
                        .zIndex(Double(row))
                }
                Sparkles(center: CGPoint(x: R.midX, y: R.minY + R.height * 0.4), radius: R.width * 0.45,
                         k: min(1, f / 2), count: 30,
                         colors: [Color(hex: "FFE680"), Color(hex: "FF9ED2"), Color(hex: "B6F28A")])
            }
        }
    }
}
