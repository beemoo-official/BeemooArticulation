import Foundation
import simd

/// Absolute targets in the local joint spaces shared by the USDZ and GLB.
/// The upper face, head and antennae never drive a mouth or snout channel.
struct ExpressionPose: Sendable {
    static let joints = ["HeadPivot","Antenna_L","AntennaEnd_L","Antenna_R","AntennaEnd_R"]
    // Bind quaternions, in xyzw order, from Beemoo's rest armature.
    static let bind = [
        simd_quatf(ix:0, iy:0, iz:0, r:1),
        simd_quatf(ix:0.05752039, iy:-0.12985367, iz:-0.12985365, r:0.98130906),
        simd_quatf(ix:-0.1422559, iy:-0.3569317, iz:-0.28184083, r:0.8791637),
        simd_quatf(ix:0.05752038, iy:0.12985367, iz:0.12985365, r:0.98130906),
        simd_quatf(ix:-0.13435835, iy:0.34472552, iz:0.27296075, r:0.8880341)
    ]
    var amount: Float = 0
    var gaze = SIMD2<Float>.zero
    var brow = SIMD2<Float>.zero
    var blink = SIMD2<Float>.zero
    var turns = bind
    var body = BodyGesture.rest
    static let rest = Self()

    func scaled(_ value: Float) -> Self {
        var copy = self
        copy.amount *= value
        return copy
    }

    func mixed(_ other: Self, _ fraction: Float) -> Self {
        var result = self
        result.body = body.mixed(other.body,fraction)
        result.amount += (other.amount - amount) * fraction
        result.gaze += (other.gaze - gaze) * fraction
        result.brow += (other.brow - brow) * fraction
        result.blink += (other.blink - blink) * fraction
        for i in turns.indices { result.turns[i] = simd_slerp(turns[i],other.turns[i],fraction) }
        return result
    }

    // Compact transport to the local WebGL preview. Same order as joints above.
    var values: [Float] {
        var row = [amount,gaze.x,gaze.y,brow.x,brow.y,blink.x,blink.y]
        for q in turns { row += [q.imag.x,q.imag.y,q.imag.z,q.real] }
        return row
    }
}

/// Plan once per recording. Sampling is deterministic even on a seek or replay.
/// No phrase library is required. Empty transcripts still get accents from timing.
struct ExpressionTimeline: Sendable {
    private enum Kind { case lift, beat, statement, question, exclamation, blink }
    private struct Accent {
        let time: Double
        let kind: Kind
        let side, gain: Float
    }
    private struct Phone {
        let start, end: Double
        let id: Int
        var center: Double { (start+end)*0.5 }
        var score: Double { min(0.27,end-start) * ((1...11).contains(id) ? 1 : 0.22) }
    }
    private struct Boundary {
        let weight: Int
        var kind: Kind
        let strong: Bool
    }
    private struct Motion {
        var pitch: Float = 0, roll: Float = 0, yaw: Float = 0, perk: Float = 0
        var gaze = SIMD2<Float>.zero, brow = SIMD2<Float>(repeating:0.075), blink = SIMD2<Float>.zero
    }
    private let frames: [ExpressionPose]
    private static let rate = 120.0

    // Character counts give a rough location only. Snap to an actual pause or
    // sound boundary, keeping a small comma from stealing a sentence break.
    private static func boundaries(_ text: String) -> [Boundary] {
        let letters = Array(text)
        var result = [Boundary](), count = 0
        for (i,c) in letters.enumerated() {
            if c.isNumber || c.isLetter { count += 1; continue }
            guard count > 0, ".!?…,;:\n".contains(c) else { continue }
            if ".,:".contains(c), i > 0, i+1 < letters.count, letters[i-1].isNumber && letters[i+1].isNumber { continue }
            let kind: Kind = c == "?" ? .question : c == "!" ? .exclamation : .statement
            if result.last?.weight == count {
                if kind == .question || (kind == .exclamation && result.last?.kind != .question) {
                    result[result.count-1].kind = kind
                }
                continue
            }
            result.append(.init(weight:count,kind:kind,strong:".?!…\n".contains(c)))
        }
        if result.last?.weight != count { result.append(.init(weight:max(1,count),kind:.statement,strong:true)) }
        return result
    }

