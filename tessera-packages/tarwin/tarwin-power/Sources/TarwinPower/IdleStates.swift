import Synchronization

/// How a CPU enters one idle state.
public enum IdleEntry: Equatable, Sendable {
  /// The architecture's wait instruction (WFI, HLT): always present, keeps
  /// all context and the local timer.
  case architectural
  /// A firmware call with the state's parameter: the PSCI `CPU_SUSPEND`
  /// power state on Arm, the SBI `hart_suspend` type on RISC-V.
  case firmwareCall(UInt32)
  /// x64 MONITOR/MWAIT with this hint.
  case monitorWait(UInt32)
  /// x64 read of an ACPI processor-control I/O port.
  case portRead(UInt16)
}

/// One idle state of a CPU as firmware describes it. Times are nanoseconds.
/// `wakeLatency` is the whole delay from a wake event to running code again;
/// `entryLatency` is the part of it that is spent getting in.
public struct CPUIdleState: Equatable, Sendable {
  public let entry: IdleEntry
  public let entryLatency: UInt64
  public let wakeLatency: UInt64
  /// The shortest stay, entry included, for which the state saves energy.
  public let minResidency: UInt64
  /// The CPU's own timer stops, so a wake by time needs a timer outside it.
  public let localTimerStops: Bool
  /// Processor context is lost; entry saves it and the wake path restores it.
  public let losesContext: Bool

  /// The state every CPU has without any firmware table.
  public static var architectural: CPUIdleState {
    CPUIdleState(
      entry: .architectural, entryLatency: 0, wakeLatency: 0, minResidency: 0,
      localTimerStops: false, losesContext: false)
  }

  init(
    entry: IdleEntry, entryLatency: UInt64, wakeLatency: UInt64, minResidency: UInt64,
    localTimerStops: Bool, losesContext: Bool
  ) {
    self.entry = entry
    self.entryLatency = entryLatency
    self.wakeLatency = wakeLatency
    self.minResidency = minResidency
    self.localTimerStops = localTimerStops
    self.losesContext = losesContext
  }

  /// A devicetree `idle-states` node. `wakeupLatencyUS` is the optional
  /// `wakeup-latency-us`; without it the wake latency is entry plus exit.
  /// The architectural state is not described by a node and cannot be made
  /// here. `losesContext` comes from the entry parameter
  /// (`psciSuspendLosesContext`, `sbiSuspendLosesContext`).
  public init?(
    deviceTree entry: IdleEntry, entryLatencyUS: UInt32, exitLatencyUS: UInt32,
    minResidencyUS: UInt32, wakeupLatencyUS: UInt32? = nil, localTimerStops: Bool,
    losesContext: Bool
  ) {
    guard entry != .architectural else { return nil }
    let wake = wakeupLatencyUS.map(UInt64.init) ?? UInt64(entryLatencyUS) + UInt64(exitLatencyUS)
    self.init(
      entry: entry, entryLatency: min(UInt64(entryLatencyUS), wake) * 1000,
      wakeLatency: wake * 1000, minResidency: UInt64(minResidencyUS) * 1000,
      localTimerStops: localTimerStops, losesContext: losesContext)
  }

  /// An ACPI `_LPI` package entry. `flags` is its Flags field (bit 0 set
  /// means the state is enabled; a disabled state is no state) and
  /// `contextLostFlags` its architecture-specific context-lost field, where
  /// any set bit means context is lost. `_LPI` states one worst-case wake
  /// latency and no separate entry latency.
  public init?(
    lowPowerIdle entry: IdleEntry, minResidencyUS: UInt32, worstCaseWakeLatencyUS: UInt32,
    flags: UInt32, contextLostFlags: UInt32, localTimerStops: Bool
  ) {
    guard flags & 1 == 1 else { return nil }
    if entry == .architectural {
      guard contextLostFlags == 0, !localTimerStops else { return nil }
    }
    self.init(
      entry: entry, entryLatency: 0, wakeLatency: UInt64(worstCaseWakeLatencyUS) * 1000,
      minResidency: UInt64(minResidencyUS) * 1000, localTimerStops: localTimerStops,
      losesContext: contextLostFlags != 0)
  }

