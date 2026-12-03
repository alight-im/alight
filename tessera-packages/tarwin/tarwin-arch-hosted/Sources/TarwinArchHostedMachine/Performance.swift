import KCore

/// What a performance counter counts (section 28.3).
public enum HostedPerformanceEvent: UInt8, Equatable, Sendable {
  case cycles = 0
  case instructions = 1
  case branches = 2
  case branchMisses = 3
  case cacheReferences = 4
  case cacheMisses = 5
}

/// Work a CPU executed, in the events its counters can count. Host code
/// has no counters the port can own, so the code under test says what
/// ran: `HostedMachine.execute` is that code executing.
public struct HostedExecution: Equatable, Sendable {
  public var instructions: UInt64
  public var cycles: UInt64
  public var branches: UInt64
  public var branchMisses: UInt64
  public var cacheReferences: UInt64
  public var cacheMisses: UInt64
  /// The address of the first instruction of the stretch, the rest
  /// following `HostedMachine.instructionBytes` apart; zero when the code
  /// under test does not say. Only a statistical profiling extension
  /// (`PerformanceUnit.swift`) looks at it.
  public var pc: UInt64
  /// The data address the instructions of the stretch touch and how long
  /// each takes, in cycles; zero for none.
  public var dataAddress: UInt64
  public var latency: UInt64

  public init(
    instructions: UInt64 = 0, cycles: UInt64 = 0, branches: UInt64 = 0, branchMisses: UInt64 = 0,
    cacheReferences: UInt64 = 0, cacheMisses: UInt64 = 0, pc: UInt64 = 0, dataAddress: UInt64 = 0,
    latency: UInt64 = 0
  ) {
    self.instructions = instructions
    self.cycles = cycles
    self.branches = branches
    self.branchMisses = branchMisses
    self.cacheReferences = cacheReferences
    self.cacheMisses = cacheMisses
    self.pc = pc
    self.dataAddress = dataAddress
    self.latency = latency
  }

  func count(of event: HostedPerformanceEvent) -> UInt64 {
    switch event {
    case .cycles: return cycles
    case .instructions: return instructions
    case .branches: return branches
    case .branchMisses: return branchMisses
    case .cacheReferences: return cacheReferences
    case .cacheMisses: return cacheMisses
    }
  }
}

/// One programmed counter of one CPU. The value names that programming
/// only: once the counter is released, or its CPU has gone offline, it
/// names nothing, whatever is programmed in the same place later.
public struct HostedPerformanceCounter: Equatable, Hashable, Sendable {
  /// Never zero, so it can stand where zero means "no hardware counter".
  public let rawValue: UInt64

  public init?(rawValue: UInt64) {
    guard rawValue >> 16 != 0, Int(rawValue & 0xF) < HostedMachine.performanceCountersPerCPU,
      Int((rawValue >> 4) & 0xFFF) < HostedMachine.maximumCPUCount
    else { return nil }
    self.rawValue = rawValue
  }

  init(cpu: Int, index: Int, generation: UInt64) {
    rawValue = generation << 16 | UInt64(cpu) << 4 | UInt64(index)
  }

  /// The CPU whose counter this is.
  public var cpu: Int { Int((rawValue >> 4) & 0xFFF) }
  var index: Int { Int(rawValue & 0xF) }
  var generation: UInt64 { rawValue >> 16 }
}

/// A counter passed its sampling period.
public struct HostedPerformanceOverflow: Equatable, Sendable {
  public let counter: HostedPerformanceCounter
  /// Whole periods passed since the last overflow taken; more than one
  /// when a single stretch of execution spanned several.
  public let periods: UInt64
  /// Where the execution that passed the period was running: the context
  /// the sample belongs to.
  public let origin: HostedExceptionOrigin
}

