import SwiftUI

/// Level 1 — Make the S Sound.
/// First screen: intro phase (BEEMOO centered, "Let's make the S sound!", Go button).
/// Each screen: game phase with BEEMOO top-left.
/// On completion: celebration phase (BEEMOO returns to center, "Great Job!", Continue button).
/// Three game variants: spot tap (0), snake drag (1), egg hatch (2).
struct SoundModelingScreenView: View {
    let screen: ScreenConfig
    let settings: RunnerSettings
    let onAdvance: () -> Void
    let isFirstScreen: Bool

    @Environment(APIClient.self) private var apiClient

    @State private var phase: Phase = .game  // overridden to .intro in onAppear if first screen
    @State private var interactionCount = 0
    @State private var completedSpots: Set<String> = []
    @State private var bubbleVM: NarratedBubbleVM?
    /// BEEMOO's voice: pre-recorded clips (voice/beemoo/…), falling back to the system voice. Set on appear.
    @State private var narrationTrack: any NarrationTrack = SystemNarrationTrack()
    @State private var popPlayer = RemoteAudioPlayer()
    @State private var showActionButton = false
    @State private var phonemeDetector = PhonemeDetector()

    private let maxInteractions = 4

    enum Phase {
        case intro        // BEEMOO centered, "Let's make the S sound!", Go button
        case game         // BEEMOO top-left, game content visible
        case celebration  // BEEMOO returns to center, "Great Job!", Continue button
    }

    private var beemooCentered: Bool {
        phase == .intro || phase == .celebration
    }

