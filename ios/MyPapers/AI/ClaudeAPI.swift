import Foundation

/** Claude directly, with the user's own Anthropic key: the Messages API, answering to the same calls as the Responses API. */
extension OpenAIClient {
    private static let claudeFallback = "server-side-fallback-2026-07-01"

    /** Streamed: an answer may take minutes, and a silent connection that long would be dropped. */
    func claude(_ config: AIConfig, prompt: String, parts: [AIPart], schema: String, effort: String?) async throws -> String {
        let body = OpenAIClient.claudeBody(model: config.model, prompt: prompt, parts: parts, schema: schema, effort: effort)
        var r = URLRequest(url: URL(string: config.endpoint + "/messages")!)
        r.httpMethod = "POST"
        r.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if body["fallbacks"] != nil { r.setValue(OpenAIClient.claudeFallback, forHTTPHeaderField: "anthropic-beta") }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await session.bytes(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            var data = Data()
            for try await b in bytes { data.append(b) }
            throw OpenAIClient.error(code, data, config)
        }
        // The text, in one piece per model that wrote it (another may take over a declined request).
        var pieces = [""]
        var stop: String?
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let event = try? OpenAIClient.object(Data(line.dropFirst(5).utf8)) else { continue }
            switch event["type"] as? String {
            case "content_block_start" where (event["content_block"] as? [String: Any])?["type"] as? String == "fallback":
                pieces.append("")
            case "content_block_delta":
                if let text = (event["delta"] as? [String: Any])?["text"] as? String { pieces[pieces.count - 1] += text }
            case "message_delta":
                stop = (event["delta"] as? [String: Any])?["stop_reason"] as? String ?? stop
            case "error":
                let e = event["error"] as? [String: Any]
                let busy = ["overloaded_error", "api_error", "rate_limit_error", "timeout_error"].contains(e?["type"] as? String ?? "")
                throw AIError.message("Claude: \(e?["message"] as? String ?? "the answer broke off")", retryable: busy)
            default: break
            }
        }
        switch stop {
        case "end_turn": break
        case "refusal": throw AIError.message("Claude declined to answer this")
        case "max_tokens": throw AIError.message("The answer is too long for Claude to finish")
        default: throw AIError.message("Claude's answer broke off", retryable: true)
        }
        // The model that took over either went on with the text or started it again.
        let whole = pieces.joined(), last = pieces[pieces.count - 1]
        return (try? OpenAIClient.object(Data(whole.utf8))) != nil ? whole : last
    }

    static func claudeBody(model: String, prompt: String, parts: [AIPart], schema: String, effort: String?) -> [String: Any] {
        let schemaObject = (try? JSONSerialization.jsonObject(with: Data(schema.utf8))) ?? [:]
        var output: [String: Any] = ["format": ["type": "json_schema", "schema": schemaObject]]
        if let effort { output["effort"] = effort }
        // Claude reads best with the pictures first and the request after them.
        let content = parts.compactMap(claudePart) + [["type": "text", "text": prompt]]
        var body: [String: Any] = ["model": model, "max_tokens": 64000, "stream": true, "output_config": output,
                                   "messages": [["role": "user", "content": content] as [String: Any]]]
        // These may decline a harmless request by mistake: another Claude model answers it then.
        if ["claude-opus-5", "claude-fable-5", "claude-sonnet-5-5"].contains(where: model.hasPrefix) { body["fallbacks"] = "default" }
        return body
    }

    private static func claudePart(_ p: AIPart) -> [String: Any]? {
        func source(_ url: String?) -> [String: Any]? {
            // "data:image/jpeg;base64,…"
            guard let url, let comma = url.firstIndex(of: ","), let type = url.dropFirst(5).split(separator: ";").first else { return nil }
            return ["type": "base64", "media_type": String(type), "data": String(url[url.index(after: comma)...])]
        }
        switch p["type"] {
        case "input_image": return source(p["image_url"]).map { ["type": "image", "source": $0] }
        case "input_file": return source(p["file_data"]).map { ["type": "document", "source": $0] }
        default: return p["text"].map { ["type": "text", "text": $0] }
        }
    }
}
