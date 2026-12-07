import SwiftUI
import UIKit

// MARK: - Config (from the screen JSON payload)

/// Scare Off the Kraken: a kraken has its tentacles up around the pirate ship. Each word makes it nervously pull one
/// tentacle back under the sea; on the last word it gets a fright and sinks away, and the pirate cheers.
/// Positions are in "world units" = pixels of the background image.
struct KrakenConfig: Codable, Sendable {
    let backgroundAsset: String
    let backgroundWidth: Double
    let backgroundHeight: Double
    /// Where the background's top-left corner is in the world (it is bigger than the scene, so the camera can pull
    /// back far enough on any screen).
    let backgroundX: Double?
    let backgroundY: Double?
    /// The part of the world that must always be on screen, right of the word card: the ship, the head and every
    /// tentacle. The camera fits it into the free area on each device.
    let content: Frame
    /// The sea gently moving (as on the barrel-hop and beach screens). Leave out for a still sea.
    let seaMotion: SeaMotion?

    struct SeaMotion: Codable, Sendable {
        /// World y of the horizon (nothing above it moves) and of the water nearest the viewer.
        let horizonY: Double
        let nearY: Double
        /// How far the water moves (world px), how fast, and how much light/shade ripples across it.
        let strength: Double
        let speed: Double
        let shade: Double
    }

    let shipAsset: String
    let ship: Frame
    /// A piece of the sea cut out along a wave crest, drawn in front of the ship's waterline so it sits in the water.
    let shipWaterAsset: String?
    let shipWater: Frame?

    /// The kraken's head, peeking up behind the ship; `head.y + head.h` is where it meets the water.
    let headAsset: String
    let headScaredAsset: String
    /// The grumpy head with its eyes half shut and shut, for blinking.
    let headBlinkAssets: [String]?
    let head: Frame
    /// A piece of the sea cut out along a wave crest, drawn in front of the head's base so it rises from behind a wave.
    let headWaterAsset: String?
    let headWater: Frame?

    /// Tentacles, pulled back one per word in this order. The last word scares the head away.
    let tentacles: [Tentacle]

    /// The pirate on deck: worried while the kraken is there, cheering when it has gone. Drawn behind the ship, so the
    /// hull hides his legs.
    let pirateAsset: String?
    let cheerAsset: String?
    let pirate: Frame?

    struct Frame: Codable, Sendable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }

    struct Tentacle: Codable, Sendable {
        let asset: String
        /// Where it comes out of the water: the middle of its bottom edge (world px). It is hidden below this line.
        let baseX: Double
        let baseY: Double
        /// Draw size (world px).
        let w: Double
        let h: Double
        /// Drawn in front of the ship (otherwise behind it).
        let front: Bool?
        /// Mirror it left to right.
        let flip: Bool?
        /// Lean (radians, + = clockwise) and how far it sways each way.
        let tilt: Double?
        let sway: Double?
        /// A piece of the sea cut out along the wave crest where it comes out, drawn in front of its base, so it rises
        /// from behind a real wave (and sinks behind it).
        let waterAsset: String?
        let water: Frame?
    }
}

// MARK: - State

@Observable
final class KrakenState {
    let config: KrakenConfig
    let steps: Int

    var backgroundImage: UIImage?
    var shipImage: UIImage?
    var headImage: UIImage?
    var headScaredImage: UIImage?
    var headBlinkImages: [UIImage] = []
    var headWaterImage: UIImage?
    var shipWaterImage: UIImage?
    var tentacleWaterImages: [UIImage?] = []
    var tentacleImages: [UIImage?] = []
    /// Each tentacle cut into thin horizontal slices, from the water up to the tip (drawn shifted to make it wave).
    private(set) var tentacleSlices: [[CGImage]] = []
    static let sliceCount = 24
    var pirateImage: UIImage?
    var cheerImage: UIImage?
    var isReady = false

    /// Seconds since the scene started (sway, bobbing, waves)
    private(set) var clock: CGFloat = 0

    /// When each tentacle started pulling back (clock seconds), nil while it is still up.
    private(set) var retractStart: [CGFloat?]
    /// When the kraken got its fright and started sinking away (clock seconds).
    private(set) var fleeStart: CGFloat?

