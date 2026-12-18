import AIConnect
import SwiftUI

/// The user's own AI account, which writes what the app says about each place.
@MainActor
final class Assistant: ObservableObject {
  @Published var signInError: LocalizedStringResource?

  /// The client of the account the user signed in with, or last chose.
  @Published private(set) var client: AIConnect
  let approvals: ToolApprovals

  init() {
    let approvals = ToolApprovals()
    self.approvals = approvals
    // The stored credential says which account the user signed in with last time.
    let stored = KeychainStore().load()?.account
    let account = stored == "tensorpass" ? Config.tensorPass ?? Config.openRouter : Config.openRouter
    client = Self.client(for: account, approvals: approvals)
  }

  private static func client(for account: Account, approvals: ToolApprovals) -> AIConnect {
    AIConnect(account: account, redirect: Config.redirect, mcp: Config.mcp,
              approve: { tool, arguments in await approvals.ask(tool: tool, arguments: arguments) })
  }

  /// The account's name, such as "OpenRouter" or "TensorPass · smart".
  var accountLine: String {
    client.account.id == "tensorpass"
      ? String(localized: .accountTensorPass(model: client.account.model))
      : client.account.name
  }

  // MARK: Sign in

  func signIn(with account: Account) {
    signInError = nil
    if client.account.id != account.id { client = Self.client(for: account, approvals: approvals) }
    let client = client
    Task {
      // The phone's window, not the CarPlay one.
      guard let window = UIApplication.shared.connectedScenes
        .filter({ $0.session.role == .windowApplication })
        .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
      do {
        try await client.signIn(from: window)
      } catch AIConnectError.signInCancelled {
        // The user closed the sheet: nothing to say.
      } catch {
        signInError = describe(error)
      }
    }
  }

  func signOut() {
    approvals.answer(false)
    client.signOut()
  }

  // MARK: Asking

  /// Streams the answer to a single question, without a conversation around it.
  /// Cancelling the task that reads it cancels the request to the provider and its billing.
  func ask(_ question: String, system: String = Config.systemPrompt) -> AsyncThrowingStream<ChatEvent, Error> {
    client.ask([.system(system), .user(question)])
  }

  /// The whole answer to a single question, once the model has finished writing it.
  func answer(_ question: String, system: String) async throws -> String {
    var text = ""
    for try await event in ask(question, system: system) {
      if case .text(let piece) = event { text += piece }
    }
    return text
  }

  func describe(_ error: Error) -> LocalizedStringResource {
    switch error {
    case AIConnectError.notSignedIn:
      return .errorNotSignedIn
    case AIConnectError.signInRefused(let reason):
      return .errorSignInRefused(reason: reason)
    case AIConnectError.provider(let status, _) where status == 401:
      return .errorSignInEnded
    case AIConnectError.provider(let status, _) where status == 402 && client.account.id == "tensorpass":
      return .errorTensorPassNoPlan
    case AIConnectError.provider(let status, _) where status == 402:
      return .errorNoCredits
    case AIConnectError.provider(let status, _) where status == 429:
      return .errorOverLimit
    case AIConnectError.provider(let status, let message):
      return .errorProvider(status: status, message: message)
    case AIConnectError.tool(let message):
      return .errorTool(message: message)
    default:
      // The system already localized it.
      return .errorOther(message: error.localizedDescription)
    }
  }
}
