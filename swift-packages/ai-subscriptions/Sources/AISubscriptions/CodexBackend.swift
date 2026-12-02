import AI
import AIOpenAI
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import ModelBoard

/// OpenAI's models through a ChatGPT subscription: the Codex backend the
/// Codex CLI talks to.
///
/// It encodes with ``AIOpenAI/OpenAIBackend``'s Responses API and applies the Codex CLI's restrictions: every
/// request streams, nothing is stored, `instructions` is always present and
/// only the fields the Codex CLI sends are accepted. Requests leave unsigned;
/// ``CodexOAuthTransport`` adds the login.
public struct CodexBackend: AIBackend {
  /// The Codex backend's root.
  public static let defaultBaseURL = "https://chatgpt.com/backend-api/codex"
  /// The Codex CLI version the requests present.
  public static let clientVersion = "0.167.1"
  /// The instructions sent when a request has none; the backend requires some.
  static let defaultInstructions = "You are a helpful assistant."
  /// The Responses fields the Codex backend accepts, besides `model`,
  /// `stream` and `store`.
  static let acceptedFields: Set<String> = [
    "instructions", "input", "tools", "tool_choice", "parallel_tool_calls", "reasoning",
    "include", "prompt_cache_key", "text",
  ]

  /// The backend's root.
  public let baseURL: String
  /// Globally routed.
  public let region: Region? = .global
  /// It serves OpenAI's models.
  public let service: Service = .openAI
  /// The wire protocol this backend speaks.
  public let apiProtocol: AIProtocol = .openAI

  /// The Responses API backend this one adapts.
  public let base: OpenAIBackend

  /// Creates a backend for the Codex backend at `baseURL`.
  public init(baseURL: String = CodexBackend.defaultBaseURL) {
    self.baseURL = baseURL
    self.base = OpenAIBackend(apiKey: "", baseURL: baseURL, endpoint: .responses)
  }

  /// Encodes a canonical request as a streaming Codex `/responses` POST.
  public func encode(modelID: String, request: Request, stream: Bool) throws -> URLRequest {
    var encoded = try base.encode(modelID: modelID, request: request, stream: true)
    var document = try jsonObject(encoded.httpBody ?? Data())
    document = document.filter { Self.acceptedFields.contains($0.key) || ["model", "stream", "store"].contains($0.key) }
    document["stream"] = .bool(true)
    document["store"] = .bool(false)
    if document["instructions"]?.stringValue?.isEmpty != false {
      document["instructions"] = .string(Self.defaultInstructions)
    }
    var include: Set<String> = []
    if case .array(let items)? = document["include"] { include = Set(items.compactMap(\.stringValue)) }
    include.insert("reasoning.encrypted_content")
    document["include"] = .array(include.sorted().map(JSONValue.string))
    encoded.httpBody = try JSONValue.object(document).encoded()
    encoded.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    encoded.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
    encoded.setValue(Self.clientVersion, forHTTPHeaderField: "version")
    encoded.setValue("responses=experimental", forHTTPHeaderField: "OpenAI-Beta")
    if let key = request.caching?.key { encoded.setValue(key, forHTTPHeaderField: "session_id") }
    return encoded
  }

  /// The Codex backend has no model listing for this client.
  public func listModelsRequest(after cursor: String?) throws -> URLRequest {
    throw AIError.unsupportedCapability("model listing")
  }

  /// Not reached: there is no listing request.
  public func decodeModelPage(status: Int, body: Data) throws -> ModelPage {
    throw AIError.unsupportedCapability("model listing")
  }

  /// Decodes a complete response, such as an error, as OpenAI does.
  public func decode(status: Int, body: Data, model: Model) throws -> Response {
    try base.decode(status: status, body: body, model: model)
  }

  /// Decodes one event of the Responses stream.
  public func decodeEvent(_ event: ServerSentEvent, assembly: inout StreamAssembly) throws -> [StreamEvent] {
    try base.decodeEvent(event, assembly: &assembly)
  }
}
