import Foundation
import os
import Testing
@testable import BeemooArticulation

extension StubServerTests {
    /// Logging in on a phone that already has a child (roadmap R10, plan doc rule 6): the
    /// account's child replaces the phone's, with no merge; an empty account gets the phone's child.
    @MainActor
    @Suite(.serialized)
    struct LoginChildTests {
        let base = URL(string: "http://server.test")!
        let defaults: UserDefaults
        let keychain: KeychainStore
        let fileURL: URL
        /// AppSync holds these weakly (the app keeps them for its whole life), so the test keeps them too.
        let api = APIClient()
        let profiles: ProfileStore
        let progress: SProgressStore
        let attempts: TrialLogger

        init() {
            defaults = UserDefaults(suiteName: "beemoo.tests.\(UUID().uuidString)")!
            keychain = KeychainStore(service: "beemoo.tests.\(UUID().uuidString)", account: "token")
            fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("beemoo-tests-\(UUID().uuidString)").appendingPathComponent("trials.jsonl")
            profiles = ProfileStore(defaults: defaults)
            progress = SProgressStore(defaults: defaults)
            attempts = TrialLogger(fileURL: fileURL)
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        func record(_ n: Int) -> TrialRecord {
            TrialRecord(id: UUID(), screenId: n, activityId: "s-sound-level-1", concept: "s",
                        firstTry: true, attempts: 1, timestamp: Date(), stimulusId: "s-initial-sun",
                        targetWord: "sun", targetPosition: "initial", stimulusType: "word",
                        firstAttemptOutcome: "correct", retryPrompted: false, retryOutcome: nil, level: 1)
        }

        /// A phone with Mia at level 3 and two attempts, signed in to an account whose saved
        /// children are `saved`.
        func signIn(accountChildren saved: [[String: Any]], phoneChild: ChildProfile? = ChildProfile(name: "Mia")) async -> AppSync {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()),
                               signedTransactions: { [] })
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            if let phoneChild {
                profiles.save(phoneChild)
                progress.highestUnlockedLevel = 3
                attempts.log(record(1)); attempts.log(record(2))
            }
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "mom@example.com"]]) }
            _ = await session.verifyEmailCode(baseURL: base, email: "mom@example.com", code: "123456")
            StubServer.requests = []
            StubServer.answer = { request in
                request.url!.path.hasSuffix("/children") ? (200, saved as Any) : (200, [String: Any]() as Any)
            }
            return sync
        }

        func serverChild(_ clientId: String, name: String, level: Int) -> [String: Any] {
            ["id": 7, "clientId": clientId, "name": name, "focusAreas": ["clear-speech"],
             "progress": [["sound": "s", "highestUnlockedLevel": level, "levelAccuracy": ["1": 0.9],
                           "levelTrialCounts": ["1": 20]]]]
        }

        @Test func theAccountsChildReplacesADifferentPhoneChild() async {
            let leoID = UUID().uuidString
            let sync = await signIn(accountChildren: [serverChild(leoID, name: "Leo", level: 2)])
            #expect(await sync.afterAccountSignIn() == true)
            #expect(profiles.profile?.name == "Leo")
            #expect(profiles.profile?.id.uuidString == leoID)
            // Mia's level 3 and attempts don't carry over to Leo (no merge).
            #expect(progress.highestUnlockedLevel == 2)
            #expect(attempts.records().isEmpty)
        }

        @Test func theSameChildIsKept() async {
            let mia = ChildProfile(name: "Mia")
            let sync = await signIn(accountChildren: [serverChild(mia.id.uuidString, name: "Mia", level: 1)],
                                    phoneChild: mia)
            #expect(await sync.afterAccountSignIn() == false)
            #expect(profiles.profile?.id == mia.id)
            #expect(progress.highestUnlockedLevel == 3)
            #expect(attempts.records().count == 2)
        }

        @Test func anEmptyAccountGetsThePhonesChild() async {
            let sync = await signIn(accountChildren: [])
            #expect(await sync.afterAccountSignIn() == false)
            #expect(profiles.profile?.name == "Mia")
            #expect(attempts.records().count == 2)
            // afterAccountSignIn starts the upload in the background; wait for it (up to 3 s).
            func importRequest() -> (request: URLRequest, body: [String: Any])? {
                StubServer.requests.first { $0.request.url!.path.hasSuffix("/children/import") }
            }
            for _ in 0..<30 where importRequest() == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let imported = importRequest()
            #expect((imported?.body["child"] as? [String: Any])?["name"] as? String == "Mia")
        }

        @Test func signingOutWhileTheChildIsOnItsWayKeepsItOff() async {
            // Signed out while the account's child is still being fetched: the late answer
            // belongs to the old sign-in and must not put that child on the phone.
            let sync = await signIn(accountChildren: [], phoneChild: nil)
            let reached = OSAllocatedUnfairLock(initialState: false)
            let release = DispatchSemaphore(value: 0)
            let leo = serverChild(UUID().uuidString, name: "Leo", level: 4)
            StubServer.answer = { request in
                guard request.url!.path.hasSuffix("/children") else { return (200, [String: Any]() as Any) }
                reached.withLock { $0 = true }          // the request is on its way...
                _ = release.wait(timeout: .now() + 5)   // ...and held until the test has signed out
                return (200, [leo] as Any)
            }
            let signingIn = Task { await sync.afterAccountSignIn() }
            // Wait (without blocking) until the request has reached the server.
            var arrived = false
            for _ in 0..<100 where !arrived {
                arrived = reached.withLock { $0 }
                if !arrived { try? await Task.sleep(for: .milliseconds(20)) }
            }
            #expect(arrived)
            sync.session.forget()
            release.signal()
            #expect(await signingIn.value == false)
            #expect(profiles.profile == nil)
        }

        @Test func anEmptyPhoneGetsTheAccountsChild() async {
            let sync = await signIn(accountChildren: [serverChild(UUID().uuidString, name: "Leo", level: 4)],
                                    phoneChild: nil)
            #expect(await sync.afterAccountSignIn() == true)
            #expect(profiles.profile?.name == "Leo")
            #expect(progress.highestUnlockedLevel == 4)
        }
    }
}
