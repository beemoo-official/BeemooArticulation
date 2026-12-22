import Foundation
import Testing
@testable import BeemooArticulation

extension StubServerTests {
    /// Keeping devices in step (roadmap R12, plan doc rule 10): a signed-in device brings in the
    /// same child's progress from the account; whichever is further along wins, per level.
    @MainActor
    @Suite(.serialized)
    struct ProgressPullTests {
        let base = URL(string: "http://server.test")!
        let defaults: UserDefaults
        let keychain: KeychainStore
        /// AppSync holds these weakly (the app keeps them for its whole life), so the test keeps them too.
        let api = APIClient()
        let profiles: ProfileStore
        let progress: SProgressStore
        let attempts: TrialLogger
        let leo = ChildProfile(name: "Leo")

        init() {
            defaults = UserDefaults(suiteName: "beemoo.tests.\(UUID().uuidString)")!
            keychain = KeychainStore(service: "beemoo.tests.\(UUID().uuidString)", account: "token")
            profiles = ProfileStore(defaults: defaults)
            progress = SProgressStore(defaults: defaults)
            attempts = TrialLogger(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("beemoo-tests-\(UUID().uuidString)").appendingPathComponent("trials.jsonl"))
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        /// Leo at level 3 on this device; the account's saved children are `saved`.
        func setUp(saved: [[String: Any]], signedIn: Bool = true) async -> AppSync {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()),
                               signedTransactions: { [] })
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            profiles.save(leo)
            progress.highestUnlockedLevel = 3
            if signedIn {
                StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "mom@example.com"]]) }
                _ = await session.verifyEmailCode(baseURL: base, email: "mom@example.com", code: "123456")
            }
            StubServer.requests = []
            StubServer.answer = { request in
                request.url!.path.hasSuffix("/children") ? (200, saved as Any) : (200, [String: Any]() as Any)
            }
            return sync
        }

        func child(_ id: UUID, level: Int) -> [String: Any] {
            ["id": 7, "clientId": id.uuidString, "name": "Leo", "focusAreas": ["clear-speech"],
             "progress": [["sound": "s", "highestUnlockedLevel": level, "levelAccuracy": ["4": 0.8],
                           "levelTrialCounts": ["4": 20]]]]
        }

        func childRequests() -> Int { StubServer.requests.filter { $0.request.url!.path.hasSuffix("/children") }.count }

        @Test func newerProgressFromAnotherDeviceComesIn() async {
            let sync = await setUp(saved: [child(leo.id, level: 5)])
            #expect(await sync.pullProgress())
            #expect(progress.highestUnlockedLevel == 5)
            #expect(progress.levelTrialCounts[4] == 20)
        }

        @Test func nothingGoesBackwards() async {
            let sync = await setUp(saved: [child(leo.id, level: 2)])
            await sync.pullProgress()
            #expect(progress.highestUnlockedLevel == 3)
        }

        @Test func aDifferentChildIsIgnored() async {
            let sync = await setUp(saved: [child(UUID(), level: 7)])
            await sync.pullProgress()
            #expect(progress.highestUnlockedLevel == 3)
            #expect(profiles.profile?.id == leo.id)
        }

        @Test func signedOutDevicesDontAsk() async {
            let sync = await setUp(saved: [child(leo.id, level: 5)], signedIn: false)
            #expect(await sync.pullProgress() == false)
            await sync.appBecameActive()
            #expect(StubServer.requests.isEmpty)
            #expect(progress.highestUnlockedLevel == 3)
        }

        @Test func comingBackTwiceQuicklyAsksOnce() async {
            let sync = await setUp(saved: [child(leo.id, level: 5)])
            await sync.appBecameActive()
            await sync.appBecameActive()
            #expect(childRequests() == 1)
            #expect(progress.highestUnlockedLevel == 5)
        }

        @Test func launchBringsInNewerProgress() async {
            let sync = await setUp(saved: [child(leo.id, level: 6)])
            #expect(await sync.onLaunch() == false)   // nothing restored: the phone already had Leo
            #expect(progress.highestUnlockedLevel == 6)
        }
    }
}
