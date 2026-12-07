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
        /// "bob" (float up and down), "sway" (rock gently), "swim" (glide left and right, turning around).
        let motion: String
        /// How far it moves (world px) and how fast.
        let range: Double
        let speed: Double
        /// Draw in front of the anchor and chain.
        let front: Bool?
        /// The picture faces left (flipped when swimming right).
        let facesLeft: Bool?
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
        swingV += 0.9 * (Bool.random() ? 1 : -1)          // the tug sets it swinging a little
        if index == 0 { sandPuff() }
    }

    private var riseDuration: CGFloat { 1.15 }

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        clock += dt

        switch phase {
        case .rising:
            timer += dt
            let u = min(timer / riseDuration, 1)
            ringY = fromY + (toY - fromY) * easeOutBack(u)
            // a trail of bubbles off the anchor while it moves
            if Int(clock * 60) % 3 == 0 { anchorBubbles(count: 1) }
            if u >= 1 {
                index += 1
                ringY = toY
                let top = index >= steps
                if top {
                    phase = .finale
                    finaleTime = 0
                    surfaceSplash()
                } else {
                    phase = .idle
                }
                onArrive?(top)
            }
        case .finale:
            finaleTime += dt
        case .idle:
            break
        }

        // Swing spring (gently damped pendulum)
        swingV += (-9 * swing - 1.1 * swingV) * dt
        swing += swingV * dt

        // Ambient bubbles rising from the seabed and drifting specks
        if Int(clock * 60) % 20 == 0 { ambientBubble() }

        for k in particles.indices { particles[k].tick(dt: dt) }
        particles.removeAll { $0.age >= $0.lifetime || $0.y < -50 }

        applyCamera(snap: false, dt: dt)
    }

    // MARK: Creatures

    /// Where creature `i` is right now (center, world px), whether it is flipped, and its tilt.
    func creaturePose(_ i: Int) -> (x: CGFloat, y: CGFloat, flip: Bool, tilt: CGFloat) {
        guard let c = config.creatures?[i] else { return (0, 0, false, 0) }
        let t = clock * CGFloat(c.speed)
        let r = CGFloat(c.range)
        switch c.motion {
        case "swim":
            // glide back and forth; turn around at the ends
            let swingPos = sin(t)
            let goingRight = cos(t) > 0
            let flip = (c.facesLeft ?? true) ? goingRight : !goingRight
            return (CGFloat(c.x) + r * swingPos, CGFloat(c.y) + 6 * sin(t * 2.3), flip, 0.05 * sin(t * 2.3))
        case "sway":
            return (CGFloat(c.x), CGFloat(c.y) + 3 * sin(t * 1.3), false, 0.06 * sin(t))
        default:   // bob
            return (CGFloat(c.x) + 0.3 * r * sin(t * 0.7), CGFloat(c.y) + r * sin(t), false, 0.03 * sin(t * 0.8))
        }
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

    private func surfaceSplash() {
        let y = CGFloat(config.surfaceY)
        for _ in 0..<40 {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -1.0...1.0)
            let s = CGFloat.random(in: 220...520)
            particles.append(AnchorParticle(kind: .splash, x: chainX + CGFloat.random(in: -50...50), y: y,
                                      vx: cos(a) * s, vy: sin(a) * s,
                                      radius: CGFloat.random(in: 4...9), lifetime: CGFloat.random(in: 0.8...1.3)))
        }
        for _ in 0..<40 {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -1.3...1.3)
            let s = CGFloat.random(in: 250...500)
            particles.append(AnchorParticle(kind: .confetti, x: chainX, y: y - 120,
                                      vx: cos(a) * s, vy: sin(a) * s,
                                      radius: CGFloat.random(in: 5...10), lifetime: CGFloat.random(in: 1.2...1.9)))
        }
    }

    // MARK: Helpers

    /// Ease out with a small overshoot, so the anchor settles like it was hauled up.
    private func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.2, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }
}

// MARK: - Particles

struct AnchorParticle {
    enum Kind { case bubble, sand, splash, confetti }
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
        case .splash, .confetti:
            vy += 900 * dt
            x += vx * dt; y += vy * dt
            if kind == .confetti { rotation += 8 * dt }
        }
        age += dt
    }
}
