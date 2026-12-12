//! Browser-authorized CLI sign-in, with the one-time credential delivered to
//! a loopback-only HTTP listener by an explicit user action in Cairn — port
//! of `client/src/browser_login.rs`.

import CairnAPIExternalFramework
import Foundation

/// `cairn login --browser`.
public enum BrowserLogin {

  /// Ten minutes for a person to approve on the website.
  static let loginRequestTTL: Duration = .seconds(10 * 60)

  /// `scheme://host[:port]` — the url crate's `Origin::ascii_serialization`
  /// for a tuple origin: the port appears only when it is not the scheme's
  /// default (the crate drops `:443` on `https://` when parsing).
  static func origin(_ text: String) -> String? {
    guard let components = URLComponents(string: text),
      let scheme = components.scheme?.lowercased(),
      let host = components.host?.lowercased(),
      !host.isEmpty
    else { return nil }
    let hostText = host.contains(":") ? "[\(host)]" : host
    let defaultPort = ["http": 80, "https": 443, "ws": 80, "wss": 443, "ftp": 21][scheme]
    if let port = components.port, port != defaultPort {
      return "\(scheme)://\(hostText):\(port)"
    }
    return "\(scheme)://\(hostText)"
  }

  static func sameOrigin(_ actual: String, _ server: String) -> Bool {
    guard let actual = origin(actual), let server = origin(server) else { return false }
    return actual == server
  }

  /// The `state` + `token` form body posted back by the Cairn page, with an
  /// optional `expires_in_days` from the credential answer: each field
  /// exactly once, nothing else, the state we sent, and a token in the CLI
  /// credential shape (`cairn_cli_…`, ≤ 120 bytes of `[0-9A-Za-z_-]`).
  static func validCallback(
    _ body: String, expectedState: String
  ) -> (token: String, expiresAt: TimeInterval?)? {
    var state: String?
    var token: String?
    var lifetimeDays: String?
    for field in body.split(separator: "&", omittingEmptySubsequences: false) {
      guard let equals = field.firstIndex(of: "=") else { return nil }
      let name = String(field[..<equals])
      let value = String(field[field.index(after: equals)...])
      switch name {
      case "state" where state == nil:
        state = value
      case "token" where token == nil:
        token = value
      case "expires_in_days" where lifetimeDays == nil:
        lifetimeDays = value
      default:
        return nil
      }
    }
    guard let state, let token,
      state == expectedState,
      token.hasPrefix("cairn_cli_"),
      token.utf8.count <= 120,
      token.utf8.allSatisfy({ byte in
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
          || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
          || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
          || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
      })
    else { return nil }
    var expiresAt: TimeInterval?
    if let lifetimeDays {
      guard !lifetimeDays.isEmpty,
        lifetimeDays.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
        let days = Double(lifetimeDays), days.isFinite, days > 0
      else { return nil }
      expiresAt = Date().timeIntervalSince1970 + days * 24 * 60 * 60
    }
    return (token, expiresAt)
  }

  /// The program and arguments that open `url` in the user's browser.
  static func browserCommand(_ url: String) -> Process {
    let process = Process()
    #if os(macOS)
      process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      process.arguments = [url]
    #elseif os(Windows)
      process.executableURL = URL(fileURLWithPath: "cmd")
      process.arguments = ["/C", "start", "", url]
    #else
      process.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
      process.arguments = [url]
    #endif
    return process
  }

  static func openBrowser(_ url: String) -> Bool {
    let process = browserCommand(url)
    do {
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus == 0
    } catch {
      return false
    }
  }

