import Foundation
import PocketCastsUtils

/// Asks a model on OpenRouter whether an episode is a repeat, with the key and model from Ad Zapping's settings
struct RepeatEpisodeOpenRouter: Sendable {
    /// These are the names that `AdSkippingManager` saves them under. This branch doesn't have Ad Zapping, so it can't ask it.
    static let apiKeyKeychainKey = "AdSkippingOpenRouterApiKey"
    static let modelDefaultsKey = "AdSkippingOpenRouterModel"
    private static let defaultModel = "anthropic/claude-sonnet-5.5"

    private static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    let apiKey: String
    let model: String
    var session: URLSession = .shared

    /// nil without a key
    static var current: RepeatEpisodeOpenRouter? {
        guard let apiKey = (try? KeychainHelper.string(for: apiKeyKeychainKey))?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else { return nil }

        let model = UserDefaults.standard.string(forKey: modelDefaultsKey) ?? ""
        return RepeatEpisodeOpenRouter(apiKey: apiKey, model: model.isEmpty ? defaultModel : model)
    }

    func answer(instructions: String, prompt: String) async throws -> RepeatEpisodeModels.Answer {
        let (data, response) = try await session.data(for: request(instructions: instructions, prompt: prompt))
        return try Self.answer(from: data, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func request(instructions: String, prompt: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        // OpenRouter shows the title in its activity list, but it tells apps apart by the address, which doesn't have to exist
        request.setValue("https://pocket-casts-replay-check.example.com", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Pocket Casts Replay Check", forHTTPHeaderField: "X-OpenRouter-Title")
        request.setValue("hidden", forHTTPHeaderField: "X-OpenRouter-App-Visibility")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.body(model: model, instructions: instructions, prompt: prompt))
        return request
    }

    static func body(model: String, instructions: String, prompt: String) -> [String: Any] {
        [
            "model": model,
            "max_tokens": 16000,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": prompt]
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "repeat_check",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "properties": [
                            "is_repeat": ["type": "boolean"],
                            "quote": ["type": "string"]
                        ],
                        "required": ["is_repeat", "quote"],
                        "additionalProperties": false
                    ]
                ]
            ],
            // Only route to providers that honour the schema
            "provider": ["require_parameters": true]
        ]
    }

    static func answer(from data: Data, statusCode: Int) throws -> RepeatEpisodeModels.Answer {
        let response = try? JSONDecoder().decode(Response.self, from: data)

        // OpenRouter can return 200 with an error from the upstream provider
        if response?.error != nil || !(200 ..< 300).contains(statusCode) {
            let code = (200 ..< 300).contains(statusCode) ? response?.error?.code : statusCode
            // A missing or unpaid key, a timeout, rate limiting and server problems can clear up
            let canTryLater = code.map { [401, 402, 408, 429].contains($0) || $0 >= 500 } ?? true
            throw RepeatEpisodeModels.Failure(message: "OpenRouter error \(code ?? 0): \(response?.error?.message ?? "")", canTryLater: canTryLater)
        }

        guard let content = response?.choices?.first?.message.content,
              let answer = try? JSONDecoder().decode(RepeatEpisodeModels.Answer.self, from: Data(content.utf8)) else {
            throw RepeatEpisodeModels.Failure(message: "OpenRouter's answer can't be read", canTryLater: false)
        }
        return answer
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }

            let message: Message
        }

        struct ResponseError: Decodable {
            let message: String?
            let code: Int?
        }

        let choices: [Choice]?
        let error: ResponseError?
    }
}
