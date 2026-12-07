import SwiftUI

/// The L sound's world: a starry space map with a glowing trail winding through 8 planet stops
/// to a rocket at the end. Astronaut BEEMOO guides the journey.
struct SpaceMapView: View {
    let onDismiss: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(TrialLogger.self) private var trialLogger
    @Environment(RunnerSettings.self) private var runnerSettings
    @Environment(SProgressStore.self) private var progressStore

    static let levels: [SpaceStop] = [
        SpaceStop(level: 1, name: "Make the L Sound"),
        SpaceStop(level: 2, name: "Hear the L Sound"),
        SpaceStop(level: 3, name: "Beginning L Words"),
        SpaceStop(level: 4, name: "Final L Words"),
        SpaceStop(level: 5, name: "Middle L Words"),
        SpaceStop(level: 6, name: "Beginning L Sentences"),
        SpaceStop(level: 7, name: "Final L Sentences"),
        SpaceStop(level: 8, name: "Middle L Sentences"),
    ]

    // TODO: L progress store; for now BEEMOO waits at stop 1 like the R map
    private var current: Int { 1 }

    private static let accent = Color(hex: "1E9BE0")
    private static let accentSide = Color(hex: "136AA0")
    private static let night = Color(hex: "0B1033")

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let layout = SpaceMapLayout(width: geo.size.width, wide: wide, count: Self.levels.count)
            ZStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        spaceMap(layout: layout)
                            .frame(width: layout.width, height: layout.height)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .defaultScrollAnchor(.bottom)
                    .onAppear {
                        proxy.scrollTo("space-stop-\(current)", anchor: .center)
                    }
                }

                VStack {
                    header(wide: wide)
                        .background(alignment: .top) {
                            LinearGradient(
                                colors: [Self.night, Self.night.opacity(0)],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: wide ? 170 : 140)
                            .padding(.horizontal, wide ? -28 : -16)
                            .offset(y: -70)
                            .ignoresSafeArea()
                        }
                    Spacer()
                    playButton(wide: wide)
                }
                .padding(.horizontal, wide ? 28 : 16)
                .padding(.bottom, wide ? 24 : 12)
            }
        }
        .background { SpaceMapBackground() }
    }

    // MARK: - Space trail

    private func spaceMap(layout: SpaceMapLayout) -> some View {
        ZStack {
            // Glowing trail
            SpaceTrailPath(points: layout.pathPoints)
                .stroke(Color(hex: "6C7BFF").opacity(0.35), style: StrokeStyle(lineWidth: layout.pathWidth + 14, lineCap: .round, lineJoin: .round))
                .blur(radius: 6)
            SpaceTrailPath(points: layout.pathPoints)
                .stroke(Color(hex: "2A3580"), style: StrokeStyle(lineWidth: layout.pathWidth, lineCap: .round, lineJoin: .round))
            SpaceTrailPath(points: layout.pathPoints)
                .stroke(.white.opacity(0.75), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 14]))

            // Map decorations
            SpaceDecorations(layout: layout)

            // Rocket waiting at the top
            Text("🚀")
                .font(.system(size: layout.nodeSize * 0.9))
                .rotationEffect(.degrees(-45))
                .shadow(color: Color(hex: "FFD700").opacity(0.6), radius: 10)
                .position(layout.finish)

            Text("🌟")
                .font(.system(size: layout.nodeSize * 0.5))
                .position(x: layout.finish.x + layout.nodeSize * 0.7, y: layout.finish.y - layout.nodeSize * 0.3)

            // Level stops
            ForEach(Self.levels) { stop in
                stopButton(stop, layout: layout)
                    .position(layout.center(stop.level))
                    .id("space-stop-\(stop.level)")
            }

            // Astronaut BEEMOO floats over the current stop
            if let here = Self.levels.first(where: { $0.level == current }) {
                FloatingAstronautBeemoo(size: layout.nodeSize * 1.05)
                    .position(
                        x: layout.center(here.level).x + layout.towardMiddle(here.level) * layout.nodeSize * 0.15,
                        y: layout.center(here.level).y - layout.nodeSize * 1.05
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    private func stopButton(_ stop: SpaceStop, layout: SpaceMapLayout) -> some View {
        let isCurrent = stop.level == current
        let face = isCurrent ? Self.accent : Color(hex: "4A56A8")
        let side = isCurrent ? Self.accentSide : Color(hex: "2D3577")
        let size = layout.nodeSize

        return VStack(spacing: 4) {
            Button { launchLevel(stop.level) } label: {
                Text("\(stop.level)")
                    .font(.baloo2(size * 0.46))
                    .foregroundStyle(.white)
                    .shadow(color: side, radius: 0, y: 3)
                    .frame(width: size, height: size)
            }
            .buttonStyle(.chunkyCircle(face, side: side, depth: size * 0.09, rim: size * 0.05))
            .background { if isCurrent { PulseRing(color: Color(hex: "FFD700"), size: size) } }

            Text(stop.name)
                .font(.baloo2(layout.wide ? 15 : 12))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(hex: "2A3580")))
                .overlay { Capsule().stroke(Color(hex: "6C7BFF"), lineWidth: 2) }
        }
        .offset(y: layout.nodeSize * 0.42)
    }

    // MARK: - Header

    private func header(wide: Bool) -> some View {
        HStack(spacing: 12) {
            ChunkyBackButton(action: onDismiss)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text("L")
                    .font(.baloo2(wide ? 30 : 24))
                    .foregroundStyle(Self.accentSide)
                    .frame(width: wide ? 46 : 38, height: wide ? 46 : 38)
                    .background(Circle().fill(.white))
                Text("Space Mission")
                    .font(.baloo2(wide ? 28 : 21))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.leading, 6)
            .padding(.trailing, 16)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(hex: "2A3580")))
            .overlay { Capsule().stroke(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.3), radius: 4, y: 3)
            Spacer(minLength: 0)
            // Flashcard button placeholder
            Button { } label: {
                Image(systemName: "rectangle.stack.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(.chunkyCircle(Self.accent, side: Self.accentSide, depth: 4, rim: 3))
        }
    }

    // MARK: - Play button

    private func playButton(wide: Bool) -> some View {
        let stop = Self.levels[current - 1]
        return Button { launchLevel(stop.level) } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.fill")
                    .font(.system(size: wide ? 30 : 24, weight: .heavy))
                VStack(alignment: .leading, spacing: -4) {
                    Text("Blast Off!")
                        .font(.baloo2(wide ? 34 : 28))
                    Text(stop.name)
                        .font(.baloo2(wide ? 17 : 14))
                        .opacity(0.85)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, wide ? 40 : 30)
            .padding(.vertical, wide ? 12 : 8)
        }
        .buttonStyle(.chunky(Self.accent, side: Self.accentSide, radius: 40, depth: 8, rim: 4))
    }

    // MARK: - Launch

    private func launchLevel(_ level: Int) {
        let activityId = "l-sound-level-\(level)"
        guard let _ = Bundle.main.url(forResource: activityId, withExtension: "json") else {
            print("🚀 L sound level \(level) not built yet")
            return
        }
        let config = SeedData.loadActivityConfig(activityId)
        let runner = ActivityRunnerView(config: config) {
            LandscapePresenter.dismiss()
        }
        .environment(apiClient)
        .environment(trialLogger)
        .environment(runnerSettings)
        .environment(progressStore)
        LandscapePresenter.present(runner)
    }
}

