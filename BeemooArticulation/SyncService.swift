import Foundation

/// Sends the child's profile, level progress and practice attempts to the server, and brings them
/// back on a new phone. Used only when the device is signed in to a Beemoo account.
///
/// Upload uses the server's import endpoint, which is safe to send twice: the child is matched by
/// the profile's id, progress merges (further-along wins), and each attempt by its own id. Only
/// attempts not sent before are included; the count already sent is remembered on the device.
@Observable
final class SyncService {
    enum UploadResult: Equatable {
        case uploaded(attempts: Int)
        case notSignedIn
        case noProfile
        /// The server rejected the sign-in token; the session has been cleared.
        case signedOut
        case failed(String)
    }

    private(set) var lastUploadAt: Date?
    /// How many of the saved attempts (in order) the server already has.
    private(set) var uploadedAttemptCount: Int {
        didSet { defaults.set(uploadedAttemptCount, forKey: Self.uploadedKey) }
    }

    private let session: BackendSession
    private let defaults: UserDefaults
    private let urlSession: URLSession
    static let maxAttemptsPerUpload = 2000   // server accepts up to 5,000 per request
    private static let uploadedKey = "beemoo.sync.uploadedAttemptCount"

    init(session: BackendSession, defaults: UserDefaults = .standard, urlSession: URLSession = .shared) {
        self.session = session
        self.defaults = defaults
        self.urlSession = urlSession
        self.uploadedAttemptCount = defaults.integer(forKey: Self.uploadedKey)
    }

    /// Forget what was sent (a different sign-in): the next upload sends every attempt again.
    func resetUploadedCount() { uploadedAttemptCount = 0 }

    // MARK: Upload

    func upload(baseURL: URL, profile: ChildProfile?, progress: SProgressStore,
                attempts: [TrialRecord]) async -> UploadResult {
        guard session.isSignedIn else { return .notSignedIn }
        guard let profile else { return .noProfile }
        if uploadedAttemptCount > attempts.count { uploadedAttemptCount = 0 }  // attempts were cleared

        var sent = 0
        repeat {
            let start = uploadedAttemptCount
            let end = min(attempts.count, start + Self.maxAttemptsPerUpload)
            let body = SyncPayload.importBody(profile: profile, progress: progress,
                                              attempts: Array(attempts[start..<end]))
            var request = session.authorizedRequest(baseURL.appendingPathComponent("api/v1/children/import/"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? SyncPayload.encoder.encode(body)
            do {
                let (data, response) = try await urlSession.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 { session.forget(); return .signedOut }
                guard status == 200 || status == 201 else {
                    let detail = String(data: data, encoding: .utf8) ?? ""
                    return .failed("Server answered \(status) \(detail.prefix(200))")
                }
            } catch {
                return .failed(error.localizedDescription)
            }
            sent += end - start
            uploadedAttemptCount = end
        } while uploadedAttemptCount < attempts.count
        lastUploadAt = Date()
        return .uploaded(attempts: sent)
    }

    // MARK: Restore (new phone)

    /// The children the server has for this signed-in device, or nil if it couldn't be asked.
    func savedChildren(baseURL: URL) async -> [SyncPayload.ServerChild]? {
        guard session.isSignedIn else { return nil }
        let askedWith = session.token
        let request = session.authorizedRequest(baseURL.appendingPathComponent("api/v1/children/"))
        guard let (data, response) = try? await urlSession.data(for: request) else { return nil }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Only forget the sign-in this was asked with (not one made meanwhile).
        if status == 401 { if session.token == askedWith { session.forget() }; return nil }
        guard status == 200 else { return nil }
        return try? JSONDecoder().decode([SyncPayload.ServerChild].self, from: data)
    }

    /// Puts a child from the server onto this device: the profile, and the S-sound level progress
    /// merged with whatever is already here.
    static func restore(_ child: SyncPayload.ServerChild, into profiles: ProfileStore, progress: SProgressStore) {
        profiles.save(ChildProfile(id: child.clientId.flatMap(UUID.init(uuidString:)) ?? UUID(),
                                   name: child.name.isEmpty ? nil : child.name,
                                   focusAreas: child.focusAreas))
        if let s = child.progress.first(where: { $0.sound == "s" }) {
            progress.mergeRestored(highestUnlockedLevel: s.highestUnlockedLevel,
                                   levelAccuracy: s.levelAccuracy.intKeyed,
                                   levelTrialCounts: s.levelTrialCounts.intKeyed)
        }
    }
}

/// The JSON the server's child endpoints send and receive.
enum SyncPayload {
    struct ImportBody: Encodable {
        let child: Child
        let progress: [SoundProgress]
        let trials: [Trial]
    }

    struct Child: Encodable {
        let clientId: String
        let name: String
        let focusAreas: [String]
    }

    struct SoundProgress: Codable, Equatable {
        let sound: String
        let highestUnlockedLevel: Int
        let levelAccuracy: [String: Double]
        let levelTrialCounts: [String: Int]
    }

    struct Trial: Encodable, Equatable {
        let clientTrialId: String
        let activityId: String
        let level: Int?
        let screenId: Int
        let stimulusId: String
        let targetWord: String
        let targetPosition: String
        let stimulusType: String
        let firstAttemptOutcome: String
        let retryPrompted: Bool
        let retryOutcome: String
        let attempts: Int
        let timestamp: Date
    }

    struct ServerChild: Decodable, Equatable {
        let id: Int
        let clientId: String?
        let name: String
        let focusAreas: [String]
        let progress: [SoundProgress]
    }

    /// Dates as ISO 8601 with milliseconds, e.g. 2026-12-14T20:00:00.123Z (what the server reads).
    static let encoder: JSONEncoder = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(formatter.string(from: date))
        }
        return e
    }()

    static func importBody(profile: ChildProfile, progress: SProgressStore, attempts: [TrialRecord]) -> ImportBody {
        ImportBody(
            child: Child(clientId: profile.id.uuidString, name: profile.name ?? "", focusAreas: profile.focusAreas),
            progress: [SoundProgress(
                sound: "s",
                highestUnlockedLevel: progress.highestUnlockedLevel,
                levelAccuracy: progress.levelAccuracy.stringKeyed,
                levelTrialCounts: progress.levelTrialCounts.stringKeyed)],
            trials: attempts.compactMap(trial(from:)))
    }

    /// Attempts missing what the server needs (word, kind, first-try outcome) aren't sent.
    static func trial(from r: TrialRecord) -> Trial? {
        guard let word = r.targetWord, let type = r.stimulusType, let outcome = r.firstAttemptOutcome
        else { return nil }
        return Trial(clientTrialId: r.id.uuidString, activityId: r.activityId, level: r.level,
                     screenId: r.screenId, stimulusId: r.stimulusId ?? "", targetWord: word,
                     targetPosition: r.targetPosition ?? "", stimulusType: type,
                     firstAttemptOutcome: outcome, retryPrompted: r.retryPrompted ?? false,
                     retryOutcome: r.retryOutcome ?? "", attempts: r.attempts, timestamp: r.timestamp)
    }
}

private extension Dictionary where Key == Int {
    var stringKeyed: [String: Value] { Dictionary<String, Value>(uniqueKeysWithValues: map { (String($0.key), $0.value) }) }
}

extension Dictionary where Key == String {
    /// {"3": 0.9} → [3: 0.9] (level numbers arrive as JSON object keys).
    var intKeyed: [Int: Value] { Dictionary<Int, Value>(uniqueKeysWithValues: compactMap { k, v in Int(k).map { ($0, v) } }) }
}
