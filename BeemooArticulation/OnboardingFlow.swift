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

    private enum Page { case welcome, name, focus, offer }
    @State private var page: Page = .welcome
    /// Answers collected so far.
    @State private var nameText = ""
    @State private var focusAreas: [String] = []
    /// The sign-in screen on top of setup (from welcome, the offer, or after the trial starts).
    @State private var accountMode: AccountFlowView.Mode?

    var body: some View {
        ZStack {
            switch page {
            case .welcome:
                OnboardingWelcomeView(onStart: { go(.name) },
                                      onHaveAccount: { accountMode = .logIn })
                    .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
            case .name:
                OnboardingNameView(name: $nameText, onBack: { go(.welcome) }, onContinue: { go(.focus) })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .focus:
                OnboardingFocusView(umbrellas: apiClient.catalog.umbrellas,
                                    selected: $focusAreas,
                                    onBack: { go(.name) },
                                    onContinue: {
                                        // Already subscribed on this Apple account: no offer to show.
                                        if purchases.isSubscribed {
                                            finish()
                                            appSync.syncSoon()
                                        } else {
                                            go(.offer)
                                        }
                                    })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .offer:
                OnboardingOfferView(
                    onSubscribed: { signed in
                        // Trial started: record it, then offer (optionally) to create an account.
                        Task {
                            await appSync.recordPurchase(signedTransaction: signed)
                            accountMode = .afterTrial(childName: nameText.isEmpty ? nil : nameText)
                        }
                    },
                    onRestored: {
                        // A subscription on this Apple account: bring back the child saved on the
                        // server if there is one, otherwise keep these answers.
                        Task {
                            if await appSync.onLaunch() == false {
                                finish()
                                appSync.syncSoon()
                            }
                        }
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
        .onAppear { OrientationHelper.lockOnboardingPortrait() }
        .onDisappear { OrientationHelper.restoreAppDefault() }
    }

    private func go(_ next: Page) {
        withAnimation(.easeInOut(duration: BM.transitionDuration)) { page = next }
    }

    /// After the sign-in screen closes. A child put back from the account means setup is over
    /// (the app moves on by itself); otherwise:
    private func accountFinished(mode: AccountFlowView.Mode, signedIn: Bool) {
        guard !profileStore.hasProfile else { return }
        switch mode {
        case .logIn where page == .welcome:
            // Signed in but no child saved on the account yet: carry on with setup.
            if signedIn { go(.name) }
        case .logIn, .createAccount:
            // From the offer: save these answers to the account and go in.
            if signedIn { finish(); appSync.syncSoon() }
        case .afterTrial:
            // Whether they made an account or said "Not now", the trial has started.
            finish()
            appSync.syncSoon()
        }
    }

    /// Saves the profile; the app then shows the home screen.
    private func finish() {
        profileStore.save(ChildProfile(name: nameText, focusAreas: focusAreas))
    }
}
