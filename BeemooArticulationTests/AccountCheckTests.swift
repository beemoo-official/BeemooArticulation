import Foundation
import Testing
@testable import BeemooArticulation

extension StubServerTests {
    /// The account check at launch (roadmap R7): a paying Apple ID with nobody signed in needs a
    /// Beemoo account first, with the pointer screen when the subscription already has one.
    @MainActor
    @Suite(.serialized)
    struct AccountCheckTests {
        let defaults: UserDefaults
        let keychain: KeychainStore
        /// AppSync holds these weakly (the app keeps them for its whole life), so the test keeps them too.
        let api = APIClient()
        let profiles: ProfileStore
        let progress: SProgressStore
        let attempts: TrialLogger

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

        func makeSync(transactions: [String] = ["signed.subscription"]) -> AppSync {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()),
                               signedTransactions: { transactions })
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            return sync
        }

        /// Runs `body` as if this phone's Apple ID pays (or not).
        func subscribed(_ yes: Bool, _ body: () async -> Void) async {
            UserDefaults.standard.set(yes, forKey: AppSync.treatAsSubscribedKey)
            await body()
            UserDefaults.standard.set(false, forKey: AppSync.treatAsSubscribedKey)
        }

        @Test func noSubscriptionMeansNoCheck() async {
            let sync = makeSync()
            await subscribed(false) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == nil)
            #expect(StubServer.requests.isEmpty)
        }

        @Test func subscriptionAlreadyUsedByAnAccountShowsThePointer() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["account": "m•••@example.com"]) }
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == .pointer(maskedEmail: "m•••@example.com"))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.path.hasSuffix("/api/v1/purchases/apple/account"))
            #expect(sent.body["signedTransaction"] as? String == "signed.subscription")
            #expect(sent.request.value(forHTTPHeaderField: "Authorization") == nil)
        }

        @Test func noAccountYetAsksToCreateOne() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == .createAccount)
        }

        @Test func serverTroubleStillAsksForAnAccount() async {
            let sync = makeSync()
            StubServer.answer = { _ in (500, [String: Any]()) }
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == .createAccount)
        }

        @Test func noSignedProofOnThePhoneAsksToCreateOne() async {
            let sync = makeSync(transactions: [])
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == .createAccount)
            #expect(StubServer.requests.isEmpty)
        }

        // Right after "Try It FREE!": the purchase itself means an account is needed, even when
        // StoreKit's list of what this Apple ID owns comes back empty (it did, and the account
        // screens were skipped).
        @Test func aPurchaseJustMadeNeedsAnAccountEvenIfStoreKitSaysNothing() async {
            let sync = makeSync(transactions: [])
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            await subscribed(false) { await sync.runAccountCheck(justPurchased: "signed.new") }
            #expect(sync.accountCheck == .createAccount)
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.path.hasSuffix("/api/v1/purchases/apple/account"))
            #expect(sent.body["signedTransaction"] as? String == "signed.new")
        }

        @Test func aPurchaseJustMadeNeedsAnAccountEvenIfTheServerIsDown() async {
            let sync = makeSync(transactions: [])
            StubServer.answer = { _ in (500, [String: Any]()) }
            await subscribed(false) { await sync.runAccountCheck(justPurchased: "signed.new") }
            #expect(sync.accountCheck == .createAccount)
        }

        @Test func aPurchaseJustMadeIsLinkedToTheAccountOnceSignedIn() async {
            let sync = makeSync(transactions: [])
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            await subscribed(false) { await sync.runAccountCheck(justPurchased: "signed.new") }
            StubServer.answer = { request in
                request.url!.path.hasSuffix("/children") ? (200, [Any]() as Any)
                    : (200, ["token": "t1", "premium": ["active": true],
                             "account": ["type": "account", "email": "a@b.co"]] as Any)
            }
            _ = await sync.session.verifyEmailCode(baseURL: URL(string: "http://server.test")!, email: "a@b.co", code: "123456")
            StubServer.requests = []
            await sync.afterAccountSignIn()
            let recorded = StubServer.requests.first { $0.request.url!.path.hasSuffix("/api/v1/purchases/apple") }
            #expect(recorded?.body["signedTransaction"] as? String == "signed.new")
            #expect(sync.accountCheck == nil)
        }

        @Test func signedInPhonesSkipTheCheck() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            _ = await sync.session.verifyEmailCode(baseURL: URL(string: "http://server.test")!, email: "a@b.co", code: "123456")
            StubServer.requests = []
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck == nil)
            #expect(StubServer.requests.isEmpty)
        }

        /// After "Try It FREE!": setup saves the child just before the account screens appear
        /// (roadmap R8), so closing the app there loses nothing.
        @Test func setupIsSavedJustBeforeTheAccountScreens() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["account": NSNull()]) }
            var savedWhileCheckWas: AppSync.AccountCheck?? = .none
            await subscribed(true) {
                await sync.runAccountCheck(beforeShowing: { savedWhileCheckWas = .some(sync.accountCheck) })
            }
            #expect(savedWhileCheckWas == .some(nil))          // saved first...
            #expect(sync.accountCheck == .createAccount)      // ...then the screens
        }

        @Test func noAccountNeededMeansNothingExtraRuns() async {
            let sync = makeSync()
            var ran = false
            await subscribed(false) { await sync.runAccountCheck(beforeShowing: { ran = true }) }
            #expect(!ran)
            #expect(sync.accountCheck == nil)
        }

        @Test func signingInClearsTheCheck() async {
            let sync = makeSync()
            StubServer.answer = { _ in (200, ["account": "m•••@example.com"]) }
            await subscribed(true) { await sync.runAccountCheck() }
            #expect(sync.accountCheck != nil)
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "mom@example.com"]]) }
            _ = await sync.session.verifyEmailCode(baseURL: URL(string: "http://server.test")!,
                                                   email: "mom@example.com", code: "123456")
            StubServer.answer = { _ in (200, [String: Any]()) }
            await subscribed(true) { _ = await sync.afterAccountSignIn() }
            #expect(sync.accountCheck == nil)
        }
    }
}
