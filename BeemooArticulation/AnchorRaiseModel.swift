import SwiftUI
import UIKit

// MARK: - Config (from the screen JSON payload)

/// Raise the Anchor: each word pulls the anchor up one step through a tall underwater scene.
/// Positions are in "world units" = pixels of the (tall) background image.
struct AnchorRaiseConfig: Codable, Sendable {
    let backgroundAsset: String
    let backgroundWidth: Double
    let backgroundHeight: Double
    let anchorAsset: String
    /// Anchor draw width in world units.
    let anchorWidth: Double
    /// Where the chain ring is on the anchor image, as fractions of its size (from the top-left).
    let ringX: Double
    let ringY: Double
    /// The chain hangs straight down at this world x.
    let chainX: Double
    /// Ring height (world y) at the start, resting on the seabed, and at the finish, just under the surface.
    let startY: Double
    let endY: Double
    /// Where the waterline is (world y), for the final splash.
    let surfaceY: Double
    /// The chain runs up to here (the ship's hull); without it, it runs off the top of the screen.
    let chainTopY: Double?
    /// Where the ring sits on screen while following (0 = top, 1 = bottom).
    let cameraRingY: Double?
    /// Where the ring sits on screen once the anchor reaches the surface (lower, to show the ship above).
    let finaleRingY: Double?
    /// Ring height after the second-to-last word, still underwater. The last pull goes from here all the way up
    /// to `endY` (out of the water and up the ship's side) with the camera sweeping up along with it.
    /// Without it, every pull is the same size.
    let lastPullFromY: Double?
    /// The hawse hole in the ship's side that the chain runs into (world px). The part of the anchor hauled
    /// up into it is shaded, as if inside it.
    let hole: Hole?
    /// Through the whole last pull the camera gently zooms out and rises along with the anchor, ending on a wide
    /// shot of the ship from the deck (where the pirate cheers) down to the hole the anchor goes into.
    let deckView: DeckView?
    /// A wider copy of the top of the scene (ship, deck and sky), drawn behind the background so the camera can
    /// zoom out further than the background's width for that final shot.
    let wideTop: Frame?
    let wideTopAsset: String?
    /// The ship's railing, cut out of the background, drawn again in front of the pirate so he stands behind it.
    let railing: Frame?
    /// (`railing` is a picture: its asset)
    let railingAsset: String?

    struct DeckView: Codable, Sendable {
        /// The world heights the final shot shows, top and bottom of the screen.
        let top: Double
        let bottom: Double
    }

    struct Hole: Codable, Sendable {
        let x: Double
        let y: Double
        let r: Double
    }
    /// The visible width of the world as a share of the background width (smaller = closer).
    let viewWidth: Double?
    let creatures: [Creature]?
    /// The pirate boy cheering on the deck at the end.
    let cheerAsset: String?
    let cheer: Frame?

    struct Creature: Codable, Sendable {
        let asset: String
        let x: Double
        let y: Double
        let w: Double
        /// "bob" (float up and down), "sway" (rock gently), "swim" (cross the scene left to right, then a new one
        /// comes in from the left).
        let motion: String
        /// bob/sway: how far it moves (world px). swim: how far each pass may sit above or below `y`.
        let range: Double
        /// bob/sway: how fast it moves. swim: world px per second.
        let speed: Double
        /// Draw in front of the anchor and chain.
        let front: Bool?
        /// The picture faces left (flipped, since swimmers go right).
        let facesLeft: Bool?
        /// swim: how many swim the lane at once, spaced out evenly.
        let count: Int?
        /// swim: empty stretch (world px) between one leaving on the right and the next coming in on the left.
        let gap: Double?
    }

    struct Frame: Codable, Sendable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
}

// MARK: - Anchor physics + camera

@Observable
final class AnchorRaiseState {
    let config: AnchorRaiseConfig
    let steps: Int

    var backgroundImage: UIImage?
    var anchorImage: UIImage?
    var creatureImages: [UIImage?] = []
    var cheerImage: UIImage?
    var railingImage: UIImage?
    var wideTopImage: UIImage?
    var isReady = false

    /// 0 = on the seabed; `steps` = at the surface.
    private(set) var index = 0
    /// Current ring height (world y).
    private(set) var ringY: CGFloat
    private var fromY: CGFloat = 0
    private var toY: CGFloat = 0
    private var timer: CGFloat = 0

