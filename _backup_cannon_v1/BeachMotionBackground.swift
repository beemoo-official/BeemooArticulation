import SwiftUI

/// Settings for the animated beach (from the level JSON). Tied to one background image:
/// the mask and the horizon/shore/ship numbers are measured from it, so a new background needs a new mask.
struct BeachMotionConfig: Codable, Sendable {
    let maskAsset: String        // red = ocean, green = leaves, blue = ship
    let imageWidth: Double       // background image size in pixels
    let imageHeight: Double
    let horizonY: Double         // image px
    let shoreY: Double
    let shipPivotX: Double       // ship rocks around this point on its waterline
    let shipPivotY: Double
    let oceanStrength: Double    // px of the background image
    let oceanSpeed: Double
    let sparkle: Double
    let swell: Double
    let palmSway: Double
    let palmSpeed: Double
    let shipBob: Double
    let shipRock: Double         // degrees
    let shipSpeed: Double
}

/// A full-bleed background image (scaledToFill) whose ocean, palms and ship gently move.
/// Falls back to the still image while the mask loads, if there's no motion config, or with Reduce Motion on.
struct BeachMotionBackground: View {
    let imageAsset: String
    let motion: BeachMotionConfig?

    @Environment(APIClient.self) private var apiClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mask: Image?
    @State private var start = Date()

    var body: some View {
        GeometryReader { geo in
            let still = RemoteImage(filename: imageAsset)
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            if let motion, let mask, !reduceMotion {
                TimelineView(.animation) { context in
                    still.layerEffect(
                        shader(motion: motion, mask: mask, size: geo.size,
                               time: context.date.timeIntervalSince(start)),
                        maxSampleOffset: CGSize(width: 24, height: 24)
                    )
                }
            } else {
                still
            }
        }
        .task(id: motion?.maskAsset) { await loadMask() }
    }

    private func shader(motion m: BeachMotionConfig, mask: Image, size: CGSize, time: TimeInterval) -> Shader {
        ShaderLibrary.beachMotion(
            .float2(Float(size.width), Float(size.height)),
            .float2(Float(m.imageWidth), Float(m.imageHeight)),
            .float(Float(time.truncatingRemainder(dividingBy: 3600))),
            .float4(Float(m.oceanStrength), Float(m.oceanSpeed), Float(m.sparkle), Float(m.swell)),
            .float4(Float(m.palmSway), Float(m.palmSpeed), 0, 0),
            .float4(Float(m.shipBob), Float(m.shipRock), Float(m.shipSpeed), 0),
            .float4(Float(m.horizonY), Float(m.shoreY), Float(m.shipPivotX), Float(m.shipPivotY)),
            .image(mask)
        )
    }

    /// Same disk cache as RemoteImage, so the preloader's copy is reused.
    private func loadMask() async {
        guard let path = motion?.maskAsset else { return }
        if let cached = ImageCache.shared.image(for: path) {
            mask = Image(uiImage: cached)
            return
        }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500 * attempt)) }
            guard let (data, response) = try? await URLSession.shared.data(from: apiClient.mediaURL(for: path)),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data) else { continue }
            ImageCache.shared.store(image, for: path)
            mask = Image(uiImage: image)
            return
        }
    }
}
