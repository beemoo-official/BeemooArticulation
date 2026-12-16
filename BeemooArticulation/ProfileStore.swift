import Foundation

/// Holds the child profile on the device (UserDefaults, JSON) and whether the first
/// play session has been finished. Injected into the environment by the app.
@Observable
final class ProfileStore {
    /// Shown when no name was given (the parent may skip the name).
    static let defaultName = "Buddy"

    private(set) var profile: ChildProfile? {
        didSet { persistProfile() }
    }

    /// Set when the child finishes their first activity; later opens the save-progress offer.
    var firstSessionDone: Bool {
        didSet { defaults.set(firstSessionDone, forKey: Keys.firstSessionDone) }
    }

    var hasProfile: Bool { profile != nil }

    /// "Delete my child's data" was used on this device, and no new child has been set up since.
    /// While true, the app doesn't bring a saved child back from the account at launch (it would
    /// otherwise treat the empty phone as a new phone). Cleared when a new profile is saved.
    private(set) var childDeletedHere: Bool {
        didSet { defaults.set(childDeletedHere, forKey: Keys.childDeletedHere) }
    }

    /// The name the app shows and says: the child's name, or the friendly default.
    var displayName: String { profile?.name ?? Self.defaultName }

    private let defaults: UserDefaults

    private enum Keys {
        static let profile = "beemoo.childProfile"
        static let firstSessionDone = "beemoo.firstSessionDone"
        static let childDeletedHere = "beemoo.childDeletedHere"
    }

    /// True when a profile is saved on this device. Read at launch, before the store exists,
    /// to decide whether the app opens upright for onboarding.
    static func hasStoredProfile(defaults: UserDefaults = .standard) -> Bool {
        defaults.data(forKey: Keys.profile) != nil
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.profile),
           let stored = try? JSONDecoder().decode(ChildProfile.self, from: data) {
            self.profile = stored
        } else {
            self.profile = nil
        }
        self.firstSessionDone = defaults.bool(forKey: Keys.firstSessionDone)
        self.childDeletedHere = defaults.bool(forKey: Keys.childDeletedHere)
    }

    /// Saves the profile, cleaning the name on the way in.
    func save(_ newProfile: ChildProfile) {
        var p = newProfile
        p.name = p.name.flatMap { ChildProfile.cleanName($0) }
        profile = p
        childDeletedHere = false
    }

    /// After "Delete my child's data": no profile, and remember that it was deleted on purpose.
    func removeDeletedChild() {
        reset()
        childDeletedHere = true
    }

    /// Removes the profile so onboarding runs again (used by the debug "Restart onboarding" row).
    func reset() {
        profile = nil
        firstSessionDone = false
    }

    private func persistProfile() {
        if let profile, let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: Keys.profile)
        } else {
            defaults.removeObject(forKey: Keys.profile)
        }
    }
}
