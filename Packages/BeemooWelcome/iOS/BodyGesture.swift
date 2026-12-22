import Foundation
import simd

/// Local rotations added to the planted idle, in the same order as joints.
/// The pelvis, knees and hooves retain the original weight transfer.
struct BodyGesture: Sendable {
    static let joints = ["Spine","Neck",
        "Shoulder_L","UpperArm_L","Forearm_L","Hand_L",
        "Shoulder_R","UpperArm_R","Forearm_R","Hand_R",
        "WingBase_L","UpperWing_L","LowerWing_L",
        "WingBase_R","UpperWing_R","LowerWing_R","Tail","TailBend","Underarm_L","Underarm_R"]
    // Armature-space bind rotations from the source rig. Convert the artist's
    // forward, upward and lateral angles to each bone's local coordinate axes.
    private static let bind: [simd_quatf] = [
        .init(ix:0.707106769, iy:0, iz:0, r:0.707106769), // Spine
        .init(ix:0.707106769, iy:0, iz:0, r:0.707106769), // Neck
        .init(ix:0, iy:0, iz:-0.707106769, r:0.707106769), // Shoulder_L
        .init(ix:-0.481255889, iy:0, iz:-0.53138715, r:0.697151661), // UpperArm_L
        .init(ix:-0.514369905, iy:0, iz:-0.532106519, r:0.672522306), // Forearm_L
        .init(ix:-0.621493042, iy:0, iz:-0.396469742, r:0.675690889), // Hand_L
        .init(ix:0, iy:0, iz:0.707106769, r:0.707106769), // Shoulder_R
        .init(ix:-0.481255889, iy:0, iz:0.53138715, r:0.697151661), // UpperArm_R
        .init(ix:-0.514369905, iy:0, iz:0.532106519, r:0.672522306), // Forearm_R
        .init(ix:-0.621493042, iy:0, iz:0.396469742, r:0.675690889), // Hand_R
        .init(ix:0, iy:0, iz:-0.353668153, r:0.935370982), // WingBase_L
        .init(ix:0.106690675, iy:0, iz:-0.444922954, r:0.889191031), // UpperWing_L
        .init(ix:-0.111727603, iy:0, iz:-0.444045544, r:0.889010966), // LowerWing_L
        .init(ix:0, iy:0, iz:0.353668153, r:0.935370982), // WingBase_R
        .init(ix:0.106690675, iy:0, iz:0.444922954, r:0.889191031), // UpperWing_R
        .init(ix:-0.111727603, iy:0, iz:0.444045544, r:0.889010966), // LowerWing_R
        .init(ix:-0.177135289, iy:0, iz:-0.418236196, r:0.890899301), // Tail
        .init(ix:-0.223550439, iy:0, iz:-0.532576084, r:0.816325903), // TailBend
        .init(ix:0.653700888, iy:0, iz:-0.384530157, r:0.651775837), // Underarm_L
        .init(ix:0.653700829, iy:0, iz:0.384530336, r:0.651775837), // Underarm_R
    ]
    private(set) var rotations = [simd_quatf](repeating:simd_quatf(ix:0,iy:0,iz:0,r:1),count:joints.count)
    static let rest = Self()

    func mixed(_ other: Self, _ t: Float) -> Self {
        var v = self
        for i in rotations.indices { v.rotations[i] = simd_slerp(rotations[i],other.rotations[i],t) }
        return v
    }
    var values: [Float] {
        rotations.flatMap { [$0.imag.x,$0.imag.y,$0.imag.z,$0.real] }
    }