    enum Phase { case idle, rising, finale }
    private(set) var phase: Phase = .idle

    /// Swing of the anchor about its ring (radians) and its spring
    private(set) var swing: CGFloat = 0
    private var swingV: CGFloat = 0
    /// Seconds since the scene started (creatures, bubbles, shimmer)
    private(set) var clock: CGFloat = 0
    /// Seconds since the finale started
    private(set) var finaleTime: CGFloat = 0

    // Camera: the world point (camX, camY) is drawn at the top-left of the screen, scaled by `zoom`
    var camX: CGFloat = 0
    var camY: CGFloat = 0
    var zoom: CGFloat = 1
    var screenW: CGFloat = 1
    var screenH: CGFloat = 1
    /// Horizontal position on screen where the chain should hang: the middle of the area right of the word panel.
    var anchorScreenX: CGFloat = 0.7

    var particles: [AnchorParticle] = []

    /// Called when a rise finishes. `reachedTop` is true for the last one.
    var onArrive: ((_ reachedTop: Bool) -> Void)?

    var bw: CGFloat { CGFloat(config.backgroundWidth) }
    var bh: CGFloat { CGFloat(config.backgroundHeight) }
    var chainX: CGFloat { CGFloat(config.chainX) }
    var surfaceY: CGFloat { CGFloat(config.surfaceY) }

    /// Anchor size in world units, and its top and bottom edges right now.
    var anchorW: CGFloat { CGFloat(config.anchorWidth) }
    var anchorH: CGFloat {
        guard let img = anchorImage, img.size.width > 0 else { return anchorW * 1.27 }
        return anchorW * img.size.height / img.size.width
    }
    var anchorTop: CGFloat { ringY - anchorH * CGFloat(config.ringY) }
    var anchorBottom: CGFloat { anchorTop + anchorH }

    /// The last haul: slower and heavier, and the anchor breaks the surface.
    private var isFinalHaul = false
    /// The anchor's top has broken the surface / the whole anchor has come clear of the water.
    private(set) var brokeTop = false
    private(set) var brokeFree = false
    /// When the anchor came clear of the water (clock seconds), for the water streaming off it.
    private(set) var brokeFreeTime: CGFloat = -100
    /// The waterline, drawn by the game so it can react to the anchor.
    var surface = WaterSurface()
    private var confettiDone = false
    /// True while the waterline cuts across the anchor (it is half in, half out).
    var isCrossingSurface: Bool { anchorTop < surfaceY && anchorBottom > surfaceY }

    init(config: AnchorRaiseConfig, steps: Int) {
        self.config = config
        self.steps = max(steps, 1)
        ringY = CGFloat(config.startY)
    }

    // MARK: Loading

    func preload(apiClient: APIClient) async {
        async let b = Self.loadImage(config.backgroundAsset, from: apiClient)
        async let a = Self.loadImage(config.anchorAsset, from: apiClient)
        backgroundImage = await b
        anchorImage = await a
        var loaded: [UIImage?] = []
        for c in config.creatures ?? [] { loaded.append(await Self.loadImage(c.asset, from: apiClient)) }
        creatureImages = loaded
        if let cheer = config.cheerAsset { cheerImage = await Self.loadImage(cheer, from: apiClient) }
        if let railing = config.railingAsset { railingImage = await Self.loadImage(railing, from: apiClient) }
        if let wide = config.wideTopAsset { wideTopImage = await Self.loadImage(wide, from: apiClient) }
        isReady = backgroundImage != nil && anchorImage != nil
    }

    private static func loadImage(_ path: String, from apiClient: APIClient) async -> UIImage? {
        if let cached = ImageCache.shared.image(for: path) { return cached }
        let url = apiClient.mediaURL(for: path)
        guard let (data, resp) = try? await URLSession.shared.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let img = UIImage(data: data) else { return nil }
        ImageCache.shared.store(img, for: path)
        return img
    }

    // MARK: Screen + camera

    func updateScreenSize(screenW: CGFloat, screenH: CGFloat) {
        self.screenW = max(screenW, 1)
        self.screenH = max(screenH, 1)
        applyCamera(snap: true)
    }

