import SwiftUI

// MARK: - World trail map (ABCmouse-style)
//
// One painted landscape scene per world with a trail of stepping stones. BEEMOO stands on the stone
// for the level to play next, with a card for that activity popping up beside him. Finished stones
// get a green check flag. When the child comes back from finishing a level, BEEMOO zooms along the
// trail to the next stone and the camera follows him. A treasure chest waits at the end of the
// trail and opens when every level is done. Every stone stays tappable so an adult can pick any level.

struct WorldMapConfig {
    let mapAsset: String
    let mapAspect: CGFloat           // width / height of the map picture
    let stops: [CGPoint]             // stone centres, fractions of the map picture (level 1 first)
    let trail: [CGPoint]             // the trail's centre line from stone 1 to the chest (passes through every stone)
    let chest: CGPoint               // where the chest sits (fraction)
    let stoneWidth: CGFloat          // a stone's width as a fraction of the map width
    let title: String
    let letter: String
    let color: Color
    let chestAsset: String
    let chestOpenAsset: String
    let chestAspect: CGFloat
    let flagAsset: String
    let flagAspect: CGFloat
    let beemooAsset: String
    /// UserDefaults key remembering which stone BEEMOO last stood on (so he can run to the new one)
    let shownKey: String
    /// Optional living-map layer (swaying plants, flowing water); drawn over the map, under the trail markers
    var ambience: MapAmbienceSpec? = nil
}

struct WorldTrailMapView: View {
    let config: WorldMapConfig
    let stops: [TrailStop]
    /// The level to play next (1-based)
    let current: Int
    let isDone: (Int) -> Bool
    let onBack: () -> Void
    let onFlashcards: (() -> Void)?
    let onPlay: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// BEEMOO's run: from one stop to another, starting at `start`
    @State private var run: (from: Int, to: Int, start: Date)?
    @State private var standing: Int = 1
    @State private var cardShown = false
    @State private var flagPop: (level: Int, start: Date)?
    /// The opening glide (chest → BEEMOO), once per world per app session
    @State private var introStart: Date?
    /// How far the child has dragged the map away from BEEMOO (points), and when they last touched it
    @State private var pan: CGPoint = .zero
    @State private var dragStartPan: CGPoint?
    @State private var lastTouch: Date?

    private let perStop = 0.85       // seconds of running per stone
    private let introHold = 1.1      // seconds looking at the chest
    private let introGlide = 2.4     // seconds gliding down to BEEMOO
    private let idleReturn = 4.0     // seconds untouched before the camera drifts back to BEEMOO
    @MainActor private static var introPlayed: Set<String> = []

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            TimelineView(.animation) { context in
                let now = context.date
                let m = MapGeometry(config: config, screen: size)
                let pos = beemooPosition(m: m, now: now)
                let follow = m.camera(focus: pos.point)
                let cam = m.clamp(CGPoint(x: introCamera(m: m, follow: follow, now: now).x + effectivePan(now).x,
                                          y: introCamera(m: m, follow: follow, now: now).y + effectivePan(now).y))
                ZStack(alignment: .topLeading) {
                    // The world, moved by the camera
                    mapLayer(m: m, now: now, beemoo: pos, cam: cam)
                        .frame(width: m.mapSize.width, height: m.mapSize.height, alignment: .topLeading)
                        .offset(x: cam.x, y: cam.y)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .simultaneousGesture(dragToLook(m: m, follow: follow))
                .onAppear {
                    // Opening glide only where the trail doesn't fit on screen (phones), once per world per session
                    if !reduceMotion && (m.followsX || m.followsY) && !Self.introPlayed.contains(config.shownKey) {
                        Self.introPlayed.insert(config.shownKey)
                        introStart = Date().addingTimeInterval(0.3)
                    }
                    arrive(initial: true)
                }
                .onChange(of: pos.arrived) { _, arrived in if arrived { finishRun() } }
            }

            header(wide: size.width > 900)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .onChange(of: current) { _, _ in arrive(initial: false) }
    }

