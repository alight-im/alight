import AI
import Foundation
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@testable import AISubscriptions

@Suite("Codex realtime call")
struct CodexRealtimeCallTests {
  @Test("negotiates an unsigned call with client-managed delegation")
  func negotiates() async throws {
    let transport = VoiceTransport(status: 201, headers: ["location": "https://example.com/v1/live/rtc_123?x=1"], body: "answer")
    let answer = try await CodexRealtimeCall(transport: transport).start(offer: "offer", instructions: "Use tools")
    #expect(answer.sdp == "answer")
    #expect(answer.callID == "rtc_123")
    let request = try #require(await transport.request)
    #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/codex/realtime/calls?intent=quicksilver&architecture=avas")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "OpenAI-Alpha") == "quicksilver=v2")
    let data = try #require(request.httpBody)
    let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let session = try #require(decoded?["session"] as? [String: Any])
    let delegation = try #require(session["delegation"] as? [String: Any])
    #expect(decoded?["sdp"] as? String == "offer")
    #expect(session["model"] as? String == CodexRealtimeCall.defaultModel)
    #expect(session["instructions"] as? String == "Use tools")
    #expect(delegation["type"] as? String == "client")
  }

  @Test("provider failures keep the status and actual response")
  func providerFailure() async {
    let transport = VoiceTransport(status: 429, headers: [:], body: "quota exceeded")
    await #expect(throws: CodexRealtimeCall.Failure.provider(status: 429, message: "quota exceeded")) {
      try await CodexRealtimeCall(transport: transport).start(offer: "offer", instructions: "")
    }
  }

  @Test("a response without a call identifier is rejected")
  func missingIdentifier() async {
    let transport = VoiceTransport(status: 200, headers: ["Location": "/v1/live/"], body: "answer")
    await #expect(throws: CodexRealtimeCall.Failure.missingCallID) {
      try await CodexRealtimeCall(transport: transport).start(offer: "offer", instructions: "")
    }
  }

  @Test("a Codex login signs the call and refreshes once after rejection")
  func authenticatedCall() async throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let store = VoiceTokenStore(CodexOAuthTokens(
      access: "old", refresh: "refresh", expires: now.addingTimeInterval(3_600), account: "account-1"))
    let network = VoiceAuthenticationTransport()
    let session = CodexOAuthSession(store: store, transport: network, now: { now })
    let transport = CodexOAuthTransport(session: session, base: network)

    let answer = try await CodexRealtimeCall(transport: transport).start(offer: "offer", instructions: "")
    #expect(answer.callID == "rtc_123")
    let requests = await network.requests
    try #require(requests.count == 3)
    #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer old")
    #expect(requests[0].value(forHTTPHeaderField: "chatgpt-account-id") == "account-1")
    #expect(requests[1].url == CodexOAuthSession.tokenURL)
    #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
    #expect(requests[2].value(forHTTPHeaderField: "chatgpt-account-id") == "account-1")
    #expect(await store.load()?.refresh == "rotated")
  }

  @Test("concurrent initial refreshes share one rotated token")
  func concurrentRefresh() async throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let store = ConcurrentVoiceTokenStore(CodexOAuthTokens(
      access: "old", refresh: "refresh", expires: now.addingTimeInterval(3_600), account: "account-1"))
    let network = VoiceAuthenticationTransport()
    let session = CodexOAuthSession(store: store, transport: network, now: { now })

    async let first = session.refresh(replacing: "old")
    async let second = session.refresh(replacing: "old")
    let logins = try await [first, second]
    #expect(logins.map(\.access) == ["fresh", "fresh"])
    #expect(logins.map(\.refresh) == ["rotated", "rotated"])
    #expect(await network.requests.count == 1)
  }

  @Test("a delayed load cannot overwrite a refreshed login")
  func delayedLoad() async throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let store = DelayedVoiceTokenStore(CodexOAuthTokens(
      access: "old", refresh: "refresh", expires: now.addingTimeInterval(3_600), account: "account-1"))
    let network = VoiceAuthenticationTransport()
    let session = CodexOAuthSession(store: store, transport: network, now: { now })

    async let delayed = session.refresh(replacing: "old")
    await store.waitUntilLoadIsDelayed()
    let fresh = try await session.refresh(replacing: "old")
    await store.releaseDelayedLoad()
    #expect(try await delayed == fresh)
    #expect(fresh.refresh == "rotated")
    #expect(await network.requests.count == 1)
  }

  @Test("a malformed ID token cannot discard a rotated refresh token")
  func invalidIDToken() async throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let store = VoiceTokenStore(CodexOAuthTokens(
      access: "old", refresh: "refresh", expires: now.addingTimeInterval(3_600), account: "account-1"))
    let network = VoiceAuthenticationTransport(
      refreshBody: #"{"access_token":"fresh","refresh_token":"rotated","id_token":"e30.aW52YWxpZA.sig"}"#)
    let session = CodexOAuthSession(store: store, transport: network, now: { now })

    await #expect(throws: AIError.self) { try await session.refresh(replacing: "old") }
    let saved = try #require(await store.load())
    #expect(saved.access == "fresh")
    #expect(saved.refresh == "rotated")
    #expect(saved.account == "account-1")
  }
}

