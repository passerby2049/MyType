// Abstract:
// OpenRouter (OpenAI-compatible) streaming implementation.

import Foundation

extension AIProvider {
    static func streamOpenRouter(prompt: String, model: String, temperature: Double?) -> AsyncThrowingStream<String, Error> {
        streaming { yield in
            var body: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": prompt]],
                "stream": true
            ]
            if let temperature { body["temperature"] = temperature }
            let request = eventStreamRequest(openRouterBase.appendingPathComponent("chat/completions"),
                                             headers: ["Authorization": "Bearer \(openRouterKey)"], body: body)
            guard let lines = try await openEventStream(request, domain: "OpenRouter") else { return }
            for try await line in lines {
                guard line.hasPrefix("data: ") else {
                    if line.contains("\"error\""), let message = errorMessage(from: line) {
                        throw streamError("OpenRouter", code: 400, message)
                    }
                    continue
                }
                if line.dropFirst(6) == "[DONE]" { break }
                guard let json = dataJSON(line) else { continue }
                if let message = (json["error"] as? [String: Any])?["message"] as? String {
                    throw streamError("OpenRouter", code: 400, message)
                }
                guard let choice = (json["choices"] as? [[String: Any]])?.first,
                      let delta = choice["delta"] as? [String: Any]
                else { continue }
                if let content = delta["content"] as? String, !content.isEmpty { yield(content) }
                if let finish = choice["finish_reason"] as? String, !finish.isEmpty { break }
            }
        }
    }
}
