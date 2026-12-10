import SwiftUI

// MARK: - Config (from JSON payload)

struct TreasureCoinsConfig: Codable, Sendable {
    let backgroundAsset: String
    let chestAsset: String
    let slotAsset: String
    let chestImageWidth: Int
    let chestImageHeight: Int
    let coins: [CoinSlot]
    /// Optional moving ocean / palms / ship on the background
    let backgroundMotion: BeachMotionConfig?

    struct CoinSlot: Codable, Sendable, Identifiable {
        let id: String
        let asset: String
        let x: Double
        let y: Double
        let diameter: Double
    }
}

// MARK: - Screen view (same pattern as SoundModelingScreenView spot-tap)

struct TreasureCoinsScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient

    // Phases: same as SoundModelingScreenView
    @State private var phase: Phase = .intro
    @State private var showActionButton = false
    @State private var revealedCoins: Set<String> = []
    @State private var interactionCount = 0
    @State private var flippingCoin: String?

    // Phoneme detection: same as SoundModelingScreenView
    @State private var phonemeDetector = PhonemeDetector()

    // Narration
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()

    private var config: TreasureCoinsConfig? { screen.treasureCoins }
    private var totalCoins: Int { config?.coins.count ?? 8 }

    enum Phase { case intro, playing, celebration }
    private var beemooCentered: Bool { phase == .intro || phase == .celebration }

    var body: some View {
        GeometryReader { geo in
            let layout = TreasureCoinsLayout(size: geo.size, chestAspect: chestAspect)
            ZStack(alignment: .topLeading) {
                // Chest with coins
                if let config {
                    chestView(config: config, layout: layout)
                }

                // BEEMOO column
                beemooColumn(layout: layout)

                // Go button
                if showActionButton && phase == .intro {
                    Button { transitionToGame() } label: {
                        Text("Go!")
                            .font(.baloo2(layout.buttonFontSize))
                            .foregroundStyle(.white)
                            .frame(width: layout.buttonSize.width, height: layout.buttonSize.height)
                            .background(Capsule().fill(Color(hex: "E9503F")))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .position(layout.buttonCenter)
                    .transition(.scale.combined(with: .opacity))
                }

                // Continue button (celebration)
                if showActionButton && phase == .celebration {
                    Button { onAdvance() } label: {
                        Text("Continue")
                            .font(.baloo2(layout.buttonFontSize))
                            .foregroundStyle(.white)
                            .frame(width: layout.buttonSize.width, height: layout.buttonSize.height)
                            .background(Capsule().fill(Color(hex: "E9503F")))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .position(layout.buttonCenter)
                    .transition(.scale.combined(with: .opacity))
                }

                // Progress counter
                if phase == .playing {
                    Text("\(revealedCoins.count) / \(totalCoins)")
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
                BeachMotionBackground(imageAsset: bg, motion: config?.backgroundMotion)
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/r-sound")
            phase = .intro
            startIntroNarration()
        }
        .onDisappear {
            bubbleVM?.cancel()
            narrationTrack.stop()
            phonemeDetector.stop()
        }
    }

    private var chestAspect: CGFloat {
        guard let config, config.chestImageHeight > 0 else { return 1402.0 / 1122.0 }
        return CGFloat(config.chestImageWidth) / CGFloat(config.chestImageHeight)
    }

    // MARK: - Chest + coins

    private func chestView(config: TreasureCoinsConfig, layout: TreasureCoinsLayout) -> some View {
        let chestW = layout.chestRect.width
        let chestH = layout.chestRect.height

        return ZStack {
            RemoteImage(filename: config.chestAsset)
                .scaledToFit()
                .frame(width: chestW, height: chestH)

            ForEach(config.coins) { coin in
                coinView(coin: coin, chestW: chestW, chestH: chestH)
            }
        }
        .frame(width: chestW, height: chestH)
        .position(x: layout.chestRect.midX, y: layout.chestRect.midY)
    }

    private func coinView(coin: TreasureCoinsConfig.CoinSlot, chestW: CGFloat, chestH: CGFloat) -> some View {
        let coinSize = CGFloat(coin.diameter) * chestW
        let x = CGFloat(coin.x) * chestW - chestW / 2
        let y = CGFloat(coin.y) * chestH - chestH / 2
        let isRevealed = revealedCoins.contains(coin.id)
        let isFlipping = flippingCoin == coin.id

        return ZStack {
            if isRevealed {
                RemoteImage(filename: coin.asset)
                    .scaledToFit()
                    .frame(width: coinSize, height: coinSize)
                    .shadow(color: .yellow.opacity(0.6), radius: 8)
            } else {
                RemoteImage(filename: config?.slotAsset ?? "")
                    .scaledToFit()
                    .frame(width: coinSize, height: coinSize)
                    .opacity(0.7)
            }
        }
        .rotation3DEffect(
            .degrees(isFlipping ? 180 : (isRevealed ? 360 : 0)),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.5
        )
        .animation(.easeInOut(duration: 0.5), value: isRevealed)
        .animation(.easeInOut(duration: 0.5), value: isFlipping)
        .offset(x: x, y: y)
    }

    // MARK: - BEEMOO column

    private func beemooColumn(layout: TreasureCoinsLayout) -> some View {
        VStack(alignment: .leading, spacing: layout.columnSpacing) {
            Spacer(minLength: 0)
            if let vm = bubbleVM {
                NarratedBubble(vm: vm, contentWidth: layout.columnRect.width)
            }
            RemoteImage(filename: "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png")
                .scaledToFit()
                .frame(maxWidth: layout.beemooMaxSize, maxHeight: layout.beemooMaxSize)
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
        }
        .frame(width: layout.columnRect.width, height: layout.columnRect.height, alignment: .bottom)
        .position(x: layout.columnRect.midX, y: layout.columnRect.midY)
    }

    // MARK: - Transitions (SAME PATTERN as SoundModelingScreenView)

    private func transitionToGame() {
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .playing
            showActionButton = false
        }
        // Start listening immediately
        startPhonemeListening()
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

    // MARK: - Phoneme detection (EXACT SAME PATTERN as snake spot-tap)

    private func startPhonemeListening() {
        let targetIPA = PhonemeDetector.soundToPhoneme["r"] ?? "ɹ"
        listenForNextCoin(targetIPA: targetIPA)
    }

    private func listenForNextCoin(targetIPA: String) {
        guard let config else { return }
        guard let nextCoin = config.coins.first(where: { !revealedCoins.contains($0.id) }) else {
            return
        }

        phonemeDetector.startListening(for: targetIPA) { [self] in
            // Reveal this coin
            withAnimation(.spring(duration: 0.35, bounce: 0.4)) {
                revealedCoins.insert(nextCoin.id)
            }
            sfxPlayer.play("sfx/correct.mp3", from: apiClient)
            handleInteraction()

            // Listen for the next coin after a short pause
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if revealedCoins.count < config.coins.count {
                    listenForNextCoin(targetIPA: targetIPA)
                }
            }
        }
    }

    // MARK: - Interaction handling (SAME as SoundModelingScreenView)

    private func handleInteraction() {
        interactionCount += 1
        if interactionCount >= totalCoins {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                transitionToCelebration()
            }
        }
    }

    // MARK: - Narration

    private func startIntroNarration() {
        let text = "Make the *R* sound to reveal a coin!"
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

    private func startCelebrationNarration() {
        let text = "Great job! You revealed all the coins!"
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

// MARK: - Layout

struct TreasureCoinsLayout {
    let size: CGSize
    let chestAspect: CGFloat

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

    var chestRect: CGRect {
        let regionX = columnRect.maxX + gap
        let regionW = size.width - margin - regionX
        let regionH = size.height - 2 * margin
        let h = min(regionH, regionW / chestAspect)
        let w = h * chestAspect
        let x = regionX + (regionW - w) / 2
        let y = margin + (regionH - h) * 0.7
        return CGRect(x: x, y: y, width: w, height: h)
    }

    var buttonSize: CGSize {
        let h = min(max(chestRect.height * 0.13, 48), isCompact ? 64 : 88)
        return CGSize(width: h * 2.2, height: h)
    }
    var buttonFontSize: CGFloat { buttonSize.height * 0.5 }
    var buttonCenter: CGPoint {
        CGPoint(x: chestRect.midX, y: chestRect.minY + chestRect.height * 0.815)
    }
}
