// Section 23.7 guest side: registration and UTC evidence for the x64
// paravirtual clock. The KVM-compatible interface has two guest-memory
// records with different meanings:
//
//   system time   one 32-byte per-vCPU scaling record, published by the host
//                 after the guest writes MSR_KVM_SYSTEM_TIME_NEW
//   wall clock    one 12-byte record the host fills when the guest writes
//                 MSR_KVM_WALL_CLOCK_NEW, naming UTC at system-time zero
//
// `ParavirtualClock` already reads the scaling record. This file supplies the
// missing guest-side halves around it: exact MSR operands, total pre-write
// validation so a malformed second registration cannot leave a half-registered
// clock, the wall-clock consistent-copy reader, and the bounded composition
// that turns both records plus a counter sample into a UTC seed.
//
// Execution of RDMSR/WRMSR remains architecture code. Everything here is
// allocation-free register and memory-contract composition.

/// One consistent copy of the x64 paravirtual wall-clock record: UTC at
/// paravirtual system-time zero. The record is static for one registration,
/// but it still uses the interface's sequence word so a guest never consumes
/// a half-written host publication.
public struct ParavirtualWallClockSample: Equatable, Sendable {
  /// Whole UTC seconds at system-time zero, in the interface's UInt32 form.
  public let seconds: UInt32
  /// Nanoseconds within `seconds`; values at or above one billion are host
  /// corruption rather than a clock sample.
  public let nanoseconds: UInt32

  @_semantics("tarwin.context.any")
  public init?(seconds: UInt32, nanoseconds: UInt32) {
    guard nanoseconds < 1_000_000_000 else { return nil }
    self.seconds = seconds
    self.nanoseconds = nanoseconds
  }

  /// UTC at system-time zero in nanoseconds. The interface's 32-bit seconds
  /// field makes this conversion exact and incapable of overflowing UInt64.
  @_semantics("tarwin.context.any")
  public var nanosecondsSinceZero: UInt64 {
    UInt64(seconds) * 1_000_000_000 + UInt64(nanoseconds)
  }
}

public enum ParavirtualWallClock {
  /// The x64 wall-clock record is twelve bytes and must not straddle a page.
  public static let recordSize = 12

  /// Read one consistent copy of the wall-clock record. Zero is the
  /// never-published state, odd versions are a host update in progress, and a
  /// version or nanosecond mismatch is no-evidence for the caller to retry.
  /// `barrier` is the architecture's load barrier.
  // Invariant: `record` addresses the 12-byte guest-memory record for the
  // lifetime of the call. Only the documented sequence and payload fields are
  // read.
  @_semantics("tarwin.context.any")
  public static func read(
    _ record: UnsafeRawPointer, barrier: () -> Void
  ) -> ParavirtualWallClockSample? {
    let before = unsafe record.load(as: UInt32.self)
    guard before & 1 == 0, before != 0 else { return nil }
    barrier()
    let seconds = unsafe record.load(fromByteOffset: 4, as: UInt32.self)
    let nanoseconds = unsafe record.load(fromByteOffset: 8, as: UInt32.self)
    barrier()
    guard unsafe record.load(as: UInt32.self) == before else { return nil }
    return ParavirtualWallClockSample(seconds: seconds, nanoseconds: nanoseconds)
  }
}

/// One validated x64 paravirtual MSR write. `msr` is always one of the
/// interface's architectural MSRs and `value` is the complete word the
/// architecture wrapper must write; no operand is reconstructed at the call
/// site later.
public struct X64ParavirtualMSRWrite: Equatable, Sendable {
  public let msr: UInt32
  public let value: UInt64

  @_semantics("tarwin.context.any")
  public init(msr: UInt32, value: UInt64) {
    self.msr = msr
    self.value = value
  }
}

/// The pair of x64 clock-registration writes, validated completely before
/// either one is emitted. A composition can therefore fail closed with no
/// half-registered clock when one address is malformed; it never has to
/// unwind a wall-clock write after discovering that the system-time record
/// cannot be registered.
public struct X64ParavirtualClockRegistration: Equatable, Sendable {
  public let wallClock: X64ParavirtualMSRWrite
  public let systemTime: X64ParavirtualMSRWrite

  @_semantics("tarwin.context.any")
  public init(wallClock: X64ParavirtualMSRWrite, systemTime: X64ParavirtualMSRWrite) {
    self.wallClock = wallClock
    self.systemTime = systemTime
  }

