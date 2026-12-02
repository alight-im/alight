import Foundation

/// Events on Codex's experimental live voice connection.
public enum CodexRealtimeEvent: Sendable, Equatable {
  case started
  case userTranscript(String)
  case assistantTranscript(String)
  /// Mono, 24 kHz, signed 16-bit little-endian PCM from a socket session.
  case audio(Data)
  case delegation(id: String, text: String)
  case error(String)
  case other

  /// Decodes an event from the provider's data channel.
  public static func decode(_ data: Data) throws -> Self {
    let event = try JSONDecoder().decode(WireEvent.self, from: data)
    switch event.type {
    case "session.started": return .started
    case "input_transcript.added":
      guard let text = event.item?.text else { throw Failure.missingTranscript }
      return .userTranscript(text)
    case "output_transcript.added":
      guard let text = event.item?.text else { throw Failure.missingTranscript }
      return .assistantTranscript(text)
    case "output_audio.delta":
      guard let encoded = event.audio, let audio = Data(base64Encoded: encoded),
        !audio.isEmpty, audio.count.isMultiple(of: 2)
      else { throw Failure.invalidAudio }
      return .audio(audio)
    case "delegation.created":
      guard let item = event.item else { throw Failure.invalidDelegation }
      guard item.type == "delegation", item.target == "client" else { return .other }
      guard let id = item.id, !id.isEmpty, let content = item.content else { throw Failure.invalidDelegation }
      return .delegation(id: id, text: content.filter { $0.type == "input_text" }.compactMap(\.text).joined())
    case "error":
      return .error(event.error?.message ?? event.error?.code ?? "The voice provider reported an unspecified error.")
    default: return .other
    }
  }

  /// A malformed provider event that cannot be safely acted on.
  public enum Failure: Error, Sendable, Equatable {
    case missingTranscript
    case invalidDelegation
    case invalidAudio
  }

  private struct WireEvent: Decodable {
    let type: String
    let item: Item?
    let error: ProviderError?
    let audio: String?
  }

  private struct Item: Decodable {
    let id: String?
    let type: String?
    let target: String?
    let text: String?
    let content: [Content]?
  }

  private struct Content: Decodable {
    let type: String
    let text: String?
  }

  private struct ProviderError: Decodable {
    let message: String?
    let code: String?
  }
}
