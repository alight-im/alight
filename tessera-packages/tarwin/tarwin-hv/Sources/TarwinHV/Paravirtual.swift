// §23.4 "the paravirtual clock" and §23.7 "the paravirtual clock, steal-time
// accounting and paravirtual spin and yield hints", both sides: what the
// kernel publishes to a guest, and what Tarwin reads when it is the guest.
//
// The guest-visible formats are the ones existing guests already speak, so a
// Linux guest uses them unmodified (decision HV-019):
//   x64     the pvclock time record, the 64-byte steal-time record and the
//           kick and yield hypercalls behind the KVM-compatible CPUID leaves
//   aarch64 Arm DEN0057A paravirtualized time (SMCCC PV_TIME_FEATURES/ST)
//   rv64    the SBI steal-time accounting extension (STA)
// Kick and yield on aarch64 and rv64 have no standard and are Tarwin calls in
// the vendor ranges those standards reserve.
//
// A record lives in guest memory. Callers pass the kernel's pinned mapping of
// it; `barrier` is the architecture's store barrier, called between the
// sequence stores and the payload so another guest CPU never reads a torn
// record as stable.

// MARK: - Clock

/// The x64 paravirtual clock: guest nanoseconds as a linear function of the
/// guest's TSC, in the pvclock fixed-point form
/// `systemTime + (((tsc - tscTimestamp) << shift) * multiplier) >> 32`.
public struct ParavirtualClock: Equatable {
  public static let recordSize = 32
  /// The record's flag bit saying the TSC it scales is stable across vCPUs.
  public static let stable: UInt8 = 1

  public let tscTimestamp: UInt64
  public let systemTime: UInt64
  public let multiplier: UInt32
  public let shift: Int8
  public let flags: UInt8

  /// Refuses a frequency whose scale has no pvclock encoding.
  public init?(guestTscHz: UInt64, tscTimestamp: UInt64, systemTime: UInt64, stable: Bool) {
    guard guestTscHz != 0 else { return nil }
    // Normalize the frequency into (0.5e9, 1e9] by shifting the TSC delta, so
    // the 0.32 multiplier keeps full precision.
    var hz = guestTscHz
    var shift = 0
    while hz > 1_000_000_000 {
      guard hz <= UInt64.max / 2 else { break }
      hz >>= 1
      shift -= 1
    }
    while hz <= 500_000_000 {
      hz <<= 1
      shift += 1
    }
    guard hz > 500_000_000 && hz <= 1_000_000_000, shift >= -31 && shift <= 31 else { return nil }
    // multiplier = 1e9 * 2^32 / hz, in [2^32/1, 2^33): at hz == 1e9 exactly
    // the quotient is 2^32, which does not fit; the next shift holds it.
    // Divide by the exact frequency, not the halved one, so halving costs no
    // precision: 1e9 * 2^(32 - shift) / guestTscHz for a negative shift.
    var quotient: UInt64
    if shift < 0 {
      let up = UInt64(32 - shift)  // 33...63
      let high = UInt64(1_000_000_000) >> (64 - up)
      let low = UInt64(1_000_000_000) << up
      guard high < guestTscHz else { return nil }
      quotient = guestTscHz.dividingFullWidth((high, low)).quotient
    } else {
      quotient = (UInt64(1_000_000_000) << 32) / hz
    }
    if quotient > UInt64(UInt32.max) {
      quotient >>= 1
      shift += 1
    }
    self.tscTimestamp = tscTimestamp
    self.systemTime = systemTime
    multiplier = UInt32(quotient)
    self.shift = Int8(shift)
    flags = stable ? Self.stable : 0
  }

  init(tscTimestamp: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8, flags: UInt8) {
    self.tscTimestamp = tscTimestamp
    self.systemTime = systemTime
    self.multiplier = multiplier
    self.shift = shift
    self.flags = flags
  }

  /// Guest nanoseconds at a guest TSC value at or after the anchor.
  public func nanoseconds(atGuestTsc tsc: UInt64) -> UInt64 {
    var delta = tsc &- tscTimestamp
    if shift >= 0 { delta <<= UInt64(shift) } else { delta >>= UInt64(-Int(shift)) }
    let product = delta.multipliedFullWidth(by: UInt64(multiplier))
    return systemTime &+ (product.high << 32 | product.low >> 32)
  }

