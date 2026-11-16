// Abstract:
// A vocabulary term, what recognition writes instead of it ("heard as"),
// and the pure rules for using the list: which terms recognition gets as
// context, which terms the polish gets for one transcript, and matching
// as whole words. Foundation only, so a swift script can compile it
// (eval/vocab-check replays these rules over history.json).

import Foundation

/// Source of a vocabulary term.
enum VocabularyTermSource: String, Codable {
    case manual     // User-added
    case automatic  // System-learned from corrections (v2)
}

struct VocabularyTerm: Codable, Identifiable, Hashable {
    var id: UUID
    var term: String
    /// What recognition writes for this term instead (迷你 for Mini): only
    /// forms seen in real raw transcripts. Hints for the polish, never
    /// recognition context (that would bias toward the wrong spelling).
    var heard: [String]
    var source: VocabularyTermSource
    var enabled: Bool
    var hitCount: Int
    /// Last time the term was in a dictation's final text (or when it was added).
    var lastUsedAt: Date?

    init(
        id: UUID = UUID(),
        term: String,
        heard: [String] = [],
        source: VocabularyTermSource = .manual,
        enabled: Bool = true,
        hitCount: Int = 0,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.term = term
        self.heard = heard
        self.source = source
        self.enabled = enabled
        self.hitCount = hitCount
        self.lastUsedAt = lastUsedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, term, heard, source, enabled, hitCount, lastUsedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        term = try container.decode(String.self, forKey: .term)
        heard = try container.decodeIfPresent([String].self, forKey: .heard) ?? []
        source = try container.decodeIfPresent(VocabularyTermSource.self, forKey: .source) ?? .manual
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hitCount = try container.decodeIfPresent(Int.self, forKey: .hitCount) ?? 0
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }
}

/// The rules for using the vocabulary (after Cicada's LiveFixes and Voxt's
/// glossary): a short, recent list for recognition; for the polish only the
/// terms this transcript shows, each with what it was heard as.
enum VocabularyMatch {
    /// Recognition context: the most recently used terms. A long list is
    /// slower and no more accurate (eval-2026-10-09), and stale terms pull
    /// speech toward them (10/16: 「ください和お願いします」 → "Claude 和 Karpathy").
    static let recognitionLimit = 30
    /// Terms the polish gets for one transcript (Voxt: 8).
    static let promptLimit = 8

    /// Enabled terms, most recently used first (never used last, in list order).
    static func recognitionTerms(_ terms: [VocabularyTerm], limit: Int = recognitionLimit) -> [String] {
        terms.enumerated()
            .filter { $0.element.enabled && !$0.element.term.trimmed.isEmpty }
            .sorted { a, b in
                let da = a.element.lastUsedAt ?? .distantPast, db = b.element.lastUsedAt ?? .distantPast
                return da != db ? da > db : a.offset < b.offset
            }
            .prefix(limit)
            .map(\.element.term.trimmed)
    }

    /// Heard forms each enabled term may use: two characters at least, not
    /// a spelling of any term, and claimed by that term alone (a form two
    /// terms claim tells the polish nothing). Keyed by term id.
    static func usableHeard(_ terms: [VocabularyTerm]) -> [UUID: [String]] {
        let enabled = terms.filter(\.enabled)
        let spellings = Set(enabled.map { $0.term.trimmed.lowercased() })
        var owners: [String: Set<UUID>] = [:]
        for t in enabled {
            for h in t.heard.map(\.trimmed) { owners[h.lowercased(), default: []].insert(t.id) }
        }
        var out: [UUID: [String]] = [:]
        for t in enabled {
            var seen = Set<String>()
            out[t.id] = t.heard.map(\.trimmed).filter { h in
                let key = h.lowercased()
                return h.count >= 2 && !spellings.contains(key) && owners[key]?.count == 1 && seen.insert(key).inserted
            }
        }
        return out
    }

    /// The terms this transcript shows: its spelling or one of its usable
    /// heard forms stands as a whole word in it. In list order, at most `promptLimit`.
    static func promptTerms(_ terms: [VocabularyTerm], transcript: String) -> [(term: String, heard: [String])] {
        let heard = usableHeard(terms)
        var out: [(term: String, heard: [String])] = []
        for t in terms where t.enabled && !t.term.trimmed.isEmpty {
            let forms = heard[t.id] ?? []
            let found = forms.filter { contains($0, in: transcript) }
            guard contains(t.term.trimmed, in: transcript) || !found.isEmpty else { continue }
            out.append((t.term.trimmed, forms))
            if out.count == promptLimit { break }
        }
        return out
    }

    /// The polish's vocabulary for one transcript, one term a line:
    /// "nihongo (heard as 零红狗, 你哄狗)". Nil when the transcript shows none.
    static func promptBlock(_ terms: [VocabularyTerm], transcript: String) -> String? {
        let found = promptTerms(terms, transcript: transcript)
        guard !found.isEmpty else { return nil }
        return found.map { $0.heard.isEmpty ? $0.term : "\($0.term) (heard as \($0.heard.joined(separator: ", ")))" }
            .joined(separator: "\n")
    }

    /// Whether `s` stands as a word of its own in `text`, ignoring case: a
    /// Latin edge of it never runs on into a Latin letter or digit around it
    /// (no "Git" inside "GitHub", no "S平" inside "iOS平台"). Han has no
    /// word edges, so a Han form matches anywhere.
    static func contains(_ s: String, in text: String) -> Bool { count(s, in: text, limit: 1) > 0 }

    /// How many times `s` stands as a whole word in `text` (see `contains`).
    static func count(_ s: String, in text: String, limit: Int = .max) -> Int {
        guard !s.isEmpty else { return 0 }
        let latin: (Character?) -> Bool = { $0.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        let edgeFirst = latin(s.first), edgeLast = latin(s.last)
        var n = 0
        var from = text.startIndex
        while n < limit, from < text.endIndex,
              let r = text.range(of: s, options: [.caseInsensitive], range: from..<text.endIndex) {
            let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : nil
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : nil
            if !(edgeFirst && latin(before)), !(edgeLast && latin(after)) {
                n += 1
                from = r.upperBound
            } else {
                from = text.index(after: r.lowerBound)
            }
        }
        return n
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
