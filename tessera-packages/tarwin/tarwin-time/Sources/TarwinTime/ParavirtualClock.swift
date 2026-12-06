// Section 23.7 guest side: when Tarwin itself runs under a hypervisor it
// reads the paravirtual clock and steal-time records the host publishes in
// guest memory. The record formats are the ones existing guests already
// speak, because the same records serve Linux guests unmodified:
//   x64     the pvclock time record and the 64-byte steal-time record
//   aarch64 Arm DEN0057A paravirtualized time (one atomic stolen-time store)
//   rv64    the SBI steal-time accounting extension record
//
// Every reader is a single consistent-copy attempt: nil means the host was
// mid-update (or, for the clock, has never published) and the caller retries.
// Retrying is correct because a host update is a bounded three-store sequence
// with barriers on both sides; a caller that cannot tolerate a retry at all
// treats nil as no-evidence rather than inventing a sample.
//
// `barrier` is the architecture's load barrier, called between the sequence
// and payload reads so a torn record can never be taken for a stable one.

/// One consistent copy of the paravirtual clock record.
public struct ParavirtualClockSample: Equatable, Sendable {
  public let tscTimestamp: UInt64
  public let systemTime: UInt64
  public let multiplier: UInt32
  public let shift: Int8
  /// The record's flag bit saying the counter it scales is stable across
  /// virtual CPUs, so one sample serves every lane.
  public let stable: Bool

  @_semantics("tarwin.context.any")
  public init(tscTimestamp: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8, stable: Bool) {
    self.tscTimestamp = tscTimestamp
    self.systemTime = systemTime
    self.multiplier = multiplier
    self.shift = shift
    self.stable = stable
  }
}

public enum ParavirtualClock {
  /// The x64 record is 32 bytes and must not straddle a page; the host
  /// validates that placement before accepting the registration.
  public static let recordSize = 32

  // Invariant: `record` addresses the 32-byte guest-memory record for the
  // lifetime of the call. Only the sequence word and the payload fields of
  // the documented layout are read.
  @_semantics("tarwin.context.any")
  public static func read(_ record: UnsafeRawPointer, barrier: () -> Void) -> ParavirtualClockSample? {
    let before = unsafe record.load(as: UInt32.self)
    // Zero is the never-published state: the version advances by two from
    // the first publication, so an even nonzero version is stable evidence.
    guard before & 1 == 0, before != 0 else { return nil }
    barrier()
    let value = ParavirtualClockSample(
      tscTimestamp: unsafe record.load(fromByteOffset: 8, as: UInt64.self),
      systemTime: unsafe record.load(fromByteOffset: 16, as: UInt64.self),
      multiplier: unsafe record.load(fromByteOffset: 24, as: UInt32.self),
      shift: unsafe record.load(fromByteOffset: 28, as: Int8.self),
      stable: unsafe record.load(fromByteOffset: 29, as: UInt8.self) & 1 != 0)
    barrier()
    // A multiplier of zero or a shift outside the encoding range is a
    // corrupted record, not a clock: scaling by it would manufacture time.
    guard unsafe record.load(as: UInt32.self) == before, value.multiplier != 0,
      value.shift >= -31 && value.shift <= 31
    else { return nil }
    return value
  }
}

/// Guest nanoseconds at a counter value at or after the sample's anchor, in
/// the record's fixed-point form
/// `systemTime + (((counter - tscTimestamp) << shift) * multiplier) >> 32`.
/// All arithmetic wraps exactly as the format specifies: a host that
/// publishes near-overflow anchors gets the same modular results any other
/// guest computes, never a saturation invented on this side.
@_semantics("tarwin.context.any")
public func paravirtualClockNanoseconds(_ sample: ParavirtualClockSample, counter: UInt64) -> UInt64 {
  var delta = counter &- sample.tscTimestamp
  // A validated record's shift is always inside -31...31. Masking the shift
  // amount here keeps a hand-constructed sample from trapping the kernel:
  // out-of-range scaling is already meaningless, so defined-but-wrong beats
  // undefined-and-fatal.
  if sample.shift >= 0 {
    delta <<= UInt64(sample.shift) & 63
  } else {
    delta >>= UInt64(-Int(sample.shift)) & 63
  }
  let product = delta.multipliedFullWidth(by: UInt64(sample.multiplier))
  return sample.systemTime &+ (product.high << 32 | product.low >> 32)
}

/// Which guest-visible steal-time record format a virtual CPU uses. The
/// layouts are fixed by the standards existing guests implement.
public enum ParavirtualStealFormat: Equatable, Sendable {
  /// steal u64 @0, version u32 @8, flags u32 @12, preempted u8 @16.
  case x64
  /// revision u32 @0, attributes u32 @4, stolen nanoseconds u64 @8. One
  /// naturally atomic 64-bit store; no sequence.
  case arm
  /// sequence u32 @0, flags u32 @4, steal u64 @8, preempted u8 @16.
  case sbi
}

