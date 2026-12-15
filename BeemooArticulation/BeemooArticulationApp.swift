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
                        // No child profile yet (fresh install, or "Restart onboarding") → setup first.
                        if profileStore.hasProfile {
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
            // Google sign-in comes back to the app through its URL scheme.
            .onOpenURL { url in _ = GIDSignIn.sharedInstance.handle(url) }
            .task {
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
                    // A subscription family on a new phone gets their child back instead of setup.
                    if !profileStore.hasProfile { loadingStatus = "Looking for saved progress..." }
                    if await appSync.onLaunch() {
                        OrientationHelper.restoreAppDefault()
                    }
                    loadingStatus = "Ready!"
                } else {
                    loadingStatus = "Could not reach server. Check WiFi."
                    // Wait a bit then show the app anyway (bundle data still works)
                    try? await Task.sleep(for: .milliseconds(2000))
                }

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