  /// An ACPI `_CST` package entry: C-state type 1, 2 or 3 and its latency.
  /// `_CST` gives no residency, so it is the latency times the board's
  /// `residencyFactor`. C1 keeps the timer; a deeper state stops the local
  /// timer unless the processor's timer always runs. No C-state loses
  /// register context.
  public init?(
    cState entry: IdleEntry, type: UInt8, latencyUS: UInt32, residencyFactor: UInt32,
    timerAlwaysRuns: Bool
  ) {
    guard type >= 1, type <= 3, residencyFactor != 0 else { return nil }
    if case .firmwareCall = entry { return nil }
    if entry == .architectural { guard type == 1 else { return nil } }
    let latency = UInt64(latencyUS) * 1000
    self.init(
      entry: entry, entryLatency: 0, wakeLatency: latency,
      minResidency: latency * UInt64(residencyFactor),
      localTimerStops: type > 1 && !timerAlwaysRuns, losesContext: false)
  }
}

/// Whether a PSCI `CPU_SUSPEND` power state is a power-down state (context
/// lost): bit 30 in the extended state-ID format, bit 16 in the original
/// one. `extendedFormat` is bit 1 of `PSCI_FEATURES(CPU_SUSPEND)`.
public func psciSuspendLosesContext(powerState: UInt32, extendedFormat: Bool) -> Bool {
  powerState & (extendedFormat ? 1 << 30 : 1 << 16) != 0
}

/// Whether an SBI `hart_suspend` type is non-retentive (bit 31).
public func sbiSuspendLosesContext(suspendType: UInt32) -> Bool {
  suspendType & 1 << 31 != 0
}

/// The half-open slice of a flat idle-state table belonging to one CPU, in
/// firmware order: shallowest first. CPUs of one cluster may share a slice.
public struct CPUIdleRange: Equatable, Sendable {
  public let start: Int
  public let count: Int

  public init?(start: Int, count: Int) {
    guard start >= 0, count > 0 else { return nil }
    self.start = start
    self.count = count
  }
}

/// What the machine can do for a CPU whose idle state takes something away.
public struct IdleCapabilities: Equatable, Sendable {
  /// A timer outside the CPU can wake it (a broadcast or always-on timer).
  public let wakesWithoutLocalTimer: Bool
  /// The architecture port saves and restores processor context around idle.
  public let restoresContext: Bool

  public init(wakesWithoutLocalTimer: Bool, restoresContext: Bool) {
    self.wakesWithoutLocalTimer = wakesWithoutLocalTimer
    self.restoresContext = restoresContext
  }

  func allows(_ state: CPUIdleState) -> Bool {
    (!state.localTimerStops || wakesWithoutLocalTimer) && (!state.losesContext || restoresContext)
  }
}

/// The validated idle states of every CPU (Tarwin §26.1, §12.7) over
/// caller-pinned tables. Each CPU's first state keeps context and the local
/// timer, so there is always a state any CPU may enter; no two states of a
/// CPU share an entry method. Every query touches only that CPU's slice.
public struct CPUIdleStateSet: ~Copyable {
  private let states: UnsafeBufferPointer<CPUIdleState>
  private let ranges: UnsafeBufferPointer<CPUIdleRange>
  /// The largest number of states any CPU has.
  public let widestCount: Int
  public var cpuCount: Int { ranges.count }

  /// `states` and `ranges` must be initialized, pinned and immutable for the
  /// set's lifetime. Validation happens once, at boot composition.
  public init?(
    states: UnsafeBufferPointer<CPUIdleState>, ranges: UnsafeBufferPointer<CPUIdleRange>
  ) {
    guard !ranges.isEmpty else { return nil }
    var widest = 0
    for cpu in 0..<ranges.count {
      let range = ranges[cpu]
      guard range.start <= states.count, range.count <= states.count - range.start
      else { return nil }
      if range.count > widest { widest = range.count }
      // CPUs sharing a slice were validated with the first of them.
      if cpu > 0, ranges[cpu - 1] == range { continue }
      let first = states[range.start]
      guard !first.localTimerStops, !first.losesContext else { return nil }
      for index in 0..<range.count {
        let state = states[range.start + index]
        guard state.entryLatency <= state.wakeLatency else { return nil }
        for earlier in 0..<index where states[range.start + earlier].entry == state.entry {
          return nil
        }
      }
    }
    self.states = states
    self.ranges = ranges
    widestCount = widest
  }

  public func count(cpu: Int) -> Int {
    guard cpu >= 0, cpu < ranges.count else { return 0 }
    return ranges[cpu].count
  }

  public func state(cpu: Int, index: Int) -> CPUIdleState? {
    guard cpu >= 0, cpu < ranges.count, index >= 0, index < ranges[cpu].count else { return nil }
    return states[ranges[cpu].start + index]
  }

