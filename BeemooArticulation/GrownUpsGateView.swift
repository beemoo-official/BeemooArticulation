import SwiftUI

/// "Grown-ups only": a quick multiplication question keeps small children out of settings,
/// progress and the subscription. A wrong answer shakes and swaps the question.
struct GrownUpsGateView: View {
    let onPass: () -> Void
    let onClose: () -> Void

    @State private var question = GateQuestion.random()
    @State private var shake: CGFloat = 0

    var body: some View {
        ZStack {
            Color(hex: "2A3570").ignoresSafeArea()

            VStack(spacing: 8) {
                Label("Grown-ups only", systemImage: "lock.fill")
                    .font(.baloo2(26))
                    .foregroundStyle(Color.bmNavy)
                Text("To open settings and progress, tap the answer.")
                    .font(.nunito(15))
                    .foregroundStyle(Color.bmNavy60)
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
            .padding(.vertical, 24)
            .frame(maxWidth: 470)
            .background(RoundedRectangle(cornerRadius: 28).fill(.white))
            .modifier(GateShake(amount: shake))
            .padding(24)

            VStack {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.chunkyCircle(Color.bmBlue, side: Color(hex: "2B4BB0"), depth: 3, rim: 3))
                    .accessibilityLabel("Close")
                    Spacer()
                }
                Spacer()
            }
            .padding(16)
        }
    }

    private func answer(_ n: Int) {
        if n == question.a * question.b {
            onPass()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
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

/// The grown-ups area: the gate, then the parent list (progress, settings, child, subscription, tips).
struct GrownUpsArea: View {
    let onClose: () -> Void
    @State private var unlocked = false
    @State private var path = NavigationPath()

    var body: some View {
        if unlocked {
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
                        }
                    }
            }
            .tint(.bmNavy)
        } else {
            GrownUpsGateView(onPass: { withAnimation { unlocked = true } }, onClose: onClose)
        }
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
