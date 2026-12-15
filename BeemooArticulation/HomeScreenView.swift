import SwiftUI

// MARK: - Home (rows per category, ABCmouse-style)
//
// Reads top to bottom:
//   [⚙︎ grown-ups]  [child · ★]                         [sticker book]
//   [Keep going / Let's get started card]  [Today's goal]
//   Clear Speech            → a sideways row of sound worlds (S, R, L, F, …)
//   Words & Concepts        → "Coming soon" teaser
//   Putting It Together     → "Coming soon" teaser
//   Social Communication    → "Coming soon" teaser
// Works in landscape (as designed) and portrait. Sizes come from the screen, so it composes the same
// on an iPhone SE and a 13" iPad.

struct HomeScreenView: View {
    @Binding var path: NavigationPath
    let onGrownUps: () -> Void
    let onStickerBook: () -> Void

    @Environment(\.openRoadMap) private var openRoadMap
    @Environment(APIClient.self) private var apiClient
    @Environment(SProgressStore.self) private var sProgress
    @Environment(TrialLogger.self) private var trialLogger
    @Environment(RunnerSettings.self) private var runnerSettings
    @Environment(ProfileStore.self) private var profileStore

    @State private var wiggling: String?

    private static let dailyGoal = 5

    var body: some View {
        GeometryReader { geo in
            let m = HomeMetrics(size: geo.size)
            VStack(spacing: 0) {
                topBar(m)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: m.sectionGap) {
                        heroRow(m)
                            .padding(.horizontal, m.side)
                        clearSpeechRow(m)
                        ForEach(comingSoon, id: \.key) { umbrella in
                            teaser(umbrella, m: m)
                                .padding(.horizontal, m.side)
                        }
                    }
                    .padding(.top, m.sectionGap)
                    .padding(.bottom, m.sectionGap * 1.5)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(Color(hex: "FFF4D6").ignoresSafeArea())
    }

    // MARK: - Top bar

    private func topBar(_ m: HomeMetrics) -> some View {
        HStack(spacing: 10 * m.k) {
            Button(action: onGrownUps) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 20 * m.k, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: m.barButton, height: m.barButton)
            }
            .buttonStyle(.chunkyCircle(Color.bmNavy, side: Color(hex: "121A3D"), depth: 3, rim: 3))
            .accessibilityLabel("Grown-ups: settings and progress")

            HStack(spacing: 6 * m.k) {
                Text(String(apiClient.childName.prefix(1)))
                    .font(.baloo2(16 * m.k))
                    .foregroundStyle(.white)
                    .frame(width: m.barButton * 0.8, height: m.barButton * 0.8)
                    .background(Circle().fill(Color(hex: "FF8A3D")))
                Text(apiClient.childName)
                    .font(.baloo2(16 * m.k))
                    .foregroundStyle(Color.bmNavy)
                Image(systemName: "star.fill")
                    .font(.system(size: 15 * m.k))
                    .foregroundStyle(Color.bmYellow)
                Text("\(sProgress.completedLevelCount)")
                    .font(.baloo2(16 * m.k))
                    .foregroundStyle(Color.bmNavy)
            }
            .padding(.leading, 3 * m.k)
            .padding(.trailing, 12 * m.k)
            .padding(.vertical, 3 * m.k)
            .background(Capsule().fill(.white))
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            Button(action: onStickerBook) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 19 * m.k, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: m.barButton, height: m.barButton)
            }
            .buttonStyle(.chunkyCircle(Color(hex: "FF8A3D"), side: Color(hex: "C9601F"), depth: 3, rim: 3))
            .accessibilityLabel("Sticker book")
        }
        .padding(.horizontal, m.side)
        .padding(.vertical, m.barPadV)
        .background {
            UnevenRoundedRectangle(bottomLeadingRadius: 26 * m.k, bottomTrailingRadius: 26 * m.k)
                .fill(Color.bmYellow)
                .shadow(color: Color(hex: "E0A400"), radius: 0, y: 4)
                // Edge to edge: past the notch and the rounded corners on a sideways iPhone
                .ignoresSafeArea(edges: [.top, .horizontal])
        }
        .zIndex(1)
    }

    // MARK: - Keep going / get started + today's goal

    private enum Suggestion {
        case keepGoing(sound: SpeechSound, level: Int, levelName: String, of: Int)
        case start(sound: SpeechSound, level: Int, levelName: String)
    }

    /// Only the S world records progress so far; the others start at level 1.
    private var suggestion: Suggestion {
        let levels = LegacySoundMapView.levels
        let s = SpeechSound.all.first { $0.id == "s" }!
        let started = sProgress.completedLevelCount > 0
        let allDone = sProgress.completedLevelCount >= levels.count
        if started && !allDone {
            let level = min(sProgress.highestUnlockedLevel, levels.count)
            return .keepGoing(sound: s, level: level, levelName: levels[level - 1].name, of: levels.count)
        }
        if allDone, let next = SpeechSound.all.first(where: { $0.isLive && $0.id != "s" }) {
            return .start(sound: next, level: 1, levelName: "Level 1")
        }
        return .start(sound: s, level: 1, levelName: levels[0].name)
    }

    @ViewBuilder
    private func heroRow(_ m: HomeMetrics) -> some View {
        if m.heroSideBySide {
            HStack(alignment: .top, spacing: 14 * m.k) {
                heroCard(m, width: m.heroWidth)
                goalCard(m).frame(width: m.goalWidth, height: m.heroHeight)
                Spacer(minLength: 0)
            }
        } else {
            VStack(spacing: 12 * m.k) {
                heroCard(m, width: max(0, m.size.width - m.side * 2))
                goalCard(m)
            }
        }
    }

    private func heroCard(_ m: HomeMetrics, width: CGFloat) -> some View {
        let sug = suggestion
        let (tag, tagColor, sound, line1, line2): (String, Color, SpeechSound, String, String) = {
            switch sug {
            case let .keepGoing(sound, level, name, of):
                return ("Keep going!", Color.bmNavy, sound, "\(sound.letter) Sound · Level \(level) of \(of)", name)
            case let .start(sound, level, name):
                let first = name == "Level \(level)" ? "Level \(level)" : "Level \(level) · \(name)"
                return ("Let's get started!", Color(hex: "E0457B"), sound, first, "Start with the \(sound.letter) Sound")
            }
        }()
        let isStart: Bool = { if case .start = sug { return true }; return false }()

        return Button { openWorld(sound) } label: {
            ZStack(alignment: .topLeading) {
                RemoteImage(filename: HomeArt.background(for: sound.id) ?? "")
                    .scaledToFill()
                    .frame(width: width, height: m.heroHeight)
                    .clipped()
                    .background(sound.face)

                Text(tag)
                    .font(.baloo2(13 * m.k))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10 * m.k)
                    .background(Capsule().fill(tagColor))
                    .padding(10 * m.k)

                RemoteImage(filename: isStart ? "mascot/BEEMOO_04_Smiling_Happy.png" : "mascot/BEEMOO_02_Flying_Hovering.png")
                    .scaledToFit()
                    .frame(height: m.heroHeight * 0.44)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 14 * m.k)
                    .padding(.top, 4 * m.k)

                VStack {
                    Spacer(minLength: 0)
                    HStack(spacing: 10 * m.k) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(line1)
                                .font(.nunito(12 * m.k))
                                .foregroundStyle(Color.bmNavy60)
                            Text(line2)
                                .font(.baloo2(17 * m.k))
                                .foregroundStyle(Color.bmNavy)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill")
                            .font(.system(size: 20 * m.k, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: m.playSize, height: m.playSize)
                            .background(Circle().fill(Color.bmConceptGreen))
                            .overlay { Circle().stroke(.white, lineWidth: 3) }
                            .shadow(color: Color(hex: "2E7D32"), radius: 0, y: 3)
                    }
                    .padding(.leading, 12 * m.k)
                    .padding(.trailing, 8 * m.k)
                    .padding(.vertical, 6 * m.k)
                    .background(RoundedRectangle(cornerRadius: 16 * m.k).fill(.white))
                    .padding(10 * m.k)
                }
            }
            .frame(width: width, height: m.heroHeight)
            .clipShape(RoundedRectangle(cornerRadius: 22 * m.k))
            .overlay { RoundedRectangle(cornerRadius: 22 * m.k).stroke(.white, lineWidth: 4) }
            .shadow(color: Color.bmNavy.opacity(0.18), radius: 0, y: 5)
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("\(tag) \(line2), \(line1)")
    }

    private func goalCard(_ m: HomeMetrics) -> some View {
        let done = min(apiClient.activitiesCompletedToday, Self.dailyGoal)
        let left = Self.dailyGoal - done
        return VStack(alignment: .leading, spacing: 6 * m.k) {
            Text("Today's goal")
                .font(.baloo2(16 * m.k))
                .foregroundStyle(Color.bmNavy)
            HStack(spacing: 5 * m.k) {
                ForEach(0..<Self.dailyGoal, id: \.self) { i in
                    Image(systemName: "checkmark")
                        .font(.system(size: 12 * m.k, weight: .heavy))
                        .foregroundStyle(i < done ? .white : Color(hex: "B8C2D8"))
                        .frame(width: 24 * m.k, height: 24 * m.k)
                        .background(Circle().fill(i < done ? Color.bmConceptGreen : Color(hex: "EEF2FA")))
                }
                Image(systemName: "gift.fill")
                    .font(.system(size: 20 * m.k))
                    .foregroundStyle(Color(hex: "E0457B"))
            }
            Text(done == 0 ? "Finish \(Self.dailyGoal) activities for a sticker!"
                 : left == 0 ? "You earned today's sticker!"
                 : "\(left) more \(left == 1 ? "activity" : "activities") for a sticker!")
                .font(.nunito(13 * m.k))
                .foregroundStyle(Color.bmNavy60)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12 * m.k)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22 * m.k).fill(.white))
        .shadow(color: Color.bmNavy.opacity(0.12), radius: 0, y: 5)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Clear Speech row

    private func clearSpeechRow(_ m: HomeMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8 * m.k) {
            sectionHeader(title: clearSpeech?.title ?? "Clear Speech", subtitle: "Practice speech sounds",
                          icon: clearSpeech?.iconName ?? "ico_speech", m: m)
                .padding(.horizontal, m.side)
            ScrollView(.horizontal) {
                HStack(spacing: 14 * m.k) {
                    ForEach(SpeechSound.all) { sound in
                        worldCard(sound, m: m)
                    }
                }
                .padding(.horizontal, m.side)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func worldCard(_ sound: SpeechSound, m: HomeMetrics) -> some View {
        let done = sound.id == "s" ? sProgress.completedLevelCount : 0
        let total = sound.id == "s" ? LegacySoundMapView.levels.count : 8
        return Button { openWorld(sound) } label: {
            ZStack(alignment: .topLeading) {
                Group {
                    if let bg = HomeArt.background(for: sound.id) {
                        RemoteImage(filename: bg).scaledToFill()
                    } else {
                        sound.face
                    }
                }
                .frame(width: m.cardWidth, height: m.cardHeight)
                .clipped()

                if let art = sound.art {
                    RemoteImage(filename: art)
                        .scaledToFit()
                        .frame(height: m.cardHeight * 0.58)
                        .frame(width: m.cardWidth, height: m.cardHeight - m.cardStrip, alignment: .bottomTrailing)
                        .padding(.trailing, 4 * m.k)
                } else {
                    Text(sound.emoji)
                        .font(.system(size: m.cardHeight * 0.32))
                        .frame(width: m.cardWidth, height: m.cardHeight - m.cardStrip, alignment: .center)
                }

                Text(sound.letter)
                    .font(.baloo2(22 * m.k))
                    .foregroundStyle(sound.side)
                    .frame(width: 38 * m.k, height: 38 * m.k)
                    .background(Circle().fill(.white))
                    .padding(8 * m.k)

                VStack(alignment: .leading, spacing: 2 * m.k) {
                    Text("\(sound.letter) Sound")
                        .font(.baloo2(16 * m.k))
                        .foregroundStyle(.white)
                    if !sound.isLive || wiggling == sound.id {
                        Text("Coming soon")
                            .font(.nunito(12 * m.k))
                            .foregroundStyle(.white)
                    } else if done > 0 {
                        HStack(spacing: 3 * m.k) {
                            ForEach(0..<total, id: \.self) { i in
                                Circle()
                                    .fill(i < done ? Color.bmYellow : .white.opacity(0.5))
                                    .frame(width: 9 * m.k, height: 9 * m.k)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10 * m.k)
                .padding(.vertical, 5 * m.k)
                .frame(width: m.cardWidth, alignment: .leading)
                .background(sound.side)
                .frame(width: m.cardWidth, height: m.cardHeight, alignment: .bottom)

                if !sound.isLive {
                    Color.bmNavy.opacity(0.42)
                        .frame(width: m.cardWidth, height: m.cardHeight)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 28 * m.k, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: m.cardWidth, height: m.cardHeight - m.cardStrip)
                }
            }
            .frame(width: m.cardWidth, height: m.cardHeight)
            .clipShape(RoundedRectangle(cornerRadius: 20 * m.k))
            .overlay { RoundedRectangle(cornerRadius: 20 * m.k).stroke(.white, lineWidth: 4) }
            .shadow(color: Color.bmNavy.opacity(0.18), radius: 0, y: 5)
        }
        .buttonStyle(PressScale())
        .modifier(HomeShake(amount: wiggling == sound.id ? 1 : 0))
        .accessibilityLabel(sound.isLive ? "\(sound.letter) sound" : "\(sound.letter) sound, coming soon")
    }

    // MARK: - Coming-soon categories

    private var clearSpeech: Umbrella? { apiClient.catalog.umbrellas.first { $0.key == "clear-speech" } }
    /// Categories without content yet. The ones the parent picked in setup come first, in the
    /// order they picked them; the rest keep catalog order.
    private var comingSoon: [Umbrella] {
        let rest = apiClient.catalog.umbrellas.filter { $0.key != "clear-speech" }
        let picked = profileStore.profile?.focusAreas ?? []
        let rank = { (u: Umbrella) in picked.firstIndex(of: u.key) ?? (picked.count + (rest.firstIndex { $0.key == u.key } ?? 0)) }
        return rest.sorted { rank($0) < rank($1) }
    }

    private func teaser(_ umbrella: Umbrella, m: HomeMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8 * m.k) {
            sectionHeader(title: umbrella.title, subtitle: nil, icon: umbrella.iconName, m: m)
            HStack(spacing: 14 * m.k) {
                Image(umbrella.iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56 * m.k, height: 56 * m.k)
                    .opacity(0.5)
                VStack(alignment: .leading, spacing: 2) {
                    Label("Coming soon", systemImage: "lock.fill")
                        .font(.baloo2(16 * m.k))
                        .foregroundStyle(Color.bmNavy.opacity(0.8))
                    Text(umbrella.desc)
                        .font(.nunito(13 * m.k))
                        .foregroundStyle(Color.bmNavy60)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16 * m.k)
            .padding(.vertical, 12 * m.k)
            .frame(maxWidth: m.teaserWidth, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 20 * m.k)
                    .fill(.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20 * m.k)
                            .strokeBorder(Color(hex: "C8D2E6"), style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func sectionHeader(title: String, subtitle: String?, icon: String, m: HomeMetrics) -> some View {
        HStack(spacing: 8 * m.k) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(height: 26 * m.k)
            Text(title)
                .font(.baloo2(20 * m.k))
                .foregroundStyle(Color.bmNavy)
            if let subtitle {
                Text(subtitle)
                    .font(.nunito(13 * m.k))
                    .foregroundStyle(Color.bmNavy60)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Opening a world

    private func openWorld(_ sound: SpeechSound) {
        guard sound.isLive else {
            withAnimation(.default) { wiggling = sound.id }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                if wiggling == sound.id { withAnimation { wiggling = nil } }
            }
            return
        }
        switch sound.id {
        case "s":
            // The jungle map is landscape, like the games
            LandscapePresenter.present(
                SoundMapView(onDismiss: { LandscapePresenter.dismiss() })
                    .environment(apiClient)
                    .environment(trialLogger)
                    .environment(runnerSettings)
                    .environment(sProgress)
            )
        case "r": openRoadMap(.rPracticeHome)
        case "l": openRoadMap(.lPracticeHome)
        case "f": openRoadMap(.fPracticeHome)
        default: break
        }
    }
}

// MARK: - Art for each world's card

enum HomeArt {
    static func background(for soundId: String) -> String? {
        switch soundId {
        case "s": "s-sound/map/jungle_map_v4.png"
        case "r": "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Background.png"
        case "l": "l-sound/space/space_background.png"
        case "f": "f-sound/farm/farm_background.png"
        case "k": "k-sound/map/castle_map.png"
        default: nil
        }
    }
}

// MARK: - Metrics

/// Everything sized from the screen: phone landscape is the reference (k = 1); iPad scales up.
struct HomeMetrics {
    let size: CGSize
    var k: CGFloat {
        let short = min(size.width, size.height)
        return min(max(short / 390, 0.9), 1.35)
    }
    var isPhoneLandscape: Bool { size.height < 500 && size.width > size.height }
    var side: CGFloat { 16 * k }
    var sectionGap: CGFloat { (isPhoneLandscape ? 14 : 18) * k }
    var barButton: CGFloat { 42 * k }
    var barPadV: CGFloat { (isPhoneLandscape ? 6 : 10) * k }

    var heroSideBySide: Bool { size.width >= 600 }
    var heroHeight: CGFloat { (isPhoneLandscape ? 118 : 150) * k }
    var heroWidth: CGFloat { max(0, min(400 * k, (size.width - side * 2) * 0.62)) }
    var goalWidth: CGFloat { max(0, min(230 * k, size.width - side * 2 - heroWidth - 14 * k)) }
    var playSize: CGFloat { 46 * k }

    var cardWidth: CGFloat { (isPhoneLandscape ? 224 : 210) * k }
    var cardHeight: CGFloat { (isPhoneLandscape ? 168 : 176) * k }
    var cardStrip: CGFloat { 48 * k }
    var teaserWidth: CGFloat { 440 * k }
}

// MARK: - Small pieces

private struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

private struct HomeShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 6), y: 0))
    }
}