  /// The exact value a system-time MSR readback must carry after the write.
  /// KVM-compatible hosts expose the registered address with bit zero set;
  /// any other answer means the registration did not take effect.
  @_semantics("tarwin.context.any")
  public func systemTimeReadbackMatches(_ readback: UInt64) -> Bool {
    readback == systemTime.value
  }
}

/// A system-time-only x64 clock registration for one additional virtual CPU.
/// The wall-clock MSR's effect is global boot UTC evidence, so secondary CPUs
/// must not rewrite it merely to register their own scaling records.
public struct X64ParavirtualSystemTimeRegistration: Equatable, Sendable {
  public let write: X64ParavirtualMSRWrite

  @_semantics("tarwin.context.any")
  public init(write: X64ParavirtualMSRWrite) {
    self.write = write
  }

  /// The exact value a system-time MSR readback must carry after the write.
  @_semantics("tarwin.context.any")
  public func readbackMatches(_ readback: UInt64) -> Bool {
    readback == write.value
  }
}

/// The x64 steal-time registration write for one virtual CPU. Registration
/// is per-vCPU state; compositions make one plan for each CPU rather than
/// sharing a record whose stolen-time accounting would then be meaningless.
public struct X64ParavirtualStealTimeRegistration: Equatable, Sendable {
  public let write: X64ParavirtualMSRWrite

  @_semantics("tarwin.context.any")
  public init(write: X64ParavirtualMSRWrite) {
    self.write = write
  }

  /// The exact value a steal-time MSR readback must carry after the write.
  @_semantics("tarwin.context.any")
  public func readbackMatches(_ readback: UInt64) -> Bool {
    readback == write.value
  }
}

/// Constructors for x64 paravirtual registration operands. Positive feature
/// evidence is part of admission here, not left as a caller comment: absent
/// evidence produces no MSR write at all, exactly as section 23.7's fallback
/// rule requires.
public enum X64ParavirtualRegistration {
  @_semantics("tarwin.context.any")
  private static func fitsPhysicalRange(
    _ address: UInt64, bytes: UInt64, physicalBits: UInt8
  ) -> Bool {
    guard physicalBits < 64, bytes != 0,
      address >> UInt64(physicalBits) == 0,
      address <= UInt64.max - (bytes - 1)
    else { return false }
    return (address + bytes - 1) >> UInt64(physicalBits) == 0
  }

  /// Validate and compose the wall-clock MSR write. The wall-clock MSR is a
  /// publication trigger rather than an enable bit: the whole value is the
  /// record's guest-physical address. It must be four-byte aligned and its
  /// twelve-byte record must not straddle a page.
  @_semantics("tarwin.context.any")
  private static func wallClockWrite(
    address: UInt64, physicalBits: UInt8
  ) -> X64ParavirtualMSRWrite? {
    guard fitsPhysicalRange(
      address, bytes: UInt64(ParavirtualWallClock.recordSize), physicalBits: physicalBits),
      address & 3 == 0,
      address & 0xfff <= 4096 - UInt64(ParavirtualWallClock.recordSize)
    else { return nil }
    return X64ParavirtualMSRWrite(msr: ParavirtualGuestABI.x64WallClockMSR, value: address)
  }

  /// Validate and compose a system-time MSR write. Bit zero is the enable;
  /// nil is the architectural disable encoding and requires no placement
  /// evidence. An enabled 32-byte record must be four-byte aligned, fit in
  /// the implemented physical-address width and not straddle a page.
  @_semantics("tarwin.context.any")
  private static func systemTimeWrite(
    address: UInt64?, physicalBits: UInt8
  ) -> X64ParavirtualMSRWrite? {
    guard let address else {
      return X64ParavirtualMSRWrite(msr: ParavirtualGuestABI.x64SystemTimeMSR, value: 0)
    }
    guard fitsPhysicalRange(
      address, bytes: UInt64(ParavirtualClock.recordSize), physicalBits: physicalBits),
      address & 3 == 0,
      address & 0xfff <= 4096 - UInt64(ParavirtualClock.recordSize)
    else { return nil }
    return X64ParavirtualMSRWrite(
      msr: ParavirtualGuestABI.x64SystemTimeMSR, value: address | 1)
  }

