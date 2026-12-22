import BeemooWelcome
import GoogleSignIn
import SwiftUI
import UIKit

@main
struct BeemooArticulationApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var apiClient = APIClient()
    @State private var trialLogger = TrialLogger()
    @State private var runnerSettings = RunnerSettings()
    @State private var sProgressStore = SProgressStore()
    @State private var profileStore = ProfileStore()
    @State private var appSync = AppSync()
    @State private var purchases = PurchaseService()

    @Environment(\.scenePhase) private var scenePhase
    @State private var appReady = false
    @State private var loadingStatus = "Starting up..."

    init() {
        // A fresh install opens upright on iPhone for onboarding; everything after is landscape.
        if UIDevice.current.userInterfaceIdiom != .pad, !ProfileStore.hasStoredProfile() {
            AppDelegate.orientationLock.mask = .portrait
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if appReady {
                    Group {
                        // This Apple ID pays and nobody is signed in: an account comes first.
                        if let check = appSync.accountCheck {
                            AccountCheckView(check: check)
                        // No child profile yet (fresh install, or "Restart onboarding") → setup first.
                        } else if profileStore.hasProfile {
                            ContentView()
                        } else {
                            OnboardingFlow()
                        }
                    }
                        .environment(apiClient)
                        .environment(trialLogger)
                        .environment(runnerSettings)
                        .environment(sProgressStore)
                        .environment(profileStore)
                        .environment(appSync)
                        .environment(purchases)
                        .transition(.opacity)
                }

                if !appReady {
                    SplashScreen(status: loadingStatus)
                }
            }
            .animation(.easeOut(duration: 0.4), value: appReady)
            // Back to the front (e.g. after the lock screen): bring in progress from other devices.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, appReady { Task { await appSync.appBecameActive() } }
            }
            // Signed in from the account screens: back to the app's own orientation.
            .onChange(of: appSync.accountCheck) { _, check in
                if check == nil, profileStore.hasProfile { OrientationHelper.restoreAppDefault() }
            }
            // Google sign-in comes back to the app through its URL scheme.
            .onOpenURL { url in _ = GIDSignIn.sharedInstance.handle(url) }
            .task {
                // Prepare the character alongside startup, without delaying the welcome page.
                if !profileStore.hasProfile { BeemooEntrance.preload() }
                apiClient.profileStore = profileStore
                // Check backend connectivity
                loadingStatus = "Connecting to server..."
                let reachable = await checkBackend()

                appSync.attach(apiClient: apiClient, profiles: profileStore,
                               progress: sProgressStore, attempts: trialLogger)
                // Renewals and purchases made elsewhere arrive here; the server records them.
                purchases.onTransactionUpdate = { signed in
                    Task { await appSync.recordPurchase(signedTransaction: signed) }
                }
                purchases.start()
                await purchases.refreshEntitlements()
                // Signed in with Apple: still allowed by the parent's Apple ID? If not, sign out here.
                await appSync.checkAppleSignIn()
                if reachable {
                    // A signed-in phone with no child (e.g. a reinstall) gets the account's child back instead of setup.
                    if !profileStore.hasProfile { loadingStatus = "Looking for saved progress..." }
                    if await appSync.onLaunch() {
                        OrientationHelper.restoreAppDefault()
                    }
                    // Paying Apple ID, nobody signed in: ask for an account first (plan doc rule 2).
                    await appSync.runAccountCheck()
                    loadingStatus = "Ready!"
                } else {
                    loadingStatus = "Could not reach server. Check WiFi."
                    // Wait a bit then show the app anyway (bundle data still works)
                    try? await Task.sleep(for: .milliseconds(2000))
                }

                // A restored profile skips onboarding and no longer needs the model.
                if profileStore.hasProfile { BeemooEntrance.discardPreload() }
                withAnimation {
                    appReady = true
                }
            }
        }
    }

    private func checkBackend() async -> Bool {
        for attempt in 0..<5 {
            if attempt > 0 {
                loadingStatus = "Connecting to server (attempt \(attempt + 1))..."
                try? await Task.sleep(for: .milliseconds(1000))
            }
            if await apiClient.findServer() { return true }
        }
        return false
    }
}
