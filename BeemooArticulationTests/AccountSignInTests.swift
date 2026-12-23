import Foundation
import Testing
@testable import BeemooArticulation

/// Signing in (email code, Apple, Google), refreshing the account at launch, and the purchase tag,
/// against the stub server.
extension StubServerTests {
    @MainActor
    @Suite(.serialized)
    struct AccountSignInTests {
        let base = URL(string: "http://server.test")!
        let defaults: UserDefaults
        let keychain: KeychainStore

        init() {
            defaults = UserDefaults(suiteName: "beemoo.tests.\(UUID().uuidString)")!
            keychain = KeychainStore(service: "beemoo.tests.\(UUID().uuidString)", account: "token")
            StubServer.requests = []
            StubServer.answer = { _ in (200, [String: Any]()) }
        }

        func makeSession() -> BackendSession {
            BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session())
        }

        @Test func logInCodeSendsOnlyTheEmail() async {
            let s = makeSession()
            let result = await s.startEmailCode(baseURL: base, email: "mom@example.com")
            #expect(result == .ok)
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/email/start/")
            #expect(sent.body["email"] as? String == "mom@example.com")
            #expect(sent.body["password"] == nil)
            #expect(!s.isSignedIn)
        }

        @Test func badEmailShowsTheServersMessage() async {
            StubServer.answer = { _ in (400, ["email": ["Enter a valid email address."]]) }
            let result = await makeSession().startEmailCode(baseURL: base, email: "x@y")
            #expect(result == .refused("Enter a valid email address."))
        }

        // MARK: Create an account with email (password, then the emailed code)

        @Test func signUpSendsEmailPasswordCountryAndOptOutAndKeepsTheId() async {
            StubServer.answer = { _ in (200, ["sent": true, "expiresInMinutes": 15, "signupId": "id-123"]) }
            let s = makeSession()
            let result = await s.startEmailSignUp(baseURL: base, email: "mom@example.com", password: "Sunny-Snake-42",
                                                  country: "GB", marketingOptOut: true)
            #expect(result == .codeSent(signupId: "id-123"))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/email/signup/")
            #expect(sent.body["email"] as? String == "mom@example.com")
            #expect(sent.body["password"] as? String == "Sunny-Snake-42")
            #expect(sent.body["country"] as? String == "GB")
            #expect(sent.body["marketingOptOut"] as? Bool == true)
            #expect(!s.isSignedIn)   // not until the code
        }

        @Test func weakPasswordShowsAllTheServersReasons() async {
            StubServer.answer = { _ in (400, ["password": ["This password is too short.", "This password is too common."]]) }
            let result = await makeSession().startEmailSignUp(baseURL: base, email: "mom@example.com", password: "abc",
                                                              country: "US", marketingOptOut: false)
            #expect(result == .refused("This password is too short. This password is too common."))
        }

        @Test func emailThatCouldntBeSentSaysSo() async {
            StubServer.answer = { _ in (503, ["detail": "We couldn't send the email just now. Try again in a moment.",
                                              "code": "email_failed"]) }
            let result = await makeSession().startEmailSignUp(baseURL: base, email: "mom@example.com", password: "Sunny-Snake-42",
                                                              country: "US", marketingOptOut: false)
            #expect(result == .failed("We couldn't send the email just now. Try again in a moment."))
        }

        @Test func confirmingTheSignUpSendsCodeAndIdAndSignsIn() async {
            StubServer.answer = { _ in (201, ["token": "new-acct", "created": true,
                                              "account": ["type": "account", "email": "mom@example.com"]]) }
            let s = makeSession()
            let result = await s.confirmEmailSignUp(baseURL: base, email: "mom@example.com", code: "123456", signupId: "id-123")
            #expect(result == .signedIn(created: true))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/email/signup/confirm/")
            #expect(sent.body["code"] as? String == "123456")
            #expect(sent.body["signupId"] as? String == "id-123")
            #expect(s.email == "mom@example.com")
            #expect(keychain.read() == "new-acct")
        }

        // MARK: Log in with a password

