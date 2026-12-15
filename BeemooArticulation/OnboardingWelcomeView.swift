import SwiftUI

/// First screen of onboarding: Beemoo says hello, one big way in, and a smaller way back for
/// parents who already have an account (inactive until accounts exist, plan step 16).
/// Upright on iPhone; centred and width-limited on iPad.
struct OnboardingWelcomeView: View {
    let onStart: () -> Void
    var onHaveAccount: (() -> Void)? = nil

    @State private var bob = false
    @State private var appeared = false

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 700
            let wide = geo.size.width > 600          // iPad
            let mascot = wide ? 300 : min(geo.size.width * 0.55, compact ? 190 : 260)

            ZStack {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? 24 : 48)

                    Image("beemoo_fly")
                        .resizable()
                        .scaledToFit()
                        .frame(width: mascot, height: mascot)
                        .offset(y: bob ? -10 : 6)
                        .rotationEffect(.degrees(bob ? 3 : -3))
                        .animation(.bmBob, value: bob)
                        .scaleEffect(appeared ? 1 : 0.6)
                        .opacity(appeared ? 1 : 0)
                        .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        Text("Hi! I'm Beemoo")
                            .font(.baloo2(wide ? 48 : (compact ? 32 : 38)))
                            .foregroundStyle(Color.bmNavy)
                        Text("Let's practice talking together.\nSetting up takes about a minute.")
                            .font(.nunito(wide ? 21 : (compact ? 16 : 18)))
                            .foregroundStyle(Color.bmNavy62)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, compact ? 12 : 20)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 12)

                    Spacer(minLength: 24)

                    VStack(spacing: 18) {
                        Button(action: onStart) {
                            Text("Let's play!")
                                .font(.baloo2(24))
                                .foregroundStyle(Color.bmNavy)
                                .frame(maxWidth: .infinity)
                                .frame(height: 64)
                        }
                        .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 22, depth: 6))

                        Button {
                            onHaveAccount?()
                        } label: {
                            Text("I already have an account")
                                .font(.nunito(16, weight: .bold))
                                .foregroundStyle(Color.bmNavy)
                                .frame(minHeight: BM.hitTarget)
                        }
                        .disabled(onHaveAccount == nil)
                        .opacity(onHaveAccount == nil ? 0.4 : 1)
                    }
                    .frame(maxWidth: wide ? 420 : 440)
                    .padding(.bottom, compact ? 20 : 40)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background { background(geo.size) }
        }
        .onAppear {
            withAnimation(.spring(duration: 0.6, bounce: 0.35)) { appeared = true }
            bob = true
        }
    }

    /// Cream page with a soft yellow sun behind Beemoo.
    /// Drawn as a background so the oversized circle can't widen the layout.
    private func background(_ size: CGSize) -> some View {
        Color.bmCream
            .overlay(alignment: .top) {
                // A wide, gentle arc whose bottom edge sits about 40% down the screen.
                let d = max(size.width * 1.4, size.height)
                Circle()
                    .fill(Color.bmYellow.opacity(0.22))
                    .frame(width: d, height: d)
                    .offset(y: size.height * 0.4 - d)
            }
            .clipped()
            .ignoresSafeArea()
    }
}

#Preview {
    OnboardingWelcomeView(onStart: {})
}
