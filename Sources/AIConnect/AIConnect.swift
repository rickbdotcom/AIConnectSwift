import AuthenticationServices
import Foundation

/// A message of the conversation, in the OpenAI chat format OpenRouter and the TensorPass gateway both take.
public struct ChatMessage: Codable, Sendable {
  public var role: String
  public var content: String?
  public var tool_calls: [ToolCall]?
  public var tool_call_id: String?

  public init(role: String, content: String?, tool_calls: [ToolCall]? = nil, tool_call_id: String? = nil) {
    self.role = role
    self.content = content
    self.tool_calls = tool_calls
    self.tool_call_id = tool_call_id
  }

  public static func system(_ text: String) -> ChatMessage { .init(role: "system", content: text) }
  public static func user(_ text: String) -> ChatMessage { .init(role: "user", content: text) }
}

public struct ToolCall: Codable, Sendable {
  public struct Function: Codable, Sendable { public var name: String; public var arguments: String }
  public var id: String
  public var type = "function"
  public var function: Function
}

/// What `ask` streams to the UI.
public enum ChatEvent: Sendable {
  case text(String)
  case toolStarted(String)
  case toolRefused(String)
  case done
}

/// Asked before a tool that is not read-only runs. Return false to refuse it.
public typealias ToolApproval = @Sendable (_ tool: String, _ arguments: JSON) async -> Bool

@MainActor
public final class AIConnect: ObservableObject {
  @Published public private(set) var isSignedIn: Bool

  /// The account this client signs in with and answers on.
  public let account: Account
  private let store: CredentialStore
  private let renewer: TokenRenewer
  private let callback: ASWebAuthenticationSession.Callback
  private let redirect: URL
  private let mcp: MCPClient?
  private let approve: ToolApproval
  private var tools: [MCPTool]?
  private let maxRounds = 8

  /// - Parameters:
  ///   - redirect: an https address of your app's associated domain, such as https://yourapp.example/aiconnect/callback
  ///   - mcp: your MCP server, whose tools the model may call
  ///   - store: where the credential is kept; the Keychain by default
  public init(account: Account, redirect: URL, mcp: URL? = nil, store: CredentialStore = KeychainStore(),
              approve: @escaping ToolApproval = { _, _ in false }) {
    self.account = account
    self.store = store
    self.renewer = TokenRenewer(account: account, redirect: redirect, store: store)
    self.isSignedIn = store.load() != nil
    self.redirect = redirect
    self.callback = .https(host: redirect.host() ?? "", path: redirect.path())
    self.mcp = mcp.map(MCPClient.init(url:))
    self.approve = approve
  }

  // MARK: Sign in

  public func signIn(from anchor: ASPresentationAnchor) async throws {
    let pkce = PKCE()
    let returned = try await WebSignIn(anchor: anchor).run(account.authorizeURL(redirect: redirect, pkce: pkce),
                                                           callback: callback)
    let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
    // OpenRouter leaves the state out of a refusal, so a missing code is a refusal before the state check.
    guard let code = item("code") else { throw AIConnectError.signInRefused(item("error") ?? "no code") }
    guard item("state") == nil || item("state") == pkce.state else { throw AIConnectError.signInRefused("state") }
    try store.save(try await account.exchange(code: code, pkce: pkce, redirect: redirect))
    isSignedIn = true
  }

  public func signOut() {
    store.delete()
    isSignedIn = false
  }

  // MARK: Chat

