import Foundation
import Testing
@testable import AIConnect

/// A TensorPass gateway played in process: URLSession.shared hands every request to `FakeGateway`.
final class FakeGateway: URLProtocol, @unchecked Sendable {
  struct Seen: Sendable {
    let path: String
    let headers: [String: String]
    let body: String
  }

  typealias Reply = @Sendable (Seen) -> (status: Int, body: String, delay: TimeInterval)

  nonisolated(unsafe) private static var reply: Reply = { _ in (500, "", 0) }
  nonisolated(unsafe) private static var seen: [Seen] = []
  private static let lock = NSLock()

  static func start(_ reply: @escaping Reply) {
    lock.withLock { self.reply = reply; seen = [] }
    URLProtocol.registerClass(FakeGateway.self)
  }

  static func stop() { URLProtocol.unregisterClass(FakeGateway.self) }

  static var requests: [Seen] { lock.withLock { seen } }

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "gateway.test" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let seen = Seen(path: request.url?.path() ?? "", headers: request.allHTTPHeaderFields ?? [:],
                    body: String(decoding: Self.bodyOf(request), as: UTF8.self))
    let reply = Self.lock.withLock { Self.seen.append(seen); return Self.reply }
    let (status, body, delay) = reply(seen)
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                     headerFields: ["Content-Type": seen.path.hasSuffix("completions")
                                                    ? "text/event-stream" : "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}

  // URLSession hands a POST's body to a protocol as a stream.
  private static func bodyOf(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 { break }
      data.append(buffer, count: count)
    }
    return data
  }
}

final class MemoryStore: CredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private var credential: Credential?
  init(_ credential: Credential?) { self.credential = credential }
  func load() -> Credential? { lock.withLock { credential } }
  func save(_ credential: Credential) throws { lock.withLock { self.credential = credential } }
  func delete() { lock.withLock { credential = nil } }
}

private let account = Account.tensorPass(siteKey: "tpk_test", level: "smart",
                                         gateway: URL(string: "https://gateway.test")!)
private let redirect = URL(string: "https://rickb.com/aiconnect/callback")!
private let answerHi = "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\ndata: [DONE]\n\n"

private func tokens(_ access: String, _ refresh: String) -> String {
  "{\"access_token\":\"\(access)\",\"refresh_token\":\"\(refresh)\",\"expires_in\":900}"
}

private func credential(_ bearer: String, refresh: String, expiresIn: TimeInterval) -> Credential {
  Credential(account: "tensorpass", bearer: bearer, refreshToken: refresh,
             expiresAt: Date().addingTimeInterval(expiresIn))
}

@MainActor
private func answer(_ client: AIConnect) async throws -> String {
  var text = ""
  for try await event in client.ask([.user("hello")]) {
    if case .text(let piece) = event { text += piece }
  }
  return text
}

@Suite(.serialized)
@MainActor
struct TokenRenewalTests {
  @Test func renewsAnExpiredTokenBeforeTheChat() async throws {
    FakeGateway.start { seen in
      switch seen.path {
      case "/oauth/token": (200, tokens("new", "r2"), 0)
      default: seen.headers["Authorization"] == "Bearer new" ? (200, answerHi, 0) : (401, "{}", 0)
      }
    }
    defer { FakeGateway.stop() }
    let store = MemoryStore(credential("old", refresh: "r1", expiresIn: -10))
    let client = AIConnect(account: account, redirect: redirect, store: store)

    #expect(try await answer(client) == "hi")
    #expect(store.load()?.bearer == "new")
    #expect(store.load()?.refreshToken == "r2")
    let renewal = try #require(FakeGateway.requests.first)
    #expect(renewal.path == "/oauth/token")
    #expect(renewal.headers["Origin"] == "https://rickb.com")
    #expect(renewal.body == "client_id=tpk_test&grant_type=refresh_token&refresh_token=r1")
    #expect(FakeGateway.requests.filter { $0.path == "/oauth/token" }.count == 1)
  }

  @Test func renewsAndRetriesOnceAfterA401() async throws {
    FakeGateway.start { seen in
      switch seen.path {
      case "/oauth/token": (200, tokens("b", "r2"), 0)
      default: seen.headers["Authorization"] == "Bearer b" ? (200, answerHi, 0) : (401, "{}", 0)
      }
    }
    defer { FakeGateway.stop() }
    let store = MemoryStore(credential("a", refresh: "r1", expiresIn: 600))
    let client = AIConnect(account: account, redirect: redirect, store: store)

    #expect(try await answer(client) == "hi")
    let paths = FakeGateway.requests.map(\.path)
    #expect(paths == ["/v1/chat/completions", "/oauth/token", "/v1/chat/completions"])
    #expect(client.isSignedIn)
  }

  @Test func signsOutWhenTheRefreshTokenIsRefused() async throws {
    FakeGateway.start { seen in seen.path == "/oauth/token" ? (400, "{\"error\":\"invalid_grant\"}", 0) : (200, answerHi, 0) }
    defer { FakeGateway.stop() }
    let store = MemoryStore(credential("old", refresh: "spent", expiresIn: -10))
    let client = AIConnect(account: account, redirect: redirect, store: store)

    await #expect(throws: AIConnectError.self) { try await answer(client) }
    #expect(store.load() == nil)
    #expect(!client.isSignedIn)
    #expect(!FakeGateway.requests.contains { $0.path == "/v1/chat/completions" })
  }

  @Test func keepsTheSignInWhenTheGatewayIsDown() async throws {
    FakeGateway.start { _ in (503, "{}", 0) }
    defer { FakeGateway.stop() }
    let store = MemoryStore(credential("old", refresh: "r1", expiresIn: -10))
    let client = AIConnect(account: account, redirect: redirect, store: store)

    await #expect(throws: AIConnectError.self) { try await answer(client) }
    #expect(store.load()?.refreshToken == "r1")
  }

  @Test func sendsOneRenewalForCallersThatAskTogether() async throws {
    FakeGateway.start { _ in (200, tokens("new", "r2"), 0.2) }
    defer { FakeGateway.stop() }
    let store = MemoryStore(credential("old", refresh: "r1", expiresIn: -10))
    let renewer = TokenRenewer(account: account, redirect: redirect, store: store)

    async let first = renewer.current()
    async let second = renewer.current()
    async let third = renewer.renew(stale: "old")
    let results = try await [first, second, third]

    #expect(results.allSatisfy { $0?.bearer == "new" })
    #expect(FakeGateway.requests.count == 1)
  }

  @Test func encodesAPlusInAFormValue() {
    let body = String(decoding: Account.form([("refresh_token", "a+b/c=")]), as: UTF8.self)
    #expect(body == "refresh_token=a%2Bb%2Fc%3D")
  }
}
