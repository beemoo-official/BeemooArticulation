import Foundation
import simd

/// Map one continuous blink per eye onto the six successive lid surfaces.
/// The lash edge must be at the same phase as the lid.
struct ExpressionRig: Sendable {
    private struct Eye: Sendable {
        let up, down, left, right, lift, relax: Int
        let lids, edges: [Int]
    }
    private let eyes: [Eye]
    init(names: [String]) throws {
        func idx(_ name: String) throws -> Int {
            guard let i = names.firstIndex(of:name) else { throw SpeechProblem.missingRig }
            return i
        }
        eyes = try ["L","R"].map { side in
            try Eye(up:idx("LookUp_"+side),down:idx("LookDown_"+side),
                    left:idx("LookLeft_"+side),right:idx("LookRight_"+side),
                    lift:idx("BrowLift_"+side),relax:idx("BrowRelax_"+side),
                    lids:(1...6).map { try idx("Lids_\(side)_\($0)") },
                    edges:(1...6).map { try idx("LidEdge_\(side)_\($0)") })
        }
    }
    func apply(_ expression: ExpressionPose, to v: inout [Float]) {
        let mix = expression.amount
        guard mix > 0 else { return }
        for (i,e) in eyes.enumerated() {
            func pair(_ plus: Int, _ minus: Int, _ goal: Float) {
                v[plus] += mix*(max(0,goal)-v[plus])
                v[minus] += mix*(max(0,-goal)-v[minus])
            }
            pair(e.up,e.down,expression.gaze.y)
            pair(e.right,e.left,expression.gaze.x)
            pair(e.lift,e.relax,expression.brow[i])
            let idle = e.lids.indices.reduce(Float(0)) { $0 + Float($1+1)*v[e.lids[$1]] }
            let stage = idle + mix * (6*expression.blink[i]-idle)
            for j in e.lids.indices {
                let target = max(0,1-abs(stage-Float(j+1)))
                let value = v[e.lids[j]] + min(1,4*mix)*(target-v[e.lids[j]])
                v[e.lids[j]] = value
                v[e.edges[j]] = value
            }
        }
    }
}

/// Parent-local xyzw rotation and xyz translation, exported from the rig's
/// 24 fps USD animation. One writer owns the joints, including the idle.
struct SkeletonTrack: Decodable, Sendable {
    struct Joint: Sendable {
        var translation: SIMD3<Float>
        var rotation: simd_quatf
    }
    let names: [String]
    let frames: [[Float]]
    func bindings() throws -> [Int] {
        guard frames.count == 289, frames.first == frames.last, names.count == 36,
              Set(names).count == names.count, frames.allSatisfy({ $0.count == names.count*7 }) else {
            throw SpeechProblem.missingRig
        }
        return try (ExpressionPose.joints + BodyGesture.joints).map {
            guard let index = names.firstIndex(of:$0) else { throw SpeechProblem.missingRig }
            return index
        }
    }
    func sample(seconds: Double, expression: ExpressionPose, bindings: [Int], arms: ArmWeights = .automatic, targets: ArmTargets? = nil) -> [Joint] {
        let frame = (max(0,seconds)*24).truncatingRemainder(dividingBy:288)
        let i = Int(frame), t = Float(frame-Double(i))
        let a = frames[i], b = frames[i+1]
        var joints = names.indices.map { k -> Joint in
            let j = 7*k
            let p = SIMD3(a[j+4],a[j+5],a[j+6]), q = SIMD3(b[j+4],b[j+5],b[j+6])
            let r = simd_quatf(ix:a[j],iy:a[j+1],iz:a[j+2],r:a[j+3])
            let s = simd_quatf(ix:b[j],iy:b[j+1],iz:b[j+2],r:b[j+3])
            return Joint(translation:p+t*(q-p),rotation:simd_slerp(r,s,t))
        }
        let idle = joints
        if expression.amount > 0 {
            for (n,k) in bindings.prefix(expression.turns.count).enumerated() {
                let blend = expression.amount * (n == 0 ? 0.88 : 0.82)
                joints[k].rotation = simd_slerp(joints[k].rotation, expression.turns[n],blend)
            }
            for (n,k) in bindings.dropFirst(expression.turns.count).enumerated() {
                let change = simd_slerp(simd_quatf(ix:0,iy:0,iz:0,r:1),expression.body.rotations[n],expression.amount)
                joints[k].rotation = (joints[k].rotation * change).normalized
            }
        }
        if arms != .automatic, let targets {
            for k in bindings.dropFirst(expression.turns.count) {
                targets.apply(arms,name:names[k],idle:idle[k].rotation,to:&joints[k])
            }
        }
        return joints
    }
}
