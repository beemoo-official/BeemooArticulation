import Foundation
import Testing
@testable import BeemooArticulation

extension StubServerTests {
    /// "Delete my child's data": server first, then this device; nothing deleted if the server fails.
    @MainActor
    @Suite(.serialized)
    struct DeleteChildDataTests {
        let defaults: UserDefaults
        let keychain: KeychainStore
        let fileURL: URL
        /// AppSync holds these weakly (the app keeps them for its whole life), so the test keeps them too.
        let api = APIClient()

        init() {
            defaults = UserDefaults(suiteName: "beemoo.tests.\(UUID().uuidString)")!
            keychain = KeychainStore(service: "beemoo.tests.\(UUID().uuidString)", account: "token")
            fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("beemoo-tests-\(UUID().uuidString)").appendingPathComponent("trials.jsonl")
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        func record(_ n: Int) -> TrialRecord {
            TrialRecord(id: UUID(), screenId: n, activityId: "s-sound-level-1", concept: "s",
                        firstTry: true, attempts: 1, timestamp: Date(), stimulusId: "s-initial-sun",
                        targetWord: "sun", targetPosition: "initial", stimulusType: "word",
                        firstAttemptOutcome: "correct", retryPrompted: false, retryOutcome: nil, level: 1)
        }

        /// A signed-in phone with Leo, level 3 and two attempts.
        func setUp() async -> (AppSync, ProfileStore, SProgressStore, TrialLogger, UUID) {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            StubServer.answer = { _ in (200, ["token": "t", "account": ["type": "account", "email": "a@b.co"]]) }
            _ = await session.verifyEmailCode(baseURL: URL(string: "http://server.test")!, email: "a@b.co", code: "123456")
            StubServer.requests = []
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()))
            let profiles = ProfileStore(defaults: defaults)
            let leo = ChildProfile(name: "Leo", focusAreas: ["clear-speech"])
            profiles.save(leo)
            let progress = SProgressStore(defaults: defaults)
            progress.highestUnlockedLevel = 3
            let attempts = TrialLogger(fileURL: fileURL)
            attempts.log(record(1)); attempts.log(record(2))
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            return (sync, profiles, progress, attempts, leo.id)
        }

        /// After a purchase the subscription is recorded for the account before the child is uploaded.
        @Test func purchaseIsRecordedBeforeTheChildIsUploaded() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            defer { withExtendedLifetime((profiles, progress, attempts)) {} }  // AppSync holds these weakly
            StubServer.answer = { _ in (200, ["premium": ["active": true], "id": 1, "clientId": UUID().uuidString,
                                              "name": "Leo", "focusAreas": [], "progress": [] as [Any]] as [String: Any]) }
            await sync.recordPurchase(signedTransaction: "signed.purchase")
            let paths = StubServer.requests.map { $0.request.url!.path }
            let purchase = paths.firstIndex { $0.hasSuffix("/purchases/apple") }
            let firstChildCall = paths.firstIndex { $0.contains("/children") }
            #expect(purchase != nil)
            #expect(firstChildCall != nil)
            if let purchase, let firstChildCall { #expect(purchase < firstChildCall) }
        }

