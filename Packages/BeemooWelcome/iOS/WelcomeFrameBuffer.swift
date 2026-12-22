import Foundation
import ImageIO

/// Serial ImageIO work off the main actor. Force decoding here so drawing an
/// image on the next display tick never has to open or decompress the WebP.
actor FrameDecoder {
    let folder: URL
    init(folder: URL) { self.folder = folder }

    func decode(_ frame: WelcomePlayback.Frame) -> CGImage? {
        autoreleasepool {
            let url = folder.appendingPathComponent(frame.directory)
                .appendingPathComponent("\(frame.index).webp")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
    }
}

/// The displayed image and three upcoming frames. The decoder always takes
/// the next missing frame in the current window, even after a replay or seek.
@MainActor
final class WelcomeFrameBuffer {
    typealias Frame = WelcomePlayback.Frame
    private let decoder: FrameDecoder
    private var images: [Frame: CGImage] = [:]
    private var wanted = [Frame]()
    private var worker: Task<Void, Never>?
    private var display: ((Frame, CGImage?) -> Void)?

    init(folder: URL) { decoder = FrameDecoder(folder: folder) }

    func request(_ frame: Frame, display: ((Frame, CGImage?) -> Void)? = nil) {
        self.display = display
        if wanted.first != frame {
            wanted = frame.window
            images = images.filter { wanted.contains($0.key) }
        }
        if let ready = images[frame] { display?(frame, ready) }
        guard worker == nil else { return }
        worker = Task { [weak self, decoder] in
            while let next = self?.nextMissing {
                let image = await decoder.decode(next)
                guard !Task.isCancelled, let self else { return }
                guard self.wanted.contains(next) else { continue }
                guard let image else {
                    if self.wanted.first == next { self.display?(next, nil) }
                    break
                }
                self.images[next] = image
                if self.wanted.first == next { self.display?(next, image) }
            }
            self?.worker = nil
        }
    }

    private var nextMissing: Frame? { wanted.first { images[$0] == nil } }

    func clear() {
        worker?.cancel()
        worker = nil
        display = nil
        wanted.removeAll()
        images.removeAll()
    }
}
