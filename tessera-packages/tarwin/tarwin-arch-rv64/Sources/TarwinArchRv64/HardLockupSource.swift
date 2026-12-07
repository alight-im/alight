/// The rv64 source of the hard-lockup check (Tarwin section 30.2 rule 2):
/// a hardware performance counter whose overflow is the local
/// counter-overflow interrupt. RVA23S64 makes Sscofpmf mandatory, so that
/// interrupt is architectural; SBI 2.0's PMU extension is the only
/// supervisor-mode interface that configures the machine-mode counter.
///
/// The counter counts supervisor-mode cycles. It therefore keeps interrupting
/// a hart spinning in the kernel with ordinary interrupts held back, while a
/// halted or idle hart counts nothing and is not woken. The interrupt is in
/// the pseudo-NMI band by construction: `RvOrdinaryInterruptMask` clears the
/// timer and software enable bits and raises only the IMSIC threshold, never
/// sie bit 13. The check itself (`LockupDetector.checkHard` of tarwin-panic),
/// the heartbeat it reads and the panic are composition; this file discovers,
/// programs, disarms and re-arms the counter and tells one of these interrupts
/// from another overflow's.

/// The machine boundary of one hart's performance counter. The live
/// implementation is `Rv64LocalPerformanceMachine`; conformance uses a model
/// of the SBI PMU extension, sip/sie and scountovf. All counter-index arguments
/// are SBI logical indices, not CSR numbers.
public protocol Rv64PerformanceMachine {
  @_semantics("tarwin.context.any")
  mutating func pmuPresent() -> Bool
  /// Nil on an SBI transport failure; zero means no counters.
  @_semantics("tarwin.context.any")
  mutating func pmuCounterCount() -> UInt64?
  /// The raw counter_info word of one logical counter, nil on failure.
  @_semantics("tarwin.context.any")
  mutating func pmuCounterInfo(_ counter: UInt64) -> UInt64?
  /// The configured logical counter, nil when no counter can take the event.
  @_semantics("tarwin.context.any")
  mutating func pmuConfigureMatching(
    base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
  ) -> UInt64?
  /// The complete SBI error word: zero on success, a negative SBI error in
  /// Int64 otherwise. `base` and `mask` are exactly the SBI operands.
  @_semantics("tarwin.context.any")
  mutating func pmuStartCounter(
    base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
  ) -> Int64
  @_semantics("tarwin.context.any")
  mutating func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64

  /// scountovf as supervisor software reads it on this hart.
  @_semantics("tarwin.context.any")
  mutating func readSCounterOverflow() -> UInt64
  /// sip as supervisor software reads it on this hart.
  @_semantics("tarwin.context.any")
  mutating func readInterruptPending() -> UInt64
  /// Clear sip.LCOFIP. The write is specific to the one architectural bit so
  /// an implementation cannot clear another pending source by accident.
  @_semantics("tarwin.context.any")
  mutating func clearCounterOverflowPending()
  @_semantics("tarwin.context.any")
  mutating func enableCounterOverflowInterrupt()
}

/// Constants of SBI 2.0's PMU extension that the hard-lockup source uses.
public enum Rv64PMU {
  /// Hardware general event 1: cycles of the CPU clock, not counted while it
  /// is halted. Event type zero means the event index is just the code.
  public static let cpuCyclesEvent: UInt64 = 1
  /// Hardware general event 10: reference cycles while the CPU is not halted.
  public static let referenceCPUCyclesEvent: UInt64 = 10

  /// SBI PMU configure flag bit 3: inhibit counting in virtual-user mode.
  public static let configInhibitVirtualUser: UInt64 = 1 << 3
  /// SBI PMU configure flag bit 4: inhibit counting in virtual-supervisor mode.
  public static let configInhibitVirtualSupervisor: UInt64 = 1 << 4
  /// SBI PMU configure flag bit 5: inhibit counting in user mode.
  public static let configInhibitUser: UInt64 = 1 << 5
  /// SBI PMU configure flag bit 6: inhibit counting in supervisor mode.
  public static let configInhibitSupervisor: UInt64 = 1 << 6
  /// SBI PMU configure flag bit 7: inhibit counting in machine mode.
  public static let configInhibitMachine: UInt64 = 1 << 7

