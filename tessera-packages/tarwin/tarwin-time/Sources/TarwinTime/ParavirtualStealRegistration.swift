// Section 23.7 guest-side steal-time registration for rv64 SBI. The guest
// supplies one naturally aligned 64-byte record per hart through the STA
// extension's set-shared-memory call. Execution of ECALL remains architecture
// code; this surface validates placement before the call, composes the exact
// register operands and preserves the completion evidence.
//
// The SBI call carries a wide physical address as a0/a1 plus flags in a2.
// Tarwin's current machine contract has a zero high half and zero flags;
// nonzero values are malformed input, never silently truncated.

/// The complete operands of one rv64 SBI steal-time registration ECALL.
public struct Rv64StealTimeRegistrationCall: Equatable, Sendable {
  public let a7, a6, a0, a1, a2: UInt64

  @_semantics("tarwin.context.any")
  public init(a7: UInt64, a6: UInt64, a0: UInt64, a1: UInt64, a2: UInt64) {
    self.a7 = a7
    self.a6 = a6
    self.a0 = a0
    self.a1 = a1
    self.a2 = a2
  }
}

/// The outcome of one registration attempt. `.invalidPlacement` means no
/// hypercall was made because the guest-memory record could not satisfy the
/// contract; `.unavailable` means detection supplied no positive steal-time
/// evidence and again no hypercall was made.
public enum Rv64StealTimeRegistrationOutcome: Equatable, Sendable {
  case completed
  case unavailable
  case invalidPlacement
  /// The SBI error word returned in a0. Nonzero completion is evidence for
  /// the caller's fallback, never success by interpretation.
  case refused(UInt64)
}

public enum Rv64StealTimeRegistration {
  /// Validate and encode registration of one hart's 64-byte record. Positive
  /// steal-time evidence is required. The record must be naturally 64-byte
  /// aligned and inside the machine's implemented physical-address width.
  @_semantics("tarwin.context.any")
  public static func encoding(
    address: UInt64, physicalBits: UInt8, hypervisor: ParavirtualHypervisor?
  ) -> Rv64StealTimeRegistrationCall? {
    guard hypervisor?.stealTime == true, physicalBits < 64,
      address >> UInt64(physicalBits) == 0, address & 63 == 0
    else { return nil }
    return Rv64StealTimeRegistrationCall(
      a7: ParavirtualGuestABI.sbiStealTime, a6: 0, a0: address, a1: 0, a2: 0)
  }

  /// The extension's disable encoding. Both address halves are all ones;
  /// teardown remains available even if feature evidence is being abandoned.
  @_semantics("tarwin.context.any")
  public static func disableEncoding() -> Rv64StealTimeRegistrationCall {
    Rv64StealTimeRegistrationCall(
      a7: ParavirtualGuestABI.sbiStealTime, a6: 0, a0: .max, a1: .max, a2: 0)
  }

  /// Register one hart's record through the caller's ECALL wrapper. At most
  /// one call is made; invalid placement or absent detection evidence makes
  /// none. The closure receives the exact extension, function, address and
  /// flag operands and returns SBI's a0/a1 completion pair.
  @_semantics("tarwin.context.any")
  public static func invoke(
    address: UInt64, physicalBits: UInt8, hypervisor: ParavirtualHypervisor?,
    ecall: (UInt64, UInt64, UInt64, UInt64, UInt64) -> (UInt64, UInt64)
  ) -> Rv64StealTimeRegistrationOutcome {
    guard hypervisor?.stealTime == true else { return .unavailable }
    guard let call = encoding(
      address: address, physicalBits: physicalBits, hypervisor: hypervisor)
    else { return .invalidPlacement }
    let result = ecall(call.a7, call.a6, call.a0, call.a1, call.a2)
    return result.0 == 0 ? .completed : .refused(result.0)
  }
}
