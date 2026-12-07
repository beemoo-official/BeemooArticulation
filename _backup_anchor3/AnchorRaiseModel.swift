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

    private func cameraTarget() -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let viewW = bw * CGFloat(config.viewWidth ?? 0.85)
        let z = max(screenW / viewW, screenH / bh)
        let visW = screenW / z, visH = screenH / z
        // Keep the chain at the middle of the free area, and the ring at `cameraRingY` down the screen
        let x = min(max(chainX - anchorScreenX * visW, 0), max(0, bw - visW))
        let ringOnScreen = CGFloat(phase == .finale ? (config.finaleRingY ?? 0.8) : (config.cameraRingY ?? 0.42))
        let y = min(max(ringY - ringOnScreen * visH, 0), max(0, bh - visH))
        return (x, y, z)
    }

    private func applyCamera(snap: Bool, dt: CGFloat = 0) {
        let t = cameraTarget()
        if snap {
            camX = t.x; camY = t.y; zoom = t.z
        } else {
            let f = 1 - exp(-5 * dt)
            camX += (t.x - camX) * f
            camY += (t.y - camY) * f
            zoom += (t.z - zoom) * f
        }
    }

    // MARK: Rise

    func triggerRise() {
        guard phase == .idle, index < steps else { return }
        fromY = ringY
        toY = CGFloat(config.startY) + (CGFloat(config.endY) - CGFloat(config.startY)) * CGFloat(index + 1) / CGFloat(steps)
        timer = 0
        phase = .rising
        isFinalHaul = index + 1 >= steps
        swingV += (isFinalHaul ? 0.4 : 0.9) * (Bool.random() ? 1 : -1)   // the tug sets it swinging a little
        if index == 0 { sandPuff() }
    }

    private var riseDuration: CGFloat { isFinalHaul ? 2.8 : 1.15 }

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        clock += dt

        switch phase {
        case .rising:
            timer += dt
            let u = min(timer / riseDuration, 1)
            ringY = fromY + (toY - fromY) * (isFinalHaul ? heavyHaul(u) : easeOutBack(u))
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
            // confetti from the deck once the pirate boy has popped up
            if !confettiDone, finaleTime > 0.35 { confettiDone = true; deckConfetti() }
        case .idle:
            break
        }

        // Swing spring (gently damped pendulum)
        swingV += (-9 * swing - 1.1 * swingV) * dt
        swing += swingV * dt

        // Ambient bubbles rising from the seabed and drifting specks
        if Int(clock * 60) % 20 == 0 { ambientBubble() }

        for k in particles.indices { particles[k].tick(dt: dt) }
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

    /// The last haul, as the anchor comes up through the waterline:
    /// the crown breaks the surface (a small spray and a ring), water pours off while it is half out,
    /// and when the flukes come clear the water they drop back with a splash and the anchor swings.
    private func breakSurface() {
        let s = surfaceY
        if !brokeTop, anchorTop < s {
            brokeTop = true
            spray(count: 8, speed: 90...200, spread: 0.6)
            ripple(x: chainX, size: 0.7)
        }
        if isCrossingSurface {
            // sheets of water running off the part that is out, falling back into the sea
            // (only once enough of it is out: right as it breaks the surface there is no room yet)
            let lo = max(anchorTop + 10, s - 70), hi = s - 4
            if lo < hi, CGFloat.random(in: 0...1) < 0.7 {
                let x = chainX + CGFloat.random(in: -0.42...0.42) * anchorW
                let y = CGFloat.random(in: lo...hi)
                particles.append(AnchorParticle(kind: .drop, x: x, y: y, vx: CGFloat.random(in: -10...10), vy: CGFloat.random(in: 0...50),
                                                radius: CGFloat.random(in: 2...4), lifetime: 2))
            }
            if Int(clock * 60) % 12 == 0 { ripple(x: chainX + CGFloat.random(in: -20...20), size: 0.5) }
        }
        if !brokeFree, anchorBottom < s + 8 {
            brokeFree = true
            spray(count: 22, speed: 120...300, spread: 0.9)
            ripple(x: chainX, size: 1.0)
            ripple(x: chainX, size: 1.4, delay: 0.25)
            swingV += 0.7 * (Bool.random() ? 1 : -1)
        }
    }

    /// Droplets thrown up off the anchor at the waterline. They arc and fall back into the sea.
    private func spray(count: Int, speed: ClosedRange<CGFloat>, spread: CGFloat) {
        for _ in 0..<count {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -spread...spread)
            let v = CGFloat.random(in: speed)
            particles.append(AnchorParticle(kind: .drop, x: chainX + CGFloat.random(in: -0.4...0.4) * anchorW, y: surfaceY - 2,
                                            vx: cos(a) * v, vy: sin(a) * v,
                                            radius: CGFloat.random(in: 2.5...5.5), lifetime: 2.5))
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

    private func deckConfetti() {
        guard let f = config.cheer else { return }
        for _ in 0..<40 {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -1.2...1.2)
            let s = CGFloat.random(in: 200...420)
            particles.append(AnchorParticle(kind: .confetti, x: f.x + f.w / 2, y: f.y + f.h * 0.2,
                                            vx: cos(a) * s, vy: sin(a) * s,
                                            radius: CGFloat.random(in: 4...8), lifetime: CGFloat.random(in: 1.2...1.9)))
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
    enum Kind { case bubble, sand, drop, ripple, confetti }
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
        case .drop, .confetti:
            vy += 900 * dt
            x += vx * dt; y += vy * dt
            if kind == .confetti { rotation += 8 * dt }
        case .ripple:
            break
        }
        age += dt
    }
}
