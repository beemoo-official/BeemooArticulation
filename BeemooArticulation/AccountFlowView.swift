import AuthenticationServices
import CryptoKit
import GoogleSignIn
import GoogleSignInSwift
import SwiftUI

/// "Log in" and "Create your account": how a parent signs into a Beemoo account.
///
/// Laid out after ABCmouse's sign-up page: Beemoo, a title, and rounded option buttons
/// (Sign in with Apple, Google, then email). Apple and Google sign in, or create the account, from
/// any of these screens. Email (roadmap 2, L1-L3):
/// - Create your account: email and a password, then the 6-digit code emailed to confirm the email.
/// - Log in: email, then the password, or "Email me a code instead", or "Forgot password?" (a code
///   and a new password). Asking for a code never says whether the email has an account.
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

    private enum Step { case choose, email, password, code, reset }
    @State private var step: Step = .choose
    @State private var email = ""
    @State private var code = ""
    /// Create: the chosen password. Log in: the password typed. Only kept on this screen, in memory.
    @State private var password = ""
    /// Forgot password: the new one.
    @State private var newPassword = ""
    /// Create: the id the server gave this sign-up; it goes back with the code. Replaced only when
    /// a new code was really sent.
    @State private var signupId = ""
    /// What the code on the code screen is for.
    private enum CodeFor { case logIn, signUp }
    @State private var codeFor: CodeFor = .logIn
    /// A short note under the code field, e.g. "Check your email again."
    @State private var note: String?
    /// On a create-account screen, the parent chose "Already have an account? Log in".
    @State private var logInInstead = false
    @State private var optOut = false
    @State private var busy = false
    @State private var error: String?
    enum Field: Hashable { case email, password, newPassword, code }
    @FocusState private var focusedField: Field?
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
                .onTapGesture { focusedField = nil }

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
                    case .password: passwordStep
                    case .code: codeStep
                    case .reset: resetStep
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 56)
                .padding(.bottom, 32)
                // A tap on empty space closes the keyboard (buttons and fields still get theirs).
                .contentShape(Rectangle())
                .onTapGesture { focusedField = nil }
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
        case .createAccount, .required: logInInstead ? "Log in" : "Create your account"
        case .confirmIdentity: "Sign in again"
        }
    }

    private var subtitle: String {
        switch mode {
        case .logIn: return "Use the email or account you signed up with."
        case .confirmIdentity: return "To delete your account, sign in the same way as before."
        case .createAccount, .required:
            return logInInstead ? "Use the email or account you signed up with."
                                : "Your child's progress is saved to it and comes back on any device."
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
            logInInsteadLink
            legalNotice
        }
    }

    /// Creating an account (any screen that makes one), not logging in.
    private var creating: Bool {
        switch mode {
        case .createAccount, .required: !logInInstead
        case .logIn, .confirmIdentity: false
        }
    }

    /// "Sign in again" knows the account: its email is filled in and can't be changed, so only
    /// that account can be signed into by email (and no password reset is offered there).
    private var lockedEmail: String? {
        guard case .confirmIdentity = mode, let known = previousSignIn?.email, !known.isEmpty else { return nil }
        return known
    }

    /// On a create screen: switch to logging in (or back), starting the email part afresh.
    private func switchToLogIn(_ on: Bool) {
        logInInstead = on
        forgetTyped()
        go(on ? .email : .choose)
    }

    /// Clears what was typed for an email attempt (when leaving it), so nothing carries over.
    private func forgetTyped() {
        password = ""
        newPassword = ""
        code = ""
        signupId = ""
    }

    @ViewBuilder
    private var logInInsteadLink: some View {
        switch mode {
        case .createAccount, .required:
            linkButton(logInInstead ? "New to Beemoo? Create an account" : "Already have an account? Log in") {
                switchToLogIn(!logInInstead)
            }
            .font(.nunito(15, weight: .bold))
        case .logIn, .confirmIdentity:
            EmptyView()
        }
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespaces) }

    private var isConfirming: Bool {
        if case .confirmIdentity = mode { return true }
        return false
    }

    private var emailStep: some View {
        VStack(spacing: 14) {
            if creating {
                heading("Create your account", "Your email and a password for Beemoo.")
            } else {
                heading("What's your email?", "The one you use for Beemoo.")
            }
            TextField("Email address", text: $email)
                // .username (with the email keyboard) is what Password AutoFill pairs with the
                // password on the next screen.
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .disabled(lockedEmail != nil)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(creating ? .next : .continue)
                .onSubmit { if creating { focusedField = .password } else { emailContinue() } }
                .focused($focusedField, equals: .email)
                .modifier(FieldStyle(focused: focusedField == .email))
            if creating {
                PasswordField(placeholder: "Choose a password", text: $password, isNew: true,
                              focus: $focusedField, field: .password, onSubmit: emailContinue)
                Text("At least 8 characters. Not something easy to guess.")
                    .font(.nunito(13))
                    .foregroundStyle(Color.bmNavy62)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            errorLine
            primaryButton("Continue", enabled: looksLikeEmail && (!creating || password.count >= 8),
                          action: emailContinue)
            logInInsteadLink
            if creating { legalNotice }
        }
        .onAppear {
            if let lockedEmail { email = lockedEmail }
            focusedField = lockedEmail == nil ? .email : (creating ? .password : nil)
        }
    }

    private var passwordStep: some View {
        VStack(spacing: 14) {
            heading("Enter your password", trimmedEmail)
            PasswordField(placeholder: "Password", text: $password, isNew: false,
                          focus: $focusedField, field: .password, onSubmit: logInWithPassword)
            // Both choices right under the field, so the keyboard never hides them. No "Forgot
            // password?" while confirming identity: a reset changes the password (and signs out
            // other devices) before the app could check it's the same account.
            HStack {
                linkButton("Email me a code instead", action: sendLogInCode)
                Spacer(minLength: 12)
                if lockedEmail == nil, !isConfirming {
                    linkButton("Forgot password?", action: sendResetCode)
                }
            }
            .font(.nunito(14, weight: .bold))
            .padding(.top, -8)
            errorLine
            primaryButton("Log in", enabled: !password.isEmpty, action: logInWithPassword)
            .foregroundStyle(Color.bmBlue)
        }
        .onAppear { focusedField = .password }
    }

    private var codeStep: some View {
        VStack(spacing: 14) {
            switch codeFor {
            case .logIn:
                heading("Check your email", "If an account exists for \(trimmedEmail), you'll receive a 6-digit code. It works for 15 minutes.")
            case .signUp:
                heading("Confirm your email", "Enter the 6-digit code we sent to \(trimmedEmail). It works for 15 minutes. If this email already has a Beemoo account, the email says so instead: go back and log in.")
            }
            CodeField(code: $code, focus: $focusedField, onComplete: verify)
            noteLine
            errorLine
            primaryButton("Continue", enabled: code.count == 6, action: verify)
            HStack(spacing: 16) {
                linkButton("Send a new code", action: resend)
                if lockedEmail == nil {
                    linkButton("Use a different email") { forgetTyped(); go(.email) }
                }
            }
            .font(.nunito(14, weight: .bold))
            .foregroundStyle(Color.bmBlue)
            if codeFor == .signUp { logInInsteadLink }
        }
        .onAppear { focusedField = .code }
    }

    private var resetStep: some View {
        VStack(spacing: 14) {
            heading("Choose a new password", "If an account exists for \(trimmedEmail), you'll receive a 6-digit code. Enter it with your new password. Other devices will be signed out.")
            CodeField(code: $code, focus: $focusedField, onComplete: { focusedField = .newPassword })
            PasswordField(placeholder: "New password", text: $newPassword, isNew: true,
                          focus: $focusedField, field: .newPassword, onSubmit: finishReset)
            Text("At least 8 characters. Not something easy to guess.")
                .font(.nunito(13))
                .foregroundStyle(Color.bmNavy62)
                .frame(maxWidth: .infinity, alignment: .leading)
            noteLine
            errorLine
            primaryButton("Save and log in", enabled: code.count == 6 && newPassword.count >= 8, action: finishReset)
            linkButton("Send a new code", action: resendReset)
                .font(.nunito(14, weight: .bold))
        }
        .onAppear { focusedField = .code }
    }

    // MARK: - Actions

    private var looksLikeEmail: Bool {
        let e = trimmedEmail
        guard let at = e.firstIndex(of: "@") else { return false }
        return e.distance(from: e.startIndex, to: at) > 0 && e[at...].contains(".") && !e.contains(" ")
    }

    /// The email screen's Continue: create sends the sign-up; log in asks for the password next.
    private func emailContinue() {
        guard looksLikeEmail, !busy else { return }
        if creating {
            guard password.count >= 8 else { return }
            startSignUp(isResend: false)
        } else {
            password = ""
            go(.password)
        }
    }

    /// Create, step 1 (and "Send a new code" on its code screen). The id is only replaced when a
    /// new code really went out, so a failed resend leaves the last code working.
    private func startSignUp(isResend: Bool) {
        guard !busy else { return }
        run {
            let result = await appSync.session.startEmailSignUp(
                baseURL: apiClient.baseURL, email: trimmedEmail, password: password,
                country: country, marketingOptOut: !inUS && optOut)
            busy = false
            switch result {
            case .codeSent(let id):
                signupId = id
                codeFor = .signUp
                code = ""
                if isResend { note = "Check your email again."; focusedField = .code } else { go(.code) }
            case .refused(let why), .failed(let why):
                error = why
            }
        }
    }

    private func logInWithPassword() {
        guard !password.isEmpty, !busy else { return }
        run {
            let result = await appSync.session.signInWithPassword(
                baseURL: apiClient.baseURL, email: trimmedEmail, password: password)
            await handleSignIn(result) { password = "" }
        }
    }

    /// Log in, "Email me a code instead" (and "Send a new code" on its code screen).
    private func sendLogInCode() {
        guard looksLikeEmail, !busy else { return }
        let resending = step == .code
        run {
            let result = await appSync.session.startEmailCode(baseURL: apiClient.baseURL, email: trimmedEmail)
            busy = false
            switch result {
            case .ok:
                codeFor = .logIn
                code = ""
                if resending { note = "Check your email again."; focusedField = .code } else { go(.code) }
            case .refused(let why), .failed(let why):
                error = why
            case .signedIn:
                break
            }
        }
    }

    private func resend() {
        switch codeFor {
        case .logIn: sendLogInCode()
        case .signUp: startSignUp(isResend: true)
        }
    }

    /// "Forgot password?": emails a code for choosing a new password.
    private func sendResetCode() {
        guard looksLikeEmail, !busy, !isConfirming else { return }
        startReset(resending: false)
    }

    private func resendReset() { startReset(resending: true) }

    private func startReset(resending: Bool) {
        run {
            let result = await appSync.session.startPasswordReset(baseURL: apiClient.baseURL, email: trimmedEmail)
            busy = false
            switch result {
            case .ok:
                if resending {
                    code = ""
                    note = "Check your email again."
                    focusedField = .code
                } else {
                    code = ""
                    newPassword = ""
                    go(.reset)
                }
            case .refused(let why), .failed(let why):
                error = why
            case .signedIn:
                break
            }
        }
    }

    private func finishReset() {
        guard code.count == 6, newPassword.count >= 8, !busy else { return }
        run {
            let result = await appSync.session.finishPasswordReset(
                baseURL: apiClient.baseURL, email: trimmedEmail, code: code, newPassword: newPassword)
            await handleSignIn(result) { }
        }
    }

    private func verify() {
        guard code.count == 6, !busy else { return }
        run {
            let result: BackendSession.CodeResult
            switch codeFor {
            case .logIn:
                result = await appSync.session.verifyEmailCode(baseURL: apiClient.baseURL, email: trimmedEmail, code: code)
            case .signUp:
                result = await appSync.session.confirmEmailSignUp(
                    baseURL: apiClient.baseURL, email: trimmedEmail, code: code, signupId: signupId)
            }
            await handleSignIn(result) { code = "" }
        }
    }

    /// Starts a server call: busy, last message cleared.
    private func run(_ work: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        note = nil
        Task { await work() }
    }

    /// After any email sign-in call. `onRefused` clears what has to be typed again.
    private func handleSignIn(_ result: BackendSession.CodeResult, onRefused: () -> Void) async {
        switch result {
        case .signedIn:
            password = ""
            newPassword = ""
            await finishSignIn()
        case .refused(let why), .failed(let why):
            busy = false
            onRefused()
            error = why
        case .ok:
            busy = false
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
                forgetTyped()
                go(.choose)
                error = "That's a different account. Sign in as \(previous.email.map(BackendSession.mask) ?? "before")."
            }
            return
        }
        await appSync.afterAccountSignIn()
        busy = false
        // Signed out again meanwhile (e.g. the server refused the new sign-in): not done.
        guard appSync.session.isSignedIn else {
            forgetTyped()
            go(.choose)
            error = "That sign-in didn't complete. Try again."
            return
        }
        onDone(true)
    }

    private func go(_ next: Step) {
        error = nil
        note = nil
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
            ChunkyBackButton {
                let back = previousStep
                if back == .choose || (step == .code && codeFor == .signUp) { forgetTyped() }
                go(back)
            }
        }
    }

    /// Where the back button goes from each step.
    private var previousStep: Step {
        switch step {
        case .choose, .email: .choose
        case .password: .email
        case .code: codeFor == .signUp ? .email : .password
        case .reset: .password
        }
    }

    /// A blue text link whose whole 44-point-high area can be tapped.
    private func linkButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .foregroundStyle(Color.bmBlue)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var noteLine: some View {
        if let note {
            Text(note)
                .font(.nunito(14, weight: .bold))
                .foregroundStyle(Color(hex: "2E7D32"))
                .multilineTextAlignment(.center)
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

/// The white rounded look shared by the text fields here.
private struct FieldStyle: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        content
            .font(.nunito(18, weight: .bold))
            // The field is always white: keep the text dark in Dark Mode too.
            .foregroundStyle(Color.bmNavy)
            .padding(.horizontal, 16)
            .frame(height: 56)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(focused ? Color.bmBlue : Color.bmNavy09, lineWidth: 2))
    }
}

