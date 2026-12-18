import AIConnect
import Foundation

/// Change these before you run the app. See Examples/AIConnectExample/README.md.
enum Config {
  /// An https address on a domain you own, listed under Associated Domains as `webcredentials:<host>`.
  /// The sign in comes back to this address.
  static let redirect = URL(string: "https://rickb.com/aiconnect/callback")!

  /// Your MCP server, whose tools the model may call. Leave nil for a chat without tools.
  static let mcp: URL? = nil

  /// Answers on the user's own OpenRouter credits.
  static let openRouter: Account = .openRouter()

  /// Your site key for rickb.com, from https://plan.tensorpass.app/sites, such as "tpk_3f9a8c1e7b2d4a6f".
  /// Leave nil and the TensorPass button stays off.
  static let tensorPassSiteKey = "INSERT_KEY_HERE"

  /// The TensorPass plan level the answers use: "quick", "smart" or "expert".
  static let tensorPassLevel = "smart"

  static var tensorPass: Account? {
    .tensorPass(siteKey: tensorPassSiteKey, level: tensorPassLevel)
  }

  static let systemPrompt = """
    You are a friendly local guide in a map app. Your answers are read aloud, often to someone driving, \
    so write plain spoken sentences: no markdown, lists, emoji or links.
    """

  /// For finding places: the app reads the answer as JSON, so it must be nothing else.
  static let placesPrompt = """
    You are a knowledgeable local guide who suggests places worth a visit or a detour: landmarks, historic \
    sites, museums, nature, viewpoints and local favorites, not chain stores, gas stations or ordinary shops. \
    Only suggest places you are confident exist. Answer with JSON only: no prose, no code fences.
    """

  static var isConfigured: Bool { redirect.host() != "yourapp.example" && redirect.host() != nil }
}