    /// Words said so far.
    private(set) var index = 0

    // Camera: the world point (camX, camY) is drawn at the top-left of the screen, scaled by `zoom`
    var camX: CGFloat = 0
    var camY: CGFloat = 0
    var zoom: CGFloat = 1
    var screenW: CGFloat = 1
    var screenH: CGFloat = 1
    /// The free area on screen (points, full-screen coordinates) between the word card and the right edge.
    var freeMinX: CGFloat = 0
    var freeMaxX: CGFloat = 1

    var particles: [KrakenParticle] = []

    /// Called once a reaction has played out. `done` is true after the last word.
    var onReacted: ((_ done: Bool) -> Void)?

    var bw: CGFloat { CGFloat(config.backgroundWidth) }
    var bh: CGFloat { CGFloat(config.backgroundHeight) }
    var bx: CGFloat { CGFloat(config.backgroundX ?? 0) }
    var by: CGFloat { CGFloat(config.backgroundY ?? 0) }

    static let flinchTime: CGFloat = 0.3
    static let sinkTime: CGFloat = 0.75
    static let fleeTime: CGFloat = 1.6

    init(config: KrakenConfig, steps: Int) {
        self.config = config
        self.steps = max(steps, 1)
        retractStart = Array(repeating: nil, count: config.tentacles.count)
    }

    // MARK: Loading

    func preload(apiClient: APIClient) async {
        async let bg = Self.loadImage(config.backgroundAsset, from: apiClient)
        async let ship = Self.loadImage(config.shipAsset, from: apiClient)
        async let head = Self.loadImage(config.headAsset, from: apiClient)
        async let scared = Self.loadImage(config.headScaredAsset, from: apiClient)
        backgroundImage = await bg
        shipImage = await ship
        headImage = await head
        headScaredImage = await scared
        var blinks: [UIImage] = []
        for b in config.headBlinkAssets ?? [] { if let img = await Self.loadImage(b, from: apiClient) { blinks.append(img) } }
        headBlinkImages = blinks
        var loaded: [UIImage?] = []
        for t in config.tentacles { loaded.append(await Self.loadImage(t.asset, from: apiClient)) }
        tentacleImages = loaded
        var waters: [UIImage?] = []
        for t in config.tentacles { waters.append(t.waterAsset == nil ? nil : await Self.loadImage(t.waterAsset!, from: apiClient)) }
        tentacleWaterImages = waters
        if let hw = config.headWaterAsset { headWaterImage = await Self.loadImage(hw, from: apiClient) }
        if let sw = config.shipWaterAsset { shipWaterImage = await Self.loadImage(sw, from: apiClient) }
        tentacleSlices = loaded.map { Self.slices(of: $0) }
        if let p = config.pirateAsset { pirateImage = await Self.loadImage(p, from: apiClient) }
        if let c = config.cheerAsset { cheerImage = await Self.loadImage(c, from: apiClient) }
        isReady = backgroundImage != nil && shipImage != nil && headImage != nil
    }