  /// Signs in from the website. With `alight`, the website signs the
  /// person in with Alight Account before approving
  /// (alight-cloud-services/docs/CAIRN.md, CLI).
  public static func login(server: String, alight: Bool = false) async throws {
    var server = server
    while server.hasSuffix("/") {
      server.removeLast()
    }
    guard server.hasPrefix("https://")
      || server.hasPrefix("http://127.0.0.1:")
      || server.hasPrefix("http://localhost:")
    else {
      throw ClientError("browser login requires HTTPS (or local development localhost HTTP)")
    }
    guard !server.contains(","), !server.contains("#"), !server.contains("?") else {
      throw ClientError("use one Cairn server for browser login")
    }

    let listener: LoopbackHTTP
    do {
      listener = try LoopbackHTTP(port: 0)
    } catch {
      throw ClientError("local callback listener: \(error)")
    }
    let port = listener.port
    var stateBytes = [UInt8](repeating: 0, count: 24)
    for index in stateBytes.indices {
      stateBytes[index] = UInt8.random(in: .min ... .max)
    }
    let state = stateBytes.map { String(format: "%02x", $0) }.joined()
    // `expiry=1` is a capability flag, not data: a current page posts the
    // credential lifetime only when the CLI says it understands that field,
    // so a new page never breaks login for an older CLI's strict form check.
    let link = "\(server)/cli-login?port=\(port)&state=\(state)&expiry=1"
      + (alight ? "&via=alight" : "")
    print(
      "Authorize Cairn CLI in your browser. This request expires in \(loginRequestTTL.components.seconds / 60) minutes."
    )
    if !openBrowser(link) {
      print("Open this URL manually:\n\(link)")
    }

    let expiry = ContinuousClock.now + loginRequestTTL
    while expiry > .now {
      let remaining = expiry - .now
      guard let connection = try listener.accept(timeout: remaining) else {
        break
      }
      let request = try LoopbackHTTP.readRequest(connection)
      let pathOk = request.method == "POST" && request.target == "/complete"
      let hostOk = request.header("host") == "127.0.0.1:\(port)"
      let originValue = request.header("origin")
      // Browsers can serialize the origin as `null` when a secure Cairn page
      // submits a form to the local HTTP listener. The random state, exact
      // loopback host, form content type, and server-issued credential are
      // still checked below.
      let originOk = originValue.map { $0 == "null" || sameOrigin($0, server) } ?? false
      if !originOk {
        let got = originValue.map { "Some(\"\($0)\")" } ?? "None"
        let expected = origin(server).map { "Some(\"\($0)\")" } ?? "None"
        FileHandle.standardError.write(Data(
          "cairn login: origin mismatch: got \(got), expected \(expected)\n".utf8))
      }
      let typeOk = request.header("content-type").map { value in
        value.split(separator: ";").first?
          .trimmingCharacters(in: .whitespaces)
          .lowercased() == "application/x-www-form-urlencoded"
      } ?? false
      var failure: String? = nil
      if !pathOk {
        failure = "callback method or path was invalid"
      } else if !hostOk {
        failure = "callback did not reach the expected loopback port"
      } else if !originOk {
        failure = "browser origin did not match the Cairn server"
      } else if !typeOk {
        failure = "callback was not form encoded"
      }
      let bodyText =
        request.body.count <= 4096
        ? String(data: request.body, encoding: .utf8) : nil
      var credential: (token: String, expiresAt: TimeInterval?)?
      if failure == nil, let bodyText {
        credential = validCallback(bodyText, expectedState: state)
      }
      if failure == nil && credential == nil {
        failure = "callback state or credential did not match the request"
      }
      var result = false
      if let credential {
        var config = ClientConfig(server: server, token: credential.token)
        // Current Cairn pages post the lifetime the server just issued. A
        // page from before that field still leaves a fresh credential, so
        // the server's documented CLI lifetime is the backward-compatible
        // fallback. Saving the expiry lets the daemon rotate it in time.
        config.tokenExpiresAt = credential.expiresAt
          ?? Date().timeIntervalSince1970 + ClientApi.cliTokenLifetime
        do {
          let api = try ClientApi(config: config)
          let user = try await api.getApi("/me")
          if let username = user["username"]?.string {
            try config.save()
            print(
              "Signed in to \(config.server) as \(username).")
            result = true
          } else {
            failure = "Cairn returned no account for the CLI credential"
          }
        } catch {
          FileHandle.standardError.write(Data(
            "cairn login: CLI credential validation failed: \(error)\n".utf8))
          failure = "Cairn did not accept the issued CLI credential"
        }
      }
      if let failure, !result {
        FileHandle.standardError.write(Data(
          "cairn login: callback rejected: \(failure)\n".utf8))
      }
      let text =
        result
        ? "Cairn CLI is signed in. You may close this tab."
        : "Cairn could not validate this CLI login. Check the Cairn CLI output for the specific reason, then start a new request."
      let response = LoopbackResponse(
        status: result ? 200 : 400,
        contentType: "text/plain; charset=utf-8",
        extraHeaders: [(name: "Cache-Control", value: "no-store")],
        body: Data(text.utf8))
      do {
        try LoopbackHTTP.respond(connection, response)
      } catch {
        connection.close()
      }
      if result {
        return
      }
    }
    throw ClientError(
      "browser login expired or was not authorized; run `cairn login \(alight ? "--alight" : "--browser")` again")
  }
}
