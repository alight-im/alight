// Section 23.7 guest side: per-virtual-CPU ownership of the x64 paravirtual
// clock records. The MSR registration operations in `ParavirtualWallClock`
// are exact wire operations, but a clock is not correct until the registered
// memory is bound to the CPU whose scaling record it is and remains pinned
// for the host-write lifetime. This file joins those facts without moving
// RDMSR/WRMSR or the architectural counter read out of architecture code.
//
// The ownership split mirrors the hardware contract:
//   wall clock    one global boot UTC publication record
//   system time   one 32-byte scaling record per virtual CPU
//
// Setup validates scheduler CPU evidence, feature evidence, physical
// placement, virtual memory shape and exact virtual-to-physical translation
// evidence before either architectural write. A lane is returned only after
// exact enabled readback. Teardown of a system
// time registration likewise requires exact disabled readback before the
// caller may unpin memory; the wall-clock MSR is a one-shot publication
// trigger and has no architectural disable operation to imitate.

/// The proven memory binding of the global x64 paravirtual wall-clock record.
/// The record is not CPU-local, but it is still host-written guest memory:
/// construction is the composition's single promise that the virtual pointer
/// addresses the registered physical record and remains pinned for as long
/// as the publication may be read.
@safe
public struct X64ParavirtualWallClockBinding: Equatable, @unchecked Sendable {
  /// The twelve-byte wall-clock record in guest memory.
  public let record: UnsafeRawPointer

  /// Bind one wall-clock record. The MSR contract requires four-byte
  /// alignment; the virtual mapping of a contract-valid physical record
  /// preserves that alignment. The unsafe initializer is where the caller
  /// vouches for the physical/virtual correspondence and pin lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(record: UnsafeRawPointer) {
    guard UInt(bitPattern: record) & 3 == 0 else { return nil }
    unsafe self.record = unsafe record
  }

  /// Binding equality includes the exact record pointer. Another allocation
  /// with the same bytes is different ownership evidence because only one
  /// mapping is the host publication contract.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    unsafe (left.record == right.record)
  }

  /// Read one consistent wall-clock publication. Nil is the interface's
  /// never-published, mid-update or corrupted-record no-evidence result.
  @_semantics("tarwin.context.any")
  public func read(barrier: () -> Void) -> ParavirtualWallClockSample? {
    unsafe ParavirtualWallClock.read(record, barrier: barrier)
  }

  /// Compose wall-clock UTC evidence with an already proven scale/counter
  /// snapshot. The snapshot supplies the exact counter instant; this function
  /// never performs a second architectural counter sample that would decouple
  /// the UTC base from the clock origin.
  @_semantics("tarwin.context.any")
  public func utcSeed(
    snapshot: ParavirtualCounterSnapshot, barrier: () -> Void
  ) -> ParavirtualUTCSeed? {
    unsafe ParavirtualUTCSeed.read(wallClockRecord: record, snapshot: snapshot, barrier: barrier)
  }
}

/// The proven scaling-record binding of one x64 virtual CPU. Registration
/// writes are CPU-local, so a lane carries the CPU identity as part of the
/// clock evidence. The caller may use a machine-stable sample across CPUs;
/// without both stability bits the sample describes only this lane's CPU and
/// must not become the machine clock.
@safe
public struct X64ParavirtualClockLane: Equatable, @unchecked Sendable {
  /// Scheduler identity of the virtual CPU whose system-time MSR registered
  /// `record`.
  public let cpu: UInt64
  /// The 32-byte scaling record in guest memory.
  public let record: UnsafeRawPointer

