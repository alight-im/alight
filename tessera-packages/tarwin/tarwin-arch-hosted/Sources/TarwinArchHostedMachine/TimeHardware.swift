import KCore

// The platform's time hardware besides the counter itself (Tarwin.md
// section 17.1): what firmware reports as the counter's frequency, a second
// reference to check that report against, the counter as each CPU reads it,
// and a battery-backed real-time clock for the wall time a boot starts from.
// Calibrating, refusing a machine whose firmware misreports and choosing
// what to publish belong to the time layer; what is here is the hardware it
// reads.

/// A free-running platform timer with its own oscillator, the second
/// reference of section 17.1 (a power-management timer, a platform event
/// timer). It counts up at `frequency` and wraps at `bits`.
public struct HostedReferenceTimer: Equatable, Sendable {
  /// Counts per second, as the platform describes the timer.
  public let frequency: UInt64
  /// The width of the count; a read wraps to zero past it.
  public let bits: Int
  /// How far the timer's oscillator is from the machine's time, in parts
  /// per billion: positive when it counts fast.
  public let errorPartsPerBillion: Int64
  /// Counter ticks one read takes, as a trapped port or a slow bus does.
  public let readTicks: UInt64

  /// Nil for no frequency or one above 2^32 - 1, a width outside 8...64, an
  /// error of a billion parts or more, or a read longer than a second.
  public init?(
    frequency: UInt64, bits: Int = 64, errorPartsPerBillion: Int64 = 0, readTicks: UInt64 = 0
  ) {
    guard frequency != 0, frequency <= UInt64(UInt32.max), (8...64).contains(bits),
      errorPartsPerBillion > -1_000_000_000, errorPartsPerBillion < 1_000_000_000,
      readTicks <= 1_000_000_000
    else { return nil }
    self.frequency = frequency
    self.bits = bits
    self.errorPartsPerBillion = errorPartsPerBillion
    self.readTicks = readTicks
  }

  /// The count when the machine counter reads `counter`.
  func count(at counter: UInt64) -> UInt64 {
    let rate = UInt128(frequency) * UInt128(1_000_000_000 + errorPartsPerBillion)
    let count = UInt128(counter) * rate / 1_000_000_000_000_000_000
    let low = UInt64(truncatingIfNeeded: count)
    return bits == 64 ? low : low & (UInt64(1) << UInt64(bits) - 1)
  }
}

/// A machine's time hardware as it differs from the default: a counter
/// whose frequency firmware reports correctly, read alike on every CPU,
/// with no second reference.
public struct HostedTimeHardware: Sendable {
  /// The counter frequency firmware reports; nil when it reports none. The
  /// counter itself always counts `HostedMachine.counterFrequency`.
  public var advertisedCounterFrequency: UInt64?
  public var reference: HostedReferenceTimer?
  /// By CPU, how far ahead of the machine's counter that CPU's read of it
  /// is; CPUs past the end read it exactly. Section 17.1's counters have
  /// one epoch, so a machine with a skew is one a kernel has to notice.
  public var counterSkew: [UInt64]

  public init(
    advertisedCounterFrequency: UInt64? = 1_000_000_000, reference: HostedReferenceTimer? = nil,
    counterSkew: [UInt64] = []
  ) {
    self.advertisedCounterFrequency = advertisedCounterFrequency
    self.reference = reference
    self.counterSkew = counterSkew
  }
}

/// Written once, by `installTimeHardware`, while no CPU is online.
final class HostedTimeState: @unchecked Sendable {
  let monitor = HostMonitor()
  var installed = false
  var advertised: UInt64? = 1_000_000_000
  var reference: HostedReferenceTimer?
}

extension HostedMachine {
  /// Says what the machine's time hardware is. It is what the hardware and
  /// its firmware are, so it is said once and before any CPU is online:
  /// false, changing nothing, when one is, when it was said before, for a
  /// reported frequency of zero or for a skew of a CPU the machine lacks.
  @discardableResult
  public func installTimeHardware(_ hardware: HostedTimeHardware) -> Bool {
    guard hardware.advertisedCounterFrequency != 0, hardware.counterSkew.count <= cpuCount else {
      return false
    }
    // Held together, in index order, so no CPU comes online between the
    // check and the change.
    for cpu in cpus { cpu.monitor.lock() }
    defer { for cpu in cpus { cpu.monitor.unlock() } }
    for cpu in cpus where cpu.online { return false }
    time.monitor.lock()
    defer { time.monitor.unlock() }
    guard !time.installed else { return false }
    time.installed = true
    time.advertised = hardware.advertisedCounterFrequency
    time.reference = hardware.reference
    for (index, skew) in hardware.counterSkew.enumerated() {
      cpus[index].counterSkew.storeSeqCst(skew)
    }
    return true
  }

