// Abstract:
// Custom vocabulary store for voice input — improves STT accuracy
// for domain-specific terms, proper nouns, and abbreviations. The term
// and the rules for using it are in VocabularyTerm.swift.

import Foundation
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "MyType",
    category: "VocabularyStore"
)

@MainActor @Observable
final class VocabularyStore {
    static let shared = VocabularyStore()

    private(set) var terms: [VocabularyTerm] = []

    var enabledTerms: [VocabularyTerm] {
        terms.filter(\.enabled)
    }

    /// Recognition context: the most recently used enabled terms.
    var recognitionTerms: [String] {
        VocabularyMatch.recognitionTerms(terms)
    }

    // nonisolated so the background save Task.detached can read it
    // without a Swift 6 strict-concurrency violation.
    nonisolated private static let fileURL: URL = {
        VoiceInputStore.baseDirectory.appending(path: "vocabulary.json")
    }()

    private init() {
        load()
    }

    // MARK: - Public API

    /// Add a new term.
    func add(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Avoid duplicates
        if terms.contains(where: {
            $0.term.lowercased() == trimmed.lowercased()
        }) { return }

        // Counts as just used, so a new term is in recognition's short list at once.
        terms.append(VocabularyTerm(term: trimmed, lastUsedAt: Date()))
        save()
    }

    func setEnabled(_ id: UUID, enabled: Bool) {
        guard let index = terms.firstIndex(where: { $0.id == id }) else { return }
        terms[index].enabled = enabled
        save()
    }

    /// Remove a term by ID.
    func remove(_ id: UUID) {
        terms.removeAll { $0.id == id }
        save()
    }

    /// Count enabled vocabulary terms in the final output and update
    /// per-term usage stats. Returns total matched occurrences. Whole words
    /// only: "Git" inside "GitHub" isn't a use of Git.
    func recordHits(in text: String) -> Int {
        guard !text.isEmpty, !terms.isEmpty else { return 0 }

        var total = 0
        var changed = false
        let now = Date()

        for index in terms.indices {
            guard terms[index].enabled else { continue }
            let needle = terms[index].term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }

            let count = VocabularyMatch.count(needle, in: text)
            if count > 0 {
                terms[index].hitCount += count
                terms[index].lastUsedAt = now
                total += count
                changed = true
            }
        }

        if changed { save() }
        return total
    }

    // MARK: - Persistence

    /// No file: an empty list (the page's presets fill it). A file that
    /// can't be read is moved aside, not overwritten by the next save.
    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            terms = try decoder.decode([VocabularyTerm].self, from: data)
            logger.info("Loaded \(self.terms.count) vocabulary terms")
        } catch {
            logger.error("Failed to load vocabulary: \(error)")
            let aside = Self.fileURL.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: Self.fileURL, to: aside)
        }
    }

    private func save() {
        let terms = self.terms
        Task.detached(priority: .utility) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(terms)
                try data.write(to: Self.fileURL, options: .atomic)
            } catch {
                logger.error("Failed to save vocabulary: \(error)")
            }
        }
    }
}