// MARK: - Model

struct SpaceStop: Identifiable {
    let level: Int
    let name: String
    var id: Int { level }
}

// MARK: - Layout

struct SpaceMapLayout {
    let width: CGFloat
    let wide: Bool
    let count: Int

    private var band: CGFloat { min(width, 640) }
    private var bandLeft: CGFloat { (width - band) / 2 }

    var nodeSize: CGFloat { wide ? 100 : 78 }
    var spacing: CGFloat { wide ? 180 : 155 }
    var pathWidth: CGFloat { wide ? 30 : 24 }
    private var topRoom: CGFloat { wide ? 230 : 190 }
    private var bottomRoom: CGFloat { wide ? 300 : 250 }
    private let xs: [CGFloat] = [0.5, 0.28, 0.45, 0.72, 0.65, 0.35, 0.3, 0.58]

    var height: CGFloat { topRoom + bottomRoom + CGFloat(count - 1) * spacing }

    func center(_ level: Int) -> CGPoint {
        let i = level - 1
        return CGPoint(x: bandLeft + band * xs[i % xs.count], y: height - bottomRoom - CGFloat(i) * spacing)
    }

    func towardMiddle(_ level: Int) -> CGFloat { center(level).x < width / 2 ? 1 : -1 }

    var finish: CGPoint { CGPoint(x: width * 0.5, y: center(count).y - spacing * 0.85) }

