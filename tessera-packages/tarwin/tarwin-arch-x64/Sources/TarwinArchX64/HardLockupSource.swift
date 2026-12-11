/// The x64 source of the hard-lockup check (Tarwin section 30.2 rule 2;
/// decision AX-060): a performance counter whose overflow is delivered as
/// an NMI, so the check runs on a CPU that has stopped taking interrupts.
///
/// The counter counts cycles in which the CPU is not halted, in user and in
/// kernel mode. A CPU that is spinning with interrupts masked therefore
/// keeps receiving the NMI, and an idle CPU receives none and is not woken.
/// The check itself (`LockupDetector.checkHard` of tarwin-panic), the
/// heartbeat it reads and the panic are composition; this file programs the
/// counter and, in the NMI handler, says whether the NMI is the counter's.

/// The MSRs this file reads and writes. The live conformance is
/// `X64LocalPerformanceRegisters`; never expose it to a process.
public protocol X64PerformanceRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

public enum X64PerformanceMSR {
  /// IA32_FIXED_CTR0; fixed counter `i` is this plus `i`.
  public static let intelFixedCounter0: UInt32 = 0x309
  /// IA32_FIXED_CTR_CTRL: four bits a counter (OS, USR, AnyThread, PMI).
  public static let intelFixedControl: UInt32 = 0x38d
  public static let intelGlobalStatus: UInt32 = 0x38e
  public static let intelGlobalControl: UInt32 = 0x38f
  /// IA32_PERF_GLOBAL_OVF_CTRL (IA32_PERF_GLOBAL_STATUS_RESET).
  public static let intelGlobalStatusReset: UInt32 = 0x390
  /// PerfEvtSel0 and PerfCtr0 of every AMD64 processor.
  public static let amdEventSelect0: UInt32 = 0xc001_0000
  public static let amdCounter0: UInt32 = 0xc001_0004
  /// PerfMonV2.
  public static let amdGlobalStatus: UInt32 = 0xc000_0300
  public static let amdGlobalControl: UInt32 = 0xc000_0301
  public static let amdGlobalStatusClear: UInt32 = 0xc000_0302
}

/// What the watchdog's counter counts.
public enum X64LockupCounterKind: UInt8, Equatable, Sendable {
  /// Intel fixed counter 2: reference cycles, at the rate of the TSC,
  /// whatever frequency the core runs at.
  case intelReferenceCycles = 0
  /// Intel fixed counter 1: core cycles, at the core's current frequency.
  case intelCoreCycles = 1
  /// AMD counter 0 with event 0x76 (CPU clocks not halted): core cycles,
  /// at the core's current frequency.
  case amdCoreCycles = 2
}

/// The counter one CPU gives the watchdog, from its CPUID. The performance
/// counter composition (section 28.3) never hands this counter to a
/// profiler. The initializer refuses a CPU on which the counter's registers
/// may not exist; nothing may be read or written for such a CPU.
public struct X64LockupCounter: Equatable, Sendable {
  public let kind: X64LockupCounterKind
  /// Implemented bits of the counter.
  public let width: UInt8
  /// AMD PerfMonV2: the counter also has an enable bit and an overflow bit
  /// in global registers.
  public let amdGlobalRegisters: Bool

  /// - Parameters:
  ///   - vendor: whose performance-monitoring registers the CPU has.
  ///   - leafA: CPUID leaf 0xA (zeros where the highest basic leaf is
  ///     below it). Read for Intel only.
  ///   - hypervisor: CPUID.1:ECX bit 31. Read for AMD only: under a
  ///     hypervisor the counters of the base architecture are trusted only
  ///     where CPUID names them.
  ///   - extendedFeaturesECX: CPUID.8000_0001:ECX (bit 23: core counters).
  ///   - perfMonV2EAX: CPUID.8000_0022:EAX (bit 0: PerfMonV2), or zero where
  ///     the highest extended leaf is below it.
  @_semantics("tarwin.context.any")
  public init?(
    vendor: X64MachineCheckVendor,
    leafA: (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32),
    hypervisor: Bool = false, extendedFeaturesECX: UInt32 = 0, perfMonV2EAX: UInt32 = 0
  ) {
    switch vendor {
    case .intel:
      // The fixed counters and the global registers come with version 2.
      let version = leafA.eax & 0xff
      let fixedCount = leafA.edx & 0x1f
      let fixedWidth = (leafA.edx >> 5) & 0xff
      guard version >= 2, fixedWidth >= 32, fixedWidth <= 64 else { return nil }
      // A fixed counter exists when it is below the count or (version 5)
      // named in the ECX bitmap. EBX has a set bit for an event the CPU
      // does not count: bit 0 core cycles, bit 2 reference cycles; a bit
      // beyond the vector's length (EAX bits 31:24) is not a statement.
      let vectorLength = leafA.eax >> 24
      func has(fixed index: UInt32, eventBit: UInt32) -> Bool {
        (fixedCount > index || leafA.ecx & (1 << index) != 0)
          && (vectorLength <= eventBit || leafA.ebx & (1 << eventBit) == 0)
      }
      if has(fixed: 2, eventBit: 2) {
        kind = .intelReferenceCycles
      } else if has(fixed: 1, eventBit: 0) {
        kind = .intelCoreCycles
      } else {
        return nil
      }
      width = UInt8(fixedWidth)
      amdGlobalRegisters = false
    case .amd:
      let global = perfMonV2EAX & 1 != 0
      guard global || extendedFeaturesECX & (1 << 23) != 0 || !hypervisor else { return nil }
      kind = .amdCoreCycles
      width = 48
      amdGlobalRegisters = global
    }
  }

