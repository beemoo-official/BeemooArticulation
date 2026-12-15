import SwiftUI

/// Setup question 1: the child's first name (optional). Beemoo can say it back.
/// Upright on iPhone; centred and width-limited on iPad.
struct OnboardingNameView: View {
    @Binding var name: String
    let onBack: () -> Void
    let onContinue: () -> Void

    @FocusState private var fieldFocused: Bool
    @State private var narration = SystemNarrationTrack()

    private var cleaned: String? { ChildProfile.cleanName(name) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let compact = geo.size.height < 700
            // Keyboard up on a phone: not enough room for Beemoo too, so the picture steps aside
            // and the words keep their full size.
            let keyboardShort = geo.size.height < 560

            VStack(spacing: 0) {
                HStack {
                    ChunkyBackButton(action: onBack)
                    Spacer()
                }
                .padding(.top, 8)

                if !keyboardShort {
                    Image("beemoo_fly")
                        .resizable()
                        .scaledToFit()
                        .frame(width: wide ? 170 : (compact ? 100 : 130))
                        .padding(.top, compact ? 0 : 8)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }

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
                .padding(.top, keyboardShort ? 4 : 12)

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
                        if let n = cleaned { narration.speak("Hi, \(n)!", onWord: { _ in }, onFinish: {}) }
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
            .frame(maxWidth: wide ? 480 : .infinity)
            .padding(.horizontal, 24)
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.easeOut(duration: 0.25), value: keyboardShort)
            .background(Color.bmCream.ignoresSafeArea())
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
        }
        .onDisappear { narration.stop() }
    }
}

#Preview {
    @Previewable @State var name = ""
    OnboardingNameView(name: $name, onBack: {}, onContinue: {})
}
