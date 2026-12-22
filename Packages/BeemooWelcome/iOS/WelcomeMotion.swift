import Foundation
import simd

/// A single clock drives the entrance, facial motion and greeting.
/// Each row stores local xyzw + xyz per joint, then the face and shadow.
struct WelcomeMotion: Decodable, Sendable {
    enum Phase { case flying, hovering, waving, settling, idle }
    let fps: Double
    let names, shapes: [String]
    let transcript: String
    let frames: [[Float]]
    var duration: Double { Double(frames.count-1) / fps }
    static let voiceLead = 1.62
    static let hoverStart = 69.0 / 48

    struct Sample {
        var joints: [SkeletonTrack.Joint]
        var face: [Float]
        var shadow: SIMD2<Float>
    }

    /// Fraction of the unused horizontal space to place left of a fallback frame.
    /// Frames through 11 are cropped at the right edge. Once the whole character
    /// is visible, ease the frame to the centre as Beemoo slows into a hover.
    static func frameAlignment(_ frame: Int) -> CGFloat {
        let t = min(1, max(0, CGFloat(frame - 11) / 12))
        return 1 - 0.5 * t * t * (3 - 2 * t)
    }

    static func phase(at t: Double) -> Phase {
        switch t {
        case ..<hoverStart: .flying
        case ..<voiceLead: .hovering
        case ..<3.29: .waving
        case ..<WelcomePlayback.duration: .settling
        default: .idle
        }
    }

    func validate(idle: IdleTrack, skeleton: SkeletonTrack) throws {
        let length = names.count*7 + shapes.count + 2
        guard fps == 48, frames.count == 217, names == skeleton.names, names.first == "Root",
              shapes == idle.names, frames.allSatisfy({ $0.count == length && $0.allSatisfy(\.isFinite) })
        else { throw SpeechProblem.missingRig }
    }

    func sample(at seconds: Double, widthRatio: Float = 1, reduced: Bool = false) -> Sample {
        let cursor = min(max(seconds,0),duration)*fps
        let i = min(Int(cursor),frames.count-2)
        let a = frames[i], b = frames[i+1], t = Float(cursor-Double(i))
        func value(_ k: Int) -> Float { a[k] + t*(b[k]-a[k]) }
        let base = frames[frames.count-1]
        let jointEnd = names.count*7
        let shadowIndex = jointEnd+shapes.count
        let shadow: SIMD2<Float> = reduced ? .zero : [value(shadowIndex),value(shadowIndex+1)]
        var joints = names.indices.map { j -> SkeletonTrack.Joint in
            let k = j*7
            func quat(_ v: [Float]) -> simd_quatf {
                simd_quatf(ix:v[k],iy:v[k+1],iz:v[k+2],r:v[k+3]).normalized
            }
            if reduced {
                return .init(translation:[base[k+4],base[k+5],base[k+6]],rotation:quat(base))
            }
            return .init(translation:[value(k+4),value(k+5),value(k+6)],
                         rotation:simd_slerp(quat(a),quat(b),t).normalized)
        }
        // Keep the same visible sliver at the right edge on iPad, then extend
        // the flight across the extra space without moving the hover position.
        let ratio = max(1, widthRatio)
        let u = min(1, max(0, shadow.x / 0.69))
        let extra = (ratio - 1) * 0.64 * u * u * (3 - 2 * u)
        joints[0].translation.x += extra
        let projectedShadow = SIMD2<Float>((shadow.x + extra) / ratio, shadow.y)
        let face = shapes.indices.map { j -> Float in
            let name = shapes[j]
            if reduced && !name.hasPrefix("Mouth") && !name.hasPrefix("Cheek") && !name.hasPrefix("Nose") {
                return base[jointEnd+j]
            }
            return value(jointEnd+j)
        }
        return .init(joints:joints,face:face,shadow:projectedShadow)
    }
}

/// Frame selection is based on elapsed time even on displays without a 24 Hz mode.
enum WelcomePlayback {
    static let duration = 4.5
    static let fps = 24.0
    static let firstVisibleFrame = 2
    static let firstVisibleTime = Double(firstVisibleFrame) / fps
    static let idleCount = 288

    enum Frame: Hashable, Sendable {
        case greeting(Int)
        case flight(Int)
        case idle(Int)

        // The short flight shares the welcome approach. After the blink, frame
        // 220 of the idle loop matches the height and wing stroke of frame 40.
        func advanced(by step: Int) -> Frame {
            switch self {
            case .greeting(let i):
                let end = Int(duration * fps)
                return i + step < end ? .greeting(i + step) : .idle((i + step - end) % idleCount)
            case .flight(let i):
                let next = i + step
                return next < 40 ? .flight(next) : .idle((220 + next - 40) % idleCount)
            case .idle(let i):
                return .idle((i + step) % idleCount)
            }
        }

        var window: [Frame] {
            (0..<4).map { advanced(by: $0) }
        }

        var index: Int {
            switch self {
            case .greeting(let index), .flight(let index), .idle(let index): index
            }
        }
        var directory: String {
            switch self {
            case .greeting, .flight: "WelcomeFrames"
            case .idle: "IdleFrames"
            }
        }

        // Keep the same scale across the cut. Idle images have their empty
        // margins removed, while the fly-in needs the whole right edge.
        func hoverRect(in size: CGSize, flyIn: Bool) -> CGRect {
            let width, height, alignment: CGFloat
            switch self {
            case .idle:
                (width, height, alignment) = (510, 760, 0.5)
            case .flight, .greeting:
                (width, height, alignment) = (946, 880, WelcomeMotion.frameAlignment(index))
            }
            let scale = flyIn ? min(size.width / 946, size.height / 880)
                              : min(size.width / 510, size.height / 760)
            return CGRect(x: (size.width - width * scale) * alignment,
                          y: (size.height - height * scale) / 2,
                          width: width * scale, height: height * scale)
        }
    }

    static func entrance(at t: Double, reduced: Bool) -> Frame {
        if reduced { return .idle(0) }
        return .greeting(min(Int(duration * fps) - 1, Int(max(firstVisibleTime, t) * fps)))
    }

    static func idleIndex(at elapsed: Double) -> Int {
        Int(max(0, elapsed) * fps) % idleCount
    }
}
