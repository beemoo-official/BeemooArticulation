import Foundation
import ImageIO
import simd

@main struct Checks {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iOS")
        let decoder = JSONDecoder()
        func read<T:Decodable>(_ stem:String) throws -> T {
            try decoder.decode(T.self,from:Data(contentsOf:root.appendingPathComponent(stem+".json")))
        }
        let clip: WelcomeMotion = try read("Welcome")
        let sk: SkeletonTrack = try read("Skeleton")
        let idle: IdleTrack = try read("Idle")
        try idle.validate()
        let bindings = try sk.bindings()
        try clip.validate(idle:idle,skeleton:sk)
        precondition(clip.transcript == "Hi! I'm Beemoo")
        let rest = sk.sample(seconds:0,expression:.rest,bindings:bindings)
        let zero = clip.sample(at:clip.duration)
        let start = clip.sample(at:0)
        precondition(start.shadow.x > 0.94 && start.shadow.y > 0.15)
        precondition(clip.sample(at:1.25).shadow.y > 0.09)
        precondition(clip.sample(at:0,widthRatio:2).joints[0].translation.x > 1.6)
        precondition(clip.sample(at:1.44).shadow == .zero)
        precondition(zip(zero.face,idle.frames[0]).allSatisfy { abs($0-$1)<0.0001 })
        for k in rest.indices {
            precondition(simd_distance(zero.joints[k].translation,rest[k].translation)<0.0001)
            precondition(abs(simd_dot(zero.joints[k].rotation.vector,rest[k].rotation.vector))>0.99999)
        }
        print("PASS • fly-in path, hover, rig order, idle handoff")
        // Check the whole chain. A neutral head joint can still nod if the spine tips.
        let chain = ["Root", "Pelvis", "Spine", "Neck", "HeadPivot"].map { sk.names.firstIndex(of: $0)! }
        var hoverHeights = [Float]()
        for tick in 120...210 {
            let pose = clip.sample(at: Double(tick) / 120)
            let head = chain.reduce(simd_quatf(real: 1, imag: .zero)) { $0 * pose.joints[$1].rotation }
            let forward = head.act(SIMD3<Float>(0, 0, 1))
            precondition(abs(forward.z) < sin(Float.pi / 90), "Head dipped during hover at tick \(tick)")
            hoverHeights.append(pose.joints[chain[0]].translation.z)
        }
        precondition(hoverHeights.max()! - hoverHeights.min()! < 0.025, "Landing drop before the greeting")
        for side in ["L", "R"] {
            let lid = clip.shapes.firstIndex(of: "Lids_\(side)_6")!
            precondition(clip.sample(at: 1.48).face[lid] > 0.95)
            precondition(clip.sample(at: 1.65).face[lid] < 0.05)
        }
        print("PASS • level gaze and steady height through the approach, blink and hover")
        let hand = sk.names.firstIndex(of:"Hand_R")!
        let rounded = clip.shapes.firstIndex(of:"MouthPurse")!
        let vowel = clip.shapes.firstIndex(of:"MouthHappy")!
        precondition(clip.sample(at:2.10).face[vowel] > 0.3)
        precondition(clip.sample(at:3.30).face[rounded] > 0.5)
        precondition(abs(simd_dot(clip.sample(at:2.12).joints[hand].rotation.vector,clip.sample(at:2.34).joints[hand].rotation.vector)) < 0.99)
        var previous = start
        for n in 0...540 {
            let t = Double(n)/120
            let p = clip.sample(at:t)
            let replay = clip.sample(at:t)
            let reduced = clip.sample(at:t,reduced:true)
            precondition(replay.face == p.face && replay.shadow == p.shadow)
            precondition(reduced.shadow == .zero && reduced.face[rounded] == p.face[rounded])
            precondition(p.face.allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 })
            precondition(t<WelcomeMotion.hoverStart || p.shadow == .zero)
            if t < 1.62 { precondition(WelcomeMotion.phase(at:t) != .waving) }
            for j in p.joints.indices {
                let q = p.joints[j].rotation
                precondition(abs(q.length-1)<0.0001)
                precondition(q.vector == replay.joints[j].rotation.vector)
                precondition(simd_distance(reduced.joints[j].translation,rest[j].translation)<0.0001)
                precondition(abs(simd_dot(previous.joints[j].rotation.vector,q.vector))>0.98)
            }
            previous = p
        }
        print("PASS • repeated sampling, wave, mouth cues, continuity and Reduce Motion")
        precondition(clip.duration == WelcomePlayback.duration)
        precondition(WelcomePlayback.entrance(at: 0, reduced: false) == .greeting(2))
        precondition(WelcomePlayback.entrance(at: 1, reduced: true) == .idle(0))
        precondition(WelcomePlayback.entrance(at: 4.499, reduced: false) == .greeting(107))
        let opening = clip.sample(at: WelcomePlayback.firstVisibleTime)
        for ratio: Float in [1.0, 1.2, 2.4, 3.1] {
            let wide = clip.sample(at: WelcomePlayback.firstVisibleTime, widthRatio: ratio)
            let edge = wide.joints[0].translation.x - 0.64 * ratio
            precondition(abs(edge - (opening.joints[0].translation.x - 0.64)) < 0.0001)
            precondition(clip.sample(at: 1.44, widthRatio: ratio).shadow == .zero)
        }
        precondition(WelcomePlayback.idleCount == idle.frames.count - 1)
        let lids = ["Lids_L_6","Lids_R_6"].map { idle.names.firstIndex(of: $0)! }
        let inhale = idle.names.firstIndex(of: "Inhale")!
        let indices = idle.speechIndices
        for cycle in 0..<3 {
            var closed = false, blinks = 0
            var breath = [Float]()
            for n in 0..<WelcomePlayback.idleCount {
                let t = Double(cycle * WelcomePlayback.idleCount + n) / idle.fps
                precondition(WelcomePlayback.idleIndex(at: t + 0.00001) == n)
                let face = idle.sample(seconds:t, mouth:.rest, indices:indices)
                let stillClosed = lids.allSatisfy { face[$0] > 0.9 }
                if stillClosed && !closed { blinks += 1 }
                closed = stillClosed
                breath.append(face[inhale])
            }
            precondition(blinks == 5 && breath.max()! - breath.min()! > 0.9)
        }
        print("PASS • immediate entry, wide displays, three idle loops with five blinks each and breathing")
        // Wings must keep beating throughout both the greeting and the whole loop.
        for wing in ["WingBase_L", "WingBase_R", "UpperWing_L", "UpperWing_R", "LowerWing_L", "LowerWing_R"] {
            let k = 7 * sk.names.firstIndex(of: wing)!
            for (rows, halfSecond) in [(clip.frames, 24), (sk.frames, 12)] {
                for i in stride(from: 0, to: rows.count - 1, by: halfSecond) {
                    let q = SIMD4<Float>(rows[i][k], rows[i][k+1], rows[i][k+2], rows[i][k+3])
                    let different = rows[i..<(i + halfSecond)].contains { row in
                        let r = SIMD4<Float>(row[k], row[k+1], row[k+2], row[k+3])
                        return abs(simd_dot(q, r)) < 0.998
                    }
                    precondition(different, "Still wing \(wing) at \(i)")
                }
            }
        }
        let heights = sk.frames.map { $0[6] }
        precondition(heights.min()! > 0 && heights.max()! - heights.min()! > 0.025)
        precondition(clip.frames.allSatisfy { $0[6] > 0 })
        print("PASS • wing movement in every half second and continuous lift")
        func checkImage(_ frame: WelcomePlayback.Frame) throws {
            try autoreleasepool {
                let url = root.appendingPathComponent(frame.directory).appendingPathComponent("\(frame.index).webp")
                guard let img = CGImageSourceCreateWithURL(url as CFURL,nil),
                      let pix = CGImageSourceCreateImageAtIndex(img,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
                else { throw CocoaError(.fileReadCorruptFile) }
                let cropped = frame.directory == "IdleFrames"
                precondition(pix.width == (cropped ? 510 : 946))
                precondition(pix.height == (cropped ? 760 : 880) && pix.alphaInfo != .none)
            }
        }
        for i in 0..<108 {
            let alignment = WelcomeMotion.frameAlignment(i)
            precondition(alignment <= WelcomeMotion.frameAlignment(i - 1))
            precondition((0.5...1).contains(alignment))
            if i <= 11 { precondition(alignment == 1) }
            if i >= 23 { precondition(alignment == 0.5) }
            try checkImage(.greeting(i))
        }
        for i in 0..<WelcomePlayback.idleCount { try checkImage(.idle(i)) }
        print("PASS • 108 entrance frames and 288 hover frames")
        typealias Frame = WelcomePlayback.Frame
        let entry = Frame.flight(WelcomePlayback.firstVisibleFrame)
        precondition(entry.directory == Frame.greeting(2).directory)
        precondition(entry.advanced(by: 35).window == [.flight(37), .flight(38), .flight(39), .idle(220)])
        precondition(entry.advanced(by: 38) == .idle(220))
        precondition(entry.advanced(by: 106) == .idle(0))
        for i in 0..<(3 * WelcomePlayback.idleCount) {
            let step = entry.advanced(by: i)
            precondition(step.advanced(by: 1) == entry.advanced(by: i + 1))
            precondition(Frame.idle(0).advanced(by: i) == .idle(i % WelcomePlayback.idleCount))
            if i >= 38 { guard case .idle = step else { preconditionFailure("Replayed entry") } }
        }
        for box in [CGSize(width: 168, height: 144), CGSize(width: 196, height: 178),
                    CGSize(width: 440, height: 254)] {
            let start = entry.hoverRect(in: box, flyIn: true)
            let end = Frame.flight(39).hoverRect(in: box, flyIn: true)
            let hover = Frame.idle(220).hoverRect(in: box, flyIn: true)
            precondition(abs(start.maxX - box.width) < 0.001)
            precondition(abs(end.midX - hover.midX) < 0.001 && abs(end.midY - hover.midY) < 0.001)
            precondition(abs(end.width / 946 - hover.width / 510) < 0.0001)
            precondition(abs(end.height / 880 - hover.height / 760) < 0.0001)
        }
        let splash = Frame.idle(0).hoverRect(in: CGSize(width: 120, height: 144), flyIn: false)
        precondition(splash.height == 144 && splash.midX == 60 && splash.midY == 72)
        print("PASS • silent fly-in, matching hover scale, loading screen and continuous loops")
        precondition(Frame.greeting(107).window == [.greeting(107), .idle(0), .idle(1), .idle(2)])
        precondition(Frame.idle(287).window == [.idle(287), .idle(0), .idle(1), .idle(2)])
        let buffer = WelcomeFrameBuffer(folder: root)
        var shown = [Frame]()
        let requests = [Frame.greeting(2), .greeting(107), .idle(0), .idle(287), .idle(0), .greeting(2),
                        .flight(2), .flight(39), .idle(220)]
        for frame in requests {
            buffer.request(.idle(17)) { _, _ in preconditionFailure("Stale frame") }
            buffer.request(frame) { key, image in
                precondition(image != nil)
                shown.append(key)
            }
            for _ in 0..<1000 {
                if shown.last == frame { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            precondition(shown.last == frame)
        }
        buffer.clear()
        precondition(shown.count == requests.count)
        print("PASS • decode queue, stale frame suppression, loop boundaries and replay")
    }
}