  /// Bind one scaling record. Four-byte alignment is the MSR contract; the
  /// record's wider fields are x64 payload reads and do not impose a stronger
  /// architectural placement rule. The unsafe initializer is where the
  /// composition vouches that `record` translates to the registered physical
  /// address and stays pinned for the host-write lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(cpu: UInt64, cpuCount: UInt64, record: UnsafeRawPointer) {
    guard cpuCount != 0, cpu < cpuCount, UInt(bitPattern: record) & 3 == 0 else { return nil }
    self.cpu = cpu
    unsafe self.record = unsafe record
  }

  /// Lane equality includes CPU identity and exact memory ownership. Same
  /// CPU number through another record is different evidence and must not be
  /// substituted silently after migration, teardown or memory reuse.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    let sameRecord = unsafe (left.record == right.record)
    return left.cpu == right.cpu && sameRecord
  }

  /// Read one consistent copy of this lane's scaling record. Nil is transient
  /// or corruption no-evidence exactly as in `ParavirtualClock.read`.
  @_semantics("tarwin.context.any")
  public func sample(barrier: () -> Void) -> ParavirtualClockSample? {
    unsafe ParavirtualClock.read(record, barrier: barrier)
  }

  /// Pair this lane's scaling record with the architectural counter using the
  /// unchanged-scale rendezvous. The result carries machine-stability evidence
  /// separately, so a caller cannot mistake a per-vCPU sample for a machine
  /// clock merely because the read itself was consistent.
  @_semantics("tarwin.context.any")
  public func snapshot(
    hypervisor: ParavirtualHypervisor?, counter: () -> UInt64, barrier: () -> Void
  ) -> ParavirtualCounterSnapshot? {
    unsafe ParavirtualCounterSnapshot.read(
      clockRecord: record, hypervisor: hypervisor, counter: counter, barrier: barrier)
  }
}

/// The complete boot-CPU clock binding: the global wall-clock publication and
/// the boot virtual CPU's own scaling-record lane in one ownership result.
/// Keeping them together prevents a composition from treating a successful
/// wall publication and an unrelated scaling record as one registered clock.
public struct X64ParavirtualClockBinding: Equatable, @unchecked Sendable {
  public let wallClock: X64ParavirtualWallClockBinding
  public let lane: X64ParavirtualClockLane

  @_semantics("tarwin.context.any")
  public init(wallClock: X64ParavirtualWallClockBinding, lane: X64ParavirtualClockLane) {
    self.wallClock = wallClock
    self.lane = lane
  }
}

/// Why boot-CPU clock registration did not bind both records. Validation
/// cases occur before any MSR write, including translation proof that the
/// virtual memory the guest will read is exactly the physical record being
/// registered. Write-staging cases preserve that the wall publication and
/// system-time registration are separate operations; readback uncertainty is
/// explicit even after both writes completed.
public enum X64ParavirtualBootClockOutcome: Equatable, Sendable {
  case bound(X64ParavirtualClockBinding)
  case invalidCPU
  case unavailable
  case invalidPlacement
  case invalidWallClockRecord
  case invalidSystemTimeRecord
  case untranslatedWallClockRecord
  case wallClockTranslationMismatch(UInt64)
  case untranslatedSystemTimeRecord
  case systemTimeTranslationMismatch(UInt64)
  case wallClockWriteRefused
  case systemTimeWriteRefused
  case systemTimeReadbackUnavailable
  case systemTimeReadbackMismatch(UInt64)
}

/// Why a secondary-vCPU system-time registration did not bind a lane. This
/// form has no wall-clock stage because UTC-at-system-time-zero is global
/// boot evidence, not per-vCPU state to rewrite.
public enum X64ParavirtualClockLaneOutcome: Equatable, Sendable {
  case bound(X64ParavirtualClockLane)
  case invalidCPU
  case unavailable
  case invalidPlacement
  case invalidRecord
  case untranslatedRecord
  case translationMismatch(UInt64)
  case writeRefused
  case readbackUnavailable
  case readbackMismatch(UInt64)
}

/// Outcome of disabling one CPU's system-time registration. Only
/// `.completed` proves the host-write lifetime ended and therefore permits
/// the caller to unpin the scaling-record memory.
public enum X64ParavirtualClockTeardownOutcome: Equatable, Sendable {
  case completed
  case invalidCPU
  case writeRefused
  case readbackUnavailable
  case readbackMismatch(UInt64)
}

