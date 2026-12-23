import BeemooWelcome
import SwiftUI

/// Last onboarding screen: the free-trial offer, laid out after ABCmouse's post-setup paywall.
/// Blue curved header (close X, a short badge, Log In, Beemoo hovering over the edge), the
/// "Premium Access Includes:" list appearing line by line, a big "Try It FREE!" button,
/// a "Basic Access" box to skip, and Terms / Privacy / Restore Purchases at the bottom.
/// "Try It FREE!" opens Apple's subscription sheet for the yearly plan (7 days free); the monthly
/// plan (no trial) is a link under it.
/// The price and renewal terms come from the App Store and are shown next to the button, as Apple
/// requires.
struct OnboardingOfferView: View {
    /// Subscribed: Apple's signed transaction for the server.
    let onSubscribed: (String) -> Void
    /// "Restore Purchases" found a subscription on this Apple account.
    let onRestored: () -> Void
    let onBasic: () -> Void
    let onClose: () -> Void
    var onLogIn: (() -> Void)? = nil

    @Environment(PurchaseService.self) private var purchases
    /// Optional so the preview works without it.
    @Environment(AppSync.self) private var sync: AppSync?
    @State private var busy = false
    /// A short line under the price after a failed, pending or empty restore.
    @State private var message: String?

    /// Placeholder copy until the plans and what stays free are decided.
    static let benefits = [
        "Every sound, level and game",
        "Practice built around your child's goals",
        "Progress reports for grown-ups",
        "New activities added regularly",
        "Profiles for more than one child",
    ]
    /// Placeholder links until the real pages exist on beemoo.com.
    static let termsURL = URL(string: "https://beemoo.com/terms")!
    static let privacyURL = URL(string: "https://beemoo.com/privacy")!

