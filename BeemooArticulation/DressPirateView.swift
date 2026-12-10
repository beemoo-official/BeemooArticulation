import SwiftUI

// MARK: - Config (from JSON payload)

/// "Dress the Pirate" (R level 4): every growling R sends the next outfit item flying off a
/// treasure-map scroll onto the kid. The kid art is one full picture per dressing stage
/// (stageAssets[0] = plain kid, stageAssets[n] = after item n), so items never need to line up.
struct DressPirateConfig: Codable, Sendable {
    let backgroundAsset: String
    let backgroundMotion: BeachMotionConfig?
    let scrollAsset: String
    let scrollImageWidth: Int
    let scrollImageHeight: Int
    let stageImageWidth: Int
    let stageImageHeight: Int
    /// stageAssets.count == items.count + 1
    let stageAssets: [String]
    let items: [Item]
    /// Optional wording / color so other sounds can reuse this game (L: suit up the astronaut).
    /// Without them it is the R pirate game.
    let introText: String?
    let promptText: String?
    let celebrationText: String?
    let buttonColor: String?

    struct Item: Codable, Sendable, Identifiable {
        let id: String
        let asset: String
        /// The item cut out exactly as it looks on the kid (same pixels as the stage picture)
        let wornAsset: String
        /// Where the worn cut-out sits on the stage picture, as fractions of its size (0...1)
        let wornX: Double
        let wornY: Double
        let wornW: Double
        let wornH: Double
    }
}

// MARK: - Screen view

