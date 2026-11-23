import KCore

// A CPU's performance monitoring unit as registers (section 28.3): what a
// kernel's counter multiplexing drives. `Performance.swift` has the same
// counters as whole programmings for a test that only needs a count; here
// they are slots with a width that wrap, an overflow status the kernel
// acknowledges, and, where the unit has one, a statistical profiling
// extension that samples by itself.

/// Events a counter can count.
public struct HostedPerformanceEventSet: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue & HostedPerformanceEventSet.all.rawValue }
  public init(_ event: HostedPerformanceEvent) { rawValue = 1 << event.rawValue }

  public static let all = HostedPerformanceEventSet(rawValue: 0x3F, unchecked: ())
  private init(rawValue: UInt8, unchecked: Void) { self.rawValue = rawValue }
}

/// One counter of a unit: how many bits it has and what it can count (a
/// fixed-function counter counts one event).
public struct HostedCounterDescription: Equatable, Sendable {
  public let width: UInt8
  public let events: HostedPerformanceEventSet

  /// Nil unless the counter has 8 to 64 bits and counts something.
  public init?(width: UInt8 = 64, events: HostedPerformanceEventSet = .all) {
    guard width >= 8, width <= 64, !events.isEmpty else { return nil }
    self.width = width
    self.events = events
  }
}

/// A unit's statistical profiling extension (Arm SPE, Intel PEBS, AMD IBS
/// on hardware): it samples executed instructions at an interval of its
/// own and records where each sampled one was.
public struct HostedProfilingDescription: Equatable, Sendable {
  /// What the kernel's sample records say recorded them; the hosted port
  /// gives it no meaning.
  public let source: UInt8
  /// Records the extension holds before it has to be emptied.
  public let bufferRecords: Int
  /// The shortest interval, in instructions, it can sample at.
  public let minimumInterval: UInt64
  /// Whether a record has the data address and the latency.
  public let recordsAddress: Bool
  public let recordsLatency: Bool

  public init?(
    source: UInt8, bufferRecords: Int = 16, minimumInterval: UInt64 = 1, recordsAddress: Bool = true,
    recordsLatency: Bool = true
  ) {
    guard bufferRecords >= 1, bufferRecords <= HostedMachine.maximumProfilingRecords, minimumInterval >= 1
    else { return nil }
    self.source = source
    self.bufferRecords = bufferRecords
    self.minimumInterval = minimumInterval
    self.recordsAddress = recordsAddress
    self.recordsLatency = recordsLatency
  }
}

/// What one CPU's performance monitoring unit is.
public struct HostedPerformanceUnitDescription: Equatable, Sendable {
  public let counters: [HostedCounterDescription]
  /// Whether a counter can interrupt when it overflows.
  public let overflowInterrupt: Bool
  public let profiling: HostedProfilingDescription?

  /// Nil for more counters than a CPU has places for. No counters at all
  /// is a CPU without a unit.
  public init?(
    counters: [HostedCounterDescription], overflowInterrupt: Bool = true,
    profiling: HostedProfilingDescription? = nil
  ) {
    guard counters.count <= HostedMachine.performanceCountersPerCPU else { return nil }
    self.counters = counters
    self.overflowInterrupt = overflowInterrupt
    self.profiling = profiling
  }

  /// What a CPU has until it is given something else: every place a
  /// 64-bit counter of any event, overflow interrupts, no extension.
  public static let standard = HostedPerformanceUnitDescription(
    counters: [HostedCounterDescription](
      repeating: HostedCounterDescription()!, count: HostedMachine.performanceCountersPerCPU))!

  /// Bit per counter able to count `event`.
  func countersAble(_ event: HostedPerformanceEvent) -> UInt32 {
    var able: UInt32 = 0
    for index in counters.indices where counters[index].events.contains(.init(event)) {
      able |= 1 << UInt32(index)
    }
    return able
  }
}

/// What the profiling extension recorded about one sampled instruction:
/// where it was, not where the interrupt found the CPU.
public struct HostedPreciseSample: Equatable, Sendable {
  public let source: UInt8
  public let pc: UInt64
  public let kernel: Bool
  public let address: UInt64
  public let latency: UInt64
}

/// The register view of a CPU's counters, touched only by the thread
/// executing for the CPU.
struct HostedCPUCounterRegisters {
  struct Register {
    var event = HostedPerformanceEvent.cycles
    var user = false
    var kernel = false
    var running = false
    var interrupt = false
    var value: UInt64 = 0
    var mask = UInt64.max
  }

