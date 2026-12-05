/// Lower-exception-level counter and timer access in the fixed Tarwin host
/// regime. With HCR_EL2.E2H and TGE both set, CNTHCTL_EL2 rather than
/// CNTKCTL_EL1 controls EL0 architectural timer state. These are the exact
/// access grants in that regime: bits zero and one control reads of the
/// physical and virtual counters (and, when either is granted, CNTFRQ_EL0),
/// while bits eight and nine control the virtual and physical timer register
/// frames. Other CNTHCTL fields belong to virtualization features outside the
/// user-access grant and are preserved by publication rather than rewritten.
public struct ArmUserCounterAccess: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// EL0 may read CNTPCT_EL0. This is an exact architectural capability, not
  /// the monotonic-clock grant: Tarwin's process clock is the virtual counter.
  public static let physicalCounter = Self(rawValue: 1 << 0)
  /// EL0 may read CNTVCT_EL0. This is the grant required by Tarwin §17.1's
  /// process-visible monotonic counter.
  public static let virtualCounter = Self(rawValue: 1 << 1)
  /// EL0 may use the virtual timer registers.
  public static let virtualTimer = Self(rawValue: 1 << 8)
  /// EL0 may use the physical timer registers.
  public static let physicalTimer = Self(rawValue: 1 << 9)

  /// Every bit this type is permitted to publish. Other CNTHCTL bits are
  /// feature controls owned elsewhere and are never inferred zero here.
  public static let validBits: UInt64 = (1 << 0) | (1 << 1) | (1 << 8) | (1 << 9)

  /// The ordinary process grant: the virtual counter and its frequency, with
  /// no timer-programming capability. Granting either counter also makes
  /// CNTFRQ_EL0 visible, as the architecture requires for clock conversion.
  public static let processMonotonicCounter: Self = [.virtualCounter]

  @_semantics("tarwin.context.any")
  public var isArchitecturallyExact: Bool { rawValue & ~Self.validBits == 0 }
}

/// Compose a complete CNTHCTL_EL2 write by replacing only the four EL0
/// counter/timer access bits. Returns nil when `access` carries any bit
/// outside that owned field, so an invalid grant cannot be silently masked
/// into a different machine state. The unchanged suffix preserves optional
/// virtualization controls exactly as platform composition programmed them.
@_semantics("tarwin.context.any")
public func armCounterControlWriteValue(current: UInt64, access: ArmUserCounterAccess) -> UInt64? {
  guard access.isArchitecturallyExact else { return nil }
  return (current & ~ArmUserCounterAccess.validBits) | access.rawValue
}

/// The signed CNTVOFF_EL2 value as a bit-exact two's-complement word. Every
/// bit pattern is architecturally meaningful. In Tarwin's fixed E2H+TGE host
/// regime direct EL2 and EL0 counter reads do not apply this guest
/// virtualization offset, so the process-visible virtual counter is already
/// the host monotonic time base. The primitive exists for exact admission and
/// machine-state ownership, not because a zero value is needed for §17.1 in
/// that regime.
public struct ArmVirtualCounterOffset: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public init(signed value: Int64) { rawValue = UInt64(bitPattern: value) }

  @_semantics("tarwin.context.any")
  public var signed: Int64 { Int64(bitPattern: rawValue) }

  public static let zero = Self(signed: 0)
}
