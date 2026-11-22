import SwiftUI

/// A snake that moves toward the pit while the child sustains the "ssss" sound.
/// When `isPhonemeActive` is true, the snake advances. When false, it pauses in place.
/// Once the snake reaches the pit, `onSnakeInPit` is called and the next snake appears.
struct VoiceDrivenSnakeView: View {
    let config: DragToGoalConfig
    let screenSize: CGSize
    let isPhonemeActive: Bool
    let onSnakeInPit: () -> Void

    @Environment(APIClient.self) private var apiClient
    @State private var preloader = DragToGoalPreloader()
    @State private var currentSnakeIndex = 0
    @State private var snakeProgress: CGFloat = 0  // 0 = start, 1 = in pit
    @State private var droppedSnakes: [Int] = []  // indices of snakes already in the pit
    @State private var lastUpdate = Date()

    private var totalSnakes: Int { config.items.count }

    // Pit layout (reuse from DragToGoalView)
    private var pitRect: CGRect {
        let maxW = screenSize.width * 0.72
        let maxH = screenSize.height
        let ar = config.goalAspectRatio
        let fitW = min(maxW, maxH * ar)
        let fitH = fitW / ar
        let x = screenSize.width * 0.40 - fitW / 2
        let y = (screenSize.height - fitH) / 2
        return CGRect(x: x, y: y, width: fitW, height: fitH)
    }

    var body: some View {
        Group {
            if preloader.isReady {
                TimelineView(.animation) { timeline in
                    Canvas { ctx, size in
                        tick(date: timeline.date)
                        drawScene(ctx: &ctx, size: size)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .task { await preloader.preload(config: config, apiClient: apiClient) }
    }

    // MARK: - Physics tick

    private func tick(date: Date) {
        let dt = min(date.timeIntervalSince(lastUpdate), 1.0 / 30.0)
        Task { @MainActor in
            lastUpdate = date

            guard currentSnakeIndex < totalSnakes else { return }

            if isPhonemeActive && snakeProgress < 1 {
                // Advance the snake while the phoneme is active
                // Takes about 2 seconds of sustained sound to reach the pit
                snakeProgress = min(snakeProgress + CGFloat(dt) * 0.5, 1.0)

                if snakeProgress >= 1.0 {
                    // Snake reached the pit!
                    droppedSnakes.append(currentSnakeIndex)
                    onSnakeInPit()

                    // Set up next snake after a short pause
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        if currentSnakeIndex + 1 < totalSnakes {
                            currentSnakeIndex += 1
                            snakeProgress = 0
                        }
                    }
                }
            }
        }
    }

    // MARK: - Drawing

    private func drawScene(ctx: inout GraphicsContext, size: CGSize) {
        // Draw pit back
        if let img = preloader.pitBack {
            ctx.draw(Image(uiImage: img), in: pitRect)
        }

        // Draw dropped snakes in the pit
        for idx in droppedSnakes {
            guard idx < config.items.count, idx < config.spots.count else { continue }
            let item = config.items[idx]
            let spot = config.spots[idx]
            if let img = preloader.snakeImages[item.id] {
                let snakeH = CGFloat(spot.height) * pitRect.height
                let snakeW = snakeH * img.size.width / img.size.height
                let x = pitRect.minX + CGFloat(spot.x) * pitRect.width
                let y = pitRect.minY + CGFloat(spot.y) * pitRect.height - snakeH / 2
                ctx.draw(Image(uiImage: img), in: CGRect(x: x - snakeW / 2, y: y, width: snakeW, height: snakeH))
            }
        }

        // Draw pit front
        if let img = preloader.pitFront {
            ctx.draw(Image(uiImage: img), in: pitRect)
        }

        // Draw current snake moving toward the pit
        if currentSnakeIndex < totalSnakes, !droppedSnakes.contains(currentSnakeIndex) {
            let item = config.items[currentSnakeIndex]
            if let img = preloader.snakeImages[item.id] {
                let snakeH = screenSize.height * 0.22
                let snakeW = snakeH * img.size.width / img.size.height

                // Start position: bottom-right of screen
                let startX = screenSize.width * 0.75
                let startY = screenSize.height * 0.85

                // End position: center of the pit
                let endX = pitRect.midX
                let endY = pitRect.midY - pitRect.height * 0.1

                // Interpolate position with an arc
                let t = snakeProgress
                let eased = t * t * (3 - 2 * t)  // smoothstep
                let x = startX + (endX - startX) * eased
                let y = startY + (endY - startY) * eased - 30 * sin(CGFloat.pi * t)  // slight arc

                // Shrink as it approaches the pit
                let scale = 1.0 - 0.3 * eased
                let drawW = snakeW * scale
                let drawH = snakeH * scale

                // Wobble while moving
                var snakeCtx = ctx
                snakeCtx.translateBy(x: x, y: y)
                if isPhonemeActive && snakeProgress < 1 {
                    let wobble = sin(Date().timeIntervalSinceReferenceDate * 8) * 3
                    snakeCtx.rotate(by: .degrees(wobble))
                }
                snakeCtx.draw(Image(uiImage: img), in: CGRect(x: -drawW / 2, y: -drawH / 2, width: drawW, height: drawH))
            }
        }
    }
}