struct DressPirateScreenView: View {
    let screen: ScreenConfig
    let activityId: String
    let settings: RunnerSettings
    let trialLogger: TrialLogger
    let onAdvance: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case intro, playing, celebration }

    @State private var phase: Phase = .intro
    @State private var showGo = false
    /// How many items the kid is wearing (also the index of the stage picture shown)
    @State private var dressed = 0
    /// The item currently flying from its scroll to the kid
    @State private var flying: Int?
    @State private var flightProgress: CGFloat = 0
    @State private var poofCount = 0
    @State private var kidBounce = false
    @State private var busy = false
    /// An R heard while the previous item was still flying in
    @State private var queuedR = false

    @State private var phonemeDetector = PhonemeDetector()
    @State private var bubbleVM: NarratedBubbleVM?
    @State private var narrationTrack: (any NarrationTrack) = SystemNarrationTrack()
    @State private var sfxPlayer = RemoteAudioPlayer()
    @State private var praise = PraisePlayer()

    private var config: DressPirateConfig? { screen.dressPirate }
    private var beemooAsset: String { screen.mascotAsset ?? "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png" }
    private var soundId: String { screen.concept.lowercased() }
    private var buttonColor: Color { Color(hex: config?.buttonColor ?? "E9503F") }

    private let flightDuration = 0.8
    private let fadeDuration = 0.25

    var body: some View {
        GeometryReader { geo in
            if let config {
                let layout = DressPirateLayout(size: geo.size, config: config)
                ZStack(alignment: .topLeading) {
                    scrolls(config: config, layout: layout)
                    kid(config: config, layout: layout)
                    flyingItem(config: config, layout: layout)
                    header(layout: layout)
                    actionButton(layout: layout)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .background {
            if let config {
                BeachMotionBackground(imageAsset: config.backgroundAsset, motion: config.backgroundMotion)
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            narrationTrack = VoiceClipNarrationTrack(apiClient: apiClient, folder: "voice/\(soundId)-sound")
            praise.configure(apiClient: apiClient)
            speak(config?.introText ?? "Make the growling *R* sound to dress the pirate!") {
                withAnimation(.spring(duration: 0.35)) { showGo = true }
            }
        }
        .onDisappear {
            bubbleVM?.cancel()
            phonemeDetector.stop()
            narrationTrack.stop()
            praise.stop()
        }
    }

    // MARK: - Scrolls

    private func scrolls(config: DressPirateConfig, layout L: DressPirateLayout) -> some View {
        ForEach(0..<2, id: \.self) { side in
            let rect = side == 0 ? L.leftScroll : L.rightScroll
            ZStack {
                RemoteImage(filename: config.scrollAsset)
                    .frame(width: rect.width, height: rect.height)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)

            ForEach(0..<min(5, max(0, config.items.count - side * 5)), id: \.self) { row in
                let index = side * 5 + row
                slotItem(config.items[index], index: index, center: L.slotCenter(index), size: L.itemSize)
            }
        }
    }

    private func slotItem(_ item: DressPirateConfig.Item, index: Int, center: CGPoint, size: CGFloat) -> some View {
        let used = index < dressed || index == flying
        let isNext = index == dressed && flying == nil && phase == .playing
        return ZStack {
            if isNext {
                GlowPulse(size: size)
            }
            RemoteImage(filename: item.asset)
                .scaledToFit()
                .frame(width: size, height: size)
                .opacity(used ? 0.28 : 1)
                .scaleEffect(isNext ? 1.12 : 1)
            if index < dressed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size * 0.34, weight: .bold))
                    .foregroundStyle(.white, Color(hex: "2FAE5B"))
                    .offset(x: size * 0.36, y: size * 0.3)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.4), value: isNext)
        .animation(.easeInOut(duration: 0.3), value: used)
        .position(center)
    }

    // MARK: - Kid

    private func kid(config: DressPirateConfig, layout L: DressPirateLayout) -> some View {
        let r = L.kidRect
        return ZStack {
            // All stage pictures stay loaded; only the current one is visible, so swaps are instant.
            ForEach(Array(config.stageAssets.enumerated()), id: \.offset) { i, asset in
                RemoteImage(filename: asset)
                    .scaledToFit()
                    .frame(width: r.width, height: r.height)
                    .opacity(i == min(dressed, config.stageAssets.count - 1) ? 1 : 0)
            }
            PoofView(trigger: poofCount, size: r.width * 0.9)
                .frame(width: r.width, height: r.height)
        }
        .frame(width: r.width, height: r.height)
        .scaleEffect(kidBounce ? 1.04 : 1, anchor: .bottom)
        .position(x: r.midX, y: r.midY)
        .allowsHitTesting(false)
    }

    // MARK: - Flying item

    @ViewBuilder
    private func flyingItem(config: DressPirateConfig, layout L: DressPirateLayout) -> some View {
        if let index = flying, config.items.indices.contains(index) {
            let item = config.items[index]
            let size = L.itemSize
            let startRect = CGRect(x: L.slotCenter(index).x - size / 2, y: L.slotCenter(index).y - size / 2,
                                   width: size, height: size)
            FlyingClothing(progress: flightProgress, iconAsset: item.asset, wornAsset: item.wornAsset,
                           startRect: startRect, endRect: L.kidRect(worn: item),
                           lift: L.kidRect.height * 0.15)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    // MARK: - Header (BEEMOO + bubble)

    private func header(layout L: DressPirateLayout) -> some View {
        HStack(alignment: .center, spacing: L.isCompact ? 4 : 10) {
            RemoteImage(filename: beemooAsset)
                .scaledToFit()
                .frame(width: L.beemooSize, height: L.beemooSize)
            if let vm = bubbleVM {
                NarratedBubble(vm: vm, contentWidth: L.bubbleWidth, fontSize: L.bubbleFontSize)
            }
        }
        .frame(width: L.headerRect.width, height: L.headerRect.height)
        .position(x: L.headerRect.midX, y: L.headerRect.midY)
    }

    // MARK: - Go / adult confirm button

    @ViewBuilder
    private func actionButton(layout L: DressPirateLayout) -> some View {
        let size = L.buttonSize
        if phase == .intro && showGo {
            Button { startPlaying() } label: {
                Text("Go!")
                    .font(.baloo2(size * 0.42))
                    .foregroundStyle(.white)
                    .frame(width: size * 1.8, height: size * 0.8)
                    .background(Capsule().fill(buttonColor))
                    .bmRaisedShadow()
            }
            .buttonStyle(.plain)
            .position(L.goCenter)
            .transition(.scale.combined(with: .opacity))
        }
    }

    // MARK: - Flow

    private func startPlaying() {
        withAnimation(.spring(duration: 0.4)) {
            showGo = false
            phase = .playing
        }
        // Start listening only after BEEMOO finishes "Say R!", so the mic doesn't hear his R.
        speak(config?.promptText ?? "Say *R*!") { [self] in
            guard phase == .playing else { return }
            listenForR()
        }
    }

    private func listenForR() {
        let targetIPA = PhonemeDetector.soundToPhoneme[soundId] ?? "ɹ"
        phonemeDetector.startListening(for: targetIPA) { [self] in
            // Same pattern as the coin game: act on the R, listen again 0.3 s later.
            // An R heard while an item is still flying is saved and used the moment it lands.
            if busy { queuedR = true } else { dressNext(byTap: false) }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard phase == .playing else { return }
                listenForR()
            }
        }
    }

    private func dressNext(byTap: Bool) {
        guard phase == .playing, !busy, let config, dressed < config.items.count else { return }
        busy = true
        let index = dressed

        flightProgress = 0
        flying = index
        withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: flightDuration)) {
            flightProgress = 1
        }

        Task {
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.05 : flightDuration))
            // The item has landed exactly where it sits on the kid, already showing the worn pixels.
            // Swap the stage picture underneath (identical pixels), then fade the overlay away.
            sfxPlayer.play("sfx/correct.mp3", from: apiClient)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { dressed = index + 1 }
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.easeOut(duration: fadeDuration)) { flying = nil }
            try? await Task.sleep(for: .seconds(fadeDuration))
            poofCount += 1
            withAnimation(.spring(duration: 0.18)) { kidBounce = true }
            try? await Task.sleep(for: .milliseconds(180))
            withAnimation(.spring(duration: 0.35, bounce: 0.5)) { kidBounce = false }

            trialLogger.log(TrialRecord(
                id: UUID(), screenId: screen.n, activityId: activityId,
                concept: screen.concept, firstTry: true, attempts: 1, timestamp: Date(),
                stimulusId: "dress_\(config.items[index].id)", stimulusType: "sound",
                firstAttemptOutcome: byTap ? "adult_confirmed" : "correct"
            ))

            if dressed >= config.items.count {
                try? await Task.sleep(for: .milliseconds(400))
                startCelebration()
            } else {
                // No spoken praise between items (like the coin game): the mic keeps listening,
                // and a praise clip from the speaker would dress the next item by itself.
                busy = false
                guard phase == .playing else { return }
                if queuedR {
                    queuedR = false
                    dressNext(byTap: false)
                }
            }
        }
    }

    private func startCelebration() {
        phonemeDetector.stop()
        withAnimation { phase = .celebration }
        poofCount += 1
        withAnimation(.spring(duration: 0.3, bounce: 0.6).repeatCount(3, autoreverses: true)) { kidBounce = true }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.spring(duration: 0.3)) { kidBounce = false }
        }
        speak(config?.celebrationText ?? "Arrr! You dressed the pirate!") {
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
                if bubbleVM?.isCancelled == true { return }   // screen closed: stop waiting
                try? await Task.sleep(for: .milliseconds(50))
            }
            done()
        }
    }
}

