import SwiftUI

/// Setup question 2: "What would you like to work on?" — the catalog's categories, more than one
/// allowed. Categories without content yet carry a "Coming soon" badge but can still be picked.
/// Upright on iPhone; centred and width-limited on iPad.
struct OnboardingFocusView: View {
    let umbrellas: [Umbrella]
    /// Picked umbrella keys, in the order they were picked.
    @Binding var selected: [String]
    let onBack: () -> Void
    let onContinue: () -> Void

    /// Categories that have activities today. Everything else shows "Coming soon".
    static let availableKeys: Set<String> = ["clear-speech"]

    /// One selection colour for every card (Beemoo blue, as on the focused name field), so
    /// "selected" always looks the same; each category keeps its own colour only on its icon.
    private static let selectedInk = Color.bmBlue
    private static let selectedFill = Color.bmBlue.opacity(0.08)

    private var onlyComingSoon: Bool {
        !selected.isEmpty && !selected.contains { Self.availableKeys.contains($0) }
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let compact = geo.size.height < 700

            VStack(spacing: 0) {
                HStack {
                    ChunkyBackButton(action: onBack)
                    Spacer()
                }
                .padding(.top, 8)

                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 8) {
                            Text("What would you like\nto work on?")
                                .font(.baloo2(wide ? 40 : (compact ? 25 : 28)))
                                .foregroundStyle(Color.bmNavy)
                                .multilineTextAlignment(.center)
                            Text("Pick as many as you like.")
                                .font(.nunito(wide ? 19 : 16))
                                .foregroundStyle(Color.bmNavy62)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.top, 4)

                        VStack(spacing: compact ? 8 : 10) {
                            ForEach(umbrellas) { u in
                                card(u, wide: wide)
                            }
                        }
                        .padding(.top, compact ? 14 : 20)

                    }
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.hidden)

                if onlyComingSoon {
                    Text("Those are coming soon. We'll start with Clear Speech and let you know when they're ready.")
                        .font(.nunito(14, weight: .bold))
                        .foregroundStyle(Color.bmNavy78)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.bmYellow.opacity(0.2)))
                        .padding(.top, 8)
                        .transition(.opacity)
                }

                Button(action: onContinue) {
                    Text(onlyComingSoon ? "Start with Clear Speech" : "Continue")
                        .font(.baloo2(24))
                        .foregroundStyle(Color.bmNavy)
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                }
                .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 22, depth: 6))
                .disabled(selected.isEmpty)
                .opacity(selected.isEmpty ? 0.45 : 1)
                .padding(.top, 8)
                .padding(.bottom, compact ? 12 : 20)
            }
            .frame(maxWidth: wide ? 520 : .infinity)
            .padding(.horizontal, 24)
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color.bmCream.ignoresSafeArea())
            .animation(.easeInOut(duration: 0.2), value: selected)
        }
    }

    private func card(_ u: Umbrella, wide: Bool) -> some View {
        let isOn = selected.contains(u.key)
        let available = Self.availableKeys.contains(u.key)
        return Button {
            if isOn { selected.removeAll { $0 == u.key } } else { selected.append(u.key) }
        } label: {
            HStack(spacing: 14) {
                Image(u.iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: wide ? 52 : 38, height: wide ? 52 : 38)
                    .padding(8)
                    .background(Circle().fill(u.tintColor))

                VStack(alignment: .leading, spacing: 3) {
                    Text(u.title)
                        .font(.nunito(wide ? 20 : 16, weight: .extraBold))
                        .foregroundStyle(Color.bmNavy)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(u.desc)
                        .font(.nunito(wide ? 15 : 13))
                        .foregroundStyle(Color.bmNavy62)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !available {
                        Text("Coming soon")
                            .font(.nunito(11, weight: .extraBold))
                            .foregroundStyle(Color.bmNavy62)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.bmNavy09))
                            .padding(.top, 2)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(isOn ? Self.selectedInk : Color.bmNavy.opacity(0.25))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: BM.cardRadius)
                    .fill(isOn ? Self.selectedFill : .white)
                    .overlay {
                        // Drawn inside the card's edge: a centred line would stick out half its width,
                        // and the scroll area cuts that off at the sides.
                        RoundedRectangle(cornerRadius: BM.cardRadius)
                            .strokeBorder(isOn ? Self.selectedInk : Color.bmNavy09, lineWidth: isOn ? 2.5 : BM.cardBorderWidth)
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint(available ? "" : "Coming soon")
    }
}

#Preview {
    @Previewable @State var picked: [String] = []
    OnboardingFocusView(umbrellas: SeedData.loadCatalog().umbrellas, selected: $picked, onBack: {}, onContinue: {})
}
