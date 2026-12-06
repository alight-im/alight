/// User visibility of the x64 timestamp counter in Tarwin's fixed long-mode
/// host regime. CR4.TSD is one architectural inverse grant: when it is clear,
/// architecturally present timestamp-counter instructions execute at every
/// privilege level; when it is set, they are privileged. x64 has no independent
/// user grants for a physical counter, a
/// virtual counter or timer programming, and no architectural user write of
/// the counter. Frequency discovery, cross-CPU synchronization evidence,
/// ordering fences and conversion to Tarwin Monotonic time therefore remain
/// tarwin-time composition responsibilities rather than bits this type invents.
public enum X64UserCounterAccess: UInt8, Equatable, Sendable {
  /// Timestamp-counter instructions raise #GP outside privilege level zero.
  case disabled = 0
  /// RDTSC executes in user code, as does RDTSCP on a machine that separately
  /// enumerates that instruction. This is the architectural access
  /// needed by Tarwin §17.1's process-visible monotonic counter once the
  /// machine's invariant-and-synchronized TSC evidence has been admitted.
  case timestampCounter = 1

  /// The ordinary process grant. It is deliberately only the timestamp
  /// counter: x64 timer programming through the local APIC and TSC-deadline
  /// MSR is always supervisor state.
  public static let processMonotonicCounter: Self = .timestampCounter
}

/// CR4 bit 2, Timestamp Disable. The bit is an inverse grant and is the only
/// CR4 field this surface owns.
public enum X64CounterControl {
  public static let timestampDisableBit: UInt64 = 1 << 2
}

/// Compose a complete CR4 write by replacing exactly the owned TSD bit.
/// Every other control bit keeps its owner and value. The operation is total
/// because the strongly typed access has no reserved representation; machine
/// feature admission is a separate proof and never silently widened here.
@_semantics("tarwin.context.any")
public func x64CounterControlWriteValue(
  current: UInt64, access: X64UserCounterAccess
) -> UInt64 {
  switch access {
  case .disabled:
    return current | X64CounterControl.timestampDisableBit
  case .timestampCounter:
    return current & ~X64CounterControl.timestampDisableBit
  }
}

/// Whether admitted CPU evidence permits the requested user counter access.
/// Disabling user access is always safe once a timestamp counter exists. The
/// process-visible grant additionally requires the invariant TSC: without it
/// a process can observe frequency changes or counter behavior that Tarwin's
/// monotonic clock contract does not admit. This predicate does not prove
/// package- or machine-wide synchronization; boot composition must still
/// intersect that evidence before exposing the counter as Monotonic time.
@_semantics("tarwin.context.any")
public func x64UserCounterAccessPermitted(
  _ access: X64UserCounterAccess, features: X64TargetFeatures
) -> Bool {
  guard features.timestampCounter else { return false }
  switch access {
  case .disabled:
    return true
  case .timestampCounter:
    return features.invariantCounter
  }
}