    private static func slices(of image: UIImage?) -> [CGImage] {
        guard let cg = image?.cgImage else { return [] }
        let h = CGFloat(cg.height), w = CGFloat(cg.width)
        var out: [CGImage] = []
        for k in 0..<sliceCount {
            let f0 = CGFloat(k) / CGFloat(sliceCount), f1 = CGFloat(k + 1) / CGFloat(sliceCount)
            let top = floor(h * (1 - f1)), bottom = min(h, ceil(h * (1 - f0)) + 1)
            if let part = cg.cropping(to: CGRect(x: 0, y: top, width: w, height: bottom - top)) { out.append(part) }
        }
        return out.count == sliceCount ? out : []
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

    // MARK: Camera (fixed: the whole scene fitted into the free area right of the word card)

    func updateScreenSize(screenW: CGFloat, screenH: CGFloat) {
        self.screenW = max(screenW, 1)
        self.screenH = max(screenH, 1)
        let c = config.content
        let cw = CGFloat(c.w), ch = CGFloat(c.h)
        let freeW = max(freeMaxX - freeMinX, 1)
        // As big as fits in the free area (and the screen's height); never so small the background runs out
        let fit = min(freeW / cw, self.screenH * 0.97 / ch)
        let cover = max(self.screenW / bw, self.screenH / bh)
        let z = max(fit, cover)
        let visW = self.screenW / z, visH = self.screenH / z
        zoom = z
        // Centre the scene in the free area, then keep the view on the background
        let x = CGFloat(c.x) - freeMinX / z - (freeW / z - cw) / 2
        let y = CGFloat(c.y) + ch / 2 - visH / 2
        camX = min(max(x, bx), max(bx, bx + bw - visW))
        camY = min(max(y, by), max(by, by + bh - visH))
    }

    // MARK: Words

    /// A word was said (or skipped): the next tentacle goes, or on the last word the whole kraken.
    func react() {
        guard index < steps else { return }
        index += 1
        let last = index >= steps
        if last {
            // any tentacles still up go too, and the head sinks away
            for i in retractStart.indices where retractStart[i] == nil { retractStart[i] = clock + CGFloat(i % 3) * 0.12 }
            fleeStart = clock + 0.35
            burstBubbles()
        } else if let i = retractStart.firstIndex(where: { $0 == nil }) {
            retractStart[i] = clock
        }
        let wait = last ? Self.fleeTime + 0.4 : Self.flinchTime + Self.sinkTime
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            self?.onReacted?(last)
        }
    }

    /// The kraken has gone (the pirate cheers).
    var isGone: Bool {
        guard let f = fleeStart else { return false }
        return clock - f > Self.fleeTime * 0.6
    }

    // MARK: Animation

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        clock += dt
        updateBlink()

        // a splash where each tentacle goes under, as it slides into the water
        for (i, start) in retractStart.enumerated() {
            guard let s = start else { continue }
            let t = clock - s - Self.flinchTime
            if t > 0, t - dt <= 0 { splash(at: i) }
        }
        if let f = fleeStart, clock - f > 0, clock - f - dt <= 0 { headSplash() }
        if let f = fleeStart, clock - f > 0, clock - f < Self.fleeTime, Int(clock * 60) % 4 == 0 { headBubble() }

