import SwiftUI

/// The optional name form shares its header with the welcome screen.
struct OnboardingNameView: View {
    @Binding var name: String
    @FocusState.Binding var fieldFocused: Bool
    let compact: Bool
    let wide: Bool
    let onContinue: () -> Void

    @State private var narration: SystemNarrationTrack?
    private var cleaned: String? { ChildProfile.cleanName(name) }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        Text("What's your child's name?")
                            .font(.baloo2(wide ? 40 : (compact ? 27 : 31)))
                            .foregroundStyle(Color.bmNavy)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Beemoo will use it to cheer them on.\nYou can skip this.")
                            .font(.nunito(wide ? 19 : 16))
                            .foregroundStyle(Color.bmNavy62)
                            .multilineTextAlignment(.center)
                            // Never cut short with "…": always both lines.
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, compact ? 4 : 8)

                    HStack(spacing: 12) {
                        TextField("First name", text: $name)
                            .font(.nunito(wide ? 24 : 21, weight: .bold))
                            .foregroundStyle(Color.bmNavy)
                            .textContentType(.givenName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($fieldFocused)
                            .onSubmit { fieldFocused = false }
                            .padding(.horizontal, 18)
                            .frame(height: 60)
                            .background {
                                RoundedRectangle(cornerRadius: 18)
                                    .fill(.white)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 18)
                                            .stroke(fieldFocused ? Color.bmBlue : Color.bmNavy09, lineWidth: 2)
                                    }
                            }
                            .onChange(of: name) { _, new in
                                if new.count > ChildProfile.maxNameLength {
                                    name = String(new.prefix(ChildProfile.maxNameLength))
                                }
                            }
                            .accessibilityLabel("Child's first name")

                        Button {
                            guard let n = cleaned else { return }
                            // Creating the system synthesizer can block on its first use.
                            if narration == nil { narration = SystemNarrationTrack() }
                            narration?.speak("Hi, \(n)!", onWord: { _ in }, onFinish: {})
                        } label: {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 56, height: 56)
                        }
                        .buttonStyle(.chunkyCircle(Color.bmBlue, side: Color.bmBlueDark, depth: 4))
                        .disabled(cleaned == nil)
                        .opacity(cleaned == nil ? 0.35 : 1)
                        .accessibilityLabel("Hear Beemoo say the name")
                    }
                    .padding(.top, compact ? 20 : 28)

                    Spacer(minLength: 20)

                    Button {
                        fieldFocused = false
                        onContinue()
                    } label: {
                        Text(cleaned == nil ? "Skip for now" : "Continue")
                            .font(.baloo2(24))
                            .foregroundStyle(Color.bmNavy)
                            .frame(maxWidth: .infinity)
                            .frame(height: 64)
                    }
                    .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 22, depth: 6))
                    .padding(.bottom, compact ? 16 : 32)
                }
                .frame(maxWidth: wide ? 480 : .infinity, minHeight: geo.size.height, alignment: .top)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { fieldFocused = false }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .onDisappear { narration?.stop() }
    }
}