private actor VoiceTransport: HTTPTransport {
  private let head: HTTPResponseHead
  private let body: Data
  private(set) var request: URLRequest?

  init(status: Int, headers: [String: String], body: String) {
    head = HTTPResponseHead(status: status, headers: headers)
    self.body = Data(body.utf8)
  }

  func open(_ request: URLRequest) async throws -> HTTPResponse {
    self.request = request
    let body = body
    return HTTPResponse(head: head, body: AsyncThrowingStream { continuation in
      continuation.yield(body)
      continuation.finish()
    })
  }
}

private actor VoiceTokenStore: CodexOAuthTokenStore {
  private var tokens: CodexOAuthTokens

  init(_ tokens: CodexOAuthTokens) { self.tokens = tokens }
  func load() -> CodexOAuthTokens? { tokens }
  func save(_ tokens: CodexOAuthTokens) { self.tokens = tokens }
}

private actor ConcurrentVoiceTokenStore: CodexOAuthTokenStore {
  private var tokens: CodexOAuthTokens
  private var waiting: [CheckedContinuation<Void, Never>] = []

  init(_ tokens: CodexOAuthTokens) { self.tokens = tokens }

  func load() async -> CodexOAuthTokens? {
    let snapshot = tokens
    await withCheckedContinuation { continuation in
      waiting.append(continuation)
      if waiting.count == 2 {
        let callers = waiting
        waiting.removeAll()
        for caller in callers { caller.resume() }
      }
    }
    return snapshot
  }

  func save(_ tokens: CodexOAuthTokens) { self.tokens = tokens }
}

private actor DelayedVoiceTokenStore: CodexOAuthTokenStore {
  private var tokens: CodexOAuthTokens
  private var delayed: CheckedContinuation<Void, Never>?
  private var observer: CheckedContinuation<Void, Never>?
  private var loadCount = 0

  init(_ tokens: CodexOAuthTokens) { self.tokens = tokens }

  func load() async -> CodexOAuthTokens? {
    let snapshot = tokens
    loadCount += 1
    if loadCount == 1 {
      await withCheckedContinuation { continuation in
        delayed = continuation
        observer?.resume()
        observer = nil
      }
    }
    return snapshot
  }

  func waitUntilLoadIsDelayed() async {
    if delayed != nil { return }
    await withCheckedContinuation { observer = $0 }
  }

  func releaseDelayedLoad() {
    delayed?.resume()
    delayed = nil
  }

  func save(_ tokens: CodexOAuthTokens) { self.tokens = tokens }
}

private actor VoiceAuthenticationTransport: HTTPTransport {
  private let refreshBody: String
  private(set) var requests: [URLRequest] = []

  init(refreshBody: String = #"{"access_token":"fresh","refresh_token":"rotated","expires_in":3600}"#) {
    self.refreshBody = refreshBody
  }

  func open(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let status: Int
    let body: String
    let headers: [String: String]
    if request.url == CodexOAuthSession.tokenURL {
      status = 200
      body = refreshBody
      headers = [:]
    } else if request.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
      status = 401
      body = "expired"
      headers = [:]
    } else {
      status = 201
      body = "answer"
      headers = ["Location": "/v1/live/rtc_123"]
    }
    return HTTPResponse(head: HTTPResponseHead(status: status, headers: headers), body: AsyncThrowingStream {
      $0.yield(Data(body.utf8))
      $0.finish()
    })
  }
}