/// A password field with a show/hide button. `isNew` marks a new password for Password AutoFill
/// (iOS may suggest a strong one; saving it to the parent's passwords needs the app's associated
/// domain, not set up yet). The typed password is never shortened or stored here.
private struct PasswordField: View {
    let placeholder: String
    @Binding var text: String
    let isNew: Bool
    var focus: FocusState<AccountFlowView.Field?>.Binding
    let field: AccountFlowView.Field
    let onSubmit: () -> Void
    @State private var shown = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if shown {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textContentType(isNew ? .newPassword : .password)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(onSubmit)
            .focused(focus, equals: field)
            Button { shown.toggle() } label: {
                Image(systemName: shown ? "eye.slash" : "eye")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.bmNavy62)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shown ? "Hide password" : "Show password")
        }
        .modifier(FieldStyle(focused: focus.wrappedValue == field))
        // Leaving the app (e.g. to Mail for the code): hide a shown password again.
        .onChange(of: scenePhase) { _, phase in if phase != .active { shown = false } }
    }
}

/// The 6-digit code field: digits only; `onComplete` when all six are in.
private struct CodeField: View {
    @Binding var code: String
    var focus: FocusState<AccountFlowView.Field?>.Binding
    let onComplete: () -> Void

    var body: some View {
        TextField("123456", text: $code)
            .textContentType(.oneTimeCode)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .focused(focus, equals: .code)
            .font(.baloo2(34))
            .foregroundStyle(Color.bmNavy)
            .tracking(8)
            .frame(height: 64)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(focus.wrappedValue == .code ? Color.bmBlue : Color.bmNavy09, lineWidth: 2))
            .onChange(of: code) { _, new in
                // Only 0-9 (other scripts' digits don't match the emailed code).
                let digits = String(new.filter { $0.isASCII && $0.isNumber }.prefix(6))
                if digits != new { code = digits; return }   // runs again with the cleaned value
                if digits.count == 6 { onComplete() }
            }
            .accessibilityLabel("6-digit code")
    }
}
