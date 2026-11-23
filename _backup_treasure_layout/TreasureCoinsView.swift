import SwiftUI

// MARK: - Config (from JSON payload)

struct TreasureCoinsConfig: Codable, Sendable {
    let backgroundAsset: String
    let chestAsset: String
    let slotAsset: String
    let chestImageWidth: Int
    let chestImageHeight: Int
    let coins: [CoinSlot]

    struct CoinSlot: Codable, Sendable, Identifiable {
        let id: String
        let asset: String   // gold coin image
        let x: Double        // center x as fraction of chest image width
        let y: Double        // center y as fraction of chest image height
        let diameter: Double // as fraction of chest image width
    }
}

// MARK: - Screen view

struct TreasureCoinsScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient

    @State private var phase: Phase = .intro
    @State private var revealedCoins: Set<String> = []
    @State private var flippingCoin: String?
    @State private var showActionButton = false

    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack)?
    @State private var sfxPlayer = RemoteAudioPlayer()

    private var config: TreasureCoinsConfig? { screen.treasureCoins }

    enum Phase { case intro, playing, celebration }
    private var beemooCentered: Bool { phase == .intro }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Beach background
                if let bg = config?.backgroundAsset {
                    RemoteImage(filename: bg)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .ignoresSafeArea()
                }

                // Treasure chest with coins
                if let config {
                    chestView(config: config, size: geo.size)
                }

                // Pirate BEEMOO
                pirateBEEMOO(size: geo.size)

                // Speech bubble
                if let vm = bubbleVM {
                    NarratedBubble(vm: vm, contentWidth: min(geo.size.width * (beemooCentered ? 0.4 : 0.3), 300))
                        .position(
                            x: beemooCentered ? geo.size.width * 0.38 : geo.size.width * 0.22,
                            y: beemooCentered ? geo.size.height * 0.2 : geo.size.height * 0.08
                        )
                }

                // Intro: Go button
                if showActionButton && phase == .intro {
                    Button { startPlaying() } label: {
                        Text("Go!")
                            .font(.baloo2(28))
                            .foregroundStyle(.white)
                            .frame(width: 120, height: 56)
                            .background(Capsule().fill(Color(hex: "E9503F")))
                            .bmRaisedShadow()
                    }
                    .buttonStyle(.plain)
                    .position(x: geo.size.width * 0.5, y: geo.size.height * 0.88)
                    .transition(.scale.combined(with: .opacity))
                }

                // Progress counter
                if phase == .playing {
                    Text("\(revealedCoins.count) / \(config?.coins.count ?? 8)")
                        .font(.nunito(14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.4)))
                        .position(x: geo.size.width - 60, y: 25)
                }
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/r-sound")
            phase = .intro
            startIntroNarration()
        }
        .onDisappear {
            narrationTrack?.stop()
            phonemeDetector.stop()
        }
    }

    // MARK: - Chest + coins

    private func chestView(config: TreasureCoinsConfig, size: CGSize) -> some View {
        // Size the chest to fit nicely in the center
        let chestW = size.width * 0.65
        let chestAR = CGFloat(config.chestImageWidth) / CGFloat(config.chestImageHeight)
        let chestH = chestW / chestAR

        return ZStack {
            // Chest image
            RemoteImage(filename: config.chestAsset)
                .scaledToFit()
                .frame(width: chestW, height: chestH)

            // Coin slots overlaid on the chest
            ForEach(config.coins) { coin in
                coinView(coin: coin, chestW: chestW, chestH: chestH)
            }
        }
        .position(x: size.width * 0.52, y: size.height * 0.5)
    }

    private func coinView(coin: TreasureCoinsConfig.CoinSlot, chestW: CGFloat, chestH: CGFloat) -> some View {
        let coinSize = CGFloat(coin.diameter) * chestW
        let x = CGFloat(coin.x) * chestW - chestW / 2
        let y = CGFloat(coin.y) * chestH - chestH / 2
        let isRevealed = revealedCoins.contains(coin.id)
        let isFlipping = flippingCoin == coin.id

        return ZStack {
            if isRevealed {
                // Gold coin (revealed)
                RemoteImage(filename: coin.asset)
                    .scaledToFit()
                    .frame(width: coinSize, height: coinSize)
                    .shadow(color: .yellow.opacity(0.6), radius: 8)
            } else {
                // Empty slot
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

    // MARK: - Pirate BEEMOO

    private func pirateBEEMOO(size: CGSize) -> some View {
        RemoteImage(filename: "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png")
            .scaledToFit()
            .frame(
                width: beemooCentered ? size.width * 0.2 : size.width * 0.09,
                height: beemooCentered ? size.height * 0.42 : size.height * 0.2
            )
            .position(
                x: beemooCentered ? size.width * 0.14 : size.width * 0.06,
                y: beemooCentered ? size.height * 0.45 : size.height * 0.15
            )
            .animation(.spring(duration: 0.6, bounce: 0.2), value: phase)
    }

    // MARK: - Phoneme detection

    private func startListeningForR() {
        let targetIPA = PhonemeDetector.soundToPhoneme["r"] ?? "ɹ"
        listenForNextCoin(targetIPA: targetIPA)
    }

    private func listenForNextCoin(targetIPA: String) {
        guard let config else { return }
        guard let nextCoin = config.coins.first(where: { !revealedCoins.contains($0.id) }) else {
            return  // All coins revealed
        }

        phonemeDetector.startListening(for: targetIPA) { [self] in
            // Flip the coin
            withAnimation(.easeInOut(duration: 0.25)) {
                flippingCoin = nextCoin.id
            }
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.spring(duration: 0.4, bounce: 0.3)) {
                    revealedCoins.insert(nextCoin.id)
                    flippingCoin = nil
                }
                sfxPlayer.play("sfx/correct.mp3", from: apiClient)

                // Check completion
                if revealedCoins.count >= config.coins.count {
                    try? await Task.sleep(for: .milliseconds(500))
                    startCelebration()
                } else {
                    try? await Task.sleep(for: .milliseconds(300))
                    listenForNextCoin(targetIPA: targetIPA)
                }
            }
        }
    }

    // MARK: - Narration + phases

    private func startIntroNarration() {
        guard let track = narrationTrack else { return }
        let text = "Make the *R* sound to reveal a coin!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: track)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()

        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            withAnimation(.spring(duration: 0.35)) {
                showActionButton = true
            }
        }
    }

    private func startPlaying() {
        guard let track = narrationTrack else { return }
        withAnimation(.spring(duration: 0.5, bounce: 0.15)) {
            phase = .playing
            showActionButton = false
        }
        let text = "Say *R*!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: track)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()

        Task {
            try? await Task.sleep(for: .milliseconds(800))
            startListeningForR()
        }
    }

    private func startCelebration() {
        guard let track = narrationTrack else { return }
        phonemeDetector.stop()
        phase = .celebration
        let text = "Great job! You revealed all the coins!"
        let vm = NarratedBubbleVM(markerText: text, narrationTrack: track)
        vm.isNarrationOff = !settings.narrationEnabled
        self.bubbleVM = vm
        vm.startNarration()

        Task {
            while !(bubbleVM?.narrationFinished ?? true) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? await Task.sleep(for: .milliseconds(1500))
            onAdvance()
        }
    }
}
