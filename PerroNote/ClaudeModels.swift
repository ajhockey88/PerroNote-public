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

/// What PerroNote knows about each Claude model: where it goes in the list, what it is good at, and its
/// list price. Models Anthropic adds later still appear (after these), just without a description.
enum ClaudeModelGuide {
    struct Info {
        /// Lower comes first in the model list: the best and newest models at the top.
        var rank: Int
        var summary: String
        /// Dollars per million input and output tokens.
        var price: (input: Double, output: Double)
    }

    static func info(for id: String) -> Info? {
        switch id {
        case "claude-fable-5-2":
            return Info(rank: 0, summary: "Anthropic's most capable model. Best for the hardest work: long, messy meetings and detailed call reviews. Slower, and the most expensive.", price: (8, 40))
        case "claude-opus-5-5":
            return Info(rank: 1, summary: "Top quality for everyday use. Very thorough notes, action items and call reviews. Pick it when getting every detail right matters more than cost.", price: (4, 20))
        case "claude-sonnet-5-5":
            return Info(rank: 2, summary: "The default. Fast and smart, with the best balance of quality and price for meeting notes, call reviews and questions.", price: (2, 10))
        case "claude-haiku-5-5":
            return Info(rank: 3, summary: "The fastest and cheapest. Good for short meetings and quick questions, but it can miss nuance in long or complicated ones.", price: (0.10, 0.50))
        case "claude-fable-5-1":
            return Info(rank: 10, summary: "The previous Fable. Fable 5.2 is better and costs less.", price: (10, 50))
        case "claude-fable-5":
            return Info(rank: 11, summary: "An earlier Fable. Fable 5.2 is better and costs less.", price: (10, 50))
        case "claude-opus-5":
            return Info(rank: 12, summary: "The previous Opus. Opus 5.5 is better and costs less.", price: (5, 25))
        case "claude-sonnet-5":
            return Info(rank: 13, summary: "The previous Sonnet. Sonnet 5.5 costs the same and is better.", price: (2, 10))
        case "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6":
            return Info(rank: 14, summary: "An older Opus. Opus 5.5 is better and costs less.", price: (5, 25))
        case "claude-sonnet-4-6":
            return Info(rank: 15, summary: "An older Sonnet. Sonnet 5.5 is better and costs less.", price: (3, 15))
        case "claude-haiku-4-5":
            return Info(rank: 16, summary: "An older Haiku. Haiku 5.5 is better and costs much less.", price: (1, 5))
        default:
            return nil
        }
    }

    /// "claude-sonnet-5-5" reads as "Sonnet 5.5", or the name Anthropic gave it when the list was refreshed.
    static func shortName(_ id: String) -> String {
        if let known = ClaudeModels.cached.first(where: { $0.id == id }) { return known.displayName }
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init)
        guard let family = parts.first else { return id }
        return ([family.capitalized] + [parts.dropFirst().joined(separator: ".")]).joined(separator: " ")
    }

    /// Known models by rank, then everything else in the order Anthropic lists it (newest first).
    static func sorted(_ models: [ClaudeModels.Model]) -> [ClaudeModels.Model] {
        models.enumerated().sorted { a, b in
            let ra = info(for: a.element.id)?.rank ?? 100, rb = info(for: b.element.id)?.rank ?? 100
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    static func priceText(_ price: (input: Double, output: Double)) -> String {
        func d(_ v: Double) -> String { v.formatted(.currency(code: "USD").precision(.fractionLength(v < 1 ? 2 : 0))) }
        return "\(d(price.input)) in, \(d(price.output)) out per million tokens"
    }
}