/// One consistent copy of a steal-time record: the nanoseconds the virtual
/// CPU was runnable while the host ran something else, and whether it is
/// preempted right now. The preempted bit is what a contended lock holder's
/// waiters consult before deciding to keep spinning.
public struct ParavirtualStealSample: Equatable, Sendable {
  public let stolen: UInt64
  public let preempted: Bool

  @_semantics("tarwin.context.any")
  public init(stolen: UInt64, preempted: Bool) {
    self.stolen = stolen
    self.preempted = preempted
  }
}

public enum ParavirtualStealTime {
  /// The fixed storage stride of the guest-registered x64 and SBI records.
  /// Arm's host-supplied DEN0057A record is different: the hypervisor
  /// guarantees sixteen meaningful bytes rather than a guest-supplied
  /// 64-byte registration record. Use `contractByteCount` when validating or
  /// mapping format-specific memory instead of treating this stride as a
  /// universal wire size.
  public static let recordSize = 64

  /// Bytes of `format`'s memory contract that the hypervisor is required to
  /// maintain. x64 and SBI use the 64-byte registered record; Arm PV_TIME
  /// guarantees revision, attributes and the stolen-time count in sixteen
  /// bytes inside host-chosen memory.
  @_semantics("tarwin.context.any")
  public static func contractByteCount(for format: ParavirtualStealFormat) -> Int {
    switch format {
    case .arm: 16
    case .x64, .sbi: recordSize
    }
  }

  // Invariant: `record` addresses at least `contractByteCount(for: format)`
  // bytes of the format's guest-memory record for the lifetime of the call.
  // Only the sequence, flag and payload fields of the documented layout are
  // read.
  @_semantics("tarwin.context.any")
  public static func read(
    _ record: UnsafeRawPointer, format: ParavirtualStealFormat, barrier: () -> Void
  ) -> ParavirtualStealSample? {
    switch format {
    case .arm:
      // The revision and attributes word must be zero; anything else is a
      // corrupted or repurposed record, not steal-time evidence. The stolen
      // count is one naturally atomic 64-bit value, so no sequence exists.
      guard unsafe record.load(as: UInt64.self) == 0 else { return nil }
      return ParavirtualStealSample(
        stolen: unsafe record.load(fromByteOffset: 8, as: UInt64.self), preempted: false)
    case .x64, .sbi:
      let sequenceOffset = format == .x64 ? 8 : 0
      let valueOffset = format == .x64 ? 0 : 8
      let before = unsafe record.load(fromByteOffset: sequenceOffset, as: UInt32.self)
      guard before & 1 == 0 else { return nil }
      barrier()
      let stolen = unsafe record.load(fromByteOffset: valueOffset, as: UInt64.self)
      let preempted = unsafe record.load(fromByteOffset: 16, as: UInt8.self) & 1 != 0
      barrier()
      guard unsafe record.load(fromByteOffset: sequenceOffset, as: UInt32.self) == before else {
        return nil
      }
      return ParavirtualStealSample(stolen: stolen, preempted: preempted)
    }
  }
}

/// Guest-side steal-time accrual for scheduler accounting. Stolen time is
/// charged to no thread: of the wall-clock interval since the previous
/// sample, only the part the virtual CPU actually ran belongs to the
/// executing thread. The record's stolen count is a lifetime total, so the
/// accrual charges the delta; when a single publication covers more stolen
/// time than the interval being accounted, the unconsumed part carries into
/// later intervals instead of vanishing or double-charging.
public struct StealTimeAccrual: Sendable {
  private var consumed: UInt64

  /// `stolen` is the record's total at the instant accounting begins, so
  /// time stolen before the accrual existed is never charged into it.
  @_semantics("tarwin.context.any")
  public init(stolen: UInt64 = 0) { consumed = stolen }

  /// Accounts one interval against the record's current total. `ran` is how
  /// many of the `elapsed` nanoseconds since the last call the running
  /// thread really received; `stolen` is how many no thread may be charged,
  /// and the two sum exactly to `elapsed`. Stolen time published beyond one
  /// interval carries into later intervals exactly, so a host that accounts
  /// coarsely never invents or loses time here.
  @_semantics("tarwin.context.any")
  public mutating func account(elapsed: UInt64, stolen: UInt64) -> (ran: UInt64, stolen: UInt64) {
    let delta = stolen &- consumed
    let charged = delta < elapsed ? delta : elapsed
    consumed &+= charged
    return (elapsed - charged, charged)
  }

  /// Of `elapsed` nanoseconds since the last call, how many the running
  /// thread really received, given the record's current total.
  @_semantics("tarwin.context.any")
  public mutating func ran(elapsed: UInt64, stolen: UInt64) -> UInt64 {
    account(elapsed: elapsed, stolen: stolen).ran
  }
}
