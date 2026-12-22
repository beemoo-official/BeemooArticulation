import QuartzCore
import SwiftUI

/// Silent, decorative playback for small placements. Uses the rig's bundled
/// renders without acquiring the welcome screen's preloaded RealityKit actor.
public struct BeemooHover: View {
    private typealias Frame = WelcomePlayback.Frame
    private let flyIn: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: (frame: Frame, image: CGImage)?

    public init(flyIn: Bool = false) {
        self.flyIn = flyIn
    }

    public var body: some View {
        let animate = phase == .active && !reduceMotion
        GeometryReader { box in
            if let displayed {
                let rect = displayed.frame.hoverRect(in: box.size, flyIn: flyIn)
                Image(decorative: displayed.image, scale: 1)
                    .resizable()
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .transaction { $0.animation = nil }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: animate) { await play(animate: animate) }
    }

    private func play(animate: Bool) async {
        let bundle = GreetingAssets.bundle
        let folder = bundle.resourceURL ?? bundle.bundleURL
        guard animate else {
            // The loading screen can appear before the scene becomes active.
            // Freeze on backgrounding and skip the entrance for Reduce Motion.
            guard reduceMotion || (!flyIn && displayed == nil) else { return }
            if let image = await FrameDecoder(folder: folder).decode(.idle(0)), !Task.isCancelled {
                displayed = (.idle(0), image)
            }
            return
        }

        let frames = WelcomeFrameBuffer(folder: folder)
        defer { frames.clear() }
        let first = displayed?.frame ?? (flyIn ? .flight(WelcomePlayback.firstVisibleFrame) : .idle(0))
        let start = CACurrentMediaTime()
        let fps = WelcomePlayback.fps
        while !Task.isCancelled {
            let tick = Int((CACurrentMediaTime() - start) * fps)
            frames.request(first.advanced(by: tick)) { frame, image in
                if let image { displayed = (frame, image) }
            }
            // Sleep until the next source frame. A slow tick skips ahead
            // instead of building a queue of late frames on the main thread.
            let deadline = start + Double(tick + 1) / fps
            do { try await Task.sleep(for: .seconds(max(0, deadline - CACurrentMediaTime()))) }
            catch { return }
        }
    }
}
