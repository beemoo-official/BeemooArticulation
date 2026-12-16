import Foundation
import StoreKit
import UIKit

/// Who this device is signed in as on the Beemoo server, if anyone.
///
/// Two kinds (see the plan doc, "Accounts and where progress is kept"):
/// - "account": a Beemoo account with an email (signing in comes in a later step);
/// - "appleAccount": no Beemoo account; the server keeps the child's data under the parent's
///   Apple account, proved by StoreKit's signed AppTransaction. Used for subscription families.
@Observable
final class BackendSession {
    enum AppleAccountResult: Equatable {
        case signedIn(created: Bool)
        /// The Apple account is linked to a Beemoo account; the parent should sign in to it.
        case linkedToAccount(maskedEmail: String)
        case failed(String)
    }

    private(set) var token: String?
    private(set) var accountType: String?
    /// The Beemoo account's email (nil for an Apple-account sign-in).
    private(set) var email: String?
    var isSignedIn: Bool { token != nil }
    /// Apple's id for the person, when this sign-in was made with Sign in with Apple (nil
    /// otherwise). Used to ask Apple at launch whether they still allow Beemoo.
    private(set) var appleUserID: String?
    /// Signed in to a Beemoo account (with an email), not just the Apple account.
    var hasAccount: Bool { isSignedIn && accountType == "account" }
    /// The account's purchase tag from the server. Handed to Apple with each purchase (StoreKit's
    /// `appAccountToken`), so the signed purchase says which Beemoo account bought it.
    private(set) var appAccountToken: UUID?

    private let keychain: KeychainStore
    private let defaults: UserDefaults
    private let urlSession: URLSession
    /// Returns StoreKit's signed AppTransaction. Replaced in tests.
    private let appTransaction: () async throws -> String
    private static let accountTypeKey = "beemoo.auth.accountType"
    private static let emailKey = "beemoo.auth.email"
    private static let appleUserIDKey = "beemoo.auth.appleUserID"
    private static let appAccountTokenKey = "beemoo.auth.appAccountToken"

    init(keychain: KeychainStore = .signInToken,
         defaults: UserDefaults = .standard,
         urlSession: URLSession = .shared,
         appTransaction: @escaping () async throws -> String = BackendSession.storeKitAppTransaction) {
        self.keychain = keychain
        self.defaults = defaults
        self.urlSession = urlSession
        self.appTransaction = appTransaction
        self.token = keychain.read()
        self.accountType = token == nil ? nil : defaults.string(forKey: Self.accountTypeKey)
        self.email = token == nil ? nil : defaults.string(forKey: Self.emailKey)
        self.appleUserID = token == nil ? nil : defaults.string(forKey: Self.appleUserIDKey)
        self.appAccountToken = token == nil ? nil : defaults.string(forKey: Self.appAccountTokenKey).flatMap { UUID(uuidString: $0) }
    }

    /// StoreKit's AppTransaction exactly as the App Store signed it.
    nonisolated static func storeKitAppTransaction() async throws -> String {
        try await AppTransaction.shared.jwsRepresentation
    }