// MARK: - Flight along an arc

/// Flies the scroll icon along a curved path and grows it into the exact rectangle the item
/// occupies on the kid. Over the last part of the flight the icon cross-fades into the worn
/// cut-out, so it lands looking exactly like the stage picture it is about to become.
private struct FlyingClothing: View, Animatable {
    var progress: CGFloat
    let iconAsset: String
    let wornAsset: String
    let startRect: CGRect
    let endRect: CGRect
    let lift: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = min(max(progress, 0), 1)
        let start = CGPoint(x: startRect.midX, y: startRect.midY)
        let end = CGPoint(x: endRect.midX, y: endRect.midY)
        let control = CGPoint(x: (start.x + end.x) / 2, y: min(start.y, end.y) - lift)
        let u = 1 - t
        let x = u * u * start.x + 2 * u * t * control.x + t * t * end.x
        let y = u * u * start.y + 2 * u * t * control.y + t * t * end.y
        // Size eases from the icon square to the worn rectangle, with a small "pop" mid-flight
        let g = t * t * (3 - 2 * t)
        let pop = 1 + 0.12 * sin(.pi * t)
        let w = (startRect.width + (endRect.width - startRect.width) * g) * pop
        let h = (startRect.height + (endRect.height - startRect.height) * g) * pop
        // Cross-fade icon -> worn cut-out over the last 45% of the flight
        let s = min(max((t - 0.55) / 0.45, 0), 1)
        let blend = s * s * (3 - 2 * s)