    // MARK: - Map content

    @ViewBuilder
    private func mapLayer(m: MapGeometry, now: Date, beemoo: (point: CGPoint, facingLeft: Bool, hop: CGFloat, arrived: Bool), cam: CGPoint) -> some View {
        let stoneW = m.mapSize.width * config.stoneWidth
        let allDone = stops.allSatisfy { isDone($0.level) }

        ZStack(alignment: .topLeading) {
            RemoteImage(filename: config.mapAsset)
                .frame(width: m.mapSize.width, height: m.mapSize.height)

            if let ambience = config.ambience {
                MapAmbienceView(spec: ambience, size: m.mapSize, time: now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
            }

            // Stones: tappable; the one to play next glows
            ForEach(stops) { stop in
                let c = m.point(config.stops[stop.level - 1])
                Button { onPlay(stop.level) } label: {
                    Color.clear.frame(width: stoneW * 1.3, height: stoneW * 0.9).contentShape(Ellipse())
                }
                .buttonStyle(.plain)
                .background {
                    if stop.level == current && run == nil {
                        StoneGlow(width: stoneW * 1.15, t: now.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
                    }
                }
                .position(c)
                .accessibilityLabel("Level \(stop.level), \(stop.name)")
            }

            // Check flags on finished stones (the newest one pops up)
            ForEach(stops) { stop in
                if isDone(stop.level) {
                    let c = m.point(config.stops[stop.level - 1])
                    let flagH = stoneW * 0.95
                    let pop: CGFloat = {
                        guard let fp = flagPop, fp.level == stop.level else { return 1 }
                        let p = now.timeIntervalSince(fp.start) / 0.45
                        return p < 0 ? 0 : CGFloat(easeOutBack(min(1, p)))
                    }()
                    RemoteImage(filename: config.flagAsset)
                        .frame(width: flagH * config.flagAspect, height: flagH)
                        .scaleEffect(pop, anchor: UnitPoint(x: 0.16, y: 1))
                        .position(x: c.x - stoneW * 0.3 + flagH * config.flagAspect * 0.34, y: c.y - flagH * 0.45)
                        .allowsHitTesting(false)
                }
            }

            // Treasure chest at the end of the trail
            let chestH = stoneW * 1.1
            RemoteImage(filename: allDone ? config.chestOpenAsset : config.chestAsset)
                .frame(width: chestH * config.chestAspect, height: chestH)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 3)
                .position(m.point(config.chest))
                .allowsHitTesting(false)

            // BEEMOO
            let bSize = stoneW * 1.35
            RemoteImage(filename: config.beemooAsset)
                .scaledToFit()
                .frame(width: bSize, height: bSize)
                .scaleEffect(x: beemoo.facingLeft ? -1 : 1, y: 1)
                .rotationEffect(.degrees(run != nil && !reduceMotion ? (beemoo.facingLeft ? -8 : 8) : 0))
                .shadow(color: .black.opacity(0.25), radius: 5, y: 8)
                .position(x: beemoo.point.x, y: beemoo.point.y - bSize * 0.55 - beemoo.hop)
                .allowsHitTesting(false)

            // The next activity's card, beside BEEMOO
            if cardShown, run == nil, let stop = stops.first(where: { $0.level == current }) {
                let c = m.point(config.stops[current - 1])
                // on whichever side of BEEMOO has more room on screen
                let onRight = c.x + cam.x < m.screen.width * 0.55
                let cardW = min(m.screen.width * 0.19, 200)
                ActivityCard(stop: stop, color: config.color, width: cardW) { onPlay(stop.level) }
                    .position(x: c.x + (onRight ? 1 : -1) * (bSize * 0.5 + cardW * 0.58), y: c.y - bSize * 0.6)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
    }

    // MARK: - BEEMOO's position and run

    private func beemooPosition(m: MapGeometry, now: Date) -> (point: CGPoint, facingLeft: Bool, hop: CGFloat, arrived: Bool) {
        guard let r = run else {
            return (m.point(config.stops[max(0, min(stops.count, standing) - 1)]), false, 0, false)
        }
        let dur = perStop * Double(max(1, abs(r.to - r.from))) + 0.2
        let raw = now.timeIntervalSince(r.start) / dur
        let p = max(0, min(1, raw))
        let e = p * p * (3 - 2 * p)
        let s0 = m.sampleIndex(stop: r.from), s1 = m.sampleIndex(stop: r.to)
        let s = Double(s0) + (Double(s1) - Double(s0)) * e
        let pt = m.sample(at: s)
        let ahead = m.sample(at: min(Double(m.samples.count - 1), s + 1.5))
        let hop = reduceMotion ? 0 : CGFloat(abs(sin(p * .pi * 2.5 * Double(max(1, abs(r.to - r.from)))))) * m.mapSize.width * config.stoneWidth * 0.35
        return (pt, ahead.x < pt.x - 0.5, hop * CGFloat(p > 0 && p < 1 ? 1 : 0), raw >= 1)
    }

    /// Decide whether BEEMOO needs to run to a new stone, or can just stand at the current one
    private func arrive(initial: Bool) {
        let shown = UserDefaults.standard.integer(forKey: config.shownKey)
        if shown == 0 || shown >= current || reduceMotion {
            standing = current
            UserDefaults.standard.set(current, forKey: config.shownKey)
            let wait = max(introRemaining, initial ? 0.4 : 0)
            withAnimation(.spring(duration: 0.5, bounce: 0.4).delay(wait)) { cardShown = true }
            return
        }
        // Finished a level: plant its flag, then run along the trail to the next stone
        standing = shown
        cardShown = false
        pan = .zero
        lastTouch = nil
        let start = Date().addingTimeInterval(max(introRemaining, 0.9))
        if isDone(shown) { flagPop = (shown, Date().addingTimeInterval(0.35)) }
        run = (shown, current, start)
    }

    private func finishRun() {
        guard let r = run else { return }
        standing = r.to
        run = nil
        flagPop = nil
        UserDefaults.standard.set(r.to, forKey: config.shownKey)
        withAnimation(.spring(duration: 0.5, bounce: 0.4)) { cardShown = true }
    }

    // MARK: - Camera: opening glide and dragging to look around

    /// Seconds until the opening glide finishes (0 if it isn't playing)
    private var introRemaining: TimeInterval {
        guard let start = introStart else { return 0 }
        return max(0, start.timeIntervalSinceNow + introHold + introGlide)
    }

    /// While the opening glide plays: hold on the chest, then glide down the trail to wherever the camera follows
    private func introCamera(m: MapGeometry, follow: CGPoint, now: Date) -> CGPoint {
        guard let start = introStart else { return follow }
        let t = now.timeIntervalSince(start)
        let chestCam = m.camera(focus: m.point(config.chest))
        if t < introHold { return chestCam }
        let p = min(1, (t - introHold) / introGlide)
        let e = CGFloat(p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2)   // ease in-out
        return CGPoint(x: chestCam.x + (follow.x - chestCam.x) * e, y: chestCam.y + (follow.y - chestCam.y) * e)
    }

    /// The dragged-away amount, easing back to zero once the map has been left alone for a few seconds
    private func effectivePan(_ now: Date) -> CGPoint {
        if dragStartPan != nil { return pan }
        guard let touched = lastTouch else { return pan }
        let idle = now.timeIntervalSince(touched) - idleReturn
        if idle <= 0 { return pan }
        let p = min(1, idle / 0.9)
        let k = CGFloat(1 - p * p * (3 - 2 * p))
        return CGPoint(x: pan.x * k, y: pan.y * k)
    }

    /// Only on an axis where the trail doesn't fit on screen (phones); on iPad everything is already in view
    private func dragToLook(m: MapGeometry, follow: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { g in
                guard m.followsX || m.followsY, run == nil else { return }
                if dragStartPan == nil {
                    let now = Date()
                    // Pick up from wherever the camera is right now (mid-glide or drifting back), so nothing jumps
                    let shown = introCamera(m: m, follow: follow, now: now)
                    let eff = effectivePan(now)
                    introStart = nil
                    pan = m.clampPan(CGPoint(x: shown.x - follow.x + eff.x, y: shown.y - follow.y + eff.y), follow: follow)
                    dragStartPan = pan
                }
                guard let s = dragStartPan else { return }
                pan = m.clampPan(CGPoint(x: s.x + (m.followsX ? g.translation.width : 0),
                                         y: s.y + (m.followsY ? g.translation.height : 0)), follow: follow)
            }
            .onEnded { _ in
                dragStartPan = nil
                lastTouch = Date()
            }
    }

    // MARK: - Header

    private func header(wide: Bool) -> some View {
        HStack(spacing: 12) {
            ChunkyBackButton(action: onBack)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(config.letter)
                    .font(.baloo2(wide ? 28 : 22))
                    .foregroundStyle(config.color)
                    .frame(width: wide ? 42 : 34, height: wide ? 42 : 34)
                    .background(Circle().fill(.white))
                Text(config.title)
                    .font(.baloo2(wide ? 24 : 19))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.leading, 5)
            .padding(.trailing, 14)
            .padding(.vertical, 4)
            .background(Capsule().fill(config.color))
            .overlay { Capsule().stroke(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.25), radius: 4, y: 3)
            Spacer(minLength: 0)
            if let onFlashcards {
                Button(action: onFlashcards) {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                }
                .buttonStyle(.chunkyCircle(Color.bmBlue, side: Color.bmBlueDark, depth: 4, rim: 3))
                .accessibilityLabel("Flashcards")
            } else {
                Color.clear.frame(width: 50, height: 50)
            }
        }
    }
}

// MARK: - Geometry: map size, camera, and the trail sampled into small steps

private struct MapGeometry {
    let config: WorldMapConfig
    let screen: CGSize
    let mapSize: CGSize
    let samples: [CGPoint]          // points along the trail, in map points
    let stopSamples: [Int]          // which sample each stone is at

    init(config: WorldMapConfig, screen: CGSize) {
        self.config = config
        self.screen = screen
        // Fill the screen; the map is taller than a phone screen, so the camera pans up and down
        let scale = max(screen.width / config.mapAspect, screen.height)
        mapSize = CGSize(width: scale * config.mapAspect, height: scale)
        let pts = config.trail.map { CGPoint(x: $0.x * scale * config.mapAspect, y: $0.y * scale) }
        var s: [CGPoint] = []
        for i in 0..<max(0, pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            for k in 0..<12 {
                let t = CGFloat(k) / 12
                let t2 = t * t, t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                s.append(CGPoint(x: x, y: y))
            }
        }
        if let last = pts.last { s.append(last) }
        samples = s
        stopSamples = config.stops.map { stop in
            let p = CGPoint(x: stop.x * scale * config.mapAspect, y: stop.y * scale)
            var best = 0, bestD = CGFloat.infinity
            for (i, q) in s.enumerated() {
                let d = hypot(q.x - p.x, q.y - p.y)
                if d < bestD { bestD = d; best = i }
            }
            return best
        }
    }

    func point(_ f: CGPoint) -> CGPoint { CGPoint(x: f.x * mapSize.width, y: f.y * mapSize.height) }

    func sampleIndex(stop level: Int) -> Int { stopSamples[max(0, min(stopSamples.count - 1, level - 1))] }

    func sample(at s: Double) -> CGPoint {
        guard !samples.isEmpty else { return .zero }
        let i = max(0, min(samples.count - 1, Int(s.rounded(.down))))
        let j = min(samples.count - 1, i + 1)
        let f = CGFloat(s - Double(i))
        return CGPoint(x: samples[i].x + (samples[j].x - samples[i].x) * f, y: samples[i].y + (samples[j].y - samples[i].y) * f)
    }

    /// Where the camera sits, never showing past the map's edges. On each axis: if every stone and the
    /// chest fit on screen (e.g. iPad, whose screen is squarer than the map), frame the whole trail and
    /// hold still; only when they don't fit (phones), follow BEEMOO (and the card beside him).
    func camera(focus: CGPoint) -> CGPoint {
        let stoneW = mapSize.width * config.stoneWidth
        let pts = config.stops.map(point) + [point(config.chest)]
        let minX = (pts.map(\.x).min() ?? 0) - stoneW * 0.9, maxX = (pts.map(\.x).max() ?? 0) + stoneW * 0.9
        let minY = (pts.map(\.y).min() ?? 0) - stoneW * 1.7, maxY = (pts.map(\.y).max() ?? 0) + stoneW * 0.8
        let wantX = maxX - minX <= screen.width ? screen.width / 2 - (minX + maxX) / 2 : screen.width / 2 - focus.x
        let wantY = maxY - minY <= screen.height ? screen.height / 2 - (minY + maxY) / 2 : screen.height * 0.58 - focus.y
        let x = min(0, max(screen.width - mapSize.width, wantX))
        let y = min(0, max(screen.height - mapSize.height, wantY))
        return CGPoint(x: x, y: y)
    }

    /// Whether the camera follows BEEMOO on each axis (the trail doesn't fit on screen that way)
    var followsX: Bool { trailSpan.width > screen.width }
    var followsY: Bool { trailSpan.height > screen.height }
    private var trailSpan: CGSize {
        let stoneW = mapSize.width * config.stoneWidth
        let pts = config.stops.map(point) + [point(config.chest)]
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGSize(width: (xs.max() ?? 0) - (xs.min() ?? 0) + stoneW * 1.8,
                      height: (ys.max() ?? 0) - (ys.min() ?? 0) + stoneW * 2.5)
    }

    /// Never show past the map's edges
    func clamp(_ c: CGPoint) -> CGPoint {
        CGPoint(x: min(0, max(screen.width - mapSize.width, c.x)), y: min(0, max(screen.height - mapSize.height, c.y)))
    }
    /// A drag amount that keeps the camera inside the map
    func clampPan(_ p: CGPoint, follow: CGPoint) -> CGPoint {
        let c = clamp(CGPoint(x: follow.x + p.x, y: follow.y + p.y))
        return CGPoint(x: c.x - follow.x, y: c.y - follow.y)
    }
}

private func easeOutBack(_ x: Double) -> Double {
    let c1 = 1.70158, c3 = c1 + 1
    return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
}

// MARK: - Pieces

/// A soft pulsing glow under the stone to play next
private struct StoneGlow: View {
    let width: CGFloat
    let t: Double
    let reduceMotion: Bool
    var body: some View {
        let pulse = reduceMotion ? 1 : 1 + 0.08 * sin(t * 4)
        Ellipse()
            .fill(RadialGradient(colors: [Color(hex: "FFF3A0").opacity(0.95), Color(hex: "FFD84A").opacity(0.55), .clear],
                                 center: .center, startRadius: 0, endRadius: width * 0.6))
            .frame(width: width * 1.25, height: width * 0.75)
            .scaleEffect(pulse)
    }
}

/// The card for the next activity: its picture, its name and a play arrow. Tapping it starts the level.
private struct ActivityCard: View {
    let stop: TrailStop
    let color: Color
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(color.opacity(0.18))
                    Group {
                        switch stop.friend {
                        case .art(let file): RemoteImage(filename: file).scaledToFit()
                        case .emoji(let e): Text(e).font(.system(size: width * 0.34))
                        }
                    }
                    .padding(8)
                    // play badge
                    Image(systemName: "play.fill")
                        .font(.system(size: width * 0.09, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: width * 0.2, height: width * 0.2)
                        .background(Circle().fill(Color(hex: "2FAE5B")))
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                }
                .frame(height: width * 0.58)
                Text(stop.name)
                    .font(.baloo2(width * 0.085))
                    .foregroundStyle(Color(hex: "3A2A14"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(8)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 18).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(color, lineWidth: 4))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(stop.name)")
    }
}