  /// Publish into the guest's record. The version is odd while the payload is
  /// changing and advances by two per update.
  public func publish(to record: UnsafeMutableRawPointer, barrier: () -> Void) {
    let version = record.load(as: UInt32.self)
    record.storeBytes(of: (version | 1) &+ 0, as: UInt32.self)
    barrier()
    record.storeBytes(of: tscTimestamp, toByteOffset: 8, as: UInt64.self)
    record.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
    record.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
    record.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
    record.storeBytes(of: flags, toByteOffset: 29, as: UInt8.self)
    barrier()
    record.storeBytes(of: (version | 1) &+ 1, as: UInt32.self)
  }

  /// Guest side: a consistent copy of the record, or nil while the host is
  /// writing it or before it has ever been published. The caller retries.
  public static func read(_ record: UnsafeRawPointer, barrier: () -> Void) -> ParavirtualClock? {
    let before = record.load(as: UInt32.self)
    guard before & 1 == 0, before != 0 else { return nil }
    barrier()
    let value = ParavirtualClock(
      tscTimestamp: record.load(fromByteOffset: 8, as: UInt64.self),
      systemTime: record.load(fromByteOffset: 16, as: UInt64.self),
      multiplier: record.load(fromByteOffset: 24, as: UInt32.self),
      shift: record.load(fromByteOffset: 28, as: Int8.self),
      flags: record.load(fromByteOffset: 29, as: UInt8.self))
    barrier()
    guard record.load(as: UInt32.self) == before, value.multiplier != 0,
      value.shift >= -31 && value.shift <= 31
    else { return nil }
    return value
  }
}

// MARK: - Steal time

/// Which guest-visible steal-time record a virtual machine uses.
public enum StealTimeFormat: Equatable {
  /// steal u64 @0, version u32 @8, flags u32 @12, preempted u8 @16.
  case x64
  /// revision u32 @0, attributes u32 @4, stolen nanoseconds u64 @8. One
  /// naturally atomic 64-bit store; no sequence.
  case arm
  /// sequence u32 @0, flags u32 @4, steal u64 @8, preempted u8 @16.
  case sbi
}

/// One vCPU's stolen time: the nanoseconds it was runnable while its thread
/// was not running it. The scheduler reports the two transitions; nothing
/// here reads a clock.
public struct StealTimeAccount {
  public static let recordSize = 64

  public private(set) var stolen: UInt64 = 0
  /// Set while the vCPU is off its CPU with work to do; guest lock holders
  /// read it to decide whether spinning on this vCPU is pointless.
  public private(set) var preempted = false
  private var waitingSince: UInt64?

  public init() {}

  /// Continue the account of a restored vCPU from the total its guest last
  /// read, so the guest never sees stolen time run backwards.
  public mutating func resume(from stolen: UInt64) {
    self.stolen = stolen
    waitingSince = nil
    preempted = false
  }

  /// The vCPU thread lost its CPU at `time`. `runnable` is false when the
  /// guest itself went idle (wait-for-interrupt): idle time is not stolen.
  public mutating func descheduled(at time: UInt64, runnable: Bool) {
    guard waitingSince == nil else { return }
    preempted = runnable
    waitingSince = runnable ? time : nil
  }

  /// A descheduled idle vCPU became runnable (an interrupt arrived) at
  /// `time`; the wait for a CPU from here on is stolen.
  public mutating func becameRunnable(at time: UInt64) {
    guard waitingSince == nil else { return }
    waitingSince = time
  }

  /// The vCPU is entering the guest at `time`.
  public mutating func scheduled(at time: UInt64) {
    if let since = waitingSince, time > since { stolen &+= time - since }
    waitingSince = nil
    preempted = false
  }

