import Foundation

#if canImport(Security)
  import Security
#endif

/// Why the credential store could not keep or give back the credentials.
public struct CredentialStoreError: Error, Sendable, Hashable, CustomStringConvertible {
  /// What the store was doing.
  public var operation: String
  /// The platform's own description of the failure.
  public var detail: String

  public init(operation: String, detail: String) {
    self.operation = operation
    self.detail = detail
  }

  public var description: String { "\(operation): \(detail)" }
}

/// Where the app keeps its one signed-in server. The app uses the Keychain
/// (``KeychainCredentialStore``); tests and previews keep it in memory.
@MainActor
public protocol CredentialStore {
  func load() throws(CredentialStoreError) -> CairnCredentials?
  func save(_ credentials: CairnCredentials) throws(CredentialStoreError)
  func remove() throws(CredentialStoreError)
}

/// Credentials held for the life of the process.
@MainActor
public final class MemoryCredentialStore: CredentialStore {
  private var credentials: CairnCredentials?

  public init(_ credentials: CairnCredentials? = nil) {
    self.credentials = credentials
  }

  public func load() throws(CredentialStoreError) -> CairnCredentials? { credentials }
  public func save(_ credentials: CairnCredentials) throws(CredentialStoreError) { self.credentials = credentials }
  public func remove() throws(CredentialStoreError) { credentials = nil }
}

#if canImport(Security)
  /// The token in the system Keychain, with the server as its account. Nothing
  /// secret is written to `UserDefaults` or a file.
  public struct KeychainCredentialStore: CredentialStore {
    private let service: String

    /// A store under the Keychain service `service`, one item per app.
    public init(service: String) {
      self.service = service
    }

    private var query: [String: Any] {
      [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    private static func failure(_ operation: String, _ status: OSStatus) -> CredentialStoreError {
      let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain status \(status)"
      return CredentialStoreError(operation: operation, detail: detail)
    }

    public func load() throws(CredentialStoreError) -> CairnCredentials? {
      var request = query
      request[kSecReturnAttributes as String] = true
      request[kSecReturnData as String] = true
      request[kSecMatchLimit as String] = kSecMatchLimitOne
      var item: CFTypeRef?
      let status = SecItemCopyMatching(request as CFDictionary, &item)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw Self.failure("read the Cairn sign-in", status) }
      guard let attributes = item as? [String: Any],
        let server = attributes[kSecAttrAccount as String] as? String,
        let data = attributes[kSecValueData as String] as? Data
      else {
        throw CredentialStoreError(operation: "read the Cairn sign-in", detail: "the Keychain item is incomplete")
      }
      return CairnCredentials(server: server, token: String(decoding: data, as: UTF8.self))
    }

    public func save(_ credentials: CairnCredentials) throws(CredentialStoreError) {
      try remove()
      var item = query
      item[kSecAttrAccount as String] = credentials.server
      item[kSecValueData as String] = Data(credentials.token.utf8)
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let status = SecItemAdd(item as CFDictionary, nil)
      guard status == errSecSuccess else { throw Self.failure("keep the Cairn sign-in", status) }
    }

    public func remove() throws(CredentialStoreError) {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Self.failure("forget the Cairn sign-in", status)
      }
    }
  }
#endif
