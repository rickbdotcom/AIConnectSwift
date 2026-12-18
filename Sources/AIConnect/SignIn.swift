import AuthenticationServices
import CryptoKit
import Foundation

public enum AIConnectError: Error, Sendable {
  case signInCancelled
  case signInRefused(String)
  case notSignedIn
  case provider(status: Int, message: String)
  case tool(String)
}

/// The credential the sign in returns. Kept in the Keychain, never in UserDefaults.
public struct Credential: Codable, Sendable {
  public var account: String          // "openrouter" or "tensorpass"
  public var bearer: String           // OpenRouter key, or TensorPass access token
  public var refreshToken: String?    // TensorPass only
  public var expiresAt: Date?         // TensorPass only
}

struct PKCE {
  let verifier: String
  let challenge: String
  let state: String

  init() {
    verifier = PKCE.random(32)
    challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    state = PKCE.random(16)
  }

  static func random(_ count: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    return Data(bytes).base64URL
  }
}

extension Data {
  var base64URL: String {
    base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

/// Runs a sign in page in ASWebAuthenticationSession, the system sheet that shares Safari's cookies
/// and that Google and the providers accept, unlike a WKWebView.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: ASPresentationAnchor
  private var session: ASWebAuthenticationSession?

  init(anchor: ASPresentationAnchor) { self.anchor = anchor }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

  /// Opens `url` and returns the address the provider redirected to. `callback` is an https universal link
  /// of your app (needs `webcredentials:` in Associated Domains), or a custom scheme.
  func run(_ url: URL, callback: ASWebAuthenticationSession.Callback) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      let session = ASWebAuthenticationSession(url: url, callback: callback) { url, error in
        if let url { continuation.resume(returning: url) }
        else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
          continuation.resume(throwing: AIConnectError.signInCancelled)
        } else {
          continuation.resume(throwing: error ?? AIConnectError.signInCancelled)
        }
      }
      session.presentationContextProvider = self
      self.session = session
      session.start()
    }
  }
}

/// A web account the user signs into, as in packages/core/src/webAccounts.
public enum Account: Sendable {
  public static let tensorPassGateway = URL(string: "https://plan.tensorpass.app")!

  /// Answers billed to the user's own OpenRouter credits.
  case openRouter(model: String = "openrouter/auto")
  /// The user's TensorPass plan. Unverified from an app: the gateway binds tokens to a web origin.
  case tensorPass(siteKey: String, level: String = "smart", gateway: URL = Account.tensorPassGateway)

  /// `openrouter` or `tensorpass`, as `Credential.account` names it.
  public var id: String {
    switch self {
    case .openRouter: "openrouter"
    case .tensorPass: "tensorpass"
    }
  }

  public var name: String {
    switch self {
    case .openRouter: "OpenRouter"
    case .tensorPass: "TensorPass"
    }
  }

  public var model: String {
    switch self {
    case .openRouter(let model): model
    case .tensorPass(_, let level, _): level
    }
  }

  var chatURL: URL {
    switch self {
    case .openRouter: URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    case .tensorPass(_, _, let gateway): gateway.appending(path: "v1/chat/completions")
    }
  }

  /// The `Origin` header TensorPass requests carry: the origin of the redirect, which is on the site key's domain,
  /// such as `https://rickb.com`. A browser sends it by itself and the gateway binds the plan token to it;
  /// URLSession sends none. OpenRouter needs none.
  func origin(redirect: URL) -> String? {
    guard case .tensorPass = self, let scheme = redirect.scheme, let host = redirect.host() else { return nil }
    return redirect.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
  }

