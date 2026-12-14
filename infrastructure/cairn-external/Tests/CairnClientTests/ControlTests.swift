import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import Testing

import CairnAPIExternalFramework
@testable import CairnExternalFramework

/// Tests for the control-protocol helpers, `browser_login`'s callback
/// validation, and `agent`'s marked-path helper — ported from
/// `browser_login.rs` and `agent.rs` plus the Rust-visible helper semantics.
@Suite("control")
struct ControlTests {

  /// `browser_login.rs::tests::loopback_callback_requires_exact_state_and_safe_token`
  @Test func testLoopbackCallbackRequiresExactStateAndSafeToken() {
    let state = String(repeating: "a", count: 48)
    #expect(
      BrowserLogin.validCallback("state=\(state)&token=cairn_cli_valid_123", expectedState: state)?
        .token == "cairn_cli_valid_123")
    let bad: [String] = [
      "state=\(String(repeating: "b", count: 48))&token=cairn_cli_valid_123",
      "state=\(state)&token=browser_token",
      "state=\(state)&token=cairn_cli_hi&token=cairn_cli_duplicate",
      "state=\(state)&token=cairn_cli_payload%0a",
      "state=\(state)&token=cairn_cli_valid&extra=1",
    ]
    for body in bad {
      #expect(
        BrowserLogin.validCallback(body, expectedState: state) == nil,
        "unexpected valid callback: \(body)")
    }
  }

  /// `agent.rs::tests::names_the_path_of_a_conflict`
  @Test func testNamesThePathOfAConflict() {
    #expect(Agent.markedPath("a/b.rs (deleted by them)") == "a/b.rs")
    #expect(Agent.markedPath("a/b.rs") == "a/b.rs")
  }

  /// `control.rs::norm`: one comparable string — absolute, no `\\?\`,
  /// backslash-separated (all platforms compare in backslash form).
  /// `/tmp` is a symlink to `/private/tmp` on macOS, so the assertions go
  /// through the resolved path.
  @Test func testNormIsOneComparableString() {
    // `realpath` is what Rust `fs::canonicalize` resolves through.
    let resolved = realpath("/tmp", nil).map { pointer -> String in
      defer { free(pointer) }
      return String(cString: pointer)
    } ?? "/tmp"
    let expected = "\\" + resolved.dropFirst().replacingOccurrences(of: "/", with: "\\")
    #expect(Control.norm("/tmp") == expected)
    #expect(Control.norm("/tmp/") == expected)
    #expect(Control.norm("/tmp/../tmp") == expected)
    #expect(Control.norm("/") == "")
    // A path that does not exist comes back unchanged (Rust keeps `p`).
    #expect(Control.norm("/nonexistent-cairn-test-xyz") == "\\nonexistent-cairn-test-xyz")
  }

  /// `control.rs::fingerprint`: blake3 hex, first 16 chars — checked against
  /// a known BLAKE3 digest ("cairn_cli" hashes to a fixed value).
  @Test func testFingerprintIsShortBlake3Hex() {
    // BLAKE3("") = af1349b9f5f9a1a6a0404dea36dcc949... (official test vector).
    #expect(Control.fingerprint("") == "af1349b9f5f9a1a6")
    #expect(Control.fingerprint("tok").count == 16)
    #expect(Control.fingerprint("tok") == Control.fingerprint("tok"))
    #expect(Control.fingerprint("tok") != Control.fingerprint("other"))
  }

  /// `control.rs::serve`: one POST per connection, `x-cairn-secret` checked,
  /// 200 with JSON on success, 403 on a wrong secret — exercised end to end
  /// through the POSIX loopback server with URLSession as the client.
  @Test func testLoopbackRoundTrip() async throws {
    let listener = try LoopbackHTTP(port: 0)
    let secret = "s3cret"

    func answerOnce() -> Task<LoopbackRequest, any Error> {
      Task.detached {
        let connection = try listener.accept()
        guard let connection else { throw ClientError("accept") }
        let request = try LoopbackHTTP.readRequest(connection)
        let allowed = request.header("x-cairn-secret") == secret
        try LoopbackHTTP.respond(
          connection,
          LoopbackResponse(
            status: allowed ? 200 : 403,
            body: Data("{\"ok\":\(allowed)}".utf8)))
        return request
      }
    }

    func post(_ command: String, secret: String) async throws -> (Int, Data) {
      var request = URLRequest(
        url: try #require(URL(string: "http://127.0.0.1:\(listener.port)/\(command)")))
      request.httpMethod = "POST"
      request.setValue(secret, forHTTPHeaderField: "x-cairn-secret")
      request.httpBody = Data("{}".utf8)
      let (data, response) = try await URLSession.shared.data(for: request)
      return (try #require((response as? HTTPURLResponse)?.statusCode), data)
    }

    // Right secret → 200 and the daemon-side view of the request.
    var serverTask = answerOnce()
    let (okStatus, okBody) = try await post("ping", secret: secret)
    let request = try await serverTask.value
    #expect(okStatus == 200)
    #expect(String(decoding: okBody, as: UTF8.self) == "{\"ok\":true}")
    #expect(request.method == "POST")
    #expect(request.target == "/ping")
    #expect(request.header("x-cairn-secret") == secret)
    #expect(String(decoding: request.body, as: UTF8.self) == "{}")

    // Wrong secret → 403 (the protocol's refusal).
    serverTask = answerOnce()
    let (badStatus, _) = try await post("status", secret: "wrong")
    _ = try await serverTask.value
    #expect(badStatus == 403)
  }

  /// Wedged-daemon recovery identifies process ids by executable image
  /// before it signals them. The current test process is the only process a
  /// test may safely inspect; the assertion is that the platform lookup is
  /// the same executable the client itself reports.
  @Test func testExecutablePathOfCurrentProcessIsInspectable() throws {
    let pid = UInt32(ProcessInfo.processInfo.processIdentifier)
    let ownExecutable = try Control.executablePath()
    #expect(Control.executablePathOfProcess(pid) == ownExecutable)
  }

  /// A record pointing at the wrong executable must never be terminated,
  /// however long ago its pid was written: pid reuse is exactly the case the
  /// image check protects.
  @Test func testWedgedDaemonTerminationRefusesAReusedPid() async throws {
    let info = DaemonInfo(
      port: 9, secret: "test", pid: UInt32(ProcessInfo.processInfo.processIdentifier),
      binary: "/definitely/not/cairnd")
    #expect(await Control.terminateWedgedDaemon(info) == false)
  }

  /// A lost daemon answer is uncertainty, not proof that a push never ran.
  /// Only a connection refused before the request arrived may repeat it.
  @Test func testALostPushAnswerIsNotRetriedBlindly() {
    #expect(
      !Control.retriesAfterDaemonDisconnect(
        "push", error: URLError(.networkConnectionLost)))
    #expect(
      Control.retriesAfterDaemonDisconnect(
        "push", error: URLError(.cannotConnectToHost)))
    #expect(
      Control.retriesAfterDaemonDisconnect(
        "status", error: URLError(.networkConnectionLost)))
    #expect(
      !Control.retriesAfterDaemonDisconnect(
        "sync", error: URLError(.networkConnectionLost)))
  }

  /// The daemon can tell a caller that abandoned its request from one still
  /// waiting, without consuming a byte of the request protocol.
  @Test func testPeerCloseIsVisibleWithoutConsumingTheConnection() throws {
    var pair: [Int32] = [0, 0]
    #if os(Linux)
      let streamType = Int32(SOCK_STREAM.rawValue)
    #else
      let streamType = Int32(SOCK_STREAM)
    #endif
    try #require(socketpair(AF_UNIX, streamType, 0, &pair) == 0)
    let connection = LoopbackConnection(descriptor: pair[0])
    defer { connection.close() }
    #expect(!connection.peerClosed())
    #if canImport(Darwin)
      Darwin.close(pair[1])
    #elseif canImport(Glibc)
      Glibc.close(pair[1])
    #endif
    #expect(connection.peerClosed())
  }

  /// `LoopbackHTTP.accept(timeout:)` returns nil when the deadline passes —
  /// the `recv_timeout` the browser login loop waits on.
  @Test func testAcceptTimesOut() async throws {
    let listener = try LoopbackHTTP(port: 0)
    let started = ContinuousClock.now
    let connection = try listener.accept(timeout: .milliseconds(100))
    #expect(connection == nil)
    #expect(ContinuousClock.now - started >= .milliseconds(50))
  }

  /// A long command may keep its connection open, but it may not hide a
  /// daemon that cannot answer even ping. This server accepts both the
  /// command and the watchdog probe and answers neither; the client surfaces
  /// the same lost-daemon error its normal recovery path already handles.
  @Test func testUnansweredCommandWatchesDaemonLiveness() async throws {
    let listener = try LoopbackHTTP(port: 0)
    let accepting = Task.detached {
      var accepted: [LoopbackConnection] = []
      while accepted.count < 2 {
        guard let connection = try listener.accept(timeout: .seconds(5)) else { return accepted.count }
        accepted.append(connection)
      }
      try await Task.sleep(for: .seconds(2))
      return accepted.count
    }
    let info = DaemonInfo(
      port: listener.port, secret: "test",
      pid: UInt32(ProcessInfo.processInfo.processIdentifier), binary: nil)

    do {
      _ = try await Control.tryCall(
        info, "status", .object([:]), watchdogAfter: 0.1, pingTimeout: 1)
      Issue.record("an unanswered daemon command unexpectedly succeeded")
    } catch let error as URLError {
      #expect(error.code == .networkConnectionLost)
    }

    #expect(try await accepting.value == 2)
  }
}
