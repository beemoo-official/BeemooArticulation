import SwiftUI

/// "Grown-ups only": a pop-up over the dimmed screen with a quick multiplication question,
/// keeping small children out of settings,
/// progress and the subscription. A wrong answer shakes, says so, and swaps the question.
/// It asks every time (no remembered pass), like ABCmouse.
struct GrownUpsGateView: View {
    let onPass: () -> Void
    let onClose: () -> Void

    @State private var question = GateQuestion.random()
    @State private var shake: CGFloat = 0
    /// Shown under the choices after a wrong answer, until the next tap.
    @State private var showWrong = false

    var body: some View {
        ZStack {
            // The screen behind stays visible, dimmed.
            Color.black.opacity(0.45).ignoresSafeArea()

            VStack(spacing: 8) {
                Label("Grown-ups only", systemImage: "lock.fill")
                    .font(.baloo2(26))
                    .foregroundStyle(Color.bmNavy)
                // After a wrong answer this line turns into the message, so the card keeps its size.
                Text(showWrong ? "That's not it. Here's a new one." : "To open settings and progress, tap the answer.")
                    .font(.nunito(15, weight: showWrong ? .bold : .semiBold))
                    .foregroundStyle(showWrong ? Color(hex: "C62828") : Color.bmNavy60)
                    .multilineTextAlignment(.center)
                Text("\(question.a) × \(question.b) = ?")
                    .font(.baloo2(40))
                    .foregroundStyle(Color.bmNavy)
                    .padding(.top, 4)
                    .accessibilityLabel("What is \(question.a) times \(question.b)?")
                HStack(spacing: 12) {
                    ForEach(question.choices, id: \.self) { n in
                        Button { answer(n) } label: {
                            Text("\(n)")
                                .font(.baloo2(26))
                                .foregroundStyle(Color.bmNavy)
                                .frame(width: 82, height: 58)
                                .background(RoundedRectangle(cornerRadius: 18).fill(Color(hex: "EEF2FA")))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 28)
            // Baloo 2 carries extra space above its letters, so the top padding is smaller
            // to make the space above the title match the space below the answers.
            .padding(.top, 17)
            .padding(.bottom, 24)
            .frame(maxWidth: 470)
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

    private func answer(_ n: Int) {
        if n == question.a * question.b {
            showWrong = false
            onPass()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            withAnimation(.easeOut(duration: 0.2)) { showWrong = true }
            AccessibilityNotification.Announcement("That's not it. Here's a new one.").post()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                question = GateQuestion.random()
            }
        }
    }
}

private struct GateQuestion {
    let a: Int, b: Int
    let choices: [Int]

    static func random() -> GateQuestion {
        let a = Int.random(in: 3...9), b = Int.random(in: 3...9)
        let right = a * b
        var wrong = Set<Int>()
        while wrong.count < 3 {
            let w = right + [-a, a, -b, b, -1, 1, 10, -10].randomElement()!
            if w > 0 && w != right { wrong.insert(w) }
        }
        return GateQuestion(a: a, b: b, choices: ([right] + wrong).shuffled())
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
