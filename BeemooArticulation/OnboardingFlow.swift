import SwiftUI

/// First-launch setup for a device with no child profile. Upright on iPhone.
/// Screens: welcome, the child's name, what to work on, then the free-trial offer.
/// Answers are held here and saved to the device once, when setup finishes (local-first;
/// they reach the server once the family subscribes or creates an account).
struct OnboardingFlow: View {
    @Environment(ProfileStore.self) private var profileStore
    @Environment(APIClient.self) private var apiClient
    @Environment(AppSync.self) private var appSync
    @Environment(PurchaseService.self) private var purchases

    private enum Page: Int { case welcome, name, focus, offer }
    @State private var page: Page = .welcome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Going forward: the new page comes in from the right and the old one leaves to the left
    /// (like a normal iPhone push). Going back: the reverse.
    @State private var forward = true
    /// Answers collected so far.
    @State private var nameText = ""
    @State private var focusAreas: [String] = []
    /// The sign-in screen on top of setup (from welcome or the offer's Log In).
    @State private var accountMode: AccountFlowView.Mode?

    var body: some View {
        ZStack {
            switch page {
            case .welcome, .name:
                OnboardingWelcomeView(enteringName: page == .name, name: $nameText,
                                      onStart: { go(.name) },
                                      onHaveAccount: { accountMode = .logIn },
                                      onBack: { go(.welcome) },
                                      onContinue: { go(.focus) })
                    .transition(push)
            case .focus:
                OnboardingFocusView(umbrellas: apiClient.catalog.umbrellas,
                                    selected: $focusAreas,
                                    onBack: { go(.name) },
                                    onContinue: {
                                        // Already subscribed on this Apple account: no offer to show.
                                        if purchases.isSubscribed {
                                            finishSubscribed()
                                        } else {
                                            go(.offer)
                                        }
                                    })
                    .transition(push)
            case .offer:
                OnboardingOfferView(
                    onSubscribed: { signed in
                        // Trial started: an account is required next (plan doc, rule 1).
                        Task {
                            await appSync.recordPurchase(signedTransaction: signed)
                            finishSubscribed()
                        }
                    },
                    onRestored: {
                        // A subscription on this Apple account: an account is required, the same
                        // as after a new trial. If the subscription already has one, the pointer
                        // screen leads to it (plan doc, rules 2 and 3).
                        finishSubscribed()
                    },
                    onBasic: finish,
                    onClose: finish,
                    onLogIn: { accountMode = .logIn })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fullScreenCover(item: $accountMode) { mode in
            AccountFlowView(mode: mode) { signedIn in
                accountMode = nil
                accountFinished(mode: mode, signedIn: signedIn)
            }
        }
        .onAppear { OrientationHelper.lockParentPortrait() }
        // Off to the games: sideways again. Not when the account screens take over (after the
        // trial, or after signing out): they're upright, and this runs after they've appeared.
        .onDisappear { if appSync.accountCheck == nil { OrientationHelper.restoreAppDefault() } }
    }

    private var push: AnyTransition {
        forward
            ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
            : .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
    }

    private func go(_ next: Page) {
        guard page != next else { return }
        if (page == .welcome && next == .name) || (page == .name && next == .welcome) {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.38)) {
                page = next
            }
            return
        }
        // Set the direction first, so the page that's leaving already has the right slide when
        // the page changes on the next pass.
        forward = next.rawValue > page.rawValue
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: BM.transitionDuration)) { page = next }
        }
    }

    /// After the sign-in screen closes. A child put back from the account means setup is over
    /// (the app moves on by itself); otherwise:
    private func accountFinished(mode: AccountFlowView.Mode, signedIn: Bool) {
        guard !profileStore.hasProfile else { return }
        switch mode {
        case .logIn where page == .welcome:
            // Signed in but no child saved on the account yet: carry on with setup.
            if signedIn { go(.name) }
        case .logIn, .createAccount, .required, .confirmIdentity:
            // From the offer: save these answers to the account and go in.
            if signedIn { finish(); appSync.syncSoon() }
        }
    }

    /// Setup is done and this Apple ID pays (a new trial, Restore Purchases, or already
    /// subscribed). The child is saved to the phone, then, if nobody is
    /// signed in, the account screens take over (no skip; plan doc rules 1 and 7). Saving first
    /// means closing the app there loses nothing: the next launch asks for the account again.
    private func finishSubscribed() {
        Task {
            await appSync.runAccountCheck(beforeShowing: finish)
            if appSync.accountCheck == nil { finish() }   // already signed in: straight home
            appSync.syncSoon()
        }
    }

    /// Saves the profile; the app then shows the home screen.
    private func finish() {
        profileStore.save(ChildProfile(name: nameText, focusAreas: focusAreas))
    }
}
