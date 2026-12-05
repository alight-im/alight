import TarwinPower
import TarwinPowerKernel
import TarwinPowerNetWake

// The composition boundary of kernel-matched packet wake. PW-145 lends a
// whole-sleep dispatcher the wake-source space's pinned registry and rollback
// scratch; this object is that dispatcher for a pinned `PacketWakeBindingSet`.
// It also supplies the worker tap's packet-match closure itself, so the match
// is made through `KernelWakeSourceSpace.withRegistry` rather than through a
// composition-local copy of the registry locking rule.

/// One pinned kernel wake-source space and packet-wake binding table joined
/// for system sleep. Both objects remain owned and pinned by the composition;
/// this value adds no storage of theirs and allocates nothing.
@safe
public struct KernelPacketWakeDispatcher: ~Copyable, @unchecked Sendable {
  private let space: UnsafePointer<KernelWakeSourceSpace>
  private let bindings: UnsafeMutablePointer<PacketWakeBindingSet>

  /// `space` and `bindings` are pinned for the life of the dispatcher. The
  /// composition adds and removes devices in `bindings` only outside a sleep
  /// transition, ordered with the serialized arming and disarming passes here.
  // Invariant: the caller's pinning promise above, taken once. Every registry
  // or binding mutation these methods make runs through `space`'s lock.
  public init(
    space: UnsafePointer<KernelWakeSourceSpace>,
    bindings: UnsafeMutablePointer<PacketWakeBindingSet>
  ) {
    unsafe self.space = space
    unsafe self.bindings = bindings
  }

  /// Arm every enabled registration of one admitted sleep. Network patterns
  /// whose devices are in the binding table attach their device worker taps;
  /// every other source goes to the board's `armOther` operation. A refusal
  /// rolls the armed prefix back in reverse order with the same routing.
  ///
  /// `kick` and `woke` are retained by the worker taps for the length of the
  /// sleep, exactly as in `PacketWakeBindingSet.armForSleep`. The packet-match
  /// closure is not a parameter: it is supplied here and enters the pinned
  /// wake-source space under its lock for the device the table names.
  // Invariant: `space` and `bindings` are the pinned objects of `init`. The
  // match closure copies only the immutable pointer to `space`; it never
  // retains registry or scratch storage lent for this one pass.
  @discardableResult
  public func armForSleep(
    token: UInt64,
    kick: @escaping () -> Void,
    woke: ((WakeEvent) -> Void)? = nil,
    armOther: (WakeSource, UInt64) -> Bool,
    disarmOther: (WakeSource, UInt64) -> Void
  ) -> Bool {
    let space = unsafe self.space
    let bindings = unsafe self.bindings
    return unsafe space.pointee.armForSleep(token: token) { registry, scratch, sleep in
      unsafe bindings.pointee.armForSleep(
        registry: &registry,
        token: sleep,
        scratch: scratch,
        kick: kick,
        match: { device, packetSleep, count, byteAt in
          unsafe space.pointee.withRegistry { live in
            live.matchPacket(device: device, token: packetSleep, count: count, byteAt: byteAt)
          }
        },
        woke: woke,
        armOther: armOther,
        disarmOther: disarmOther)
    }
  }

  /// Disarm exactly what one sleep still has armed, with network patterns
  /// routed through their device bindings and every other source routed to
  /// the board operation. False means some platform operation is still owed
  /// to the serialized recovery path.
  // Invariant: as for `armForSleep`; the registry borrow ends before this
  // method returns and is never retained by the binding table.
  @discardableResult
  public func disarmForSleep(
    token: UInt64,
    disarmOther: (WakeSource, UInt64) -> Bool
  ) -> Bool {
    let space = unsafe self.space
    let bindings = unsafe self.bindings
    return unsafe space.pointee.withRegistry { registry in
      unsafe bindings.pointee.disarmForSleep(
        registry: &registry,
        token: token,
        disarmOther: disarmOther)
    }
  }
}
