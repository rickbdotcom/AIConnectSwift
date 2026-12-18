import Foundation

/// A tool your MCP server lists.
public struct MCPTool: Sendable {
  public let name: String
  public let description: String
  public let inputSchema: JSON
  /// The server's `annotations.readOnlyHint`. A tool without it may act (order, book, delete).
  public let readOnly: Bool
}

/// A minimal MCP client over Streamable HTTP: JSON-RPC in a POST, answered as JSON or as an event stream.
public actor MCPClient {
  private let url: URL
  private var sessionId: String?
  private var protocolVersion = "2025-06-18"
  private var nextId = 1

  public init(url: URL) { self.url = url }

  public func connect() async throws {
    let result = try await call("initialize", [
      "protocolVersion": .string(protocolVersion),
      "capabilities": .object([:]),
      "clientInfo": .object(["name": .string("aiconnect-swift"), "version": .string("0.1")]),
    ])
    if case .string(let version)? = result["protocolVersion"] { protocolVersion = version }
    try await notify("notifications/initialized")
  }

  public func listTools() async throws -> [MCPTool] {
    guard case .array(let tools)? = try await call("tools/list", [:])["tools"] else { return [] }
    return tools.compactMap { tool in
      guard case .string(let name)? = tool["name"] else { return nil }
      var description = ""
      if case .string(let text)? = tool["description"] { description = text }
      var readOnly = false
      if case .bool(let hint)? = tool["annotations"]?["readOnlyHint"] { readOnly = hint }
      return MCPTool(name: name, description: description,
                     inputSchema: tool["inputSchema"] ?? .object(["type": .string("object")]), readOnly: readOnly)
    }
  }

  /// Calls a tool and returns its text content for the model.
  public func callTool(_ name: String, arguments: JSON) async throws -> String {
    let result = try await call("tools/call", ["name": .string(name), "arguments": arguments])
    var texts: [String] = []
    if case .array(let content)? = result["content"] {
      for part in content { if case .string(let text)? = part["text"] { texts.append(text) } }
    }
    let text = texts.joined(separator: "\n")
    if case .bool(true)? = result["isError"] { return "Tool error: \(text)" }
    return text
  }

  // MARK: JSON-RPC

  private func call(_ method: String, _ params: [String: JSON]) async throws -> JSON {
    let id = nextId
    nextId += 1
    let message: JSON = .object([
      "jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params),
    ])
    let (bytes, response) = try await URLSession.shared.bytes(for: request(message))
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw AIConnectError.tool("\(method) answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
    }
    if let session = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionId = session }

    let isStream = http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/event-stream") == true
    var data = Data()
    for try await line in bytes.lines {
      if isStream {
        // The answer is the event whose data carries our id; progress and other messages come before it.
        guard line.hasPrefix("data:") else { continue }
        let reply = try JSONDecoder().decode(JSON.self, from: Data(line.dropFirst(5).utf8))
        if case .number(Double(id))? = reply["id"] { return try resultOf(reply, method) }
      } else {
        data.append(contentsOf: Data((line + "\n").utf8))
      }
    }
    return try resultOf(JSONDecoder().decode(JSON.self, from: data), method)
  }

  private func notify(_ method: String) async throws {
    let message: JSON = .object(["jsonrpc": .string("2.0"), "method": .string(method)])
    _ = try await URLSession.shared.data(for: request(message))
  }

  private func request(_ message: JSON) throws -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
    if let sessionId { request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
    request.httpBody = try JSONEncoder().encode(message)
    return request
  }

  private func resultOf(_ reply: JSON, _ method: String) throws -> JSON {
    if case .string(let message)? = reply["error"]?["message"] { throw AIConnectError.tool("\(method): \(message)") }
    return reply["result"] ?? .null
  }
}