    @State private var shownBenefits = 0

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 600
            let compact = geo.size.height < 700
            let viewportHeight = geo.size.height + geo.safeAreaInsets.top
            let offer = VStack(spacing: 0) {
                header(topInset: geo.safeAreaInsets.top, wide: wide, compact: compact)

                VStack(spacing: 0) {
                    // Two lines stacked tightly (Baloo 2's built-in line height is very tall).
                    VStack(spacing: wide ? -14 : -10) {
                        Text("Premium Access")
                        Text("Includes:")
                    }
                    .font(.baloo2(wide ? 38 : (compact ? 26 : 30)))
                    .foregroundStyle(Color.bmNavy)
                    .padding(.top, compact ? 0 : 4)

                    benefitList(compact: compact, wide: wide)
                        .padding(.top, compact ? 6 : 10)

                    Spacer(minLength: compact ? 10 : 18)

                    Button { buy(PurchaseService.yearlyID) } label: {
                        ZStack {
                            Text(purchases.trialEligible ? "Try It FREE!" : "Start Premium")
                                .opacity(busy ? 0 : 1)
                            if busy { ProgressView().tint(Color.bmNavy) }
                        }
                        .font(.baloo2(compact ? 22 : 24))
                        .foregroundStyle(Color.bmNavy)
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 56 : 62)
                    }
                    .buttonStyle(.chunky(Color.bmYellow, side: Color(hex: "D9A400"), radius: 20, depth: 6))
                    .disabled(busy)

                    priceTerms(compact: compact)
                        .padding(.top, 8)

                    basicBox(compact: compact)
                        .padding(.top, compact ? 8 : 12)

                    footer
                        .padding(.top, compact ? 8 : 10)
                        .padding(.bottom, compact ? 6 : 10)
                }
                .padding(.horizontal, compact ? 16 : 28)
                .frame(maxWidth: wide ? 480 : .infinity)
            }

            // Preserve the flight area without pushing the footer off short screens.
            Group {
                if compact {
                    ScrollView {
                        offer.frame(minHeight: viewportHeight)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else {
                    offer
                }
            }
            .frame(width: geo.size.width, height: viewportHeight, alignment: .top)
            .offset(y: -geo.safeAreaInsets.top)
        }
        .background(Color.bmCream.ignoresSafeArea())
        .onAppear(perform: animateIn)
    }

    // MARK: - Header

    private func header(topInset: CGFloat, wide: Bool, compact: Bool) -> some View {
        let height: CGFloat = wide ? 280 : (compact ? 176 : 204)
        let captionSize: CGFloat = wide ? 24 : (compact ? 15 : 18)
        let overhang: CGFloat = wide ? 30 : (compact ? 18 : 24)
        let total = height + topInset
        return ZStack(alignment: .topLeading) {
            OfferHeaderShape()
                .fill(Color.bmBlue)
                .overlay {
                    // Two lighter swooshes, like the layered sky in ABCmouse's header.
                    GeometryReader { g in
                        Ellipse()
                            .fill(.white.opacity(0.12))
                            .frame(width: g.size.width * 1.1, height: g.size.height * 0.9)
                            .offset(x: g.size.width * 0.35, y: -g.size.height * 0.35)
                        Ellipse()
                            .fill(.white.opacity(0.08))
                            .frame(width: g.size.width * 0.9, height: g.size.height * 0.7)
                            .offset(x: -g.size.width * 0.3, y: -g.size.height * 0.2)
                    }
                    .clipShape(OfferHeaderShape())
                }
                .frame(height: total)

            // Close X (top left) with the badge under it.
            VStack(alignment: .leading, spacing: 6) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.bmNavy.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                        .frame(width: BM.hitTarget, height: BM.hitTarget)
                }
                .accessibilityLabel("Close")
                .disabled(busy)

                VStack(spacing: -6) {
                    Text("Speech practice")
                        .font(.baloo2(captionSize))
                    Text("Ages 3–9")
                        .font(.baloo2(wide ? 52 : (compact ? 33 : 40)))
                    Text("made fun")
                        .font(.baloo2(captionSize))
                }
                .foregroundStyle(.white)
                .shadow(color: Color.bmNavy.opacity(0.35), radius: 0, x: 0, y: 2)
                .padding(.leading, 8)
            }
            .padding(.top, topInset + 8)
            .padding(.leading, 14)

            // Log In (top right). Not shown when nil (already signed in).
            if let onLogIn {
                HStack {
                    Spacer()
                    Button { onLogIn() } label: {
                        Text("Log In")
                            .font(.nunito(17, weight: .extraBold))
                            .foregroundStyle(Color.bmBlueDark)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.bmBlueDark, lineWidth: 2))
                            .frame(minHeight: BM.hitTarget)
                    }
                    .disabled(busy)
                }
                .padding(.top, topInset + 8)
                .padding(.trailing, 18)
            }
        }
        .frame(height: total)
        .overlay(alignment: .bottomTrailing) {
            // Keep the flight path below Log In and the hooves just over the curve.
            BeemooHover(flyIn: true)
                .frame(width: wide ? 440 : height - 8, height: height + overhang - (wide ? 56 : 50))
                .offset(y: overhang)
        }
        .zIndex(1)
    }

    // MARK: - Benefits

    private func benefitList(compact: Bool, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            ForEach(Array(Self.benefits.enumerated()), id: \.offset) { index, text in
                HStack(spacing: 16) {
                    Circle()
                        .fill(Color.bmYellow)
                        .frame(width: 18, height: 18)
                    Text(text)
                        .font(.nunito(wide ? 19 : (compact ? 15 : 16), weight: .bold))
                        .foregroundStyle(Color.bmNavy)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(index < shownBenefits ? 1 : 0)
                .offset(x: index < shownBenefits ? 0 : 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Price and renewal terms

    /// "7 days free, then $69.99/year. Cancel anytime." and the monthly plan as a link.
    private func priceTerms(compact: Bool) -> some View {
        VStack(spacing: 2) {
            if let message {
                Text(message)
                    .foregroundStyle(Color(hex: "C62828"))
            } else if let terms = purchases.termsLine(PurchaseService.yearlyID) {
                Text(terms)
                    .foregroundStyle(Color.bmNavy78)
            } else {
                Text("Loading prices…")
                    .foregroundStyle(Color.bmNavy50)
            }
            if let monthly = purchases.priceText(PurchaseService.monthlyID) {
                Button("Or pay monthly: \(monthly)") { buy(PurchaseService.monthlyID) }
                    .foregroundStyle(Color.bmBlue)
                    .fontWeight(.bold)
                    .disabled(busy)
            }
        }
        .font(.nunito(compact ? 12 : 13))
        .multilineTextAlignment(.center)
        .task { await purchases.loadProducts() }
    }

    private func buy(_ productID: String) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            // Signed in to a Beemoo account: tag the purchase with it (see PurchaseService).
            let tag = await sync?.purchaseTag()
            let outcome = await purchases.purchase(productID, appAccountToken: tag)
            switch outcome {
            // Stays busy: the account screens (or home) take over from here, and Close or Basic
            // mustn't skip them meanwhile.
            case .purchased(let signed): onSubscribed(signed)
            case .cancelled: busy = false
            case .pending: busy = false; message = "Waiting for approval. Premium opens once it's approved."
            case .failed(let why): busy = false; message = "Couldn't start the subscription. \(why)"
            }
        }
    }

    private func restore() {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            let found = await purchases.restore()
            busy = false
            if found { onRestored() } else { message = "No Beemoo subscription found for this Apple account." }
        }
    }

    // MARK: - Basic Access

    private func basicBox(compact: Bool) -> some View {
        Button(action: onBasic) {
            VStack(spacing: 4) {
                Text("Basic Access")
                    .font(.baloo2(compact ? 19 : 21))
                    .foregroundStyle(Color.bmNavy)
                Text("Limited daily practice activities")
                    .font(.nunito(compact ? 14 : 15))
                    .foregroundStyle(Color.bmNavy78)
                Text("I'll stick with basic for now.")
                    .font(.nunito(compact ? 15 : 16, weight: .extraBold))
                    .foregroundStyle(Color.bmBlue)
                    .padding(.top, compact ? 4 : 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 10 : 14)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.bmBlue.opacity(0.6), lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Link("Terms & Conditions", destination: Self.termsURL)
                Text("|")
                Link("Privacy Policy", destination: Self.privacyURL)
                Text("|")
                Button("Restore Purchases", action: restore)
                    .disabled(busy)
            }
            .font(.nunito(12, weight: .bold))
            Text("© 2026 Beemoo")
                .font(.nunito(11))
        }
        .foregroundStyle(Color.bmNavy)
        .tint(Color.bmNavy)
    }

    // MARK: - Entrance

    /// The list appears line by line while Beemoo flies in.
    private func animateIn() {
        for i in 1...Self.benefits.count {
            withAnimation(.easeOut(duration: 0.3).delay(0.35 + Double(i) * 0.12)) { shownBenefits = i }
        }
    }
}

/// Header with a gently curved bottom edge: lower on the left, dipping up toward the right.
private struct OfferHeaderShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: rect.maxX, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY * 0.78))
        p.addCurve(to: CGPoint(x: 0, y: rect.maxY * 0.9),
                   control1: CGPoint(x: rect.maxX * 0.7, y: rect.maxY * 1.08),
                   control2: CGPoint(x: rect.maxX * 0.3, y: rect.maxY * 0.82))
        p.closeSubpath()
        return p
    }
}

#Preview {
    OnboardingOfferView(onSubscribed: { _ in }, onRestored: {}, onBasic: {}, onClose: {}, onLogIn: {})
        .environment(PurchaseService())
}
