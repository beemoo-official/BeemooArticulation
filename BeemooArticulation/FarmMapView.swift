import SwiftUI

/// The F sound's world: a sunny farm map with a dirt road winding through 8 stops to the farmhouse.
/// Farmer BEEMOO guides the journey. Shares its stop model and layout with SpaceMapView.
struct FarmMapView: View {
    let onDismiss: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(TrialLogger.self) private var trialLogger
    @Environment(RunnerSettings.self) private var runnerSettings
    @Environment(SProgressStore.self) private var progressStore

    static let levels: [SpaceStop] = [
        SpaceStop(level: 1, name: "Make the F Sound"),
        SpaceStop(level: 2, name: "Hear the F Sound"),
        SpaceStop(level: 3, name: "Beginning F Words"),
        SpaceStop(level: 4, name: "Middle F Words"),
        SpaceStop(level: 5, name: "Final F Words"),
        SpaceStop(level: 6, name: "Beginning F Sentences"),
        SpaceStop(level: 7, name: "Middle F Sentences"),
        SpaceStop(level: 8, name: "Final F Sentences"),
    ]

    // TODO: F progress store; for now BEEMOO waits at stop 1 like the R and L maps
    private var current: Int { 1 }

    /// Farmer BEEMOO, used on the map, the tile and in the F games
    static let farmerBeemoo = "f-sound/farm/BEEMOO_F_Farmer_Beemoo.png"

