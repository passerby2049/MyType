// Abstract:
// The parts of VoiceInputManager around a dictation rather than in it:
// the deadlines, typing the last one again, the timing line, saving the
// record and a polish that came back late.
// Split out so VoiceInputManager.swift stays under 500 lines.

import AppKit
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "MyType",
    category: "VoiceInputManager"
)

extension VoiceInputManager {
    /// What `operation` returns, or nil when it isn't done within `deadline`
    /// — returned at the deadline, not when it ends. A task group awaiting a
    /// task's value waited for the task anyway (cancelling the group doesn't
    /// reach an unstructured task), so a 25 s polish held the pill 25 s and
    /// then typed the raw text (10/19).
    static func first<T: Sendable>(
        within deadline: Duration,
        onTimeout: @escaping @Sendable () -> Void = {},
        _ operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (T?) -> Bool = { value in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
                return first
            }
            Task { _ = finish(await operation()) }
            Task {
                try? await Task.sleep(for: deadline)
                if finish(nil) { onTimeout() }
            }
        }
    }

    /// ⌃⌥V and the menu: type the last dictation again where the user is.
    func retypeLast() {
        guard let last = VoiceInputStore.shared.records.max(by: { $0.createdAt < $1.createdAt }) else { return }
        retypeIntoFrontmost(last)
    }

    /// Type a past dictation into the frontmost app (not into MyType). Waits
    /// for the hotkey's modifiers to come up so they don't join the typing.
    func retypeIntoFrontmost(_ record: VoiceInputRecord) {
        guard !state.isProcessing, state != .recording else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            let front = NSWorkspace.shared.frontmostApplication
            let ours = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            _ = await TextInjector.inject(
                record.text.isEmpty ? record.rawTranscript : record.text,
                targetPID: ours ? nil : front?.processIdentifier,
                targetName: ours ? nil : front?.localizedName
            )
        }
    }

    /// One line per dictation: where the time between letting go of the key
    /// and the text appearing went. Whether a slow polish was a cold session
    /// is the "turn N (spawned for it — cold)" line before it.
    func logTiming(stoppedAt: Date, stt: TimeInterval, polish: TimeInterval?) {
        let total = Date().timeIntervalSince(stoppedAt)
        let typing = total - stt - (polish ?? 0)
        let polishText = polish.map { String(format: "%.2f", $0) } ?? "-"
        logger.notice("Timing: stop→typed \(String(format: "%.2f", total), privacy: .public) s = stt \(String(format: "%.2f", stt), privacy: .public) + polish \(polishText, privacy: .public) + rest \(String(format: "%.2f", typing), privacy: .public)")
    }

    /// The polish that missed the deadline (the raw text was typed): when it
    /// comes back, the record gets it and the card offers to copy it. With
    /// history off nothing would keep it, so it's cancelled.
    func keepLatePolish(_ task: Task<String, Error>, id: UUID, input: String, startedAt: Date) {
        guard VoiceInputStore.isHistoryEnabled else {
            task.cancel()
            return
        }
        Task {
            do {
                let polished = try await task.value
                let totalTime = Date().timeIntervalSince(startedAt)
                let wasRewritten = polished != input
                logger.info("LLM polish late result in \(String(format: "%.1f", totalTime))s — updating history")
                if wasRewritten { ProblemCard.shared.polishArrived(polished) }
                VoiceInputStore.shared.update(id) { rec in
                    rec.text = polished
                    rec.wasRewritten = wasRewritten
                    rec.llmPolishTime = totalTime
                }
            } catch is CancellationError {
                // Parent was cancelled — the raw-text record is already saved.
            } catch {
                let totalTime = Date().timeIntervalSince(startedAt)
                logger.error("LLM polish failed after \(String(format: "%.1f", totalTime))s: \(error.localizedDescription, privacy: .public)")
                VoiceInputStore.shared.update(id) { $0.llmPolishTime = totalTime }
            }
        }
    }

    func saveHistoryRecordIfNeeded(_ record: VoiceInputRecord) {
        if VoiceInputStore.isHistoryEnabled {
            VoiceInputStore.shared.add(record)
            MyVoice.dictated(VoiceInputStore.audioDirectory.appending(path: record.audioFileName), at: record.createdAt)
        } else {
            let audioURL = VoiceInputStore.audioDirectory.appending(path: record.audioFileName)
            try? FileManager.default.removeItem(at: audioURL)
            logger.info("History disabled — skipped voice input record: \(record.id)")
        }
    }

}