  struct Profiling {
    /// The slot whose session the extension samples for; -1 when free.
    var slot = -1
    var source: UInt8 = 0
    var user = false
    var kernel = false
    var recordsAddress = false
    var recordsLatency = false
    var period: UInt64 = 0
    var until: UInt64 = 0
    var capacity = 0
    var head = 0
    var count = 0
    var asserting = false
    var dropped: UInt64 = 0
  }

  var registers = [Register](repeating: Register(), count: HostedMachine.performanceCountersPerCPU)
  /// Bit per claimed slot; a subset of the CPU's `used`.
  var claimed: UInt32 = 0
  /// Overflow status, and the part of it that asserts the interrupt.
  var overflow: UInt32 = 0
  var overflowAsserting: UInt32 = 0
  var profiling = Profiling()
  /// The extension's records, a ring of `profiling.capacity`, allocated
  /// the first time the extension is used.
  var records: [HostedPreciseSample] = []

  var asserting: Bool { overflowAsserting != 0 || profiling.asserting }

  /// The CPU went offline: nothing is claimed and nothing recorded. The
  /// ring is kept for the next time.
  mutating func reset() {
    for index in registers.indices { registers[index] = Register() }
    claimed = 0
    overflow = 0
    overflowAsserting = 0
    profiling = Profiling()
  }
}

extension HostedMachine {
  /// Records the largest profiling extension holds.
  public static var maximumProfilingRecords: Int { 64 }
  /// How far apart the instructions of a `HostedExecution` with a `pc`
  /// are.
  public static var instructionBytes: UInt64 { 4 }

  /// Says what the performance monitoring units of `cpus` are. Counters
  /// already claimed or programmed stay as they were made; everything
  /// later sees the new unit. False, changing nothing, for CPUs outside
  /// the machine.
  @discardableResult
  public func installPerformanceUnit(_ description: HostedPerformanceUnitDescription, cpus range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= cpuCount else { return false }
    for index in range {
      let cpu = cpus[index]
      cpu.monitor.withLock { cpu.performanceUnit = description }
    }
    return true
  }

  /// The unit of a CPU; nil for a CPU outside the machine.
  public func performanceUnit(cpu: Int) -> HostedPerformanceUnitDescription? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let target = cpus[cpu]
    return target.monitor.withLock { target.performanceUnit }
  }

  /// The register counters and the extension take their share of a
  /// stretch of execution. True when something newly asserts the
  /// profiling interrupt.
  func advanceCounterRegisters(of cpu: HostedCPU, _ work: HostedExecution, origin: HostedExceptionOrigin) -> Bool {
    var raised = false
    var remaining = cpu.performance.unit.claimed
    while remaining != 0 {
      let index = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      let register = cpu.performance.unit.registers[index]
      guard register.running, origin == .user ? register.user : register.kernel else { continue }
      let amount = work.count(of: register.event)
      guard amount != 0 else { continue }
      cpu.performance.unit.registers[index].value = (register.value &+ amount) & register.mask
      guard amount > register.mask - register.value else { continue }
      let bit: UInt32 = 1 << UInt32(index)
      cpu.performance.unit.overflow |= bit
      if register.interrupt, cpu.performance.unit.overflowAsserting & bit == 0 {
        cpu.performance.unit.overflowAsserting |= bit
        raised = true
      }
    }
    let profiling = cpu.performance.unit.profiling
    let executed = work.instructions
    guard profiling.slot >= 0, executed != 0, origin == .user ? profiling.user : profiling.kernel else {
      return raised
    }
    guard executed >= profiling.until else {
      cpu.performance.unit.profiling.until = profiling.until - executed
      return raised
    }
    // The sampled instructions are `until - 1`, then every `period`.
    let past = executed - profiling.until
    let total = 1 + past / profiling.period
    cpu.performance.unit.profiling.until = profiling.period - past % profiling.period
    let taken = Int(min(total, UInt64(profiling.capacity - profiling.count)))
    var instruction = profiling.until - 1
    for position in 0..<taken {
      let sample = HostedPreciseSample(
        source: profiling.source,
        pc: work.pc == 0 ? 0 : work.pc &+ instruction &* Self.instructionBytes,
        kernel: origin == .kernel,
        address: profiling.recordsAddress ? work.dataAddress : 0,
        latency: profiling.recordsLatency ? work.latency : 0)
      cpu.performance.unit.records[(profiling.head + profiling.count + position) % profiling.capacity] = sample
      instruction &+= profiling.period
    }
    cpu.performance.unit.profiling.count = profiling.count + taken
    let (dropped, lost) = profiling.dropped.addingReportingOverflow(total - UInt64(taken))
    cpu.performance.unit.profiling.dropped = lost ? .max : dropped
    if taken != 0, !profiling.asserting {
      cpu.performance.unit.profiling.asserting = true
      raised = true
    }
    return raised
  }
}

