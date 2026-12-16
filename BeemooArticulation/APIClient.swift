import SwiftUI

@Observable
final class APIClient {
    var catalog: Catalog
    /// Set by the app at launch. The child's name comes from the stored profile.
    var profileStore: ProfileStore?
    var childName: String { profileStore?.displayName ?? ProfileStore.defaultName }
    var activitiesCompletedToday: Int = 0

    /// Base URL for the Django backend. On a real device it is chosen at launch by `findServer()`
    /// from the candidates below, so switching Wi-Fi networks doesn't need a code change.
    private(set) var baseURL: URL
    private(set) var mediaBaseURL: URL

    /// Where the backend can be on a real device, tried in this order (after the last one that worked):
    /// the Mac's Bonjour name (works on any Wi-Fi that lets devices see each other, whatever its IP),
    /// then the last fixed address that was used.
    static let deviceServerHosts = ["Anthonys-MacBook-Pro.local", "192.168.99.141"]
    private static let port = 8000
    private static let lastHostKey = "beemoo.lastServerHost"

    /// Which backend the app talks to. Debug builds choose in Settings → Testing (the Mac by
    /// default); other builds always use AWS. A change takes effect at the next launch.
    enum Server: String, CaseIterable {
        case mac, aws
        var title: String { self == .mac ? "This Mac" : "AWS" }
    }
    static let serverKey = "beemoo.server"
    static let awsBaseURL = URL(string: "https://api.beemoo.com")!
    /// Sounds and pictures on AWS (S3, deploy/beemoo-aws.yaml output MediaBaseUrl). Changes to a
    /// CloudFront address once AWS lets the account use CloudFront (see TODO.md).
    static let awsMediaBaseURL = URL(string: "https://beemoo-mediabucket-g8clns4ssfpi.s3.us-east-1.amazonaws.com/")!
    static var chosenServer: Server {
        #if DEBUG
        Server(rawValue: UserDefaults.standard.string(forKey: serverKey) ?? "") ?? .mac
        #else
        .aws
        #endif
    }

    init() {
        self.catalog = SeedData.loadCatalog()
        if Self.chosenServer == .aws {
            self.baseURL = Self.awsBaseURL
            self.mediaBaseURL = Self.awsMediaBaseURL
            return
        }
        #if targetEnvironment(simulator)
        let host = "localhost"
        #else
        let host = UserDefaults.standard.string(forKey: Self.lastHostKey) ?? Self.deviceServerHosts[0]
        #endif
        self.baseURL = Self.base(for: host)
        self.mediaBaseURL = Self.base(for: host).appendingPathComponent("media/")
    }

    private static func base(for host: String) -> URL {
        URL(string: "http://\(host):\(port)")!
    }

    /// Hosts to try, the last one that worked first, no duplicates.
    var serverCandidates: [String] {
        #if targetEnvironment(simulator)
        return ["localhost"]
        #else
        let last = UserDefaults.standard.string(forKey: Self.lastHostKey)
        var out: [String] = []
        for h in [last].compactMap({ $0 }) + Self.deviceServerHosts where !out.contains(h) { out.append(h) }
        return out
        #endif
    }

    /// Tries each candidate host once (short timeout). On success, points the app at that host,
    /// remembers it for next launch and returns true.
    func findServer() async -> Bool {
        if Self.chosenServer == .aws {
            var request = URLRequest(url: Self.awsBaseURL.appendingPathComponent("healthz"))
            request.timeoutInterval = 8
            let ok = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
            print(ok ? "✅ APIClient: AWS backend answered" : "⚠️ APIClient: no answer from AWS backend")
            return ok
        }
        for host in serverCandidates {
            let url = Self.base(for: host)
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, http.statusCode < 500 {
                baseURL = url
                mediaBaseURL = url.appendingPathComponent("media/")
                UserDefaults.standard.set(host, forKey: Self.lastHostKey)
                print("✅ APIClient: backend found at \(url.absoluteString)")
                return true
            }
            print("⚠️ APIClient: no backend at \(url.absoluteString)")
        }
        #if !targetEnvironment(simulator)
        // Personal Hotspot: an iPhone hotspot always gives its devices an address in 172.20.10.2–14,
        // and hotspots often block the Mac's .local name. Try that whole range at once (only reached
        // when the usual hosts above all failed, so normal launches aren't slowed down).
        if let host = await Self.firstReachable(Self.hotspotHosts) {
            let url = Self.base(for: host)
            baseURL = url
            mediaBaseURL = url.appendingPathComponent("media/")
            UserDefaults.standard.set(host, forKey: Self.lastHostKey)
            print("✅ APIClient: backend found on Personal Hotspot at \(url.absoluteString)")
            return true
        }
        print("⚠️ APIClient: no backend on the Personal Hotspot range either")
        #endif
        return false
    }

    private static let hotspotHosts = (2...14).map { "172.20.10.\($0)" }

    /// Probes all hosts in parallel (short timeout) and returns the first that answers.
    private static func firstReachable(_ hosts: [String]) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for host in hosts {
                group.addTask {
                    var request = URLRequest(url: URL(string: "http://\(host):8000")!)
                    request.timeoutInterval = 2
                    guard let (_, response) = try? await URLSession.shared.data(for: request),
                          let http = response as? HTTPURLResponse, http.statusCode < 500 else { return nil }
                    return host
                }
            }
            for await found in group {
                if let found {
                    group.cancelAll()
                    return found
                }
            }
            return nil
        }
    }

    /// Full URL for a media asset path (e.g. "sfx/popEffect.mp3" or "mascot/BEEMOO_04_Smiling_Happy.png").
    func mediaURL(for path: String) -> URL {
        mediaBaseURL.appendingPathComponent(path)
    }
}