    private static func plan(_ phones: [Phone], _ text: String) -> [Accent] {
        let marks = boundaries(text)
        let first = phones[0].start, last = phones.last!.end
        var elapsed = 0.0
        let ends = phones.map { p in elapsed += p.end-p.start; return elapsed }
        var breaks = [Int:Kind]()
        var previous = -1
        // Match strong punctuation first. Phrases without punctuation still
        // get a fresh beat at a breath or a sustained vowel.
        for mark in marks.dropLast() where mark.strong {
            let fraction = Double(mark.weight)/Double(marks.last!.weight)
            var score = Double.infinity, best: Int?
            for i in phones.indices.dropLast() where i > previous {
                let gap = phones[i+1].start-phones[i].end
                let distance = abs(ends[i] - elapsed*fraction)
                let cost = distance - 2.5 * min(0.30,gap)
                if cost < score && distance < max(0.48,elapsed*0.18) { score = cost; best = i }
            }
            if let i = best { previous = i; breaks[i] = mark.kind }
        }
        breaks[phones.count-1] = marks.last!.kind
        for i in phones.indices.dropLast() where phones[i+1].start - phones[i].end > 0.145 {
            if breaks[i] == nil { breaks[i] = .statement }
        }
        var accents = [Accent](), pauses = [Double]()
        var start = 0, side: Float = 1
        var lastBeat = -Double.infinity
        for end in breaks.keys.sorted() {
            let phrase = phones[start...end], a = phones[start].start, b = phones[end].end
            let kind = breaks[end]!
            let final = phrase.last(where:{ (1...11).contains($0.id) }) ?? phones[end]
            let peak = max(a+0.035,min(b-0.025,final.center+0.028))
            let length = b-a
            let weight = Float(min(1,0.52 + length*0.88))
            if length > 0.70 && a-lastBeat > 0.23 {
                let opening = phrase.first { $0.score >= 0.085 && $0.center < b-0.46 }
                let rise = min(a+0.26,opening?.center ?? a+0.12)
                accents.append(.init(time:rise,kind:.lift,side:side,gain:kind == .question ? 0.64 : 1))
                lastBeat = rise
            }
            // Leave room for the ending. Only one nod per stressed group.
            let candidates = phrase.filter { $0.center < peak-0.54 && $0.center > a+0.3 && $0.score > 0.072 }
            var chosen = [Double]()
            for p in candidates.sorted(by:{ $0.score > $1.score }) {
                if p.center-lastBeat < 0.60 || chosen.contains(where:{ abs($0-p.center) < 0.87 }) { continue }
                chosen.append(p.center)
            }
            for (n,t) in chosen.sorted().enumerated() {
                accents.append(.init(time:t,kind:.beat,side:n%2 == 0 ? -side : side,gain:0.84))
            }
            if peak-lastBeat > 0.30 || end == phones.count-1 {
                accents.append(.init(time:peak,kind:kind,side:side,gain:weight))
                lastBeat = peak
            }
            if end < phones.count-1 {
                let next = phones[end+1].start
                if next-b > 0.075 { pauses.append((b+next)*0.5) }
            }
            side = -side
            start = end+1
        }
        // Close during a breath when possible. Long uninterrupted delivery
        // also needs a blink, but keep the eyes open through a final question.
        var previousBlink = first-0.80
        while previousBlink + 2.02 < last-0.42 {
            let t = pauses.first { $0 >= previousBlink+2.02 && $0 < previousBlink+4.08 }
                ?? (previousBlink+3.48)
            guard t < last-0.42 else { break }
            accents.append(.init(time:t,kind:.blink,side:1,gain:1))
            previousBlink = t
        }
        return accents.sorted { $0.time < $1.time }
    }

