import TarwinNet
import TarwinPower

// A network device that cannot match wake patterns itself stays up while the
// machine sleeps, and the kernel matches what it receives (Tarwin §26.2,
// PW-105, PW-106). The network worker owns the receive path and offers every
// arriving interface unit to its ingress packet-filter site; this file puts
// the device's `PacketWakeWatch` behind that site for the length of a sleep.

/// The worker token of the wake tap. Hook point identifiers are positions in
/// the probe hook directory, far below it, and the two trace taps hold the
/// two tokens above it.
public let packetWakeHookToken = UInt64.max - 2

/// Answers `WakeSourceRegistry.matchPacket` for the worker's device and one
/// packet, under the lock that serializes the registry: the token of the
/// sleep, the packet's length and a reader of one of its bytes.
public typealias PacketWakeMatch =
  (_ sleep: UInt64, _ count: Int, _ byteAt: (Int) -> UInt8) -> WakeEvent?

extension NetWorker {
  /// Match what this interface receives against its device's wake patterns
  /// for the sleep `token`. The sleep path reaches this pair on the network
  /// task through the device's `PacketWakeDeviceBinding`: the registry arms
  /// and disarms every pattern registration, while the binding attaches this
  /// one device-wide tap for the first pattern and removes it with the last,
  /// so an interface of a running machine has no handler and pays nothing
  /// per packet.
  ///
  /// `watch` and `gate` are the device's watch and the sleep controller's
  /// gate in their pinned storage, `kick` is the gate's platform kick and
  /// `match` answers for the device's patterns. `woke`, when given, hears
  /// the one packet wake of this sleep (its source, owner and device), for
  /// the power service's attribution.
  ///
  /// The tap sits behind the filters the interface already has: a packet
  /// one of them drops or redirects was not received by anything and wakes
  /// nothing. A packet is matched as the interface unit the driver
  /// delivered, before reassembly or splitting, so a pattern's offset counts
  /// from that unit's first byte. The tap never consumes a packet.
  ///
  /// False, changing nothing, when `token` is zero, the worker refuses the
  /// attachment (its bound is reached, or a sleep is already tapped) or the
  /// watch is open for another sleep. The device's patterns are then not
  /// armed and the sleep path must treat them so.
  @discardableResult
  public func beginPacketWake(
    sleep token: UInt64, watch: UnsafePointer<PacketWakeWatch>, gate: UnsafePointer<WakeGate>,
    kick: @escaping () -> Void, match: @escaping PacketWakeMatch,
    woke: ((WakeEvent) -> Void)? = nil
  ) -> Bool {
    guard token != 0 else { return false }
    let attached = attachPacketFilter(hookToken: packetWakeHookToken, direction: .ingress) {
      context in
      let event = watch.pointee.received(gate: gate.pointee, kick: kick) { sleep in
        match(sleep, Int(clamping: context.byteCount)) { index in
          // The pattern asks only for bytes inside the count it was given.
          UInt8(truncatingIfNeeded: context.read(at: UInt64(index), width: 1) ?? 0)
        }
      }
      if let event, let woke { woke(event) }
      return .pass
    }
    guard attached else { return false }
    guard watch.pointee.open(token: token) else {
      detachPacketFilter(hookToken: packetWakeHookToken)
      return false
    }
    return true
  }

  /// Stop matching for the sleep `token`: the device's patterns are being
  /// disarmed. Called on the network task, so no packet is being matched
  /// when it returns. False, changing nothing, when `watch` is not open for
  /// that sleep.
  @discardableResult
  public func endPacketWake(sleep token: UInt64, watch: UnsafePointer<PacketWakeWatch>) -> Bool {
    guard watch.pointee.close(token: token) else { return false }
    detachPacketFilter(hookToken: packetWakeHookToken)
    return true
  }
}