  /// Publish to the guest's record. Returns false for a record the guest has
  /// corrupted (reserved fields set), which the caller treats as disabling
  /// the feature rather than writing into it.
  public func publish(
    to record: UnsafeMutableRawPointer, format: StealTimeFormat, barrier: () -> Void
  ) -> Bool {
    switch format {
    case .arm:
      guard record.load(as: UInt64.self) == 0 else { return false }
      record.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
    case .x64:
      let version = record.load(fromByteOffset: 8, as: UInt32.self) | 1
      record.storeBytes(of: version, toByteOffset: 8, as: UInt32.self)
      barrier()
      record.storeBytes(of: stolen, as: UInt64.self)
      record.storeBytes(of: preempted ? 1 : 0, toByteOffset: 16, as: UInt8.self)
      barrier()
      record.storeBytes(of: version &+ 1, toByteOffset: 8, as: UInt32.self)
    case .sbi:
      guard record.load(fromByteOffset: 4, as: UInt32.self) == 0 else { return false }
      let sequence = record.load(as: UInt32.self) | 1
      record.storeBytes(of: sequence, as: UInt32.self)
      barrier()
      record.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
      record.storeBytes(of: preempted ? 1 : 0, toByteOffset: 16, as: UInt8.self)
      barrier()
      record.storeBytes(of: sequence &+ 1, as: UInt32.self)
    }
    return true
  }

  /// Guest side: (stolen nanoseconds, preempted), or nil while the host is
  /// mid-update. The caller retries.
  public static func read(
    _ record: UnsafeRawPointer, format: StealTimeFormat, barrier: () -> Void
  ) -> (stolen: UInt64, preempted: Bool)? {
    switch format {
    case .arm:
      guard record.load(as: UInt64.self) == 0 else { return nil }
      return (record.load(fromByteOffset: 8, as: UInt64.self), false)
    case .x64, .sbi:
      let sequenceOffset = format == .x64 ? 8 : 0
      let valueOffset = format == .x64 ? 0 : 8
      let before = record.load(fromByteOffset: sequenceOffset, as: UInt32.self)
      guard before & 1 == 0 else { return nil }
      barrier()
      let stolen = record.load(fromByteOffset: valueOffset, as: UInt64.self)
      let preempted = record.load(fromByteOffset: 16, as: UInt8.self) & 1 != 0
      barrier()
      guard record.load(fromByteOffset: sequenceOffset, as: UInt32.self) == before else {
        return nil
      }
      return (stolen, preempted)
    }
  }
}

/// Guest side: the time a CPU actually ran, for the guest scheduler's
/// accounting. Stolen time is charged to no thread.
public struct StealTimeClock {
  private var lastStolen: UInt64

  public init(stolen: UInt64 = 0) { lastStolen = stolen }

  /// Of `elapsed` nanoseconds since the last call, how many the running
  /// thread really received. Stolen time beyond the interval carries over.
  public mutating func ran(elapsed: UInt64, stolen: UInt64) -> UInt64 {
    let delta = stolen &- lastStolen
    let charged = delta < elapsed ? delta : elapsed
    lastStolen &+= charged
    return elapsed - charged
  }
}

// MARK: - Spin and yield hints

/// The wake token behind the kick hint. A kick that arrives before its
/// target halts is remembered, so "check the lock, then halt" in the guest
/// never sleeps through its wakeup.
public struct ParavirtualKick {
  public private(set) var pending = false

  public init() {}

  /// Returns true when the target must be woken (it is, or is about to be,
  /// halted).
  public mutating func kick() -> Bool {
    let first = !pending
    pending = true
    return first
  }

  /// The vCPU is about to halt. False means a kick is pending: consume it
  /// and resume the guest instead of blocking.
  public mutating func shouldHalt() -> Bool {
    guard pending else { return true }
    pending = false
    return false
  }
}

/// What the kernel does for a paravirtual call. Every case except `.forward`
/// is "a hypercall handled in the kernel" (§23.8) and never reaches the VMM.
public enum ParavirtualAction: Equatable {
  /// Complete the call with these result registers (first and second).
  case complete(UInt64, UInt64)
  /// Register (or with nil, disable) this vCPU's steal-time record at a
  /// guest physical address, then complete with the given first result.
  case stealTime(address: UInt64?, result: UInt64)
  /// Arm PV_TIME_ST: complete with the address of this vCPU's record, which
  /// the VMM placed; the caller supplies it or NOT_SUPPORTED.
  case stealTimeAddress
  /// Wake vCPU `cpu` from a paravirtual halt, then complete with zero.
  case kick(cpu: UInt64)
  /// Give the CPU to vCPU `cpu` if it is preempted, then complete with zero.
  case yield(cpu: UInt64)
  /// Not a paravirtual call: report the hypercall exit to the VMM.
  case forward
}

