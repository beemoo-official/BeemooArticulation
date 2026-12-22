import SwiftUI

/// The account check (plan doc, "Account and subscription model", rules 2 and 3): this phone's
/// Apple ID pays and nobody is signed in, so the parent needs a Beemoo account before going on.
///
/// - The subscription already has an account: the pointer screen names it, so the parent logs in
///   to it and gets their child back, instead of starting a second account by mistake.
/// - It has none: "Create your account", with no way to skip.
struct AccountCheckView: View {
    let check: AppSync.AccountCheck

    @Environment(AppSync.self) private var appSync
    @State private var flow: AccountFlowView.Mode?

    var body: some View {
        Group {
            switch check {
            case .createAccount:
                AccountFlowView(mode: .required) { _ in }
            case .pointer(let email):
                pointer(email)
                    .fullScreenCover(item: $flow) { mode in
                        // Signing in clears the check (AppSync.afterAccountSignIn); closing comes back here.
                        AccountFlowView(mode: mode) { _ in flow = nil }
                    }
            }
        }
        .onAppear { OrientationHelper.lockParentPortrait() }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func pointer(_ email: String) -> some View {
        ZStack {
            Color.bmCream.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    Image("beemoo_fly")
                        .resizable().scaledToFit()
                        .frame(height: isPad ? 150 : 110)
                        .accessibilityHidden(true)
                    VStack(spacing: 8) {
                        Text("You already have a Beemoo account")
                            .font(.baloo2(isPad ? 34 : 28))
                            .foregroundStyle(Color.bmNavy)
                            .multilineTextAlignment(.center)
                        Text("Your subscription is used by \(email). A new account starts fresh, without your child's progress.")
                            .font(.nunito(16))
                            .foregroundStyle(Color.bmNavy62)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, 6)

                    Button { flow = .logIn } label: {
                        Text("Log in to \(email)")
                            .font(.baloo2(22))
                            .foregroundStyle(Color.bmNavy)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity)
                            .frame(height: 58)
                    }
                    .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 20, depth: 6))

                    Button("Create a new account") { flow = .createAccount }
                        .font(.nunito(16, weight: .extraBold))
                        .foregroundStyle(Color.bmBlue)
                        .frame(minHeight: BM.hitTarget)
                }
                .padding(.horizontal, 28)
                .padding(.top, 56)
                .padding(.bottom, 32)
                .frame(maxWidth: 375 + 56)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

#Preview("Pointer screen") {
    AccountCheckView(check: .pointer(maskedEmail: "m•••@gmail.com"))
        .environment(AppSync())
        .environment(APIClient())
}

#Preview("Account required") {
    AccountCheckView(check: .createAccount)
        .environment(AppSync())
        .environment(APIClient())
}
