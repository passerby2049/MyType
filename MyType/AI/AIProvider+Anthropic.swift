// Abstract:
// Anthropic Messages API streaming implementation.

import Foundation

extension AIProvider {
    static func streamAnthropic(prompt: String, model: String) -> AsyncThrowingStream<String, Error> {
        streaming { yield in
            var body: [String: Any] = [
                "model": model,
                "max_tokens": 16000,
                "stream": true,
                "messages": [["role": "user", "content": prompt]]
            ]
            // Polish is latency-bound: low effort, as on the Claude Code
            // path. Haiku 4.5 predates effort and rejects it.
            if !model.hasPrefix("claude-haiku-4") {
                body["output_config"] = ["effort": "low"]
            }
            let request = eventStreamRequest(anthropicMessagesURL,
                                             headers: ["x-api-key": anthropicKey, "anthropic-version": "2023-06-01"], body: body)
            guard let lines = try await openEventStream(request, domain: "Anthropic") else { return }
            var currentEvent = ""
            for try await line in lines {
                if line.hasPrefix("event: ") {
                    currentEvent = String(line.dropFirst(7))
                    if currentEvent == "message_stop" { break }
                    continue
                }
                guard line.hasPrefix("data: "), let json = dataJSON(line) else { continue }
                if let message = (json["error"] as? [String: Any])?["message"] as? String {
                    throw streamError("Anthropic", code: 400, message)
                }
                let eventType = currentEvent.isEmpty ? (json["type"] as? String ?? "") : currentEvent
                if eventType == "message_stop" { break }
                // A cut-off or declined reply must not be pasted as if
                // it were the polished text; the caller keeps the original.
                if eventType == "message_delta",
                   let stop = (json["delta"] as? [String: Any])?["stop_reason"] as? String,
                   stop == "max_tokens" || stop == "refusal" {
                    throw streamError("Anthropic", code: 0, "stop_reason \(stop)")
                }
                if eventType == "content_block_delta",
                   let text = (json["delta"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                    yield(text)
                }
            }
        }
    }
}
