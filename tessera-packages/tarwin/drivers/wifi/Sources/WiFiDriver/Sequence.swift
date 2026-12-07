// Sequence-number allocation for non-QoS 802.11 traffic.

import Synchronization

/// The station's one sequence-number space for management and non-QoS data
/// frames. 802.11 gives non-QoS traffic a global counter rather than one
/// independent counter per producer. Scanning, authentication, EAPOL and
/// network data must therefore allocate from the same object, or frames of
/// the two halves can collide in the receiver's duplicate detection window.
///
/// The counter is lock-protected because ring wakeups and MLME input can be
/// serialized with each other while still arriving on different tasks. The
/// first number after initialization is one; wrapping is exact modulo 4096,
/// as sequence-control evidence requires.
public final class WiFiSequenceNumbers: @unchecked Sendable {
  private let value: Mutex<UInt16>

  /// A counter whose first allocation is one.
  public init() { value = Mutex(0) }

  /// A counter whose first allocation is `start + 1` modulo 4096. Nil when
  /// `start` is not sequence-number evidence.
  public init?(start: UInt16) {
    guard start < 4096 else { return nil }
    value = Mutex(start)
  }

  /// The next sequence number, incrementing before use exactly as the
  /// MLME's original counter did.
  public func next() -> UInt16 {
    value.withLock { value in
      value = (value + 1) & 4095
      return value
    }
  }
}