        @Test func deletesOnTheServerThenThePhone() async {
            let (sync, profiles, progress, attempts, leoID) = await setUp()
            StubServer.answer = { _ in (204, [String: Any]()) }
            #expect(await sync.deleteChildData() == .deleted)
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.path.hasSuffix("/api/v1/children/delete"))
            #expect(sent.body["clientId"] as? String == leoID.uuidString)
            #expect(profiles.profile == nil)
            #expect(progress.highestUnlockedLevel == 1)
            #expect(attempts.records().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: fileURL.path))
            // Still signed in: only the child's data goes, not the account.
            #expect(sync.session.isSignedIn)
            // A fresh start of the app finds nothing either.
            #expect(SProgressStore(defaults: defaults).highestUnlockedLevel == 1)
            #expect(TrialLogger(fileURL: fileURL).records().isEmpty)
            // The next launch mustn't bring another saved child back to this phone...
            #expect(profiles.childDeletedHere)
            #expect(ProfileStore(defaults: defaults).childDeletedHere)
            // ...until a new child is set up.
            profiles.save(ChildProfile(name: "Mia"))
            #expect(!profiles.childDeletedHere)
        }

        @Test func launchAfterADeleteDoesNotBringAChildBack() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            defer { withExtendedLifetime((progress, attempts)) {} }  // AppSync holds these weakly
            StubServer.answer = { _ in (204, [String: Any]()) }
            _ = await sync.deleteChildData()
            // The server still has another child for this account (e.g. from another phone).
            StubServer.answer = { request in
                let saved: [[String: Any]] = [["id": 7, "clientId": UUID().uuidString, "name": "Old",
                                               "focusAreas": [String](), "progress": [[String: Any]]()]]
                return request.url!.path.hasSuffix("/children") ? (200, saved as Any) : (200, [String: Any]() as Any)
            }
            #expect(await sync.onLaunch() == false)
            #expect(profiles.profile == nil)
        }

        @Test func newPhoneStillGetsTheSavedChildBack() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            defer { withExtendedLifetime((progress, attempts)) {} }  // AppSync holds these weakly
            profiles.reset()  // an empty phone that never deleted anything (a new phone)
            StubServer.answer = { request in
                let saved: [[String: Any]] = [["id": 7, "clientId": UUID().uuidString, "name": "Old",
                                               "focusAreas": [String](), "progress": [[String: Any]]()]]
                return request.url!.path.hasSuffix("/children") ? (200, saved as Any) : (200, [String: Any]() as Any)
            }
            #expect(await sync.onLaunch() == true)
            #expect(profiles.profile?.name == "Old")
        }

        @Test func serverFailureDeletesNothing() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            StubServer.answer = { _ in (500, [String: Any]()) }
            guard case .failed = await sync.deleteChildData() else { Issue.record("should fail"); return }
            #expect(profiles.profile?.name == "Leo")
            #expect(progress.highestUnlockedLevel == 3)
            #expect(attempts.records().count == 2)
        }

        @Test func notSignedInDeletesFromThePhoneOnly() async {
            let session = BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
            let sync = AppSync(session: session,
                               service: SyncService(session: session, defaults: defaults, urlSession: StubServer.session()))
            let profiles = ProfileStore(defaults: defaults)
            profiles.save(ChildProfile(name: "Leo"))
            let progress = SProgressStore(defaults: defaults)
            let attempts = TrialLogger(fileURL: fileURL)
            attempts.log(record(1))
            sync.attach(apiClient: api, profiles: profiles, progress: progress, attempts: attempts)
            UserDefaults.standard.set(false, forKey: AppSync.treatAsSubscribedKey)
            #expect(await sync.deleteChildData() == .deleted)
            #expect(profiles.profile == nil)
            #expect(attempts.records().isEmpty)
            #expect(!StubServer.requests.contains { $0.request.url!.path.contains("children/delete") })
        }

        // MARK: Delete my account

        @Test func deleteAccountClearsServerSignInAndPhone() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            StubServer.answer = { _ in (204, [String: Any]()) }
            #expect(await sync.deleteAccount() == .deleted)
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.path.hasSuffix("/api/v1/auth/delete-account"))
            #expect(sent.body["confirm"] as? Bool == true)
            #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Token t")
            #expect(!sync.session.isSignedIn)
            #expect(sync.session.email == nil)
            #expect(profiles.profile == nil)
            #expect(progress.highestUnlockedLevel == 1)
            #expect(attempts.records().isEmpty)
        }

        @Test func deleteAccountAsksToSignInAgainWhenTheServerWantsIt() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            StubServer.answer = { _ in (403, ["detail": "Sign in again to delete your account.",
                                              "code": "reauthentication_required"]) }
            #expect(await sync.deleteAccount() == .needsSignIn)
            #expect(sync.session.isSignedIn)
            #expect(profiles.profile?.name == "Leo")
            #expect(progress.highestUnlockedLevel == 3)
            #expect(attempts.records().count == 2)
        }

        // MARK: Sign out (roadmap R11)

        @Test func signOutSavesFirstThenClearsThePhone() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            UserDefaults.standard.set(false, forKey: AppSync.treatAsSubscribedKey)
            StubServer.answer = { _ in (200, [String: Any]()) }
            #expect(await sync.signOut() == .signedOut)
            let paths = StubServer.requests.map { $0.request.url!.path }
            let upload = paths.firstIndex { $0.hasSuffix("/children/import") }
            let signOut = paths.firstIndex { $0.hasSuffix("/auth/signout") }
            #expect(upload != nil && signOut != nil)
            if let upload, let signOut { #expect(upload < signOut) }
            #expect(!sync.session.isSignedIn)
            #expect(profiles.profile == nil)
            #expect(!profiles.childDeletedHere)
            #expect(progress.highestUnlockedLevel == 1)
            #expect(attempts.records().isEmpty)
            #expect(sync.accountCheck == nil)   // free phone: back to "Hi! I'm Beemoo"
        }

        @Test func signOutThatCantSaveChangesNothing() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            StubServer.answer = { _ in (500, [String: Any]()) }
            #expect(await sync.signOut() == .failed)
            #expect(sync.session.isSignedIn)
            #expect(profiles.profile?.name == "Leo")
            #expect(progress.highestUnlockedLevel == 3)
            #expect(attempts.records().count == 2)
            #expect(!StubServer.requests.contains { $0.request.url!.path.hasSuffix("/auth/signout") })
        }

        @Test func signOutOnAPayingPhoneGoesToTheAccountCheck() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            defer { withExtendedLifetime((profiles, progress, attempts)) {} }  // AppSync holds these weakly
            StubServer.answer = { _ in (200, [String: Any]()) }
            UserDefaults.standard.set(true, forKey: AppSync.treatAsSubscribedKey)
            #expect(await sync.signOut() == .signedOut)
            UserDefaults.standard.set(false, forKey: AppSync.treatAsSubscribedKey)
            #expect(sync.accountCheck == .createAccount)
        }

        @Test func emailIsMaskedLikeTheServerDoes() {
            #expect(BackendSession.mask("mom@gmail.com") == "m•••@gmail.com")
            #expect(BackendSession.mask("x7@privaterelay.appleid.com") == "x•••@privaterelay.appleid.com")
            #expect(BackendSession.mask("not-an-email") == "not-an-email")
        }

        @Test func deleteAccountFailureKeepsEverything() async {
            let (sync, profiles, progress, attempts, _) = await setUp()
            StubServer.answer = { _ in (500, [String: Any]()) }
            guard case .failed = await sync.deleteAccount() else { Issue.record("should fail"); return }
            #expect(sync.session.isSignedIn)
            #expect(profiles.profile?.name == "Leo")
            #expect(progress.highestUnlockedLevel == 3)
            #expect(attempts.records().count == 2)
        }
    }
}
