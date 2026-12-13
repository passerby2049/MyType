// Abstract:
// STT engine dispatch — Qwen3-ASR (speech-swift, MLX) and Apple Speech (AppleSpeechEngine.swift).

import AVFoundation
import Foundation
import MLX
import Qwen3ASR
import SpeechKit
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "MyType",
    category: "VoiceInputManager"
)

extension VoiceInputManager {

    // MARK: - Transcription

    func transcribeAudio(at url: URL) async throws -> String {
        let choice = VoiceInputEngineChoice.current
        let language = VoiceInputLanguage.current

        switch choice {
        case .qwen3Large, .qwen3Small:
            return try await transcribeWithQwen3(at: url, engine: choice, language: language)
        case .appleSpeech:
            return try await AppleSpeech.transcribe(url, language: language)
        }
    }

    /// The loaded model for `engine`, loading (and on first use downloading)
    /// it if needed.
    func qwen3Model(for engine: VoiceInputEngineChoice) async throws -> Qwen3ASRModel {
        if let model = qwen3Model, qwen3LoadedEngine == engine { return model }
        // The launch's prewarm may still be loading (or downloading) it when the first dictation or a practice
        // take asks: wait for that one. Two loads at once held the weights twice and downloaded into one folder twice.
        if let loading = qwen3Loading, loading.engine == engine { return try await loading.task.value }
        guard let modelID = engine.modelID else { throw TranscriptionError.couldNotDownloadModel }
        qwen3Model = nil
        // Download and weight loading off the main thread (~2 GB for 1.7B), shared with the other apps (SpeechKit).
        let task = Task { try await QwenSpeech.load(modelID) }
        qwen3Loading = (engine, task)
        defer { if qwen3Loading?.task == task { qwen3Loading = nil } }
        let model = try await task.value
        // Kept only while this is still the load in flight: when the engine was switched meanwhile, the newer load owns
        // qwen3Model and a slower old one finishing later must not replace it.
        if qwen3Loading?.task == task {
            qwen3Model = model
            qwen3LoadedEngine = engine
        }
        return model
    }

    /// Transcribe with Qwen3-ASR. The recently used vocabulary goes in as
    /// context: the model leans toward those spellings while it listens
    /// (measured: mixed-in terms 18/28 → 28/28, docs/eval-2026-10-09.md).
    func transcribeWithQwen3(
        at url: URL,
        engine: VoiceInputEngineChoice,
        language: VoiceInputLanguage
    ) async throws -> String {
        let model = try await qwen3Model(for: engine)
        // Reading the file is timed apart from recognizing it (the log below); recognizing frees MLX's scratch after.
        let loadStart = Date()
        let samples = try await QwenSpeech.audio(from: url)
        let loadSeconds = Date().timeIntervalSince(loadStart)
        let audioSeconds = Double(samples.count) / 16000
        // Nobody speaking: no recognize (on near silence the model makes text up). Over the 1,537 saved clips this
        // drops 8, all empty or garbage.
        guard QwenSpeech.hasSpeech(samples, rate: 16000) else {
            logger.info("No speech in \(String(format: "%.2f", audioSeconds), privacy: .public) s — not recognized")
            return ""
        }
        let contextTerms = VocabularyStore.shared.recognitionTerms
        let heard = try await QwenSpeech.transcribe(model, samples: samples, rate: 16000,
                                                    language: language.qwen3Hint,
                                                    context: Self.recognitionContext(contextTerms)) ?? ""
        // The model sometimes reads its context back instead of the speech (10/20: a 2.3 s clip came back as the
        // whole vocabulary and was typed into the app).
        let text = Self.echoesContext(heard, terms: contextTerms) ? "" : heard
        if text.isEmpty, !heard.isEmpty { logger.warning("Recognition read the vocabulary back — dropped") }
        // Capture gap: how much of the time the user held the key isn't in
        // the file — a slow microphone start eats the first words.
        let gapMs = Int((recordingDuration - audioSeconds) * 1000)
        let line = "Audio \(String(format: "%.2f", audioSeconds)) s of \(String(format: "%.2f", recordingDuration)) s held (gap \(gapMs) ms), decode+resample \(Int(loadSeconds * 1000)) ms"
        if gapMs >= 350 { logger.warning("\(line, privacy: .public)") } else { logger.info("\(line, privacy: .public)") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recognize a recording exactly as `request` says (practice takes):
    /// its language hint and context only — nothing from the vocabulary.
    func transcribe(at url: URL, request: RecognitionRequest) async throws -> String {
        let choice = VoiceInputEngineChoice.current
        if choice == .appleSpeech {
            return try await AppleSpeech.transcribe(url, language: VoiceInputLanguage(rawValue: request.language ?? "") ?? .english)
        }
        let model = try await qwen3Model(for: choice)
        return try await QwenSpeech.transcribe(model, file: url, language: request.language, context: request.context) ?? ""
    }

    /// Whether `text` is the vocabulary read back: four or more of its terms, and they make up most of the text.
    static func echoesContext(_ text: String, terms: [String]) -> Bool {
        let found = terms.filter { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) }
        guard found.count >= 4 else { return false }
        let covered = found.reduce(0) { $0 + $1.count }
        let letters = text.count(where: { $0.isLetter || $0.isNumber })
        return Double(covered) >= Double(letters) * 0.6
    }

    static func recognitionContext(_ terms: [String]) -> String? {
        terms.isEmpty ? nil : "Vocabulary: " + terms.joined(separator: ", ")
    }
}
