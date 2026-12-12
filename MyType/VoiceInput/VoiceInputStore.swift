// Abstract:
// Persistent storage for voice input records.
// Data lives under ~/Library/Application Support/MyType/VoiceInput/

import Foundation
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "MyType",
    category: "VoiceInputStore"
)

@MainActor @Observable
final class VoiceInputStore {
    static let shared = VoiceInputStore()
    static let saveHistoryKey = "voiceInputSaveHistory"
    static let historyRetentionDaysKey = "voiceInputHistoryRetentionDays"

    private(set) var records: [VoiceInputRecord] = []

    // MARK: - Directories

    // Pure paths, `nonisolated` so code off the main actor (voice samples,
    // practice takes) can use them.

    /// Root directory: ~/Library/Application Support/MyType/VoiceInput/
    nonisolated static let baseDirectory: URL = {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        return appSupport
            .appending(path: "MyType")
            .appending(path: "VoiceInput")
    }()

    /// Audio files directory: .../VoiceInput/audio/
    nonisolated static let audioDirectory: URL = {
        baseDirectory.appending(path: "audio")
    }()

    /// History JSON file: .../VoiceInput/history.json
    private static let historyFile: URL = {
        baseDirectory.appending(path: "history.json")
    }()

    // MARK: - Init

    private init() {
        ensureDirectories()
        load()
    }

    // MARK: - Public API

    static var isHistoryEnabled: Bool {
        if UserDefaults.standard.object(forKey: saveHistoryKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: saveHistoryKey)
    }

    /// Add a new record and persist immediately.
    func add(_ record: VoiceInputRecord) {
        records.insert(record, at: 0) // Newest first
        pruneRecords()
        save()
        logger.info("Added voice input record: \(record.id)")
    }

    /// Mutate an existing record in place and persist. No-op if the id
    /// no longer exists (e.g. the user deleted it while the late LLM
    /// polish was still flying in).
    func update(_ id: UUID, mutate: (inout VoiceInputRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        mutate(&records[index])
        save()
        logger.info("Updated voice input record: \(id)")
    }

    /// Mutate several records with one save. Ids that no longer exist
    /// are skipped.
    func update(_ changes: [UUID: (inout VoiceInputRecord) -> Void]) {
        var changed = 0
        for index in records.indices {
            guard let mutate = changes[records[index].id] else { continue }
            mutate(&records[index])
            changed += 1
        }
        guard changed > 0 else { return }
        save()
        logger.info("Updated \(changed) voice input records")
    }

    /// Delete a record by ID, removing its audio file too.
    func delete(_ id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[index]
        let audioURL = Self.audioDirectory.appending(path: record.audioFileName)
        try? FileManager.default.removeItem(at: audioURL)
        records.remove(at: index)
        save()
        logger.info("Deleted voice input record: \(id)")
    }

    /// Delete all records and their audio files.
    func deleteAll() {
        let removed = records
        records.removeAll()
        for record in removed {
            let audioURL = Self.audioDirectory.appending(path: record.audioFileName)
            try? FileManager.default.removeItem(at: audioURL)
        }
        save()
        logger.info("Deleted all voice input records: \(removed.count)")
    }

    /// Full path to a record's audio file.
    func audioURL(for record: VoiceInputRecord) -> URL {
        Self.audioDirectory.appending(path: record.audioFileName)
    }

    /// Generate a unique audio file name for a new recording.
    static func newAudioFileName(id: UUID = UUID()) -> String {
        "\(id.uuidString).m4a"
    }

    /// Full path for a new recording file.
    static func newAudioFileURL(id: UUID = UUID()) -> URL {
        audioDirectory.appending(path: newAudioFileName(id: id))
    }

    // MARK: - Persistence

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(
            at: Self.baseDirectory,
            withIntermediateDirectories: true
        )
        try? fm.createDirectory(
            at: Self.audioDirectory,
            withIntermediateDirectories: true
        )
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.historyFile) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            records = try decoder.decode([VoiceInputRecord].self, from: data)
            let loadedCount = records.count
            pruneRecords()
            if records.count != loadedCount {
                save()
            }
            logger.info("Loaded \(self.records.count) voice input records")
        } catch {
            logger.error("Failed to load voice input history: \(error)")
        }
    }

    private func save() {
        JSONFile.save(records, to: Self.historyFile, what: "voice input history")
    }

    private func pruneRecords() {
        let retentionDays = UserDefaults.standard.integer(forKey: Self.historyRetentionDaysKey)
        guard retentionDays > 0,
              let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: .now)
        else { return }

        var kept: [VoiceInputRecord] = []
        var removed: [VoiceInputRecord] = []

        for record in records {
            if record.createdAt < cutoff {
                removed.append(record)
            } else {
                kept.append(record)
            }
        }

        guard !removed.isEmpty else { return }

        records = kept
        for record in removed {
            let audioURL = Self.audioDirectory.appending(path: record.audioFileName)
            try? FileManager.default.removeItem(at: audioURL)
        }
        logger.info("Pruned \(removed.count) voice input records")
    }
}

/// Writes the stores' JSON files off the main thread, one at a time in the
/// order asked. Each save had its own detached task before, so two saves in a
/// row — a record added, then marked judged a moment later — could finish in
/// either order and leave the older snapshot on disk (in a replica, 20 of 40
/// times).
enum JSONFile {
    private static let queue = DispatchQueue(label: "MyType.json-saves", qos: .utility)

    static func save<T: Encodable & Sendable>(_ value: T, to url: URL, what: String) {
        queue.async {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(value).write(to: url, options: .atomic)
            } catch {
                logger.error("Failed to save \(what, privacy: .public): \(error)")
            }
        }
    }
}