    // Give the major phrase endings first choice of the arms. Reserve time
    // for lowering a hand before starting the next phrase. Short answers can
    // stay still, and a long sentence need not gesture at every stressed sound.
    private static func gestures(_ events: [Accent], start: Double, end: Double) -> [BodyGesture.Cue] {
        var chosen = [Accent]()
        for e in events where e.kind == .question || e.kind == .exclamation {
            if let old = chosen.last, e.time-old.time < 1.39 {
                if e.kind == .question || old.kind != .question { chosen[chosen.count-1] = e }
            } else { chosen.append(e) }
        }
        if end-start > 0.75 {
            for e in events where e.kind == .beat || e.kind == .statement {
                if e.time-start < 0.47 || chosen.contains(where:{abs($0.time-e.time)<1.88}) { continue }
                chosen.append(e)
            }
        }
        return chosen.sorted { $0.time < $1.time }.enumerated().map { i,e in
            let style: BodyGesture.Style = e.kind == .question ? .offer : e.kind == .exclamation ? .celebrate : .explain
            let scale: Float = style == .explain ? 0.83 : 1
            return .init(time:e.time,style:style,side:i%2 == 0 ? 1 : -1,gain:scale*e.gain)
        }
    }

    private static func ease(_ x: Double) -> Float {
        let u = Float(max(0,min(1,x)))
        return u*u*(3-2*u)
    }
    private static func act(_ event: Accent, _ time: Double, _ m: inout Motion) {
        let t = time-event.time, s = event.side, g = event.gain
        func sweep(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Float {
            g * ease((t-a)/(b-a)) * ease((d-t)/(d-c))
        }
        var lift: Float = 0, asym: Float = 0
        switch event.kind {
        case .lift:
            let up = sweep(-0.29,-0.025,0.025,0.36)
            m.pitch -= 3.7*up
            m.roll += s*2.3*up
            m.yaw += s*2.4*sweep(-0.28,0.015,0.09,0.49)
            lift = 0.59*sweep(-0.27,-0.07,0.02,0.32)
            m.perk += 0.69*up
        case .beat, .statement:
            let nod = sweep(-0.20,0.055,0.073,0.40)
            let pre = sweep(-0.42,-0.21,-0.18,0.04)
            m.pitch += (event.kind == .statement ? 3.8 : 2.7)*nod - 1.7*pre
            m.roll += s*1.85*sweep(-0.38,0.025,0.09,0.46)
            m.yaw -= s*2.1*nod
            lift = 0.27*pre - 0.13*nod
            asym = 0.12*s*pre
            m.perk += 0.29*pre - 0.21*nod
        case .exclamation:
            let jump = sweep(-0.36,-0.09,-0.02,0.25)
            let land = sweep(-0.075,0.16,0.175,0.46)
            m.pitch += 2.8*land - 4.2*jump
            m.roll -= s*3.3*sweep(-0.42,-0.005,0.05,0.41)
            m.yaw -= s*2.5*jump
            lift = 0.76*sweep(-0.37,-0.12,0.03,0.29)
            m.perk += 0.95*jump-0.25*land
        case .question:
            let tilt = sweep(-0.57,-0.025,0.25,0.74)
            let up = sweep(-0.34,0.045,0.25,0.66)
            m.pitch += 2.05*sweep(-0.64,-0.36,-0.32,-0.06)-3.1*up
            m.roll += s*7.4*tilt
            m.yaw -= s*3.2*tilt
            lift = 0.56*sweep(-0.44,-0.045,0.23,0.63)
            asym = 0.27*s*tilt
            m.perk += 0.86*tilt
        case .blink:
            m.blink.x = sweep(-0.115,-0.012,0.018,0.185)
            m.blink.y = sweep(-0.108,-0.005,0.025,0.192)
            m.pitch += 1.55*sweep(-0.205,0.008,0.03,0.26)
            m.gaze.y -= 0.26*sweep(-0.16,-0.035,0.015,0.20)
        }
        m.brow += SIMD2(lift+asym,lift-asym)
        if event.kind != .blink { m.gaze.x += s*0.12*sweep(-0.36,-0.27,-0.19,0.015) }
    }
    private static func turn(_ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
        let d = Float.pi / 180
        return simd_quatf(angle:z*d,axis:[0,0,1]) * simd_quatf(angle:y*d,axis:[0,1,0]) * simd_quatf(angle:x*d,axis:[1,0,0])
    }
    init(text: String, cues: [VisemeCue], duration: Double) throws {
        guard duration.isFinite, duration > 0, duration <= 600 else { throw SpeechProblem.timing }
        var phones = [Phone]()
        for (i,cue) in cues.enumerated() {
            let end = i+1 == cues.count ? duration : cues[i+1].time
            guard cue.time >= 0, end <= duration, end >= cue.time else { throw SpeechProblem.timing }
            if cue.id != 0 && end > cue.time { phones.append(.init(start:cue.time,end:end,id:cue.id)) }
        }
        guard let start = phones.first?.start, let end = phones.last?.end else { throw SpeechProblem.silent }
        let events = Self.plan(phones,text)
        let gestures = Self.gestures(events,start:start,end:end)
        var gestureIndex = 0
        var samples = [ExpressionPose]()
        let dt = Float(1/Self.rate)
        // Two damped followers per antenna. Accelerating the head lets the
        // tip trail its root, overshoot gently and settle without a hard key.
        var state = Array(repeating:SIMD2<Float>.zero,count:4), speed = state
        var cursor = 0
        for i in 0...Int(ceil(duration*Self.rate)) {
            let t = Double(i)/Self.rate
            while cursor < events.count && events[cursor].time < t-0.8 { cursor += 1 }
            var m = Motion()
            for e in events[cursor...] {
                if e.time > t+0.7 { break }
                Self.act(e,t,&m)
            }
            m.pitch = min(6,max(-6,m.pitch))
            m.roll = min(8.5,max(-8.5,m.roll))
            let face = Self.ease((t-max(0,start-0.29))/0.31) * Self.ease((end+0.59-t)/0.46)
            var pose = ExpressionPose()
            pose.amount = face
            pose.blink = m.blink
            pose.gaze = m.gaze + SIMD2(-0.041*m.yaw,0.055*m.pitch)
            pose.brow = simd_clamp(m.brow - 0.32*m.blink, SIMD2(repeating:-1), SIMD2(repeating:1))
            pose.turns[0] = Self.turn(m.pitch,m.yaw,-m.roll)
            let head = SIMD2(m.pitch,-m.roll)
            for j in 0..<4 {
                let s: Float = j < 2 ? 1 : -1
                let tip = j%2 == 1
                let frequency: Float = (tip ? 21 : 24) + s
                let target = tip ? state[j-1] : head + SIMD2(2.8*m.perk,s*6.7*m.perk)
                let damping: Float = tip ? 0.50 : 0.57
                let acceleration = frequency*frequency*(target-state[j])-2*damping*frequency*speed[j]
                speed[j] += dt*acceleration
                state[j] += dt*speed[j]
                let lag = state[j] - (tip ? state[j-1] : head)
                let d = (tip ? 1.14 : 0.92)*lag + (tip ? SIMD2(1.3*m.perk,s*3.6*m.perk) : .zero)
                let q = Self.turn(d.x,0,d.y)
                let base = ExpressionPose.bind[j+1]
                let parent = tip ? ExpressionPose.bind[j] : ExpressionPose.bind[0]
                pose.turns[j+1] = (parent.inverse*q*parent*base).normalized
            }
            while gestureIndex < gestures.count && gestures[gestureIndex].time < t-0.79 { gestureIndex += 1 }
            if gestureIndex < gestures.count, gestures[gestureIndex].time <= t+0.61 {
                pose.body = BodyGesture.sample(gestures[gestureIndex],at:t)
            }
            samples.append(pose)
        }
        frames = samples
    }

    func pose(at t: Double) -> ExpressionPose {
        guard t.isFinite, t >= 0, t*Self.rate <= Double(frames.count-1) else { return .rest }
        let index = t*Self.rate, i = Int(index)
        return frames[i].mixed(frames[min(i+1,frames.count-1)],Float(index-Double(i)))
    }
}