        ZStack {
            RemoteImage(filename: iconAsset)
                .scaledToFit()
                .frame(width: w, height: h)
                // The worn piece (on top) fades in first; the icon only fades out once it is mostly covered,
                // so the item never looks see-through mid-blend.
                .opacity(1 - min(max((blend - 0.35) / 0.65, 0), 1))
            RemoteImage(filename: wornAsset)
                .frame(width: w, height: h)
                .opacity(blend)
        }
        .rotationEffect(.degrees(Double(sin(.pi * t)) * 10))
        .shadow(color: .black.opacity(0.25 * Double(1 - blend)), radius: 8, y: 6)
        .position(x: x, y: y)
    }
}

// MARK: - Pulsing glow behind the next item

private struct GlowPulse: View {
    let size: CGFloat
    @State private var on = false

    var body: some View {
        // Parchment is already yellow, so the highlight is a white glow inside a bold gold ring
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.5), Color.white.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: size * 0.62))
            Circle()
                .strokeBorder(Color(hex: "F2A900"), lineWidth: max(3, size * 0.05))
                .shadow(color: Color(hex: "F2A900").opacity(0.8), radius: 6)
        }
        .frame(width: size * 1.18, height: size * 1.18)
            .scaleEffect(on ? 1.06 : 0.94)
            .opacity(on ? 1 : 0.7)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

// MARK: - Poof of stars when an item lands

private struct PoofView: View {
    let trigger: Int
    let size: CGFloat
    @State private var burst = false

    var body: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { i in
                let angle = CGFloat(i) / 10 * 2 * .pi
                Image(systemName: i.isMultiple(of: 2) ? "star.fill" : "sparkle")
                    .font(.system(size: size * (i.isMultiple(of: 2) ? 0.07 : 0.06), weight: .bold))
                    .foregroundStyle(i.isMultiple(of: 3) ? Color.white : Color.bmYellow)
                    .offset(x: burst ? cos(angle) * size * 0.5 : 0,
                            y: burst ? sin(angle) * size * 0.5 : 0)
                    .scaleEffect(burst ? 1 : 0.3)
                    .opacity(burst ? 0 : (trigger == 0 ? 0 : 1))
            }
        }
        .onChange(of: trigger) { _, _ in
            burst = false
            withAnimation(.easeOut(duration: 0.6)) { burst = true }
        }
    }
}

// MARK: - Layout

struct DressPirateLayout {
    let size: CGSize
    let config: DressPirateConfig

    var isCompact: Bool { size.height < 600 }
    var margin: CGFloat { isCompact ? 8 : 20 }
    var gap: CGFloat { isCompact ? 8 : 18 }
    /// Room the runner's home button needs in the top-left corner
    private var chromeBottom: CGFloat { 14 + 44 + (isCompact ? 4 : 10) }