  /// The counter frequency firmware reports, which a kernel corroborates
  /// before it publishes a clock (section 17.1); nil when firmware reports
  /// none.
  public var advertisedCounterFrequency: UInt64? { time.monitor.withLock { time.advertised } }

  /// The platform's description of the second reference; nil when the
  /// machine has none.
  public var referenceTimer: HostedReferenceTimer? { time.monitor.withLock { time.reference } }

  /// One read of the second reference: its count, which wraps at the
  /// timer's width. The read takes the timer's `readTicks` (a manual
  /// counter moves by them) and the count is sampled as it ends, so the
  /// counter read before and after bracket it. Nil when the machine has no
  /// second reference or is over.
  public func readReferenceTimer() -> UInt64? {
    guard resetState.loadSeqCst() == 0, let timer = referenceTimer else { return nil }
    if timer.readTicks != 0 {
      if manual {
        guard advanceCounter(by: timer.readTicks) else { return nil }
      } else {
        let (end, overflow) = counter().addingReportingOverflow(timer.readTicks)
        guard !overflow else { return nil }
        while counter() < end { hostedSpinPause() }
      }
    }
    return timer.count(at: counter())
  }

  /// The counter as the calling CPU's instruction reads it: the machine's
  /// counter, ahead by that CPU's skew on a machine made with one. The
  /// comparators, the watchdog and everything else of the machine run on
  /// `counter()`. Nil when the caller executes for no CPU.
  public func readCounter() -> UInt64? {
    guard let cpu = current() else { return nil }
    return counter() &+ cpu.counterSkew.loadRelaxed()
  }

  /// The real-time clock: whole seconds, counted from what it was last set
  /// to. It is battery-backed and belongs to `resetDomain`, so it counts
  /// through system suspend, a soft reboot and warm and cold resets. Nil
  /// until some boot has set it, and on a machine that is over.
  public func readRealTimeClock() -> UInt64? {
    let now = counter()
    return resetDomain.withState { domain in
      guard domain.runs(boot: bootSequence), let nanos = domain.realTimeNanos(at: now) else {
        return nil
      }
      return nanos / 1_000_000_000
    }
  }

  /// Sets the real-time clock to `seconds`, at the start of that second.
  /// False for a time whose nanoseconds do not fit 64 bits and on a machine
  /// that is over.
  @discardableResult
  public func setRealTimeClock(seconds: UInt64) -> Bool {
    let (nanos, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
    guard !overflow else { return false }
    let now = counter()
    return resetDomain.withState { domain in
      guard domain.runs(boot: bootSequence) else { return false }
      domain.rtcNanos = nanos
      domain.rtcAnchor = now
      return true
    }
  }
}

// The real-time clock's state lives in the reset domain (`Reset.swift`):
// the time at an anchor and the attached machine's counter there. These are
// called with the domain's state held.
extension HostedResetDomain {
  /// The clock when the attached machine's counter reads `counter`. It
  /// stops at the last nanosecond it can hold.
  func realTimeNanos(at counter: UInt64) -> UInt64? {
    guard let base = rtcNanos else { return nil }
    let elapsed = counter > rtcAnchor ? counter - rtcAnchor : 0
    let (sum, overflow) = base.addingReportingOverflow(elapsed)
    return overflow ? .max : sum
  }

  /// A machine booted on the domain with its counter at `counter`. Between
  /// two machines on the host's clock, the clock counted the host's time.
  func anchorRealTime(at counter: UInt64, hostCounter: Bool) {
    if hostCounter, let since = rtcIdleSince, let base = rtcNanos {
      let now = hostMonotonicNanos()
      let (sum, overflow) = base.addingReportingOverflow(now > since ? now - since : 0)
      rtcNanos = overflow ? .max : sum
    }
    rtcIdleSince = nil
    rtcAnchor = counter
    rtcOnHostCounter = hostCounter
  }

  /// The domain's machine ended with its counter at `counter`.
  func settleRealTime(at counter: UInt64) {
    rtcNanos = realTimeNanos(at: counter)
    rtcAnchor = counter
    rtcIdleSince = rtcOnHostCounter ? hostMonotonicNanos() : nil
  }

  /// Time goes by with no machine on the domain: the system is off, and
  /// only the real-time clock counts. False, changing nothing, while a
  /// machine runs on the domain or when the nanoseconds do not fit 64 bits.
  @discardableResult
  public func passTime(seconds: UInt64) -> Bool {
    let (nanos, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
    guard !overflow else { return false }
    return withState { domain in
      guard !domain.isAttached else { return false }
      if let base = domain.rtcNanos {
        let (sum, overflow) = base.addingReportingOverflow(nanos)
        domain.rtcNanos = overflow ? .max : sum
      }
      return true
    }
  }
}
