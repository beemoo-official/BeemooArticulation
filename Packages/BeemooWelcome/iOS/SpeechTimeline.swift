import Foundation

/// Provider-neutral. Cue time is an offset in seconds from sample zero of the paired audio.
struct VisemeCue: Codable, Sendable {
    let time: Double
    let id: Int
}
struct SpeechLine: Codable, Sendable {
    let text: String
    let cues: [VisemeCue]
}
enum SpeechProblem: LocalizedError {
    case timing, silent, missingRig, voice, timeout
    var errorDescription: String? {
        switch self {
        case .timing: "Speech timing doesn't match the audio."
        case .silent: "No speech was generated. Try a sentence with words."
        case .missingRig: "Couldn't load Beemoo’s face controls. Check the model and Idle.json."
        case .voice: "An English voice is unavailable. Try the recorded greeting."
        case .timeout: "The system voice timed out. Try the recorded greeting."
        }
    }
}

/// The first eight values are a convex blend of complete mouth surfaces.
/// Unused weight is the resting smile. Both facial meshes share this vector.
struct MouthPose: Sendable {
    static let suffixes = ["Beam","Soft","Worry","Purse","Happy","Laugh","Ah","Oh","Flare","Relax"]
    var weights: [Float]
    var amount: Float
    init(_ open: Float, _ mood: Float, _ round: Float, _ flex: Float, _ amount: Float = 1) {
        let base = max(0, 1 - 2 * round)
        let middle = 1 - abs(2 * round - 1)
        let purse = max(0, 2 * round - 1)
        let close = 1 - open
        let soft = max(0, 1 - abs(2 * mood + 1))
        let ah = min(1, max(0, -2 * mood))
        let smile = max(0, 1 - max(mood, -2 * mood))
        weights = [
            close * max(mood, 0) * base,
            close * (soft * base + middle),
            close * max(0, -2 * mood - 1) * base,
            close * purse, open * smile * base,
            open * max(mood, 0) * base,
            open * (ah * base + middle), open * purse,
            max(0, flex), max(0, -flex)
        ]
        self.amount = amount
    }
    static let rest = MouthPose(0,0,0,0,0)
    // English viseme IDs. Preserve some smile at the corners of the open vowels.
    static func sound(_ id: Int) -> Self {
        switch id {
        case 1: Self(0.51,-0.13,0.06,0.09)
        case 2: Self(0.68,0.05,0.06,0.19)
        case 3: Self(0.76,0,0.947,0.12)
        case 4: Self(0.48,0.22,0.04,0.11)
        case 5, 13: Self(0.29,-0.18,0.71,-0.03)
        case 6: Self(0.29,0.51,0,0.17)
        case 7: Self(0.56,0,1,0.09)
        case 8: Self(0.96,0,1,0.18)
        case 10: Self(0.79,0,0.95,0.16)
        case 9, 11: Self(0.63,0.04,0.15,0.2)
        case 12: Self(0.37,-0.08,0.085,0.13)
        case 20: Self(0.24,-0.11,0.16,0.06)
        case 14: Self(0.29,0.08,0.08,0.07)
        case 15: Self(0.13,0.24,0,0.02)
        case 16: Self(0.22,0,0.76,-0.1)
        case 17: Self(0.21,0,0.14,0)
        case 18: Self(0.055,-0.17,0.04,-0.08)
        case 19: Self(0.18,0.05,0.12,0)
        case 21: Self(0,-0.17,0.09,-0.12)
        default: .rest
        }
    }
    func toward(_ next: Self, _ t: Float) -> Self {
        var result = self
        result.amount += (next.amount - amount) * t
        // Interpolate premultiplied poses so the fade to idle stays linear in weight.
        if result.amount > 0 {
            let mix = t * next.amount / result.amount
            for k in weights.indices { result.weights[k] += (next.weights[k] - weights[k]) * mix }
        }
        return result
    }
}

