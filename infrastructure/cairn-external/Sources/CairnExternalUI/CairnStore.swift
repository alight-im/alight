import CairnAPIExternalFramework
import Foundation
import Observation

/// The signed-in session, saved as the CLI's own `config.json` under
/// `ClientConfig.home()`, so it works on every platform Cairn supports.
@MainActor @Observable
final class CairnStore {
  var server: String
  private(set) var api: ClientApi?
  var error: String?

  init() {
    let config = ClientConfig.load()
    server = config.server
    if !config.token.isEmpty { connect(config) }
  }

  func signIn(server: String, token: String) {
    let config = ClientConfig(server: server, token: token)
    do { try config.save() } catch { self.error = "\(error)" }
    self.server = server
    connect(config)
  }

  func signOut() {
    try? ClientConfig(server: server, token: "").save()
    api = nil
  }

  private func connect(_ config: ClientConfig) {
    do {
      api = try ClientApi(config: config)
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }
}

func encode(_ text: String) -> String {
  text.addingPercentEncoding(
    withAllowedCharacters: .urlPathAllowed.subtracting(.init(charactersIn: "/"))) ?? text
}

extension JSONValue {
  var label: String {
    if let s = string { return s }
    if let n = integer { return String(n) }
    if let n = unsignedInteger { return String(n) }
    return ""
  }
}
