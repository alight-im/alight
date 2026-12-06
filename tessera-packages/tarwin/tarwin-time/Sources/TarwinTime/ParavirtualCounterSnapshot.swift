// Section 23.7 guest side: pairing the x64 paravirtual scaling record with
// the architectural counter it scales. Reading the record once and then the
// counter is not clock evidence: the host may replace the scale between the
// two reads. This file is the package boundary for the counter rendezvous —
// two independent consistent copies of the scaling record must be identical
// around the counter sample before the pair may be used for reading time or
// programming a deadline.

/// One x64 paravirtual scale epoch proven unchanged across an architectural
/// counter sample. `systemTime` is the forward conversion at exactly
/// `counter`; later users must not pair that time with a casually reread
/// counter. The embedded scale remains the evidence needed for exact inverse
/// deadline conversion, while `machineStable` says whether the sample may be
/// shared across virtual CPUs rather than only used on the CPU that read it.
public struct ParavirtualCounterSnapshot: Equatable, Sendable {
  public let scale: ParavirtualClockSample
  public let counter: UInt64
  public let systemTime: UInt64
  public let machineStable: Bool

  @_semantics("tarwin.context.any")
  public init(
    scale: ParavirtualClockSample, counter: UInt64, systemTime: UInt64,
    machineStable: Bool
  ) {
    self.scale = scale
    self.counter = counter
    self.systemTime = systemTime
    self.machineStable = machineStable
  }

  /// The counter value whose conversion reaches an absolute paravirtual
  /// system-time target in this proven scale epoch. The inverse is exact:
  /// it is the minimum counter value that does not fire before the target,
  /// with explicit evidence of whether the target is exactly representable.
  /// A changed host record is not hidden here; the caller must obtain a new
  /// snapshot rather than reuse a stale epoch.
  @_semantics("tarwin.context.any")
  public func counterDeadline(systemTime: UInt64) -> ParavirtualCounterDeadline? {
    paravirtualClockCounter(scale, systemTime: systemTime)
  }

  /// Read the architectural counter and scaling record as one piece of
  /// evidence, or return nil as no-evidence. Positive clock feature evidence
  /// is required before the record is consumed. The counter is sampled around
  /// two independent consistent copies of the record; equal copies prove the
  /// host did not replace the scale across the sample because the record's
  /// sequence number advances on every publication. A backwards counter,
  /// torn copy, changed copy or absent feature is never manufactured into a
  /// clock sample.
  @_semantics("tarwin.context.any")
  public static func read(
    clockRecord: UnsafeRawPointer, hypervisor: ParavirtualHypervisor?,
    counter: () -> UInt64, barrier: () -> Void
  ) -> ParavirtualCounterSnapshot? {
    guard let hypervisor, hypervisor.clock else { return nil }
    let firstCounter = counter()
    guard let first = unsafe ParavirtualClock.read(clockRecord, barrier: barrier) else {
      return nil
    }
    let secondCounter = counter()
    guard secondCounter >= firstCounter,
      let second = unsafe ParavirtualClock.read(clockRecord, barrier: barrier),
      first == second
    else { return nil }
    return ParavirtualCounterSnapshot(
      scale: second, counter: secondCounter,
      systemTime: paravirtualClockNanoseconds(second, counter: secondCounter),
      machineStable: hypervisor.stableClock && second.stable)
  }
}
