/// Exact CNTKCTL_EL1 state of a lower-level aarch64 guest. The register has
/// two independently important contracts: bits zero, one, eight and nine are
/// the EL0 counter/timer access grants, while bits two through seven program
/// the architectural virtual-counter event stream. Hypervisor context
/// switching owns publication of the whole register; timer emulation must not
/// model the event bits as access policy or discard them as unused padding.
///
/// The architecture's low ten bits are the complete defined field used here.
/// Reserved machine bits are malformed state rather than state to preserve
/// hopefully. Future architectural fields must be admitted explicitly so
/// their behavior is implemented instead of copied blindly.
public struct ArmGuestCounterControlState: Equatable, Sendable {
  public static let physicalCounterAccess: UInt64 = 1 << 0
  public static let virtualCounterAccess: UInt64 = 1 << 1
  public static let eventStreamEnabled: UInt64 = 1 << 2
  public static let eventStreamOneToZero: UInt64 = 1 << 3
  public static let eventStreamBitMask: UInt64 = 0xf << 4
  public static let virtualTimerAccess: UInt64 = 1 << 8
  public static let physicalTimerAccess: UInt64 = 1 << 9
  public static let architecturalMask: UInt64 = 0x3ff

  /// Complete architectural low-field encoding.
  public let rawValue: UInt64

  /// Decode exact machine state, rejecting reserved bits. This is suitable
  /// for captured or migrated state whose malformed bits must be diagnosed
  /// rather than silently normalized.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~Self.architecturalMask == 0 else { return nil }
    self.rawValue = rawValue
  }

  /// Construct exact guest state from architectural fields. The user access
  /// grant uses the same bit positions as the four access bits in CNTKCTL;
  /// unrelated CNTHCTL virtualization controls in `ArmUserCounterAccess` are
  /// refused by requiring architectural exactness. `eventStreamBit` is the
  /// four-bit CNTVCT bit index selected by EVNTI.
  @_semantics("tarwin.context.any")
  public init?(
    userAccess: ArmUserCounterAccess,
    eventStreamEnabled: Bool,
    eventStreamTriggersOnOneToZero: Bool,
    eventStreamBit: UInt8
  ) {
    guard userAccess.isArchitecturallyExact, eventStreamBit < 16 else { return nil }
    rawValue = userAccess.rawValue
      | (eventStreamEnabled ? Self.eventStreamEnabled : 0)
      | (eventStreamTriggersOnOneToZero ? Self.eventStreamOneToZero : 0)
      | UInt64(eventStreamBit) << 4
  }

  @_semantics("tarwin.context.any")
  public var physicalCounterIsVisible: Bool { rawValue & Self.physicalCounterAccess != 0 }
  @_semantics("tarwin.context.any")
  public var virtualCounterIsVisible: Bool { rawValue & Self.virtualCounterAccess != 0 }
  @_semantics("tarwin.context.any")
  public var virtualTimerIsVisible: Bool { rawValue & Self.virtualTimerAccess != 0 }
  @_semantics("tarwin.context.any")
  public var physicalTimerIsVisible: Bool { rawValue & Self.physicalTimerAccess != 0 }

  @_semantics("tarwin.context.any")
  public var eventStreamIsEnabled: Bool { rawValue & Self.eventStreamEnabled != 0 }
  @_semantics("tarwin.context.any")
  public var eventStreamTriggersOnOneToZero: Bool {
    rawValue & Self.eventStreamOneToZero != 0
  }

  /// Four-bit virtual-counter bit index selected by EVNTI. It is
  /// architecturally impossible for this value to exceed fifteen in a valid
  /// state because every bit of the field is representable.
  @_semantics("tarwin.context.any")
  public var eventStreamCounterBit: UInt8 {
    UInt8((rawValue & Self.eventStreamBitMask) >> 4)
  }

  /// CNTFRQ_EL0 visibility follows the architecture exactly: it is visible
  /// when either counter read is enabled and has no independent grant bit.
  @_semantics("tarwin.context.any")
  public var frequencyIsVisible: Bool {
    physicalCounterIsVisible || virtualCounterIsVisible
  }

  /// Exact EL0 access grants encoded in this control state. CNTFRQ_EL0 is
  /// visible when either counter bit is present; that frequency rule is part
  /// of the architecture rather than an independent grant.
  @_semantics("tarwin.context.any")
  public var userAccess: ArmUserCounterAccess {
    ArmUserCounterAccess(rawValue: rawValue & ArmUserCounterAccess.validBits)
  }
}

/// Compose a complete CNTKCTL_EL1 write by replacing exactly the defined low
/// architectural field and preserving unowned high bits already present in
/// the machine register. The state is valid by construction, so no separate
/// admission result is needed.
@_semantics("tarwin.context.any")
public func armGuestCounterControlWriteValue(
  current: UInt64,
  state: ArmGuestCounterControlState
) -> UInt64 {
  (current & ~ArmGuestCounterControlState.architecturalMask) | state.rawValue
}

/// Whether two adjacent serialized virtual-counter observations contain
/// architectural event-stream evidence. The selected CNTVCT bit must change
/// in the direction selected by EVNTDIR; mere passage of time, a change in
/// any other bit, or a disabled stream is not observed evidence. The caller
/// supplies adjacent samples at its event quantization; the helper does not
/// invent events hidden inside an unobserved counter jump. The operation is
/// constant work and does not scan counter history.
@_semantics("tarwin.context.any")
public func armGuestCounterEventStreamObservedOutput(
  control: ArmGuestCounterControlState,
  previousVirtualCounter: UInt64,
  currentVirtualCounter: UInt64
) -> Bool {
  guard control.eventStreamIsEnabled else { return false }
  let bit = control.eventStreamCounterBit
  let previous = (previousVirtualCounter >> bit) & 1
  let current = (currentVirtualCounter >> bit) & 1
  guard previous != current else { return false }
  return control.eventStreamTriggersOnOneToZero ? previous == 1 : previous == 0
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_cntkctl")
  @_semantics("tarwin.context.any")
  private func readCNTKCTL() -> UInt64

  @_extern(c, "tarwin_aarch64_write_cntkctl")
  @_semantics("tarwin.context.any")
  private func writeCNTKCTL(_ value: UInt64)

  /// Capture complete CNTKCTL_EL1 state under the caller's serialized vCPU
  /// context boundary. Reserved machine bits refuse the state rather than
  /// becoming migration or context-switch evidence.
  @_semantics("tarwin.context.any")
  public func armCaptureGuestCounterControlState() -> ArmGuestCounterControlState? {
    ArmGuestCounterControlState(rawValue: readCNTKCTL())
  }

  /// Publish complete guest counter control state, preserving no host bits:
  /// CNTKCTL_EL1 is per-guest architectural context in this operation, so a
  /// partial merge would retain stale event-stream or access state from a
  /// previous resident context. Readback proves publication of the exact low
  /// architectural field.
  @_semantics("tarwin.context.any")
  public func armPublishGuestCounterControlState(_ state: ArmGuestCounterControlState) -> Bool {
    writeCNTKCTL(state.rawValue)
    return (readCNTKCTL() & ArmGuestCounterControlState.architecturalMask) == state.rawValue
  }
#endif
