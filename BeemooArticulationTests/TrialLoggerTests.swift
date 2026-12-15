import Foundation
import Testing
@testable import BeemooArticulation

/// Practice attempts must survive closing the app (TrialLogger saves them to a file).
@MainActor
struct TrialLoggerTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("trials.jsonl")
    }

    private func record(_ n: Int, outcome: String = "correct") -> TrialRecord {
        TrialRecord(id: UUID(), screenId: n, activityId: "s-sound-level-1", concept: "s",
                    firstTry: outcome == "correct", attempts: 1, timestamp: Date(),
                    stimulusId: "s-initial-sun", targetWord: "sun", targetPosition: "initial",
                    stimulusType: "word", firstAttemptOutcome: outcome, retryPrompted: false,
                    retryOutcome: nil, level: 1)
    }

    @Test func attemptsComeBackAfterRestart() {
        let url = tempFile()
        let first = TrialLogger(fileURL: url)
        let logged = [record(1), record(2, outcome: "incorrect"), record(3)]
        logged.forEach(first.log)

        let reopened = TrialLogger(fileURL: url)   // like launching the app again
        #expect(reopened.records().map(\.id) == logged.map(\.id))
        #expect(reopened.records().map(\.firstAttemptOutcome) == ["correct", "incorrect", "correct"])
        #expect(abs(reopened.records()[0].timestamp.timeIntervalSince(logged[0].timestamp)) < 0.001)
    }

    @Test func newAttemptsAddToSavedOnes() {
        let url = tempFile()
        TrialLogger(fileURL: url).log(record(1))
        let second = TrialLogger(fileURL: url)
        second.log(record(2))
        #expect(TrialLogger(fileURL: url).records().count == 2)
    }

    @Test func damagedLineIsSkippedNotFatal() throws {
        let url = tempFile()
        TrialLogger(fileURL: url).log(record(1))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json\n".utf8))
        try handle.close()
        TrialLogger(fileURL: url).log(record(2))
        #expect(TrialLogger(fileURL: url).records().map(\.screenId) == [1, 2])
    }

    @Test func noFileMeansMemoryOnly() {
        let logger = TrialLogger(fileURL: nil)
        logger.log(record(1))
        #expect(logger.records().count == 1)
    }
}
