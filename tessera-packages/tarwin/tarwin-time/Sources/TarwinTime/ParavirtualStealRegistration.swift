// Section 23.7 guest-side steal-time memory discovery and registration.
// aarch64 and rv64 use opposite ownership shapes for the same accounting
// facility:
//
//   aarch64 Arm DEN0057A PV_TIME_ST is a query made on the virtual CPU whose
//           record is needed. The hypervisor answers with that CPU's
//           intermediate-physical address; the memory itself is host supplied.
//   rv64    the guest supplies one naturally aligned record per hart through
//           the SBI STA extension's set-shared-memory call.
//
// Execution of HVC or ECALL remains architecture code. This surface validates
// machine shape and placement before the call, composes the exact register
// operands, makes at most one hypercall for one operation and preserves the
// completion evidence rather than interpreting failure into success.

/// The complete operands of the aarch64 PV_TIME_ST query. The function has
/// no input besides its SMCCC function identifier, so x1 is architecturally
/// zero rather than stale hypervisor-call state.
public struct ArmStealTimeQueryCall: Equatable, Sendable {
  public let x0, x1: UInt64

  @_semantics("tarwin.context.any")
  public init(x0: UInt64, x1: UInt64) {
    self.x0 = x0
    self.x1 = x1
  }
}

/// The host-supplied location of one aarch64 virtual CPU's stolen-time
/// record. DEN0057A guarantees sixteen meaningful bytes: revision and
/// attributes in the first eight bytes and the atomically stored stolen-time
/// count in the second. The composition still has to map the memory with the
/// architecture-required normal-cacheable inner-shareable attributes; this
/// value is placement evidence, not a mapping.
public struct ArmStealTimeRecordLocation: Equatable, Sendable {
  /// Bytes the hypervisor guarantees to maintain for one record.
  public static let meaningfulByteCount: UInt64 = 16

  /// Intermediate-physical address returned by PV_TIME_ST.
  public let intermediatePhysicalAddress: UInt64

  /// Validate the returned IPA against the machine's implemented IPA width.
  /// The stolen count is usable as one atomically stored UInt64 only when the
  /// record is eight-byte aligned, and the whole sixteen-byte meaningful
  /// extent must exist inside the implemented address width. A malformed
  /// answer is no placement evidence; it must never be partially mapped.
  @_semantics("tarwin.context.any")
  public init?(intermediatePhysicalAddress: UInt64, intermediatePhysicalBits: UInt8) {
    guard intermediatePhysicalBits < 64,
      intermediatePhysicalAddress >> UInt64(intermediatePhysicalBits) == 0,
      intermediatePhysicalAddress & 7 == 0,
      intermediatePhysicalAddress <= UInt64.max - (Self.meaningfulByteCount - 1)
    else { return nil }
    let last = intermediatePhysicalAddress + Self.meaningfulByteCount - 1
    guard last >> UInt64(intermediatePhysicalBits) == 0 else { return nil }
    self.intermediatePhysicalAddress = intermediatePhysicalAddress
  }
}

/// The stolen-time record belonging to one validated aarch64 virtual CPU.
/// The CPU identity is part of the value because PV_TIME_ST always answers
/// for the CPU executing the hypercall; a record must never be attributed to
/// another lane merely because the query happened to run there.
public struct ArmStealTimeRecordBinding: Equatable, Sendable {
  public let cpu: UInt64
  public let location: ArmStealTimeRecordLocation

  @_semantics("tarwin.context.any")
  public init(cpu: UInt64, location: ArmStealTimeRecordLocation) {
    self.cpu = cpu
    self.location = location
  }
}

