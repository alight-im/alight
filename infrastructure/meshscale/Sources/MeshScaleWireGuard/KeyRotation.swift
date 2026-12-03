import Foundation

/// Hourly key rotation helpers. Rotating preshared keys are labelled by
/// the hour they belong to — seconds since the unix epoch divided into
/// hours — and both ends of a pair derive or receive the same label's key
/// independently. The hour a handshake belongs to is the hour *its own
/// timestamp* falls in, so an initiation crossing a rotation boundary is
/// answered with the key it was made with, never the wrong side of it.
public enum KeyRotation {
  /// TAI64N labels seconds as `unix + 2^62 + leaps`; the offset back
  /// out. The exact leap count shifts the conversion by seconds at most,
  /// and both ends convert the same timestamp, so agreement never depends
  /// on it — only alignment with real time does, and the acceptance
  /// window absorbs it.
  static let tai64Offset: UInt64 = (1 << 62) + 37

  /// The current rotation hour.
  public static func hour(at date: Date = Date()) -> UInt64 {
    UInt64(date.timeIntervalSince1970) / 3600
  }

  /// The hour a handshake initiation's TAI64N timestamp falls in, or nil
  /// when it is malformed. Conversion is deterministic — the same bytes
  /// yield the same hour on both ends, which is the whole point.
  public static func hour(ofTimestamp timestamp: Data) -> UInt64? {
    guard timestamp.count == 12 else { return nil }
    let seconds = timestamp.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    guard seconds > tai64Offset else { return nil }
    return (seconds - tai64Offset) / 3600
  }

  /// The hours whose keys a responder accepts: the current one and the
  /// one before. A timestamp older than that is a replay or a clock too
  /// broken to peer with; newer is the same shape of wrong.
  public static func acceptanceWindow(at date: Date = Date()) -> ClosedRange<UInt64> {
    let current = UInt64(date.timeIntervalSince1970) / 3600
    return current > 0 ? (current - 1)...current : current...current
  }
}
