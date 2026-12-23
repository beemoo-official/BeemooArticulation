import Foundation
import StoreKit
import UIKit

/// Which Beemoo account this device is signed in to, if any. Every sign-in is a Beemoo account
/// with an email (Apple, Google or an email code); there is no storage without one (plan doc,
/// "Account and subscription model").
@Observable
final class BackendSession {
    private(set) var token: String?
    /// The Beemoo account's email.
    private(set) var email: String?
    /// The email with most of it hidden, e.g. "m•••@gmail.com" (as the server shows it).
    var maskedEmail: String? { email.map(Self.mask) }

    nonisolated static func mask(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), at > email.startIndex else { return email }
        return "\(email[email.startIndex])•••\(email[at...])"
    }
    var isSignedIn: Bool { token != nil }
    /// Apple's id for the person, when this sign-in was made with Sign in with Apple (nil
    /// otherwise). Used to ask Apple at launch whether they still allow Beemoo.
    private(set) var appleUserID: String?
    /// Signed in to a Beemoo account (the same as `isSignedIn`; kept for the screens that read it).
    var hasAccount: Bool { isSignedIn }
    /// What the server last said about the account's subscriptions (any linked one active). The
    /// device's own Apple ID is checked separately with StoreKit.
    private(set) var accountPremium: Bool
    /// The account's purchase tag from the server. Handed to Apple with each purchase (StoreKit's
    /// `appAccountToken`), so the signed purchase says which Beemoo account bought it.
    private(set) var appAccountToken: UUID?

    private let keychain: KeychainStore
    private let defaults: UserDefaults
    private let urlSession: URLSession
    /// Only read to clear sign-ins left from the removed no-account storage ("appleAccount").
    private static let accountTypeKey = "beemoo.auth.accountType"
    private static let premiumKey = "beemoo.auth.accountPremium"
    private static let emailKey = "beemoo.auth.email"
    private static let appleUserIDKey = "beemoo.auth.appleUserID"
    private static let appAccountTokenKey = "beemoo.auth.appAccountToken"

    init(keychain: KeychainStore = .signInToken,
         defaults: UserDefaults = .standard,
         urlSession: URLSession = .shared) {
        self.keychain = keychain
        self.defaults = defaults
        self.urlSession = urlSession
        let saved = keychain.read()
        self.token = saved
        self.email = saved == nil ? nil : defaults.string(forKey: Self.emailKey)
        self.appleUserID = saved == nil ? nil : defaults.string(forKey: Self.appleUserIDKey)
        self.appAccountToken = saved == nil ? nil : defaults.string(forKey: Self.appAccountTokenKey).flatMap { UUID(uuidString: $0) }
        self.accountPremium = saved == nil ? false : defaults.bool(forKey: Self.premiumKey)
        // A sign-in from the removed no-account storage: the server no longer knows it.
        if saved != nil, defaults.string(forKey: Self.accountTypeKey) == "appleAccount" { forget() }
    }

    // MARK: Who's signed in

    enum RefreshResult: Equatable {
        case refreshed
        /// The server no longer accepts this sign-in (signed out elsewhere, account deleted).
        case signedOut
        case unreachable
    }

    /// Asks the server who this device is signed in as, and updates the email, the purchase tag
    /// and the account's Premium. Run at launch.
    @discardableResult
    func refreshAccount(baseURL: URL) async -> RefreshResult {
        guard isSignedIn else { return .signedOut }
        let request = authorizedRequest(baseURL.appendingPathComponent("api/v1/auth/me/"))
        guard let (data, response) = try? await urlSession.data(for: request) else { return .unreachable }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if let value = json["email"] as? String, !value.isEmpty {
                defaults.set(value, forKey: Self.emailKey)
                email = value
            }
            if let value = json["appAccountToken"] as? String, let tag = UUID(uuidString: value) {
                defaults.set(value, forKey: Self.appAccountTokenKey)
                appAccountToken = tag
            }
            let premium = ((json["premium"] as? [String: Any])?["active"] as? Bool) ?? false
            defaults.set(premium, forKey: Self.premiumKey)
            accountPremium = premium
            return .refreshed
        case 401:
            forget()
            return .signedOut
        default:
            return .unreachable
        }
    }

    // MARK: Which account uses this subscription (the account check, plan doc rule 2)

    enum SubscriptionAccountResult: Equatable {
        /// The masked email of the account that used the subscription most recently.
        case account(maskedEmail: String)
        case noAccount
        case failed
    }

    /// Asks the server whether this Apple subscription already has a Beemoo account. Needs Apple's
    /// signed proof of the subscription, not a sign-in.
    func subscriptionAccount(baseURL: URL, signedTransaction: String) async -> SubscriptionAccountResult {
        let (status, json) = await post(baseURL, "api/v1/purchases/apple/account/",
                                        ["signedTransaction": signedTransaction])
        guard status == 200 else { return .failed }
        if let masked = json["account"] as? String, !masked.isEmpty { return .account(maskedEmail: masked) }
        return .noAccount
    }

    // MARK: Email accounts (roadmap 2, L1-L3): a password, or a 6-digit code

    enum CodeResult: Equatable {
        /// The email was sent (a code, or a note if there's no account to send one for).
        case ok
        case signedIn(created: Bool)
        case refused(String)
        case failed(String)
    }

    enum SignUpResult: Equatable {
        /// A code is on its way. `signupId` goes back with the code: only this phone can use it.
        case codeSent(signupId: String)
        case refused(String)
        case failed(String)
    }

    /// Create account, step 1: the email and the chosen password. The server emails a code to
    /// confirm the email; the account is made at step 2. (An email that already has an account
    /// gets a note saying so instead, and the answer here looks the same.)
    func startEmailSignUp(baseURL: URL, email: String, password: String,
                          country: String, marketingOptOut: Bool) async -> SignUpResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/signup/", [
            "email": email, "password": password, "country": country,
            "marketingOptOut": marketingOptOut, "deviceName": UIDevice.current.name,
        ])
        if status == 200 {
            guard let id = json["signupId"] as? String, !id.isEmpty else { return .failed("Something went wrong. Try again.") }
            return .codeSent(signupId: id)
        }
        switch Self.problem(status, json) {
        case .refused(let why): return .refused(why)
        case .failed(let why): return .failed(why)
        default: return .failed("Something went wrong. Try again.")
        }
    }

    /// Create account, step 2: the emailed code and the id from step 1. Signs in.
    func confirmEmailSignUp(baseURL: URL, email: String, code: String, signupId: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/signup/confirm/",
                                        ["email": email, "code": code, "signupId": signupId])
        return signedIn(status, json, email: email)
    }

    /// Log in with email and password.
    func signInWithPassword(baseURL: URL, email: String, password: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/signin/", [
            "email": email, "password": password, "deviceName": UIDevice.current.name,
        ])
        return signedIn(status, json, email: email)
    }

    /// Log in, "Email me a code". Only an existing account gets a code (never creates one).
    func startEmailCode(baseURL: URL, email: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/start/",
                                        ["email": email, "deviceName": UIDevice.current.name])
        return status == 200 ? .ok : Self.problem(status, json)
    }

    /// Log in with the emailed code.
    func verifyEmailCode(baseURL: URL, email: String, code: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/verify/", ["email": email, "code": code])
        return signedIn(status, json, email: email)
    }

    /// Forgot password, step 1: emails a code if the email has an account.
    func startPasswordReset(baseURL: URL, email: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/password/reset/",
                                        ["email": email, "deviceName": UIDevice.current.name])
        return status == 200 ? .ok : Self.problem(status, json)
    }

    /// Forgot password, step 2: the emailed code and the new password. Signs in (and the server
    /// signs out every other device).
    func finishPasswordReset(baseURL: URL, email: String, code: String, newPassword: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/password/reset/confirm/", [
            "email": email, "code": code, "password": newPassword, "deviceName": UIDevice.current.name,
        ])
        return signedIn(status, json, email: email)
    }

    /// A sign-in answer: keeps the new sign-in, or says what went wrong.
    private func signedIn(_ status: Int, _ json: [String: Any], email: String) -> CodeResult {
        guard status == 200 || status == 201 else { return Self.problem(status, json) }
        // Nothing is kept unless the answer really is a sign-in.
        guard let token = json["token"] as? String, !token.isEmpty, json["account"] is [String: Any] else {
            return .failed("Something went wrong. Try again.")
        }
        let account = json["account"] as? [String: Any]
        store(token: token, account: account,
              appAccountToken: account?["appAccountToken"] as? String,
              email: account?["email"] as? String ?? email)
        return .signedIn(created: json["created"] as? Bool ?? false)
    }

    /// What to tell the parent when the server didn't say yes.
    private static func problem(_ status: Int, _ json: [String: Any]) -> CodeResult {
        switch status {
        case 400: return .refused(json["detail"] as? String ?? firstError(json) ?? "Check what you typed and try again.")
        case 429: return .refused(json["detail"] as? String ?? "Too many tries. Wait a little and try again.")
        case 503: return .failed(json["detail"] as? String ?? "We couldn't send the email just now. Try again in a moment.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong. Try again in a moment.")
        }
    }

    // MARK: Sign in with Apple

    /// Sends Apple's identity token and the nonce the app made; signs in (or creates) the account.
    func signInWithApple(baseURL: URL, identityToken: String, nonce: String,
                         country: String, marketingOptOut: Bool, appleUserID: String? = nil,
                         authorizationCode: String? = nil) async -> CodeResult {
        // authorizationCode: Apple's one-time code; the server swaps it for a token it can revoke
        // if the parent deletes their account (Apple requires that).
        let (status, json) = await post(baseURL, "api/v1/auth/apple/", [
            "identityToken": identityToken, "nonce": nonce, "country": country,
            "marketingOptOut": marketingOptOut, "deviceName": UIDevice.current.name,
            "authorizationCode": authorizationCode ?? "",
        ])
        switch status {
        case 200, 201:
            guard let token = json["token"] as? String, !token.isEmpty else { return .failed("Something went wrong. Try again.") }
            let account = json["account"] as? [String: Any]
            store(token: token, account: account,
                  appAccountToken: account?["appAccountToken"] as? String,
                  email: account?["email"] as? String)
            if let appleUserID {
                defaults.set(appleUserID, forKey: Self.appleUserIDKey)
                self.appleUserID = appleUserID
            }
            return .signedIn(created: json["created"] as? Bool ?? false)
        case 400, 403: return .refused(json["detail"] as? String ?? "Apple sign-in didn't work. Try again.")
        case 429: return .refused("Too many tries. Wait a little and try again.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong. Try again in a moment.")
        }
    }

    // MARK: Continue with Google

    /// Sends Google's ID token and the nonce the app made; signs in (or creates) the account.
    func signInWithGoogle(baseURL: URL, idToken: String, nonce: String,
                          country: String, marketingOptOut: Bool) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/google/", [
            "idToken": idToken, "nonce": nonce, "country": country,
            "marketingOptOut": marketingOptOut, "deviceName": UIDevice.current.name,
        ])
        switch status {
        case 200, 201:
            guard let token = json["token"] as? String, !token.isEmpty else { return .failed("Something went wrong. Try again.") }
            let account = json["account"] as? [String: Any]
            store(token: token, account: account,
                  appAccountToken: account?["appAccountToken"] as? String,
                  email: account?["email"] as? String)
            return .signedIn(created: json["created"] as? Bool ?? false)
        case 400, 403, 503: return .refused(json["detail"] as? String ?? "Google sign-in didn't work. Try again.")
        case 429: return .refused("Too many tries. Wait a little and try again.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong. Try again in a moment.")
        }
    }

    // MARK: Delete my account

    enum DeleteAccountResult: Equatable {
        case deleted
        /// The server needs a sign-in made just now on this device (roadmap R5); nothing was deleted.
        case needsSignIn
        case failed(String)
    }

    /// Deletes the signed-in parent's Beemoo account and everything under it on the server, then
    /// forgets the sign-in on this device.
    func deleteAccount(baseURL: URL) async -> DeleteAccountResult {
        guard hasAccount else { return .failed("Not signed in to an account.") }
        var request = authorizedRequest(baseURL.appendingPathComponent("api/v1/auth/delete-account/"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["confirm": true])
        guard let (data, response) = try? await urlSession.data(for: request) else {
            return .failed("Couldn't reach Beemoo's server, so nothing was deleted. Check the connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if status == 403, json["code"] as? String == "reauthentication_required" { return .needsSignIn }
        guard status == 204 else {
            return .failed("Something went wrong, so nothing was deleted. Try again.")
        }
        forget()
        return .deleted
    }

    // MARK: Delete my child's data

    /// Deletes the child (and their progress and every practice attempt) on the server.
    /// true = gone (or the server never had it). Needs a sign-in.
    func deleteChild(baseURL: URL, clientId: UUID) async -> Bool {
        guard isSignedIn else { return false }
        var request = authorizedRequest(baseURL.appendingPathComponent("api/v1/children/delete/"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["clientId": clientId.uuidString])
        guard let (_, response) = try? await urlSession.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 204
    }

    enum PurchaseRecordResult: Equatable {
        case recorded(active: Bool)
        case failed(String)
    }

    /// Sends a signed StoreKit transaction so the server records the subscription and links it to
    /// this account.
    func recordApplePurchase(baseURL: URL, signedTransaction: String) async -> PurchaseRecordResult {
        guard token != nil else { return .failed("Not signed in") }
        var request = authorizedRequest(baseURL.appendingPathComponent("api/v1/purchases/apple/"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["signedTransaction": signedTransaction])
        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            switch status {
            case 200:
                let active = ((json["premium"] as? [String: Any])?["active"] as? Bool) ?? false
                defaults.set(active, forKey: Self.premiumKey)
                accountPremium = active
                return .recorded(active: active)
            case 401:
                forget()
                return .failed("Signed out by the server")
            default:
                return .failed(json["detail"] as? String ?? "Server answered \(status)")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Signs this device out on the server (best effort) and forgets the token.
    func signOut(baseURL: URL) async {
        if token != nil {
            var request = authorizedRequest(baseURL.appendingPathComponent("api/v1/auth/signout/"))
            request.httpMethod = "POST"
            _ = try? await urlSession.data(for: request)
        }
        forget()
    }

    /// The server no longer accepts the token (signed out elsewhere, account closed): drop it.
    func forget() {
        keychain.delete()
        defaults.removeObject(forKey: Self.accountTypeKey)
        defaults.removeObject(forKey: Self.emailKey)
        defaults.removeObject(forKey: Self.appleUserIDKey)
        defaults.removeObject(forKey: Self.appAccountTokenKey)
        defaults.removeObject(forKey: Self.premiumKey)
        token = nil
        email = nil
        accountPremium = false
        appleUserID = nil
        appAccountToken = nil
    }

    // MARK: "Sign in again" (before Delete my account)

    /// The device's sign-in, kept aside while "Sign in again" checks who the parent is.
    struct SavedSignIn {
        fileprivate let token: String
        let email: String?
        fileprivate let appleUserID: String?
        let appAccountToken: UUID?
        fileprivate let accountPremium: Bool
    }

    /// The current sign-in, to put back later if needed; nil when nobody is signed in.
    var savedSignIn: SavedSignIn? {
        token.map { SavedSignIn(token: $0, email: email, appleUserID: appleUserID,
                                appAccountToken: appAccountToken, accountPremium: accountPremium) }
    }

    /// Whether the device is now signed in to the same account as `saved`. The purchase tag is
    /// the account's own id; the email is only compared when a tag is missing.
    func isSameAccount(as saved: SavedSignIn) -> Bool {
        guard isSignedIn else { return false }
        if let now = appAccountToken, let before = saved.appAccountToken { return now == before }
        guard let now = email, let before = saved.email else { return false }
        return now.caseInsensitiveCompare(before) == .orderedSame
    }

    /// Puts a kept sign-in back, replacing whatever is stored now.
    func putBack(_ saved: SavedSignIn) {
        keychain.save(saved.token)
        defaults.removeObject(forKey: Self.accountTypeKey)
        defaults.set(saved.email, forKey: Self.emailKey)
        defaults.set(saved.appleUserID, forKey: Self.appleUserIDKey)
        defaults.set(saved.appAccountToken?.uuidString, forKey: Self.appAccountTokenKey)
        defaults.set(saved.accountPremium, forKey: Self.premiumKey)
        token = saved.token
        email = saved.email
        appleUserID = saved.appleUserID
        appAccountToken = saved.appAccountToken
        accountPremium = saved.accountPremium
    }

    /// The purchase tag to hand Apple, for a signed-in Beemoo account; nil otherwise (no account,
    /// or the server can't be reached — the purchase then goes ahead untagged, as before).
    /// Sign-ins made before tags existed ask the server once.
    func purchaseTag(baseURL: URL) async -> UUID? {
        guard hasAccount else { return nil }
        if let appAccountToken { return appAccountToken }
        let request = authorizedRequest(baseURL.appendingPathComponent("api/v1/auth/me/"))
        guard let (data, response) = try? await urlSession.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = json["appAccountToken"] as? String, let tag = UUID(uuidString: value)
        else { return nil }
        defaults.set(value, forKey: Self.appAccountTokenKey)
        appAccountToken = tag
        return tag
    }

    func authorizedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if let token { request.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func store(token: String, account: [String: Any]?, appAccountToken: String? = nil, email: String? = nil) {
        keychain.save(token)
        defaults.removeObject(forKey: Self.accountTypeKey)
        defaults.set(email, forKey: Self.emailKey)
        // A new sign-in; Sign in with Apple sets its own id again right after this.
        defaults.removeObject(forKey: Self.appleUserIDKey)
        let premium = ((account?["premium"] as? [String: Any])?["active"] as? Bool) ?? false
        defaults.set(premium, forKey: Self.premiumKey)
        self.token = token
        self.accountPremium = premium
        self.email = email
        self.appleUserID = nil
        let tag = appAccountToken.flatMap { UUID(uuidString: $0) }
        defaults.set(tag?.uuidString, forKey: Self.appAccountTokenKey)
        self.appAccountToken = tag
    }

    /// POSTs JSON without a token; returns (status, JSON object). Status 0 = no connection.
    private func post(_ baseURL: URL, _ path: String, _ body: [String: Any]) async -> (Int, [String: Any]) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await urlSession.data(for: request) else { return (0, [:]) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    /// The field errors in a Django REST Framework answer, e.g. {"password": ["This password is too
    /// short.", "This password is too common."]}: the password's first (it's the one being typed),
    /// all of one field's messages together. Never the machine-readable "code".
    private static func firstError(_ json: [String: Any]) -> String? {
        for key in ["password", "email", "code"] + json.keys.sorted() where key != "detail" {
            if let list = json[key] as? [String], !list.isEmpty { return list.joined(separator: " ") }
        }
        return nil
    }
}