/// The outcome of one aarch64 stolen-time discovery hypercall.
/// `.unavailable` and `.invalidCPU` occur before any hypercall; `.noConduit`
/// means the architecture wrapper could not issue HVC even though detection
/// evidence existed; `.refused` preserves the exact nonzero SMCCC completion;
/// and `.invalidLocation` preserves the exact host answer that did not form a
/// safe record placement. Only `.bound` supplies memory a composition may map.
public enum ArmStealTimeDiscoveryOutcome: Equatable, Sendable {
  case bound(ArmStealTimeRecordBinding)
  case unavailable
  case invalidCPU
  case noConduit
  case refused(UInt64)
  case invalidLocation(UInt64)
}

public enum ArmStealTimeDiscovery {
  /// The exact PV_TIME_ST encoding. The query is cheap to compose but must
  /// be executed on the virtual CPU whose record is being discovered.
  @_semantics("tarwin.context.any")
  public static func encoding() -> ArmStealTimeQueryCall {
    ArmStealTimeQueryCall(x0: ParavirtualGuestABI.armStealTime, x1: 0)
  }

  /// Discover the current virtual CPU's stolen-time record through the
  /// caller's SMCCC HVC wrapper. `cpu` is scheduler evidence for the CPU this
  /// code is running on and `cpuCount` is the admitted machine shape. Target
  /// validation deliberately precedes feature evidence, matching directed
  /// hints: machine-shape corruption is never hidden as an unavailable
  /// paravirtual facility.
  ///
  /// Positive steal-time detection is required before any hypercall. At most
  /// one HVC is made. The wrapper receives exactly x0 and x1 and returns
  /// x0...x3, or nil when the conduit itself is absent. Any negative int64
  /// completion is host refusal evidence in its exact word form; otherwise
  /// the answer is validated as an IPA before it becomes a binding.
  @_semantics("tarwin.context.any")
  public static func invokeForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64, intermediatePhysicalBits: UInt8,
    hypervisor: ParavirtualHypervisor?,
    hvc: (UInt64, UInt64) -> InlineArray<4, UInt64>?
  ) -> ArmStealTimeDiscoveryOutcome {
    guard cpuCount != 0, cpu < cpuCount else { return .invalidCPU }
    guard hypervisor?.stealTime == true else { return .unavailable }
    let call = encoding()
    guard let answer = hvc(call.x0, call.x1) else { return .noConduit }
    let word = answer[0]
    if Int64(bitPattern: word) < 0 { return .refused(word) }
    guard let location = ArmStealTimeRecordLocation(
      intermediatePhysicalAddress: word, intermediatePhysicalBits: intermediatePhysicalBits)
    else { return .invalidLocation(word) }
    return .bound(ArmStealTimeRecordBinding(cpu: cpu, location: location))
  }
}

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

/// The outcome of executing an already validated STA encoding. Validation
/// outcomes cannot occur here by construction, so callers composing their own
/// memory lifetime do not have to handle impossible cases or mistake them for
/// host evidence.
public enum Rv64StealTimeExecutionOutcome: Equatable, Sendable {
  case completed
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
      address >> UInt64(physicalBits) == 0, address & 63 == 0,
      address <= UInt64.max - UInt64(ParavirtualStealTime.recordSize - 1),
      (address + UInt64(ParavirtualStealTime.recordSize - 1)) >> UInt64(physicalBits) == 0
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

  /// Execute an already validated registration encoding through the caller's
  /// ECALL wrapper. This separation lets a composition finish all memory and
  /// CPU-shape validation before the one architectural mutation while still
  /// preserving the exact operands and nonzero completion evidence here.
  @_semantics("tarwin.context.any")
  public static func invoke(
    _ call: Rv64StealTimeRegistrationCall,
    ecall: (UInt64, UInt64, UInt64, UInt64, UInt64) -> (UInt64, UInt64)
  ) -> Rv64StealTimeExecutionOutcome {
    let result = ecall(call.a7, call.a6, call.a0, call.a1, call.a2)
    return result.0 == 0 ? .completed : .refused(result.0)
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
    switch invoke(call, ecall: ecall) {
    case .completed: return .completed
    case .refused(let error): return .refused(error)
    }
  }
}
