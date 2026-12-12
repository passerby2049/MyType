// Abstract:
// Apple Speech backend (SpeechTranscriber / SpeechAnalyzer) for the Apple
// Speech engine choice: one recording in, its final text out.

import AVFoundation
import Foundation
import Speech

enum AppleSpeech {
    /// The recording's final results, trimmed and joined with spaces, in the
    /// language's locale (one language at a time). The locale's model is
    /// downloaded first if it isn't installed.
    static func transcribe(_ url: URL, language: VoiceInputLanguage) async throws -> String {
        let locale = Locale(identifier: language.localeIdentifier)
        let id = locale.identifier(.bcp47)
        guard await SpeechTranscriber.supportedLocales.contains(where: { $0.identifier(.bcp47) == id }) else {
            throw TranscriptionError.localeNotSupported
        }
        if await !SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == id }),
           let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) {
            try await download.downloadAndInstall()
        }

        let transcriber = transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // What came before an error in the results still counts.
        let results = Task {
            var parts: [String] = []
            do {
                for try await result in transcriber.results where result.isFinal {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { parts.append(text) }
                }
            } catch {}
            return parts
        }
        let audioFile = try AVAudioFile(forReading: url)
        if let lastTime = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: lastTime)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return await results.value.joined(separator: " ")
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
                          attributeOptions: [.audioTimeRange])
    }
}
