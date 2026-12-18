import Foundation

/// Keeps a TensorPass access token fresh, as `renewer` and `tokenReader` do in the web SDK's tensorPassAccount.ts.
///
/// A refresh token works once, and a refresh token sent twice ends the sign in, so only one renewal runs at a
/// time: a caller that asks while one is on its way waits for it and gets its result.
actor TokenRenewer {
  /// A token this close to its end is renewed before the call, as in the web SDK.
  static let renewBefore: TimeInterval = 60

  private let account: Account
  private let redirect: URL
  private let store: CredentialStore
  private var inFlight: Task<Credential?, Error>?

  init(account: Account, redirect: URL, store: CredentialStore) {
    self.account = account
    self.redirect = redirect
    self.store = store
  }

  /// The stored credential, renewed first when it is a TensorPass token close to its end.
  /// Nil when there is none, or once the gateway refused the refresh token.
  func current() async throws -> Credential? {
    guard let held = store.load() else { return nil }
    return Self.expiresSoon(held) ? try await renew(stale: held.bearer) : held
  }

  /// A new credential after the gateway refused `stale`, or nil when there is none to renew: an OpenRouter key,
  /// or a refresh token the gateway refused, which signs the user out.
  func renew(stale: String) async throws -> Credential? {
    if let inFlight { return try await inFlight.value }
    guard let held = store.load(), held.refreshToken != nil else { return nil }
    // Another renewal already replaced the token the caller saw, and the new one is still good.
    if held.bearer != stale, !Self.expiresSoon(held) { return held }

    let task = Task { try await self.renewNow(held) }
    inFlight = task
    defer { inFlight = nil }
    return try await task.value
  }

  private func renewNow(_ held: Credential) async throws -> Credential? {
    let renewal = try await account.renew(held, redirect: redirect)
    // A sign in that saved while the renewal was on its way stands, and the gateway's answer is dropped.
    if store.load()?.refreshToken != held.refreshToken { return store.load() }
    switch renewal {
    case .renewed(let credential):
      try store.save(credential)
      return credential
    case .refused:
      store.delete()
      return nil
    }
  }

  static func expiresSoon(_ credential: Credential) -> Bool {
    guard credential.refreshToken != nil, let expiresAt = credential.expiresAt else { return false }
    return expiresAt.addingTimeInterval(-renewBefore) <= Date()
  }
}
