import Foundation
import Testing
@testable import BeemooArticulation

extension StubServerTests {
    /// Found in the simulator edge-case run (Dec 22, 2026):
    /// - F7: "Sign in again" before Delete my account must not switch the device to another account.
    /// - F8: coming back to the app notices an account deleted or signed out on another device,
    ///   and runs the account check like a launch does.
    @MainActor
    @Suite(.serialized)
    struct ConfirmIdentityAndReturnTests {
        let base = URL(string: "http://server.test")!
        let defaults: UserDefaults
        let keychain: KeychainStore
        /// AppSync holds these weakly (the app keeps them for its whole life), so the test keeps them too.
        let api = APIClient()
        let profiles: ProfileStore
        let progress: SProgressStore
        let attempts: TrialLogger
        let leo = ChildProfile(name: "Leo")
        let momTag = UUID()
        let dadTag = UUID()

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

        func makeSync() -> AppSync {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()),
                               signedTransactions: { ["signed.subscription"] })
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            profiles.save(leo)
            return sync
        }

        /// Signs `sync` in by email code as `email`, with purchase tag `tag` (nil: none sent).
        func signIn(_ sync: AppSync, as email: String, token: String, tag: UUID?) async {
            var account: [String: Any] = ["type": "account", "email": email]
            if let tag { account["appAccountToken"] = tag.uuidString }
            StubServer.answer = { _ in (200, ["token": token, "account": account]) }
            _ = await sync.session.verifyEmailCode(baseURL: base, email: email, code: "123456")
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        func subscribed(_ yes: Bool, _ body: () async -> Void) async {
            UserDefaults.standard.set(yes, forKey: AppSync.treatAsSubscribedKey)
            await body()
            UserDefaults.standard.set(false, forKey: AppSync.treatAsSubscribedKey)
        }

        // MARK: F7 — "Sign in again"

        @Test func theSameAccountKeepsTheNewSignIn() async {
            let sync = makeSync()
            await signIn(sync, as: "mom@example.com", token: "t1", tag: momTag)
            let before = sync.session.savedSignIn!
            await signIn(sync, as: "mom@example.com", token: "t2", tag: momTag)
            StubServer.requests = []
            #expect(await sync.confirmIdentity(previous: before) == .sameAccount)
            #expect(sync.session.token == "t2")          // the fresh sign-in the server asked for
            #expect(StubServer.requests.isEmpty)
        }

        @Test func aDifferentAccountIsUndoneAndNothingElseChanges() async {
            let sync = makeSync()
            progress.highestUnlockedLevel = 3
            await signIn(sync, as: "mom@example.com", token: "t1", tag: momTag)
            let before = sync.session.savedSignIn!
            await signIn(sync, as: "dad@example.com", token: "t2", tag: dadTag)
            StubServer.requests = []
            #expect(await sync.confirmIdentity(previous: before) == .differentAccount)
            // Back to mom's sign-in, on the device and in its saved state.
            #expect(sync.session.token == "t1")
            #expect(sync.session.email == "mom@example.com")
            #expect(sync.session.appAccountToken == momTag)
            #expect(BackendSession(keychain: keychain, defaults: defaults).token == "t1")
            // Dad's new sign-in was signed out on the server; nothing else was asked or sent.
            #expect(StubServer.requests.count == 1)
            let sent = StubServer.requests[0].request
            #expect(sent.url!.path.hasSuffix("/auth/signout"))
            #expect(sent.value(forHTTPHeaderField: "Authorization") == "Token t2")
            // The child and progress stay.
            #expect(profiles.profile?.id == leo.id)
            #expect(progress.highestUnlockedLevel == 3)
        }

        @Test func withoutPurchaseTagsTheEmailDecides() async {
            let sync = makeSync()
            await signIn(sync, as: "mom@example.com", token: "t1", tag: nil)
            let before = sync.session.savedSignIn!
            await signIn(sync, as: "Mom@Example.com", token: "t2", tag: nil)
            #expect(await sync.confirmIdentity(previous: before) == .sameAccount)
        }

        // MARK: F8 — coming back to the app

        @Test func comingBackAfterTheAccountWasDeletedElsewhereAsksForAnAccount() async {
            let sync = makeSync()
            await signIn(sync, as: "dad@example.com", token: "t1", tag: dadTag)
            StubServer.requests = []
            StubServer.answer = { request in
                if request.url!.path.hasSuffix("/auth/me") { return (401, [String: Any]()) }
                if request.url!.path.hasSuffix("/purchases/apple/account") { return (200, ["account": "m•••@example.com"]) }
                return (200, [String: Any]())
            }
            await subscribed(true) { await sync.appBecameActive() }
            #expect(!sync.session.isSignedIn)
            #expect(sync.accountCheck == .pointer(maskedEmail: "m•••@example.com"))
            // No progress fetch or upload with a dead sign-in.
            #expect(!StubServer.requests.contains { $0.request.url!.path.hasSuffix("/children") })
            #expect(profiles.profile?.id == leo.id)      // the child stays on the phone, as at launch
        }

        @Test func comingBackSignedInStillFetchesProgress() async {
            let sync = makeSync()
            await signIn(sync, as: "mom@example.com", token: "t1", tag: momTag)
            StubServer.requests = []
            StubServer.answer = { request in
                request.url!.path.hasSuffix("/children") ? (200, [] as Any) : (200, [String: Any]() as Any)
            }
            await sync.appBecameActive()
            #expect(sync.session.isSignedIn)
            #expect(sync.accountCheck == nil)
            #expect(StubServer.requests.first?.request.url!.path.hasSuffix("/auth/me") == true)
            #expect(StubServer.requests.contains { $0.request.url!.path.hasSuffix("/children") })
        }

        @Test func comingBackWhileTheServerIsDownChangesNothing() async {
            let sync = makeSync()
            StubServer.answer = { _ in (503, [String: Any]()) }
            await subscribed(true) { await sync.appBecameActive() }
            #expect(sync.accountCheck == nil)
        }

        @Test func comingBackOnAPayingPhoneWithNobodySignedInAsksOnceTheServerAnswers() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            await subscribed(true) { await sync.appBecameActive() }
            #expect(sync.accountCheck == .createAccount)
        }

        @Test func comingBackDuringSetupLeavesTheCheckToSetup() async {
            let sync = makeSync()
            profiles.reset()
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            await subscribed(true) { await sync.appBecameActive() }
            #expect(sync.accountCheck == nil)
            #expect(StubServer.requests.isEmpty)
        }
    }
}