        @Test func passwordLogInSignsIn() async {
            StubServer.answer = { _ in (200, ["token": "pw-acct", "account": ["type": "account", "email": "mom@example.com"]]) }
            let s = makeSession()
            let result = await s.signInWithPassword(baseURL: base, email: "mom@example.com", password: "Sunny-Snake-42")
            #expect(result == .signedIn(created: false))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/signin/")
            #expect(sent.body["password"] as? String == "Sunny-Snake-42")
            #expect(s.isSignedIn)
        }

        @Test func wrongPasswordShowsTheMessageNotTheCode() async {
            StubServer.answer = { _ in (400, ["detail": "That email or password isn't right.", "code": "invalid_credentials"]) }
            let s = makeSession()
            let result = await s.signInWithPassword(baseURL: base, email: "mom@example.com", password: "nope")
            #expect(result == .refused("That email or password isn't right."))
            #expect(!s.isSignedIn)
        }

        @Test func tooManyTriesShowsTheServersMessage() async {
            StubServer.answer = { _ in (429, ["detail": "Too many tries. Wait a few minutes and try again.", "code": "too_many_tries"]) }
            let result = await makeSession().signInWithPassword(baseURL: base, email: "mom@example.com", password: "x")
            #expect(result == .refused("Too many tries. Wait a few minutes and try again."))
        }

        // MARK: Forgot password

        @Test func forgotPasswordSendsACodeThenSetsTheNewPassword() async {
            let s = makeSession()
            #expect(await s.startPasswordReset(baseURL: base, email: "mom@example.com") == .ok)
            #expect(StubServer.requests.last!.request.url!.absoluteString == "http://server.test/api/v1/auth/password/reset/")
            StubServer.answer = { _ in (200, ["token": "reset-acct", "account": ["type": "account", "email": "mom@example.com"]]) }
            let result = await s.finishPasswordReset(baseURL: base, email: "mom@example.com", code: "123456",
                                                     newPassword: "Brand-New-Pass-77")
            #expect(result == .signedIn(created: false))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/password/reset/confirm/")
            #expect(sent.body["code"] as? String == "123456")
            #expect(sent.body["password"] as? String == "Brand-New-Pass-77")
            #expect(keychain.read() == "reset-acct")
        }

        @Test func aSignInAnswerWithoutATokenOrAccountKeepsNothing() async {
            for answer: [String: Any] in [["token": "", "account": ["email": "a@b.co"]], ["token": "t"], [:]] {
                StubServer.answer = { _ in (200, answer) }
                let s = makeSession()
                let result = await s.signInWithPassword(baseURL: base, email: "a@b.co", password: "Sunny-Snake-42")
                #expect(result == .failed("Something went wrong. Try again."))
                #expect(!s.isSignedIn)
                #expect(keychain.read() == nil)
            }
        }

        @Test func noConnectionSaysSo() async {
            StubServer.answer = { _ in (0, [String: Any]()) }
            let result = await makeSession().startPasswordReset(baseURL: base, email: "mom@example.com")
            if case .failed = result {} else { Issue.record("expected a failure, got \(result)") }
        }

        @Test func rightCodeSignsInAndRemembersTheEmail() async {
            // A log-in code only ever signs in to an existing account.
            StubServer.answer = { _ in (200, ["token": "acct-token", "created": false,
                                              "account": ["type": "account", "email": "mom@example.com"]]) }
            let s = makeSession()
            let result = await s.verifyEmailCode(baseURL: base, email: "mom@example.com", code: "123456")
            #expect(result == .signedIn(created: false))
            #expect(s.hasAccount)
            #expect(s.email == "mom@example.com")
            #expect(keychain.read() == "acct-token")
            // A fresh start of the app sees the same sign-in.
            let again = makeSession()
            #expect(again.hasAccount)
            #expect(again.email == "mom@example.com")
        }

        @Test func wrongCodeStaysSignedOut() async {
            StubServer.answer = { _ in (400, ["detail": "That code isn't right or has expired. Ask for a new one.",
                                              "code": "invalid_code"]) }
            let s = makeSession()
            let result = await s.verifyEmailCode(baseURL: base, email: "mom@example.com", code: "000000")
            #expect(result == .refused("That code isn't right or has expired. Ask for a new one."))
            #expect(!s.isSignedIn)
        }

