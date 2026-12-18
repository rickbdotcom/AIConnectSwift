import Foundation
import Security

/// Where the credential is kept. `KeychainStore` by default; tests use one in memory.
public protocol CredentialStore: Sendable {
  func load() -> Credential?
  func save(_ credential: Credential) throws
  func delete()
}

/// Stores the credential in the Keychain, readable only while the device is unlocked, on this device only.
public struct KeychainStore: CredentialStore {
  private let service: String

  public init(service: String = "aiconnect.credential") { self.service = service }

  public func save(_ credential: Credential) throws {
    let data = try JSONEncoder().encode(credential)
    delete()
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      kSecValueData as String: data,
    ]
    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else { throw AIConnectError.signInRefused("Keychain \(status)") }
  }

  public func load() -> Credential? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return try? JSONDecoder().decode(Credential.self, from: data)
  }

  public func delete() {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    SecItemDelete(query as CFDictionary)
  }
}