  /// Count in supervisor mode only: inhibit VU, VS, U and M modes. The kernel
  /// lockup being detected is supervisor execution; user execution cannot hold
  /// supervisor interrupts off across a return to user mode.
  public static let supervisorOnlyConfigFlags: UInt64 = configInhibitVirtualUser
    | configInhibitVirtualSupervisor | configInhibitUser | configInhibitMachine
  /// sbi_pmu_counter_start flag: load initial_value as counting starts.
  public static let startSetInitialValue: UInt64 = 1
  /// sbi_pmu_counter_stop flag: forget the counter's event mapping.
  public static let stopReset: UInt64 = 1

  public static let errorAlreadyStopped: Int64 = -8
}

/// The decoded SBI `counter_info` word. On rv64 bit 63 is the firmware type;
/// bits 17...12 are one less than the counter width and bits 11...0 the CSR.
public struct Rv64PMUCounterInfo: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var csr: UInt16 { UInt16(rawValue & 0xfff) }
  @_semantics("tarwin.context.any")
  public var width: UInt8 { UInt8(((rawValue >> 12) & 0x3f) + 1) }
  @_semantics("tarwin.context.any")
  public var isFirmware: Bool { rawValue & (UInt64(1) << 63) != 0 }

  /// The hpmcounter number (3...31) when this is a hardware counter that
  /// Sscofpmf can overflow-interrupt; nil for cycle/instret, firmware counters
  /// and non-standard CSR numbers. scountovf bit X is hpmcounter X.
  @_semantics("tarwin.context.any")
  public var hpmIndex: UInt8? {
    guard isWellFormed, !isFirmware, csr >= 0xc03, csr <= 0xc1f else { return nil }
    return UInt8(csr - 0xc00)
  }
}

extension Rv64PMUCounterInfo {
  /// Bits 18...62 of an SBI counter_info word, reserved in SBI 2.0. Bit 63
  /// is the hardware/firmware type and bits 17...0 carry CSR and width.
  @_semantics("tarwin.context.any")
  public var reservedBits: UInt64 { rawValue & 0x7fff_ffff_fffc_0000 }

  /// Whether the word is exact SBI 2.0 evidence. Reserved bits are never
  /// masked into a best-effort counter because future firmware may assign
  /// them ownership or type meanings this kernel does not know.
  @_semantics("tarwin.context.any")
  public var isWellFormed: Bool { reservedBits == 0 }
}

/// One hardware performance counter usable as the hart's lockup source.
public struct Rv64LockupCounter: Equatable, Sendable {
  /// SBI logical counter index.
  public let logicalIndex: UInt64
  /// hpmcounter number, which is also its scountovf bit.
  public let hpmIndex: UInt8
  /// Implemented bits of the counter.
  public let width: UInt8

  @_semantics("tarwin.context.any")
  public init?(logicalIndex: UInt64, info: Rv64PMUCounterInfo) {
    guard let hpm = info.hpmIndex, info.width >= 32, info.width <= 64
    else { return nil }
    self.logicalIndex = logicalIndex
    hpmIndex = hpm
    width = info.width
  }

  @_semantics("tarwin.context.any")
  public var overflowMask: UInt64 { UInt64(1) << UInt64(hpmIndex) }
  @_semantics("tarwin.context.any")
  public var counterMask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }
  /// The longest period the counter can be given: it is loaded with the
  /// period's negation, whose top implemented bit stays set until overflow.
  /// Exactly half the modulus is valid; at that period the initial value is
  /// precisely the top-bit pattern and overflow clears it after half a wrap.
  @_semantics("tarwin.context.any")
  public var longestPeriod: UInt64 { UInt64(1) << UInt64(width - 1) }
}

/// Which cycle event the counter was configured to count. Reference cycles
/// have a fixed frequency where the platform provides them; CPU cycles follow
/// the core frequency. The choice is evidence for the composition's rate
/// conversion, not a change in the interrupt mechanics.
public enum Rv64LockupCounterEvent: UInt8, Equatable, Sendable {
  case referenceCPUCycles = 0
  case cpuCycles = 1