public enum ParavirtualABI {
  // x64 hypercall numbers and MSRs (rax; arguments rbx, rcx).
  public static let x64Kick: UInt64 = 5
  public static let x64Yield: UInt64 = 11
  public static let x64WallClockMSR: UInt32 = 0x4b56_4d00
  public static let x64SystemTimeMSR: UInt32 = 0x4b56_4d01
  public static let x64StealTimeMSR: UInt32 = 0x4b56_4d03
  /// "No such call", so a guest probing an absent call gets the answer it
  /// expects instead of a VMM round trip.
  public static let x64NoSys = UInt64(bitPattern: -1000)

  // SMCCC: Arm DEN0057A and the vendor-specific hypervisor service range.
  public static let smcccVersion: UInt64 = 0x8000_0000
  public static let smcccArchFeatures: UInt64 = 0x8000_0001
  public static let armTimeFeatures: UInt64 = 0xc500_0020
  public static let armStealTime: UInt64 = 0xc500_0021
  public static let armVendorUID: UInt64 = 0x8600_ff01
  public static let armKick: UInt64 = 0xc600_0010
  public static let armYield: UInt64 = 0xc600_0011
  public static let smcccNotSupported = UInt64(bitPattern: -1)

  // SBI: STA, and Tarwin's hints in the firmware-specific extension range.
  public static let sbiStealTime: UInt64 = 0x53_5441
  public static let sbiTarwin: UInt64 = 0x0a54_5752
  public static let sbiNotSupported = UInt64(bitPattern: -2)
  public static let sbiInvalidParameter = UInt64(bitPattern: -3)

  /// The hypervisor's identity, as four little-endian words: the SMCCC
  /// vendor UID on aarch64; the first three are the x64 CPUID signature
  /// "TarwinTarwin".
  public static let identity: InlineArray<4, UInt32> = [
    0x7772_6154, 0x6154_6e69, 0x6e69_7772, 0x0000_5648,
  ]
}

/// x64 VMCALL/VMMCALL. `cpuCount` bounds the vCPU index operands.
public func x64ParavirtualCall(rax: UInt64, rbx: UInt64, rcx: UInt64, cpuCount: UInt64)
  -> ParavirtualAction
{
  switch rax {
  case ParavirtualABI.x64Kick:
    return rcx < cpuCount ? .kick(cpu: rcx) : .complete(ParavirtualABI.x64NoSys, 0)
  case ParavirtualABI.x64Yield:
    return rbx < cpuCount ? .yield(cpu: rbx) : .complete(ParavirtualABI.x64NoSys, 0)
  default: return .forward
  }
}

/// An x64 write to a paravirtual MSR: the record's guest physical address
/// with bit 0 as the enable. Nil for another MSR or a malformed value (the
/// guest takes #GP).
public enum X64ParavirtualRegister: Equatable {
  case clock(address: UInt64?)
  case stealTime(address: UInt64?)
}

public func x64ParavirtualWrite(msr: UInt32, value: UInt64, physicalBits: UInt8)
  -> X64ParavirtualRegister?
{
  let enabled = value & 1 != 0
  let address = value & ~1
  guard physicalBits < 64, address >> UInt64(physicalBits) == 0 else { return nil }
  switch msr {
  case ParavirtualABI.x64SystemTimeMSR:
    // The 32-byte record must not straddle a page, and its fields are
    // loaded and stored in place: an address off their alignment is
    // malformed whether or not it is enabled.
    guard address & 3 == 0,
      !enabled || address & 0xfff <= 4096 - UInt64(ParavirtualClock.recordSize)
    else { return nil }
    return .clock(address: enabled ? address : nil)
  case ParavirtualABI.x64StealTimeMSR:
    guard address & 63 == 0 else { return nil }
    return .stealTime(address: enabled ? address : nil)
  default: return nil
  }
}