/// The calling CPU's performance monitoring unit as the kernel's counter
/// multiplexing drives it: the members of `CounterHardware` in
/// tarwin-trace, with the selection and the sample in the port's own
/// types. Every call is made on the CPU whose unit it is; on a thread that
/// executes for no CPU the unit has no counters.
public struct HostedPerformanceUnit: Sendable {
  public let machine: HostedMachine

  public init(machine: HostedMachine) { self.machine = machine }

  private func description(_ cpu: HostedCPU) -> HostedPerformanceUnitDescription {
    cpu.monitor.withLock { cpu.performanceUnit }
  }

  private func claimedSlot(_ slot: UInt8) -> (HostedCPU, Int)? {
    guard let cpu = machine.current(), Int(slot) < HostedMachine.performanceCountersPerCPU,
      cpu.performance.unit.claimed & (1 << UInt32(slot)) != 0
    else { return nil }
    return (cpu, Int(slot))
  }

  /// Counters this unit has.
  public var slots: UInt8 {
    guard let cpu = machine.current() else { return 0 }
    return UInt8(description(cpu).counters.count)
  }

  public var overflowInterrupt: Bool {
    guard let cpu = machine.current() else { return false }
    return description(cpu).overflowInterrupt
  }

  /// Bits of counter `slot`; zero for a slot the unit does not have.
  public func width(_ slot: UInt8) -> UInt8 {
    guard let cpu = machine.current() else { return 0 }
    let counters = description(cpu).counters
    return Int(slot) < counters.count ? counters[Int(slot)].width : 0
  }

  /// Chooses a counter outside `busy` that can count `event` and is not
  /// in use, and programs its event and privilege filter, leaving it
  /// stopped at zero. Nil when there is none, or nothing would be counted.
  public mutating func claim(
    _ event: HostedPerformanceEvent, user: Bool, kernel: Bool, busy: UInt64
  ) -> UInt8? {
    guard let cpu = machine.current(), user || kernel else { return nil }
    let unit = description(cpu)
    let free = unit.countersAble(event) & ~cpu.performance.used & ~UInt32(truncatingIfNeeded: busy)
    guard free != 0 else { return nil }
    let index = free.trailingZeroBitCount
    let width = unit.counters[index].width
    cpu.performance.used |= 1 << UInt32(index)
    cpu.performance.unit.claimed |= 1 << UInt32(index)
    cpu.performance.unit.registers[index] = .init(
      event: event, user: user, kernel: kernel,
      mask: width >= 64 ? .max : (1 << UInt64(width)) - 1)
    return UInt8(index)
  }

