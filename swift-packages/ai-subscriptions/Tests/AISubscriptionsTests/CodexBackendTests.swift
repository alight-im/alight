import AI
import Foundation
import Testing

@testable import AISubscriptions
import ModelBoard

/// The Codex backend speaks the Responses API as the Codex CLI does.
@Suite("Codex backend")
struct CodexBackendTests {
  private let model = Model(
    identity: ModelIdentity(provider: .openAI, family: .gpt, variant: .luna, version: "5.6"),
    capabilities: ModelCapabilities(streaming: true, toolCalling: true, structuredOutput: true, reasoning: true),
    remoteIDs: [RemoteModelID(service: .openAI, protocol: .openAI, region: .global, id: "gpt-5.6-luna")])

  @Test("a request always streams, stores nothing, has instructions and only Codex's fields, and leaves unsigned")
  func encodes() throws {
    let request = Request(
      model: model, messages: [.user(text: "hi")], maxTokens: 100, caching: PromptCaching(key: "conversation-1"))
    let built = try CodexBackend().encode(modelID: "gpt-5.6-luna", request: request, stream: false)
    #expect(built.url?.absoluteString == "https://chatgpt.com/backend-api/codex/responses")
    guard case .object(let document) = try JSONValue.parse(built.httpBody ?? Data()) else {
      Issue.record("not an object"); return
    }
    #expect(document["stream"] == .bool(true))
    #expect(document["store"] == .bool(false))
    #expect(document["instructions"] == .string(CodexBackend.defaultInstructions))
    #expect(document["max_output_tokens"] == nil)
    #expect(document["include"] == .array([.string("reasoning.encrypted_content")]))
    #expect(built.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(built.value(forHTTPHeaderField: "originator") == "codex_cli_rs")
    #expect(built.value(forHTTPHeaderField: "session_id") == "conversation-1")
  }

  @Test("the account id comes from the id token's OpenAI auth claim")
  func account() throws {
    let claims = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"acct-1"}}"#
    let payload = Data(claims.utf8).base64EncodedString()
      .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    #expect(try CodexOAuthSession.account(inIDToken: "e30.\(payload).sig") == "acct-1")
    // A token that is not a JWT is an error, not a missing account, and a
    // payload outside the unpadded base64url alphabet is refused strictly.
    #expect(throws: AIError.self) { try CodexOAuthSession.account(inIDToken: "nonsense") }
    #expect(throws: AIError.self) { try CodexOAuthSession.account(inIDToken: "e30.\(payload)") }
    #expect(throws: AIError.self) { try CodexOAuthSession.account(inIDToken: "e30..sig") }
    #expect(throws: AIError.self) { try CodexOAuthSession.account(inIDToken: "e30.+\(payload).sig") }
    #expect(throws: AIError.self) { try CodexOAuthSession.account(inIDToken: "e30.\(payload)=.sig") }
  }
}