  /// The watchdog counter in Tarwin's x64 overflow-slot namespace. Intel
  /// fixed counters zero, one and two are slots 32, 33 and 34 respectively;
  /// AMD's watchdog uses programmable core counter zero. This identity is
  /// architectural ownership evidence shared with the interrupt router.
  @_semantics("tarwin.context.any")
  public var slot: UInt8 {
    switch kind {
    case .intelReferenceCycles: return 34
    case .intelCoreCycles: return 33
    case .amdCoreCycles: return 0
    }
  }

  /// The Tarwin overflow-namespace bit of `slot`.
  @_semantics("tarwin.context.any")
  public var bit: UInt64 { UInt64(1) << slot }

  /// Whether the counter advances at a rate that does not change with the
  /// core's frequency (the TSC's). Otherwise it advances at the frequency
  /// the core is running at.
  @_semantics("tarwin.context.any")
  public var countsAtFixedRate: Bool { kind == .intelReferenceCycles }

  /// The longest period the counter can be given: it is loaded with the
  /// period's negation, and the top implemented bit of that stays set
  /// until the overflow.
  @_semantics("tarwin.context.any")
  public var longestPeriod: UInt64 { (UInt64(1) << UInt64(width - 1)) - 1 }

  @_semantics("tarwin.context.any")
  var mask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }

  /// Index of the Intel fixed counter.
  @_semantics("tarwin.context.any")
  var fixedIndex: UInt32 { kind == .intelReferenceCycles ? 2 : 1 }
  @_semantics("tarwin.context.any")
  var counterMSR: UInt32 {
    kind == .amdCoreCycles
      ? X64PerformanceMSR.amdCounter0 : X64PerformanceMSR.intelFixedCounter0 + fixedIndex
  }
  /// The counter's field of IA32_FIXED_CTR_CTRL, and the value that counts
  /// in kernel and user mode on this logical CPU and interrupts on overflow.
  @_semantics("tarwin.context.any")
  var fixedField: UInt64 { 0xf << UInt64(4 * fixedIndex) }
  @_semantics("tarwin.context.any")
  var fixedEnable: UInt64 { 0xb << UInt64(4 * fixedIndex) }
  /// The counter's bit in the global control and status registers.
  @_semantics("tarwin.context.any")
  var globalBit: UInt64 { kind == .amdCoreCycles ? 1 : UInt64(1) << UInt64(32 + fixedIndex) }
  /// PerfEvtSel0: event 0x76, user and kernel, interrupt, enable.
  @_semantics("tarwin.context.any")
  static var amdSelect: UInt64 { 0x76 | (1 << 16) | (1 << 17) | (1 << 20) | (1 << 22) }
}

/// The hard-lockup source of one CPU: its counter and how many counts pass
/// between two checks.
public struct X64HardLockupSource: Equatable, Sendable {
  public let counter: X64LockupCounter
  public let period: UInt64

  /// The local-APIC performance entry while a source is armed: NMI, not
  /// masked. Every performance-counter interrupt of the CPU then arrives as
  /// an NMI, a profiler's included.
  @_semantics("tarwin.context.any")
  public static var performanceEntry: UInt64 {
    X64InterruptDeliveryMode.nmi.rawValue << 8
  }

  @_semantics("tarwin.context.any")
  public init?(counter: X64LockupCounter, period: UInt64) {
    guard period >= 1, period <= counter.longestPeriod else { return nil }
    self.counter = counter
    self.period = period
  }