  @_semantics("tarwin.context.any")
  var pmuEventIndex: UInt64 {
    self == .referenceCPUCycles ? Rv64PMU.referenceCPUCyclesEvent : Rv64PMU.cpuCyclesEvent
  }
}

/// How a local-counter-overflow interrupt was attributed to this source.
/// Ownership and successful re-arming are separate answers: once the overflow
/// is the watchdog counter's, another profiler must not be told to consume it
/// merely because firmware refused the restart.
public enum Rv64HardLockupClaim: UInt8, Equatable, Sendable {
  /// The pending overflow is not this watchdog counter's (or the source is no
  /// longer running), so a profiler owner may still consume it.
  case anotherOverflow = 0
  /// The overflow was this counter's; it was acknowledged and restarted.
  case heartbeat = 1
  /// The overflow was this counter's, but firmware could not stop or restart
  /// it. Depending on where the failure occurred the acknowledge may or may
  /// not have been written; the composition owns the failure and cannot leave
  /// the interrupt to a profiler.
  case heartbeatWithoutRestart = 2
}

/// The hard-lockup source of one hart: its configured counter, the event it
/// counts and how many counts pass between two checks.
public struct Rv64HardLockupSource: Equatable, Sendable {
  public let counter: Rv64LockupCounter
  public let event: Rv64LockupCounterEvent
  public let period: UInt64

  @_semantics("tarwin.context.any")
  public init?(counter: Rv64LockupCounter, event: Rv64LockupCounterEvent, period: UInt64) {
    guard period >= 1, period <= counter.longestPeriod else { return nil }
    self.counter = counter
    self.event = event
    self.period = period
  }

  /// nanoseconds * countsPerSecond / 10^9 without overflowing a UInt64 when
  /// the exact product is representable in the result. Nil for a zero input,
  /// a period shorter than one count or arithmetic overflow.
  @_semantics("tarwin.context.any")
  public static func period(nanoseconds: UInt64, countsPerSecond: UInt64) -> UInt64? {
    guard nanoseconds > 0, countsPerSecond > 0 else { return nil }
    let billion: UInt64 = 1_000_000_000
    let (seconds, rest) = nanoseconds.quotientAndRemainder(dividingBy: billion)
    let (rateWhole, rateRest) = countsPerSecond.quotientAndRemainder(dividingBy: billion)
    let (whole, overflowWhole) = seconds.multipliedReportingOverflow(by: countsPerSecond)
    let (cross, overflowCross) = rest.multipliedReportingOverflow(by: rateWhole)
    let (partial, overflowPartial) = whole.addingReportingOverflow(cross)
    let (period, overflowSum) = partial.addingReportingOverflow(rest * rateRest / billion)
    guard !overflowWhole, !overflowCross, !overflowPartial, !overflowSum, period > 0
    else { return nil }
    return period
  }