  /// Loads `value`, within the counter's width, and lets the counter run.
  /// It interrupts on overflow when `interrupt` and the unit can.
  public mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    guard let (cpu, index) = claimedSlot(slot) else { return }
    let mask = cpu.performance.unit.registers[index].mask
    cpu.performance.unit.registers[index].value = value & mask
    cpu.performance.unit.registers[index].running = true
    cpu.performance.unit.registers[index].interrupt = interrupt && description(cpu).overflowInterrupt
  }

  /// Stops the counter. Its value stays readable.
  public mutating func stop(_ slot: UInt8) {
    guard let (cpu, index) = claimedSlot(slot) else { return }
    cpu.performance.unit.registers[index].running = false
  }

  /// The counter's value, within its width; zero for a slot not claimed.
  public func read(_ slot: UInt8) -> UInt64 {
    guard let (cpu, index) = claimedSlot(slot) else { return 0 }
    return cpu.performance.unit.registers[index].value
  }

  /// The counters that wrapped since the last call, one bit per slot,
  /// acknowledged: they no longer assert the interrupt.
  public mutating func overflowed() -> UInt64 {
    guard let cpu = machine.current() else { return 0 }
    let status = cpu.performance.unit.overflow
    cpu.performance.unit.overflow = 0
    cpu.performance.unit.overflowAsserting = 0
    machine.withdrawPerformanceInterruptIfIdle(from: cpu)
    return UInt64(status)
  }

  /// Gives a claimed counter back. An overflow of it not acknowledged and
  /// sampling detached for it are dropped.
  public mutating func release(_ slot: UInt8) {
    guard let (cpu, index) = claimedSlot(slot) else { return }
    endSampling(slot)
    let bit: UInt32 = 1 << UInt32(index)
    cpu.performance.unit.registers[index] = .init()
    cpu.performance.unit.claimed &= ~bit
    cpu.performance.unit.overflow &= ~bit
    cpu.performance.unit.overflowAsserting &= ~bit
    cpu.performance.used &= ~bit
    machine.withdrawPerformanceInterruptIfIdle(from: cpu)
  }

  /// Hands the sampling of the session on `slot` (claimed, not started)
  /// to the unit's profiling extension: it samples one instruction every
  /// `period`, the first after `remaining`, in the modes the slot counts
  /// in. True when the extension took it. False when the unit has none,
  /// when it is taken, when the slot does not count instructions (the
  /// extension samples nothing else) or when the interval is one it
  /// cannot keep.
  public mutating func detachSampling(_ slot: UInt8, period: UInt64, remaining: UInt64) -> Bool {
    guard let (cpu, index) = claimedSlot(slot), cpu.performance.unit.profiling.slot < 0,
      let extensionUnit = description(cpu).profiling
    else { return false }
    let register = cpu.performance.unit.registers[index]
    guard !register.running, register.event == .instructions, period >= extensionUnit.minimumInterval,
      remaining >= 1, remaining <= period
    else { return false }
    if cpu.performance.unit.records.isEmpty {
      cpu.performance.unit.records = [HostedPreciseSample](
        repeating: HostedPreciseSample(source: 0, pc: 0, kernel: false, address: 0, latency: 0),
        count: HostedMachine.maximumProfilingRecords)
    }
    cpu.performance.unit.profiling.slot = index
    cpu.performance.unit.profiling.source = extensionUnit.source
    cpu.performance.unit.profiling.user = register.user
    cpu.performance.unit.profiling.kernel = register.kernel
    cpu.performance.unit.profiling.recordsAddress = extensionUnit.recordsAddress
    cpu.performance.unit.profiling.recordsLatency = extensionUnit.recordsLatency
    cpu.performance.unit.profiling.period = period
    cpu.performance.unit.profiling.until = remaining
    cpu.performance.unit.profiling.capacity = extensionUnit.bufferRecords
    cpu.performance.unit.profiling.head = 0
    cpu.performance.unit.profiling.count = 0
    return true
  }

  /// Stops what `detachSampling` started for `slot`. Samples recorded and
  /// not taken are lost.
  public mutating func endSampling(_ slot: UInt8) {
    guard let cpu = machine.current(), cpu.performance.unit.profiling.slot == Int(slot) else { return }
    cpu.performance.unit.profiling.slot = -1
    cpu.performance.unit.profiling.count = 0
    cpu.performance.unit.profiling.asserting = false
    machine.withdrawPerformanceInterruptIfIdle(from: cpu)
  }

  /// The slot whose detached sampling has recorded samples, as a bit,
  /// acknowledged: the extension no longer asserts the interrupt.
  public mutating func sampled() -> UInt64 {
    guard let cpu = machine.current() else { return 0 }
    let profiling = cpu.performance.unit.profiling
    cpu.performance.unit.profiling.asserting = false
    machine.withdrawPerformanceInterruptIfIdle(from: cpu)
    return profiling.slot >= 0 && profiling.count != 0 ? 1 << UInt64(profiling.slot) : 0
  }

  /// The next sample recorded for `slot`, oldest first; nil when there is
  /// none left.
  public mutating func takeSample(_ slot: UInt8) -> HostedPreciseSample? {
    guard let cpu = machine.current(), cpu.performance.unit.profiling.slot == Int(slot),
      cpu.performance.unit.profiling.count != 0
    else { return nil }
    let profiling = cpu.performance.unit.profiling
    cpu.performance.unit.profiling.head = (profiling.head + 1) % profiling.capacity
    cpu.performance.unit.profiling.count = profiling.count - 1
    return cpu.performance.unit.records[profiling.head]
  }

  /// Samples the extension of the calling CPU could not record because
  /// its buffer was full: what a kernel that empties it too slowly loses.
  public var droppedSampleCount: UInt64 { machine.current()?.performance.unit.profiling.dropped ?? 0 }
}