  /// The source that checks every `nanoseconds` at `countsPerSecond`. For a
  /// counter at a fixed rate that is the TSC frequency. For one that
  /// follows the core's frequency, pass the highest frequency the core can
  /// run at and an interval short enough that the check is still on time
  /// at the lowest: the period is then never shorter than `nanoseconds`,
  /// and longer by the ratio of the two frequencies at most.
  @_semantics("tarwin.context.any")
  public init?(counter: X64LockupCounter, nanoseconds: UInt64, countsPerSecond: UInt64) {
    guard nanoseconds > 0, countsPerSecond > 0 else { return nil }
    // nanoseconds * countsPerSecond / 10^9 in 64-bit arithmetic: both are
    // split at 10^9, and the product of the two remainders is below 2^60.
    let billion: UInt64 = 1_000_000_000
    let (seconds, rest) = nanoseconds.quotientAndRemainder(dividingBy: billion)
    let (rateWhole, rateRest) = countsPerSecond.quotientAndRemainder(dividingBy: billion)
    let (whole, overflowWhole) = seconds.multipliedReportingOverflow(by: countsPerSecond)
    let (cross, overflowCross) = rest.multipliedReportingOverflow(by: rateWhole)
    let (partial, overflowPartial) = whole.addingReportingOverflow(cross)
    let (period, overflowSum) = partial.addingReportingOverflow(rest * rateRest / billion)
    guard !overflowCross, !overflowPartial else { return nil }
    guard !overflowWhole, !overflowSum else { return nil }
    self.init(counter: counter, period: period)
  }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 { (0 &- period) & counter.mask }

  /// Stop the counter, leaving no overflow of it recorded. Returns with the
  /// counter's control cleared whatever its state was.
  @_semantics("tarwin.context.any")
  private func stop<R: X64PerformanceRegisters>(_ registers: inout R) {
    switch counter.kind {
    case .intelReferenceCycles, .intelCoreCycles:
      let global = registers.readMSR(X64PerformanceMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceMSR.intelGlobalControl, global & ~counter.globalBit)
      let control = registers.readMSR(X64PerformanceMSR.intelFixedControl)
      registers.writeMSR(X64PerformanceMSR.intelFixedControl, control & ~counter.fixedField)
      registers.writeMSR(X64PerformanceMSR.intelGlobalStatusReset, counter.globalBit)
    case .amdCoreCycles:
      registers.writeMSR(X64PerformanceMSR.amdEventSelect0, 0)
      if counter.amdGlobalRegisters {
        registers.writeMSR(X64PerformanceMSR.amdGlobalStatusClear, counter.globalBit)
      }
    }
  }