    /// When the pirate started popping up on deck (clock seconds): as soon as the camera shows where his head will be.
    private var pirateStart: CGFloat?

    /// Seconds since the pirate started popping up on deck (negative = not yet).
    var pirateTime: CGFloat {
        guard let start = pirateStart else { return -1 }
        return clock - start
    }

    /// How far the camera has moved from following the anchor to the final wide shot (0...1). It follows how far the
    /// last pull has come, so the zoom out and the haul are one motion.
    private var deckBlend: CGFloat {
        guard config.deckView != nil, isFinalHaul || phase == .finale else { return 0 }
        let u = finalProgress
        return u * u * (3 - 2 * u)
    }

    private func cameraTarget() -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let k = deckBlend
        let followZ = max(screenW / (bw * CGFloat(config.viewWidth ?? 0.85)), screenH / bh)
        var z = followZ
        if let deck = config.deckView, k > 0 {
            // the final shot fits the deck-to-hole range in height, but never shows past the wide copy's sides
            let maxW = CGFloat(config.wideTop?.w ?? Double(bw))
            let deckZ = max(screenH / CGFloat(deck.bottom - deck.top), screenW / maxW)
            z = followZ + (deckZ - followZ) * k
        }
        let visW = screenW / z, visH = screenH / z

        // Follow: the ring at `cameraRingY` down the screen. Without a deck shot, the last pull sweeps the ring down
        // the screen to `finaleRingY`.
        let followFrac: CGFloat
        if config.deckView != nil {
            followFrac = CGFloat(config.cameraRingY ?? 0.42)
        } else {
            let a = CGFloat(config.cameraRingY ?? 0.42), b = CGFloat(config.finaleRingY ?? 0.8)
            let p = finalProgress * finalProgress * (3 - 2 * finalProgress)
            followFrac = a + (b - a) * p
        }
        let followY = ringY - followFrac * visH
        let deckTop = CGFloat(config.deckView?.top ?? 0)
        let y = min(max(followY + (deckTop - followY) * k, 0), max(0, bh - visH))

