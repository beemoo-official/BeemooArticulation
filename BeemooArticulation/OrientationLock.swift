import SwiftUI
import UIKit

// MARK: - Shared orientation state

@Observable
final class OrientationLock {
    /// The whole app is landscape on iPhone (home, maps and games alike, so the phone never turns
    /// between them); iPad rotates freely.
    static var appDefault: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .landscape
    }

    var mask: UIInterfaceOrientationMask = OrientationLock.appDefault
}

// MARK: - AppDelegate

class AppDelegate: NSObject, UIApplicationDelegate {
    static let orientationLock = OrientationLock()

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock.mask
    }
}

// MARK: - Orientation helpers

enum OrientationHelper {
    static func lockLandscape() {
        let lock = AppDelegate.orientationLock
        guard lock.mask != .landscape else { return }
        lock.mask = .landscape

        // Skip force-rotation on iPad
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }

        requestGeometryUpdate(.landscapeRight)
    }

    static func lockPortrait() {
        let lock = AppDelegate.orientationLock
        guard lock.mask != .portrait else { return }
        lock.mask = .portrait

        guard UIDevice.current.userInterfaceIdiom != .pad else { return }

        requestGeometryUpdate(.portrait)
    }

    /// The rule: games and the home screen are sideways; everything for parents (setup,
    /// sign-up and sign-in, the paywall, the grown-ups area and its settings) is upright on
    /// iPhone, like ABCmouse's Parent Center. iPad keeps rotating freely.
    static func lockParentPortrait() {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        lockPortrait()
    }

    /// Back to the app's normal orientation: landscape on iPhone, free on iPad.
    static func restoreAppDefault() {
        let lock = AppDelegate.orientationLock
        let target = OrientationLock.appDefault
        guard lock.mask != target else { return }
        lock.mask = target
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        requestGeometryUpdate(.landscapeRight)
    }

    private static func requestGeometryUpdate(_ orientation: UIInterfaceOrientation) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }

        let geometryPreferences = UIWindowScene.GeometryPreferences.iOS(
            interfaceOrientations: orientation == .portrait ? .portrait : .landscapeRight
        )
        scene.requestGeometryUpdate(geometryPreferences) { error in
            // Rotation request may fail if the device is locked — that's fine
        }

        // Force UIKit to re-query supported orientations
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

