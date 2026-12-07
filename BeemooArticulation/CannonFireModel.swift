import SwiftUI
import UIKit

// MARK: - Config (from the level JSON)

struct CannonFireConfig: Codable, Sendable {
    let backgroundAsset: String      // sky, sea, island (full scene, drawn full-bleed)
    let deckAsset: String            // deck + railing, transparent above; same frame as the background
    let sceneWidth: Double           // background/deck image size in pixels
    let sceneHeight: Double
    let horizonY: Double             // scene px
    let railTopY: Double             // scene px, top of the railing
    let cannonAsset: String
    let cannonWidth: Double          // cannon image size in pixels
    let cannonHeight: Double
    let muzzleX: Double              // cannon image px: center of the barrel's mouth
    let muzzleY: Double
    let breechX: Double              // cannon image px: back of the barrel (sets the recoil direction)
    let breechY: Double
    let fusePath: [[Double]]         // cannon image px, from the rope's tip down to its socket
    let ballAsset: String
    let crateAsset: String
    let smokeAsset: String
    let flashAsset: String
    let splashAsset: String
    let splinterAsset: String
    let targets: [String]            // shown in order, one at a time
    let shots: Int                   // cannonballs in the crate = hits to finish
    let fuseSeconds: Double          // seconds of sustained R to burn the whole fuse
    /// Optional moving sea and island palms (same shader as Treasure Coins)
    let backgroundMotion: BeachMotionConfig?
    /// Cannon image px where the wheels touch the deck; soft shadows go here so it sits on the boards
    let wheelContacts: [[Double]]?
    /// Scene px where the deck's floorboards begin (below the railing's base); wheels must land below this
    let deckFloorY: Double?
}

// MARK: - Layout

/// Everything is placed from the available space, never per device.
/// Coordinates are full-screen (the scene runs under the notch and home indicator);
/// HUD pieces subtract the safe-area insets themselves.
struct CannonLayout {
    let full: CGSize
    let insets: EdgeInsets
    let config: CannonFireConfig
    var crateAspect: CGFloat = 353.0 / 497.0
    var targetAspect: CGFloat = 362.0 / 392.0

    var safe: CGRect {
        CGRect(x: insets.leading, y: insets.top,
               width: full.width - insets.leading - insets.trailing,
               height: full.height - insets.top - insets.bottom)
    }
    var isCompact: Bool { safe.height < 600 }
    var margin: CGFloat { isCompact ? 10 : 24 }
    var gap: CGFloat { isCompact ? 8 : 20 }

    // Scene (background + deck) drawn scaledToFill over the whole screen
    private var sw: CGFloat { CGFloat(config.sceneWidth) }
    private var sh: CGFloat { CGFloat(config.sceneHeight) }
    var sceneScale: CGFloat { max(full.width / sw, full.height / sh) }
    /// The scene is bottom-anchored: on tall screens it crops sky, never the deck the cannon stands on.
    static let sceneAnchorY: CGFloat = 0.9
    var sceneRect: CGRect {
        let w = sw * sceneScale, h = sh * sceneScale
        return CGRect(x: (full.width - w) / 2, y: (full.height - h) * Self.sceneAnchorY, width: w, height: h)
    }
    /// Where the floorboards start on screen
    var deckFloor: CGFloat { sceneRect.minY + CGFloat(config.deckFloorY ?? 800) * sceneScale }
    /// The front wheel touches down here, just above the bottom edge
    var groundLine: CGFloat { full.height - (isCompact ? 4 : 14) }
    var horizon: CGFloat { sceneRect.minY + CGFloat(config.horizonY) * sceneScale }
    var railTop: CGFloat { sceneRect.minY + CGFloat(config.railTopY) * sceneScale }

    // BEEMOO column (left), starts below the runner's home button
    var columnWidth: CGFloat { min(max(safe.width * 0.24, 170), 320) }
    var belowChrome: CGFloat { safe.minY + 14 + 44 + (isCompact ? 6 : 14) }
    var columnRect: CGRect {
        CGRect(x: safe.minX + margin, y: belowChrome,
               width: columnWidth, height: safe.maxY - margin * 0.4 - belowChrome)
    }
    var beemooMaxSize: CGFloat { min(columnWidth * 0.9, safe.height * 0.42) }
    var bubbleFontSize: CGFloat { isCompact ? 22 : min(max(safe.height * 0.035, 24), 32) }

