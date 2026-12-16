import AuthenticationServices
import Foundation
import StoreKit

/// Decides when the app talks to the server about the child, and does it quietly in the background.
///
/// - At launch (once the server is found): a family with a subscription and no sign-in on this
///   device signs in with their Apple account. If the phone has no child yet (a new phone or a
///   reinstall) and the server has one, it's put back and setup is skipped.
/// - When signed in: uploads at launch and after each S level.
/// Families with no subscription and no Beemoo account stay on the phone only (plan doc).
@Observable
final class AppSync {
    /// The app's instance, for places outside the SwiftUI environment (the level runners).
    static weak var current: AppSync?

    let session: BackendSession
    let service: SyncService
    /// A short line for the Testing section in Settings.
    private(set) var status = "Not signed in"
    /// What the server last said about the subscription (Testing section).
    private(set) var subscriptionStatus = "Subscription not sent to the server yet"
    @ObservationIgnored private var uploading = false

    @ObservationIgnored private weak var apiClient: APIClient?
    @ObservationIgnored private weak var profiles: ProfileStore?
    @ObservationIgnored private weak var progress: SProgressStore?
    @ObservationIgnored private weak var attempts: TrialLogger?
    @ObservationIgnored private var revokedObserver: NSObjectProtocol?

    /// Debug-only: act as if the family has a subscription (no real ones exist until the Apple
    /// purchase step). Never in an App Store build.
    static let treatAsSubscribedKey = "beemoo.debug.treatAsSubscribed"

    /// `service` is for tests (a stand-in server and test-only settings); the app uses the default.
    init(session: BackendSession = BackendSession(), service: SyncService? = nil) {
        self.session = session
        self.service = service ?? SyncService(session: session)
        if session.isSignedIn { status = "Signed in (\(session.accountType ?? "account"))" }
    }

    func attach(apiClient: APIClient, profiles: ProfileStore, progress: SProgressStore, attempts: TrialLogger) {
        self.apiClient = apiClient
        self.profiles = profiles
        self.progress = progress
        self.attempts = attempts
        Self.current = self
        // Apple tells a running app when the person stops using Sign in with Apple for it.
        if revokedObserver == nil {
            revokedObserver = NotificationCenter.default.addObserver(
                forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil, queue: .main
            ) { _ in
                Task { @MainActor in await AppSync.current?.checkAppleSignIn() }
            }
        }
    }

    /// The signed-in account's purchase tag for Apple, or nil (no account, or not reachable).
    func purchaseTag() async -> UUID? {
        guard let api = apiClient else { return nil }
        return await session.purchaseTag(baseURL: api.baseURL)
    }

    enum DeleteResult: Equatable {
        case deleted
        case failed(String)
    }

    /// "Delete my child's data": the child's profile, levels and every practice attempt, from
    /// Beemoo's server first and then this device. If the server can't be reached, nothing is
    /// deleted anywhere (so the parent isn't left thinking it's gone when the server still has it).
    /// The account, sign-in and subscription aren't touched; setup starts again afterwards.
    func deleteChildData() async -> DeleteResult {
        guard let api = apiClient, let profiles, let progress, let attempts else { return .failed("Not ready. Try again.") }
        // Let an upload that's already running finish first (it could otherwise land after the
        // delete and put the data back), then block uploads until this is done.
        for _ in 0..<150 where uploading { try? await Task.sleep(for: .milliseconds(200)) }
        guard !uploading else { return .failed("Beemoo is still saving. Try again in a moment.") }
        uploading = true
        defer { uploading = false }
        // A subscription family not signed in yet (offline at launch): sign in so the server copy goes too.
        if !session.isSignedIn, await Self.hasSubscription() {
            _ = await session.signInWithAppleAccount(baseURL: api.baseURL)
        }
        if session.isSignedIn, let child = profiles.profile {
            guard await session.deleteChild(baseURL: api.baseURL, clientId: child.id) else {
                return .failed("Couldn't reach Beemoo's server, so nothing was deleted. Check the connection and try again.")
            }
        }
        attempts.clearAll()
        progress.clearAll()
        service.resetUploadedCount()
        profiles.removeDeletedChild()
        status = "Child's data deleted"
        return .deleted
    }

    /// "Delete my account": the parent's account and everything under it on the server, then
    /// this device (signed out, back to setup). Nothing is deleted if the server can't be reached.
    func deleteAccount() async -> DeleteResult {
        guard let api = apiClient, let profiles, let progress, let attempts else { return .failed("Not ready. Try again.") }
        for _ in 0..<150 where uploading { try? await Task.sleep(for: .milliseconds(200)) }
        guard !uploading else { return .failed("Beemoo is still saving. Try again in a moment.") }
        uploading = true
        defer { uploading = false }
        if case .failed(let why) = await session.deleteAccount(baseURL: api.baseURL) { return .failed(why) }
        attempts.clearAll()
        progress.clearAll()
        service.resetUploadedCount()
        profiles.removeDeletedChild()
        status = "Account deleted"
        return .deleted
    }

