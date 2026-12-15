import Foundation

/// The child set up during onboarding. Stored on the device; synced to the parent's
/// account once they sign up (later steps).
struct ChildProfile: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    /// Optional first name. Always stored cleaned (see `cleanName`), never an empty string.
    var name: String?
    /// Age in years. Not asked during onboarding (dropped Dec 14, 2026); kept optional for later.
    var age: Int?
    /// Catalog umbrella keys the parent picked, e.g. "clear-speech". Order = order picked.
    var focusAreas: [String] = []
    var createdAt: Date = Date()

    nonisolated static let maxNameLength = 20

    /// Trims and collapses spaces and caps the length. Returns nil for a blank name.
    nonisolated static func cleanName(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: { $0.isWhitespace })
        let joined = words.joined(separator: " ")
        guard !joined.isEmpty else { return nil }
        return String(joined.prefix(maxNameLength))
    }
}