    var pathPoints: [CGPoint] {
        let start = CGPoint(x: width * 0.5, y: height + 40)
        return [start] + (1...count).map(center) + [finish]
    }
}

// MARK: - Trail path

private struct SpaceTrailPath: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard points.count > 1 else { return p }
        p.move(to: points[0])
        for i in 0..<points.count - 1 {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            p.addCurve(to: p2, control1: c1, control2: c2)
        }
        return p
    }
}

// MARK: - Decorations

private struct SpaceDecorations: View {
    let layout: SpaceMapLayout
    private let icons = ["🪐", "🌙", "☄️", "🛸", "🌍", "⭐️", "👽", "🛰️", "🌕", "✨"]

    var body: some View {
        let rows = Int(layout.height / (layout.spacing * 0.6))
        let columns: [CGFloat] = layout.width > 900 ? [0.06, 0.15, 0.85, 0.94] : [0.08, 0.92]
        ForEach(0..<rows, id: \.self) { r in
            ForEach(columns.indices, id: \.self) { c in
                if (r + c) % 2 == 0 {
                    let y = CGFloat(r) * layout.spacing * 0.6 + 80 + (c % 2 == 0 ? 0 : layout.spacing * 0.25)
                    Text(icons[(r * 3 + c) % icons.count])
                        .font(.system(size: layout.wide ? 42 : 30))
                        .opacity(0.75)
                        .position(x: layout.width * columns[c], y: y)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Floating astronaut BEEMOO

private struct FloatingAstronautBeemoo: View {
    let size: CGFloat
    @State private var drift = false

    var body: some View {
        RemoteImage(filename: "l-sound/space/BEEMOO_L_Astronaut_Beemoo.png")
            .scaledToFit()
            .frame(width: size, height: size)
            .rotationEffect(.degrees(drift ? 4 : -4))
            .offset(y: drift ? -7 : 7)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { drift = true }
            }
    }
}

// MARK: - Background

struct SpaceMapBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LinearGradient(
            colors: [Color(hex: "0B1033"), Color(hex: "1B1F5E"), Color(hex: "3A2A7A")],
            startPoint: .top, endPoint: .bottom
        )
        .overlay {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    // Deterministic star field that twinkles gently
                    var rng = SpaceStarRNG(seed: 7)
                    let count = Int(size.width * size.height / 2600)
                    for _ in 0..<count {
                        let x = rng.next() * size.width
                        let y = rng.next() * size.height
                        let r = 0.6 + rng.next() * 1.6
                        let phase = rng.next() * 6.28
                        let speed = 0.6 + rng.next() * 1.4
                        let twinkle = reduceMotion ? 0.8 : 0.45 + 0.55 * (0.5 + 0.5 * sin(t * speed + phase))
                        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                 with: .color(.white.opacity(twinkle)))
                    }
                }
            }
        }
        .overlay {
            GeometryReader { geo in
                // Soft nebula glows
                Circle().fill(Color(hex: "8B5CF6").opacity(0.18)).blur(radius: 60)
                    .frame(width: geo.size.width * 0.8).position(x: geo.size.width * 0.2, y: geo.size.height * 0.3)
                Circle().fill(Color(hex: "1E9BE0").opacity(0.15)).blur(radius: 70)
                    .frame(width: geo.size.width * 0.9).position(x: geo.size.width * 0.85, y: geo.size.height * 0.75)
            }
        }
        .ignoresSafeArea()
    }
}

private struct SpaceStarRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> CGFloat {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return CGFloat(state % 10_000) / 10_000
    }
}