    // Cannon: the hero, standing on the deck right of BEEMOO
    /// Sized and placed so every wheel stands on the floorboards: the nearest wheel on the ground line,
    /// and the farthest wheel (higher up the picture) never above where the boards begin.
    var cannonRect: CGRect {
        let ch = CGFloat(config.cannonHeight)
        let ys = (config.wheelContacts ?? []).compactMap { $0.count == 2 ? CGFloat($0[1]) / ch : nil }
        let front = ys.max() ?? 1, rear = ys.min() ?? 1
        var h = min(0.6 * sh * sceneScale, 0.64 * safe.height)
        let pad: CGFloat = isCompact ? 4 : 10
        if front > rear, groundLine - (front - rear) * h < deckFloor + pad {
            h = max((groundLine - deckFloor - pad) / (front - rear), 40)
        }
        let w = h * CGFloat(config.cannonWidth / config.cannonHeight)
        let cx = max(safe.minX + safe.width * 0.45, columnRect.maxX + gap + w / 2)
        return CGRect(x: cx - w / 2, y: groundLine - front * h, width: w, height: h)
    }
    /// Cannon image px -> screen point (cannon at rest)
    func cannonPoint(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: cannonRect.minX + CGFloat(x / config.cannonWidth) * cannonRect.width,
                y: cannonRect.minY + CGFloat(y / config.cannonHeight) * cannonRect.height)
    }
    var muzzle: CGPoint { cannonPoint(config.muzzleX, config.muzzleY) }
    var aimDirection: CGVector {
        let b = cannonPoint(config.breechX, config.breechY), m = muzzle
        let dx = m.x - b.x, dy = m.y - b.y, len = max(sqrt(dx * dx + dy * dy), 1)
        return CGVector(dx: dx / len, dy: dy / len)
    }

    // Target, floating on the water to the right
    var waterline: CGFloat { horizon + 0.62 * (railTop - horizon) }
    var targetWidth: CGFloat { min(max((railTop - horizon) * 0.75, 56), 260) }
    var targetHeight: CGFloat { targetWidth * targetAspect }
    var targetCenterX: CGFloat {
        muzzle.x + (safe.maxX - margin - targetWidth / 2 - muzzle.x) * 0.7
    }
    var hitPoint: CGPoint { CGPoint(x: targetCenterX, y: waterline - targetHeight * 0.45) }

    // Cannonball crate, bottom-right on the deck
    var crateRect: CGRect {
        let w = min(max(safe.width * 0.13, 90), 200), h = w * crateAspect
        return CGRect(x: safe.maxX - margin - w, y: groundLine - h, width: w, height: h)
    }

    // The big button (Go! / adult confirm), on the deck between the cannon and the crate
    var buttonSize: CGFloat { min(max(safe.height * 0.15, 56), isCompact ? 64 : 96) }
    var buttonCenter: CGPoint {
        let room = crateRect.minX - cannonRect.maxX
        if room >= buttonSize + gap {
            return CGPoint(x: (cannonRect.maxX + crateRect.minX) / 2, y: safe.maxY - margin - buttonSize / 2)
        }
        // Not enough room beside the crate: sit just above it
        return CGPoint(x: crateRect.midX, y: crateRect.minY - gap - buttonSize / 2)
    }
}

// MARK: - Game state (stepped every frame by FrameDriver)

@Observable
final class CannonFireState {
    enum Phase: Equatable { case loading, aiming, firing, flying, impact, sinking, rising, finished }

    struct Particle {
        enum Kind { case smoke, flash, splash, splinter, bubble, spark }
        var kind: Kind
        var pos: CGPoint
        var vel: CGVector
        var size: CGFloat          // points
        var growth: CGFloat        // size multiplier per second
        var rot: CGFloat = 0
        var spin: CGFloat = 0
        var gravity: CGFloat = 0
        var life: CGFloat = 0
        var maxLife: CGFloat
        var behindDeck: Bool       // impact effects sit behind the railing
    }

    let config: CannonFireConfig
    var layout: CannonLayout?

    // Images
    var background: UIImage?
    var deck: UIImage?
    var cannon: UIImage?
    var ball: UIImage?
    var crate: UIImage?
    var smoke: UIImage?
    var flash: UIImage?
    var splash: UIImage?
    var splinter: UIImage?
    var targetImages: [UIImage] = []
    var isReady = false

