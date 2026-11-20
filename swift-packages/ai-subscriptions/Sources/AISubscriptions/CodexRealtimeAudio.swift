import Foundation

/// The audio messages of Codex's experimental live voice socket.
///
/// Audio is 24 kHz, mono signed 16-bit little-endian PCM. The provider's
/// WebRTC transport carries audio on its media track instead and must not
/// also play the socket's audio events.
public enum CodexRealtimeAudio {
  public static let sampleRate = 24_000
  public static let channels = 1

  /// Encodes one capture chunk for continuous, full-duplex input.
  public static func input(_ pcm: Data) throws -> Data {
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { throw Failure.invalidPCM }
    return try JSONEncoder().encode(Input(type: "input_audio.append", audio: pcm.base64EncodedString()))
  }

  public enum Failure: Error, Sendable, Equatable {
    case invalidPCM
  }

  private struct Input: Encodable {
    let type: String
    let audio: String
  }
}
