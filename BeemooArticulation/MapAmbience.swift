import SwiftUI

// MARK: - Living world map (ABCmouse-style ambience)
//
// Brings a painted world map to life without warping the painting:
//  • selected plants and flowers are cut-out pictures that rock gently around their base, each on its own timing
//  • the waterfall's own painted water scrolls downward inside each tier (the lip and edges stay painted)
//  • froth boils at the foot of the falls (drawn, not painted), with mist, spray and ripple rings on the pond
// Everything is placed in the map picture's own pixel coordinates (MapAmbienceSpec.pixelSize) and scaled
// to however big the map is drawn, so it lines up on every iPhone and iPad.
// Until every piece has loaded, the plain still map (WorldMapConfig.mapAsset) shows on its own.

struct MapAmbienceSpec {
    struct Sprite {
        let asset: String
        let frame: CGRect          // where the cut-out sits in the map picture (px)
        let pivot: CGPoint         // where it's rooted (px, map picture)
        let amplitude: Double      // degrees
        let frequency: Double      // sways per second
        let onTop: Bool            // flowers draw over plants
    }
    struct FallTier {
        let tileAsset: String      // a seamlessly looping strip of the tier's painted water
        let maskAsset: String      // where (and how strongly) the moving water shows
        let frame: CGRect          // px
        let tileHeight: CGFloat    // px
        let phase: CGFloat         // px, lines the moving water up with the painting at time 0
    }
    struct Flow {
        let textureAsset: String   // the pond/stream's painted water, continued past its banks
        let maskAsset: String      // where the moving water shows (the banks and rocks stay painted)
        let frame: CGRect          // px
        let direction: CGVector    // which way the water drifts
        let speed: CGFloat         // px per second
    }
    struct Splash {
        let baseY: CGFloat         // where the water hits the pond (px)
        let minX: CGFloat
        let maxX: CGFloat
        let ringCenter: CGPoint    // centre of the rings spreading from the falls
    }

    let pixelSize: CGSize
    /// The map picture with the moving pieces removed (gaps filled), shown under the animation
    let stillAsset: String
    let waterMaskAsset: String     // alpha = water (ripple rings only show there)
    let sprites: [Sprite]
    let tiers: [FallTier]
    let flows: [Flow]
    let splash: Splash?
    let ripples: [CGPoint]         // small rings that appear now and then on ponds and streams (px)
    var fallSpeed: CGFloat = 95    // px per second
}

struct MapAmbienceView: View {
    let spec: MapAmbienceSpec
    let size: CGSize               // how big the map is drawn (points)
    let time: TimeInterval

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var images: [String: UIImage] = [:]
    @State private var ready = false

