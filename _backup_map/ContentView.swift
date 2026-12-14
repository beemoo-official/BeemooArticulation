import SwiftUI

struct ContentView: View {
    @State private var selectedTab: BMTab = .home

    // Each tab owns an independent NavigationStack path
    @State private var homePath = NavigationPath()
    @State private var progressPath = NavigationPath()
    @State private var rewardsPath = NavigationPath()
    @State private var parentsPath = NavigationPath()

    /// The road map (S, R or L practice home) on screen, if any. Maps are shown in a layer above the
    /// tabs AND the tab bar, sliding in from the right like a push, so the tab bar is simply covered —
    /// nothing underneath moves or resizes.
    @State private var roadMap: Route?

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    homeTab.opacity(selectedTab == .home ? 1 : 0)
                    progressTab.opacity(selectedTab == .progress ? 1 : 0)
                    rewardsTab.opacity(selectedTab == .rewards ? 1 : 0)
                    parentsTab.opacity(selectedTab == .parents ? 1 : 0)
                }

                BMTabBar(selected: $selectedTab)
            }

            if let roadMap {
                roadMapView(roadMap)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .ignoresSafeArea(.keyboard)
        .environment(\.openRoadMap, OpenRoadMapAction { route in
            withAnimation(Self.pushAnimation) { roadMap = route }
        })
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

    // MARK: - Tab content

    private var homeTab: some View {
        NavigationStack(path: $homePath) {
            HomeView(path: $homePath, switchTab: $selectedTab)
                .toolbar(.hidden)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .umbrella(let key) where key == "clear-speech":
                        // Clear Speech is a set of speech sounds, each with its own world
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
    }

    private var progressTab: some View {
        NavigationStack(path: $progressPath) {
            ProgressTabView()
                .toolbar(.hidden)
        }
    }

    private var rewardsTab: some View {
        NavigationStack(path: $rewardsPath) {
            RewardsTabView()
                .toolbar(.hidden)
        }
    }

    private var parentsTab: some View {
        NavigationStack(path: $parentsPath) {
            ParentsListView()
                .toolbar(.hidden)
                .navigationDestination(for: ParentsRoute.self) { route in
                    switch route {
                    case .tips: TipsView()
                    case .settings: SettingsView()
                    case .switchChild: SwitchChildView()
                    case .subscription: Text("Subscription — coming soon")
                    }
                }
        }
        .tint(.bmNavy)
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
    case tips, settings, switchChild, subscription
}

#Preview {
    ContentView()
        .environment(APIClient())
        .environment(TrialLogger())
        .environment(RunnerSettings())
        .environment(SProgressStore())
}