  /// Validate and compose a steal-time MSR write. Bit zero is the enable;
  /// nil is the architectural disable encoding. An enabled record is exactly
  /// 64 bytes and must be naturally 64-byte aligned.
  @_semantics("tarwin.context.any")
  private static func stealTimeWrite(
    address: UInt64?, physicalBits: UInt8
  ) -> X64ParavirtualMSRWrite? {
    guard let address else {
      return X64ParavirtualMSRWrite(msr: ParavirtualGuestABI.x64StealTimeMSR, value: 0)
    }
    guard fitsPhysicalRange(
      address, bytes: UInt64(ParavirtualStealTime.recordSize), physicalBits: physicalBits),
      address & 63 == 0
    else { return nil }
    return X64ParavirtualMSRWrite(
      msr: ParavirtualGuestABI.x64StealTimeMSR, value: address | 1)
  }

  /// Validate a complete clock registration before any MSR is written.
  /// Positive clock evidence is required. Both record addresses must be valid
  /// for the same machine physical-address width and their publication ranges
  /// must not overlap; otherwise the result is nil and the caller has no
  /// partial write to undo.
  @_semantics("tarwin.context.any")
  public static func clock(
    wallClockAddress: UInt64, systemTimeAddress: UInt64, physicalBits: UInt8,
    hypervisor: ParavirtualHypervisor?
  ) -> X64ParavirtualClockRegistration? {
    guard hypervisor?.clock == true else { return nil }
    guard let wallClock = wallClockWrite(address: wallClockAddress, physicalBits: physicalBits),
      let systemTime = systemTimeWrite(address: systemTimeAddress, physicalBits: physicalBits)
    else { return nil }
    // Both host records may share a page, but they may not overlap. This is a
    // guest-memory shape check rather than extra host policy: accepting
    // overlapping publications would make one record's sequence update corrupt
    // the other while each MSR write remains contract-valid in isolation.
    let wallClockEnd = wallClockAddress + UInt64(ParavirtualWallClock.recordSize) - 1
    let systemTimeEnd = systemTimeAddress + UInt64(ParavirtualClock.recordSize) - 1
    guard wallClockEnd < systemTimeAddress || systemTimeEnd < wallClockAddress else { return nil }
    return X64ParavirtualClockRegistration(wallClock: wallClock, systemTime: systemTime)
  }

  /// Validate a system-time-only registration for one additional virtual CPU.
  /// Positive clock evidence is required exactly as for the boot CPU's
  /// complete plan, but no wall-clock write exists: that publication is global
  /// boot UTC evidence and belongs only to the complete initial registration.
  @_semantics("tarwin.context.any")
  public static func systemTime(
    address: UInt64, physicalBits: UInt8, hypervisor: ParavirtualHypervisor?
  ) -> X64ParavirtualSystemTimeRegistration? {
    guard hypervisor?.clock == true,
      let write = systemTimeWrite(address: address, physicalBits: physicalBits)
    else { return nil }
    return X64ParavirtualSystemTimeRegistration(write: write)
  }

  /// Validate one virtual CPU's steal-time registration. Positive steal-time
  /// evidence is required; without it the composition uses ordinary scheduler
  /// accounting rather than probing the MSR.
  @_semantics("tarwin.context.any")
  public static func stealTime(
    address: UInt64, physicalBits: UInt8, hypervisor: ParavirtualHypervisor?
  ) -> X64ParavirtualStealTimeRegistration? {
    guard hypervisor?.stealTime == true,
      let write = stealTimeWrite(address: address, physicalBits: physicalBits)
    else { return nil }
    return X64ParavirtualStealTimeRegistration(write: write)
  }

  /// The write that disables the system-time record. Disable needs no
  /// hypervisor evidence because it is also the safe teardown operation when
  /// detection state is being abandoned.
  @_semantics("tarwin.context.any")
  public static func disableSystemTime() -> X64ParavirtualMSRWrite {
    X64ParavirtualMSRWrite(msr: ParavirtualGuestABI.x64SystemTimeMSR, value: 0)
  }

  /// The write that disables the steal-time record for one virtual CPU.
  @_semantics("tarwin.context.any")
  public static func disableStealTime() -> X64ParavirtualMSRWrite {
    X64ParavirtualMSRWrite(msr: ParavirtualGuestABI.x64StealTimeMSR, value: 0)
  }
}