    private static let loop: Double = 6
    private var k: CGFloat { size.width / spec.pixelSize.width }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if ready {
                let t = reduceMotion ? 0 : time
                image(spec.stillAsset).frame(width: size.width, height: size.height)
                ForEach(spec.flows.indices, id: \.self) { flow(spec.flows[$0], t: t) }
                ForEach(spec.tiers.indices, id: \.self) { tier(spec.tiers[$0], t: t) }
                rings(t: t)
                if let s = spec.splash { froth(s, t: t) }
                ForEach(spec.sprites.indices, id: \.self) { i in
                    if !spec.sprites[i].onTop { sprite(spec.sprites[i], t: t) }
                }
                ForEach(spec.sprites.indices, id: \.self) { i in
                    if spec.sprites[i].onTop { sprite(spec.sprites[i], t: t) }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .task { await loadAll() }
    }

    private func image(_ name: String) -> Image {
        images[name].map { Image(uiImage: $0).resizable() } ?? Image(uiImage: UIImage())
    }

    // MARK: Plants

    private func sprite(_ s: MapAmbienceSpec.Sprite, t: Double) -> some View {
        // Phase comes from the plant's position so neighbours never move in step
        let p1 = Double(s.frame.minX) * 0.013, p2 = Double(s.frame.minY) * 0.02
        let a = s.amplitude * (sin(2 * .pi * s.frequency * t + p1) * 0.88 + sin(2 * .pi * s.frequency * 2.3 * t + p2) * 0.12)
        let anchor = UnitPoint(x: (s.pivot.x - s.frame.minX) / s.frame.width, y: (s.pivot.y - s.frame.minY) / s.frame.height)
        return image(s.asset)
            .frame(width: s.frame.width * k, height: s.frame.height * k)
            .rotationEffect(.degrees(a), anchor: anchor)
            .position(x: s.frame.midX * k, y: s.frame.midY * k)
    }

    // MARK: Ponds and streams: the painted water drifts slowly downstream
    // Two copies slide along and take turns (each fades out before it jumps back), so it never visibly resets.

    private func flow(_ f: MapAmbienceSpec.Flow, t: Double) -> some View {
        let L: CGFloat = 40
        let period = Double(L / f.speed)
        let p0 = CGFloat((t / period).truncatingRemainder(dividingBy: 1))
        let p1 = (p0 + 0.5).truncatingRemainder(dividingBy: 1)
        let weight = 1 - abs(2 * p0 - 1)
        let size = CGSize(width: f.frame.width * k, height: f.frame.height * k)
        return ZStack {
            image(f.textureAsset).frame(width: size.width, height: size.height)
                .offset(x: f.direction.dx * p1 * L * k, y: f.direction.dy * p1 * L * k)
            image(f.textureAsset).frame(width: size.width, height: size.height)
                .offset(x: f.direction.dx * p0 * L * k, y: f.direction.dy * p0 * L * k)
                .opacity(weight)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .mask(image(f.maskAsset).frame(width: size.width, height: size.height))
        .position(x: f.frame.midX * k, y: f.frame.midY * k)
    }

    // MARK: Waterfall

    private func tier(_ tr: MapAmbienceSpec.FallTier, t: Double) -> some View {
        let P = tr.tileHeight
        let shift = (CGFloat(t) * spec.fallSpeed - tr.phase).truncatingRemainder(dividingBy: P)
        let start = (shift < 0 ? shift + P : shift) - P          // in [-P, 0)
        let count = Int(ceil(tr.frame.height / P)) + 2
        return VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                image(tr.tileAsset).frame(width: tr.frame.width * k, height: P * k)
            }
        }
        .offset(y: start * k)
        .frame(width: tr.frame.width * k, height: tr.frame.height * k, alignment: .top)
        .clipped()
        .mask(image(tr.maskAsset))
        .position(x: tr.frame.midX * k, y: tr.frame.midY * k)
    }

    // MARK: Rings and mist

