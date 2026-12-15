import SwiftUI

/// Grown-ups → Account. Signed in: the email and "Sign out". Not signed in: "Log in" and
/// "Create account" (optional — the app works the same without one).
struct AccountView: View {
    @Environment(AppSync.self) private var appSync
    @State private var accountMode: AccountFlowView.Mode?
    @State private var signingOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if appSync.session.hasAccount {
                    card {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Signed in as")
                                .font(.nunito(13))
                                .foregroundStyle(Color.bmNavy62)
                            Text(appSync.session.email ?? "your account")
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
                        Task {
                            await appSync.signOut()
                            signingOut = false
                        }
                    } label: {
                        Text(signingOut ? "Signing out…" : "Sign out")
                            .font(.nunito(16, weight: .extraBold))
                            .foregroundStyle(Color(hex: "C62828"))
                            .frame(maxWidth: .infinity, minHeight: BM.hitTarget)
                    }
                    .disabled(signingOut)
                    Text("Signing out keeps everything on this iPhone; it just stops saving to the account.")
                        .font(.nunito(12))
                        .foregroundStyle(Color.bmNavy50)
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
            AccountFlowView(mode: mode) { _ in accountMode = nil }
        }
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
