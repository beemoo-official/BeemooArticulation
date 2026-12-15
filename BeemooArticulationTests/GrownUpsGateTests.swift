import Foundation
import Testing
@testable import BeemooArticulation

/// The grown-ups question: a birth year that makes you 18 to 122 (oldest ever recorded) this year.
@MainActor
struct GrownUpsGateTests {
    let calendar = Calendar(identifier: .gregorian)
    var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))! }

    func pass(_ year: Int) -> Bool { GrownUpsGateView.isGrownUp(birthYear: year, now: now, calendar: calendar) }

    @Test func grownUpsPass() {
        #expect(pass(1990))
        #expect(pass(2008))   // 18 this year
        #expect(pass(1926))   // 100 this year
        #expect(pass(1904))   // 122 this year, the oldest ever recorded
    }

    @Test func childrenAndNonsenseDoNot() {
        #expect(!pass(2009))  // 17
        #expect(!pass(2020))
        #expect(!pass(2026))
        #expect(!pass(1903))  // 123, older than anyone ever recorded
        #expect(!pass(1234))
        #expect(!pass(9999))
    }
}
