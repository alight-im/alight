import AI
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Creates a Codex subscription voice session for a WebRTC offer.
///
/// The endpoint is an experimental provider contract, not the public OpenAI
/// Realtime API. The request is unsigned; use a ``CodexOAuthTransport`` to
/// apply the account's credentials without exposing them to the media client.
public struct CodexRealtimeCall: Sendable {
  /// The default model used by Codex's live voice session.
  public static let defaultModel = "gpt-live-1-codex"
  private static let maximumBodyBytes = 1_048_576
  private let transport: any HTTPTransport

  public init(transport: any HTTPTransport) {
    self.transport = transport
  }

  /// The provider's answer for the peer and identifier for its control stream.
  public struct Answer: Sendable, Equatable {
    public let sdp: String
    public let callID: String
  }

  /// Negotiates a call. Audio travels directly over the resulting WebRTC
  /// connection; requests for agent work are delegated to the client.
  public func start(offer: String, instructions: String, model: String = defaultModel) async throws -> Answer {
    guard !offer.isEmpty, offer.utf8.count <= Self.maximumBodyBytes else {
      throw Failure.invalidOffer
    }
    let url = URL(string: CodexBackend.defaultBaseURL + "/realtime/calls?intent=quicksilver&architecture=avas")
    guard let url else { throw Failure.invalidEndpoint }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("quicksilver=v2", forHTTPHeaderField: "OpenAI-Alpha")
    request.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
    request.setValue(CodexBackend.clientVersion, forHTTPHeaderField: "version")
    request.httpBody = try JSONEncoder().encode(CallRequest(
      sdp: offer,
      session: Session(model: model, instructions: instructions, delegation: Delegation(type: "client"))))

    let response = try await transport.open(request)
    var body = Data()
    for try await chunk in response.body {
      guard chunk.count <= Self.maximumBodyBytes - body.count else { throw Failure.responseTooLarge }
      body.append(chunk)
    }
    guard (200..<300).contains(response.head.status) else {
      throw Failure.provider(status: response.head.status, message: String(decoding: body, as: UTF8.self))
    }
    guard let sdp = String(data: body, encoding: .utf8), !sdp.isEmpty else {
      throw Failure.invalidAnswer
    }
    guard let location = response.head.value(for: "Location"), let callID = Self.callID(in: location) else {
      throw Failure.missingCallID
    }
    return Answer(sdp: sdp, callID: callID)
  }

  private static func callID(in location: String) -> String? {
    let path = location.split(separator: "?", maxSplits: 1).first ?? ""
    return path.split(separator: "/").reversed().first { segment in
      (segment.hasPrefix("rtc_") && segment.count > 4) || UUID(uuidString: String(segment)) != nil
    }.map(String.init)
  }

  /// A failure negotiating the provider's WebRTC call.
  public enum Failure: Error, Sendable, Equatable, LocalizedError {
    case invalidOffer
    case invalidEndpoint
    case responseTooLarge
    case invalidAnswer
    case missingCallID
    case provider(status: Int, message: String)

    public var errorDescription: String? {
      switch self {
      case .invalidOffer: "The voice offer is empty or too large."
      case .invalidEndpoint: "The Codex voice endpoint is invalid."
      case .responseTooLarge: "The Codex voice response exceeded the size limit."
      case .invalidAnswer: "The Codex voice response did not contain a valid SDP answer."
      case .missingCallID: "The Codex voice response did not identify its call."
      case .provider(let status, let message): "Codex voice returned HTTP \(status): \(message)"
      }
    }
  }

  private struct CallRequest: Encodable {
    let sdp: String
    let session: Session
  }

  private struct Session: Encodable {
    let model: String
    let instructions: String
    let delegation: Delegation
  }

  private struct Delegation: Encodable {
    let type: String
  }
}
