// Section 23.7 guest side: per-virtual-CPU steal-time ownership. The record
// readers, discovery operations and registration operations are deliberately
// small architectural contracts; this file is the boundary that joins them
// without letting a composition attribute one CPU's record to another, read
// memory whose registration was never proven, or mistake Arm's absent
// preemption bit for evidence that the holder is running.
//
// A lane is CPU-local. Setup operations therefore take scheduler evidence for
// the CPU executing the registration or discovery hypercall, validate that
// identity before consulting feature evidence, and return a lane only after
// the architecture's exact completion evidence exists. The lane then owns the
// consistent-copy read and exposes preemption as tri-state evidence: x64 and
// SBI can answer running or preempted, while Arm DEN0057A has no such bit and
// answers unknown rather than a false negative.

/// What one steal-time record can prove about whether its virtual CPU is
/// running now. `unknown` means the architecture's record format carries no
/// preemption bit at all; it is not a torn read and not negative evidence.
public enum ParavirtualStealPreemption: Equatable, Sendable {
  case running
  case preempted
  case unknown
}

/// One consistent steal-time sample together with the CPU whose lane produced
/// it and the meaning its format can assign to the preemption payload. Keeping
/// all three together prevents two different misreadings: an Arm sample's
/// zero-filled payload position becoming false proof that the virtual CPU is
/// running, and one lane's evidence being applied to another CPU's lock owner.
public struct ParavirtualStealEvidence: Equatable, Sendable {
  /// Scheduler identity of the virtual CPU whose record supplied `sample`.
  public let cpu: UInt64
  public let sample: ParavirtualStealSample
  public let preemption: ParavirtualStealPreemption

  @_semantics("tarwin.context.any")
  public init(cpu: UInt64, sample: ParavirtualStealSample, preemption: ParavirtualStealPreemption) {
    self.cpu = cpu
    self.sample = sample
    self.preemption = preemption
  }
}

/// The proven steal-time record of one virtual CPU. `record` must remain
/// pinned, readable and registered or host-discovered for the lane's whole
/// lifetime; the unsafe initializer is where the composition makes that
/// memory-lifetime promise once. Construction validates machine shape and the
/// virtual alignment implied by the architecture's physical-placement rules.
/// The registration compositions also require exact virtual-to-physical
/// translation evidence before mutation; continuing translation stability and
/// pin lifetime remain the composition's unsafe memory invariant because a
/// lane cannot prove that the caller will not later remap or reuse the page.
@safe
public struct ParavirtualStealLane: Equatable, @unchecked Sendable {
  public let cpu: UInt64
  public let format: ParavirtualStealFormat
  public let record: UnsafeRawPointer

  /// The natural alignment the mapped virtual record must preserve. x64 and
  /// SBI registrations require a naturally aligned 64-byte physical record;
  /// page-based virtual mappings preserve alignment within the page offset,
  /// so every contract-valid physical record maps only to a 64-byte-aligned
  /// virtual record. Arm's host-supplied IPA is required to be eight-byte
  /// aligned.
  @_semantics("tarwin.context.any")
  public static func alignment(for format: ParavirtualStealFormat) -> UInt {
    format == .arm ? 8 : 64
  }

  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpu: UInt64, cpuCount: UInt64, format: ParavirtualStealFormat,
    record: UnsafeRawPointer
  ) {
    guard cpuCount != 0, cpu < cpuCount else { return nil }
    let alignment = Self.alignment(for: format)
    guard UInt(bitPattern: record) & (alignment - 1) == 0 else { return nil }
    self.cpu = cpu
    self.format = format
    unsafe self.record = unsafe record
  }

  /// Lane identity equality includes the exact record pointer: two lanes with
  /// the same CPU number but different memory are different ownership
  /// evidence, because only one registered mapping can be the host contract.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    let sameRecord = unsafe (left.record == right.record)
    return left.cpu == right.cpu && left.format == right.format && sameRecord
  }

  /// Read one consistent sample from this CPU's own record. Nil is transient
  /// or corruption no-evidence exactly as in `ParavirtualStealTime.read`; the
  /// lane never substitutes a previous sample or a zero total.
  @_semantics("tarwin.context.any")
  public func sample(barrier: () -> Void) -> ParavirtualStealSample? {
    unsafe ParavirtualStealTime.read(record, format: format, barrier: barrier)
  }

  /// Read the record once and expose both accounting and preemption evidence
  /// with the format's exact meaning. A nil result means the sample itself
  /// was unavailable. On Arm the result is still useful for accounting, but
  /// its preemption half is explicitly `.unknown` because DEN0057A has no
  /// such payload bit.
  @_semantics("tarwin.context.any")
  public func evidence(barrier: () -> Void) -> ParavirtualStealEvidence? {
    guard let sample = sample(barrier: barrier) else { return nil }
    let preemption: ParavirtualStealPreemption
    switch format {
    case .arm:
      preemption = .unknown
    case .x64, .sbi:
      preemption = sample.preempted ? .preempted : .running
    }
    return ParavirtualStealEvidence(cpu: cpu, sample: sample, preemption: preemption)
  }
}

