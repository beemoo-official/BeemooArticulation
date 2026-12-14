import Foundation

enum Route: Hashable {
    case home
    case umbrella(key: String)
    case activity(id: String)
    case sPracticeHome
    case rPracticeHome
    case lPracticeHome
    case fPracticeHome
    case progress
    case rewards
    case tips
}
