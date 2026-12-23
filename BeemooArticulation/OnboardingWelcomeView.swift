import BeemooWelcome
import SwiftUI

/// Both steps share the same sun, camera and character. Only the controls slide.
struct OnboardingWelcomeView: View {
    let enteringName: Bool
    @Binding var name: String
    let onStart: () -> Void
    let onHaveAccount: () -> Void
    /// nil: no back button (signed in already: there's no welcome page to go back to).
    let onBack: (() -> Void)?
    let onContinue: () -> Void

    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let wide = size.width > 600
            let compact = size.height < 700
            let height = headerHeight(size, wide: wide)
            // Keep the render surface independent of the step. Animate its transform
            // so the GPU doesn't have to allocate new textures as Beemoo moves up.
            let stage = min(size.width * 880 / 946, (size.height + geo.safeAreaInsets.bottom) * 0.44,
                            wide ? 470 : 396)
            let scale = min(1, height / max(1, stage))

            ZStack(alignment: .top) {
                background(size, horizon: height * 0.74)

                VStack(spacing: 0) {
                    Color.clear.frame(height: height)
                    ZStack(alignment: .top) {
                        if enteringName {
                            OnboardingNameView(name: $name, fieldFocused: $nameFocused,
                                               compact: compact, wide: wide, onContinue: onContinue)
                                .transition(panel(from: .trailing))
                        } else {
                            WelcomeActions(compact: compact, wide: wide,
                                           onStart: onStart, onHaveAccount: onHaveAccount)
                                .transition(panel(from: .leading))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

                BeemooEntrance(greetingEnabled: !enteringName,
                               prepareAudio: { @MainActor in GameAudioSession.prepareForPlayback() })
                    .frame(width: size.width, height: stage)
                    .scaleEffect(scale)
                    .position(x: size.width / 2, y: height - stage * scale / 2)
                    .allowsHitTesting(!enteringName)
                    .accessibilityHidden(enteringName)

                if enteringName {
                    HStack {
                        if let onBack {
                            ChunkyBackButton {
                                nameFocused = false
                                onBack()
                            }
                        }
                        Spacer()
                    }
                    .frame(maxWidth: wide ? 480 : .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func panel(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private func headerHeight(_ size: CGSize, wide: Bool) -> CGFloat {
        if enteringName {
            // Let the keyboard take space from the illustration before the form.
            return max(68, min(size.height * 0.31, wide ? 280 : 222, size.height - 322))
        }
        return max(80, min(size.height * 0.45, size.height - 288))
    }

    private func background(_ size: CGSize, horizon: CGFloat) -> some View {
        Color.bmCream
            .overlay(alignment: .top) {
                let diameter = max(size.width * 1.4, size.height)
                Circle()
                    .fill(Color.bmYellow.opacity(0.22))
                    .frame(width: diameter, height: diameter)
                    .offset(y: horizon + 40 - diameter)
            }
            .clipped()
            .ignoresSafeArea()
    }
}

private struct WelcomeActions: View {
    let compact: Bool
    let wide: Bool
    let onStart: () -> Void
    let onHaveAccount: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Text("Hi! I'm Beemoo")
                    .font(.baloo2(wide ? 48 : (compact ? 32 : 38)))
                    .foregroundStyle(Color.bmNavy)
                Text("Let's practice talking together.\nSetting up takes about a minute.")
                    .font(.nunito(wide ? 21 : (compact ? 16 : 18)))
                    .foregroundStyle(Color.bmNavy62)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, compact ? 8 : 14)

            Spacer(minLength: 16)

            VStack(spacing: 18) {
                Button(action: onStart) {
                    Text("Let's Learn")
                        .font(.baloo2(24))
                        .foregroundStyle(Color.bmNavy)
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                }
                .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 22, depth: 6))

                Button(action: onHaveAccount) {
                    Text("I already have an account")
                        .font(.nunito(16, weight: .bold))
                        .foregroundStyle(Color.bmNavy)
                        .frame(minHeight: BM.hitTarget)
                }
            }
            .frame(maxWidth: wide ? 420 : 440)
            .padding(.bottom, compact ? 20 : 40)
        }
        .padding(.horizontal, 28)
    }
}

#Preview("Welcome and name") {
    @Previewable @State var enteringName = false
    @Previewable @State var name = ""
    OnboardingWelcomeView(enteringName: enteringName, name: $name,
                          onStart: { withAnimation(.smooth(duration: 0.38)) { enteringName = true } },
                          onHaveAccount: {},
                          onBack: { withAnimation(.smooth(duration: 0.38)) { enteringName = false } },
                          onContinue: {})
}