    private var scrollAspect: CGFloat {
        CGFloat(config.scrollImageWidth) / CGFloat(max(config.scrollImageHeight, 1))
    }
    private var kidAspect: CGFloat {
        CGFloat(config.stageImageWidth) / CGFloat(max(config.stageImageHeight, 1))
    }

    // Header band: BEEMOO + bubble, centered between the scrolls
    var headerHeight: CGFloat { isCompact ? 56 : min(max(size.height * 0.13, 80), 140) }
    var beemooSize: CGFloat { headerHeight * (isCompact ? 1.0 : 1.05) }
    var bubbleFontSize: CGFloat { isCompact ? 17 : 24 }

    // Scrolls hug the left and right edges, below the home button
    private var scrollTop: CGFloat { chromeBottom }
    private var scrollAvailH: CGFloat { size.height - scrollTop - margin }
    private var scrollSize: CGSize {
        // The parchment is stretched taller than its natural shape so the five items get bigger slots
        let w = min(size.width * (isCompact ? 0.22 : 0.25), scrollAvailH * scrollAspect * 1.45)
        return CGSize(width: w, height: min(scrollAvailH, w / scrollAspect * 1.45))
    }
    var leftScroll: CGRect {
        let s = scrollSize
        return CGRect(x: margin, y: scrollTop + (scrollAvailH - s.height) / 2, width: s.width, height: s.height)
    }
    var rightScroll: CGRect {
        let s = scrollSize
        return CGRect(x: size.width - margin - s.width, y: leftScroll.minY, width: s.width, height: s.height)
    }

    /// Items sit on the paper between the top and bottom rolls
    private func paperSlotRect(_ scroll: CGRect) -> CGRect {
        CGRect(x: scroll.minX, y: scroll.minY + scroll.height * 0.11,
               width: scroll.width, height: scroll.height * 0.78)
    }
    var itemSize: CGFloat {
        let slotH = paperSlotRect(leftScroll).height / 5
        return min(slotH * 1.0, leftScroll.width * 0.8)
    }
    func slotCenter(_ index: Int) -> CGPoint {
        let paper = paperSlotRect(index < 5 ? leftScroll : rightScroll)
        let slotH = paper.height / 5
        let row = CGFloat(index % 5)
        return CGPoint(x: paper.midX, y: paper.minY + slotH * (row + 0.5))
    }

    // Middle column between the scrolls
    private var middle: CGRect {
        let x = leftScroll.maxX + gap
        return CGRect(x: x, y: 0, width: rightScroll.minX - gap - x, height: size.height)
    }
    var headerRect: CGRect {
        CGRect(x: middle.minX, y: margin, width: middle.width, height: headerHeight)
    }
    var bubbleWidth: CGFloat {
        max(min(middle.width - beemooSize - 30, 520), 160)
    }

    var kidRect: CGRect {
        let top = headerRect.maxY + (isCompact ? 2 : 6)
        let availH = size.height - margin - top
        let h = min(availH, middle.width * 0.62 / kidAspect)
        let w = h * kidAspect
        return CGRect(x: middle.midX - w / 2, y: size.height - margin - h, width: w, height: h)
    }
    /// Where an item's worn cut-out sits on screen, on top of the kid picture
    func kidRect(worn item: DressPirateConfig.Item) -> CGRect {
        let k = kidRect
        return CGRect(x: k.minX + k.width * CGFloat(item.wornX), y: k.minY + k.height * CGFloat(item.wornY),
                      width: k.width * CGFloat(item.wornW), height: k.height * CGFloat(item.wornH))
    }

    var buttonSize: CGFloat { isCompact ? 56 : 76 }
    /// Go sits over the kid's legs; the mic button sits beside his feet
    var goCenter: CGPoint { CGPoint(x: middle.midX, y: kidRect.maxY - kidRect.height * 0.2) }
    var micCenter: CGPoint {
        let x = min(kidRect.maxX + gap + buttonSize / 2, middle.maxX - buttonSize / 2)
        return CGPoint(x: x, y: size.height - margin - buttonSize / 2)
    }
}