  /// The state a CPU is parked in for suspend-to-idle and connected standby:
  /// its deepest state the machine can bring it back from. Latency and
  /// residency do not count; a suspended CPU has no deadline to meet.
  public func suspendState(cpu: Int, capabilities: IdleCapabilities) -> Int? {
    guard cpu >= 0, cpu < ranges.count else { return nil }
    let range = ranges[cpu]
    var index = range.count - 1
    while index > 0, !capabilities.allows(states[range.start + index]) { index -= 1 }
    return index
  }
}

/// How long and how often each CPU stayed in each idle state, for the power
/// service's drain reports. One row of `widestCount` states per CPU in
/// caller-pinned memory. Only the CPU itself writes its row, with interrupts
/// off around idle; any CPU may read. A read gives each counter exactly, but
/// not all of them at one instant.
public struct IdleResidencyBook: ~Copyable {
  /// Bytes of pinned storage for `cpuCount` CPUs with `widestCount` states.
  public static func byteCount(cpuCount: Int, widestCount: Int) -> Int? {
    guard cpuCount > 0, widestCount > 0, widestCount <= (Int.max - 2) / 2 else { return nil }
    let (cells, overflow) = cpuCount.multipliedReportingOverflow(by: widestCount * 2 + 2)
    guard !overflow else { return nil }
    let (bytes, overflowBytes) = cells.multipliedReportingOverflow(by: 8)
    return overflowBytes ? nil : bytes
  }

  private let cells: UnsafeMutablePointer<Atomic<UInt64>>
  private let cpuCount: Int
  private let widestCount: Int
  private var stride: Int { widestCount * 2 + 2 }
  private static var notIdle: UInt64 { .max }

  public init?(
    initializing memory: UnsafeMutableRawBufferPointer, cpuCount: Int, widestCount: Int
  ) {
    guard let bytes = Self.byteCount(cpuCount: cpuCount, widestCount: widestCount),
      memory.count >= bytes, let base = memory.baseAddress, UInt(bitPattern: base) & 7 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    cells = base.bindMemory(to: Atomic<UInt64>.self, capacity: bytes / 8)
    self.cpuCount = cpuCount
    self.widestCount = widestCount
    for index in 0..<bytes / 8 { cells.advanced(by: index).initialize(to: Atomic(0)) }
    for cpu in 0..<cpuCount {
      cells[cpu * (widestCount * 2 + 2)].store(Self.notIdle, ordering: .relaxed)
    }
  }

  /// The CPU is about to enter `state`. False when it is already idle or
  /// the state is not one of the book's.
  public func enter(cpu: Int, state: Int, at bootNow: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount, state >= 0, state < widestCount else { return false }
    let row = cells.advanced(by: cpu * stride)
    guard row[0].load(ordering: .relaxed) == Self.notIdle else { return false }
    row[1].store(bootNow, ordering: .relaxed)
    row[0].store(UInt64(state), ordering: .relaxed)
    return true
  }

  /// The CPU left the state it entered. Returns that state, or nil when it
  /// was not idle. A clock that went backwards counts the stay as no time.
  public func leave(cpu: Int, at bootNow: UInt64) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let row = cells.advanced(by: cpu * stride)
    let current = row[0].load(ordering: .relaxed)
    guard current != Self.notIdle else { return nil }
    let state = Int(current)
    let since = row[1].load(ordering: .relaxed)
    let stay = bootNow > since ? bootNow - since : 0
    let time = row[2 + state * 2].load(ordering: .relaxed)
    let (sum, overflow) = time.addingReportingOverflow(stay)
    row[2 + state * 2].store(overflow ? .max : sum, ordering: .relaxed)
    let entries = row[3 + state * 2].load(ordering: .relaxed)
    row[3 + state * 2].store(entries == .max ? .max : entries + 1, ordering: .relaxed)
    row[0].store(Self.notIdle, ordering: .relaxed)
    return state
  }

  /// Completed stays of one CPU in one state: total Boot-clock nanoseconds
  /// and their number.
  public func residency(cpu: Int, state: Int) -> (nanoseconds: UInt64, entries: UInt64)? {
    guard cpu >= 0, cpu < cpuCount, state >= 0, state < widestCount else { return nil }
    let row = cells.advanced(by: cpu * stride)
    return (
      row[2 + state * 2].load(ordering: .relaxed), row[3 + state * 2].load(ordering: .relaxed)
    )
  }
}