    var body: some View {
        GeometryReader { geo in
            let layout = GameSceneLayout(size: geo.size)
            ZStack {
                // BEEMOO mascot
                beemooMascot(layout)

                // Speech bubble — above the big BEEMOO (intro/celebration) or beside the small one (game)
                if let vm = bubbleVM {
                    speechBubble(vm: vm, layout: layout)
                }

                // Action button (Go or Continue)
                if showActionButton {
                    actionButton(layout)
                        .transition(.scale.combined(with: .opacity))
                }

                // Game content (game phase only), in the area below BEEMOO's row
                if phase == .game {
                    gameContent(size: layout.gameRect.size)
                        .frame(width: layout.gameRect.width, height: layout.gameRect.height)
                        .position(x: layout.gameRect.midX, y: layout.gameRect.midY)
                        .transition(.opacity)
                }
            }
        }
        .background { JungleBackground() }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient)
            if isFirstScreen {
                phase = .intro
                startIntroNarration()
            } else {
                // Start centered briefly, then animate to game position
                phase = .celebration  // reuse centered position
                bubbleVM = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
                        phase = .game
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                    startGameNarration()
                }
            }
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            phonemeDetector.stop()
        }
    }

    // MARK: - BEEMOO mascot

    private func beemooMascot(_ layout: GameSceneLayout) -> some View {
        RemoteImage(filename: "mascot/BEEMOO_04_Smiling_Happy.png")
            .scaledToFit()
            .frame(
                width: beemooCentered ? layout.heroSize.width : layout.beemooSize,
                height: beemooCentered ? layout.heroSize.height : layout.beemooSize
            )
            .position(beemooCentered ? layout.heroCenter : layout.beemooCenter)
            .animation(.spring(duration: 0.6, bounce: 0.2), value: phase)
    }

    // MARK: - Speech bubble

    private func speechBubble(vm: NarratedBubbleVM, layout: GameSceneLayout) -> some View {
        BeemooSpeechBubble(vm: vm, layout: layout, heroPose: beemooCentered)
    }

    // MARK: - Action button (Go / Continue)

    private func actionButton(_ layout: GameSceneLayout) -> some View {
        Button {
            if phase == .intro {
                transitionToGame()
            } else if phase == .celebration {
                // Continue to next screen
                withAnimation(.spring(duration: 0.4)) {
                    showActionButton = false
                }
                onAdvance()
            }
        } label: {
            Text(phase == .intro ? "Go!" : "Continue")
                .font(.baloo2(24))
                .foregroundStyle(.white)
                .frame(width: phase == .intro ? 120 : 160, height: 52)
                .background(Capsule().fill(Color.bmConceptGreen))
                .bmRaisedShadow()
        }
        .buttonStyle(.plain)
        .position(x: layout.size.width / 2, y: layout.actionY)
    }

    // MARK: - Transitions

    private func transitionToGame() {
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .game
            showActionButton = false
        }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            startGameNarration()
            // Start phoneme listening
            try? await Task.sleep(for: .milliseconds(500))
            if screen.variant == 0, let spotMap = screen.spotMap {
                startPhonemeListening(spotMap: spotMap)
            } else if screen.variant == 1 {
                startContinuousPhonemeListening()
            }
        }
    }

    private func transitionToCelebration() {
        phonemeDetector.stop()
        withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
            phase = .celebration
            bubbleVM = nil
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            startCelebrationNarration()
        }
    }

    // MARK: - Game variants

    @ViewBuilder
    private func gameContent(size: CGSize) -> some View {
        let variant = screen.variant ?? 0
        switch variant {
        case 0:
            if let spotMap = screen.spotMap {
                SpotTapGame(
                    size: size,
                    spotMap: spotMap,
                    completedSpots: $completedSpots,
                    onSpotTapped: {
                        // Spots are filled by phoneme detection, not by tapping
                    }
                )
                .onAppear {
                    if phase == .game {
                        startPhonemeListening(spotMap: spotMap)
                    }
                }
            }
        case 1:
            if let dragConfig = screen.dragToGoal {
                VoiceDrivenSnakeView(
                    config: dragConfig,
                    screenSize: size,
                    isPhonemeActive: phonemeDetector.isPhonemeActive,
                    onSnakeInPit: {
                        popPlayer.play("sfx/popEffect.mp3", from: apiClient)
                        handleInteraction()
                    }
                )
                .onAppear {
                    if phase == .game {
                        startContinuousPhonemeListening()
                    }
                }
            }
        default:
            EggHatchGame(size: size, onCrack: {
                popPlayer.play("sfx/eggCrack.mp3", from: apiClient)
            }, onHatch: {
                popPlayer.play("sfx/eggCrack.mp3", from: apiClient)
                handleInteraction()
            })
        }
    }

    // MARK: - Phoneme detection for spot-tap variant

    /// Continuous listening for the snake pit variant — reports active/inactive state
    private func startContinuousPhonemeListening() {
        let targetIPA = PhonemeDetector.soundToPhoneme["s"] ?? "s"
        phonemeDetector.startContinuousListening(for: targetIPA) { _ in
            // isPhonemeActive is updated automatically on the detector
        }
    }

    /// Start listening for the "s" phoneme. Each detection fills the next unfilled spot.
    private func startPhonemeListening(spotMap: SpotMap) {
        let targetIPA = PhonemeDetector.soundToPhoneme["s"] ?? "s"
        listenForNextSpot(spotMap: spotMap, targetIPA: targetIPA)
    }

    private func listenForNextSpot(spotMap: SpotMap, targetIPA: String) {
        // Find the next unfilled spot
        guard let nextSpot = spotMap.spots.first(where: { !completedSpots.contains($0.id) }) else {
            return  // All spots filled
        }

        phonemeDetector.startListening(for: targetIPA) { [self] in
            // Fill this spot
            withAnimation(.spring(duration: 0.35, bounce: 0.4)) {
                completedSpots.insert(nextSpot.id)
            }
            popPlayer.play("sfx/popEffect.mp3", from: apiClient)
            handleInteraction()

            // Listen for the next spot after a short pause
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if completedSpots.count < spotMap.spots.count {
                    listenForNextSpot(spotMap: spotMap, targetIPA: targetIPA)
                }
            }
        }
    }

    // MARK: - Interaction handling

    private func handleInteraction() {
        interactionCount += 1
        if interactionCount >= totalInteractions {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                transitionToCelebration()
            }
        }
    }

    /// Total interactions is driven by data for variants 0 and 1, or egg count for variant 2.
    private var totalInteractions: Int {
        switch screen.variant {
        case 0:
            return screen.spotMap?.spots.count ?? maxInteractions
        case 1:
            return screen.dragToGoal?.items.count ?? maxInteractions
        case 2:
            return 3
        default:
            return maxInteractions
        }
    }

    // MARK: - Narration

    private func startIntroNarration() {
        let text = "Let's make the *S* sound!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()

        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            withAnimation(.spring(duration: 0.35)) {
                showActionButton = true
            }
        }
    }

    private func startGameNarration() {
        let text = screen.displayText ?? "Say *S* and play!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()
    }

    private func startCelebrationNarration() {
        let text = "Great job!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: narrationTrack)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()

        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            withAnimation(.spring(duration: 0.35)) {
                showActionButton = true
            }
        }
    }
}

