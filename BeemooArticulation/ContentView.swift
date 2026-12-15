import SwiftUI

struct ContentView: View {
    /// Home and everything opened from it (Clear Speech's activity lists)
    @State private var homePath = NavigationPath()

    /// The road map (R, L or F practice home) on screen, if any, sliding in from the right like a push.
    /// (S opens its landscape jungle map directly.)
    @State private var roadMap: Route?

    /// Grown-ups area (behind the gate) and the child's sticker book. No tab bar: the home screen's
    /// top bar opens these.
    @State private var showGrownUps = false
    /// The grown-ups gate, popped up over the home screen before the grown-ups area opens.
    @State private var showGate = false
    @State private var showStickerBook = false

    var body: some View {
        ZStack {
            NavigationStack(path: $homePath) {
                HomeScreenView(
                    path: $homePath,
                    onGrownUps: { withAnimation(.easeOut(duration: 0.2)) { showGate = true } },
                    onStickerBook: { showStickerBook = true }
                )
                .toolbar(.hidden)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .umbrella(let key) where key == "clear-speech":
                        SoundPickerView(path: $homePath)
                            .toolbar(.hidden)
                    case .umbrella(let key):
                        ActivityListView(umbrellaKey: key, path: $homePath)
                            .toolbar(.hidden)
                    default:
                        Text("Coming soon")
                    }
                }
            }
            .tint(.bmNavy)

            if let roadMap {
                roadMapView(roadMap)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }

            if showGate {
                GrownUpsGateView(
                    onPass: {
                        // Parents' screens are upright (games stay sideways). The grown-ups area is
                        // layered over the home screen (not a separate full screen), so the app
                        // turns once: a separate screen made iOS turn each one in turn (a shimmy).
                        OrientationHelper.lockParentPortrait()
                        withAnimation(.easeOut(duration: 0.2)) {
                            showGate = false
                            showGrownUps = true
                        }
                    },
                    onClose: { withAnimation(.easeOut(duration: 0.2)) { showGate = false } }
                )
                .transition(.opacity)
                .zIndex(2)
            }
        }
        .ignoresSafeArea(.keyboard)
        .environment(\.openRoadMap, OpenRoadMapAction { route in
            withAnimation(Self.pushAnimation) { roadMap = route }
        })
        // Outside .ignoresSafeArea(.keyboard), so text fields in the grown-ups area move up for the keyboard.
        .overlay {
            if showGrownUps {
                GrownUpsArea(onClose: {
                    // Back to the games: sideways again, in the same single turn.
                    OrientationHelper.restoreAppDefault()
                    withAnimation(.easeOut(duration: 0.2)) { showGrownUps = false }
                })
                .background(Color.bmCream.ignoresSafeArea())
                .transition(.opacity)
            }
        }
        .fullScreenCover(isPresented: $showStickerBook) {
            StickerBookSheet(onClose: { showStickerBook = false })
        }
    }

    private static let pushAnimation = Animation.easeInOut(duration: 0.35)

    @ViewBuilder
    private func roadMapView(_ route: Route) -> some View {
        let close = { withAnimation(Self.pushAnimation) { roadMap = nil } }
        switch route {
        case .sPracticeHome: SoundMapView(onDismiss: close)
        case .rPracticeHome: PirateMapView(onDismiss: close)
        case .lPracticeHome: SpaceMapView(onDismiss: close)
        case .fPracticeHome: FarmMapView(onDismiss: close)
        default: EmptyView()
        }
    }
}

/// Opens a road map over the whole screen (tab bar included). Provided by ContentView.
struct OpenRoadMapAction {
    let open: (Route) -> Void
    func callAsFunction(_ route: Route) { open(route) }
}

extension EnvironmentValues {
    @Entry var openRoadMap = OpenRoadMapAction { route in
        print("⚠️ openRoadMap(\(route)) called outside ContentView — nothing to show it in")
    }
}

enum ParentsRoute: Hashable {
    case progress, tips, settings, switchChild, subscription, account
}

#Preview {
    ContentView()
        .environment(APIClient())
        .environment(TrialLogger(fileURL: nil))
        .environment(RunnerSettings())
        .environment(SProgressStore())
        .environment(ProfileStore())
}
