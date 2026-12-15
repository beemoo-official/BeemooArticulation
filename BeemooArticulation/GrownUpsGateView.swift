import SwiftUI

/// "Grown-ups only": a pop-up over the dimmed screen asking for the year you were born (like
/// ABCmouse and Speech Blubs), keeping small children out of settings, progress and the
/// subscription. Beemoo's own number pad, so the phone keyboard never covers the screen.
/// The year is only checked, never saved. It asks every time (no remembered pass).
struct GrownUpsGateView: View {
    let onPass: () -> Void
    let onClose: () -> Void

    @State private var digits = ""
    @State private var shake: CGFloat = 0
    /// After a wrong year the instruction line turns into the message, until the next key.
    @State private var showWrong = false
    /// The fourth digit is in and the year is being checked: ignore keys until done.
    @State private var checking = false

    var body: some View {
        ZStack {
            // The screen behind stays visible, dimmed.
            Color.black.opacity(0.45).ignoresSafeArea()

            HStack(spacing: 28) {
                VStack(spacing: 10) {
                    Label("Grown-ups only", systemImage: "lock.fill")
                        .font(.baloo2(26))
                        .foregroundStyle(Color.bmNavy)
                    // After a wrong year this line turns into the message, so the card keeps its size.
                    Text(showWrong ? "That year doesn't look right. Try again." : "Enter the year you were born.")
                        .font(.nunito(15, weight: showWrong ? .bold : .semiBold))
                        .foregroundStyle(showWrong ? Color(hex: "C62828") : Color.bmNavy60)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    yearBoxes
                        .padding(.top, 6)
                }
                .frame(maxWidth: 240)

                keypad
            }
            .padding(.horizontal, 28)
            // Baloo 2 carries extra space above its letters, so the top padding is smaller.
            .padding(.top, 20)
            .padding(.bottom, 24)
            .background(RoundedRectangle(cornerRadius: 28).fill(.white))
            .overlay(alignment: .topLeading) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Color.bmNavy)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.bmNavy09))
                        .frame(width: BM.hitTarget, height: BM.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .padding(8)
            }
            .modifier(GateShake(amount: shake))
            .padding(24)
            .accessibilityAddTraits(.isModal)
        }
        // Center on the whole screen, not the area above the home-bar strip.
        .ignoresSafeArea()
    }

    // MARK: - Pieces

    private var yearBoxes: some View {
        HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { i in
                let chars = Array(digits)
                Text(i < chars.count ? String(chars[i]) : "")
                    .font(.baloo2(30))
                    .foregroundStyle(Color.bmNavy)
                    .frame(width: 46, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: "EEF2FA")))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(i == chars.count ? Color.bmBlue : .clear, lineWidth: 2))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Year you were born")
        .accessibilityValue(digits.isEmpty ? "empty" : digits)
    }

    private var keypad: some View {
        let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", "⌫"]]
        return VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        if key.isEmpty {
                            Color.clear.frame(width: 64, height: 46)
                        } else {
                            Button { press(key) } label: {
                                Group {
                                    if key == "⌫" {
                                        Image(systemName: "delete.left")
                                            .font(.system(size: 20, weight: .semibold))
                                    } else {
                                        Text(key).font(.baloo2(24))
                                    }
                                }
                                .foregroundStyle(Color.bmNavy)
                                .frame(width: 64, height: 46)
                                .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: "EEF2FA")))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(key == "⌫" ? "Delete" : key)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Checking

    private func press(_ key: String) {
        guard !checking else { return }
        if showWrong { withAnimation(.easeOut(duration: 0.2)) { showWrong = false } }
        if key == "⌫" {
            if !digits.isEmpty { digits.removeLast() }
            return
        }
        guard digits.count < 4, !checking else { return }
        digits.append(key)
        guard digits.count == 4, let year = Int(digits) else { return }
        // Let the fourth digit show before anything else happens (opening the grown-ups area
        // turns the screen, which would otherwise start before the digit is drawn).
        checking = true
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            if Self.isGrownUp(birthYear: year) {
                onPass()
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                withAnimation(.easeOut(duration: 0.2)) { showWrong = true }
                AccessibilityNotification.Announcement("That year doesn't look right. Try again.").post()
                try? await Task.sleep(for: .milliseconds(450))
                digits = ""
            }
            checking = false
        }
    }

    /// The oldest age ever verified (Jeanne Calment, 122).
    static let oldestRecordedAge = 122

    /// 18 to 122 years old this year.
    static func isGrownUp(birthYear: Int, now: Date = .now, calendar: Calendar = .current) -> Bool {
        let thisYear = calendar.component(.year, from: now)
        return birthYear <= thisYear - 18 && birthYear >= thisYear - oldestRecordedAge
    }
}

private struct GateShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 6), y: 0))
    }
}

/// The grown-ups area (progress, settings, child, subscription, tips). ContentView opens it
/// only after the grown-ups gate, which pops up over the home screen.
struct GrownUpsArea: View {
    let onClose: () -> Void
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ParentsListView()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done", action: onClose)
                            .font(.baloo2(17))
                    }
                }
                .navigationDestination(for: ParentsRoute.self) { route in
                    switch route {
                    case .progress: ProgressTabView()
                    case .tips: TipsView()
                    case .settings: SettingsView()
                    case .switchChild: SwitchChildView()
                    case .subscription: Text("Subscription — coming soon")
                    case .account: AccountView()
                    }
                }
        }
        .tint(.bmNavy)
    }
}

/// The sticker book (the child's rewards), with a big close button.
struct StickerBookSheet: View {
    let onClose: () -> Void

    var body: some View {
        RewardsTabView()
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.chunkyCircle(Color(hex: "FF8A3D"), side: Color(hex: "C9601F"), depth: 3, rim: 3))
                    .accessibilityLabel("Close sticker book")
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .background(Color.bmCream)
            }
    }
}