/// Integrate each sound's duration under a smooth window. This is coarticulation:
/// brief sounds influence the surrounding vowel without demanding a whole pose.
/// The curve is stateless, so seeking and playback at different frame rates agree.
struct SpeechTimeline: Sendable {
    private struct Segment: Sendable {
        let start, end: Double
        let id: Int
        let corners: SIMD4<Float>
        let opening, nostrils: Float
    }
    private var sounds = [Segment]()
    private var onset = 0.0, release = 0.0
    let duration: Double
    init(cues: [VisemeCue], duration: Double) throws {
        guard duration.isFinite, duration > 0, !cues.isEmpty else { throw SpeechProblem.timing }
        self.duration = duration
        var clean = [VisemeCue]()
        for c in cues {
            guard c.time.isFinite, (0...duration).contains(c.time), (0...21).contains(c.id),
                  c.time >= (clean.last?.time ?? 0) else { throw SpeechProblem.timing }
            if clean.last?.time == c.time { clean.removeLast() }
            clean.append(c)
        }
        func append(_ id: Int, _ start: Double, _ end: Double) {
            let w = MouthPose.sound(id).weights
            // Pair each open surface with its closed counterpart. This lets him
            // prepare "oo" with closed lips during the "m" in "moo".
            let beam = w[0]+w[5], soft = w[1]+w[2]+w[6], purse = w[3]+w[7]
            let shape = SIMD4<Float>(max(0,1-beam-soft-purse),beam,soft,purse)
            sounds.append(.init(start:start,end:end,id:id,corners:shape,
                                opening:w[4]+w[5]+w[6]+w[7],nostrils:w[8]-w[9]))
        }
        for i in clean.indices {
            let c = clean[i]
            let end = i + 1 == clean.count ? duration : clean[i + 1].time
            if end <= c.time || c.id == 0 { continue }
            // A diphthong is a moving vowel. Keep the provider's duration,
            // then give its two targets separate parts of that interval.
            switch c.id {
            case 9,10,11: // "how", "boy", "my"
                let split = c.time + (end-c.time) * (c.id == 9 ? 0.49 : 0.56)
                append(c.id == 10 ? 3 : 2,c.time,split)
                append(c.id == 9 ? 7 : 6,split,end)
            default: append(c.id,c.time,end)
            }
        }
        guard let first = sounds.first, let last = sounds.last else { throw SpeechProblem.silent }
        onset = first.start
        release = last.end
    }