        // Keep the chain at the middle of the free area. The view may go past the background's sides only where the
        // wide copy of the top of the scene is there to show.
        var lo: CGFloat = 0, hi = bw
        if let wide = config.wideTop, k > 0, y + visH <= CGFloat(wide.y + wide.h) {
            lo = CGFloat(wide.x); hi = CGFloat(wide.x + wide.w)
        }
        let x = min(max(chainX - anchorScreenX * visW, lo), max(lo, hi - visW))
        return (x, y, z)
    }

    /// The pirate pops up once the camera shows the spot above the railing where his head will be.
    private func startPirateIfDue() {
        guard pirateStart == nil, config.deckView != nil, deckBlend > 0, let f = config.cheer else { return }
        if camY < CGFloat(f.y) + 30 { pirateStart = clock }
    }

    private func applyCamera(snap: Bool, dt: CGFloat = 0) {
        let t = cameraTarget()
        if snap {
            camX = t.x; camY = t.y; zoom = t.z
        } else {
            let f = 1 - exp(-(deckBlend > 0 ? 4 : 5) * dt)
            camX += (t.x - camX) * f
            camY += (t.y - camY) * f
            zoom += (t.z - zoom) * f
        }
    }

    // MARK: Rise

    func triggerRise() {
        guard phase == .idle, index < steps else { return }
        fromY = ringY
        isFinalHaul = index + 1 >= steps
        let start = CGFloat(config.startY), end = CGFloat(config.endY)
        if isFinalHaul {
            toY = end
        } else if let last = config.lastPullFromY, steps > 1 {
            toY = start + (CGFloat(last) - start) * CGFloat(index + 1) / CGFloat(steps - 1)
        } else {
            toY = start + (end - start) * CGFloat(index + 1) / CGFloat(steps)
        }
        timer = 0
        phase = .rising
        swingV += (isFinalHaul ? 0.4 : 0.9) * (Bool.random() ? 1 : -1)   // the tug sets it swinging a little
        if index == 0 { sandPuff() }
    }

    private var riseDuration: CGFloat { isFinalHaul ? 4.6 : 1.15 }
    /// How far through the last pull we are (0...1), for the camera sweep.
    private(set) var finalProgress: CGFloat = 0

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        clock += dt

        switch phase {
        case .rising:
            timer += dt
            let u = min(timer / riseDuration, 1)
            ringY = fromY + (toY - fromY) * (isFinalHaul ? heavyHaul(u) : easeOutBack(u))
            if isFinalHaul { finalProgress = u }
            // a trail of bubbles off the anchor while it moves (only while it is still under)
            if Int(clock * 60) % 3 == 0, anchorBottom > surfaceY + 60 { anchorBubbles(count: 1) }
            if isFinalHaul { breakSurface() }
            if u >= 1 {
                index += 1
                ringY = toY
                let top = index >= steps
                if top {
                    phase = .finale
                    finaleTime = 0
                    finalProgress = 1
                } else {
                    phase = .idle
                }
                onArrive?(top)
            }
        case .finale:
            finaleTime += dt
            // water keeps dripping off the flukes and the crown, slowing to a stop
            let dripChance = 0.35 * exp(-finaleTime * 0.55)
            if finaleTime < 6, CGFloat.random(in: 0...1) < dripChance { drip() }
            // confetti once it is home
            if !confettiDone, finaleTime > 0.25 { confettiDone = true; celebrationConfetti() }
        case .idle:
            break
        }

        // Swing spring (gently damped pendulum)
        swingV += (-9 * swing - 1.1 * swingV) * dt
        swing += swingV * dt

        // Ambient bubbles rising from the seabed and drifting specks
        if Int(clock * 60) % 20 == 0 { ambientBubble() }

        for k in particles.indices { particles[k].tick(dt: dt) }
        for k in particles.indices where particles[k].kind == .bubble && particles[k].y < surfaceY + 6 {
            particles[k].age = particles[k].lifetime          // bubbles pop when they reach the surface
        }
        surface.tick(dt: dt, clock: clock)
        // Water drops that fall back onto the sea vanish into it with a little ring
        var landed: [CGFloat] = []
        for k in particles.indices where particles[k].kind == .drop && particles[k].vy > 0 && particles[k].y >= surfaceY
            && particles[k].age < particles[k].lifetime {
            if particles[k].radius > 2.5 { landed.append(particles[k].x) }
            particles[k].age = particles[k].lifetime
        }
        for x in landed.prefix(6) { ripple(x: x, size: 0.35) }
        particles.removeAll { $0.age >= $0.lifetime || $0.y < -50 }

        applyCamera(snap: false, dt: dt)
        startPirateIfDue()
    }

    // MARK: Creatures

    struct CreaturePose {
        var x: CGFloat, y: CGFloat, flip: Bool, tilt: CGFloat, scale: CGFloat = 1
    }

    /// Where the copies of creature `i` are right now (center, world px), whether they are flipped, their tilt and size.
    func creaturePoses(_ i: Int) -> [CreaturePose] {
        guard let c = config.creatures?[i] else { return [] }
        let r = CGFloat(c.range)
        switch c.motion {
        case "swim":
            // Swim across at a steady pace, off the right edge of the world, and come back in from the left
            // as a "new" one: each pass gets its own height and size, so it doesn't look like the same fish.
            let w = CGFloat(c.w)
            let span = bw + 2 * w
            let period = span + CGFloat(c.gap ?? 250)
            let count = max(c.count ?? 1, 1)
            var poses: [CreaturePose] = []
            for j in 0..<count {
                let s = clock * CGFloat(c.speed) + period * (CGFloat(j) / CGFloat(count) + 0.37 * CGFloat(i))
                let cycle = Int(floor(s / period))
                let p = s - CGFloat(cycle) * period
                guard p <= span else { continue }             // in the gap between passes
                let seed = cycle * 31 + j * 7 + i * 101
                let laneY = CGFloat(c.y) + (hash01(seed) * 2 - 1) * r
                let scale = 0.88 + 0.22 * hash01(seed + 3)
                let wiggle = clock * 2.3 + CGFloat(seed)
                poses.append(CreaturePose(x: -w + p, y: laneY + 6 * sin(wiggle), flip: c.facesLeft ?? true,
                                          tilt: 0.05 * sin(wiggle), scale: scale))
            }
            return poses
        case "sway":
            let t = clock * CGFloat(c.speed)
            return [CreaturePose(x: CGFloat(c.x), y: CGFloat(c.y) + 3 * sin(t * 1.3), flip: false, tilt: 0.06 * sin(t))]
        default:   // bob
            let t = clock * CGFloat(c.speed)
            return [CreaturePose(x: CGFloat(c.x) + 0.3 * r * sin(t * 0.7), y: CGFloat(c.y) + r * sin(t), flip: false, tilt: 0.03 * sin(t * 0.8))]
        }
    }

    /// A steady pseudo-random number in 0...1 for `n`.
    private func hash01(_ n: Int) -> CGFloat {
        let v = sin(CGFloat(n) * 12.9898 + 78.233) * 43758.5453
        return v - floor(v)
    }

    // MARK: Particles

    private func anchorBubbles(count: Int) {
        let base = CGPoint(x: chainX, y: ringY + CGFloat(config.anchorWidth) * 0.9)
        for _ in 0..<count {
            particles.append(AnchorParticle(kind: .bubble, x: base.x + CGFloat.random(in: -60...60), y: base.y + CGFloat.random(in: -40...20),
                                      vx: CGFloat.random(in: -8...8), vy: CGFloat.random(in: -150 ... -90),
                                      radius: CGFloat.random(in: 4...10), lifetime: CGFloat.random(in: 1.6...2.6)))
        }
    }

    private func ambientBubble() {
        let x = CGFloat.random(in: bw * 0.3 ... bw * 0.95)
        let y = camY + screenH / max(zoom, 0.01) + 20
        particles.append(AnchorParticle(kind: .bubble, x: x, y: y, vx: CGFloat.random(in: -6...6), vy: CGFloat.random(in: -110 ... -60),
                                  radius: CGFloat.random(in: 3...8), lifetime: 6))
    }

    private func sandPuff() {
        let base = CGPoint(x: chainX, y: ringY + CGFloat(config.anchorWidth) * 1.05)
        for _ in 0..<26 {
            let a = CGFloat.random(in: -CGFloat.pi ... 0)
            let s = CGFloat.random(in: 40...150)
            particles.append(AnchorParticle(kind: .sand, x: base.x + CGFloat.random(in: -70...70), y: base.y,
                                      vx: cos(a) * s, vy: sin(a) * s * 0.6,
                                      radius: CGFloat.random(in: 8...18), lifetime: CGFloat.random(in: 1.0...1.8)))
        }
    }

    /// The last haul, as the anchor comes up through the waterline. The surface itself reacts (see `WaterSurface`):
    /// it swells into a dome over the anchor, bursts into a crown of spray when the anchor breaks through,
    /// clings up its sides and streams off it while it is half out, then drops back and sloshes when it comes clear.
    private func breakSurface() {
        let s = surfaceY
        surface.cx = chainX
        if !brokeTop {
            // the water swells up over the anchor before it breaks through
            let dist = anchorTop - s
            let k = min(max(1 - dist / 80, 0), 1)
            surface.dome = 20 * k * k
            surface.domeW = anchorW * 0.5
        }
        if !brokeTop, anchorTop < s {
            brokeTop = true
            spray(count: 16, speed: 150...340, spread: 0.7, size: 3...6.5)
            foam(count: 10, spread: anchorW * 0.5)
            surface.addWave(amp: 6)
        }
        if isCrossingSurface {
            // water clings up the anchor where the waterline cuts it
            surface.collar = 8 + 3 * sin(clock * 11)
            surface.collarHalfW = anchorHalfWidth(atWorldY: s) + 3
            // and pours off the part that is out, back into the sea
            let lo = max(anchorTop + 10, s - 90), hi = s - 4
            if lo < hi {
                for _ in 0..<2 where CGFloat.random(in: 0...1) < 0.8 {
                    let half = anchorHalfWidth(atWorldY: (lo + hi) / 2)
                    let x = chainX + CGFloat.random(in: -1...1) * max(half, 8)
                    let y = CGFloat.random(in: lo...hi)
                    particles.append(AnchorParticle(kind: .drop, x: x, y: y, vx: CGFloat.random(in: -14...14), vy: CGFloat.random(in: 20...80),
                                                    radius: CGFloat.random(in: 2...4.5), lifetime: 2))
                }
            }
        } else {
            surface.collar = 0
        }
        if !brokeFree, anchorBottom < s - 2 {
            brokeFree = true
            brokeFreeTime = clock
            spray(count: 26, speed: 120...300, spread: 0.9, size: 2.5...5.5)
            foam(count: 14, spread: anchorW * 0.7)
            surface.addWave(amp: 11)
            surface.addWave(amp: 6, delay: 0.35)
            swingV += 0.7 * (Bool.random() ? 1 : -1)
        }
    }

    /// Half the width of the anchor (world px) at a world height, from its outline.
    func anchorHalfWidth(atWorldY y: CGFloat) -> CGFloat {
        let f = (y - anchorTop) / max(anchorH, 1)
        // (height fraction, half width as a fraction of the anchor's width), measured off the picture
        let profile: [(CGFloat, CGFloat)] = [(0, 0.1), (0.13, 0.12), (0.2, 0.3), (0.26, 0.08), (0.47, 0.07), (0.5, 0.42),
                                              (0.65, 0.48), (0.72, 0.47), (0.76, 0.37), (0.83, 0.3), (0.9, 0.16), (0.98, 0.03), (1, 0)]
        guard f > 0, f < 1 else { return 0 }
        for k in 1..<profile.count where f <= profile[k].0 {
            let (y0, w0) = profile[k - 1], (y1, w1) = profile[k]
            return (w0 + (w1 - w0) * (f - y0) / (y1 - y0)) * anchorW
        }
        return 0
    }

    /// White foam that spreads out along the surface from the anchor and fades.
    private func foam(count: Int, spread: CGFloat) {
        for _ in 0..<count {
            let dir: CGFloat = Bool.random() ? 1 : -1
            particles.append(AnchorParticle(kind: .foam, x: chainX + dir * CGFloat.random(in: 0...spread), y: surfaceY,
                                            vx: dir * CGFloat.random(in: 20...90), vy: 0,
                                            radius: CGFloat.random(in: 5...12), lifetime: CGFloat.random(in: 1.0...2.2)))
        }
    }

    /// Droplets thrown up off the anchor at the waterline. They arc and fall back into the sea.
    private func spray(count: Int, speed: ClosedRange<CGFloat>, spread: CGFloat, size: ClosedRange<CGFloat>) {
        for _ in 0..<count {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -spread...spread)
            let v = CGFloat.random(in: speed)
            particles.append(AnchorParticle(kind: .drop, x: chainX + CGFloat.random(in: -0.4...0.4) * anchorW, y: surfaceY - 2,
                                            vx: cos(a) * v, vy: sin(a) * v,
                                            radius: CGFloat.random(in: size), lifetime: 2.5))
        }
    }

    /// A ring spreading out on the surface. `size` 1 = the big one from the anchor coming clear.
    private func ripple(x: CGFloat, size: CGFloat, delay: CGFloat = 0) {
        particles.append(AnchorParticle(kind: .ripple, x: x, y: surfaceY, vx: 110 * size, vy: 0,
                                        radius: 14 * size, lifetime: 0.9 + 0.7 * size, age: -delay))
    }

    /// One drop of water off the flukes or the crown of the hanging anchor.
    private func drip() {
        let tips: [(CGFloat, CGFloat)] = [(0.06, 0.73), (0.94, 0.73), (0.5, 0.98), (0.3, 0.86), (0.7, 0.86)]
        let tip = tips.randomElement()!
        let x = chainX + (tip.0 - CGFloat(config.ringX)) * anchorW
        let y = anchorTop + tip.1 * anchorH
        particles.append(AnchorParticle(kind: .drop, x: x, y: y, vx: 0, vy: 10, radius: CGFloat.random(in: 2...3.5), lifetime: 2))
    }

    /// Confetti drifting down from the top of the screen at the end.
    private func celebrationConfetti() {
        let viewW = screenW / max(zoom, 0.01)
        for _ in 0..<50 {
            particles.append(AnchorParticle(kind: .confetti, x: camX + CGFloat.random(in: 0...viewW), y: camY - CGFloat.random(in: 10...160),
                                            vx: CGFloat.random(in: -40...40), vy: CGFloat.random(in: 40...120),
                                            radius: CGFloat.random(in: 4...8), lifetime: CGFloat.random(in: 2.4...3.4)))
        }
    }

    // MARK: Helpers

    /// Ease out with a small overshoot, so the anchor settles like it was hauled up.
    private func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.2, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }

    /// The last haul: gets going, then slows right down as the heavy anchor is dragged up out of the water. No overshoot.
    private func heavyHaul(_ t: CGFloat) -> CGFloat {
        let a = t * t * (3 - 2 * t)              // smoothstep
        return 1 - pow(1 - a, 1.6)               // linger near the top
    }
}