  /// Streams the answer to `messages`, running your MCP tools when the model calls them.
  public func ask(_ messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await self.run(messages) { continuation.yield($0) }
          continuation.yield(.done)
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }   // Stop cancels the provider's stream too
    }
  }

  private func run(_ start: [ChatMessage], emit: (ChatEvent) -> Void) async throws {
    let tools = try await loadTools()
    var messages = start

    for _ in 0..<maxRounds {
      let turn = try await streamTurn(messages, tools: tools, emit: emit)
      messages.append(ChatMessage(role: "assistant", content: turn.text.isEmpty ? nil : turn.text,
                                  tool_calls: turn.calls.isEmpty ? nil : turn.calls))
      if turn.calls.isEmpty { return }

      for call in turn.calls {
        let output = try await runTool(call, tools: tools, emit: emit)
        messages.append(ChatMessage(role: "tool", content: output, tool_call_id: call.id))
      }
    }
  }

  private func loadTools() async throws -> [MCPTool] {
    if let tools { return tools }
    guard let mcp else { return [] }
    try await mcp.connect()
    let listed = try await mcp.listTools()
    tools = listed
    return listed
  }

  private func runTool(_ call: ToolCall, tools: [MCPTool], emit: (ChatEvent) -> Void) async throws -> String {
    guard let mcp, let tool = tools.first(where: { $0.name == call.function.name }) else {
      return "No tool named \(call.function.name)."
    }
    let arguments = (try? JSONDecoder().decode(JSON.self, from: Data(call.function.arguments.utf8))) ?? .object([:])
    if !tool.readOnly, await !approve(tool.name, arguments) {
      emit(.toolRefused(tool.name))
      return "The user refused this action."
    }
    emit(.toolStarted(tool.name))
    return try await mcp.callTool(tool.name, arguments: arguments)
  }

  // MARK: One streamed request

  private func post(_ body: Data, bearer: String) async throws -> (URLSession.AsyncBytes, Int) {
    var request = URLRequest(url: account.chatURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    if let origin = account.origin(redirect: redirect) { request.setValue(origin, forHTTPHeaderField: "Origin") }
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    let (bytes, response) = try await URLSession.shared.bytes(for: request)
    return (bytes, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  private struct Turn { var text = ""; var calls: [ToolCall] = [] }

  private struct Chunk: Decodable {
    struct Choice: Decodable { let delta: Delta?; let finish_reason: String? }
    struct Delta: Decodable { let content: String?; let tool_calls: [CallDelta]? }
    struct CallDelta: Decodable {
      struct Function: Decodable { let name: String?; let arguments: String? }
      let index: Int; let id: String?; let function: Function?
    }
    struct Failure: Decodable { let message: String? }
    let choices: [Choice]?
    let error: Failure?
  }

  private func streamTurn(_ messages: [ChatMessage], tools: [MCPTool],
                          emit: (ChatEvent) -> Void) async throws -> Turn {
    var body: [String: JSON] = [
      "model": .string(account.model),
      "stream": .bool(true),
      "messages": try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(messages)),
    ]
    if !tools.isEmpty {
      body["tools"] = .array(tools.map { tool in
        .object(["type": .string("function"), "function": .object([
          "name": .string(tool.name), "description": .string(tool.description), "parameters": tool.inputSchema,
        ])])
      })
    }
    let json = try JSONEncoder().encode(JSON.object(body))

    // The token is renewed before the call when it is close to its end, and once more after a 401, as in the
    // web SDK. An OpenRouter key has nothing to renew: a 401 means the user deleted it.
    guard let credential = try await renewer.current() else {
      signOut()
      throw AIConnectError.notSignedIn
    }
    var (bytes, status) = try await post(json, bearer: credential.bearer)
    if status == 401, let renewed = try await renewer.renew(stale: credential.bearer),
       renewed.bearer != credential.bearer {
      (bytes, status) = try await post(json, bearer: renewed.bearer)
    }
    guard status == 200 else {
      if status == 401 { signOut() }   // the key was deleted or the sign in ended: sign in again
      var text = ""
      for try await line in bytes.lines { text += line }
      throw AIConnectError.provider(status: status, message: String(text.prefix(300)))
    }

    var turn = Turn()
    var partial: [Int: (id: String, name: String, arguments: String)] = [:]
    for try await line in bytes.lines {
      guard line.hasPrefix("data:") else { continue }
      let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { break }
      let chunk = try JSONDecoder().decode(Chunk.self, from: Data(payload.utf8))
      if let failure = chunk.error {
        throw AIConnectError.provider(status: 200, message: failure.message ?? "stream failed")
      }
      for choice in chunk.choices ?? [] {
        if let text = choice.delta?.content, !text.isEmpty {
          turn.text += text
          emit(.text(text))
        }
        // A tool call arrives in pieces: the id and name first, then the arguments a few characters at a time.
        for piece in choice.delta?.tool_calls ?? [] {
          var call = partial[piece.index] ?? (id: "", name: "", arguments: "")
          if let id = piece.id { call.id = id }
          if let name = piece.function?.name { call.name += name }
          if let arguments = piece.function?.arguments { call.arguments += arguments }
          partial[piece.index] = call
        }
      }
    }
    turn.calls = partial.sorted { $0.key < $1.key }.map {
      ToolCall(id: $0.value.id, function: .init(name: $0.value.name, arguments: $0.value.arguments))
    }
    return turn
  }
}