    enum Style { case explain, offer, celebrate }
    struct Cue: Sendable {
        let time: Double
        let style: Style
        let side, gain: Float
    }
    private mutating func rotate(_ i: Int, _ x: Float, _ y: Float, _ z: Float, twist: Float = 0) {
        let d = Float.pi/180
        let qx = simd_quatf(angle:x*d,axis:[1,0,0])
        let qy = simd_quatf(angle:y*d,axis:[0,1,0])
        let qz = simd_quatf(angle:z*d,axis:[0,0,1])
        let local = simd_quatf(angle:twist*d,axis:[0,1,0])
        let base = Self.bind[i]
        rotations[i] = (base.inverse * (qz*qy*qx) * base * local).normalized
    }

    static func sample(_ cue: Cue, at seconds: Double) -> Self {
        var result = Self.rest
        let t = seconds-cue.time, side = cue.side, gain = cue.gain
        let offer = cue.style == .offer, excited = cue.style == .celebrate
        let hold: Double = offer ? 0.16 : excited ? 0.075 : 0.022
        let span: Double = offer ? 0.50 : excited ? 0.43 : 0.39
        func ease(_ x: Double) -> Float {
            let u = Float(max(0,min(1,x)))
            return u*u*u*(10+u*(6*u-15))
        }
        func lift(_ delay: Double, _ advance: Double = 0) -> Float {
            let u = t-delay
            return ease((u+span+advance)/span)*ease((hold+0.53-u)/0.53)
        }
        let weight = gain*lift(-0.075,0.03)
        let twist = -side*weight*(offer ? 2.4 : 4.2)
        let shift = -side*weight*(offer ? 1.05 : 2.0)
        let forward = weight*(offer ? 3.45 : excited ? -1.7 : 1.65)
        result.rotate(0,forward,shift,twist)
        // Counterturn so the character keeps looking at the listener.
        result.rotate(1,-0.65*forward,-0.66*shift,-0.73*twist)
        for (index,s) in [Float(1),Float(-1)].enumerated() {
            let lead = side == s
            let delay: Double = lead ? 0 : 0.081
            let amount = gain * (lead ? 1 : offer ? 0.69 : excited ? 0.37 : 0.14)
            let shoulder = amount*lift(delay-0.094)
            let upper = amount*lift(delay-0.047)
            let elbow = amount*lift(delay+0.009)
            let wrist = amount*lift(delay+0.061)
            let j = 2+4*index
            result.rotate(j,0,-s*7.4*shoulder,-s*3.2*shoulder)
            let reach: Float = offer ? 18 : excited ? 13 : 15
            let spread: Float = excited ? 17 : offer ? 13 : 8
            result.rotate(j+1,-reach*upper,-s*spread*upper,-s*5*upper)
            let bend: Float = offer ? 24 : excited ? 21 : 23
            let outward: Float = excited ? 31 : offer ? 22 : 7
            result.rotate(j+2,-bend*elbow,-s*outward*elbow,s*(excited ? 5 : -1)*elbow)
            result.rotate(j+3,-4*wrist,-s*(excited ? 10 : 6)*wrist,s*8*wrist,
                          twist:-s*(offer ? 43 : excited ? 38 : 21)*wrist)
            // Rotate the underarm support with the upper arm so the crease
            // travels with the shoulder instead of stretching across the chest.
            result.rotate(18+index,-(excited ? 14 : 11)*upper,-s*(excited ? 10 : 7)*upper,0)
            if excited {
                let k = 10+3*index
                func stroke(_ offset: Double) -> Float {
                    let u = t+0.25-offset
                    return gain*ease(u/0.15)*ease((0.56-u)/0.21)*Float(sin(2*Double.pi*3.65*u))
                }
                let wave = stroke(0.014*Double(index))
                result.rotate(k,0,0,s*6.2*wave)
                result.rotate(k+1,0,-s*3.4*wave,0)
                result.rotate(k+2,0,-s*2.6*stroke(0.052),0)
            }
        }
        let swish = gain*(excited ? 6.5 : offer ? 4.5 : 3.0)
        result.rotate(16,0,0,-swish*lift(0.035))
        result.rotate(17,0,0,-0.65*swish*lift(0.10))
        return result
    }
}