// MARK: - Particles

struct AnchorParticle {
    /// drop: a water droplet (falls, drawn as a short streak). ripple: a ring spreading on the surface
    /// (`vx` = how fast it grows); a negative `age` delays it.
    enum Kind { case bubble, sand, drop, ripple, foam, confetti }
    let kind: Kind
    var x, y, vx, vy: CGFloat
    let radius: CGFloat
    let lifetime: CGFloat
    var age: CGFloat = 0
    var rotation: CGFloat = .random(in: 0...6)
    let colorIndex = Int.random(in: 0..<4)

    var alpha: CGFloat {
        switch kind {
        case .bubble: return max(0, min(1, age * 3)) * max(0, 1 - max(0, age - lifetime + 0.5) * 2)
        case .ripple: return age < 0 ? 0 : pow(max(0, 1 - age / lifetime), 1.5)
        case .drop: return 0.95
        default: return max(0, 1 - age / lifetime)
        }
    }

    mutating func tick(dt: CGFloat) {
        switch kind {
        case .bubble:
            x += (vx + 10 * sin(age * 3 + radius)) * dt
            y += vy * dt
        case .sand:
            vx *= exp(-2.5 * dt); vy *= exp(-2.5 * dt)
            x += vx * dt; y += vy * dt
        case .drop:
            vy += 900 * dt
            x += vx * dt; y += vy * dt
        case .confetti:
            // flutters down: light gravity, lots of drag, a little side to side
            vy += 260 * dt
            vy *= exp(-1.6 * dt)
            x += (vx + 30 * sin(age * 5 + radius)) * dt; y += vy * dt
            rotation += 6 * dt
        case .ripple:
            break
        case .foam:
            vx *= exp(-1.8 * dt)
            x += vx * dt
        }
        age += dt
    }
}

