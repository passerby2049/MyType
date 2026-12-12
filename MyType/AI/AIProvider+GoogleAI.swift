// Abstract:
// Google AI Studio (Gemini) streaming implementation.

import Foundation

extension AIProvider {
    static func streamGoogleAI(prompt: String, model: String, temperature: Double?) -> AsyncThrowingStream<String, Error> {
        streaming { yield in
            var keys = prefs.googleAIKeys
            guard !keys.isEmpty else {
                throw streamError("GoogleAI", code: -1, "No Google AI Studio key configured. Add one in Settings → Google AI Studio.")
            }
            // Start from the last known-good key (if any), else from
            // list order. On 429 we rotate to the next key for this
            // request only — no cooldown state.
            if let hintID = lastGoodGoogleKey.withLock({ $0 }),
               let idx = keys.firstIndex(where: { $0.id == hintID }),
               idx != 0 {
                keys.swapAt(0, idx)
            }
            guard let url = URL(string: "\(googleAIBase.absoluteString)/models/\(model):streamGenerateContent?alt=sse") else {
                throw streamError("GoogleAI", code: -1, "Invalid URL for model \(model)")
            }
            var body: [String: Any] = ["contents": [["role": "user", "parts": [["text": prompt]]]]]
            if let temperature {
                body["generationConfig"] = ["temperature": max(0.0, min(2.0, temperature))]
            }

            for entry in keys {
                let request = eventStreamRequest(url, headers: ["x-goog-api-key": entry.key], body: body)
                // 429: rotate without reading the body — we're not going
                // to surface the error if another key works.
                guard let lines = try await openEventStream(request, domain: "GoogleAI", skipping: 429) else { continue }
                // HTTP 200 — this key is working. Remember it so
                // subsequent requests skip re-probing dead keys.
                lastGoodGoogleKey.withLock { $0 = entry.id }
                for try await line in lines {
                    guard line.hasPrefix("data: "), let json = dataJSON(line) else { continue }
                    if let message = (json["error"] as? [String: Any])?["message"] as? String {
                        // Mid-stream error — can't cleanly restart a
                        // partially-yielded stream on another key,
                        // so surface it to the caller.
                        throw streamError("GoogleAI", code: 400, message)
                    }
                    guard let candidates = json["candidates"] as? [[String: Any]],
                          let content = candidates.first?["content"] as? [String: Any],
                          let parts = content["parts"] as? [[String: Any]]
                    else { continue }
                    for part in parts {
                        if let text = part["text"] as? String, !text.isEmpty { yield(text) }
                    }
                }
                return
            }
            throw streamError("GoogleAI", code: 429,
                              "All \(keys.count) Google AI Studio key(s) returned 429. "
                              + "Add more keys in Settings → Google AI Studio, or switch to a different provider.")
        }
    }
}
