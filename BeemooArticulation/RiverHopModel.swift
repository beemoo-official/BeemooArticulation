import SwiftUI
import UIKit

// MARK: - Config (from the screen JSON payload)

/// Elephant River Hop layout. Positions are in "world units" = pixels of the river background.
/// Image sizes assume the tightly cropped art (no empty space around the elephant or stone).
struct RiverHopConfig: Codable, Sendable {
    let backgroundAsset: String
    let standAsset: String
    let jumpAsset: String
    let stoneAsset: String
    let backgroundWidth: Double
    let backgroundHeight: Double
    /// Elephant height in world units (the jump frame is drawn 4% taller). Anchored at its feet.
    let elephantHeight: Double
    /// Stone draw width in world units.
    let stoneWidth: Double
    /// Where the feet land on the stone image, as a fraction from its top (0.30 = front half of the flat top).
    let stoneLandingY: Double
    /// Where the feet are across each elephant image, as a fraction of its width. The art faces right
    /// with the trunk raised, so the feet sit left of the image center. The jump frame's anchor keeps the
    /// body in the same place when the frames swap. Default to the measured values of the current art.
    let standAnchorX: Double?
    let jumpAnchorX: Double?
    /// Optional crouch frame (wind-up and landing). When set, all frames are drawn at their true sizes
    /// relative to the standing frame (they must be cut from one sheet at one scale).
    let crouchAsset: String?
    let crouchAnchorX: Double?
    /// Where the water meets each stone, in world units below the feet (splashes and ripples start here).
    /// Tall stepping objects (barrels) need this; flat stones use the default.
    let waterlineOffset: Double?
    /// Optional second air frame for the way down (knees up, feet reaching to land). The jump frame is then
    /// used only while rising, until `riseFraction` of the flight.
    let fallAsset: String?
    let fallAnchorX: Double?
    let riseFraction: Double?
    /// For a person: keep the body upright with this small fixed forward lean (radians) instead of
    /// tilting it along the arc (which suits the elephant).
    let flightLean: Double?
    /// Scales squash and stretch (1 = elephant; lower is subtler, for a person).
    let squashScale: Double?
    /// Fixed apex height of each hop in world units (default grows with the hop distance).
    let arcHeight: Double?
    /// Optional living background: rippling water, swaying palms, a bobbing ship, drifting clouds, bobbing barrels.
    let motion: SceneMotionConfig?
    /// Where the feet sit vertically on screen (0 = top, 1 = bottom). Lower leaves room above for high jumps.
    let cameraFeetY: Double?
    /// Expanding rings on the water when landing on a stone (default on).
    let ripples: Bool?
    /// A treasure chest at the far bank that pops open when the hopper arrives.
    let chest: ChestConfig?
    let start: Point
    let stones: [Point]
    let end: Point

    struct Point: Codable, Sendable {
        let x: Double
        let y: Double
    }
}

/// Motion for a sea background (see SeaSceneMotion.metal). Numbers are in background pixels and are
/// measured from one background image, so a new background needs a new mask and numbers.
struct SceneMotionConfig: Codable, Sendable {
    let maskAsset: String        // red = ocean, green = palm leaves, blue = ship (any size; sampled by UV)
    let horizonY: Double
    let waterBottomY: Double
    let shipPivotX: Double
    let shipPivotY: Double
    let oceanStrength: Double
    let oceanSpeed: Double
    let sparkle: Double
    let swell: Double
    let palmSway: Double
    let palmSpeed: Double
    let shipBob: Double
    let shipRock: Double         // degrees
    let shipSpeed: Double
    /// Barrels (stones) bob up and down by this many pixels.
    let barrelBob: Double?
    /// Clouds cut out of the sky; they drift right and fade out before `cloudLimitX` (palms), then come back on the left.
    let clouds: [Cloud]?
    let cloudSpeed: Double?
    let cloudLimitX: Double?

    struct Cloud: Codable, Sendable {
        let asset: String
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
}

/// Closed and open chest pictures (cut from one sheet at one scale), placed in background pixels.
struct ChestConfig: Codable, Sendable {
    let closedAsset: String
    let openAsset: String
    let closed: Frame
    let open: Frame
    /// The chest's own bottom-center and mouth (the pictures include a shadow, so their frames are wider).
    let baseX: Double?
    let baseY: Double?
    let mouthX: Double?
    let mouthY: Double?
    struct Frame: Codable, Sendable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
}

// MARK: - River hop physics + camera

@Observable
final class RiverHopState {
    let config: RiverHopConfig