// MARK: - Water surface

/// The waterline across the scene, seen edge-on. `offset(at:)` is how far the surface sits from the painted
/// waterline at a world x (negative = higher): small ambient waves, plus the dome, the water clinging to the anchor,
/// and waves rolling out from the anchor when it breaks through and comes clear.
struct WaterSurface {
    var cx: CGFloat = 0
    var dome: CGFloat = 0
    var domeW: CGFloat = 60
    var collar: CGFloat = 0
    var collarHalfW: CGFloat = 30
    private var waves: [(t0: CGFloat, amp: CGFloat)] = []
    private var now: CGFloat = 0
    private var shownCollar: CGFloat = 0

    mutating func addWave(amp: CGFloat, delay: CGFloat = 0) {
        waves.append((now + delay, amp))
        dome = 0
    }

    mutating func tick(dt: CGFloat, clock: CGFloat) {
        now = clock
        shownCollar += (collar - shownCollar) * (1 - exp(-12 * dt))
        waves.removeAll { now - $0.t0 > 5 }
    }

    func offset(at x: CGFloat) -> CGFloat {
        var y = 2.2 * sin(x * 0.021 + now * 1.7) + 1.3 * sin(x * 0.053 - now * 2.6)
        let d = abs(x - cx)
        if dome > 0.1 { y -= dome * exp(-pow((x - cx) / domeW, 2)) }
        if shownCollar > 0.1 {
            let e = (d - collarHalfW) / 9
            y -= shownCollar * (d < collarHalfW ? 1 : exp(-e * e))
        }
        for w in waves {
            let t = now - w.t0
            guard t > 0 else { continue }
            let front = 240 * t
            guard d < front + 30 else { continue }
            let edge = min(1, (front + 30 - d) / 60)
            y -= w.amp * exp(-1.1 * t) * exp(-d / 420) * cos(0.05 * d - 8 * t) * edge
        }
        return max(y, -40)
    }
}
