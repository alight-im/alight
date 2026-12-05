import TarwinPower
import TarwinSync

/// The wake-source registry in storage the composition pins for the
/// kernel's life. Reached only through the space, under its lock.
// Invariant: the caller's pinning promise above, taken once; the scratch
// buffer is read and written only under the space's lock.
@safe
public struct KernelWakeSourceState: ~Copyable {
  var registry: WakeSourceRegistry
  /// Pinned rollback storage for `armForSleep`. It is kernel scratch, not a
  /// registration: while it has fewer words than the registry's live count
  /// arming refuses before the first platform operation.
  var scratch: UnsafeMutableBufferPointer<UInt64>
  public init(
    registry: consuming WakeSourceRegistry, scratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    self.registry = registry
    self.scratch = scratch
  }
}

/// The kernel's owner of the wake-source registry (Tarwin §26.2). Drivers
/// declare wake events to the power service (DeviceKit.md section 16.4);
/// the service carries the declarations through its `Power` resource
/// (decision PW-114). `Power.sleep` arms and disarms the registry's selected
/// sources here, invoking the composition's board operation for each one
/// (decision PW-118). Process teardown calls `processExited` for every
/// process, so a dead owner's declarations never arm a later sleep.
///
/// One spin lock covers the registry. Registration and interrupt/packet
/// activation paths take it with nothing else held. The synchronous sleep
/// path takes it inside the power lock (itself inside the power-policy lock),
/// so no wake-source operation may acquire either outer lock. Sleep arming
/// invokes the board's per-source operations under it, as
/// `WakeSourceRegistry.armForSleep` and `disarmForSleep` define: those
/// operations never reenter this space or acquire the outer power locks.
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

  /// Arm one admitted suspend token through a whole-registry composition.
  /// `operation` runs under the registry lock with the registry and the
  /// rollback scratch pinned in this space, so a dispatcher such as a fixed
  /// packet-wake device table can perform exactly one arming pass without
  /// owning a second copy of either. It receives the same token, so the
  /// composition cannot arm another sleep by mistake. It must not retain the
  /// scratch, sleep or reenter this space.
  // Invariant: `state` is the pinned state; the lock makes registry and
  // scratch access exclusive. `scratch` is pinned with the state.
  public func armForSleep(
    token: UInt64,
    through operation: (inout WakeSourceRegistry, UnsafeMutableBufferPointer<UInt64>, UInt64) -> Bool
  ) -> Bool {
    lock.lock()
    let scratch = unsafe state.pointee.scratch
    let result = unsafe operation(&state.pointee.registry, scratch, token)
    lock.unlock()
    return result
  }

  /// Arm every enabled live registration for one admitted suspend token.
  /// The board's per-source operations run under the registry lock because
  /// that lock is the registry serialization `WakeSourceRegistry.armForSleep`
  /// requires; they are bounded register/timer operations and must not sleep
  /// or reenter this space. A refusal rolls the armed prefix back before the
  /// first device of the power plane is touched.
  // Invariant: As for the whole-registry arming composition.
  public func armForSleep(
    token: UInt64,
    arm: (WakeSource, UInt64) -> Bool, disarm: (WakeSource, UInt64) -> Void
  ) -> Bool {
    armForSleep(token: token) { registry, scratch, sleep in
      registry.armForSleep(token: sleep, scratch: scratch, arm: arm, disarm: disarm)
    }
  }

  /// Disarm exactly what this suspend token still has armed. A platform
  /// refusal leaves that source marked so the serialized recovery path retries
  /// it rather than losing track of armed hardware.
  // Invariant: As for `withRegistry`.
  public func disarmForSleep(
    token: UInt64, disarm: (WakeSource, UInt64) -> Bool
  ) -> Bool {
    withRegistry { $0.disarmForSleep(token: token, disarm: disarm) }
  }

  /// The process exited: its declarations go. Registrations already armed
  /// for the current sleep retire when platform disarm succeeds, as the
  /// registry's contract requires.
  public func processExited(_ owner: UInt64) {
    withRegistry { $0.dropProcess(owner) }
  }
}
