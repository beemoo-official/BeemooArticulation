import Foundation
import Testing
@testable import BeemooArticulation

/// Email-code sign-in and linking the Apple account, against the stub server.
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
            BackendSession(keychain: keychain, defaults: defaults, urlSession: StubServer.session(),
                           appTransaction: { "signed.jws.value" })
        }

        @Test func startSendsEmailCountryAndOptOut() async {
            let s = makeSession()
            let result = await s.startEmailCode(baseURL: base, email: "mom@example.com", country: "GB", marketingOptOut: true)
            #expect(result == .ok)
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/email/start/")
            #expect(sent.body["email"] as? String == "mom@example.com")
            #expect(sent.body["country"] as? String == "GB")
            #expect(sent.body["marketingOptOut"] as? Bool == true)
            #expect(!s.isSignedIn)
        }

        @Test func badEmailShowsTheServersMessage() async {
            StubServer.answer = { _ in (400, ["email": ["Enter a valid email address."]]) }
            let result = await makeSession().startEmailCode(baseURL: base, email: "x@y", country: "", marketingOptOut: false)
            #expect(result == .refused("Enter a valid email address."))
        }

        @Test func rightCodeSignsInAndRemembersTheEmail() async {
            StubServer.answer = { _ in (201, ["token": "acct-token", "created": true,
                                              "account": ["type": "account", "email": "mom@example.com"]]) }
            let s = makeSession()
            let result = await s.verifyEmailCode(baseURL: base, email: "mom@example.com", code: "123456")
            #expect(result == .signedIn(created: true))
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

        @Test func linkSendsTheAppleProofWithTheAccountToken() async {
            StubServer.answer = { _ in (201, ["token": "acct-token", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (200, ["moved": true]) }
            let result = await s.linkAppleAccount(baseURL: base)
            #expect(result == .linked(moved: true))
            let sent = StubServer.requests.last!
            #expect(sent.request.url!.absoluteString == "http://server.test/api/v1/auth/apple-account/link/")
            #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Token acct-token")
            #expect(sent.body["appTransaction"] as? String == "signed.jws.value")
        }

        @Test func linkToAnotherAccountIsReported() async {
            StubServer.answer = { _ in (201, ["token": "acct-token", "account": ["type": "account", "email": "a@b.co"]]) }
            let s = makeSession()
            _ = await s.verifyEmailCode(baseURL: base, email: "a@b.co", code: "123456")
            StubServer.answer = { _ in (409, ["code": "linked_to_account", "linkedAccount": "d•••@example.com"]) }
            #expect(await s.linkAppleAccount(baseURL: base) == .linkedToAnotherAccount(maskedEmail: "d•••@example.com"))
        }

        @Test func appleAccountSignInCannotLink() async {
            StubServer.answer = { _ in (201, ["token": "tok", "account": ["type": "appleAccount"]]) }
            let s = makeSession()
            _ = await s.signInWithAppleAccount(baseURL: base)
            StubServer.requests = []
            #expect(!s.hasAccount)
            if case .failed = await s.linkAppleAccount(baseURL: base) {} else { Issue.record("should refuse") }
            #expect(StubServer.requests.isEmpty)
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
    }
}