/// Why executing one x64 steal-time lane setup did not produce a lane. The
/// registration and CPU-shape cases are distinct so fallback selection never
/// hides machine corruption, and the exact MSR readback failure remains
/// visible. `.invalidRecord` means the caller's virtual mapping does not
/// satisfy the record alignment invariant; it is validated before the
/// architecture-specific mutation so it never leaves a hidden registration.
/// `.untranslatedRecord` and `.translationMismatch` are also pre-MSR proof
/// failures: the memory the guest would read is missing or is not the physical
/// record being registered.
public enum X64ParavirtualStealLaneOutcome: Equatable, Sendable {
  case bound(ParavirtualStealLane)
  case invalidCPU
  case unavailable
  case invalidPlacement
  case writeRefused
  case readbackUnavailable
  case readbackMismatch(UInt64)
  case invalidRecord
  case untranslatedRecord
  case translationMismatch(UInt64)
}

/// Why executing one rv64 steal-time lane setup did not produce a lane.
/// `.refused` preserves the exact nonzero SBI completion word. Translation
/// outcomes occur before any ECALL and mean the virtual memory being bound is
/// not proven to be the physical record whose address would be registered.
public enum Rv64ParavirtualStealLaneOutcome: Equatable, Sendable {
  case bound(ParavirtualStealLane)
  case invalidCPU
  case unavailable
  case invalidPlacement
  case refused(UInt64)
  case invalidRecord
  case untranslatedRecord
  case translationMismatch(UInt64)
}

/// Why executing one aarch64 steal-time discovery and mapping did not
/// produce a lane. Location and mapping failures preserve the IPA in whose
/// validation or translation they occurred.
public enum ArmParavirtualStealLaneOutcome: Equatable, Sendable {
  case bound(ParavirtualStealLane)
  case invalidCPU
  case unavailable
  case noConduit
  case refused(UInt64)
  case invalidLocation(UInt64)
  case unmapped(UInt64)
  case invalidMapping(UInt64)
}

/// Outcome of teardown evidence for a CPU-local registration. Only
/// `.completed` means the host can no longer write the record memory; every
/// other result leaves the memory pinned or makes unpinning uncertainty
/// explicit. A readback mismatch carries the exact architectural word read.
public enum X64ParavirtualStealTeardownOutcome: Equatable, Sendable {
  case completed
  case invalidCPU
  case writeRefused
  case readbackUnavailable
  case readbackMismatch(UInt64)
}

/// Outcome of rv64 steal-time teardown. Detection evidence is deliberately
/// unnecessary: teardown must remain possible while feature state is being
/// abandoned, and the all-ones disable address is architectural rather than a
/// probe of a facility.
public enum Rv64ParavirtualStealTeardownOutcome: Equatable, Sendable {
  case completed
  case invalidCPU
  case refused(UInt64)
}

public enum ParavirtualStealLanes {
  @_semantics("tarwin.context.any")
  private static func validCPU(_ cpu: UInt64, cpuCount: UInt64) -> Bool {
    cpuCount != 0 && cpu < cpuCount
  }