        for k in particles.indices { particles[k].tick(dt: dt) }
        particles.removeAll { $0.age >= $0.lifetime || ($0.kind == .drop && $0.vy > 0 && $0.y > $0.floorY) }
    }

    /// How tentacle `i` is posed right now: how far it has slid down (world px), its lean (radians) and how much it is
    /// shaking. Its tip waves via `bend`.
    func tentaclePose(_ i: Int) -> (down: CGFloat, angle: CGFloat, shake: CGFloat) {
        let t = config.tentacles[i]
        let h = CGFloat(t.h)
        let phase = CGFloat(i) * 1.7
        var angle = CGFloat(t.tilt ?? 0) + CGFloat(t.sway ?? 0.06) * sin(clock * 1.3 + phase)
        var down: CGFloat = 0
        var shake: CGFloat = 0
        if let s = retractStart[i], clock >= s {
            let e = clock - s
            if e < Self.flinchTime {
                // flinch: a quick shiver and a little hop up
                let k = e / Self.flinchTime
                shake = sin(e * 60) * (1 - k)
                angle += 0.08 * shake
                down = -10 * sin(k * .pi)
            } else {
                // then slide down under the water, speeding up
                let k = min((e - Self.flinchTime) / Self.sinkTime, 1)
                down = (h + 20) * k * k
                angle *= 1 - 0.5 * k
            }
        }
        return (down, angle, shake)
    }

    /// Sideways wave along tentacle `i` at a height fraction (0 = water, 1 = tip), world px.
    func bend(_ i: Int, at f: CGFloat) -> CGFloat {
        let phase = CGFloat(i) * 2.3
        let w = CGFloat(config.tentacles[i].w)
        return w * 0.12 * f * f * sin(clock * 2.1 + phase - f * 2.6)
    }

    /// When the kraken next blinks (clock seconds); blinks come every few seconds, now and then a double blink.
    private var nextBlink: CGFloat = 1.8
    private var blinkStart: CGFloat = -10

    /// Which blink picture to show right now: nil = eyes open, then 0, 1, 2 as the lids close (2 = shut) and back.
    var blinkFrame: Int? {
        let e = clock - blinkStart
        let steps: [CGFloat] = [0.04, 0.08, 0.15, 0.19, 0.23]      // closing, shut, opening
        guard e >= 0, e < steps[4] else { return nil }
        if e < steps[0] { return 0 }
        if e < steps[1] { return 1 }
        if e < steps[2] { return 2 }
        if e < steps[3] { return 1 }
        return 0
    }

    private func updateBlink() {
        guard fleeStart == nil, clock >= nextBlink else { return }
        blinkStart = clock
        nextBlink = clock + (Bool.random() && Bool.random() ? 0.38 : CGFloat.random(in: 2.4...5.0))
    }

    /// The head: how far it has sunk (world px) and whether it is scared.
    func headPose() -> (down: CGFloat, scared: Bool) {
        let bob = 4 * sin(clock * 1.1)
        guard let f = fleeStart else { return (bob, false) }
        let e = clock - f
        if e < 0 { return (bob, true) }                           // eyes go wide first
        if e < 0.25 { return (bob - 14 * sin(e / 0.25 * .pi), true) } // a little jump of fright
        let k = min((e - 0.25) / (Self.fleeTime - 0.25), 1)
        return (bob + (CGFloat(config.head.h) + 30) * k * k, true)
    }

    // MARK: Particles

    private func splash(at i: Int) {
        let t = config.tentacles[i]
        let x = CGFloat(t.baseX), y = CGFloat(t.baseY)
        let w = CGFloat(t.w)
        for _ in 0..<18 {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -0.9...0.9)
            let v = CGFloat.random(in: 140...320)
            particles.append(KrakenParticle(kind: .drop, x: x + CGFloat.random(in: -0.35...0.35) * w, y: y - 4,
                                            vx: cos(a) * v, vy: sin(a) * v, radius: CGFloat.random(in: 2.5...5.5),
                                            lifetime: 2, floorY: y + 6))
        }
    }

    private func headSplash() {
        let h = config.head
        let y = CGFloat(h.y + h.h)
        for _ in 0..<26 {
            let a = -CGFloat.pi / 2 + CGFloat.random(in: -1.0...1.0)
            let v = CGFloat.random(in: 120...280)
            particles.append(KrakenParticle(kind: .drop, x: CGFloat(h.x) + CGFloat.random(in: 0.15...0.85) * CGFloat(h.w), y: y - 4,
                                            vx: cos(a) * v, vy: sin(a) * v, radius: CGFloat.random(in: 3...6),
                                            lifetime: 2, floorY: y + 6))
        }
    }

    private func headBubble() {
        let h = config.head
        let y = CGFloat(h.y + h.h)
        particles.append(KrakenParticle(kind: .bubble, x: CGFloat(h.x) + CGFloat.random(in: 0.2...0.8) * CGFloat(h.w), y: y + 2,
                                        vx: CGFloat.random(in: -10...10), vy: CGFloat.random(in: -40 ... -15),
                                        radius: CGFloat.random(in: 4...10), lifetime: CGFloat.random(in: 0.5...0.9), floorY: y))
    }

    private func burstBubbles() {
        for _ in 0..<8 { headBubble() }
    }
}

// MARK: - Particles

struct KrakenParticle {
    /// drop: a splash droplet (falls, gone when it lands back in the water at `floorY`). bubble: a bubble popping at
    /// the surface where the kraken went down.
    enum Kind { case drop, bubble }
    let kind: Kind
    var x, y, vx, vy: CGFloat
    let radius: CGFloat
    let lifetime: CGFloat
    let floorY: CGFloat
    var age: CGFloat = 0

    var alpha: CGFloat {
        switch kind {
        case .drop: return 0.95
        case .bubble: return max(0, 1 - age / lifetime)
        }
    }

    mutating func tick(dt: CGFloat) {
        switch kind {
        case .drop:
            vy += 900 * dt
            x += vx * dt; y += vy * dt
        case .bubble:
            x += vx * dt; y += vy * dt
        }
        age += dt
    }
}
