import TarwinPower
import TarwinSync

/// The wake-source registry in storage the composition pins for the
/// kernel's life. Reached only through the space, under its lock.
public struct KernelWakeSourceState: ~Copyable {
  var registry: WakeSourceRegistry
  public init(registry: consuming WakeSourceRegistry) { self.registry = registry }
}

/// The kernel's owner of the wake-source registry (Tarwin §26.2). Drivers
/// declare wake events to the power service (DeviceKit.md section 16.4);
/// the service carries the declarations through its `Power` resource
/// (decision PW-114), and the composition's sleep path arms the registry's
/// selected sources through `withRegistry`. Process teardown calls
/// `processExited` for every process, so a dead owner's declarations never
/// arm a later sleep.
///
/// One spin lock covers the registry. It is taken with nothing else held,
/// and nothing is called under it: interrupt activation and packet matching
/// are direct-index or device-chain operations of the same serialization.
@safe
public struct KernelWakeSourceSpace: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelWakeSourceState>
  private let lock = KernelSpinLock()

  /// `state` is pinned for the life of the space and reached only through
  /// it.
  // Invariant: The caller's promise above, taken once.
  public init(state: UnsafeMutablePointer<KernelWakeSourceState>) {
    unsafe self.state = state
  }

  /// The registry with the lock held. The sleep path arms and disarms here;
  /// a network receive path matches an armed packet here; a device interrupt
  /// activates here. The body must not sleep or reenter the space.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  public func withRegistry<R>(_ body: (inout WakeSourceRegistry) -> R) -> R {
    lock.lock()
    let result = unsafe body(&state.pointee.registry)
    lock.unlock()
    return result
  }

  /// Register one declared source. Zero when the fixed table is full or the
  /// shape is not the kind's (a network pattern must have a pattern; the
  /// other kinds must not; device-originated kinds must name a device).
  public func register(
    owner: UInt64, device: UInt64, kind: WakeSourceKind, pattern: WakePattern?
  ) -> UInt64 {
    withRegistry { $0.register(owner: owner, device: device, kind: kind, pattern: pattern) }
  }

  /// Remove one registration while the machine is running. The answer says
  /// whether it was another owner's or missing, or is armed for a sleep whose
  /// resume has not drained.
  public func unregister(owner: UInt64, id: UInt64) -> WakeSourceChange {
    withRegistry { $0.unregisterChange(owner: owner, id: id) }
  }

  /// The owner-side enable of future arming, with the same refusal kinds as
  /// `unregister`.
  public func setEnabled(owner: UInt64, id: UInt64, enabled: Bool) -> WakeSourceChange {
    withRegistry { $0.setEnabledChange(owner: owner, id: id, enabled: enabled) }
  }

  /// The power service's selection of future arming. The change is refused
  /// while the source is armed or once it no longer exists.
  public func setSelected(id: UInt64, selected: Bool) -> WakeSourceChange {
    withRegistry { $0.setSelectedChange(id: id, selected: selected) }
  }

  public func source(id: UInt64) -> WakeSource? {
    withRegistry { $0.source(id: id) }
  }

  /// One page of live registrations, oldest first; nil for a stale cursor.
  public func sources(
    after cursor: UInt64, limit: Int, yield: (WakeSource) -> Void
  ) -> UInt64? {
    withRegistry { $0.sources(after: cursor, limit: limit, yield) }
  }

  /// The process exited: its declarations go. Registrations already armed
  /// for the current sleep retire when platform disarm succeeds, as the
  /// registry's contract requires.
  public func processExited(_ owner: UInt64) {
    withRegistry { $0.dropProcess(owner) }
  }
}
