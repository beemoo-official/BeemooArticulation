import Foundation

// MARK: - Trial record

struct TrialRecord: Sendable, Codable {
    let id: UUID
    let screenId: Int
    let activityId: String
    let concept: String
    var firstTry: Bool
    var attempts: Int
    let timestamp: Date

    // Articulation-specific fields
    var stimulusId: String?
    var targetWord: String?
    var targetPosition: String?        // "initial" / "final" / "medial"
    var stimulusType: String?          // "word" / "sentence"
    var firstAttemptOutcome: String?   // "correct" / "incorrect" / "skip"
    var retryPrompted: Bool?
    var retryOutcome: String?          // "correct" / "incorrect" / "skip"
    var level: Int?
}

// MARK: - Protocol boundary for future API integration

protocol TrialLogging: Sendable {
    func log(_ record: TrialRecord)
    func records() -> [TrialRecord]
}

// MARK: - Saved on the device

/// Keeps every practice attempt, saved on the device so they survive closing the app.
///
/// Attempts are appended one per line (JSON Lines) to `Application Support/Beemoo/trials.jsonl`,
/// so saving one never rewrites the file. About 360 bytes per attempt: a year of daily practice is
/// roughly 8–20 MB. The file is included in the phone's iCloud/computer backup. Later the same
/// records will be uploaded to the parent's account (see TODO.md).
@Observable
final class TrialLogger: TrialLogging {
    private var _records: [TrialRecord] = []
    /// nil keeps attempts in memory only (previews).
    private let fileURL: URL?

    init(fileURL: URL? = TrialLogger.defaultFileURL) {
        self.fileURL = fileURL
        if let fileURL { _records = Self.load(from: fileURL) }
    }

    func log(_ record: TrialRecord) {
        _records.append(record)
        if let fileURL { Self.append(record, to: fileURL) }
    }

    func records() -> [TrialRecord] {
        _records
    }

    /// "Delete my child's data": forgets every saved attempt and deletes the file.
    func clearAll() {
        _records = []
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    // MARK: Storage

    nonisolated static var defaultFileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return base.appendingPathComponent("Beemoo", isDirectory: true).appendingPathComponent("trials.jsonl")
    }

    /// Reads every saved attempt; a damaged line is skipped rather than losing the rest.
    private static func load(from url: URL) -> [TrialRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? decoder.decode(TrialRecord.self, from: Data($0))
        }
    }

    private static func append(_ record: TrialRecord, to url: URL) {
        guard var line = try? JSONEncoder().encode(record) else { return }
        line.append(UInt8(ascii: "\n"))
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: url.path) {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try line.write(to: url, options: .atomic)
                return
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            print("⚠️ TrialLogger: couldn't save an attempt: \(error)")
        }
    }
}
