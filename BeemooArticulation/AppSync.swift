import AuthenticationServices
import Foundation
import StoreKit

/// Decides when the app talks to the server about the child, and does it quietly in the background.
///
/// - Only a device signed in to a Beemoo account talks to the server about the child; families
///   with no account keep progress on the phone (plan doc, "Account and subscription model").
/// - At launch (once the server is found): a signed-in device checks the sign-in is still good,
///   puts the child back if the phone has none, and uploads. Uploads also run after each S level.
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

    /// What the account check asks for (plan doc rule 2): set when this phone's Apple ID pays and
    /// nobody is signed in. While it's set, the app shows only the account screens.
    enum AccountCheck: Equatable {
        /// The subscription is already used by this account (masked): the pointer screen.
        case pointer(maskedEmail: String)
        /// No account uses it yet: create one (no skip).
        case createAccount
    }
    private(set) var accountCheck: AccountCheck?
    /// Purchases made on this phone before there was an account to record them under; sent to the
    /// account right after signing in (with whatever StoreKit lists then).
    private var purchaseProofs: Set<String> = []
    /// This phone's signed StoreKit transactions; replaced in tests.
    @ObservationIgnored private let signedTransactions: () -> [String]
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
    init(session: BackendSession = BackendSession(), service: SyncService? = nil,
         signedTransactions: @escaping () -> [String] = { PurchaseService.current?.currentSignedTransactions ?? [] }) {
        self.session = session
        self.service = service ?? SyncService(session: session)
        self.signedTransactions = signedTransactions
        if session.isSignedIn { status = "Signed in as \(session.email ?? "account")" }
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
        /// "Delete my account" needs a fresh sign-in first; nothing was deleted.
        case needsSignIn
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
        switch await session.deleteAccount(baseURL: api.baseURL) {
        case .failed(let why): return .failed(why)
        case .needsSignIn: return .needsSignIn
        case .deleted: break
        }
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
        guard session.isSignedIn else { return false }
        if await session.refreshAccount(baseURL: api.baseURL) == .signedOut {
            service.resetUploadedCount()
            status = "The server signed this device out"
            return false
        }

        var restored = false
// Not right after "Delete my child's data" on this phone: that empty phone isn't a new phone.
        if !profiles.hasProfile, !profiles.childDeletedHere,
           let child = await service.savedChildren(baseURL: api.baseURL)?.first {
            SyncService.restore(child, into: profiles, progress: progress)
            status = "Put back \(child.name.isEmpty ? "the child" : child.name) from the server"
            restored = true
        }
        // The same child played on another device: bring its newer progress here.
        if !restored { await pullProgress() }
        // Make sure the server knows about the current subscription (e.g. if a past send failed).
        for signed in PurchaseService.current?.currentSignedTransactions ?? [] {
            noteSubscription(await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signed))
        }
        syncSoon()
        return restored
    }

    /// The account check (plan doc rule 2): whenever this phone's Apple ID pays and nobody is signed
    /// in, the parent needs a Beemoo account before going on. If the subscription already has one,
    /// the pointer screen names it first. Run at launch and after Restore Purchases.
    /// `beforeShowing` runs just before the account screens appear (setup uses it to save the
    /// child first, in the same moment, so the home screen never flashes in between).
    /// `onlyIfServerAnswers`: when the server can't be reached, leave things as they are (used when
    /// the app comes back to the front; a child isn't locked out by a server outage).
    /// `justPurchased`: Apple's signed proof of a purchase made a moment ago. That alone means an
    /// account is needed: StoreKit isn't asked again, because its list of what this Apple ID owns
    /// can come back empty right after a purchase (that skipped the account screens).
    func runAccountCheck(onlyIfServerAnswers: Bool = false, justPurchased: String? = nil,
                         beforeShowing: () -> Void = {}) async {
        if session.isSignedIn {
            accountCheck = nil
            return
        }
        let proof: String?
        if let justPurchased {
            purchaseProofs.insert(justPurchased)   // linked to the account once there is one
            proof = justPurchased
        } else {
            guard await Self.hasSubscription() else {
                accountCheck = nil
                return
            }
            proof = signedTransactions().first
        }
        let check: AccountCheck
        if let api = apiClient, let signed = proof {
            switch await session.subscriptionAccount(baseURL: api.baseURL, signedTransaction: signed) {
            case .account(let email): check = .pointer(maskedEmail: email)
            case .noAccount: check = .createAccount
            case .failed:
                if onlyIfServerAnswers { return }
                check = .createAccount
            }
        } else {
            check = .createAccount
        }
        // Signed in on another screen while the server was asked: no account screens now.
        if session.isSignedIn {
            accountCheck = nil
            return
        }
        beforeShowing()
        accountCheck = check
    }

    /// Right after signing into a Beemoo account (email, Apple or Google): if the account has a
    /// child, it replaces this phone's child (unless it's the same one); link this Apple ID's
    /// subscription to the account; send this phone's data. Returns true if a child was put back
    /// from the server.
    @discardableResult
    func afterAccountSignIn() async -> Bool {
        guard let api = apiClient, let profiles, let progress else { return false }
        status = "Signed in as \(session.email ?? "account")"
        // The account check (if showing) stays up until the account's child is known, so setup
        // can't start, or the account be switched, while the child is still on its way.
        let signedInWith = session.token
        let children = await service.savedChildren(baseURL: api.baseURL)
        // Signed out or into another account meanwhile: this answer belongs to the old sign-in.
        guard session.token == signedInWith, session.isSignedIn else { return false }
        accountCheck = nil
        var restored = false
        if let child = children?.first {
            let sameChild = profiles.profile.map { $0.id.uuidString.caseInsensitiveCompare(child.clientId ?? "") == .orderedSame } ?? false
            if !sameChild {
                // The account's child replaces the phone's (plan doc, rule 6). No merge: the
                // phone's child may be a sibling. Its levels and attempts go with it.
                if profiles.hasProfile {
                    attempts?.clearAll()
                    progress.clearAll()
                }
                SyncService.restore(child, into: profiles, progress: progress)
                restored = true
            }
        }
        // An account with no child yet gets this phone's child (the upload below).
        let proofs = purchaseProofs.union(PurchaseService.current?.currentSignedTransactions ?? [])
        for signed in proofs.sorted() {
            let result = await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signed)
            noteSubscription(result)
            // Kept for another try (the next sign-in) unless the server has it now.
            if case .recorded = result { purchaseProofs.remove(signed) }
        }
        // Attempts already sent belong to the same child on the server, but the new account may not
        // have them yet: send everything again (the server ignores duplicates).
        service.resetUploadedCount()
        syncSoon()
        return restored
    }

    enum IdentityResult: Equatable {
        case sameAccount
        case differentAccount
    }

    /// After "Sign in again" (before Delete my account): the new sign-in must be the account the
    /// device was signed in to. A different account is signed out again on the server and the
    /// previous sign-in put back, so nothing on the device changes (no child swap, no upload).
    func confirmIdentity(previous: BackendSession.SavedSignIn) async -> IdentityResult {
        if session.isSameAccount(as: previous) { return .sameAccount }
        if session.isSignedIn, let api = apiClient {
            await session.signOut(baseURL: api.baseURL)
        }
        session.putBack(previous)
        return .differentAccount
    }

    /// After a purchase (or a renewal arriving): have the server record the subscription for the
    /// signed-in account, then send the child's data. With nobody signed in, nothing is sent: the
    /// subscription is recorded when the parent signs in (`afterAccountSignIn`).
    func recordPurchase(signedTransaction: String) async {
        guard let api = apiClient else { return }
        guard session.isSignedIn else { return }
        noteSubscription(await session.recordApplePurchase(baseURL: api.baseURL, signedTransaction: signedTransaction))
        await syncNow()
    }

    private func noteSubscription(_ result: BackendSession.PurchaseRecordResult) {
        let time = Date().formatted(date: .omitted, time: .standard)
        switch result {
        case .recorded(let active):
            subscriptionStatus = "Server: subscription \(active ? "active" : "recorded, not active") (\(time))"
        case .failed(let why):
            subscriptionStatus = "Server couldn't record the subscription: \(why)"
        }
    }

    // MARK: Keeping devices in step (plan doc, rule 10)

    /// When progress was last fetched, so coming back to the app often doesn't ask every time.
    @ObservationIgnored private var lastPull: Date?
    /// Coming back to the app within this long doesn't fetch again.
    static let pullInterval: TimeInterval = 30

    /// Fetches this child's progress from the account and keeps whichever is further along, per
    /// level (so a level unlocked on the iPad opens on the iPhone too; nothing goes backwards).
    /// Only the same child counts. Returns true if the server was asked.
    @discardableResult
    func pullProgress() async -> Bool {
        guard let api = apiClient, let profiles, let progress, session.isSignedIn,
              let child = profiles.profile,
              let saved = await service.savedChildren(baseURL: api.baseURL) else { return false }
        lastPull = Date()
        guard let mine = saved.first(where: {
            $0.clientId?.caseInsensitiveCompare(child.id.uuidString) == .orderedSame
        }), let s = mine.progress.first(where: { $0.sound == "s" }) else { return true }
        progress.mergeRestored(highestUnlockedLevel: s.highestUnlockedLevel,
                               levelAccuracy: s.levelAccuracy.intKeyed,
                               levelTrialCounts: s.levelTrialCounts.intKeyed)
        return true
    }

    /// The app came back to the front (at most every `pullInterval` seconds): the same checks as at
    /// launch. A signed-in device checks the sign-in is still good (the account may have been
    /// deleted or signed out on another device), fetches newer progress and sends anything new.
    /// With nobody signed in, the account check runs, so a paying phone asks for an account once
    /// the server is back. Not during setup: setup runs the check itself after the purchase.
    func appBecameActive() async {
        if let lastPull, Date().timeIntervalSince(lastPull) < Self.pullInterval { return }
        guard let api = apiClient else { return }
        lastPull = Date()
        if session.isSignedIn {
            switch await session.refreshAccount(baseURL: api.baseURL) {
            case .refreshed:
                await pullProgress()
                syncSoon()
                return
            case .unreachable:
                return
            case .signedOut:
                service.resetUploadedCount()
                status = "The server signed this device out"
            }
        }
        guard profiles?.hasProfile == true, accountCheck == nil else { return }
        await runAccountCheck(onlyIfServerAnswers: true)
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

    enum SignOutResult: Equatable {
        case signedOut
        /// Progress not yet saved couldn't be sent, so nothing changed.
        case failed
    }

    /// Grown-ups → Sign out (plan doc, rule 8): send anything not yet saved, then sign out and
    /// clear the child from this phone. A paying phone then goes to the account check; a free one
    /// to "Hi! I'm Beemoo". If the unsaved progress can't be sent, nothing changes.
    @discardableResult
    func signOut() async -> SignOutResult {
        guard let api = apiClient else { return .failed }
        // Let an upload that's already running finish first.
        for _ in 0..<150 where uploading { try? await Task.sleep(for: .milliseconds(200)) }
        if session.isSignedIn {
            switch await syncNow() {
            case .uploaded, .noProfile, .notSignedIn, .signedOut: break
            case .failed: return .failed
            }
        }
        uploading = true
        await session.signOut(baseURL: api.baseURL)
        attempts?.clearAll()
        progress?.clearAll()
        profiles?.reset()
        service.resetUploadedCount()
        uploading = false
        status = "Not signed in"
        await runAccountCheck()
        return .signedOut
    }
}