    /// Signed in with Sign in with Apple: ask Apple whether the person still allows Beemoo. If
    /// they removed it (Settings → Apple Account → Sign in with Apple), sign out on this phone.
    /// Everything stays on the phone; only the saving to the account stops.
    func checkAppleSignIn() async {
        guard let appleUserID = session.appleUserID else { return }
        let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: appleUserID)
        // nil = couldn't ask (offline etc.): leave things as they are.
        guard state == .revoked || state == .notFound else { return }
        if let api = apiClient {
            await session.signOut(baseURL: api.baseURL)
        } else {
            session.forget()
        }
        service.resetUploadedCount()
        status = "Signed out: Sign in with Apple was turned off for Beemoo"
    }

    static func hasSubscription() async -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: treatAsSubscribedKey) { return true }
        #endif
        if let purchases = PurchaseService.current {
            await purchases.refreshEntitlements()
            return purchases.isSubscribed
        }
        return false
    }

    /// Run once at launch after the server is found. Returns true if a child was put back from the
    /// server (so the app can skip setup).
    @discardableResult
    func onLaunch() async -> Bool {
        guard let api = apiClient, let profiles, let progress else { return false }
        if !session.isSignedIn, await Self.hasSubscription() {
            status = describe(await session.signInWithAppleAccount(baseURL: api.baseURL))
        }
        guard session.isSignedIn else { return false }

        var restored = false
// Not right after "Delete my child's data" on this phone: that empty phone isn't a new phone.
        if !profiles.hasProfile, !profiles.childDeletedHere,
           let child = await service.savedChildren(baseURL: api.baseURL)?.first {
            SyncService.restore(child, into: profiles, progress: progress)
            status = "Put back \(child.name.isEmpty ? "the child" : child.name) from the server"
            restored = true
        }
        // Make sure the server knows about the current subscription (e.g. if a past send failed).
        for signed in PurchaseService.current?.currentSignedTransactions ?? [] {
            noteSubscription(await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signed))
        }
        syncSoon()
        return restored
    }

    /// Right after signing into a Beemoo account (email, Apple or Google): move anything kept under
    /// the Apple account into it (subscription families), bring the child back if this phone has
    /// none, and send this phone's data. Returns true if a child was put back from the server.
    @discardableResult
    func afterAccountSignIn() async -> Bool {
        guard let api = apiClient, let profiles, let progress else { return false }
        status = "Signed in as \(session.email ?? "account")"
        if await Self.hasSubscription() {
            switch await session.linkAppleAccount(baseURL: api.baseURL) {
            case .linked(let moved): if moved { status = "Moved this Apple account's data into \(session.email ?? "the account")" }
            case .linkedToAnotherAccount(let email): status = "This Apple account is linked to \(email)"
            case .failed(let why): status = "Couldn't link the Apple account: \(why)"
            }
        }
        var restored = false
        if !profiles.hasProfile, let child = await service.savedChildren(baseURL: api.baseURL)?.first {
            SyncService.restore(child, into: profiles, progress: progress)
            restored = true
        }
        for signed in PurchaseService.current?.currentSignedTransactions ?? [] {
            noteSubscription(await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signed))
        }
        // Attempts already sent belong to the same child on the server, but the new account may not
        // have them yet: send everything again (the server ignores duplicates).
        service.resetUploadedCount()
        syncSoon()
        return restored
    }

    /// After a purchase (or a renewal arriving): sign in with the Apple account if needed, have the
    /// server record the subscription, then send the child's data. The subscription goes first:
    /// with no Beemoo account, the server only keeps a family's data once it knows they subscribe.
    func recordPurchase(signedTransaction: String) async {
        guard let api = apiClient else { return }
        if !session.isSignedIn {
            status = describe(await session.signInWithAppleAccount(baseURL: api.baseURL))
        }
        guard session.isSignedIn else { return }
        noteSubscription(await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signedTransaction))
        await syncNow()
    }

    private func noteSubscription(_ result: BackendSession.PurchaseRecordResult) {
        let time = Date().formatted(date: .omitted, time: .standard)
        switch result {
        case .recorded(let active):
            subscriptionStatus = "Server: subscription \(active ? "active" : "recorded, not active") (\(time))"
        case .linkedElsewhere(let email):
            subscriptionStatus = "Server: subscription belongs to another account\(email.map { " (\($0))" } ?? "")"
        case .failed(let why):
            subscriptionStatus = "Server couldn't record the subscription: \(why)"
        }
    }

    /// Upload in the background (skipped if one is already running or nobody's signed in).
    func syncSoon() {
        Task { await syncNow() }
    }

    @discardableResult
    func syncNow() async -> SyncService.UploadResult {
        guard !uploading else { return .failed("An upload is already running") }
        guard let api = apiClient, let attempts, let progress else { return .failed("Not ready") }
        uploading = true
        defer { uploading = false }
        let result = await service.upload(baseURL: api.baseURL, profile: profiles?.profile,
                                          progress: progress, attempts: attempts.records())
        switch result {
        case .uploaded(let n): status = "Synced \(Date().formatted(date: .omitted, time: .standard)) (\(n) new attempts)"
        case .notSignedIn: status = "Not signed in"
        case .noProfile: status = "Signed in, no child yet"
        case .signedOut: status = "The server signed this device out"
        case .failed(let why): status = "Sync failed: \(why)"
        }
        return result
    }

    func signOut() async {
        guard let api = apiClient else { return }
        await session.signOut(baseURL: api.baseURL)
        service.resetUploadedCount()
        status = "Not signed in"
    }

    private func describe(_ r: BackendSession.AppleAccountResult) -> String {
        switch r {
        case .signedIn(let created): return created ? "Signed in with Apple account (new)" : "Signed in with Apple account"
        case .linkedToAccount(let email): return "Apple account is linked to \(email); sign in to it"
        case .failed(let why): return "Apple-account sign-in failed: \(why)"
        }
    }
}