/// CPU-local registration, binding and teardown composition for x64
/// paravirtual clock records. Every operation is allocation-free and performs
/// at most the architectural MSR writes and readback its outcome names.
public enum ParavirtualClockLanes {
  @_semantics("tarwin.context.any")
  private static func validCPU(_ cpu: UInt64, cpuCount: UInt64) -> Bool {
    cpuCount != 0 && cpu < cpuCount
  }

  /// Register and bind the complete boot-CPU clock. Machine-shape validation
  /// precedes feature evidence; complete physical placement validation
  /// precedes memory-shape validation; both memory bindings are validated
  /// before the wall publication MSR is written. Execution then uses the
  /// established ordering: global wall publication first, this CPU's scaling
  /// registration second, exact enabled readback once.
  ///
  /// `wallClockAddress`/`systemTimeAddress` are the guest-physical addresses
  /// of the same memory pointed to by `wallClockRecord`/`systemTimeRecord`.
  /// `translate` is the architecture memory-management proof of that
  /// correspondence. Each record is translated at most once after shape
  /// validation and before either MSR write; a fully validated boot plan
  /// translates both exactly once. Continuing translation and pin
  /// lifetime remain the composition's unsafe memory invariant: registration
  /// cannot prove that a caller will not later remap or reuse the page.
  @_semantics("tarwin.context.any")
  @unsafe public static func bootX64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64,
    wallClockAddress: UInt64, systemTimeAddress: UInt64, physicalBits: UInt8,
    wallClockRecord: UnsafeRawPointer, systemTimeRecord: UnsafeRawPointer,
    hypervisor: ParavirtualHypervisor?,
    translate: (UnsafeRawPointer) -> UInt64?,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualBootClockOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard hypervisor?.clock == true else { return .unavailable }
    guard let plan = X64ParavirtualRegistration.clock(
      wallClockAddress: wallClockAddress, systemTimeAddress: systemTimeAddress,
      physicalBits: physicalBits, hypervisor: hypervisor)
    else { return .invalidPlacement }
    guard let wallClock = unsafe X64ParavirtualWallClockBinding(record: wallClockRecord)
    else { return .invalidWallClockRecord }
    guard let lane = unsafe X64ParavirtualClockLane(
      cpu: cpu, cpuCount: cpuCount, record: systemTimeRecord)
    else { return .invalidSystemTimeRecord }
    guard let translatedWallClock = unsafe translate(wallClockRecord)
    else { return .untranslatedWallClockRecord }
    guard translatedWallClock == wallClockAddress
    else { return .wallClockTranslationMismatch(translatedWallClock) }
    guard let translatedSystemTime = unsafe translate(systemTimeRecord)
    else { return .untranslatedSystemTimeRecord }
    guard translatedSystemTime == systemTimeAddress
    else { return .systemTimeTranslationMismatch(translatedSystemTime) }

