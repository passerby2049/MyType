// Abstract:
// Keeps the user's own voice ("me") fresh in the voice library every app of ours shares (LifeKit docs/voices.md).

import Foundation
import LifeKit
import Security
import SpeechKit
import os

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "MyType", category: "MyVoice")

/// Every clip MyType records is the user, through the Mac's microphone: the cleanest source of "me" the apps have.
/// After a dictation, at most once a day, a clip with ≥ 3 s of speech is cut to ≤ 10 s and kept as a sample
/// (SpeechKit's voiceprint model, device `.mac`); `Voices.keepPerDevice` retires the oldest. The first time, eight
/// are picked from the history (Chinese and English, different days). Nothing here ever shows an error: a sample
/// that can't be kept is skipped.
enum MyVoice {
    static let app = "MyType"
    /// Samples the first run picks from the history.
    static let seedCount = 8

    /// The shared iCloud container is in this build's entitlements (CloudKit stops the app without it).
    static let canUseICloud: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
        else { return false }
        return (value as? [String])?.contains(LifeCloud.containerID) == true
    }()

    /// At launch: makes sure "me" exists and, when MyType has kept no sample of it yet, seeds it from the history.
    static func start(history: [VoiceInputRecord]) {
        guard canUseICloud else {
            logger.notice("No iCloud container in this build — voice samples off")
            return
        }
        Task.detached(priority: .utility) {
            do {
                let me = try await VoiceStore.shared.me()
                guard await kept(of: me).isEmpty else { return }
                let picked = pick(history)
                var count = 0
                for record in picked where count < seedCount {
                    if (try? await keep(VoiceInputStore.audioDirectory.appending(path: record.audioFileName),
                                        at: record.createdAt, for: me)) == true { count += 1 }
                }
                // Read back through iCloud (a fresh copy, not this device's): the samples really arrived.
                let fresh = VoiceStore(folder: FileManager.default.temporaryDirectory
                    .appending(path: "MyVoice-check-\(UUID().uuidString)", directoryHint: .isDirectory))
                let there = try await fresh.refresh().samples(of: me.id, model: Speakers.model).filter { $0.app == app }
                logger.notice("Seeded \(count, privacy: .public) samples of me from the history; iCloud has \(there.count, privacy: .public) from MyType")
            } catch {
                logger.info("Voice seed skipped: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// After a dictation: its clip becomes a sample when MyType kept none today.
    static func dictated(_ audio: URL, at date: Date) {
        guard canUseICloud else { return }
        Task.detached(priority: .utility) {
            let local = await VoiceStore.shared.load()
            let today = Calendar.current.startOfDay(for: date)
            if local.samples(of: Voices.meID, model: Speakers.model).contains(where: { $0.app == app && $0.date >= today }) { return }
            do {
                let me = try await VoiceStore.shared.me()
                guard await !kept(of: me).contains(where: { $0.date >= today }) else { return }
                if try await keep(audio, at: date, for: me) { logger.info("Kept today's voice sample") }
            } catch {
                logger.info("Voice sample skipped: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func kept(of me: Voices.Person) async -> [Voices.Sample] {
        await VoiceStore.shared.library.samples(of: me.id, model: Speakers.model).filter { $0.app == app && $0.device == .mac }
    }

    /// One recording → one sample; false when it has too little speech.
    private static func keep(_ audio: URL, at date: Date, for me: Voices.Person) async throws -> Bool {
        let sound = try await QwenSpeech.audio(from: audio)
        guard let clip = Speakers.sampleClip(sound) else { return false }
        let file = FileManager.default.temporaryDirectory.appending(path: "MyVoice-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        try Speakers.writeClip(clip.samples, to: file)
        let vector = try await Speakers.shared.voiceprint(clip.samples)
        let sample = Voices.Sample(person: me.id, model: Speakers.model, vector: vector, device: .mac,
                                   seconds: clip.speech, date: date, app: app)
        try await VoiceStore.shared.add(sample, clip: file)
        return true
    }

    /// The history's clips to seed from, best first: long enough, Chinese and English in turn, newest first, one a day.
    static func pick(_ history: [VoiceInputRecord]) -> [VoiceInputRecord] {
        let usable = history.filter { record in
            record.duration >= 4 && !record.rawTranscript.isEmpty
                && FileManager.default.fileExists(atPath: VoiceInputStore.audioDirectory.appending(path: record.audioFileName).path)
        }.sorted { $0.createdAt > $1.createdAt }
        let chinese = usable.filter { $0.rawTranscript.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
        let english = usable.filter { record in !chinese.contains { $0.id == record.id } }
        var days = Set<DateComponents>()
        var out: [VoiceInputRecord] = []
        var queues = [chinese[...], english[...]]
        var turn = 0
        // A few spare: a clip may turn out to have under 3 s of speech.
        while out.count < seedCount * 2, queues.contains(where: { !$0.isEmpty }) {
            let q = queues[turn % 2].isEmpty ? (turn + 1) % 2 : turn % 2
            let record = queues[q].removeFirst()
            if days.insert(Calendar.current.dateComponents([.year, .month, .day], from: record.createdAt)).inserted {
                out.append(record)
                turn += 1
            }
        }
        return out
    }
}
