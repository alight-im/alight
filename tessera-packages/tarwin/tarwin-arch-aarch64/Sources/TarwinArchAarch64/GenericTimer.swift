/// CNTHP_CTL_EL2, the EL2 physical timer control used by Tarwin's VHE host
/// kernel. Bits 0 and 1 are the writeable enable and interrupt-mask controls;
/// bit 2 is the read-only architectural interrupt-status fact. Every other
/// bit is reserved and rejected rather than carried into an unknown future
/// timer state.
public struct ArmEL2PhysicalTimerControl: Equatable, Sendable {
  public static let enable: UInt64 = 1
  public static let interruptMasked: UInt64 = 2
  public static let interruptStatus: UInt64 = 4
  public static let knownBits: UInt64 = 7

  public let rawValue: UInt64

  /// Decode a read control register. Reserved bits make the value unusable as
  /// timer policy because silently preserving them would invent state the CPU
  /// did not architecturally promise.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~Self.knownBits == 0 else { return nil }
    self.rawValue = rawValue
  }

  /// Construct the exact write value for one timer. ISTATUS is not a write
  /// control and is therefore never set here.
  @_semantics("tarwin.context.any")
  public init(enable: Bool, interruptMasked: Bool) {
    rawValue = (enable ? Self.enable : 0) | (interruptMasked ? Self.interruptMasked : 0)
  }

  @_semantics("tarwin.context.any")
  public var enabled: Bool { rawValue & Self.enable != 0 }
  @_semantics("tarwin.context.any")
  public var interruptIsMasked: Bool { rawValue & Self.interruptMasked != 0 }
  @_semantics("tarwin.context.any")
  public var interruptIsAsserted: Bool { rawValue & Self.interruptStatus != 0 }
}