  func authorizeURL(redirect: URL, pkce: PKCE) -> URL {
    switch self {
    case .openRouter:
      var c = URLComponents(string: "https://openrouter.ai/auth")!
      c.queryItems = [
        .init(name: "callback_url", value: redirect.absoluteString),
        .init(name: "code_challenge", value: pkce.challenge),
        .init(name: "code_challenge_method", value: "S256"),
        .init(name: "state", value: pkce.state),
        .init(name: "key_label", value: Bundle.main.bundleIdentifier ?? "ios-app"),
        .init(name: "expiration", value: "30-days"),
      ]
      return c.url!
    case .tensorPass(let siteKey, _, let gateway):
      var c = URLComponents(url: gateway.appending(path: "signin"), resolvingAgainstBaseURL: false)!
      c.queryItems = [
        .init(name: "response_type", value: "code"),
        .init(name: "client_id", value: siteKey),
        .init(name: "redirect_uri", value: redirect.absoluteString),
        .init(name: "code_challenge", value: pkce.challenge),
        .init(name: "code_challenge_method", value: "S256"),
        .init(name: "state", value: pkce.state),
      ]
      return c.url!
    }
  }

  func exchange(code: String, pkce: PKCE, redirect: URL) async throws -> Credential {
    switch self {
    case .openRouter:
      var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode([
        "code": code, "code_verifier": pkce.verifier, "code_challenge_method": "S256",
      ])
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      let body = (try? JSONDecoder().decode(JSON.self, from: data)) ?? .null
      guard status == 200, case .string(let key)? = body["key"] else {
        throw AIConnectError.signInRefused("OpenRouter answered \(status)")
      }
      return Credential(account: "openrouter", bearer: key)
    case .tensorPass:
      let (data, status) = try await postToken([
        ("grant_type", "authorization_code"), ("code", code), ("code_verifier", pkce.verifier),
        ("redirect_uri", redirect.absoluteString),
      ], redirect: redirect)
      guard status == 200, let credential = Self.tensorPassCredential(data) else {
        throw AIConnectError.signInRefused("TensorPass answered \(status)")
      }
      return credential
    }
  }

  /// What the gateway answered a refresh token.
  enum Renewal: Sendable {
    case renewed(Credential)
    /// The refresh token is spent or revoked: the user signs in again.
    case refused
  }

  /// Trades the refresh token for a new access token and a new refresh token. A refresh token works once.
  /// A gateway that is down or asks to slow down throws, and the credential stays.
  func renew(_ credential: Credential, redirect: URL) async throws -> Renewal {
    guard case .tensorPass = self, let refreshToken = credential.refreshToken else { return .refused }
    let (data, status) = try await postToken([("grant_type", "refresh_token"), ("refresh_token", refreshToken)],
                                             redirect: redirect)
    if status == 400 || status == 401 { return .refused }
    guard status == 200, let renewed = Self.tensorPassCredential(data) else {
      throw AIConnectError.provider(status: status, message: "TensorPass did not renew the sign in")
    }
    return .renewed(renewed)
  }

  /// A POST to the gateway's `/oauth/token`, as a form, with the site key as `client_id`.
  private func postToken(_ fields: [(String, String)], redirect: URL) async throws -> (Data, Int) {
    guard case .tensorPass(let siteKey, _, let gateway) = self else { return (Data(), 0) }
    var request = URLRequest(url: gateway.appending(path: "oauth/token"))
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    if let origin = origin(redirect: redirect) { request.setValue(origin, forHTTPHeaderField: "Origin") }
    request.httpBody = Self.form([("client_id", siteKey)] + fields)
    let (data, response) = try await URLSession.shared.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  /// `application/x-www-form-urlencoded`, where `+` would read as a space, so everything but the unreserved
  /// characters is percent-encoded.
  static func form(_ fields: [(String, String)]) -> Data {
    let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
    return Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
  }

  static func tensorPassCredential(_ data: Data) -> Credential? {
    guard let body = try? JSONDecoder().decode(JSON.self, from: data),
          case .string(let token)? = body["access_token"], case .string(let refresh)? = body["refresh_token"] else {
      return nil
    }
    var expires: Date?
    if case .number(let seconds)? = body["expires_in"] { expires = Date().addingTimeInterval(seconds) }
    return Credential(account: "tensorpass", bearer: token, refreshToken: refresh, expiresAt: expires)
  }
}