// MARK: - Spot Tap Game (variant 0)

private struct SpotTapGame: View {
    let size: CGSize
    let spotMap: SpotMap
    @Binding var completedSpots: Set<String>
    let onSpotTapped: () -> Void

    var body: some View {
        SpotTargetImage(
            spotMap: spotMap,
            completedSpots: completedSpots,
            onTap: { spot in
                withAnimation(.spring(duration: 0.35, bounce: 0.4)) {
                    completedSpots.insert(spot.id)
                }
                onSpotTapped()
            },
            showDebug: false
        )
        .frame(width: artSize.width, height: artSize.height)
        // Center the visible snake, not the padded image
        .position(
            x: size.width / 2 + (0.5 - content.midX) * artSize.width,
            y: size.height / 2 + (0.5 - content.midY) * artSize.height
        )
    }

    private var content: CGRect { spotMap.contentRect }

    /// Image size such that the visible snake fills the game area, whichever of width or height
    /// binds first. Phones use nearly all of it (spots need to stay ~40pt to tap); iPads leave
    /// more breathing room since spots are already large.
    private var artSize: CGSize {
        let isPhone = size.height < 450
        let maxContentW = size.width * (isPhone ? 0.88 : 0.8)
        let maxContentH = size.height * (isPhone ? 0.94 : 0.86)
        let contentAspect = spotMap.aspectRatio * content.width / content.height
        let contentW = min(maxContentW, maxContentH * contentAspect)
        let imageW = contentW / content.width
        return CGSize(width: imageW, height: imageW / spotMap.aspectRatio)
    }
}

// MARK: - Egg Hatch Game (variant 2)

private struct EggHatchGame: View {
    let size: CGSize
    let onCrack: () -> Void
    let onHatch: () -> Void

    @State private var eggStates: [Int] = [0, 0, 0]
    @State private var eggScales: [CGFloat] = [1, 1, 1]

    private let eggFilenames = [
        "s-sound/level1/Level1_SnakeEgg_Whole.png",
        "s-sound/level1/Level1_SnakeEgg_Cracked.png",
        "s-sound/level1/Level1_SnakeEgg_Hatched.png"
    ]

    private func eggPosition(_ index: Int) -> CGPoint {
        let xPositions: [CGFloat] = [0.22, 0.50, 0.78]
        return CGPoint(x: size.width * xPositions[index], y: size.height * 0.5)
    }

    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                eggView(index: i)
            }
        }
    }

    private func eggView(index i: Int) -> some View {
        RemoteImage(filename: eggFilenames[eggStates[i]])
            .scaledToFit()
            .frame(maxWidth: size.width * 0.26, maxHeight: size.height * 0.85)
            .scaleEffect(eggScales[i])
            .position(eggPosition(i))
            .onTapGesture {
                guard eggStates[i] < 2 else { return }

                withAnimation(.spring(duration: 0.25, bounce: 0.5)) {
                    eggScales[i] = 1.15
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    withAnimation(.spring(duration: 0.3)) {
                        eggScales[i] = 1.0
                    }
                }

                if eggStates[i] == 0 {
                    withAnimation(.easeOut(duration: 0.2)) {
                        eggStates[i] = 1
                    }
                    onCrack()
                } else if eggStates[i] == 1 {
                    withAnimation(.spring(duration: 0.35, bounce: 0.4)) {
                        eggStates[i] = 2
                    }
                    onHatch()
                }
            }
    }
}
