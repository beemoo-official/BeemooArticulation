import AuthenticationServices
import CryptoKit
import GoogleSignIn
import GoogleSignInSwift
import SwiftUI

/// "Log in" and "Create your account": how a parent signs into a Beemoo account.
///
/// Laid out after ABCmouse's sign-up page: Beemoo, a title, and rounded option buttons
/// (Sign in with Apple, Google, then email). Email works by a 6-digit code — the same code
/// signs in an existing account or creates a new one, so there's no password to remember.
/// Under the options: the Terms / Privacy notice and, outside the US, the marketing-email opt-out
/// box (see the plan doc and TODO.md for the legal review).
struct AccountFlowView: View {
    enum Mode: Identifiable {
        case logIn
        case createAccount
        /// The account check: this Apple ID pays and nobody is signed in. Same as createAccount,
        /// but there's no way to close it.
        case required
        /// Before "Delete my account": the server needs a sign-in made just now.
        case confirmIdentity
        var id: String {
            switch self {
            case .logIn: "logIn"
            case .createAccount: "create"
            case .required: "required"
            case .confirmIdentity: "confirmIdentity"
            }
        }
    }

    let mode: Mode
    /// true once signed in (and the child put back or data sent); false if closed.
    let onDone: (Bool) -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(AppSync.self) private var appSync

    private enum Step { case choose, email, code }
    @State private var step: Step = .choose
    @State private var email = ""
    @State private var code = ""
    @State private var optOut = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var fieldFocused: Bool
    /// The random value for this Sign in with Apple attempt (Apple gets its SHA-256).
    @State private var appleNonce = ""
    /// "Sign in again": the device's sign-in when this opened, put back if a different account signs in.
    @State private var previousSignIn: BackendSession.SavedSignIn?

    /// The parent's region decides the marketing-email wording (US: notice; elsewhere: opt-out box).
    private let country = Locale.current.region?.identifier ?? ""
    private var inUS: Bool { country == "US" }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.bmCream.ignoresSafeArea()
                .onTapGesture { fieldFocused = false }

            GeometryReader { geo in
            ScrollView {
                VStack(spacing: 18) {
                    Image("beemoo_fly")
                        .resizable().scaledToFit()
                        .frame(height: isPad ? 150 : 110)
                        .accessibilityHidden(true)
                    switch step {
                    case .choose: chooseStep
                    case .email: emailStep
                    case .code: codeStep
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 56)
                .padding(.bottom, 32)
                // 375 wide inside the padding: Apple's sign-in button can't be wider than that.
                .frame(maxWidth: 375 + 56)
                .frame(maxWidth: .infinity)
                // On iPad there's room to spare: centre the content on the screen, not at the top.
                .frame(minHeight: isPad ? geo.size.height : 0, alignment: .center)
            }
            .scrollDismissesKeyboard(.interactively)
            }

            topButton
                .padding(.leading, 16)
                .padding(.top, 8)
        }
        .overlay {
            // Signing in after Apple's sheet: the email steps show their own spinner.
            if busy && step == .choose {
                ProgressView().controlSize(.large).tint(Color.bmNavy)
            }
        }
        .disabled(busy)
        // A parents' screen: always upright on iPhone, wherever it's opened from.
        .onAppear {
            OrientationHelper.lockParentPortrait()
            if case .confirmIdentity = mode, previousSignIn == nil { previousSignIn = appSync.session.savedSignIn }
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    // MARK: - Steps

    private var title: String {
        switch mode {
        case .logIn: "Log in"
        case .createAccount, .required: "Create your account"
        case .confirmIdentity: "Sign in again"
        }
    }

    private var subtitle: String {
        switch mode {
        case .logIn: "Use the email or account you signed up with."
        case .confirmIdentity: "To delete your account, sign in the same way as before."
        case .createAccount, .required: "Your child's progress is saved to it and comes back on any device."
        }
    }

    private var chooseStep: some View {
        VStack(spacing: 14) {
            heading(title, subtitle)
            SignInWithAppleButton(.continue, onRequest: prepareAppleRequest, onCompletion: appleFinished)
                .signInWithAppleButtonStyle(.black)
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            if let googleLogo = Self.googleLogo {
                // Our own button with Google's official "G" (from Google's sign-in package), the same
                // size and style as the email button.
                optionButton("Continue with Google", action: startGoogleSignIn) {
                    Image(uiImage: googleLogo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                }
            } else {
                // Logo not found in the package: Google's ready-made button instead.
                GoogleSignInButton(scheme: .light, style: .wide, state: busy ? .disabled : .normal,
                                   action: startGoogleSignIn)
                    .frame(height: 58)
                    .accessibilityLabel("Continue with Google")
            }
            optionButton("Continue with Email", systemImage: "envelope") { go(.email) }
            errorLine
            legalNotice
        }
    }

    private var emailStep: some View {
        VStack(spacing: 14) {
            heading("What's your email?", "We'll send you a 6-digit code. No password needed.")
            TextField("Email address", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .onSubmit(sendCode)
                .focused($fieldFocused)
                .font(.nunito(18, weight: .bold))
                .padding(.horizontal, 16)
                .frame(height: 56)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(fieldFocused ? Color.bmBlue : Color.bmNavy09, lineWidth: 2))
            errorLine
            primaryButton("Email me a code", enabled: looksLikeEmail, action: sendCode)
            legalNotice
        }
        .onAppear { fieldFocused = true }
    }

    private var codeStep: some View {
        VStack(spacing: 14) {
            heading("Check your email", "Enter the 6-digit code we sent to \(email.trimmingCharacters(in: .whitespaces)). It works for 15 minutes.")
            TextField("123456", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .focused($fieldFocused)
                .font(.baloo2(34))
                .tracking(8)
                .frame(height: 64)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(fieldFocused ? Color.bmBlue : Color.bmNavy09, lineWidth: 2))
                .onChange(of: code) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(6))
                    if digits != new { code = digits }
                    if digits.count == 6 { verify() }
                }
            errorLine
            primaryButton("Continue", enabled: code.count == 6, action: verify)
            HStack(spacing: 16) {
                Button("Send a new code", action: sendCode)
                Button("Use a different email") { code = ""; go(.email) }
            }
            .font(.nunito(14, weight: .bold))
            .foregroundStyle(Color.bmBlue)
            #if DEBUG
            Text("Testing: until email sending is set up, the code is in the server log (docker compose logs backend).")
                .font(.nunito(11))
                .foregroundStyle(Color.bmNavy50)
                .multilineTextAlignment(.center)
            #endif
        }
        .onAppear { fieldFocused = true }
    }

