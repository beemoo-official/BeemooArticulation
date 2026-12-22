import StoreKit
import SwiftUI

/// Grown-ups → Account. Signed in: the email (masked) and "Sign out". Not signed in: "Log in" and
/// "Create account" (optional for free families; subscribers are asked for one by the account check).
struct AccountView: View {
    @Environment(AppSync.self) private var appSync
    @State private var accountMode: AccountFlowView.Mode?
    @State private var signingOut = false
    // "Delete my account" (Apple requires it): a subscription step first for subscribers, then a
    // final "can't be undone" confirmation.
    @State private var showSubscriptionStep = false
    @State private var showDeleteConfirm = false
    @State private var showManageSubscription = false
    @State private var deleting = false
    @State private var deleteError: String?
    @State private var signOutError: String?
    /// The account being deleted, while the parent signs in again to confirm.
    @State private var deletingEmail: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if appSync.session.hasAccount {
                    card {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Signed in as")
                                .font(.nunito(13))
                                .foregroundStyle(Color.bmNavy62)
                            Text(appSync.session.maskedEmail ?? "your account")
                                .font(.baloo2(18))
                                .foregroundStyle(Color.bmNavy)
                            Text("Progress is saved to this account and comes back on any device you sign in on.")
                                .font(.nunito(13))
                                .foregroundStyle(Color.bmNavy62)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button {
                        signingOut = true
                        signOutError = nil
                        Task {
                            if await appSync.signOut() == .failed {
                                signOutError = "Couldn't sign out right now. Check your connection."
                            }
                            signingOut = false
                        }
                    } label: {
                        Text(signingOut ? "Signing out…" : "Sign out")
                            .font(.nunito(16, weight: .extraBold))
                            .foregroundStyle(Color(hex: "C62828"))
                            .frame(maxWidth: .infinity, minHeight: BM.hitTarget)
                    }
                    .disabled(signingOut || deleting)
                    if let signOutError {
                        Text(signOutError)
                            .font(.nunito(13, weight: .bold))
                            .foregroundStyle(Color(hex: "C62828"))
                            .frame(maxWidth: .infinity)
                    }

                    Button { startDelete() } label: {
                        HStack(spacing: 8) {
                            Text(deleting ? "Deleting account…" : "Delete my account")
                            if deleting { ProgressView().controlSize(.small) }
                        }
                        .font(.nunito(14, weight: .bold))
                        .foregroundStyle(Color(hex: "C62828"))
                        .frame(maxWidth: .infinity, minHeight: BM.hitTarget)
                    }
                    .disabled(deleting || signingOut)
                    .padding(.top, 24)
                } else {
                    card {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No account")
                                .font(.baloo2(18))
                                .foregroundStyle(Color.bmNavy)
                            Text("An account is optional. With one, progress is saved and comes back if you change phones.")
                                .font(.nunito(13))
                                .foregroundStyle(Color.bmNavy62)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 12) {
                        Button { accountMode = .logIn } label: {
                            Text("Log in").frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.chunky(.white, side: Color.bmNavy09, radius: 16, depth: 4))
                        Button { accountMode = .createAccount } label: {
                            Text("Create account").frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 16, depth: 4))
                    }
                    .font(.nunito(16, weight: .extraBold))
                    .foregroundStyle(Color.bmNavy)
                }
            }
            .padding(.horizontal, BM.sectionPadH)
            .padding(.vertical, 16)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.bmCream)
        .navigationTitle("Account")
        .fullScreenCover(item: $accountMode) { mode in
            AccountFlowView(mode: mode) { signedIn in
                accountMode = nil
                if case .confirmIdentity = mode { confirmedIdentity(signedIn: signedIn) }
            }
        }
        .alert("Your subscription won't stop", isPresented: $showSubscriptionStep) {
            Button("Manage subscription") { showManageSubscription = true }
            Button("Continue deleting") { showDeleteConfirm = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Beemoo subscription is billed by Apple and won't stop when you delete your account. Cancel it first so you're not charged again.")
        }
        .alert("Delete your Beemoo account?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { deleteAccount() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your account and every child's profile, levels and practice history, from this iPhone and from Beemoo's server. It can't be undone.")
        }
        .alert("Nothing was deleted", isPresented: Binding(get: { deleteError != nil },
                                                          set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
        // Apple's own subscription page, inside the app (Apple's guidance for account deletion).
        .manageSubscriptionsSheet(isPresented: $showManageSubscription)
    }

    /// Subscribers first hear that Apple keeps billing until they cancel; everyone gets the final step.
    private func startDelete() {
        Task {
            if await AppSync.hasSubscription() {
                showSubscriptionStep = true
            } else {
                showDeleteConfirm = true
            }
        }
    }

    private func deleteAccount() {
        deleting = true
        Task {
            let result = await appSync.deleteAccount()
            deleting = false
            switch result {
            case .deleted: break   // signed out and back at the start by itself
            case .failed(let why): deleteError = why
            case .needsSignIn:
                // The server wants a sign-in made just now (deleting can't be undone).
                deletingEmail = appSync.session.email
                accountMode = .confirmIdentity
            }
        }
    }

    /// Back from "Sign in again": carry on deleting, but only the same account.
    private func confirmedIdentity(signedIn: Bool) {
        let expected = deletingEmail
        deletingEmail = nil
        guard signedIn else { return }   // closed: nothing deleted
        guard let expected, appSync.session.email?.caseInsensitiveCompare(expected) == .orderedSame else {
            deleteError = "That's a different account, so nothing was deleted."
            return
        }
        deleteAccount()
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: BM.cardRadius).fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: BM.cardRadius)
                        .stroke(Color.bmNavy09, lineWidth: BM.cardBorderWidth))
            }
    }
}
