import Foundation

/// Models over HTTP with an API key. Replies are streamed: an hour-long
/// transcript comes back as tens of thousands of tokens, longer than a plain
/// request may stay open.
enum HTTPModel {
    static let timeout: TimeInterval = 15 * 60

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5 * 60  // between chunks
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config)
    }

    /// POST `body` and call `onEvent` with the JSON of every `data:` line
    /// of the server-sent events.
    static func stream(
        _ request: URLRequest, body: [String: Any], onEvent: ([String: Any]) throws -> Void
    ) async throws {
        var request = request
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session().bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var text = ""
            for try await line in bytes.lines {
                text += line
                if text.count > 600 { break }
            }
            throw LLMError.failed("\(request.url?.host ?? "API") returned \(status): \(errorMessage(text))")
        }
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            try onEvent(json)
        }
    }

    /// The provider's key from the Keychain, read right before a request.
    static func key(_ name: String?) throws -> String? {
        guard let name else { return nil }
        guard let key = Keychain.apiKey(for: name) else {
            throw LLMError.notInstalled("API key for \(name) (debrief config provider key \(name))")
        }
        return key
    }

    /// The `message` inside a JSON error body, or the body itself.
    static func errorMessage(_ body: String) -> String {
        if let data = body.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = json["error"] as? [String: Any], let message = error["message"] as? String
        {
            return message
        }
        return String(body.prefix(300))
    }
}

/// The Anthropic Messages API.
struct AnthropicAPI: LLMBackend {
    let baseURL: URL
    /// Keychain name of the key (the provider id).
    let keyName: String?
    let model: String
    let effort: String?

    static let version = "2026-10-21"
    static let maxTokens = 64_000
    /// Models that accept server-side fallbacks: when a safety classifier
    /// declines the request, the API reruns it on another model instead of
    /// returning nothing.
    static let fallbackModels = ["claude-fable-5-1", "claude-fable-5-2", "claude-opus-5", "claude-sonnet-5-5"]

    func complete(system: String, prompt: String) async throws -> String {
        var request = URLRequest(url: baseURL.appendingPathComponent("messages"))
        request.setValue(try HTTPModel.key(keyName) ?? "", forHTTPHeaderField: "x-api-key")
        request.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        let body = Self.body(model: model, effort: effort, system: system, prompt: prompt)
        if body["fallbacks"] != nil {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        var text = ""
        var stop: String?
        try await HTTPModel.stream(request, body: body) { event in
            switch event["type"] as? String {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta" {
                    text += delta["text"] as? String ?? ""
                }
            case "message_delta":
                stop = (event["delta"] as? [String: Any])?["stop_reason"] as? String ?? stop
            case "error":
                let message = (event["error"] as? [String: Any])?["message"] as? String ?? "stream error"
                throw LLMError.failed("Anthropic API: \(message)")
            default:
                break
            }
        }
        if stop == "refusal" { throw LLMError.failed("Anthropic API declined the request") }
        if stop == "max_tokens" { throw LLMError.failed("the answer was cut off at \(Self.maxTokens) tokens") }
        return text
    }

    static func body(model: String, effort: String?, system: String, prompt: String) -> [String: Any] {
        var body: [String: Any] = [
            "model": model, "max_tokens": maxTokens, "stream": true, "system": system,
            "messages": [["role": "user", "content": prompt]],
        ]
        if let effort { body["output_config"] = ["effort": effort] }
        if fallbackModels.contains(where: { model.hasPrefix($0) }) { body["fallbacks"] = "default" }
        return body
    }
}

/// Any API that speaks OpenAI's chat completions protocol: OpenAI itself,
/// OpenRouter, DeepSeek, Mistral, Groq, and local servers such as Ollama.
struct OpenAICompatibleAPI: LLMBackend {
    let baseURL: URL
    /// Keychain name of the key; nil for servers that need none.
    let keyName: String?
    let model: String
    let effort: String?

    func complete(system: String, prompt: String) async throws -> String {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        if let key = try HTTPModel.key(keyName) { request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        var text = ""
        var finish: String?
        try await HTTPModel.stream(request, body: Self.body(model: model, effort: effort, system: system, prompt: prompt, baseURL: baseURL)) {
            event in
            if let error = event["error"] as? [String: Any] {
                throw LLMError.failed("\(baseURL.host ?? "API"): \(error["message"] as? String ?? "stream error")")
            }
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { return }
            text += (choice["delta"] as? [String: Any])?["content"] as? String ?? ""
            finish = choice["finish_reason"] as? String ?? finish
        }
        if finish == "length" { throw LLMError.failed("the answer was cut off by the model's length limit") }
        return text
    }

    static func body(model: String, effort: String?, system: String, prompt: String, baseURL: URL) -> [String: Any] {
        var body: [String: Any] = [
            "model": model, "stream": true,
            "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
        ]
        if let effort {
            // OpenRouter's own field; it translates it for each model.
            if baseURL.host?.hasSuffix("openrouter.ai") == true {
                body["reasoning"] = ["effort": effort]
            } else {
                body["reasoning_effort"] = effort
            }
        }
        return body
    }
}