  /// Start the source on the calling CPU. The caller has interrupts masked,
  /// the local APIC in x2APIC mode, and an NMI handler installed that calls
  /// `claim`. Every register written is read back: where a write did not
  /// take (a hypervisor that names counters it does not implement), the
  /// counter is left stopped, the performance entry is as it was and the
  /// answer is false; the CPU's interrupt
  /// heartbeat is then checked by its neighbour's timer alone.
  @_semantics("tarwin.context.any")
  public func arm<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    stop(&registers)
    registers.writeMSR(counter.counterMSR, loadValue)
    // Stopped, the counter holds what was written.
    guard registers.readMSR(counter.counterMSR) & counter.mask == loadValue else { return false }
    // The entry is open before the counter runs, so no overflow is lost;
    // it goes back to what it was if the counter does not start.
    let entry = registers.readMSR(X64X2APICMSR.lvtPerformance)
    registers.writeMSR(X64X2APICMSR.lvtPerformance, Self.performanceEntry)
    guard registers.readMSR(X64X2APICMSR.lvtPerformance) & 0x1_07ff == Self.performanceEntry
    else {
      registers.writeMSR(X64X2APICMSR.lvtPerformance, entry & 0x1_07ff)
      return false
    }
    var started = false
    switch counter.kind {
    case .intelReferenceCycles, .intelCoreCycles:
      let control = registers.readMSR(X64PerformanceMSR.intelFixedControl)
      registers.writeMSR(
        X64PerformanceMSR.intelFixedControl,
        control & ~counter.fixedField | counter.fixedEnable)
      let global = registers.readMSR(X64PerformanceMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceMSR.intelGlobalControl, global | counter.globalBit)
      started =
        registers.readMSR(X64PerformanceMSR.intelFixedControl) & counter.fixedField
        == counter.fixedEnable
        && registers.readMSR(X64PerformanceMSR.intelGlobalControl) & counter.globalBit != 0
    case .amdCoreCycles:
      registers.writeMSR(X64PerformanceMSR.amdEventSelect0, X64LockupCounter.amdSelect)
      started = registers.readMSR(X64PerformanceMSR.amdEventSelect0) == X64LockupCounter.amdSelect
      if started, counter.amdGlobalRegisters {
        let global = registers.readMSR(X64PerformanceMSR.amdGlobalControl)
        registers.writeMSR(X64PerformanceMSR.amdGlobalControl, global | counter.globalBit)
        started = registers.readMSR(X64PerformanceMSR.amdGlobalControl) & counter.globalBit != 0
      }
    }
    if !started {
      stop(&registers)
      registers.writeMSR(X64X2APICMSR.lvtPerformance, entry & 0x1_07ff)
    }
    return started
  }

  /// Stop the source on the calling CPU: before the CPU goes offline or the
  /// system suspends, and before a debugger holds the CPU. The local-APIC
  /// performance entry is left as it is; it is not the watchdog's alone.
  @_semantics("tarwin.context.any")
  public func disarm<R: X64PerformanceRegisters>(_ registers: inout R) {
    stop(&registers)
  }

  /// Whether the watchdog's counter is counting on the calling CPU.
  @_semantics("tarwin.context.any")
  private func running<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    switch counter.kind {
    case .intelReferenceCycles, .intelCoreCycles:
      return registers.readMSR(X64PerformanceMSR.intelFixedControl) & counter.fixedField
        == counter.fixedEnable
    case .amdCoreCycles:
      return registers.readMSR(X64PerformanceMSR.amdEventSelect0) == X64LockupCounter.amdSelect
    }
  }

  /// From the NMI handler: whether this NMI may be the watchdog counter's
  /// overflow. When it is, the counter starts its next period, the
  /// overflow is acknowledged and the performance entry, which an Intel
  /// local APIC masks as it delivers the interrupt, is open again; the
  /// caller then runs the hard-lockup check. When it is not, nothing is
  /// written and the NMI has another cause (a stop request, a profiler's
  /// counter, the platform).
  @_semantics("tarwin.context.any")
  public func claim<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    claim(&registers, reopeningPerformanceEntry: true)
  }

  /// Claim the watchdog counter while a shared performance-overflow service
  /// is already holding the local-APIC entry masked. The counter restart and
  /// overflow acknowledgement are identical to `claim`, but the entry is not
  /// reopened here: simultaneous profiling overflow bits must be serviced
  /// from the same already-sampled bitmap before the route's single owner
  /// unmasks the shared interrupt. Using ordinary `claim` in that position
  /// would reopen the line in the middle of the generation and could deliver
  /// a recursive interrupt for evidence already being consumed.
  @_semantics("tarwin.context.any")
  public func claimDuringSharedOverflowService<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> Bool {
    claim(&registers, reopeningPerformanceEntry: false)
  }

  @_semantics("tarwin.context.any")
  private func claim<R: X64PerformanceRegisters>(
    _ registers: inout R,
    reopeningPerformanceEntry: Bool
  ) -> Bool {
    guard running(&registers) else { return false }
    switch counter.kind {
    case .intelReferenceCycles, .intelCoreCycles:
      guard registers.readMSR(X64PerformanceMSR.intelGlobalStatus) & counter.globalBit != 0
      else { return false }
      registers.writeMSR(counter.counterMSR, loadValue)
      registers.writeMSR(X64PerformanceMSR.intelGlobalStatusReset, counter.globalBit)
    case .amdCoreCycles:
      // Loaded with the period's negation, the counter has its top
      // implemented bit set until it overflows.
      let value = registers.readMSR(counter.counterMSR) & counter.mask
      guard value >> UInt64(counter.width - 1) == 0 else { return false }
      registers.writeMSR(counter.counterMSR, loadValue)
      if counter.amdGlobalRegisters {
        registers.writeMSR(X64PerformanceMSR.amdGlobalStatusClear, counter.globalBit)
      }
    }
    if reopeningPerformanceEntry {
      registers.writeMSR(X64X2APICMSR.lvtPerformance, Self.performanceEntry)
    }
    return true
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The running CPU's registers. Only the kernel code that owns the CPU's
  /// watchdog counter (bring-up, offlining, the NMI handler) uses it.
  public struct X64LocalPerformanceRegisters: X64PerformanceRegisters {
    @_semantics("tarwin.context.any")
    public init() {}
    @_semantics("tarwin.context.any")
    public func readMSR(_ number: UInt32) -> UInt64 { x64MSR(number) }
    @_semantics("tarwin.context.any")
    public func writeMSR(_ number: UInt32, _ value: UInt64) { x64WriteMSR(number, value) }
  }
#endif
