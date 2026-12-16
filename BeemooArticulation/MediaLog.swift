import Foundation

/// Debug builds only: prints in Xcode's console where each downloaded picture or sound came from,
/// so you can see during testing whether the server (and which one) is really being used.
///
///   📦 media  cache    sfx/popEffect.mp3                  ← saved on this device earlier
///   🌐 media  AWS      200  84 ms  12 KB  sfx/popEffect.mp3 ← downloaded just now
///   🌐 media  Mac      200  9 ms   12 KB  sfx/popEffect.mp3 ← downloaded from the Mac's server
///
/// Pictures and sounds built into the app (Assets.xcassets) never touch a server and aren't listed.
enum MediaLog {
    /// A file found in this device's download cache (no network).
    nonisolated static func cache(_ path: String) {
        #if DEBUG
        print("📦 media  cache    \(path)")
        #endif
    }

    /// Downloads a media file like URLSession.shared.data(from:), logging the server, status,
    /// time and size.
    nonisolated static func fetch(_ url: URL) async throws -> (Data, URLResponse) {
        #if DEBUG
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let kb = max(1, data.count / 1024)
            print("🌐 media  \(server(url).padding(toLength: 8, withPad: " ", startingAt: 0)) \(status)  \(ms) ms  \(kb) KB  \(path(url))")
            return (data, response)
        } catch {
            print("⚠️ media  \(server(url)) failed: \(error.localizedDescription)  \(path(url))")
            throw error
        }
        #else
        return try await URLSession.shared.data(from: url)
        #endif
    }

    nonisolated private static func server(_ url: URL) -> String {
        let host = url.host() ?? "?"
        if host.hasSuffix("amazonaws.com") || host.hasSuffix("beemoo.com") || host.hasSuffix("cloudfront.net") {
            return "AWS"
        }
        return "Mac"
    }

    /// The path under media/ (or the bucket), for short lines.
    nonisolated private static func path(_ url: URL) -> String {
        let p = url.path(percentEncoded: false)
        if let range = p.range(of: "/media/") { return String(p[range.upperBound...]) }
        return String(p.drop(while: { $0 == "/" }))
    }
}