  /// Register and bind the x64 steal-time record of the virtual CPU executing
  /// this call. `address` is the guest-physical address of the same memory
  /// `record` addresses virtually, and `translate` is the architecture
  /// memory-management proof of that correspondence. Machine-shape validation
  /// precedes feature evidence; placement and memory-shape validation precede
  /// translation; a shape-valid record is translated exactly once before the
  /// MSR write. Exactly one write and, after it succeeds, exactly one readback
  /// are made. The lane exists only for `.completed` registration evidence and
  /// an aligned virtual record whose translation is exactly `address`.
  @_semantics("tarwin.context.any")
  @unsafe public static func x64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64, address: UInt64, physicalBits: UInt8,
    record: UnsafeRawPointer, hypervisor: ParavirtualHypervisor?,
    translate: (UnsafeRawPointer) -> UInt64?,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualStealLaneOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard hypervisor?.stealTime == true else { return .unavailable }
    guard let plan = X64ParavirtualRegistration.stealTime(
      address: address, physicalBits: physicalBits, hypervisor: hypervisor)
    else { return .invalidPlacement }
    guard let lane = unsafe ParavirtualStealLane(
      cpu: cpu, cpuCount: cpuCount, format: .x64, record: record)
    else { return .invalidRecord }
    guard let translated = unsafe translate(record) else { return .untranslatedRecord }
    guard translated == address else { return .translationMismatch(translated) }
    switch X64ParavirtualRegistrationExecution.invokeStealTime(
      plan, writeMSR: writeMSR, readMSR: readMSR)
    {
    case .completed:
      return .bound(lane)
    case .writeRefused: return .writeRefused
    case .readbackUnavailable: return .readbackUnavailable
    case .readbackMismatch(let value): return .readbackMismatch(value)
    }
  }

  /// Register and bind the rv64 SBI steal-time record of the hart executing
  /// this call. `translate` must prove that `record` is exactly the
  /// guest-physical `address` being registered; a shape-valid record is
  /// translated once before any ECALL so a pointer/address mismatch cannot
  /// become a hidden host registration. The ECALL closure receives exactly
  /// the extension, function, address and flag operands of the host contract.
  /// At most one ECALL is made, and its nonzero a0 completion is preserved
  /// rather than interpreted.
  @_semantics("tarwin.context.any")
  @unsafe public static func rv64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64, address: UInt64, physicalBits: UInt8,
    record: UnsafeRawPointer, hypervisor: ParavirtualHypervisor?,
    translate: (UnsafeRawPointer) -> UInt64?,
    ecall: (UInt64, UInt64, UInt64, UInt64, UInt64) -> (UInt64, UInt64)
  ) -> Rv64ParavirtualStealLaneOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard hypervisor?.stealTime == true else { return .unavailable }
    guard let call = Rv64StealTimeRegistration.encoding(
      address: address, physicalBits: physicalBits, hypervisor: hypervisor)
    else { return .invalidPlacement }
    guard let lane = unsafe ParavirtualStealLane(
      cpu: cpu, cpuCount: cpuCount, format: .sbi, record: record)
    else { return .invalidRecord }
    guard let translated = unsafe translate(record) else { return .untranslatedRecord }
    guard translated == address else { return .translationMismatch(translated) }
    switch Rv64StealTimeRegistration.invoke(call, ecall: ecall) {
    case .completed:
      return .bound(lane)
    case .refused(let error): return .refused(error)
    }
  }

  /// Discover, map and bind the host-supplied Arm PV_TIME record of the
  /// virtual CPU executing this call. `mapRecord` is invoked only after the
  /// hypervisor's IPA has been validated, exactly once, with that IPA. It
  /// must return a readable mapping of the sixteen meaningful record bytes or
  /// nil when no such mapping exists. The hypervisor is never asked again to
  /// compensate for a mapping failure.
  @_semantics("tarwin.context.any")
  @unsafe public static func armForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64, intermediatePhysicalBits: UInt8,
    hypervisor: ParavirtualHypervisor?,
    hvc: (UInt64, UInt64) -> InlineArray<4, UInt64>?,
    mapRecord: (UInt64) -> UnsafeRawPointer?
  ) -> ArmParavirtualStealLaneOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    switch ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: cpu, cpuCount: cpuCount,
      intermediatePhysicalBits: intermediatePhysicalBits,
      hypervisor: hypervisor, hvc: hvc)
    {
    case .bound(let binding):
      let ipa = binding.location.intermediatePhysicalAddress
      guard let record = unsafe mapRecord(ipa) else { return .unmapped(ipa) }
      guard let lane = unsafe ParavirtualStealLane(
        cpu: cpu, cpuCount: cpuCount, format: .arm, record: record)
      else { return .invalidMapping(ipa) }
      return .bound(lane)
    case .unavailable: return .unavailable
    case .invalidCPU: return .invalidCPU
    case .noConduit: return .noConduit
    case .refused(let completion): return .refused(completion)
    case .invalidLocation(let answer): return .invalidLocation(answer)
    }
  }

  /// Disable x64 steal-time registration on the virtual CPU executing this
  /// call and prove the MSR reads back exactly disabled. This operation is
  /// available without positive feature evidence because teardown also occurs
  /// while abandoning detection state. Only `.completed` permits the caller
  /// to unpin the record memory; write refusal, unavailable readback and
  /// mismatch all mean the host-write lifetime is unknown or continuing.
  @_semantics("tarwin.context.any")
  public static func teardownX64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualStealTeardownOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    let disable = X64ParavirtualRegistration.disableStealTime()
    guard writeMSR(disable.msr, disable.value) else { return .writeRefused }
    guard let readback = readMSR(disable.msr) else { return .readbackUnavailable }
    return readback == 0 ? .completed : .readbackMismatch(readback)
  }

  /// Disable the rv64 SBI steal-time record of the hart executing this call.
  /// Exactly one ECALL is made with the wide all-ones disable address. A
  /// nonzero SBI completion is preserved; there is no retry because teardown
  /// must not turn hypervisor refusal into memory-release evidence.
  @_semantics("tarwin.context.any")
  public static func teardownRv64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64,
    ecall: (UInt64, UInt64, UInt64, UInt64, UInt64) -> (UInt64, UInt64)
  ) -> Rv64ParavirtualStealTeardownOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    let call = Rv64StealTimeRegistration.disableEncoding()
    let result = ecall(call.a7, call.a6, call.a0, call.a1, call.a2)
    return result.0 == 0 ? .completed : .refused(result.0)
  }
}