    // Images (preloaded before the scene shows)
    var backgroundImage: UIImage?
    var standImage: UIImage?
    var jumpImage: UIImage?
    var crouchImage: UIImage?
    var fallImage: UIImage?
    var cloudImages: [UIImage?] = []
    var chestClosedImage: UIImage?
    var chestOpenImage: UIImage?
    /// Clock time when the chest opens (set on reaching the far bank).
    private(set) var chestOpenAt: CGFloat?
    private var coinsLeft = 0
    var motionMask: Image?
    /// Seconds since the scene started (drives water, clouds and bobbing).
    private(set) var clock: CGFloat = 0
    var stoneImage: UIImage?
    var isReady = false

    /// Feet positions in hop order: start bank, 9 stones, far bank.
    let path: [CGPoint]
    /// 0 = start bank; 1...stones.count = on a stone; path.count - 1 = far bank.
    var index = 0
    var pos: CGPoint

    enum Phase { case idle, windup, flight, celebration }
    var phase: Phase = .idle
    private var timer: CGFloat = 0
    private var from: CGPoint = .zero
    private var to: CGPoint = .zero

    // Squash/stretch spring (1 = rest), lean in radians
    var s: CGFloat = 1
    private var sv: CGFloat = 0
    private var sTarget: CGFloat = 1
    var lean: CGFloat = 0

    // Each stone dips a little when landed on
    var stoneDip: [CGFloat]
    private var stoneDipV: [CGFloat]

    // Camera: (camX, camY) is the world point drawn at (anchorX × width, height / 2)
    var camX: CGFloat = 0
    var camY: CGFloat = 0
    var zoom: CGFloat = 1
    var punch: CGFloat = 0
    enum CameraMode { case overview, pushIn, follow, pullOut }
    /// Stays close on the elephant the whole game (no overview at the start or end)
    var cameraMode: CameraMode = .follow
    private var camTimer: CGFloat = 0
    private var camFrom = (x: CGFloat(0), y: CGFloat(0), z: CGFloat(1))

    /// How many stone gaps fit across the free part of the screen while following: the current
    /// stone plus the next one or two ahead, so the elephant is big but the child sees where it's going.
    var followSpanGaps: CGFloat = 2.6
    /// Upper limit on the elephant's height as a share of the screen height (keeps phones from over-zooming).
    var maxElephantScreenHeight: CGFloat = 0.48
    /// Where the elephant's feet sit vertically on screen (0 = top, 1 = bottom).
    var feetScreenY: CGFloat = 0.64
    /// Horizontal position on screen of the camera's center: the middle of the area right of the word panel.
    var anchorX: CGFloat = 0.7
    /// Width of the screen area right of the word panel, as a share of the screen width.
    var freeWidthFraction: CGFloat = 0.6

    var screenW: CGFloat = 1
    var screenH: CGFloat = 1

    var drops: [WaterDrop] = []
    var ripples: [Ripple] = []

    /// Called when the feet touch a stone or the far bank. `reachedEnd` is true on the far bank.
    var onLand: ((_ reachedEnd: Bool) -> Void)?

    var standAnchorX: CGFloat { CGFloat(config.standAnchorX ?? 0.351) }
    var jumpAnchorX: CGFloat { CGFloat(config.jumpAnchorX ?? 0.366) }
    /// Typical distance between stones, used to frame the camera
    private var stoneGap: CGFloat {
        let s = config.stones
        guard s.count > 1, let first = s.first, let last = s.last else { return 105 }
        return CGFloat(last.x - first.x) / CGFloat(s.count - 1)
    }

