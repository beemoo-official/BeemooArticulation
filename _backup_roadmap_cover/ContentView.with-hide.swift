import SwiftUI

struct ContentView: View {
    @State private var selectedTab: BMTab = .home

    // Each tab owns an independent NavigationStack path
    @State private var homePath = NavigationPath()
    @State private var progressPath = NavigationPath()
    @State private var rewardsPath = NavigationPath()
    @State private var parentsPath = NavigationPath()

    /// Road maps (S, R, L practice homes) currently on screen in the Home tab. The tab bar is hidden
    /// while one is showing. A set, not a counter, so a repeated onAppear can never leave it stuck.
    @State private var visibleRoadMaps: Set<Route> = []
    private var hideTabBar: Bool { selectedTab == .home && !visibleRoadMaps.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                homeTab.opacity(selectedTab == .home ? 1 : 0)
                progressTab.opacity(selectedTab == .progress ? 1 : 0)
                rewardsTab.opacity(selectedTab == .rewards ? 1 : 0)
                parentsTab.opacity(selectedTab == .parents ? 1 : 0)
            }

            if !hideTabBar {
                BMTabBar(selected: $selectedTab)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: hideTabBar)
        .ignoresSafeArea(.keyboard)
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
                    case .sPracticeHome:
                        SoundMapView {
                            homePath.removeLast()
                        }
                        .toolbar(.hidden)
                        .roadMap(.sPracticeHome, visible: $visibleRoadMaps)
                    case .rPracticeHome:
                        PirateMapView {
                            homePath.removeLast()
                        }
                        .toolbar(.hidden)
                        .roadMap(.rPracticeHome, visible: $visibleRoadMaps)
                    case .lPracticeHome:
                        SpaceMapView {
                            homePath.removeLast()
                        }
                        .toolbar(.hidden)
                        .roadMap(.lPracticeHome, visible: $visibleRoadMaps)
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

/// Marks a road map as on screen while it is showing, so ContentView can hide the tab bar
private extension View {
    func roadMap(_ route: Route, visible: Binding<Set<Route>>) -> some View {
        self
            .onAppear { visible.wrappedValue.insert(route) }
            .onDisappear { visible.wrappedValue.remove(route) }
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