    private func rings(t: Double) -> some View {
        Canvas { ctx, _ in
            ctx.scaleBy(x: k, y: k)
            if let s = spec.splash {
                // Rings spreading from the falls: only the front half shows (the back is behind the water)
                var i = 0.0
                while i * 0.9 < Self.loop {
                    if let u = Self.phase(t, start: i * 0.9, life: 2.6) {
                        let rx = 70 + u * 115
                        var path = Path()
                        path.addArc(center: .zero, radius: rx, startAngle: .radians(-0.12), endAngle: .radians(.pi + 0.12), clockwise: false)
                        let tr = CGAffineTransform(translationX: s.ringCenter.x, y: s.ringCenter.y).scaledBy(x: 1, y: 0.3)
                        ctx.stroke(path.applying(tr), with: .color(.white.opacity(0.75 * pow(1 - u, 1.2))), lineWidth: 2.6 * (1 - u) + 0.8)
                    }
                    i += 1
                }
            }
            for (n, c) in spec.ripples.enumerated() {
                guard let u = Self.phase(t, start: Double(n) * 1.37, life: 2.4) else { continue }
                for lag in [0.0, 0.25] where u - lag >= 0 {
                    let uu = u - lag, rx = 6 + uu * 34
                    let r = CGRect(x: c.x - rx, y: c.y - rx * 0.32, width: rx * 2, height: rx * 0.64)
                    ctx.stroke(Path(ellipseIn: r), with: .color(.white.opacity(0.5 * (1 - uu))), lineWidth: 1.8)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .mask(image(spec.waterMaskAsset))
        .overlay {
            if let s = spec.splash {
                let pulse = 0.5 + 0.5 * sin(t * 2.1)
                RadialGradient(colors: [.white.opacity(0.30 + 0.1 * pulse), .white.opacity(0)],
                               center: UnitPoint(x: s.ringCenter.x / spec.pixelSize.width, y: (s.baseY - 5) / spec.pixelSize.height),
                               startRadius: 5 * k, endRadius: 90 * k)
            }
        }
    }

    // MARK: Froth at the foot of the falls

    private func froth(_ s: MapAmbienceSpec.Splash, t: Double) -> some View {
        Canvas { ctx, _ in
            ctx.scaleBy(x: k, y: k)
            var foam = Path()
            for i in 0..<9 {
                let x = s.minX + 6 + CGFloat(i) * (s.maxX - s.minX - 12) / 8
                let r = 11 + 3.5 * sin(t * 6 + Double(i) * 1.9)
                let y = s.baseY + 6 + 2 * sin(t * 4 + Double(i))
                foam.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            for p in Self.puffs(s) {
                guard let u = Self.phase(t, start: p.start, life: p.life) else { continue }
                let e = 1 - (1 - u) * (1 - u)
                let r = p.radius * 0.85 * (1 - 0.5 * u)
                let c = CGPoint(x: p.x + p.drift * e, y: s.baseY + 2 - p.rise * e)
                foam.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            for d in Self.drops(s) {
                guard let u = Self.phase(t, start: d.start, life: d.life) else { continue }
                let tt = u * d.life
                let c = CGPoint(x: d.x + d.vx * tt, y: s.baseY - 4 + d.vy * tt + 220 * tt * tt)
                let r = d.radius * (1 - u * 0.5)
                foam.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            // Light blue along the bottom of every bump, white above it: cartoon froth
            ctx.fill(foam, with: .color(Color(red: 0.76, green: 0.92, blue: 0.98)))
            ctx.clip(to: foam)
            ctx.fill(foam.offsetBy(dx: 0, dy: -5), with: .color(.white))
        }
        .frame(width: size.width, height: size.height)
        .opacity(0.96)
        .blur(radius: 0.9 * k)
    }

    // MARK: Particles (fixed pseudo-random set, so the loop is the same every time)

    private struct Puff { let x, rise, drift, radius: CGFloat; let start, life: Double }
    private struct Drop { let x, vx, vy, radius: CGFloat; let start, life: Double }

    private static func phase(_ t: Double, start: Double, life: Double) -> Double? {
        var d = (t - start).truncatingRemainder(dividingBy: loop)
        if d < 0 { d += loop }
        let u = d / life
        return u < 1 ? u : nil
    }

    private struct Rand {
        var s: UInt64
        mutating func next(_ a: Double, _ b: Double) -> Double {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return a + (b - a) * Double(s >> 11) / Double(1 << 53)
        }
    }

    @MainActor private static func puffs(_ s: MapAmbienceSpec.Splash) -> [Puff] {
        var r = Rand(s: 5)
        var out: [Puff] = []
        for _ in 0..<46 {
            let x = r.next(s.minX, s.maxX), rise = r.next(14, 34), drift = r.next(-12, 12), radius = r.next(6, 12)
            let start = r.next(0, loop), life = r.next(0.8, 1.3)
            out.append(Puff(x: x, rise: rise, drift: drift, radius: radius, start: start, life: life))
        }
        return out
    }

    @MainActor private static func drops(_ s: MapAmbienceSpec.Splash) -> [Drop] {
        var r = Rand(s: 9)
        var out: [Drop] = []
        for _ in 0..<16 {
            let dir: Double = r.next(0, 1) < 0.5 ? -1 : 1
            let x = r.next(s.minX + 10, s.maxX - 10), vx = dir * r.next(25, 60), vy = r.next(-90, -60), radius = r.next(2, 3.5)
            let start = r.next(0, loop), life = r.next(0.5, 0.8)
            out.append(Drop(x: x, vx: vx, vy: vy, radius: radius, start: start, life: life))
        }
        return out
    }

    // MARK: Loading (everything first, then switch on: no pieces popping in)

    private func loadAll() async {
        var names = [spec.stillAsset, spec.waterMaskAsset]
        names += spec.sprites.map(\.asset)
        names += spec.tiers.flatMap { [$0.tileAsset, $0.maskAsset] }
        names += spec.flows.flatMap { [$0.textureAsset, $0.maskAsset] }
        let urls = names.map { ($0, apiClient.mediaURL(for: $0)) }
        var loaded: [String: UIImage] = [:]
        for (n, url) in urls {
            if let img = await Self.load(n, url: url) { loaded[n] = img }
        }
        guard loaded.count == names.count else { return }   // something missing: keep the plain map
        images = loaded
        ready = true
    }

    @MainActor private static func load(_ path: String, url: URL) async -> UIImage? {
        if let cached = ImageCache.shared.image(for: path) { return cached }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500 * attempt)) }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data) else { continue }
            ImageCache.shared.store(image, for: path)
            return image
        }
        return nil
    }
}
