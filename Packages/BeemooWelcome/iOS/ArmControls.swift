import Foundation
import simd

/// Sides are Beemoo's own. A held pose takes priority over automatic speech.
enum ArmSide: String, CaseIterable, Sendable { case both = "Both arms", left = "Left arm", right = "Right arm" }
enum ArmHeight: String, CaseIterable, Sendable {
    case automatic = "Auto", down = "Down", shoulder = "Shoulder", full = "Full up"

    fileprivate var weights: SIMD3<Float> {
        switch self {
        case .automatic: .zero
        case .down: [1,0,0]
        case .shoulder: [0,1,0]
        case .full: [0,0,1]
        }
    }
}

/// Seconds from audio sample zero. Each cue starts a move and holds its target.
struct ArmCue: Sendable {
    let at: Double
    let arms: ArmSide
    let height: ArmHeight
    let duration: Double
    init(at: Double, arms: ArmSide = .both, height: ArmHeight, duration: Double = 0.52) {
        self.at = at
        self.arms = arms
        self.height = height
        self.duration = duration
    }
}

struct ArmWeights: Sendable, Equatable {
    var left = SIMD3<Float>.zero
    var right = SIMD3<Float>.zero
    static let automatic = Self()

    func scaled(_ scale: Float) -> Self { Self(left:left*scale,right:right*scale) }
    func over(_ other: Self) -> Self {
        Self(left:left + max(0,1-left.sum())*other.left, right:right + max(0,1-right.sum())*other.right)
    }
}

struct ArmControls: Sendable {
    private struct Move: Sendable {
        var from = SIMD3<Float>.zero
        var to = SIMD3<Float>.zero
        var start = 0.0, duration = 0.0

        func sample(_ time: Double) -> SIMD3<Float> {
            if duration <= 0 || time >= start+duration { return to }
            let x = Float(max(0,(time-start)/duration))
            let ease = x*x*x*(10+x*(6*x-15))
            return from+(to-from)*min(1,ease)
        }
        mutating func begin(_ cue: ArmCue) {
            from = sample(cue.at)
            to = cue.height.weights
            start = cue.at
            duration = cue.duration.isFinite ? max(0,cue.duration) : 0.52
        }
    }
    private var left = Move(), right = Move()
    mutating func set(_ cue: ArmCue) {
        guard cue.at.isFinite else { return }
        if cue.arms != .right { left.begin(cue) }
        if cue.arms != .left { right.begin(cue) }
    }
    func sample(_ time: Double) -> ArmWeights {
        .init(left:left.sample(time),right:right.sample(time))
    }
}

/// Each change stores the interpolated starting pose for seamless mid-raise
/// retargeting. A paused or replayed recording always returns the same pose.
struct ArmSchedule: Sendable {
    private var keys = [(Double,ArmControls)]()
    init(_ cues: [ArmCue] = []) {
        var current = ArmControls()
        for cue in cues.filter({ $0.at.isFinite && $0.at >= 0 }).sorted(by:{ $0.at < $1.at }) {
            current.set(cue)
            keys.append((cue.at,current))
        }
    }
    func sample(_ t: Double) -> ArmWeights {
        keys.last(where:{ $0.0 <= t })?.1.sample(t) ?? .automatic
    }
}

/// Parent-local rotation (xyzw) and translation (metres) for two calibrated
/// heights. Moving the shoulder and underarm together preserves the crease.
struct ArmTargets: Decodable, Sendable {
    let shoulder, full: [String:[Float]]
    func validate() throws {
        for side in ["L","R"] {
            for part in ["Shoulder","UpperArm","Forearm","Hand","Underarm"] {
                let key = part+"_"+side
                guard shoulder[key]?.count == 7, full[key]?.count == 7 else { throw SpeechProblem.missingRig }
            }
        }
    }

    func apply(_ weights: ArmWeights, name: String, idle: simd_quatf, to joint: inout SkeletonTrack.Joint) {
        guard let a = shoulder[name], let b = full[name] else { return }
        let w = name.hasSuffix("_L") ? weights.left : weights.right
        let raised = min(1,w.y+w.z)
        // Down suppresses the automatic gesture on just the selected arm.
        if w.x > 0 { joint.rotation = simd_slerp(joint.rotation,idle,min(1,w.x/max(0.00001,1-raised))) }
        guard raised > 0 else { return }
        let t = min(1,w.z/raised)
        let qa = simd_quatf(ix:a[0],iy:a[1],iz:a[2],r:a[3])
        let qb = simd_quatf(ix:b[0],iy:b[1],iz:b[2],r:b[3])
        joint.rotation = simd_slerp(joint.rotation,simd_slerp(qa,qb,t),raised).normalized
        let p = SIMD3(a[4],a[5],a[6]), q = SIMD3(b[4],b[5],b[6])
        joint.translation += (p+t*(q-p)-joint.translation)*raised
    }
}
