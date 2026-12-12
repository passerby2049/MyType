// Abstract:
// What the history, the menu and the statistics share about a record: its
// tags and timings, day labels, the actions on it, app icons, the recording's
// waveform, and display names for models and polish levels.

import AppKit
import AVFoundation
import SwiftUI

extension VoiceInputRecord {
    /// Sent (found in Claude Code / Otto) after the user changed it.
    var wasEditedBeforeSending: Bool {
        guard sentLookup == .found, let sentText else { return false }
        return sentText.trimmingCharacters(in: .whitespacesAndNewlines)
            != text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What it came out as: the polished text, or what was heard when there is none.
    var shownText: String { text.isEmpty ? rawTranscript : text }

    /// Seconds typing it would have taken at the user's speed (settings ·
    /// 通用), less the time spent saying it.
    var savedSeconds: TimeInterval {
        Double(text.count) / TypingSpeed.charsPerMinute(for: LanguageKey(locale: language).raw) * 60 - duration
    }

    /// Polish didn't come back in time and the raw text was typed.
    var polishTimedOut: Bool { errorCode == "polishTimeout" }

    var hasProblem: Bool {
        polishTimedOut || insertStatus == .failed || insertStatus == .copiedFallback
    }

    /// Stop → typed, from the parts we measured.
    var totalLatency: TimeInterval? {
        guard let stt = transcriptionTime else { return nil }
        return stt + (polishTimedOut ? 0 : (llmPolishTime ?? 0)) + (insertTime ?? 0)
    }

    /// Short tags for a list row, most telling first.
    var tags: [(String, Tag.Tint)] {
        var tags: [(String, Tag.Tint)] = []
        if let app = targetApp { tags.append((app, .neutral)) }
        if insertStatus == .failed { tags.append(("没键入", .red)) }
        else if insertStatus == .copiedFallback { tags.append(("只复制了", .accent)) }
        if polishTimedOut { tags.append(("润色没回来", .red)) }
        if wasEditedBeforeSending { tags.append(("发出前改过", .accent)) }
        if let hits = vocabularyHitCount, hits > 0 { tags.append(("词表命中 \(hits)", .green)) }
        return tags
    }

    var languageName: String {
        switch LanguageKey(locale: language).raw {
        case "zh": "中文"
        case "en": "英文"
        case "ja": "日文"
        default: language
        }
    }
}

enum DayLabel {
    /// "10月12日".
    static func monthDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    static func title(for day: Date) -> String {
        let cal = Calendar.current
        let date = monthDay(day)
        if cal.isDateInToday(day) { return "今天 · \(date)" }
        if cal.isDateInYesterday(day) { return "昨天 · \(date)" }
        let weekday = day.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "zh_CN")))
        return "\(date) \(weekday)"
    }

    /// "今天 11:42" / "昨天 23:05" / "10月9日 14:02".
    static func moment(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今天 \(time)" }
        if cal.isDateInYesterday(date) { return "昨天 \(time)" }
        return monthDay(date) + " " + time
    }
}

/// Things done to a record from the history, the menu and the overlay.
@MainActor
enum RecordActions {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Type it again into the app it went to (if running), else into
    /// whatever is frontmost once our window is out of the way.
    static func retype(_ record: VoiceInputRecord) {
        let app = record.targetApp.flatMap { name in
            NSWorkspace.shared.runningApplications.first { $0.localizedName == name }
        }
        Task { @MainActor in
            _ = await TextInjector.inject(record.text, targetPID: app?.processIdentifier, targetName: app?.localizedName)
        }
    }

    /// Polish the raw transcript again with today's settings.
    static func repolish(_ record: VoiceInputRecord) async throws {
        let started = Date()
        let input = DictationOptimizer.optimize(record.rawTranscript)
        let polished = try await LLMRewriter.rewrite(
            rawText: input,
            language: VoiceInputLanguage.current,
            model: LLMRewriter.resolvedModel,
            vocabulary: VocabularyStore.shared.enabledTerms,
            frontApp: record.targetApp
        )
        let elapsed = Date().timeIntervalSince(started)
        VoiceInputStore.shared.update(record.id) { rec in
            rec.text = polished
            rec.wasRewritten = polished != input
            rec.llmPolishTime = elapsed
            rec.errorCode = nil
        }
    }
}

/// App icons by name, looked up once.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        var url = NSWorkspace.shared.runningApplications.first { $0.localizedName == name }?.bundleURL
        if url == nil {
            for dir in ["/Applications", "/System/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent("\(name).app")
                if FileManager.default.fileExists(atPath: candidate.path) { url = candidate; break }
            }
        }
        if name == "Code", url == nil {
            url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
        }
        guard let url else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[name] = image
        return image
    }
}

enum Waveform {
    /// `count` loudness bars (0…1) for an audio file, peak per slice.
    static func bars(url: URL, count: Int) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              (try? file.read(into: buffer)) != nil,
              let data = buffer.floatChannelData?[0]
        else { return [] }
        let n = Int(buffer.frameLength)
        let slice = max(n / count, 1)
        var out: [Float] = []
        out.reserveCapacity(count)
        for b in 0..<count {
            let start = b * slice
            guard start < n else { out.append(0); continue }
            var peak: Float = 0
            var i = start
            let end = min(start + slice, n)
            while i < end { peak = max(peak, abs(data[i])); i += 4 }
            out.append(peak)
        }
        let top = max(out.max() ?? 1, 0.0001)
        return out.map { sqrt($0 / top) }
    }
}

enum AIModelNames {
    /// "cc-sonnet" → "Claude Sonnet", "cc-opus" → "Claude Opus"; others as they are.
    static func display(_ model: String) -> String {
        switch model {
        case "cc-sonnet": "Claude Sonnet"
        case "cc-opus": "Claude Opus"
        case "cc-haiku": "Claude Haiku"
        default: model
        }
    }
}

extension LLMRewriter.PolishMode {
    var chineseName: String {
        switch self {
        case .strict: "严格"
        case .light: "轻度"
        case .medium: "中度"
        }
    }
}