    private static let accent = Color(hex: "D64532")
    private static let accentSide = Color(hex: "9E2F22")
    private static let sky = Color(hex: "6EC6F0")

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let layout = SpaceMapLayout(width: geo.size.width, wide: wide, count: Self.levels.count)
            ZStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        farmMap(layout: layout)
                            .frame(width: layout.width, height: layout.height)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .defaultScrollAnchor(.bottom)
                    .onAppear {
                        proxy.scrollTo("farm-stop-\(current)", anchor: .center)
                    }
                }

                VStack {
                    header(wide: wide)
                        .background(alignment: .top) {
                            LinearGradient(
                                colors: [Self.sky, Self.sky.opacity(0)],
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
        .background { FarmMapBackground() }
    }

    // MARK: - Farm road

    private func farmMap(layout: SpaceMapLayout) -> some View {
        ZStack {
            // Dirt road with a grassy edge
            FarmRoadPath(points: layout.pathPoints)
                .stroke(Color(hex: "4E8F2E").opacity(0.45), style: StrokeStyle(lineWidth: layout.pathWidth + 12, lineCap: .round, lineJoin: .round))
            FarmRoadPath(points: layout.pathPoints)
                .stroke(Color(hex: "C99A5B"), style: StrokeStyle(lineWidth: layout.pathWidth, lineCap: .round, lineJoin: .round))
            FarmRoadPath(points: layout.pathPoints)
                .stroke(Color(hex: "E8C690").opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 14]))

            // Map decorations
            FarmDecorations(layout: layout)

            // The farmhouse waiting at the top
            Text("🏡")
                .font(.system(size: layout.nodeSize * 0.95))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
                .position(layout.finish)

            Text("☀️")
                .font(.system(size: layout.nodeSize * 0.5))
                .position(x: layout.finish.x + layout.nodeSize * 0.7, y: layout.finish.y - layout.nodeSize * 0.3)

            // Level stops
            ForEach(Self.levels) { stop in
                stopButton(stop, layout: layout)
                    .position(layout.center(stop.level))
                    .id("farm-stop-\(stop.level)")
            }

            // Farmer BEEMOO bobs over the current stop
            if let here = Self.levels.first(where: { $0.level == current }) {
                FloatingFarmerBeemoo(size: layout.nodeSize * 1.05)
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
        let face = isCurrent ? Self.accent : Color(hex: "5E9E3A")
        let side = isCurrent ? Self.accentSide : Color(hex: "3D7024")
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
                .background(Capsule().fill(Color(hex: "3D7024")))
                .overlay { Capsule().stroke(Color(hex: "A5D86B"), lineWidth: 2) }
        }
        .offset(y: layout.nodeSize * 0.42)
    }

    // MARK: - Header

    private func header(wide: Bool) -> some View {
        HStack(spacing: 12) {
            ChunkyBackButton(action: onDismiss)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text("F")
                    .font(.baloo2(wide ? 30 : 24))
                    .foregroundStyle(Self.accentSide)
                    .frame(width: wide ? 46 : 38, height: wide ? 46 : 38)
                    .background(Circle().fill(.white))
                Text("Farm Adventure")
                    .font(.baloo2(wide ? 28 : 21))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.leading, 6)
            .padding(.trailing, 16)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(hex: "3D7024")))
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
                    Text("Let's Go!")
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
        let activityId = "f-sound-level-\(level)"
        guard let _ = Bundle.main.url(forResource: activityId, withExtension: "json") else {
            print("🚜 F sound level \(level) not built yet")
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

// MARK: - Road path

private struct FarmRoadPath: Shape {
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

private struct FarmDecorations: View {
    let layout: SpaceMapLayout
    private let icons = ["🐄", "🌻", "🐖", "🌾", "🐔", "🚜", "🐑", "🥕", "🐴", "🍎"]

    var body: some View {
        let rows = Int(layout.height / (layout.spacing * 0.6))
        let columns: [CGFloat] = layout.width > 900 ? [0.06, 0.15, 0.85, 0.94] : [0.08, 0.92]
        ForEach(0..<rows, id: \.self) { r in
            ForEach(columns.indices, id: \.self) { c in
                if (r + c) % 2 == 0 {
                    let y = CGFloat(r) * layout.spacing * 0.6 + 80 + (c % 2 == 0 ? 0 : layout.spacing * 0.25)
                    Text(icons[(r * 3 + c) % icons.count])
                        .font(.system(size: layout.wide ? 42 : 30))
                        .opacity(0.9)
                        .position(x: layout.width * columns[c], y: y)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Farmer BEEMOO

private struct FloatingFarmerBeemoo: View {
    let size: CGFloat
    @State private var drift = false

    var body: some View {
        RemoteImage(filename: FarmMapView.farmerBeemoo)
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

/// Blue sky fading into rolling green fields, with a few soft clouds drifting by.
struct FarmMapBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LinearGradient(
            colors: [Color(hex: "6EC6F0"), Color(hex: "A8DE8A"), Color(hex: "7BC74D"), Color(hex: "5DA83A")],
            startPoint: .top, endPoint: .bottom
        )
        .overlay {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    // Gentle field stripes
                    let stripe = max(size.height / 18, 40)
                    var y = size.height * 0.12
                    var i = 0
                    while y < size.height {
                        var band = Path()
                        band.move(to: CGPoint(x: 0, y: y))
                        band.addCurve(to: CGPoint(x: size.width, y: y + stripe * 0.4),
                                      control1: CGPoint(x: size.width * 0.3, y: y - stripe * 0.5),
                                      control2: CGPoint(x: size.width * 0.7, y: y + stripe * 0.9))
                        band.addLine(to: CGPoint(x: size.width, y: y + stripe * 0.9))
                        band.addCurve(to: CGPoint(x: 0, y: y + stripe * 0.5),
                                      control1: CGPoint(x: size.width * 0.7, y: y + stripe * 1.3),
                                      control2: CGPoint(x: size.width * 0.3, y: y))
                        ctx.fill(band, with: .color(.white.opacity(i % 2 == 0 ? 0.07 : 0.0)))
                        y += stripe; i += 1
                    }
                    // A few drifting clouds near the top
                    for c in 0..<4 {
                        let speed = 6.0 + Double(c) * 2.5
                        let x = (CGFloat(t * speed) + CGFloat(c) * size.width / 3)
                            .truncatingRemainder(dividingBy: size.width + 240) - 120
                        let cy = 70 + CGFloat(c % 2) * 60 + CGFloat(c) * 25
                        for (dx, dy, r) in [(0.0, 0.0, 26.0), (26.0, -10.0, 32.0), (56.0, 0.0, 24.0)] {
                            let rr = CGFloat(r)
                            ctx.fill(Path(ellipseIn: CGRect(x: x + CGFloat(dx) - rr, y: cy + CGFloat(dy) - rr, width: rr * 2, height: rr * 2)),
                                     with: .color(.white.opacity(0.85)))
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}
