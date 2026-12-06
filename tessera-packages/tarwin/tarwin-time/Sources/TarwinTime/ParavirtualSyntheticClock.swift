// Section 23.7 guest side: composing the x64 paravirtual scale into the
// kernel's ordinary clock machinery without rounding its rational frequency.
// The KVM-compatible record converts counter ticks into nanoseconds exactly,
// while `SystemClocks` expects an integral counter frequency. Rather than
// manufacture drift by rounding that rational, this file defines a synthetic
// counter whose tick is one nanosecond of paravirtual system time. The exact
// host scale is consulted at the machine boundary when reading the counter or
// converting a comparator deadline back to architectural ticks.

/// The synthetic one-nanosecond counter domain used when an x64 guest's only
/// exact clock evidence is a paravirtual scaling record. Valid counter words
/// are nonzero: zero is reserved as the fail-closed no-evidence sentinel used
/// by hardware surfaces whose architectural counter-read contract cannot
/// return an optional. Adding one to system time also keeps the sentinel
/// distinguishable from a host whose system-time epoch starts at zero.
public enum ParavirtualSyntheticClock {
  /// One synthetic tick is one nanosecond, so frequency conversion inside
  /// `SystemClocks` is exact and introduces no additional rounding.
  public static let frequency: UInt64 = 1_000_000_000

  /// The hardware-visible no-evidence word. It is never a valid synthetic
  /// counter because every valid word is the host system time plus one.
  public static let unreadableCounter: UInt64 = 0

  /// Convert absolute paravirtual system time into the synthetic counter
  /// domain, or refuse the one unrepresentable value. The offset is not an
  /// approximation of time; it is only the representation discipline that
  /// leaves zero available as explicit no-evidence.
  @_semantics("tarwin.context.any")
  public static func syntheticCounter(forSystemTime systemTime: UInt64) -> UInt64? {
    systemTime == UInt64.max ? nil : systemTime + 1
  }

  /// Convert a synthetic counter word back to absolute paravirtual system
  /// time. Zero is the no-evidence sentinel, never a deadline at time zero.
  @_semantics("tarwin.context.any")
  public static func systemTime(forSyntheticCounter counter: UInt64) -> UInt64? {
    counter == 0 ? nil : counter - 1
  }

  /// Read the current synthetic counter from one already proven scale/counter
  /// snapshot. The result is zero as no-evidence when the host's current
  /// system time is the unrepresentable UInt64.max; ordinary scale-epoch
  /// refusal happens before the snapshot reaches this function.
  @_semantics("tarwin.context.any")
  public static func syntheticCounter(at snapshot: ParavirtualCounterSnapshot) -> UInt64 {
    syntheticCounter(forSystemTime: snapshot.systemTime) ?? unreadableCounter
  }
}

/// The kernel clock state bootstrapped from one machine-stable x64
/// paravirtual counter snapshot. `clocks` uses the synthetic one-nanosecond
/// counter, so Monotonic starts at zero at the snapshot and Boot/UTC keep
/// their ordinary `SystemClocks` semantics. A snapshot without both stability
/// bits is not machine clock evidence: it may describe only the virtual CPU
/// that read it, and composing it as one machine epoch would let lanes drift
/// apart silently.
public struct ParavirtualSystemClockBootstrap {
  /// The exact snapshot whose converted system time is the clock origin.
  public let snapshot: ParavirtualCounterSnapshot
  /// The nonzero synthetic counter word at the same instant.
  public let counter: UInt64
  /// Clock state using `ParavirtualSyntheticClock.frequency` and `counter`.
  public let clocks: SystemClocks

  /// Construct the boot clock from one proven snapshot. If `utcSeed` is
  /// supplied it must name exactly the same counter/system-time sample as the
  /// snapshot; otherwise the UTC base would be paired with a different scale
  /// epoch or counter instant. A UTC seed must also carry machine stability
  /// evidence because this clock is shared by every CPU lane.
  @_semantics("tarwin.context.any")
  public init?(snapshot: ParavirtualCounterSnapshot, utcSeed: ParavirtualUTCSeed? = nil) {
    guard snapshot.machineStable,
      let counter = ParavirtualSyntheticClock.syntheticCounter(forSystemTime: snapshot.systemTime)
    else { return nil }
    if let utcSeed {
      guard utcSeed.machineStable,
        utcSeed.counter == snapshot.counter,
        utcSeed.systemTime == snapshot.systemTime
      else { return nil }
    }
    guard let clocks = SystemClocks(
      frequency: ParavirtualSyntheticClock.frequency,
      counter: counter,
      utc: utcSeed?.utc)
    else { return nil }
    self.snapshot = snapshot
    self.counter = counter
    self.clocks = clocks
  }

  /// Sample the scaling record and construct the boot clock in one operation.
  /// The closure is the architectural raw-counter read and `barrier` the
  /// architecture's load barrier; both are used only inside this bounded
  /// rendezvous and are not stored. nil means no clock evidence rather than a
  /// rounded or stale frequency.
  @_semantics("tarwin.context.any")
  public init?(
    clockRecord: UnsafeRawPointer, hypervisor: ParavirtualHypervisor?,
    counter: () -> UInt64, barrier: () -> Void,
    utcSeed: ParavirtualUTCSeed? = nil
  ) {
    guard let snapshot = unsafe ParavirtualCounterSnapshot.read(
      clockRecord: clockRecord, hypervisor: hypervisor,
      counter: counter, barrier: barrier)
    else { return nil }
    self.init(snapshot: snapshot, utcSeed: utcSeed)
  }

  /// Sample the scaling record, read wall-clock evidence at exactly that
  /// snapshot and construct a UTC-bearing boot clock in one operation. This
  /// is the ordinary boot composition: the clock origin and UTC base name the
  /// same counter instant, while a torn scale, torn wall-clock publication,
  /// unstable machine evidence or overflow anywhere in the pair is refusal.
  /// The closures are used only inside these bounded rendezvous and are not
  /// stored.
  @_semantics("tarwin.context.any")
  public init?(
    clockRecord: UnsafeRawPointer, wallClockRecord: UnsafeRawPointer,
    hypervisor: ParavirtualHypervisor?,
    counter: () -> UInt64, barrier: () -> Void
  ) {
    guard let snapshot = unsafe ParavirtualCounterSnapshot.read(
      clockRecord: clockRecord, hypervisor: hypervisor,
      counter: counter, barrier: barrier),
      let utcSeed = unsafe ParavirtualUTCSeed.read(
        wallClockRecord: wallClockRecord, snapshot: snapshot, barrier: barrier)
    else { return nil }
    self.init(snapshot: snapshot, utcSeed: utcSeed)
  }
}