    // MARK: - Actions

    private var looksLikeEmail: Bool {
        let e = email.trimmingCharacters(in: .whitespaces)
        guard let at = e.firstIndex(of: "@") else { return false }
        return e.distance(from: e.startIndex, to: at) > 0 && e[at...].contains(".") && !e.contains(" ")
    }

    private func sendCode() {
        guard looksLikeEmail, !busy else { return }
        busy = true
        error = nil
        Task {
            let result = await appSync.session.startEmailCode(
                baseURL: apiClient.baseURL, email: email.trimmingCharacters(in: .whitespaces),
                country: country, marketingOptOut: !inUS && optOut)
            busy = false
            switch result {
            case .ok, .signedIn: code = ""; go(.code)
            case .refused(let why), .failed(let why): error = why
            }
        }
    }

    private func verify() {
        guard code.count == 6, !busy else { return }
        busy = true
        error = nil
        Task {
            let result = await appSync.session.verifyEmailCode(
                baseURL: apiClient.baseURL, email: email.trimmingCharacters(in: .whitespaces), code: code)
            switch result {
            case .signedIn:
                await finishSignIn()
            case .refused(let why), .failed(let why):
                busy = false
                code = ""
                error = why
            case .ok:
                busy = false
            }
        }
    }

    // MARK: - Sign in with Apple

