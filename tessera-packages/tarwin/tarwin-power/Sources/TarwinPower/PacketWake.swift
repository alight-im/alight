import Synchronization

/// What the receive path of a network device does about wake patterns
/// (Tarwin §26.2: "network packets matching registered wake patterns").
///
/// A device that matches patterns itself raises its wake interrupt and is
/// not watched. A device that cannot (most virtual and USB interfaces) stays
/// up while the machine sleeps, and the kernel matches what it receives:
/// that device has one `PacketWakeWatch` in pinned memory. While the machine
/// runs the watch is closed and a received packet costs one load. The sleep
/// path opens it with the token of the sleep once the device's patterns are
/// armed and closes it when they are disarmed.
public struct PacketWakeWatch: ~Copyable, Sendable {
  private let token = Atomic<UInt64>(0)
  private let matched = Atomic<UInt64>(0)
  private let passed = Atomic<UInt64>(0)

  public init() {}

  /// The sleep whose patterns are being matched, or zero.
  public var watching: UInt64 { token.load(ordering: .acquiring) }

  /// Start matching for the sleep `token`. False when a sleep is already
  /// being watched: its patterns were never disarmed.
  public func open(token sleep: UInt64) -> Bool {
    guard sleep != 0 else { return false }
    return token.compareExchange(expected: 0, desired: sleep, ordering: .acquiringAndReleasing)
      .exchanged
  }

  /// Stop matching for the sleep `token`. False when that sleep is not the
  /// one being watched.
  public func close(token sleep: UInt64) -> Bool {
    guard sleep != 0 else { return false }
    return token.compareExchange(expected: sleep, desired: 0, ordering: .acquiringAndReleasing)
      .exchanged
  }

  /// Packets that woke the machine, and packets received during a sleep
  /// that matched nothing.
  public var counts: (matched: UInt64, passed: UInt64) {
    (matched.load(ordering: .relaxed), passed.load(ordering: .relaxed))
  }

  /// One packet received by the watched device. With the watch closed
  /// nothing else is read. With it open, `match` is handed the token of the
  /// sleep and answers `WakeSourceRegistry.matchPacket` for the device and
  /// the packet, under the lock that serializes the registry; a packet that
  /// matches an armed pattern signals `gate` as a network-pattern wake, and
  /// `kick` is the gate's platform kick. The event is returned to the first
  /// packet that woke this sleep and to no other; the packet itself goes on
  /// to the network stack either way.
  @discardableResult
  public func received(
    gate: borrowing WakeGate, kick: () -> Void, match: (_ sleep: UInt64) -> WakeEvent?
  ) -> WakeEvent? {
    let sleep = token.load(ordering: .acquiring)
    guard sleep != 0 else { return nil }
    // A sleep that already has its wake needs no second one.
    guard gate.armed(sleep) else { return nil }
    guard let event = match(sleep) else {
      passed.add(1, ordering: .relaxed)
      return nil
    }
    guard event.cause == .networkPattern,
      gate.signal(sleep, cause: .networkPattern, kick: kick)
    else { return nil }
    matched.add(1, ordering: .relaxed)
    return event
  }
}
