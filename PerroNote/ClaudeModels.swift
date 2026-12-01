import Foundation

/// The Claude models the saved Anthropic API key can use, from api.anthropic.com/v1/models.
/// The list is kept on the phone so Settings can show it without asking every time.
enum ClaudeModels {
    struct Model: Codable, Hashable, Identifiable {
        var id: String
        var displayName: String
    }

    private static let cacheKey = "claude-models"

    static var cached: [Model] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let models = try? JSONDecoder().decode([Model].self, from: data) else { return [] }
        return models
    }

    /// Asks Anthropic for every model the key can use (newest first) and saves the list.
    static func refresh(apiKey: String) async throws -> [Model] {
        struct Page: Decodable {
            struct Entry: Decodable { var id: String; var display_name: String? }
            var data: [Entry]
            var has_more: Bool?
            var last_id: String?
        }
        var models: [Model] = []
        var after: String?
        repeat {
            var components = URLComponents(string: "https://api.anthropic.com/v1/models")!
            components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
            if let after { components.queryItems?.append(URLQueryItem(name: "after_id", value: after)) }
            var request = URLRequest(url: components.url!)
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if status == 401 { throw RefreshError.badKey }
                throw RefreshError.server(status)
            }
            let page = try JSONDecoder().decode(Page.self, from: data)
            models += page.data.map { Model(id: $0.id, displayName: $0.display_name ?? $0.id) }
            after = page.has_more == true ? page.last_id : nil
        } while after != nil

        if let data = try? JSONEncoder().encode(models) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        return models
    }

    enum RefreshError: LocalizedError {
        case badKey
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .badKey: return "Anthropic did not accept the API key."
            case .server(let code): return "Anthropic answered with error \(code). Try again later."
            }
        }
    }
}