/// The result of executing the two writes of a complete boot-CPU clock
/// registration. The wall-clock publication is deliberately written first:
/// it is a one-shot global publication trigger rather than a continuing
/// per-vCPU registration, so a later system-time failure cannot leave host
/// clock updates running without the failure being explicit at that stage.
/// `.systemTimeWriteRefused` therefore means the wall publication completed
/// but no scaling record was registered; the readback failures mean both
/// writes completed and the uncertainty is limited to whether the system-time
/// registration took effect exactly.
public enum X64ParavirtualClockRegistrationOutcome: Equatable, Sendable {
  case completed
  case wallClockWriteRefused
  case systemTimeWriteRefused
  case systemTimeReadbackUnavailable
  case systemTimeReadbackMismatch(UInt64)
}

/// The result of executing one independently validated x64 MSR registration.
/// `writeRefused` is the architecture wrapper's evidence that WRMSR did not
/// complete; the readback cases preserve the difference between a missing
/// RDMSR conduit and an exact wrong value.
public enum X64ParavirtualMSRRegistrationOutcome: Equatable, Sendable {
  case completed
  case writeRefused
  case readbackUnavailable
  case readbackMismatch(UInt64)
}

/// Execution composition for validated x64 paravirtual registration plans.
/// The caller supplies the privileged instruction wrappers; this layer owns
/// ordering, exact operand reuse and readback validation. A write wrapper
/// returns true only when WRMSR completed. A read wrapper returns nil when
/// RDMSR has no completion evidence; it must not substitute zero or another
/// manufactured value.
public enum X64ParavirtualRegistrationExecution {
  /// Execute the boot CPU's complete clock registration. Exactly the values
  /// in the prevalidated plan are written: first the global wall-clock
  /// publication trigger, then this CPU's enabled system-time record. The
  /// system-time MSR is read back exactly once after both writes.
  @_semantics("tarwin.context.any")
  public static func invokeClock(
    _ plan: X64ParavirtualClockRegistration,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualClockRegistrationOutcome {
    guard writeMSR(plan.wallClock.msr, plan.wallClock.value) else {
      return .wallClockWriteRefused
    }
    guard writeMSR(plan.systemTime.msr, plan.systemTime.value) else {
      return .systemTimeWriteRefused
    }
    guard let readback = readMSR(plan.systemTime.msr) else {
      return .systemTimeReadbackUnavailable
    }
    return plan.systemTimeReadbackMatches(readback)
      ? .completed : .systemTimeReadbackMismatch(readback)
  }

  /// Execute a system-time-only registration on the virtual CPU owning the
  /// record. This is the secondary-CPU form; it never rewrites the global
  /// wall-clock publication.
  @_semantics("tarwin.context.any")
  public static func invokeSystemTime(
    _ plan: X64ParavirtualSystemTimeRegistration,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualMSRRegistrationOutcome {
    guard writeMSR(plan.write.msr, plan.write.value) else { return .writeRefused }
    guard let readback = readMSR(plan.write.msr) else { return .readbackUnavailable }
    return plan.readbackMatches(readback) ? .completed : .readbackMismatch(readback)
  }

  /// Execute one virtual CPU's steal-time registration and validate its
  /// exact enabled readback. The caller must execute this on the CPU whose
  /// record is being registered because the MSR is CPU-local.
  @_semantics("tarwin.context.any")
  public static func invokeStealTime(
    _ plan: X64ParavirtualStealTimeRegistration,
    writeMSR: (UInt32, UInt64) -> Bool, readMSR: (UInt32) -> UInt64?
  ) -> X64ParavirtualMSRRegistrationOutcome {
    guard writeMSR(plan.write.msr, plan.write.value) else { return .writeRefused }
    guard let readback = readMSR(plan.write.msr) else { return .readbackUnavailable }
    return plan.readbackMatches(readback) ? .completed : .readbackMismatch(readback)
  }
}

/// UTC evidence derived from one unchanged x64 paravirtual clock sample and
/// the wall-clock base. `counter` is the counter value whose conversion this
/// seed names; passing any other counter to `stepUTC` would decouple the two
/// halves of the evidence.
public struct ParavirtualUTCSeed: Equatable, Sendable {
  public let counter: UInt64
  public let systemTime: UInt64
  public let utc: UInt64
  /// Whether both levels of stability evidence exist for using one sample
  /// across the machine: the hypervisor's stable-clock feature and the
  /// record's stable-counter flag. Absence does not invalidate the seed on
  /// the CPU whose record supplied it; it only prevents machine-wide reuse.
  public let machineStable: Bool

  @_semantics("tarwin.context.any")
  public init(counter: UInt64, systemTime: UInt64, utc: UInt64, machineStable: Bool) {
    self.counter = counter
    self.systemTime = systemTime
    self.utc = utc
    self.machineStable = machineStable
  }

  /// Compose UTC evidence at one already proven scale/counter snapshot. This
  /// is the form needed when the snapshot is also a synthetic clock origin:
  /// the wall-clock base and system-time sample name exactly the same instant,
  /// so boot UTC can be installed without inventing a correction for the time
  /// between two independent counter reads. UInt64 overflow is no-evidence.
  @_semantics("tarwin.context.any")
  public init?(wallClock: ParavirtualWallClockSample, snapshot: ParavirtualCounterSnapshot) {
    let (utc, overflow) = wallClock.nanosecondsSinceZero.addingReportingOverflow(
      snapshot.systemTime)
    guard !overflow else { return nil }
    self.init(
      counter: snapshot.counter, systemTime: snapshot.systemTime, utc: utc,
      machineStable: snapshot.machineStable)
  }

  /// Read the wall-clock record and compose it with one already proven
  /// scale/counter snapshot. Use this overload when the snapshot has another
  /// role (for example the machine clock origin) and the seed must name that
  /// exact instant rather than a later independent counter sample.
  @_semantics("tarwin.context.any")
  public static func read(
    wallClockRecord: UnsafeRawPointer, snapshot: ParavirtualCounterSnapshot,
    barrier: () -> Void
  ) -> ParavirtualUTCSeed? {
    guard let wallClock = unsafe ParavirtualWallClock.read(wallClockRecord, barrier: barrier)
    else { return nil }
    return ParavirtualUTCSeed(wallClock: wallClock, snapshot: snapshot)
  }

  /// Publish this seed as UTC in `clocks` at the exact architectural counter
  /// sample it was derived from. This form is for a composition whose
  /// `SystemClocks` still runs directly on architectural ticks. A paravirtual
  /// synthetic-nanosecond clock must use `stepUTCIntoSyntheticClock` instead:
  /// passing the raw architectural counter there would pair the UTC evidence
  /// with a different counter epoch.
  @_semantics("tarwin.context.any")
  public func stepUTC(into clocks: inout SystemClocks) -> Bool {
    clocks.stepUTC(to: utc, counter: counter)
  }

  /// Publish this seed into a clock bootstrapped in the synthetic
  /// one-nanosecond paravirtual counter domain. The seed's `systemTime` is
  /// the exact same instant as its raw architectural `counter`; converting
  /// that instant here keeps the raw word out of the synthetic clock while
  /// preserving the evidence pairing. Machine stability is required because
  /// the synthetic clock is shared across CPUs. The host system time
  /// UInt64.max cannot be represented in the synthetic domain and is
  /// no-evidence.
  @_semantics("tarwin.context.any")
  public func stepUTCIntoSyntheticClock(into clocks: inout SystemClocks) -> Bool {
    guard machineStable,
      let synthetic = ParavirtualSyntheticClock.syntheticCounter(forSystemTime: systemTime)
    else { return false }
    return clocks.stepUTC(to: utc, counter: synthetic)
  }

  /// Read the two records and compose one UTC seed, or return nil as
  /// no-evidence. `counter` must read the architectural counter scaled by
  /// the system-time record. The counter is sampled around two independent
  /// consistent copies of the scaling record; equal copies prove the host did
  /// not change the scale across the counter sample, while a counter move
  /// backwards or a changed copy refuses rather than manufacturing UTC.
  @_semantics("tarwin.context.any")
  public static func read(
    wallClockRecord: UnsafeRawPointer, clockRecord: UnsafeRawPointer,
    hypervisor: ParavirtualHypervisor?, counter: () -> UInt64, barrier: () -> Void
  ) -> ParavirtualUTCSeed? {
    guard let hypervisor, hypervisor.clock,
      let wallClock = unsafe ParavirtualWallClock.read(wallClockRecord, barrier: barrier)
    else { return nil }
    guard let snapshot = unsafe ParavirtualCounterSnapshot.read(
      clockRecord: clockRecord, hypervisor: hypervisor, counter: counter, barrier: barrier)
    else { return nil }
    return ParavirtualUTCSeed(wallClock: wallClock, snapshot: snapshot)
  }
}