        @Test func signOutForgetsTheEmail() async {
            StubServer.answer = { _ in (201, ["token": "acct-token", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (204, [String: Any]()) }
            await s.signOut(baseURL: base)
            #expect(!s.isSignedIn)
            #expect(s.email == nil)
            #expect(makeSession().email == nil)
        }

        // MARK: Sign in with Apple

        @Test func appleSignInSendsTokenAndNonceAndSignsIn() async {
            StubServer.answer = { _ in (201, ["token": "apple-acct", "created": true,
                                              "account": ["type": "account", "email": "x7@privaterelay.appleid.com"]]) }
            let s = makeSession()
            let result = await s.signInWithApple(baseURL: base, identityToken: "header.claims.sig", nonce: "n0nce",
                                                 country: "US", marketingOptOut: false)
            #expect(result == .signedIn(created: true))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/apple/")
            #expect(sent.body["identityToken"] as? String == "header.claims.sig")
            #expect(sent.body["nonce"] as? String == "n0nce")
            #expect(s.hasAccount)
            #expect(s.email == "x7@privaterelay.appleid.com")
        }

        @Test func appleSignInWithoutEmailShowsTheServersMessage() async {
            StubServer.answer = { _ in (400, ["detail": "Your Apple ID didn't share an email address. Use email sign-in instead.",
                                              "code": "no_email"]) }
            let s = makeSession()
            let result = await s.signInWithApple(baseURL: base, identityToken: "t", nonce: "n", country: "", marketingOptOut: false)
            #expect(result == .refused("Your Apple ID didn't share an email address. Use email sign-in instead."))
            #expect(!s.isSignedIn)
        }

        // MARK: Continue with Google

        @Test func googleSignInSendsTokenAndNonceAndSignsIn() async {
            StubServer.answer = { _ in (201, ["token": "google-acct", "created": true,
                                              "account": ["type": "account", "email": "dad@gmail.com"]]) }
            let s = makeSession()
            let result = await s.signInWithGoogle(baseURL: base, idToken: "g.claims.sig", nonce: "n0nce",
                                                  country: "US", marketingOptOut: false)
            #expect(result == .signedIn(created: true))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/google/")
            #expect(sent.body["idToken"] as? String == "g.claims.sig")
            #expect(sent.body["nonce"] as? String == "n0nce")
            #expect(s.email == "dad@gmail.com")
        }

        @Test func googleNotSetUpOnTheServerIsShown() async {
            StubServer.answer = { _ in (503, ["detail": "Google sign-in isn't set up yet.", "code": "not_configured"]) }
            let s = makeSession()
            let result = await s.signInWithGoogle(baseURL: base, idToken: "t", nonce: "n", country: "", marketingOptOut: false)
            #expect(result == .refused("Google sign-in isn't set up yet."))
            #expect(!s.isSignedIn)
        }

        // MARK: Remembering the Apple ID (to notice if the parent turns Sign in with Apple off)

        @Test func appleSignInRemembersTheAppleIDUntilSignOut() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.signInWithApple(baseURL: base, identityToken: "x", nonce: "n", country: "US",
                                        marketingOptOut: false, appleUserID: "001234.abcd")
            #expect(s.appleUserID == "001234.abcd")
            #expect(makeSession().appleUserID == "001234.abcd")
            StubServer.answer = { _ in (204, [String: Any]()) }
            await s.signOut(baseURL: base)
            #expect(s.appleUserID == nil)
            #expect(makeSession().appleUserID == nil)
        }

        @Test func otherSignInsForgetTheAppleID() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.signInWithApple(baseURL: base, identityToken: "x", nonce: "n", country: "US",
                                        marketingOptOut: false, appleUserID: "001234.abcd")
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            #expect(s.appleUserID == nil)
        }

        // MARK: Purchase tag (Apple's appAccountToken)

        static let tag = "6f1c2a8e-3b4d-4e5f-8a9b-0c1d2e3f4a5b"