    switch X64ParavirtualRegistrationExecution.invokeClock(
      plan, writeMSR: writeMSR, readMSR: readMSR)
    {
    case .completed:
      return .bound(X64ParavirtualClockBinding(wallClock: wallClock, lane: lane))
    case .wallClockWriteRefused: return .wallClockWriteRefused
    case .systemTimeWriteRefused: return .systemTimeWriteRefused
    case .systemTimeReadbackUnavailable: return .systemTimeReadbackUnavailable
    case .systemTimeReadbackMismatch(let value): return .systemTimeReadbackMismatch(value)
    }
  }

  /// Register and bind the scaling record of one additional virtual CPU on
  /// the CPU executing this call. `translate` must return the exact
  /// guest-physical address being registered for `record`; when machine and
  /// memory shape validation succeeds it is invoked once before mutation so a
  /// pointer/address mismatch can never become a hidden
  /// host registration. Exactly one enabled system-time MSR write
  /// and, after it succeeds, exactly one readback are made. The global wall
  /// clock is not rewritten: it belongs only to the complete boot-CPU plan.
  @_semantics("tarwin.context.any")
  @unsafe public static func systemTimeX64ForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64, address: UInt64, physicalBits: UInt8,
    record: UnsafeRawPointer, hypervisor: ParavirtualHypervisor?,
    translate: (UnsafeRawPointer) -> UInt64?,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualClockLaneOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard hypervisor?.clock == true else { return .unavailable }
    guard let plan = X64ParavirtualRegistration.systemTime(
      address: address, physicalBits: physicalBits, hypervisor: hypervisor)
    else { return .invalidPlacement }
    guard let lane = unsafe X64ParavirtualClockLane(
      cpu: cpu, cpuCount: cpuCount, record: record)
    else { return .invalidRecord }
    guard let translated = unsafe translate(record) else { return .untranslatedRecord }
    guard translated == address else { return .translationMismatch(translated) }

    switch X64ParavirtualRegistrationExecution.invokeSystemTime(
      plan, writeMSR: writeMSR, readMSR: readMSR)
    {
    case .completed: return .bound(lane)
    case .writeRefused: return .writeRefused
    case .readbackUnavailable: return .readbackUnavailable
    case .readbackMismatch(let value): return .readbackMismatch(value)
    }
  }

  /// Disable the system-time scaling registration on the virtual CPU
  /// executing this call and require exact zero readback. Positive feature
  /// evidence is deliberately unnecessary because teardown also occurs while
  /// detection state is being abandoned. Only `.completed` ends the memory's
  /// host-write lifetime; every other outcome leaves unpinning uncertain or
  /// unsafe.
  @_semantics("tarwin.context.any")
  public static func teardownX64SystemTimeForCurrentCPU(
    cpu: UInt64, cpuCount: UInt64,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualClockTeardownOutcome {
    guard validCPU(cpu, cpuCount: cpuCount) else { return .invalidCPU }
    let disable = X64ParavirtualRegistration.disableSystemTime()
    guard writeMSR(disable.msr, disable.value) else { return .writeRefused }
    guard let readback = readMSR(disable.msr) else { return .readbackUnavailable }
    return readback == 0 ? .completed : .readbackMismatch(readback)
  }
}

extension ParavirtualSystemClockBootstrap {
  /// Sample one bound lane and construct the synthetic boot clock in one
  /// operation. Using the lane keeps the scaling record's CPU ownership with
  /// the clock evidence; the existing machine-stability checks still decide
  /// whether the snapshot may define one machine-wide clock.
  @_semantics("tarwin.context.any")
  public init?(
    lane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor?,
    counter: () -> UInt64, barrier: () -> Void,
    utcSeed: ParavirtualUTCSeed? = nil
  ) {
    guard let snapshot = lane.snapshot(
      hypervisor: hypervisor, counter: counter, barrier: barrier)
    else { return nil }
    self.init(snapshot: snapshot, utcSeed: utcSeed)
  }

  /// Sample one bound lane, read UTC evidence from the bound wall-clock
  /// record at exactly that snapshot and construct the synthetic boot clock.
  /// This is the preferred boot composition because neither registration
  /// memory nor the UTC/counter instant pairing can be assembled from
  /// unrelated records at the call site.
  @_semantics("tarwin.context.any")
  public init?(
    lane: X64ParavirtualClockLane, wallClock: X64ParavirtualWallClockBinding,
    hypervisor: ParavirtualHypervisor?,
    counter: () -> UInt64, barrier: () -> Void
  ) {
    guard let snapshot = lane.snapshot(
      hypervisor: hypervisor, counter: counter, barrier: barrier),
      let seed = wallClock.utcSeed(snapshot: snapshot, barrier: barrier)
    else { return nil }
    self.init(snapshot: snapshot, utcSeed: seed)
  }
}