/// aarch64 HVC with an SMCCC function identifier in x0.
public func armParavirtualCall(x0: UInt64, x1: UInt64, cpuCount: UInt64) -> ParavirtualAction {
  // SMC32/HVC32 calls use only the low word of each register.
  let function = x0 & 0xffff_ffff
  switch function {
  case ParavirtualABI.smcccVersion: return .complete(0x1_0001, 0)
  case ParavirtualABI.smcccArchFeatures:
    return .complete(
      x1 & 0xffff_ffff == ParavirtualABI.armTimeFeatures ? 0 : ParavirtualABI.smcccNotSupported, 0)
  case ParavirtualABI.armTimeFeatures:
    let query = x1 & 0xffff_ffff
    let known = query == ParavirtualABI.armTimeFeatures || query == ParavirtualABI.armStealTime
    return .complete(known ? 0 : ParavirtualABI.smcccNotSupported, 0)
  case ParavirtualABI.armStealTime: return .stealTimeAddress
  case ParavirtualABI.armKick:
    return x1 < cpuCount ? .kick(cpu: x1) : .complete(ParavirtualABI.smcccNotSupported, 0)
  case ParavirtualABI.armYield:
    return x1 < cpuCount ? .yield(cpu: x1) : .complete(ParavirtualABI.smcccNotSupported, 0)
  default: return .forward
  }
}

/// The four result words of the SMCCC vendor UID call, which is how an
/// aarch64 guest detects Tarwin. Separate from `armParavirtualCall` because
/// it returns four registers.
public func armVendorIdentity(x0: UInt64) -> InlineArray<4, UInt32>? {
  x0 & 0xffff_ffff == ParavirtualABI.armVendorUID ? ParavirtualABI.identity : nil
}

/// rv64 SBI `ecall` from VS-mode: a7 extension, a6 function, a0... arguments.
/// `.complete(error, value)` are a0 and a1.
public func rvParavirtualCall(
  a7: UInt64, a6: UInt64, a0: UInt64, a1: UInt64, a2: UInt64, cpuCount: UInt64,
  physicalBits: UInt8
) -> ParavirtualAction {
  switch a7 {
  case ParavirtualABI.sbiStealTime:
    guard a6 == 0 else { return .complete(ParavirtualABI.sbiNotSupported, 0) }
    guard a2 == 0 else { return .complete(ParavirtualABI.sbiInvalidParameter, 0) }
    if a0 == .max && a1 == .max { return .stealTime(address: nil, result: 0) }
    guard a1 == 0, a0 & 63 == 0, physicalBits < 64, a0 >> UInt64(physicalBits) == 0 else {
      return .complete(ParavirtualABI.sbiInvalidParameter, 0)
    }
    return .stealTime(address: a0, result: 0)
  case ParavirtualABI.sbiTarwin:
    guard a6 <= 1 else { return .complete(ParavirtualABI.sbiNotSupported, 0) }
    guard a0 < cpuCount else { return .complete(ParavirtualABI.sbiInvalidParameter, 0) }
    return a6 == 0 ? .kick(cpu: a0) : .yield(cpu: a0)
  default: return .forward
  }
}

// MARK: - Detection

/// The x64 hypervisor CPUID leaves. Tarwin's own signature sits at
/// 0x4000_0000 and the KVM-compatible feature leaves at 0x4000_0100, the
/// stacking existing guests already scan for.
public enum X64HypervisorLeaves {
  public static let base: UInt32 = 0x4000_0000
  public static let compatibleBase: UInt32 = 0x4000_0100
  /// Clock (bit 3), steal time (5), kick (7), yield (13), stable clock (24).
  public static let features: UInt32 = 1 << 3 | 1 << 5 | 1 << 7 | 1 << 13 | 1 << 24

  /// (eax, ebx, ecx, edx) for a hypervisor leaf; nil for a leaf outside the
  /// range, which the caller answers from the feature set as usual. Leaf 1's
  /// hypervisor-present bit (ECX bit 31) is the caller's to set.
  public static func cpuid(leaf: UInt32) -> (UInt32, UInt32, UInt32, UInt32)? {
    let id = ParavirtualABI.identity
    switch leaf {
    case base: return (compatibleBase + 1, id[0], id[1], id[2])
    case compatibleBase:
      // "KVMKVMKVM\0\0\0"
      return (compatibleBase + 1, 0x4b4d_564b, 0x564b_4d56, 0x0000_004d)
    case compatibleBase + 1: return (features, 0, 0, 0)
    default:
      return leaf > base && leaf <= compatibleBase + 0xff ? (0, 0, 0, 0) : nil
    }
  }
}