    /// Signs this device in with the parent's Apple account (creating the server's record the first time).
    func signInWithAppleAccount(baseURL: URL) async -> AppleAccountResult {
        let signed: String
        do { signed = try await appTransaction() } catch {
            return .failed("Couldn't read the App Store proof: \(error.localizedDescription)")
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/v1/auth/apple-account/"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "appTransaction": signed, "deviceName": UIDevice.current.name,
        ])
        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            switch status {
            case 200, 201:
                guard let token = json["token"] as? String else { return .failed("No token in the answer") }
                let type = (json["account"] as? [String: Any])?["type"] as? String ?? "appleAccount"
                store(token: token, accountType: type)
                return .signedIn(created: json["created"] as? Bool ?? false)
            case 409:
                return .linkedToAccount(maskedEmail: json["linkedAccount"] as? String ?? "")
            default:
                return .failed(json["detail"] as? String ?? "Server answered \(status)")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Email code (sign in, or create the account if the email is new)

    enum CodeResult: Equatable {
        case ok
        case signedIn(created: Bool)
        case refused(String)
        case failed(String)
    }

    /// Emails a 6-digit code. `country` and `marketingOptOut` only matter if this creates an account.
    func startEmailCode(baseURL: URL, email: String, country: String, marketingOptOut: Bool) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/start/", [
            "email": email, "country": country, "marketingOptOut": marketingOptOut,
            "deviceName": UIDevice.current.name,
        ])
        switch status {
        case 200: return .ok
        case 400: return .refused(Self.firstError(json) ?? "Check the email address.")
        case 429: return .refused(json["detail"] as? String ?? "Too many tries. Wait a little and try again.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong (\(status)). Try again.")
        }
    }

    func verifyEmailCode(baseURL: URL, email: String, code: String) async -> CodeResult {
        let (status, json) = await post(baseURL, "api/v1/auth/email/verify/", ["email": email, "code": code])
        switch status {
        case 200, 201:
            guard let token = json["token"] as? String else { return .failed("No token in the answer") }
            let account = json["account"] as? [String: Any]
            store(token: token, accountType: account?["type"] as? String ?? "account",
                  appAccountToken: account?["appAccountToken"] as? String,
                  email: account?["email"] as? String ?? email)
            return .signedIn(created: json["created"] as? Bool ?? false)
        case 400: return .refused(json["detail"] as? String ?? Self.firstError(json) ?? "That code isn't right.")
        case 429: return .refused("Too many tries. Wait a little and try again.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong (\(status)). Try again.")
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
            guard let token = json["token"] as? String else { return .failed("No token in the answer") }
            let account = json["account"] as? [String: Any]
            store(token: token, accountType: account?["type"] as? String ?? "account",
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
        default: return .failed("Something went wrong (\(status)). Try again.")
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
            guard let token = json["token"] as? String else { return .failed("No token in the answer") }
            let account = json["account"] as? [String: Any]
            store(token: token, accountType: account?["type"] as? String ?? "account",
                  appAccountToken: account?["appAccountToken"] as? String,
                  email: account?["email"] as? String)
            return .signedIn(created: json["created"] as? Bool ?? false)
        case 400, 403, 503: return .refused(json["detail"] as? String ?? "Google sign-in didn't work. Try again.")
        case 429: return .refused("Too many tries. Wait a little and try again.")
        case 0: return .failed("Couldn't reach the server. Check the connection.")
        default: return .failed("Something went wrong (\(status)). Try again.")
        }
    }

    // MARK: Delete my account

    enum DeleteAccountResult: Equatable {
        case deleted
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
        guard let (_, response) = try? await urlSession.data(for: request) else {
            return .failed("Couldn't reach Beemoo's server, so nothing was deleted. Check the connection and try again.")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 204 else {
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

    // MARK: Linking the Apple account to the Beemoo account

    enum LinkResult: Equatable {
        case linked(moved: Bool)
        case linkedToAnotherAccount(maskedEmail: String)
        case failed(String)
    }

    /// After signing into a Beemoo account: move anything kept under this Apple account into it.
    func linkAppleAccount(baseURL: URL) async -> LinkResult {
        guard hasAccount else { return .failed("Not signed in to an account") }
        let signed: String
        do { signed = try await appTransaction() } catch { return .failed(error.localizedDescription) }
        var request = authorizedRequest(baseURL.appendingPathComponent("api/v1/auth/apple-account/link/"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["appTransaction": signed])
        guard let (data, response) = try? await urlSession.data(for: request) else { return .failed("No connection") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch status {
        case 200: return .linked(moved: json["moved"] as? Bool ?? false)
        case 409: return .linkedToAnotherAccount(maskedEmail: json["linkedAccount"] as? String ?? "")
        default: return .failed(json["detail"] as? String ?? "Server answered \(status)")
        }
    }

    enum PurchaseRecordResult: Equatable {
        case recorded(active: Bool)
        /// The subscription already belongs to another Beemoo account (one subscription, one account).
        case linkedElsewhere(maskedEmail: String?)
        case failed(String)
    }

    /// Sends a signed StoreKit transaction so the server records the subscription for this sign-in.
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
                return .recorded(active: ((json["premium"] as? [String: Any])?["active"] as? Bool) ?? false)
            case 409:
                return .linkedElsewhere(maskedEmail: json["linkedAccount"] as? String)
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
        token = nil
        accountType = nil
        email = nil
        appleUserID = nil
        appAccountToken = nil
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

    private func store(token: String, accountType: String, appAccountToken: String? = nil, email: String? = nil) {
        keychain.save(token)
        defaults.set(accountType, forKey: Self.accountTypeKey)
        defaults.set(email, forKey: Self.emailKey)
        // A new sign-in; Sign in with Apple sets its own id again right after this.
        defaults.removeObject(forKey: Self.appleUserIDKey)
        self.token = token
        self.accountType = accountType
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

    /// The first field error in a Django REST Framework answer, e.g. {"email": ["Enter a valid email address."]}.
    private static func firstError(_ json: [String: Any]) -> String? {
        for value in json.values {
            if let list = value as? [String], let first = list.first { return first }
            if let text = value as? String { return text }
        }
        return nil
    }
}