    // Quintic smoothstep has zero speed and acceleration at either end.
    private func ramp(_ t: Double) -> Float {
        let x = min(1,max(0,t))
        return Float(x*x*x*(10 + x*(6*x - 15)))
    }
    // Ramp speed up and down over the first and last 30% of travel. Keeping
    // the middle velocity nearly constant prevents a fast jump in the center.
    private func travel(_ x: Double) -> Float {
        let edge = 0.30
        let d = min(1,max(0,x))
        let u = min(d,1-d)
        let p = u / edge
        let area = u < edge ? edge*p*p*p*(1 - p*0.5) : u-edge/2
        let amount = area/(1-edge)
        return Float(d <= 0.5 ? amount : 1-amount)
    }
    private func influence(_ s: Segment, _ t: Double, _ halfWidth: Double) -> Float {
        let scale = 0.5 / halfWidth
        return max(0, ramp(0.5 + (t-s.start)*scale) - ramp(0.5 + (t-s.end)*scale))
    }
    func pose(at t: Double) -> MouthPose {
        guard t.isFinite, t >= 0, t < duration, t >= onset-0.19, t <= release+0.19 else { return .rest }
        var lo = 0, hi = sounds.count
        while lo < hi {
            let mid = (lo+hi)/2
            if sounds[mid].end <= t-0.19 { lo = mid+1 } else { hi = mid }
        }

        var corners = SIMD4<Float>.zero
        var roundGoal: Float = 0, shortVowel: Float = 0
        var jaw: Float = 0, flex: Float = 0, seal: Float = 1
        // The mouth corners anticipate the vowel. The jaw follows and the
        // nostrils settle last. Silence contributes a relaxed closed smile.
        for s in sounds[lo...] {
            if s.start >= t+0.19 { break }
            // The wide resting smile used to dilute round vowels. Give an
            // audible OH or OO a smooth approach and a definite center.
            let span = s.end - s.start
            let isRound = s.id == 7 || s.id == 8
            var opening = s.opening
            var shape = s.corners
            if isRound {
                let rise = s.start + min(0.054,span*0.4)
                let fall = s.end - min(0.062,span*0.46)
                let focus = travel((t-rise+0.182)/0.182) * travel((fall+0.182-t)/0.182)
                let strength = s.id == 8 ? Float(1) : ramp((span-0.025)/0.077)
                let target = focus * strength
                roundGoal += (1-roundGoal) * target
                // Keep a light purse when a glide is too quick for a full pose.
                shape = SIMD4<Float>(0.28,0,0.52,0.20)
                if s.id == 8 {
                    // A brief OH can be shorter than the jaw's filter window.
                    // Open into it a little earlier, without delaying lip contact.
                    let center = s.start + 0.30*span - 0.019
                    let reach = travel(1 - abs(t-center)/0.115)
                    let extra = 0.66 * reach * ramp((0.144-span)/0.080)
                    shortVowel += (1-shortVowel)*extra
                    // Open OH narrows towards OO over the end of the syllable.
                    opening -= 0.29 * ramp((t - s.start - span*0.42)/max(0.135,span*0.56))
                }
            }
            corners += shape * influence(s,t+0.020,0.146)
            jaw += opening * influence(s,t+0.007,0.103)
            flex += s.nostrils * influence(s,t-0.006,0.155)
            if s.id == 21 {
                // Make actual contact even on a short bilabial. Leave the
                // corner shape free to anticipate the following vowel.
                let openAt = s.end - min(0.020,(s.end-s.start)*0.38)
                let closing = travel((t-s.start+0.120)/0.120)
                let opening = travel((t-openAt)/0.110)
                seal *= 1 - closing * (1-opening)
            }
        }
        let missing = max(0,1-corners.sum())
        corners += SIMD4<Float>(0.88,0,0.12,0)*missing
        corners *= 1-roundGoal
        corners[3] += roundGoal
        let aperture = min(1,jaw + shortVowel*(1-jaw))*seal
        var result = MouthPose.rest
        for k in 0...3 { result.weights[k+4] = corners[k]*aperture }
        result.weights[0] = corners[1]*(1-aperture)
        result.weights[1] = corners[2]*(1-aperture)
        result.weights[3] = corners[3]*(1-aperture)
        result.weights[8] = max(0,flex)
        result.weights[9] = max(0,-flex)
        // Keep control through inter-word pauses so the idle smile can't
        // open the jaw for one frame between speech sounds.
        result.amount = ramp((t-onset+0.168)/0.168) * ramp((release+0.174-t)/0.174)
        return result
    }
}

struct IdleTrack: Decodable, Sendable {
    let armTargets: ArmTargets
    let names: [String]
    let frames: [[Float]]
    let fps: Double
    func validate() throws {
        try armTargets.validate()
        guard fps == 24, names.count == 57, Set(names).count == names.count, frames.count == 289,
              frames.first == frames.last, frames.allSatisfy({ $0.count == names.count }),
              speechIndices.count == 20 else { throw SpeechProblem.missingRig }
    }
    var speechIndices: [(Int,Int)] {
        var indices = [(Int,Int)]()
        for (k,suffix) in MouthPose.suffixes.enumerated() {
            for prefix in ["Cheek", k < 8 ? "Mouth" : "Nose"] {
                if let i = names.firstIndex(of: prefix + suffix) { indices.append((i,k)) }
            }
        }
        return indices
    }
    func sample(seconds: Double, mouth: MouthPose, indices: [(Int,Int)]) -> [Float] {
        let f = (max(0,seconds) * fps).truncatingRemainder(dividingBy: Double(frames.count-1))
        let i = Int(f), t = Float(f - Double(i))
        var v = frames[i]
        for j in v.indices { v[j] += (frames[i+1][j] - v[j]) * t }
        for (j,k) in indices { v[j] += (mouth.weights[k] - v[j]) * mouth.amount }
        return v
    }
}