/// The result of accounting one scheduler interval against a lane sample.
/// `.unavailable` means the record offered no consistent sample at this
/// accounting boundary; no interval was consumed. `.regressed` means the
/// host's lifetime total moved backwards, which is corruption of the record
/// contract. After regression the accountant remains terminally corrupted and
/// never turns later values into thread or steal time.
public enum ParavirtualStealAccountingOutcome: Equatable, Sendable {
  case accounted(ran: UInt64, stolen: UInt64)
  case unavailable
  case regressed(previous: UInt64, current: UInt64)
  case corrupted
}

/// Exact per-CPU steal-time accounting over a proven lane. Construction
/// samples the record once and treats that total as pre-accounting history,
/// so time stolen before the scheduler started this accountant is never
/// charged into it. Every later accounting boundary must supply a sample from
/// the same monotonic lifetime counter. Coarse host publications carry over
/// through `StealTimeAccrual`; torn reads are explicit unavailability; a
/// backwards total terminates the accounting epoch rather than wrapping into
/// an enormous false theft.
public struct ParavirtualStealAccountant: Sendable {
  private let lane: ParavirtualStealLane
  private var accrual: StealTimeAccrual
  private var newest: UInt64
  private var corrupted = false

  /// Start accounting at the lane's current lifetime total. Nil means the
  /// record had no consistent sample at the boundary, so there is no exact
  /// baseline and the caller must retry or decline paravirtual accounting.
  @_semantics("tarwin.context.any")
  public init?(lane: ParavirtualStealLane, barrier: () -> Void) {
    guard let evidence = lane.evidence(barrier: barrier) else { return nil }
    self.lane = lane
    accrual = StealTimeAccrual(stolen: evidence.sample.stolen)
    newest = evidence.sample.stolen
  }

  /// Account `elapsed` nanoseconds since the previous successful accounting
  /// boundary against one fresh sample from the lane this accountant was
  /// constructed with. The lane is retained precisely so a caller cannot
  /// accidentally continue one CPU's accounting epoch with another CPU's
  /// lifetime stolen total. `ran` is the part the running thread may be
  /// charged; `stolen` is the part no thread may be charged. A missing sample
  /// consumes nothing and returns `.unavailable`, making boundary uncertainty
  /// explicit instead of guessing how much of the interval belonged to which
  /// thread.
  @_semantics("tarwin.context.any")
  public mutating func account(
    elapsed: UInt64, barrier: () -> Void
  ) -> ParavirtualStealAccountingOutcome {
    guard !corrupted else { return .corrupted }
    guard let evidence = lane.evidence(barrier: barrier) else { return .unavailable }
    let current = evidence.sample.stolen
    guard current >= newest else {
      corrupted = true
      return .regressed(previous: newest, current: current)
    }
    newest = current
    let parts = accrual.account(elapsed: elapsed, stolen: current)
    return .accounted(ran: parts.ran, stolen: parts.stolen)
  }
}