/// A CPU's performance counters, touched only by the thread executing for
/// the CPU, as the registers are on hardware.
struct HostedCPUPerformanceState {
  struct Counter {
    /// Zero while the counter is free.
    var generation: UInt64 = 0
    var event = HostedPerformanceEvent.cycles
    var user = false
    var kernel = false
    var enabled = false
    var value: UInt64 = 0
    /// Zero when the counter does not sample.
    var period: UInt64 = 0
    var untilOverflow: UInt64 = 0
    var pendingPeriods: UInt64 = 0
    var pendingOrigin = HostedExceptionOrigin.kernel
  }

  var counters = [Counter](repeating: Counter(), count: HostedMachine.performanceCountersPerCPU)
  var generations: UInt64 = 0
  /// Bit per counter in use, and per counter with an overflow not taken.
  var used: UInt32 = 0
  var pending: UInt32 = 0
  /// The same counters driven as registers (`PerformanceUnit.swift`).
  var unit = HostedCPUCounterRegisters()
}

extension HostedMachine {
  /// Counters each CPU has. A session that finds none free is refused;
  /// counters are never multiplexed behind the caller's back.
  public static let performanceCountersPerCPU = 8

  private func performanceSlot(_ counter: HostedPerformanceCounter) -> (HostedCPU, Int)? {
    guard let cpu = current(), counter.cpu == cpu.index,
      cpu.performance.counters[counter.index].generation == counter.generation
    else { return nil }
    return (cpu, counter.index)
  }

  /// Programs a free counter of the calling CPU to count `event` from
  /// zero, in user execution, kernel execution or both, and starts it.
  /// With a nonzero `period` the counter samples: each time it has counted
  /// that many events the CPU takes the profiling interrupt
  /// (`.performance`, non-maskable as section 18.1 has it). Nil when the
  /// caller executes for no CPU, when it would count nothing, or when
  /// every counter of this CPU is in use.
  public func programPerformanceCounter(
    _ event: HostedPerformanceEvent, user: Bool = true, kernel: Bool = true,
    overflowEvery period: UInt64 = 0
  ) -> HostedPerformanceCounter? {
    guard let cpu = current(), user || kernel else { return nil }
    let free = ~cpu.performance.used & cpu.monitor.withLock { cpu.performanceUnit.countersAble(event) }
    guard free != 0 else { return nil }
    let index = free.trailingZeroBitCount
    cpu.performance.generations += 1
    cpu.performance.used |= 1 << UInt32(index)
    cpu.performance.counters[index] = .init(
      generation: cpu.performance.generations, event: event, user: user, kernel: kernel,
      enabled: true, value: 0, period: period, untilOverflow: period)
    return HostedPerformanceCounter(cpu: cpu.index, index: index, generation: cpu.performance.generations)
  }

  /// What the counter has counted since it was programmed. Nil unless it
  /// is a current counter of the calling CPU: a CPU reads its own.
  public func readPerformanceCounter(_ counter: HostedPerformanceCounter) -> UInt64? {
    guard let (cpu, index) = performanceSlot(counter) else { return nil }
    return cpu.performance.counters[index].value
  }

  /// Stops or restarts counting without losing the count or the position
  /// in the sampling period: what a thread switch does to the counters of
  /// a per-thread session. False unless it is a current counter of the
  /// calling CPU.
  @discardableResult
  public func setPerformanceCounter(_ counter: HostedPerformanceCounter, enabled: Bool) -> Bool {
    guard let (cpu, index) = performanceSlot(counter) else { return false }
    cpu.performance.counters[index].enabled = enabled
    return true
  }

  /// Stops the counter, frees it and returns its final count. An overflow
  /// of it not yet taken is dropped. Nil unless it is a current counter of
  /// the calling CPU.
  public func releasePerformanceCounter(_ counter: HostedPerformanceCounter) -> UInt64? {
    guard let (cpu, index) = performanceSlot(counter) else { return nil }
    let value = cpu.performance.counters[index].value
    cpu.performance.counters[index] = .init()
    cpu.performance.used &= ~(1 << UInt32(index))
    cpu.performance.pending &= ~(1 << UInt32(index))
    withdrawPerformanceInterruptIfIdle(from: cpu)
    return value
  }