    var bw: CGFloat { CGFloat(config.backgroundWidth) }
    var bh: CGFloat { CGFloat(config.backgroundHeight) }
    var elephantHeight: CGFloat { CGFloat(config.elephantHeight) }
    var showsJumpFrame: Bool { phase == .flight }
    /// Seconds left showing the crouch frame after a landing (absorbing the impact).
    private var landCrouch: CGFloat = 0
    enum Frame { case stand, crouch, jump, fall }
    /// Share of the current flight done (0...1), for choosing the rising or falling frame.
    private var flightProgress: CGFloat = 0
    var frame: Frame {
        if phase == .flight {
            if fallImage != nil && flightProgress >= CGFloat(config.riseFraction ?? 0.45) { return .fall }
            return .jump
        }
        if crouchImage != nil && (phase == .windup || landCrouch > 0) { return .crouch }
        return .stand
    }
    var crouchAnchorX: CGFloat { CGFloat(config.crouchAnchorX ?? config.standAnchorX ?? 0.351) }
    var fallAnchorX: CGFloat { CGFloat(config.fallAnchorX ?? config.jumpAnchorX ?? 0.366) }
    /// Squash/stretch strength: 1 for the elephant.
    private var k: CGFloat { CGFloat(config.squashScale ?? 1) }
    /// Scales a squash/stretch target around rest (1).
    private func sq(_ v: CGFloat) -> CGFloat { 1 + (v - 1) * k }
    private var waterline: CGFloat { CGFloat(config.waterlineOffset ?? 0) }
    /// Ripples sit just below where the splash starts: under a flat stone's top, or right at a barrel's waterline.
    private var rippleDrop: CGFloat { config.waterlineOffset == nil ? 14 : 2 }
    /// The wind-up is held a little longer when there is a real crouch pose to show.
    private var windupDuration: CGFloat { crouchImage != nil ? 0.24 : 0.16 }
    var hopCount: Int { path.count - 1 }

    init(config: RiverHopConfig) {
        self.config = config
        if let f = config.cameraFeetY { feetScreenY = CGFloat(f) }
        let pts = [config.start] + config.stones + [config.end]
        path = pts.map { CGPoint(x: $0.x, y: $0.y) }
        pos = path[0]
        stoneDip = Array(repeating: 0, count: config.stones.count)
        stoneDipV = Array(repeating: 0, count: config.stones.count)
    }

    // MARK: Loading

    func preload(apiClient: APIClient) async {
        async let b = Self.loadImage(config.backgroundAsset, from: apiClient)
        async let st = Self.loadImage(config.standAsset, from: apiClient)
        async let j = Self.loadImage(config.jumpAsset, from: apiClient)
        async let sn = Self.loadImage(config.stoneAsset, from: apiClient)
        backgroundImage = await b
        standImage = await st
        jumpImage = await j
        stoneImage = await sn
        if let crouchPath = config.crouchAsset {
            crouchImage = await Self.loadImage(crouchPath, from: apiClient)
        }
        if let fallPath = config.fallAsset {
            fallImage = await Self.loadImage(fallPath, from: apiClient)
        }
        if let chest = config.chest {
            chestClosedImage = await Self.loadImage(chest.closedAsset, from: apiClient)
            chestOpenImage = await Self.loadImage(chest.openAsset, from: apiClient)
        }
        if let motion = config.motion {
            if let maskImage = await Self.loadImage(motion.maskAsset, from: apiClient) {
                motionMask = Image(uiImage: maskImage)
            }
            var loaded: [UIImage?] = []
            for cloud in motion.clouds ?? [] {
                loaded.append(await Self.loadImage(cloud.asset, from: apiClient))
            }
            cloudImages = loaded
        }
        isReady = backgroundImage != nil && standImage != nil && stoneImage != nil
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
        switch cameraMode {
        case .overview: applyCamera(overviewCamera())
        case .follow: applyCamera(followCamera())   // snap, so the first frame is already framed
        case .pushIn, .pullOut: break
        }
    }

    private func overviewCamera() -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let z = max(screenW / bw, screenH / bh)     // fill the screen with the whole river
        return clamp(x: bw / 2, y: bh / 2, z: z)
    }