  /// Find and configure one supervisor-counted cycle counter through SBI PMU.
  /// Reference cycles are preferred and CPU cycles are the fallback. Only
  /// hpmcounter3...31 are candidates: the fixed cycle and instret counters can
  /// count cycles but have no scountovf bit, so they cannot be the interrupt
  /// source. The returned counter is configured but not started.
  @_semantics("tarwin.context.any")
  public static func configure<M: Rv64PerformanceMachine>(
    nanoseconds: UInt64, countsPerSecond: UInt64, machine: inout M
  ) -> Rv64HardLockupSource? {
    guard machine.pmuPresent(), let count = machine.pmuCounterCount(), count > 0,
      let period = period(nanoseconds: nanoseconds, countsPerSecond: countsPerSecond)
    else { return nil }
    // counter_idx_mask is one machine word, so discovery and configuration
    // walk base-aligned windows of 64 logical counters. Hardware counters are
    // usually first, but SBI does not promise it: firmware counters may occupy
    // low logical indices and must not hide a hpmcounter above bit 63. The
    // fixed-rate event is preferred across the whole namespace before the
    // variable-rate fallback is tried anywhere.
    var referencePass = true
    while true {
      let event: Rv64LockupCounterEvent = referencePass ? .referenceCPUCycles : .cpuCycles
      var base: UInt64 = 0
      while base < count {
        let usable = min(count - base, 64)
        var candidates: UInt64 = 0
        var bit: UInt64 = 0
        while bit < usable {
          let logical = base + bit
          if let raw = machine.pmuCounterInfo(logical),
            let counter = Rv64LockupCounter(
              logicalIndex: logical, info: Rv64PMUCounterInfo(rawValue: raw)),
            period <= counter.longestPeriod
          {
            candidates |= UInt64(1) << bit
          }
          bit += 1
        }
        if candidates != 0,
          let source = configureEvent(
            event, period: period, base: base, candidates: candidates, machine: &machine)
        {
          return source
        }
        base &+= 64
        if base == 0 { break }
      }
      if !referencePass { return nil }
      referencePass = false
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private static func configureEvent<M: Rv64PerformanceMachine>(
    _ event: Rv64LockupCounterEvent, period: UInt64, base: UInt64, candidates: UInt64,
    machine: inout M
  ) -> Rv64HardLockupSource? {
    guard let logical = machine.pmuConfigureMatching(
      base: base, mask: candidates, flags: Rv64PMU.supervisorOnlyConfigFlags,
      event: event.pmuEventIndex, eventData: 0)
    else { return nil }
    // Firmware chooses inside the mask it was given. A noncompliant answer is
    // not watchdog evidence; give back whatever it says it configured.
    guard logical >= base, logical - base < 64,
      candidates & (UInt64(1) << (logical - base)) != 0
    else {
      _ = machine.pmuStopCounter(base: logical, mask: 1, flags: Rv64PMU.stopReset)
      return nil
    }
    guard let raw = machine.pmuCounterInfo(logical),
      let counter = Rv64LockupCounter(
        logicalIndex: logical, info: Rv64PMUCounterInfo(rawValue: raw))
    else { return nil }
    guard let source = Rv64HardLockupSource(counter: counter, event: event, period: period)
    else {
      // A counter was configured before its width rejected the period. Give
      // the configuration back; no other event makes the width larger.
      _ = machine.pmuStopCounter(base: logical, mask: 1, flags: Rv64PMU.stopReset)
      return nil
    }
    return source
  }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 { (0 &- period) & counter.counterMask }

  /// Start the source on the calling hart. The caller has interrupts masked
  /// and a local-counter-overflow handler installed that calls `claim`. SBI
  /// success is the machine evidence: there are no supervisor-accessible
  /// control registers to read back. The interrupt enable is opened only
  /// after the counter starts. The caller's mask is why no stale pending
  /// interrupt can be taken during the start; sie.LCOFIE itself is never
  /// closed here because a profiler may already be sharing it for another
  /// counter.
  @_semantics("tarwin.context.any")
  public func arm<M: Rv64PerformanceMachine>(_ machine: inout M) -> Bool {
    guard machine.pmuStartCounter(
      base: counter.logicalIndex, mask: 1, flags: Rv64PMU.startSetInitialValue,
      initialValue: loadValue) == 0
    else { return false }
    machine.enableCounterOverflowInterrupt()
    return true
  }

  /// Stop the source on the calling hart before offlining, suspend or a
  /// debugger hold. The event mapping is kept: `arm` is also the resume
  /// operation. sie.LCOFIE is left as it is because a profiler may share the
  /// architectural interrupt on another counter.
  @_semantics("tarwin.context.any")
  public func disarm<M: Rv64PerformanceMachine>(_ machine: inout M) {
    _ = machine.pmuStopCounter(base: counter.logicalIndex, mask: 1, flags: 0)
  }

  /// From the local-counter-overflow interrupt handler: whether this interrupt
  /// is the watchdog counter's overflow and whether the next period is running.
  /// When it is, sip.LCOFIP is cleared before the counter is restarted (the
  /// order Sscofpmf requires for the OF bit to reopen) and the next whole
  /// period is loaded. When it is not, nothing is written: the interrupt is a
  /// profiler's overflow or a spurious trap. A restart refusal remains the
  /// watchdog's interrupt even though no next period is running; the result
  /// says so rather than letting a profiler consume the same overflow.
  @_semantics("tarwin.context.any")
  public func claim<M: Rv64PerformanceMachine>(_ machine: inout M) -> Rv64HardLockupClaim {
    guard machine.readInterruptPending() & Rv64InterruptEnable.counterOverflow != 0,
      machine.readSCounterOverflow() & counter.overflowMask != 0
    else { return .anotherOverflow }
    // An overflowing counter keeps running. Stop it before touching the
    // pending bit. ALREADY_STOPPED is the one error with ownership evidence:
    // the source was disarmed, so the stale overflow is not a live heartbeat.
    // Any other stop failure still belongs to this counter, but the machine
    // is left unchanged for the composition's diagnosis. Once stopped no new
    // overflow can race the acknowledge; clearing LCOFIP before the start is
    // the order Sscofpmf requires for the counter's OF bit to reopen.
    let stopError = machine.pmuStopCounter(base: counter.logicalIndex, mask: 1, flags: 0)
    if stopError == Rv64PMU.errorAlreadyStopped { return .anotherOverflow }
    guard stopError == 0 else { return .heartbeatWithoutRestart }
    machine.clearCounterOverflowPending()
    guard machine.pmuStartCounter(
      base: counter.logicalIndex, mask: 1, flags: Rv64PMU.startSetInitialValue,
      initialValue: loadValue) == 0
    else { return .heartbeatWithoutRestart }
    return .heartbeat
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_present") private func pmuPresentAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_num_counters") private func pmuCounterCountAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_counter_info") private func pmuCounterInfoAssembly(_ counter: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_config_matching") private func pmuConfigureMatchingAssembly(
    _ base: UInt64, _ mask: UInt64, _ flags: UInt64, _ event: UInt64, _ eventData: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_counter_start") private func pmuStartCounterAssembly(
    _ base: UInt64, _ mask: UInt64, _ flags: UInt64, _ initialValue: UInt64
  ) -> Int64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_pmu_counter_stop") private func pmuStopCounterAssembly(
    _ base: UInt64, _ mask: UInt64, _ flags: UInt64
  ) -> Int64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_read_scountovf") private func readSCounterOverflowAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_read_sip") private func readSIPAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_clear_sip") private func clearSIPAssembly(_ bits: UInt64)

  /// The running hart's PMU machine. Only kernel code that owns the hart's
  /// watchdog counter (bring-up, offlining and the overflow handler) uses it.
  public struct Rv64LocalPerformanceMachine: Rv64PerformanceMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func pmuPresent() -> Bool { pmuPresentAssembly() == 1 }
    @_semantics("tarwin.context.any")
    public func pmuCounterCount() -> UInt64? {
      let count = pmuCounterCountAssembly()
      return count == .max ? nil : count
    }
    @_semantics("tarwin.context.any")
    public func pmuCounterInfo(_ counter: UInt64) -> UInt64? {
      let info = pmuCounterInfoAssembly(counter)
      return info == 0 ? nil : info
    }
    @_semantics("tarwin.context.any")
    public func pmuConfigureMatching(
      base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
    ) -> UInt64? {
      let counter = pmuConfigureMatchingAssembly(base, mask, flags, event, eventData)
      return counter == .max ? nil : counter
    }
    @_semantics("tarwin.context.any")
    public func pmuStartCounter(
      base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
    ) -> Int64 {
      pmuStartCounterAssembly(base, mask, flags, initialValue)
    }
    @_semantics("tarwin.context.any")
    public func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64 {
      pmuStopCounterAssembly(base, mask, flags)
    }
    @_semantics("tarwin.context.any")
    public func readSCounterOverflow() -> UInt64 { readSCounterOverflowAssembly() }
    @_semantics("tarwin.context.any")
    public func readInterruptPending() -> UInt64 { readSIPAssembly() }
    @_semantics("tarwin.context.any")
    public func clearCounterOverflowPending() {
      clearSIPAssembly(Rv64InterruptEnable.counterOverflow)
    }
    @_semantics("tarwin.context.any")
    public func enableCounterOverflowInterrupt() {
      rv64EnableInterruptSources(Rv64InterruptEnable.counterOverflow)
    }
  }
#endif