/// What Tarwin learned about the hypervisor under it (§23.7).
public struct HypervisorPresence: Equatable {
  /// Running on Tarwin's own hypervisor rather than another one.
  public let tarwin: Bool
  public let clock: Bool
  public let stealTime: Bool
  public let kick: Bool
  public let yield: Bool
  /// x64: where the paravirtual feature leaves were found.
  public let featureBase: UInt32

  /// x64: `cpuid(leaf)` returns (eax, ebx, ecx, edx). Nil on bare metal.
  public static func x64(cpuid: (UInt32) -> (UInt32, UInt32, UInt32, UInt32)) -> HypervisorPresence?
  {
    guard cpuid(1).2 & (1 << 31) != 0 else { return nil }
    let first = cpuid(X64HypervisorLeaves.base)
    let id = ParavirtualABI.identity
    let tarwin = first.1 == id[0] && first.2 == id[1] && first.3 == id[2]
    // Hypervisors stack their interfaces 0x100 apart; `first.0` bounds only
    // the first, so walk the documented range.
    var base = X64HypervisorLeaves.base
    var features: UInt32 = 0
    var found: UInt32 = 0
    while base < X64HypervisorLeaves.base + 0x1_0000 {
      let leaf = cpuid(base)
      if leaf.1 == 0x4b4d_564b && leaf.2 == 0x564b_4d56 && leaf.3 == 0x4d && leaf.0 >= base + 1 {
        features = cpuid(base + 1).0
        found = base
        break
      }
      if leaf.0 < base { break }
      base += 0x100
    }
    return HypervisorPresence(
      tarwin: tarwin, clock: features & (1 << 3) != 0, stealTime: features & (1 << 5) != 0,
      kick: features & (1 << 7) != 0, yield: features & (1 << 13) != 0, featureBase: found)
  }

  /// aarch64: `hvc(x0, x1)` performs an SMCCC call and returns x0...x3, or
  /// nil where the conduit is absent (no hypervisor under EL1).
  public static func arm(hvc: (UInt64, UInt64) -> InlineArray<4, UInt64>?) -> HypervisorPresence? {
    guard let version = hvc(ParavirtualABI.smcccVersion, 0), version[0] >> 31 == 0,
      version[0] >= 0x1_0001
    else { return nil }
    let id = ParavirtualABI.identity
    var tarwin = false
    if let uid = hvc(ParavirtualABI.armVendorUID, 0) {
      tarwin = true
      for i in 0..<4 where uid[i] & 0xffff_ffff != UInt64(id[i]) { tarwin = false }
    }
    let steal =
      hvc(ParavirtualABI.smcccArchFeatures, ParavirtualABI.armTimeFeatures)?[0] == 0
      && hvc(ParavirtualABI.armTimeFeatures, ParavirtualABI.armStealTime)?[0] == 0
    // The architectural virtual counter is the clock; the hints are Tarwin's.
    return HypervisorPresence(
      tarwin: tarwin, clock: true, stealTime: steal, kick: tarwin, yield: tarwin, featureBase: 0)
  }

  /// rv64: `probe(extension)` is SBI base `probe_extension`. A supervisor
  /// always has an SBI under it, so presence is the virtualization signal the
  /// caller already has; this reports the paravirtual features.
  public static func rv(probe: (UInt64) -> Bool) -> HypervisorPresence {
    let tarwin = probe(ParavirtualABI.sbiTarwin)
    return HypervisorPresence(
      tarwin: tarwin, clock: true, stealTime: probe(ParavirtualABI.sbiStealTime), kick: tarwin,
      yield: tarwin, featureBase: 0)
  }
}

/// Guest side of the spin hint: how a contended lock waits. Spin briefly
/// while the holder is on a CPU; once the holder is preempted (its
/// steal-time record says so) or the budget is spent, yield to it or halt
/// until kicked instead of burning the host's time.
public enum ParavirtualSpinStep: Equatable {
  case spin
  case yield(cpu: UInt64)
  case halt
}

public func paravirtualSpinStep(
  spins: UInt32, budget: UInt32, holder: UInt64?, holderPreempted: Bool,
  presence: HypervisorPresence?
) -> ParavirtualSpinStep {
  guard let presence else { return .spin }
  if let holder, holderPreempted, presence.yield { return .yield(cpu: holder) }
  if spins >= budget, presence.kick { return .halt }
  return .spin
}
