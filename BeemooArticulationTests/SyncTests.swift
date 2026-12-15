import Foundation
import Testing
@testable import BeemooArticulation

/// Stands in for the server: records each request and answers with what the test says.
final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, Any) = { _ in (200, [String: Any]()) }
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: [String: Any])] = []

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }
                data.append(buffer, count: n)
            }
            bodyData = data
        }
        let body = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        StubServer.requests.append((request, body))
        let (status, json) = StubServer.answer(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Every suite that uses StubServer goes inside this one, so they run one test at a time
/// (StubServer's answer and request list are shared).
@Suite(.serialized)
enum StubServerTests {}

extension StubServerTests {
    @MainActor
    @Suite(.serialized)
    struct SyncTests {
        let base = URL(string: "http://server.test")!
        let defaults: UserDefaults
        let keychain: KeychainStore

        init() {
            let suite = "beemoo.tests.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            keychain = KeychainStore(service: "beemoo.tests.\(UUID().uuidString)", account: "token")
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        func record(_ n: Int, word: String? = "sun") -> TrialRecord {
            TrialRecord(id: UUID(), screenId: n, activityId: "s-sound-level-1", concept: "s",
                        firstTry: true, attempts: 1, timestamp: Date(timeIntervalSince1970: 1_797_000_000.25),
                        stimulusId: "s-initial-sun", targetWord: word, targetPosition: "initial",
                        stimulusType: "word", firstAttemptOutcome: "correct", retryPrompted: false,
                        retryOutcome: nil, level: 1)
        }

        func signedInSession() async -> BackendSession {
            StubServer.answer = { _ in (201, ["token": "tok123", "created": true, "account": ["type": "appleAccount"]]) }
            let s = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session(),
                                   appTransaction: { "signed.jws.value" })
            _ = await s.signInWithAppleAccount(baseURL: base)
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
            return s
        }

        // MARK: Signing in with the Apple account

        @Test func appleAccountSignInKeepsTokenInKeychain() async {
            StubServer.answer = { _ in (201, ["token": "tok123", "created": true, "account": ["type": "appleAccount"]]) }
            let s = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session(),
                                   appTransaction: { "signed.jws.value" })
            #expect(await s.signInWithAppleAccount(baseURL: base) == .signedIn(created: true))
            #expect(StubServer.requests.first?.request.url?.absoluteString == "http://server.test/api/v1/auth/apple-account/")
            #expect(StubServer.requests.first?.body["appTransaction"] as? String == "signed.jws.value")
            #expect(keychain.read() == "tok123")
            // A fresh start (like relaunching the app) is still signed in.
            let again = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            #expect(again.isSignedIn && again.accountType == "appleAccount")
            keychain.delete()
        }

        @Test func linkedAppleAccountAsksToSignIn() async {
            StubServer.answer = { _ in (409, ["code": "linked_to_account", "linkedAccount": "a•••@gmail.com"]) }
            let s = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session(),
                                   appTransaction: { "x" })
            #expect(await s.signInWithAppleAccount(baseURL: base) == .linkedToAccount(maskedEmail: "a•••@gmail.com"))
            #expect(!s.isSignedIn)
        }

        // MARK: Upload

        @Test func uploadSendsProfileProgressAndOnlyNewAttempts() async {
            let session = await signedInSession()
            let sync = SyncService(session: session, defaults: defaults, urlSession: StubServer.session())
            let profile = ChildProfile(name: "Leo", focusAreas: ["clear-speech"])
            let progress = SProgressStore(defaults: defaults)
            var attempts = [record(1), record(2)]

            #expect(await sync.upload(baseURL: base, profile: profile, progress: progress, attempts: attempts) == .uploaded(attempts: 2))
            let first = StubServer.requests.last!
            #expect(first.request.url?.absoluteString == "http://server.test/api/v1/children/import/")
            #expect(first.request.value(forHTTPHeaderField: "Authorization") == "Token tok123")
            let child = first.body["child"] as? [String: Any]
            #expect(child?["clientId"] as? String == profile.id.uuidString)
            #expect(child?["name"] as? String == "Leo")
            #expect((first.body["trials"] as? [[String: Any]])?.count == 2)
            let t = (first.body["trials"] as? [[String: Any]])?.first
            #expect(t?["targetWord"] as? String == "sun")
            #expect((t?["timestamp"] as? String)?.hasSuffix(".250Z") == true)

            attempts.append(record(3))
            #expect(await sync.upload(baseURL: base, profile: profile, progress: progress, attempts: attempts) == .uploaded(attempts: 1))
            #expect((StubServer.requests.last!.body["trials"] as? [[String: Any]])?.count == 1)
            keychain.delete()
        }

        @Test func failedUploadIsRetriedNextTime() async {
            let session = await signedInSession()
            let sync = SyncService(session: session, defaults: defaults, urlSession: StubServer.session())
            StubServer.answer = { _ in (500, [String: Any]()) }
            let attempts = [record(1)]
            if case .failed = await sync.upload(baseURL: base, profile: ChildProfile(), progress: SProgressStore(defaults: defaults), attempts: attempts) {} else { Issue.record("expected failure") }
            StubServer.answer = { _ in (200, [String: Any]()) }
            #expect(await sync.upload(baseURL: base, profile: ChildProfile(), progress: SProgressStore(defaults: defaults), attempts: attempts) == .uploaded(attempts: 1))
            keychain.delete()
        }

        @Test func rejectedTokenSignsOut() async {
            let session = await signedInSession()
            let sync = SyncService(session: session, defaults: defaults, urlSession: StubServer.session())
            StubServer.answer = { _ in (401, ["detail": "Invalid token."]) }
            #expect(await sync.upload(baseURL: base, profile: ChildProfile(), progress: SProgressStore(defaults: defaults), attempts: []) == .signedOut)
            #expect(!session.isSignedIn)
            #expect(keychain.read() == nil)
        }

        @Test func notSignedInSendsNothing() async {
            let s = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = SyncService(session: s, defaults: defaults, urlSession: StubServer.session())
            #expect(await sync.upload(baseURL: base, profile: ChildProfile(), progress: SProgressStore(defaults: defaults), attempts: [record(1)]) == .notSignedIn)
            #expect(StubServer.requests.isEmpty)
        }

        @Test func attemptsMissingTheWordAreNotSent() {
            #expect(SyncPayload.trial(from: record(1, word: nil)) == nil)
            #expect(SyncPayload.trial(from: record(1))?.targetWord == "sun")
        }

        // MARK: Restore

        @Test func restorePutsTheChildBackOnThePhone() async {
            let session = await signedInSession()
            let clientId = UUID()
            StubServer.answer = { _ in (200, [[
                "id": 7, "clientId": clientId.uuidString, "name": "Leo", "focusAreas": ["clear-speech"],
                "progress": [["sound": "s", "highestUnlockedLevel": 4,
                              "levelAccuracy": ["1": 0.9, "3": 0.8], "levelTrialCounts": ["1": 20, "3": 15]]],
            ] as [String: Any]]) }
            let sync = SyncService(session: session, defaults: defaults, urlSession: StubServer.session())
            let children = await sync.savedChildren(baseURL: base)
            #expect(StubServer.requests.last?.request.url?.absoluteString == "http://server.test/api/v1/children/")
            #expect(children?.count == 1)

            let profiles = ProfileStore(defaults: defaults)
            let progress = SProgressStore(defaults: defaults)
            SyncService.restore(children![0], into: profiles, progress: progress)
            #expect(profiles.profile?.id == clientId)
            #expect(profiles.profile?.name == "Leo")
            #expect(profiles.profile?.focusAreas == ["clear-speech"])
            #expect(progress.highestUnlockedLevel == 4)
            #expect(progress.levelAccuracy[3] == 0.8)
            #expect(progress.levelTrialCounts[1] == 20)
            keychain.delete()
        }

        @Test func restoreKeepsTheFurtherAlongProgressOnThePhone() {
            let progress = SProgressStore(defaults: defaults)
            progress.recordLevelCompletion(level: 1, correctFirstAttempts: 27, totalTrials: 30,
                                           trialThreshold: 10, accuracyThreshold: 0.8)
            progress.mergeRestored(highestUnlockedLevel: 1, levelAccuracy: [1: 0.5], levelTrialCounts: [1: 12])
            #expect(progress.levelAccuracy[1] == 0.9)          // 30 trials on the phone beat 12 from the server
            #expect(progress.highestUnlockedLevel == 2)        // never goes backwards
        }
    }
}
