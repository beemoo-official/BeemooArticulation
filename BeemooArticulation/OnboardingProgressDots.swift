import SwiftUI

/// "Step x of n" dots at the top of the setup questions. The current step is a wider pill.
struct OnboardingProgressDots: View {
    let current: Int   // 1-based
    let total: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(1...total, id: \.self) { i in
                Capsule()
                    .fill(i <= current ? Color.bmNavy : Color.bmNavy.opacity(0.18))
                    .frame(width: i == current ? 26 : 10, height: 10)
            }
        }
        .animation(.spring(duration: 0.3), value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current) of \(total)")
    }
}
