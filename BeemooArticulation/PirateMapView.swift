import SwiftUI

/// The R sound's world: a treasure map scroll with a dotted path winding through 8 stops
/// to an X-marks-the-spot at the end. Pirate BEEMOO guides the journey.
struct PirateMapView: View {
    let onDismiss: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(TrialLogger.self) private var trialLogger
    @Environment(RunnerSettings.self) private var runnerSettings
    @Environment(SProgressStore.self) private var progressStore

    static let levels: [PirateStop] = [
        PirateStop(level: 1, name: "Make the R Sound"),
        PirateStop(level: 2, name: "Hear the R Sound"),
        PirateStop(level: 3, name: "Beginning R Words"),
        PirateStop(level: 4, name: "Dress the Pirate"),
        PirateStop(level: 5, name: "Middle R Words"),
        PirateStop(level: 6, name: "Beginning R Sentences"),
        PirateStop(level: 7, name: "Final R Sentences"),
        PirateStop(level: 8, name: "Middle R Sentences"),
    ]

    // TODO: create RProgressStore; for now reuse S progress store keys offset by 100
    private var current: Int { 1 }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let layout = PirateMapLayout(width: geo.size.width, wide: wide, count: Self.levels.count)
            ZStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        treasureMap(layout: layout)
                            .frame(width: layout.width, height: layout.height)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .defaultScrollAnchor(.bottom)
                    .onAppear {
                        proxy.scrollTo("pirate-stop-\(current)", anchor: .center)
                    }
                }

                VStack {
                    header(wide: wide)
                        .background(alignment: .top) {
                            LinearGradient(
                                colors: [Color(hex: "5C3A1E"), Color(hex: "5C3A1E").opacity(0)],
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
        .background { TreasureMapBackground() }
    }

    // MARK: - Treasure map trail

    private func treasureMap(layout: PirateMapLayout) -> some View {
        ZStack {
            // Dotted path
            PirateTrailPath(points: layout.pathPoints)
                .stroke(Color(hex: "8B4513"), style: StrokeStyle(lineWidth: layout.pathWidth + 6, lineCap: .round, lineJoin: .round))
            PirateTrailPath(points: layout.pathPoints)
                .stroke(Color(hex: "D4A86A"), style: StrokeStyle(lineWidth: layout.pathWidth, lineCap: .round, lineJoin: .round))
            PirateTrailPath(points: layout.pathPoints)
                .stroke(Color(hex: "8B4513").opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 12]))

            // Map decorations
            MapDecorations(layout: layout)

            // X marks the spot at the top
            Text("❌")
                .font(.system(size: layout.nodeSize * 0.9))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 3)
                .position(layout.finish)

            // Treasure chest at the very end
            Text("💰")
                .font(.system(size: layout.nodeSize * 0.7))
                .position(x: layout.finish.x + layout.nodeSize * 0.6, y: layout.finish.y + layout.nodeSize * 0.3)

            // Level stops
            ForEach(Self.levels) { stop in
                stopButton(stop, layout: layout)
                    .position(layout.center(stop.level))
                    .id("pirate-stop-\(stop.level)")
            }

            // Pirate BEEMOO hovers over current stop
            if let here = Self.levels.first(where: { $0.level == current }) {
                HoveringPirateBeemoo(size: layout.nodeSize * 0.95)
                    .position(
                        x: layout.center(here.level).x + layout.towardMiddle(here.level) * layout.nodeSize * 0.15,
                        y: layout.center(here.level).y - layout.nodeSize * 1.05
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    private func stopButton(_ stop: PirateStop, layout: PirateMapLayout) -> some View {
        let isCurrent = stop.level == current
        let face = isCurrent ? Color(hex: "E9503F") : Color(hex: "D4A86A")
        let side = isCurrent ? Color(hex: "A8302A") : Color(hex: "8B6B3E")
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
                .background(Capsule().fill(Color(hex: "8B4513")))
                .overlay { Capsule().stroke(Color(hex: "A0652A"), lineWidth: 2) }
        }
        .offset(y: layout.nodeSize * 0.42)
    }

    // MARK: - Header

    private func header(wide: Bool) -> some View {
        HStack(spacing: 12) {
            ChunkyBackButton(action: onDismiss)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text("R")
                    .font(.baloo2(wide ? 30 : 24))
                    .foregroundStyle(Color(hex: "A8302A"))
                    .frame(width: wide ? 46 : 38, height: wide ? 46 : 38)
                    .background(Circle().fill(.white))
                Text("Treasure Map")
                    .font(.baloo2(wide ? 28 : 21))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.leading, 6)
            .padding(.trailing, 16)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(hex: "8B4513")))
            .overlay { Capsule().stroke(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.2), radius: 4, y: 3)
            Spacer(minLength: 0)
            // Flashcard button placeholder
            Button { } label: {
                Image(systemName: "rectangle.stack.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(.chunkyCircle(Color(hex: "E9503F"), side: Color(hex: "A8302A"), depth: 4, rim: 3))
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
                    Text("Set Sail!")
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
        .buttonStyle(.chunky(Color(hex: "E9503F"), side: Color(hex: "A8302A"), radius: 40, depth: 8, rim: 4))
    }

    // MARK: - Launch

    private func launchLevel(_ level: Int) {
        let activityId = "r-sound-level-\(level)"
        guard let _ = Bundle.main.url(forResource: activityId, withExtension: "json") else {
            print("🏴‍☠️ R sound level \(level) not built yet")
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

struct PirateStop: Identifiable {
    let level: Int
    let name: String
    var id: Int { level }
}

// MARK: - Layout

struct PirateMapLayout {
    let width: CGFloat
    let wide: Bool
    let count: Int

    private var band: CGFloat { min(width, 640) }
    private var bandLeft: CGFloat { (width - band) / 2 }

    var nodeSize: CGFloat { wide ? 100 : 78 }
    var spacing: CGFloat { wide ? 180 : 155 }
    var pathWidth: CGFloat { wide ? 36 : 28 }
    private var topRoom: CGFloat { wide ? 230 : 190 }
    private var bottomRoom: CGFloat { wide ? 300 : 250 }
    private let xs: [CGFloat] = [0.5, 0.72, 0.55, 0.28, 0.35, 0.65, 0.7, 0.42]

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

private struct PirateTrailPath: Shape {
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

private struct MapDecorations: View {
    let layout: PirateMapLayout
    private let icons = ["🏝️", "🦜", "⚓", "🗡️", "🧭", "💀", "🐙", "🦀", "🌊", "⛵"]

    var body: some View {
        let rows = Int(layout.height / (layout.spacing * 0.6))
        let columns: [CGFloat] = layout.width > 900 ? [0.06, 0.15, 0.85, 0.94] : [0.08, 0.92]
        ForEach(0..<rows, id: \.self) { r in
            ForEach(columns.indices, id: \.self) { c in
                if (r + c) % 2 == 0 {
                    let y = CGFloat(r) * layout.spacing * 0.6 + 80 + (c % 2 == 0 ? 0 : layout.spacing * 0.25)
                    Text(icons[(r * 3 + c) % icons.count])
                        .font(.system(size: layout.wide ? 42 : 30))
                        .opacity(0.6)
                        .position(x: layout.width * columns[c], y: y)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Hovering Pirate BEEMOO

private struct HoveringPirateBeemoo: View {
    let size: CGFloat
    @State private var bob = false

    var body: some View {
        RemoteImage(filename: "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png")
            .scaledToFit()
            .frame(width: size, height: size)
            .offset(y: bob ? -6 : 6)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { bob = true }
            }
    }
}

// MARK: - Background

struct TreasureMapBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: "8B6B3E"), Color(hex: "C4A265"), Color(hex: "D4B87A")],
            startPoint: .top, endPoint: .bottom
        )
        .overlay {
            GeometryReader { geo in
                // Parchment texture effect
                ForEach(0..<8, id: \.self) { i in
                    Ellipse()
                        .fill(.white.opacity(0.05))
                        .frame(width: geo.size.width * 0.6, height: geo.size.width * 0.3)
                        .position(x: geo.size.width * (i % 2 == 0 ? 0.3 : 0.7),
                                  y: geo.size.height * (0.08 + CGFloat(i) * 0.13))
                }
                // Burnt edges
                RoundedRectangle(cornerRadius: 0)
                    .strokeBorder(Color(hex: "5C3A1E").opacity(0.3), lineWidth: 20)
                    .padding(-10)
            }
        }
        .ignoresSafeArea()
    }
}