    /// Close on the elephant, aimed at where it will LAND (not where it is mid-air), so the camera
    /// glides sideways during a hop and never rides the jump arc. The elephant sits in the left third
    /// of the free area, with the next stones ahead of it in view.
    private func followCamera() -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let freeW = screenW * freeWidthFraction
        let spanZoom = freeW / (followSpanGaps * stoneGap)
        let capZoom = maxElephantScreenHeight * screenH / elephantHeight
        let p = phase == .flight || phase == .windup ? to : pos
        // Near the left edge of the river the camera can't scroll further left, so the elephant
        // would slide behind the word panel. Zoom in just enough to keep its body right of the panel.
        let freeMinX = (anchorX - freeWidthFraction / 2) * screenW + 12
        let bodyLeft = standAnchorX * elephantHeight * 1.35     // tail end of the elephant, from the feet
        let edgeZoom = freeMinX / max(p.x - bodyLeft, 1)
        let z = max(overviewCamera().z, min(max(spanZoom, edgeZoom), capZoom * 1.15))
        let visibleH = screenH / z
        let lookAhead = 0.12 * freeW / z
        return clamp(x: p.x + lookAhead, y: p.y - (feetScreenY - 0.5) * visibleH, z: z)
    }

    /// Never show past the edges of the background.
    private func clamp(x: CGFloat, y: CGFloat, z: CGFloat) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let leftSpan = anchorX * screenW / z, rightSpan = (1 - anchorX) * screenW / z
        let halfH = screenH / 2 / z
        let cx = min(max(x, leftSpan), max(leftSpan, bw - rightSpan))
        let cy = min(max(y, halfH), max(halfH, bh - halfH))
        return (cx, cy, z)
    }

    private func applyCamera(_ c: (x: CGFloat, y: CGFloat, z: CGFloat)) {
        camX = c.x; camY = c.y; zoom = c.z
    }

    /// "Start": the camera is already on the elephant; just a little "ready!" bounce.
    func startHopping() {
        cameraMode = .follow
        sv -= 4 * k
    }

    // MARK: Hop

    func triggerHop() {
        guard phase == .idle, cameraMode == .follow, index < path.count - 1 else { return }
        from = path[index]
        to = path[index + 1]
        timer = 0
        phase = .windup
        sTarget = sq(0.84)
        flightProgress = 0
    }

    /// Pitch of the body during flight, in radians (nose up on take-off, nose down on landing).
    var pitch: CGFloat = 0

    private var flightDuration: CGFloat {
        let dist = hypot(to.x - from.x, to.y - from.y)
        return 0.44 + dist / 1100
    }

    /// Apex height above the higher end of the hop: a real-feeling hop, about half the elephant's height.
    private var arcHeight: CGFloat {
        if let fixed = config.arcHeight { return CGFloat(fixed) }
        let dist = hypot(to.x - from.x, to.y - from.y)
        return 30 + dist * 0.18
    }

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        clock += dt
        spawnCoins()

        switch phase {
        case .windup:
            // Anticipation: crouch, lean back a touch
            timer += dt
            let windLean: CGFloat = config.flightLean.map { CGFloat($0) * 0.5 } ?? -0.05
            pitch += (windLean - pitch) * min(1, 14 * dt)
            if timer >= windupDuration {
                phase = .flight
                timer = 0
                sTarget = sq(1.08)
                sv += 5 * k  // push off
            }
        case .flight:
            // Projectile: constant horizontal speed, parabolic height, so the arc reads as a real jump
            timer += dt
            let T = flightDuration
            let u = min(timer / T, 1)
            flightProgress = u
            let h = arcHeight + max(0, from.y - to.y)        // clear the higher end when hopping up
            let x = lerp(from.x, to.x, u)
            let y = lerp(from.y, to.y, u) - 4 * h * u * (1 - u)
            pos = CGPoint(x: x, y: y)
            // Body follows the direction of travel (softened), so it noses up then down
            let vx = (to.x - from.x) / T
            let vy = ((to.y - from.y) - 4 * h * (1 - 2 * u)) / T
            if let upright = config.flightLean {
                pitch = CGFloat(upright)
            } else {
                pitch = max(-0.32, min(0.32, atan2(vy, max(vx, 1)) * 0.45))
            }
            // Stretch on the way up, relax at the apex, brace just before touching down
            sTarget = sq(u < 0.5 ? 1.08 - 0.12 * u : (u > 0.85 ? 0.97 : 1.02))
            if u >= 1 { land() }
        case .celebration:
            timer += dt
            if timer.truncatingRemainder(dividingBy: 0.7) < dt { sv -= 5 * k }
        case .idle:
            sTarget = 1
        }

        if landCrouch > 0 { landCrouch -= dt }

        // Springs
        sv += (-420 * (s - sTarget) - 32 * sv) * dt
        s = min(max(s + sv * dt, 0.7), 1.25)
        if phase != .flight && phase != .windup { pitch += -pitch * min(1, 12 * dt) }
        lean = pitch
        for k in stoneDip.indices {
            stoneDipV[k] += (-160 * stoneDip[k] - 10 * stoneDipV[k]) * dt
            stoneDip[k] += stoneDipV[k] * dt
        }

        // Camera
        switch cameraMode {
        case .overview:
            applyCamera(overviewCamera())
        case .pushIn, .pullOut:
            camTimer += dt
            let duration: CGFloat = cameraMode == .pushIn ? 1.5 : 1.7
            let u = min(camTimer / duration, 1), e = easeInOutCubic(u)
            let target = cameraMode == .pushIn ? followCamera() : overviewCamera()
            camX = lerp(camFrom.x, target.x, e)
            camY = lerp(camFrom.y, target.y, e)
            zoom = exp(lerp(log(camFrom.z), log(target.z), e))
            if u >= 1 {
                if cameraMode == .pushIn {
                    cameraMode = .follow
                    sv -= 4 * k  // little "ready!" bounce
                } else {
                    cameraMode = .overview
                }
            }
        case .follow:
            let target = followCamera(), f = 1 - exp(-3 * dt)
            camX += (target.x - camX) * f
            camY += (target.y - camY) * f
            zoom += (target.z - zoom) * f
        }
        punch *= exp(-7 * dt)

        // Particles
        for k in drops.indices { drops[k].tick(dt: dt) }
        drops.removeAll { $0.age >= $0.lifetime }
        for k in ripples.indices { ripples[k].age += dt }
        ripples.removeAll { $0.age >= $0.lifetime }
    }

    private func land() {
        index += 1
        pos = path[index]
        sTarget = 1
        sv = -6.5 * k    // squash on impact, then the spring settles it
        if crouchImage != nil { landCrouch = 0.14 }   // knees bend for a moment as the weight lands
        pitch = config.flightLean == nil ? 0.06 : 0   // small forward nod as the weight lands (elephant)
        punch = 0.01
        let stone = index - 1
        let onStone = stone >= 0 && stone < stoneDip.count
        if onStone { stoneDipV[stone] += 60 }
        splash(at: onStone ? CGPoint(x: pos.x, y: pos.y + waterline) : pos, onStone: onStone)

        let reachedEnd = index >= path.count - 1
        if reachedEnd {
            phase = .celebration
            timer = 0
            confetti(at: CGPoint(x: pos.x, y: pos.y - elephantHeight))
            if config.chest != nil {
                chestOpenAt = clock + 0.3      // a beat after landing
                coinsLeft = 46
            }
        } else {
            phase = .idle
        }
        onLand?(reachedEnd)
    }

    // MARK: Particles

    private func splash(at p: CGPoint, onStone: Bool) {
        let colors: [UIColor] = onStone
            ? [UIColor(red: 0.91, green: 0.97, blue: 1, alpha: 1), UIColor(red: 0.5, green: 0.83, blue: 0.95, alpha: 1)]
            : [UIColor(red: 0.85, green: 0.72, blue: 0.47, alpha: 1), UIColor(red: 0.72, green: 0.58, blue: 0.34, alpha: 1)]
        for k in 0..<(onStone ? 18 : 12) {
            let angle = -CGFloat.pi / 2 + CGFloat.random(in: -1.2...1.2)
            let speed = CGFloat.random(in: 90...260)
            drops.append(WaterDrop(x: p.x + CGFloat.random(in: -20...20), y: p.y,
                                   vx: cos(angle) * speed, vy: sin(angle) * speed,
                                   radius: CGFloat.random(in: 2...5.5), lifetime: CGFloat.random(in: 0.5...1.0),
                                   color: colors[k % colors.count], isConfetti: false))
        }
        if onStone && (config.ripples ?? true) {
            ripples.append(Ripple(x: p.x, y: p.y + rippleDrop, age: 0, lifetime: 0.9))
            ripples.append(Ripple(x: p.x, y: p.y + rippleDrop, age: -0.18, lifetime: 0.9))
        }
    }

    private func confetti(at p: CGPoint) {
        let colors: [UIColor] = [
            UIColor(red: 0.96, green: 0.72, blue: 0.04, alpha: 1), UIColor(red: 1, green: 0.56, blue: 0.69, alpha: 1),
            UIColor(red: 0.49, green: 0.81, blue: 0.29, alpha: 1), UIColor(red: 0.5, green: 0.83, blue: 0.95, alpha: 1),
        ]
        for k in 0..<40 {
            let angle = -CGFloat.pi / 2 + CGFloat.random(in: -1.3...1.3)
            let speed = CGFloat.random(in: 220...480)
            drops.append(WaterDrop(x: p.x, y: p.y, vx: cos(angle) * speed, vy: sin(angle) * speed,
                                   radius: CGFloat.random(in: 4...9), lifetime: CGFloat.random(in: 0.9...1.6),
                                   color: colors[k % colors.count], isConfetti: true))
        }
    }

    // MARK: Treasure chest

    /// 0 before the chest opens, then seconds since it opened.
    var chestOpenTime: CGFloat? {
        guard let t0 = chestOpenAt, clock >= t0 else { return nil }
        return clock - t0
    }

    /// A springy pop when the lid flies open: 1 at rest.
    var chestPop: CGFloat {
        guard let t = chestOpenTime else { return 1 }
        return 1 + 0.16 * exp(-4.5 * t) * sin(15 * t + 0.6)
    }

    /// Gold coins burst out of the open chest over its first ~0.8 s.
    private func spawnCoins() {
        guard coinsLeft > 0, let t = chestOpenTime, let chest = config.chest else { return }
        let n = t < 0.05 ? 14 : 2
        let o = chest.open
        let mouth = CGPoint(x: chest.mouthX ?? (o.x + o.w * 0.5), y: chest.mouthY ?? (o.y + o.h * 0.42))
        let golds: [UIColor] = [
            UIColor(red: 1, green: 0.84, blue: 0.2, alpha: 1), UIColor(red: 0.98, green: 0.72, blue: 0.08, alpha: 1),
            UIColor(red: 1, green: 0.93, blue: 0.55, alpha: 1),
        ]
        for k in 0..<min(n, coinsLeft) {
            let angle = -CGFloat.pi / 2 + CGFloat.random(in: -0.9...0.9)
            let speed = CGFloat.random(in: 260...520)
            drops.append(WaterDrop(x: mouth.x + CGFloat.random(in: -30...30), y: mouth.y,
                                   vx: cos(angle) * speed, vy: sin(angle) * speed,
                                   radius: CGFloat.random(in: 6...10), lifetime: CGFloat.random(in: 0.9...1.4),
                                   color: golds[k % golds.count], isConfetti: false))
        }
        coinsLeft -= min(n, coinsLeft)
    }

    // MARK: Background motion

    /// How far barrel `k` has bobbed (world px, down is positive).
    func barrelBob(_ k: Int) -> CGFloat {
        guard let amp = config.motion?.barrelBob else { return 0 }
        return CGFloat(amp) * sin(clock * 1.5 + CGFloat(k) * 1.7)
    }

    /// Where cloud `i` has drifted to (left x, world px) and how visible it is near the ends of its path.
    func cloudPlacement(_ i: Int) -> (x: CGFloat, alpha: CGFloat) {
        guard let motion = config.motion, let clouds = motion.clouds, i < clouds.count else { return (0, 0) }
        let c = clouds[i]
        let w = CGFloat(c.w)
        let speed = CGFloat(motion.cloudSpeed ?? 6) * (0.7 + 0.3 * min(CGFloat(c.h) / 60, 2))   // bigger = closer = faster
        let xa = -w, xb = CGFloat(motion.cloudLimitX ?? Double(bw)) - w
        let period = max(xb - xa, 1)
        let x = xa + (CGFloat(c.x) - xa + speed * clock).truncatingRemainder(dividingBy: period)
        let fade: CGFloat = 250
        let alpha = max(0, min(1, (x - xa) / fade, (xb - x) / fade))
        return (x, alpha)
    }

    // MARK: Helpers

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private func easeInOutCubic(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
}

// MARK: - Particles

struct WaterDrop {
    var x, y, vx, vy: CGFloat
    let radius: CGFloat
    let lifetime: CGFloat
    let color: UIColor
    let isConfetti: Bool
    var age: CGFloat = 0
    var rotation: CGFloat = .random(in: 0...6)

    var alpha: CGFloat { max(0, 1 - age / lifetime) }

    mutating func tick(dt: CGFloat) {
        vy += 900 * dt
        x += vx * dt
        y += vy * dt
        if isConfetti { rotation += 8 * dt }
        age += dt
    }
}

struct Ripple {
    let x, y: CGFloat
    var age: CGFloat
    let lifetime: CGFloat
}