    // Game
    private(set) var phase: Phase = .loading
    private(set) var phaseTime: CGFloat = 0
    private(set) var time: CGFloat = 0
    private(set) var fuse: CGFloat = 0               // 0...1 along the rope
    private(set) var shotsFired = 0
    private(set) var targetIndex = 0
    /// Set by the screen every frame: the R sound is being heard right now and may count.
    var rHeard = false
    /// Adult tapped the button: burn the rest of the fuse quickly.
    private(set) var quickLight = false
    private(set) var lastShotWasTap = false

    // Animation
    private(set) var recoil: CGFloat = 0
    private var recoilVel: CGFloat = 0
    private(set) var shake: CGFloat = 0
    private(set) var ballT: CGFloat = 0
    private(set) var targetSink: CGFloat = 0
    private(set) var targetRise: CGFloat = 1
    private(set) var targetTilt: CGFloat = 0
    private(set) var jolt: CGFloat = 0
    private var joltVel: CGFloat = 0
    private(set) var particles: [Particle] = []
    private var sparkTimer: CGFloat = 0

    var onFire: (() -> Void)?
    var onHit: ((_ shot: Int, _ byTap: Bool) -> Void)?
    var onFinished: (() -> Void)?

    private let flightDuration: CGFloat = 0.7
    /// Ignore the mic briefly after a new target appears, so praise audio can't light the fuse.
    private let aimingGrace: CGFloat = 0.8

    init(config: CannonFireConfig) { self.config = config }

    var shotsRemaining: Int { max(config.shots - shotsFired, 0) }
    var isBurning: Bool { phase == .aiming && (quickLight || (rHeard && phaseTime > aimingGrace)) }
    var currentTarget: UIImage? { targetImages.isEmpty ? nil : targetImages[targetIndex % targetImages.count] }

    // MARK: Loading

    func preload(apiClient: APIClient) async {
        async let bg = load(config.backgroundAsset, apiClient)
        async let dk = load(config.deckAsset, apiClient)
        async let cn = load(config.cannonAsset, apiClient)
        async let bl = load(config.ballAsset, apiClient)
        async let cr = load(config.crateAsset, apiClient)
        async let sm = load(config.smokeAsset, apiClient)
        async let fl = load(config.flashAsset, apiClient)
        async let sp = load(config.splashAsset, apiClient)
        async let st = load(config.splinterAsset, apiClient)
        background = await bg; deck = await dk; cannon = await cn; ball = await bl; crate = await cr
        smoke = await sm; flash = await fl; splash = await sp; splinter = await st
        var targets: [UIImage] = []
        for path in config.targets {
            if let img = await load(path, apiClient) { targets.append(img) }
        }
        targetImages = targets
        isReady = true
    }

    private func load(_ path: String, _ apiClient: APIClient) async -> UIImage? {
        if let cached = ImageCache.shared.image(for: path) { return cached }
        guard let (data, resp) = try? await URLSession.shared.data(from: apiClient.mediaURL(for: path)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: data) else { return nil }
        ImageCache.shared.store(img, for: path)
        return img
    }

    // MARK: Control

    /// Start the game: the first target is already floating, the fuse is ready.
    func begin() {
        guard phase == .loading || phase == .finished else { return }
        set(.aiming)
        targetRise = 1
    }

    /// An R heard while a shot is still flying or the next target is rising: fire as soon as it's ready.
    private var queuedShot = false

    /// The child said R: finish the fuse quickly and fire. If the cannon is busy with the last shot,
    /// remember it and fire the moment the next target is up (same feel as the coin game).
    func adultConfirm() {
        switch phase {
        case .aiming: quickLight = true
        case .loading, .finished: break
        default: queuedShot = true
        }
    }

    // MARK: Frame step

