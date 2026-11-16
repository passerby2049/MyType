// vocab-check — unit checks for VocabularyMatch (whole-word matching, heard-form rules, recent-first context), then a
// replay over history.json: which terms recognition and the polish would get under an old and a new vocabulary file.
// Build: swiftc -O -o vocab-check main.swift ../../MyType/VoiceInput/VocabularyTerm.swift
// Run:   ./vocab-check <history.json> <old vocabulary.json> <new vocabulary.json>
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}

// MARK: - Unit checks

check(!VocabularyMatch.contains("Git", in: "push to GitHub"), "Git inside GitHub")
check(VocabularyMatch.contains("git", in: "Git 提交"), "Git before Han, any case")
check(!VocabularyMatch.contains("S平", in: "iOS平台"), "S平 inside iOS平台")
check(VocabularyMatch.contains("迷你", in: "把它放到迷你上"), "Han matches inside Han")
check(VocabularyMatch.count("swift", in: "Swift and SwiftUI, swift.") == 2, "Swift counted twice, not in SwiftUI")
check(VocabularyMatch.count("API", in: "API Provider API") == 2, "API twice")
check(!VocabularyMatch.contains("Coco", in: "CoCoRo"), "Coco inside CoCoRo")

let day: (Int) -> Date = { Date(timeIntervalSince1970: TimeInterval($0) * 86_400) }
let terms = [
    VocabularyTerm(term: "Old", lastUsedAt: day(1)),
    VocabularyTerm(term: "Mini", heard: ["迷你", "逆"], lastUsedAt: day(10)),
    VocabularyTerm(term: "Off", enabled: false, lastUsedAt: day(20)),
    VocabularyTerm(term: "Never"),
    VocabularyTerm(term: "Minis", heard: ["迷你"], lastUsedAt: day(5)),
    VocabularyTerm(term: "Otto", heard: ["Auto", "Mini"], lastUsedAt: day(9)),
]
check(VocabularyMatch.recognitionTerms(terms) == ["Mini", "Otto", "Minis", "Old", "Never"], "recent first, disabled out")
check(VocabularyMatch.recognitionTerms(terms, limit: 2) == ["Mini", "Otto"], "limit")
let heard = VocabularyMatch.usableHeard(terms)
check(heard[terms[1].id] == [], "迷你 claimed twice, 逆 one char: none for Mini — \(heard[terms[1].id] ?? [])")
check(heard[terms[5].id] == ["Auto"], "a term's spelling is no heard form")
check(VocabularyMatch.promptTerms(terms, transcript: "Auto 做的").map(\.term) == ["Otto"], "heard form brings its term")
check(VocabularyMatch.promptTerms(terms, transcript: "automatic").isEmpty, "Auto inside automatic")
check(VocabularyMatch.promptBlock(terms, transcript: "Otto 和 Old") == "Old\nOtto (heard as Auto)", "block lines")
check(VocabularyMatch.promptBlock(terms, transcript: "Off") == nil, "disabled term never")

// Old files (no heard) still load.
let oldJSON = #"[{"id":"7E1F5C5B-2B54-4A3C-9C55-6B1A4D9F0001","term":"Claude","source":"manual","enabled":true,"hitCount":3,"lastUsedAt":"2026-10-20T14:58:41Z"}]"#
let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
let loaded = try dec.decode([VocabularyTerm].self, from: Data(oldJSON.utf8))
check(loaded.first?.heard == [] && loaded.first?.hitCount == 3, "old format loads")

print(failures == 0 ? "unit checks: all passed" : "unit checks: \(failures) failed")

// MARK: - Replay

let args = CommandLine.arguments
guard args.count == 4 else { exit(failures == 0 ? 0 : 1) }
struct Rec: Decodable { let createdAt: String; let rawTranscript: String; let text: String; let sentText: String? }
let history = try JSONDecoder().decode([Rec].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let old = try dec.decode([VocabularyTerm].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
let new = try dec.decode([VocabularyTerm].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))

// Before: recognition got every enabled term (up to 60), the polish every enabled term (up to 50).
let oldContext = old.filter(\.enabled).map(\.term).prefix(60)
let oldPrompt = Array(old.filter(\.enabled).map(\.term).prefix(50))
let newContext = VocabularyMatch.recognitionTerms(new)
print("\nrecognition context: before \(oldContext.count) terms, after \(newContext.count)")
print("  after: \(newContext.joined(separator: ", "))")

var fewer = 0, more = 0, same = 0, none = 0, totalNew = 0
var matchedByHeard = 0
for r in history {
    let found = VocabularyMatch.promptTerms(new, transcript: r.rawTranscript)
    totalNew += found.count
    if found.isEmpty { none += 1 }
    if found.count < oldPrompt.count { fewer += 1 } else if found.count > oldPrompt.count { more += 1 } else { same += 1 }
    if found.contains(where: { f in !VocabularyMatch.contains(f.term, in: r.rawTranscript) }) { matchedByHeard += 1 }
}
print("\npolish prompt terms over \(history.count) records: before \(oldPrompt.count) each; after avg " +
      String(format: "%.2f", Double(totalNew) / Double(history.count)) +
      " — fewer \(fewer), same \(same), more \(more); none at all \(none); brought in by a heard form \(matchedByHeard)")

// Wrong-term insertions: a term in the polished text that is in neither the raw nor (when known) the sent text.
var wrong = 0, wrongStillOffered = 0
for r in history where r.createdAt != "2026-10-20T14:58:41Z" {
    for t in oldPrompt where VocabularyMatch.contains(t, in: r.text) && !VocabularyMatch.contains(t, in: r.rawTranscript) {
        guard let sent = r.sentText, !VocabularyMatch.contains(t, in: sent) else { continue }
        wrong += 1
        let offered = VocabularyMatch.promptTerms(new, transcript: r.rawTranscript).contains { $0.term == t }
        if offered { wrongStillOffered += 1 }
        print("  wrong insertion \(r.createdAt): \(t) — offered after: \(offered)\n    raw:  \(r.rawTranscript.prefix(70))\n    sent: \(sent.prefix(70))")
    }
}
print("wrong-term insertions by the polish (term not in raw, user removed it): \(wrong); its term still offered after: \(wrongStillOffered)")

// The two cases from the analysis.
for at in ["2026-10-16T08:10:30Z", "2026-10-17T08:50:59Z"] {
    guard let r = history.first(where: { $0.createdAt == at }) else { continue }
    print("\n\(at)\n  raw:  \(r.rawTranscript)\n  sent: \(r.sentText ?? "-")")
    print("  context before has Karpathy: \(oldContext.contains("Karpathy")), Claude: \(oldContext.contains("Claude")); after Karpathy: \(newContext.contains("Karpathy")), Claude: \(newContext.contains("Claude"))")
    print("  polish before: all \(oldPrompt.count) terms (ListenWise: \(oldPrompt.contains("ListenWise")))")
    print("  polish after:  \(VocabularyMatch.promptBlock(new, transcript: r.rawTranscript) ?? "(none)")")
}
exit(failures == 0 ? 0 : 1)