    /// Only the email is asked for (no name: Beemoo doesn't need it).
    private func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        error = nil
        appleNonce = Self.randomNonce()
        request.requestedScopes = [.email]
        request.nonce = SHA256.hash(data: Data(appleNonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func appleFinished(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let failure):
            // Closing Apple's sheet isn't an error.
            if (failure as? ASAuthorizationError)?.code != .canceled {
                error = "Apple sign-in didn't work. Try again, or use email."
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                error = "Apple sign-in didn't work. Try again, or use email."
                return
            }
            busy = true
            Task {
                let result = await appSync.session.signInWithApple(
                    baseURL: apiClient.baseURL, identityToken: identityToken, nonce: appleNonce,
                    country: country, marketingOptOut: !inUS && optOut, appleUserID: credential.user,
                    authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) })
                switch result {
                case .signedIn:
                    await finishSignIn()
                case .refused(let why), .failed(let why):
                    busy = false
                    error = why
                case .ok:
                    busy = false
                }
            }
        }
    }

    // MARK: - Continue with Google

    private func startGoogleSignIn() {
        guard !busy, let presenter = Self.topViewController() else { return }
        error = nil
        let nonce = Self.randomNonce()
        // Google gets the SHA-256; the server gets the value itself and checks it's in the token.
        let hashed = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        GIDSignIn.sharedInstance.signIn(withPresenting: presenter, hint: nil, additionalScopes: nil,
                                        nonce: hashed) { result, failure in
            // Google answers on the main thread; say so, since this touches the screen's state.
            MainActor.assumeIsolated {
                googleFinished(result: result, failure: failure, nonce: nonce)
            }
        }
    }

    private func googleFinished(result: GIDSignInResult?, failure: Error?, nonce: String) {
        if let failure {
            // Closing Google's sheet isn't an error.
            if (failure as NSError).code != GIDSignInError.canceled.rawValue {
                error = "Google sign-in didn't work. Try again, or use email."
            }
            return
        }
        guard let idToken = result?.user.idToken?.tokenString else {
            error = "Google sign-in didn't work. Try again, or use email."
            return
        }
        // Beemoo keeps its own sign-in; Google's session on the phone isn't needed.
        GIDSignIn.sharedInstance.signOut()
        busy = true
        Task {
            let outcome = await appSync.session.signInWithGoogle(
                baseURL: apiClient.baseURL, idToken: idToken, nonce: nonce,
                country: country, marketingOptOut: !inUS && optOut)
            switch outcome {
            case .signedIn:
                await finishSignIn()
            case .refused(let why), .failed(let why):
                busy = false
                error = why
            case .ok:
                busy = false
            }
        }
    }

    /// Google's official "G" logo, shipped inside Google's sign-in package (image "google" in the
    /// package's resource bundle). nil if it can't be found.
    private static let googleLogo: UIImage? = {
        for name in ["GoogleSignIn_GoogleSignIn", "GoogleSignIn"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "bundle"),
               let bundle = Bundle(url: url),
               let image = UIImage(named: "google", in: bundle, with: nil) {
                return image
            }
        }
        return nil
    }()

    /// The screen currently on top (this sign-in screen is itself presented full screen).
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    /// 32 random bytes as hex.
    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Signed in. Normally that account is used from now on. "Sign in again" only checks it's the
    /// same account: a different one is undone (the device stays as it was) and the parent is told.
    private func finishSignIn() async {
        if case .confirmIdentity = mode, let previous = previousSignIn {
            let result = await appSync.confirmIdentity(previous: previous)
            busy = false
            if result == .sameAccount {
                onDone(true)
            } else {
                code = ""
                go(.choose)
                error = "That's a different account. Sign in as \(previous.email.map(BackendSession.mask) ?? "before")."
            }
            return
        }
        await appSync.afterAccountSignIn()
        busy = false
        onDone(true)
    }

    private func go(_ next: Step) {
        error = nil
        withAnimation(.easeInOut(duration: BM.transitionDuration)) { step = next }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var topButton: some View {
        if step == .choose, case .required = mode {
            EmptyView()
        } else if step == .choose {
            Button { onDone(false) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Color.bmNavy)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.white))
            }
            .accessibilityLabel("Close")
        } else {
            ChunkyBackButton { go(step == .code ? .email : .choose) }
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.baloo2(isPad ? 34 : 28))
                .foregroundStyle(Color.bmNavy)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.nunito(15))
                .foregroundStyle(Color.bmNavy62)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    /// White rounded button with an icon, like ABCmouse's sign-up options.
    private func optionButton(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        optionButton(label, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .semibold))
        }
    }

    private func optionButton<Icon: View>(_ label: String, action: @escaping () -> Void,
                                          @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                icon()
                    .frame(width: 28)
                Text(label)
                    .font(.nunito(18, weight: .extraBold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.bmNavy)
            .padding(.horizontal, 20)
            .frame(height: 58)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.bmBlue.opacity(0.45), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func primaryButton(_ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Text(label).opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(Color.bmNavy) }
            }
            .font(.baloo2(22))
            .foregroundStyle(Color.bmNavy)
            .frame(maxWidth: .infinity)
            .frame(height: 58)
        }
        .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 20, depth: 6))
        .disabled(!enabled || busy)
        .opacity(enabled ? 1 : 0.5)
    }

    @ViewBuilder
    private var errorLine: some View {
        if let error {
            Text(error)
                .font(.nunito(14, weight: .bold))
                .foregroundStyle(Color(hex: "C62828"))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Terms / Privacy, and the marketing-email rule for the parent's region.
    private var legalNotice: some View {
        VStack(spacing: 10) {
            Group {
                if inUS {
                    Text("By continuing, you agree to the [Terms & Conditions](\(OnboardingOfferView.termsURL.absoluteString)) and [Privacy Policy](\(OnboardingOfferView.privacyURL.absoluteString)), and to receive emails from Beemoo. You can unsubscribe anytime.")
                } else {
                    Text("By continuing, you agree to the [Terms & Conditions](\(OnboardingOfferView.termsURL.absoluteString)) and [Privacy Policy](\(OnboardingOfferView.privacyURL.absoluteString)).")
                }
            }
            .font(.nunito(12))
            .foregroundStyle(Color.bmNavy62)
            .tint(Color.bmBlue)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            if !inUS {
                Button { optOut.toggle() } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: optOut ? "checkmark.square.fill" : "square")
                            .font(.system(size: 20))
                            .foregroundStyle(optOut ? Color.bmBlue : Color.bmNavy50)
                        Text("I'd rather not get emails from Beemoo about news and offers.")
                            .font(.nunito(13, weight: .bold))
                            .foregroundStyle(Color.bmNavy)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(optOut ? .isSelected : [])
            }
        }
        .padding(.top, 6)
    }
}