    func tick(dt rawDt: CGFloat) {
        let dt = min(rawDt, 1.0 / 30.0)
        time += dt
        phaseTime += dt
        guard let L = layout else { return }

        switch phase {
        case .loading, .finished:
            break
        case .aiming:
            if quickLight {
                fuse = min(1, fuse + dt / 0.35)
            } else if rHeard && phaseTime > aimingGrace {
                fuse = min(1, fuse + dt / CGFloat(max(config.fuseSeconds, 0.2)))
            }
            if isBurning {
                sparkTimer += dt
                if sparkTimer > 0.04 { sparkTimer = 0; emitFuseSparks(L) }
            }
            if fuse >= 1 { fire(L) }
        case .firing:
            if phaseTime >= 0.08 { set(.flying) }
        case .flying:
            ballT = min(1, phaseTime / flightDuration)
            if Int(phaseTime * 30) % 3 == 0 { emitTrail(L) }
            if ballT >= 1 { impact(L) }
        case .impact:
            if phaseTime >= 0.3 { set(.sinking) }
        case .sinking:
            let t = min(1, phaseTime / 0.9)
            targetSink = t * t
            targetTilt = 0.38 * t
            if Int(phaseTime * 20) % 2 == 0, t < 0.85 { emitBubble(L) }
            if t >= 1 {
                if shotsFired >= config.shots {
                    set(.finished)
                    onFinished?()
                } else {
                    targetIndex += 1
                    targetSink = 0
                    targetTilt = 0
                    targetRise = 0
                    set(.rising)
                }
            }
        case .rising:
            let t = min(1, phaseTime / 0.7)
            targetRise = Self.easeOutBack(t)
            if t >= 1 {
                targetRise = 1
                fuse = 0
                quickLight = queuedShot
                queuedShot = false
                set(.aiming)
            }
        }

        // Springs: cannon recoil and target jolt
        let rAcc = -60 * recoil - 9 * recoilVel
        recoilVel += rAcc * dt
        recoil += recoilVel * dt
        let jAcc = -90 * jolt - 10 * joltVel
        joltVel += jAcc * dt
        jolt += joltVel * dt
        shake *= exp(-dt * 9)
        if isBurning { shake = max(shake, 0.08) }

        // Particles
        for i in particles.indices {
            particles[i].life += dt
            particles[i].vel.dy += particles[i].gravity * dt
            particles[i].pos.x += particles[i].vel.dx * dt
            particles[i].pos.y += particles[i].vel.dy * dt
            particles[i].size *= 1 + particles[i].growth * dt
            particles[i].rot += particles[i].spin * dt
            if particles[i].kind == .smoke || particles[i].kind == .bubble {
                particles[i].vel.dx *= 1 - min(1, dt * 1.5)
                particles[i].vel.dy *= 1 - min(1, dt * 1.5)
            }
        }
        particles.removeAll { $0.life >= $0.maxLife }
    }

    private func set(_ p: Phase) {
        phase = p
        phaseTime = 0
    }

    // MARK: Events

    private func fire(_ L: CannonLayout) {
        lastShotWasTap = quickLight
        fuse = 1
        shotsFired += 1
        ballT = 0
        set(.firing)
        recoil = 1
        recoilVel = 0
        shake = 1
        let m = L.muzzle, d = L.aimDirection
        let s = L.cannonRect.width
        particles.append(Particle(kind: .flash, pos: m, vel: .zero, size: s * 0.32, growth: 3.0,
                                  rot: .random(in: 0...(2 * .pi)), maxLife: 0.16, behindDeck: false))
        for i in 0..<6 {
            let speed = CGFloat.random(in: 50...140) * (s / 400)
            let spread = CGFloat.random(in: -0.6...0.6)
            let vx = d.dx * speed + d.dy * spread * speed, vy = d.dy * speed - d.dx * spread * speed - 20
            particles.append(Particle(kind: .smoke, pos: CGPoint(x: m.x + d.dx * s * 0.04 * CGFloat(i), y: m.y + d.dy * s * 0.04 * CGFloat(i)),
                                      vel: CGVector(dx: vx, dy: vy), size: s * CGFloat.random(in: 0.12...0.2), growth: 0.9,
                                      rot: .random(in: 0...(2 * .pi)), spin: .random(in: -0.6...0.6),
                                      maxLife: .random(in: 1.1...1.7), behindDeck: false))
        }
        onFire?()
    }

    private func impact(_ L: CannonLayout) {
        set(.impact)
        let hit = L.hitPoint
        jolt = 1
        joltVel = 0
        shake = max(shake, 0.35)
        let tw = L.targetWidth
        particles.append(Particle(kind: .flash, pos: hit, vel: .zero, size: tw * 0.5, growth: 3.5,
                                  rot: .random(in: 0...(2 * .pi)), maxLife: 0.14, behindDeck: true))
        particles.append(Particle(kind: .splash, pos: CGPoint(x: L.targetCenterX, y: L.waterline - tw * 0.25),
                                  vel: CGVector(dx: 0, dy: -tw * 0.3), size: tw * 1.0, growth: 0.9,
                                  maxLife: 0.75, behindDeck: true))
        for _ in 0..<8 {
            let a = CGFloat.random(in: (-.pi * 0.95)...(-.pi * 0.05))
            let v = CGFloat.random(in: 2.5...5.0) * tw
            particles.append(Particle(kind: .splinter, pos: hit, vel: CGVector(dx: cos(a) * v, dy: sin(a) * v),
                                      size: tw * CGFloat.random(in: 0.18...0.32), growth: 0,
                                      rot: .random(in: 0...(2 * .pi)), spin: .random(in: -9...9), gravity: tw * 14,
                                      maxLife: .random(in: 0.7...1.0), behindDeck: true))
        }
        onHit?(shotsFired, lastShotWasTap)
    }