        @Test func signInRemembersThePurchaseTagUntilSignOut() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co",
                                                                         "appAccountToken": Self.tag]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            #expect(s.appAccountToken == UUID(uuidString: Self.tag))
            #expect(makeSession().appAccountToken == UUID(uuidString: Self.tag))
            let before = StubServer.requests.count
            #expect(await s.purchaseTag(baseURL: base) == UUID(uuidString: Self.tag))
            #expect(StubServer.requests.count == before)   // already known: no server call
            StubServer.answer = { _ in (204, [String: Any]()) }
            await s.signOut(baseURL: base)
            #expect(s.appAccountToken == nil)
            #expect(makeSession().appAccountToken == nil)
        }

        @Test func noAccountMeansNoPurchaseTag() async {
            let s = makeSession()
            #expect(await s.purchaseTag(baseURL: base) == nil)
            #expect(StubServer.requests.isEmpty)
        }

        // MARK: Refreshing the account at launch (roadmap R6)

        @Test func refreshUpdatesEmailTagAndPremium() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "old@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "old@b.co", code: "123456")
            #expect(!s.accountPremium)
            StubServer.answer = { _ in (200, ["type": "account", "email": "new@b.co", "appAccountToken": Self.tag,
                                              "premium": ["active": true]] as [String: Any]) }
            #expect(await s.refreshAccount(baseURL: base) == .refreshed)
            let me = StubServer.requests.last!.request
            #expect(me.url!.absoluteString == "http://server.test/api/v1/auth/me/")
            #expect(me.value(forHTTPHeaderField: "Authorization") == "Token t1")
            #expect(s.email == "new@b.co")
            #expect(s.appAccountToken == UUID(uuidString: Self.tag))
            #expect(s.accountPremium)
            let again = makeSession()
            #expect(again.email == "new@b.co" && again.accountPremium)
        }

        @Test func refreshAfterTheServerDroppedTheSignInSignsOut() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (401, ["detail": "Invalid token."]) }
            #expect(await s.refreshAccount(baseURL: base) == .signedOut)
            #expect(!s.isSignedIn)
            #expect(s.email == nil)
            #expect(keychain.read() == nil)
        }

        @Test func refreshWhileUnreachableKeepsTheSignIn() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (500, [String: Any]()) }
            #expect(await s.refreshAccount(baseURL: base) == .unreachable)
            #expect(s.isSignedIn && s.email == "a@b.co")
        }

        @Test func aLeftoverNoAccountSignInIsDropped() {
            // A test phone signed in to the removed no-account storage before this update.
            keychain.save("old-apple-token")
            defaults.set("appleAccount", forKey: "beemoo.auth.accountType")
            let s = makeSession()
            #expect(!s.isSignedIn)
            #expect(keychain.read() == nil)
        }

        @Test func signInAnswerSetsPremium() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co",
                                                                         "premium": ["active": true]] as [String: Any]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            #expect(s.accountPremium)
            StubServer.answer = { _ in (204, [String: Any]()) }
            await s.signOut(baseURL: base)
            #expect(!s.accountPremium)
            #expect(!makeSession().accountPremium)
        }

        @Test func olderSignInAsksTheServerForTheTagOnce() async {
            // Signed in before tags existed: the sign-in answer had none.
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            #expect(s.appAccountToken == nil)
            StubServer.answer = { _ in (200, ["type": "account", "email": "a@b.co", "appAccountToken": Self.tag]) }
            #expect(await s.purchaseTag(baseURL: base) == UUID(uuidString: Self.tag))
            let me = StubServer.requests.last!.request
            #expect(me.url!.absoluteString == "http://server.test/api/v1/auth/me/")
            #expect(me.value(forHTTPHeaderField: "Authorization") == "Token t1")
            let count = StubServer.requests.count
            #expect(await s.purchaseTag(baseURL: base) == UUID(uuidString: Self.tag))
            #expect(StubServer.requests.count == count)
            #expect(makeSession().appAccountToken == UUID(uuidString: Self.tag))
        }

        @Test func serverUnreachableMeansAnUntaggedPurchase() async {
            StubServer.answer = { _ in (200, ["token": "t1", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (500, [String: Any]()) }
            #expect(await s.purchaseTag(baseURL: base) == nil)
        }
    }
}
