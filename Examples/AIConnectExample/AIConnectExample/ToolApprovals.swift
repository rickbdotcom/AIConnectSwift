import AIConnect
import Foundation

/// Asks the user before the model runs a tool that is not read-only, such as placing an order.
/// The package awaits `ask`, and the alert in ChatView answers it.
@MainActor
final class ToolApprovals: ObservableObject {
  struct Request: Identifiable {
    let id = UUID()
    let tool: String
    let arguments: String
  }

  @Published var pending: Request?
  private var continuation: CheckedContinuation<Bool, Never>?

  func ask(tool: String, arguments: JSON) async -> Bool {
    // Only one question at a time: an earlier one still open is refused.
    continuation?.resume(returning: false)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let text = (try? encoder.encode(arguments)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      pending = Request(tool: tool, arguments: text)
    }
  }

  func answer(_ allowed: Bool) {
    pending = nil
    continuation?.resume(returning: allowed)
    continuation = nil
  }
}