  /// Counters of the calling CPU that are programmed.
  public var performanceCountersInUse: Int { current()?.performance.used.nonzeroBitCount ?? 0 }

  /// The calling CPU executes `work` in user or kernel mode: every
  /// enabled counter that counts in that mode advances, saturating, and a
  /// sampling counter that passes its period raises the profiling
  /// interrupt. Execution is a delivery point, so the interrupt (and any
  /// other the mask allows) is taken before this returns unless the CPU
  /// is already inside a non-maskable handler.
  public func execute(_ work: HostedExecution, origin: HostedExceptionOrigin) {
    guard let cpu = current() else { return }
    var remaining = cpu.performance.used & ~cpu.performance.unit.claimed
    var overflowed = cpu.performance.unit.claimed != 0 && advanceCounterRegisters(of: cpu, work, origin: origin)
    while remaining != 0 {
      let index = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      let counter = cpu.performance.counters[index]
      guard counter.enabled, origin == .user ? counter.user : counter.kernel else { continue }
      let amount = work.count(of: counter.event)
      guard amount != 0 else { continue }
      let (sum, carried) = counter.value.addingReportingOverflow(amount)
      cpu.performance.counters[index].value = carried ? .max : sum
      guard counter.period != 0 else { continue }
      if amount < counter.untilOverflow {
        cpu.performance.counters[index].untilOverflow = counter.untilOverflow - amount
        continue
      }
      let past = amount - counter.untilOverflow
      let periods = 1 + past / counter.period
      let (total, lost) = counter.pendingPeriods.addingReportingOverflow(periods)
      cpu.performance.counters[index].untilOverflow = counter.period - past % counter.period
      cpu.performance.counters[index].pendingPeriods = lost ? .max : total
      cpu.performance.counters[index].pendingOrigin = origin
      cpu.performance.pending |= 1 << UInt32(index)
      overflowed = true
    }
    if overflowed { cpu.post(Self.performanceVector, nonMaskable: true) }
    deliver(on: cpu)
  }

  /// The next overflow of the calling CPU not yet taken, lowest counter
  /// first; nil when there is none. The profiling interrupt's handler
  /// calls this until it returns nil and records a sample for each.
  public func takePerformanceOverflow() -> HostedPerformanceOverflow? {
    guard let cpu = current(), cpu.performance.pending != 0 else { return nil }
    let index = cpu.performance.pending.trailingZeroBitCount
    cpu.performance.pending &= cpu.performance.pending - 1
    let counter = cpu.performance.counters[index]
    cpu.performance.counters[index].pendingPeriods = 0
    return HostedPerformanceOverflow(
      counter: HostedPerformanceCounter(cpu: cpu.index, index: index, generation: counter.generation),
      periods: counter.pendingPeriods, origin: counter.pendingOrigin)
  }

  /// Whether anything of the CPU's unit still asserts the profiling
  /// interrupt.
  func performanceInterruptAsserted(on cpu: HostedCPU) -> Bool {
    cpu.performance.pending != 0 || cpu.performance.unit.asserting
  }

  func withdrawPerformanceInterruptIfIdle(from cpu: HostedCPU) {
    guard !performanceInterruptAsserted(on: cpu) else { return }
    cpu.monitor.lock()
    cpu.nonMaskable.remove(Self.performanceVector)
    cpu.monitor.unlock()
  }

  /// A CPU that goes offline loses its counter state; the values naming
  /// its counters name nothing afterwards.
  func clearPerformanceCounters(of cpu: HostedCPU) {
    guard cpu.performance.used != 0 else { return }
    for index in 0..<Self.performanceCountersPerCPU { cpu.performance.counters[index] = .init() }
    cpu.performance.used = 0
    cpu.performance.pending = 0
    cpu.performance.unit.reset()
    withdrawPerformanceInterruptIfIdle(from: cpu)
  }
}