    // MARK: Emitters

    /// Fuse path in screen points, following the cannon's recoil
    func fusePoints(_ L: CannonLayout) -> [CGPoint] {
        let off = cannonOffset(L)
        return config.fusePath.compactMap { p in
            guard p.count == 2 else { return nil }
            let q = L.cannonPoint(p[0], p[1])
            return CGPoint(x: q.x + off.width, y: q.y + off.height)
        }
    }

    /// Point a fraction `t` of the way along a polyline
    static func point(along pts: [CGPoint], at t: CGFloat) -> CGPoint {
        guard pts.count > 1 else { return pts.first ?? .zero }
        var lengths: [CGFloat] = []
        for i in 1..<pts.count { lengths.append(hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
        var remaining = lengths.reduce(0, +) * min(max(t, 0), 1)
        for i in 1..<pts.count {
            let l = lengths[i - 1]
            if remaining <= l || i == pts.count - 1 {
                let u = l > 0 ? min(remaining / l, 1) : 0
                return CGPoint(x: pts[i - 1].x + (pts[i].x - pts[i - 1].x) * u, y: pts[i - 1].y + (pts[i].y - pts[i - 1].y) * u)
            }
            remaining -= l
        }
        return pts.last!
    }

    private func emitFuseSparks(_ L: CannonLayout) {
        let p = Self.point(along: fusePoints(L), at: fuse)
        let s = L.cannonRect.width
        for _ in 0..<2 {
            let a = CGFloat.random(in: 0...(2 * .pi)), v = CGFloat.random(in: 0.15...0.4) * s
            particles.append(Particle(kind: .spark, pos: p, vel: CGVector(dx: cos(a) * v, dy: sin(a) * v - s * 0.15),
                                      size: s * 0.018, growth: -1.2, gravity: s * 1.2, maxLife: 0.35, behindDeck: false))
        }
    }

    private func emitTrail(_ L: CannonLayout) {
        let p = ballPosition(L)
        particles.append(Particle(kind: .smoke, pos: p, vel: .zero, size: ballSize(L) * 0.9, growth: 1.2,
                                  rot: .random(in: 0...(2 * .pi)), maxLife: 0.45, behindDeck: false))
    }

    private func emitBubble(_ L: CannonLayout) {
        let x = L.targetCenterX + CGFloat.random(in: -0.4...0.4) * L.targetWidth
        particles.append(Particle(kind: .bubble, pos: CGPoint(x: x, y: L.waterline - 2),
                                  vel: CGVector(dx: 0, dy: -L.targetWidth * CGFloat.random(in: 0.2...0.5)),
                                  size: L.targetWidth * CGFloat.random(in: 0.05...0.1), growth: 0.3,
                                  maxLife: 0.6, behindDeck: true))
    }

    // MARK: Derived drawing values

    func cannonOffset(_ L: CannonLayout) -> CGSize {
        let d = L.aimDirection, k = recoil * L.cannonRect.width * 0.1
        return CGSize(width: -d.dx * k, height: -d.dy * k)
    }
    var cannonKick: CGFloat { -recoil * 0.035 }   // nose lifts a touch as it fires

    func shakeOffset(_ L: CannonLayout) -> CGSize {
        let a = shake * (L.isCompact ? 5 : 8)
        return CGSize(width: sin(time * 91) * a, height: cos(time * 73) * a)
    }

    func ballPosition(_ L: CannonLayout) -> CGPoint {
        let a = L.muzzle, b = L.hitPoint, t = ballT
        let dist = hypot(b.x - a.x, b.y - a.y)
        return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t - dist * 0.22 * 4 * t * (1 - t))
    }
    func ballSize(_ L: CannonLayout) -> CGFloat {
        let start = L.cannonRect.width * 0.13, end = L.targetWidth * 0.28
        return start + (end - start) * ballT
    }

    static func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }
}
