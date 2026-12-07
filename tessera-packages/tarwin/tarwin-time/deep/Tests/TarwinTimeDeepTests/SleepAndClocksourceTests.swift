import TarwinTime
import TarwinTimeDeep
import XCTest

private struct ExactOnlyHardware: CalibrationHardware {
  var counter: UInt64

  mutating func readCounter() -> UInt64? { counter }
  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

private struct X64ClockStartMemory: FirmwareTableMemory {
  private(set) var reads = 0

  mutating func byte(at physical: UInt64) -> UInt8? {
    reads += 1
    return nil
  }
}

private struct X64ClockStartBus: PlatformTimerBus {
  var counter: UInt64
  private(set) var counterReads = 0

  mutating func readCounter() -> UInt64? {
    counterReads += 1
    return counter
  }

  mutating func port32(_ port: UInt64) -> UInt32? { nil }
  mutating func register32(_ physical: UInt64) -> UInt32? { nil }
  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool { false }
  mutating func relax() {}
}

private func x64ClockStartLeaf(_ leaf: UInt32) -> X64CpuidLeaf {
  switch leaf {
  case 0: return (0x16, 0, 0, 0)
  // 8 MHz × 125/1 is exactly one GHz.
  case 0x15: return (1, 125, 8_000_000, 0)
  default: return (0, 0, 0, 0)
  }
}

private func x64Little(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
}

private func x64Seal(_ table: [UInt8], checksumAt: Int, over count: Int? = nil) -> [UInt8] {
  var table = table
  table[checksumAt] = 0
  let sum = table.prefix(count ?? table.count).reduce(UInt8(0)) { $0 &+ $1 }
  table[checksumAt] = 0 &- sum
  return table
}

private func x64Table(_ signature: String, body: [UInt8]) -> [UInt8] {
  var bytes = Array(signature.utf8) + x64Little(UInt64(36 + body.count), 4)
  bytes += [1, 0] + Array("TARWIN".utf8) + Array("DEEPTIME".utf8)
  bytes += x64Little(1, 4) + Array("TWIN".utf8) + x64Little(1, 4) + body
  return x64Seal(bytes, checksumAt: 9)
}

/// The smallest ACPI machine that exercises the real table-discovery path:
/// a revision-2 root pointer, an XSDT with one HPET entry and a memory
/// register block at `x64EventTimerBase`.
private struct X64ClockStartACPIMemory: FirmwareTableMemory {
  static let root: UInt64 = 0x8000
  static let xsdt: UInt64 = 0x9000
  static let hpet: UInt64 = 0xa000

  var bytes: [UInt64: UInt8]
  private(set) var reads = 0

  init() {
    var bytes: [UInt64: UInt8] = [:]
    func place(_ table: [UInt8], at physical: UInt64) {
      for (index, byte) in table.enumerated() { bytes[physical + UInt64(index)] = byte }
    }

    var hpetBody = x64Little(0x5457_0001, 4) + [0, 32, 0, 0]
    hpetBody += x64Little(x64EventTimerBase, 8) + [0, 0, 0, 0]
    place(x64Table("HPET", body: hpetBody), at: Self.hpet)
    place(x64Table("XSDT", body: x64Little(Self.hpet, 8)), at: Self.xsdt)

    var root = Array("RSD PTR ".utf8) + [0] + Array("TARWIN".utf8) + [2]
    root += x64Little(0, 4)
    root = x64Seal(root, checksumAt: 8, over: 20)
    root += x64Little(36, 4) + x64Little(Self.xsdt, 8) + [0, 0, 0, 0]
    place(x64Seal(root, checksumAt: 32), at: Self.root)
    self.bytes = bytes
  }

  mutating func byte(at physical: UInt64) -> UInt8? {
    reads += 1
    return bytes[physical]
  }
}

private let x64EventTimerBase: UInt64 = 0xfed0_0000

/// A one-nanosecond architectural counter and a ten-megahertz event timer
/// whose register reads cost machine time. The calibration therefore makes
/// real progress on a controlled machine without a scheduler or a wait
/// primitive, exactly as early boot does by polling the reference.
private struct X64ClockStartReferenceBus: PlatformTimerBus {
  var timeNS: UInt64 = 1_000
  var eventStartedAt: UInt64?
  var counterReads: [UInt64] = []
  var writes: [(UInt64, UInt32)] = []

  mutating func readCounter() -> UInt64? {
    counterReads.append(timeNS)
    timeNS += 5
    return counterReads.last
  }

  mutating func port32(_ port: UInt64) -> UInt32? { nil }

  mutating func register32(_ physical: UInt64) -> UInt32? {
    guard physical >= x64EventTimerBase, physical < x64EventTimerBase + 1_024 else { return nil }
    let offset = physical - x64EventTimerBase
    let value: UInt32
    switch offset {
    case 0x00: value = 1
    case 0x04: value = 100_000_000  // 100 ns a count, ten megahertz
    case 0x10: value = eventStartedAt == nil ? 0 : 1
    case 0xf0:
      value = eventStartedAt.map { UInt32(truncatingIfNeeded: (timeNS - $0) / 100) } ?? 0
    default: value = 0
    }
    timeNS += 120
    return value
  }

  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool {
    guard physical == x64EventTimerBase + 0x10 else { return false }
    writes.append((physical, value))
    if value & 1 != 0, eventStartedAt == nil { eventStartedAt = timeNS }
    timeNS += 20
    return true
  }

  mutating func relax() {}
}

final class DeepSleepAndClocksourceTests: XCTestCase {
  private func withLane<Result>(
    wakesSystem: Bool = true,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 32)
    var bootSlots = Array(repeating: TimerSlot(), count: 32)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage,
            identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
            wakesSystem: wakesSystem)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testLaneSleepFoldUsesOnlyMarkedBootWakeSources() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)

      let wake = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0,
          tolerance: .strict, cookie: 2, wakeSource: true))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .atBoot(1_000))
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .alarm(counter: 1_000, boot: 1_000))

      XCTAssertTrue(lane.setWakeSource(wake, false, clock: clock, counter: 0))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
    }
  }

  func testLaneSleepFoldRefusesMonotonicWakeWithoutTreatingOrdinaryTimersAsAlarms() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)

      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 2, wakeSource: true))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .refuseMonotonicWakeSource)
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .refuseMonotonicWakeSource)
    }
  }

  func testLaneSleepFoldIgnoresComparatorCenterEvidenceFromExternalSources() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let external = try XCTUnwrap(lane.registerDeadlineSource(token: 99, domain: .boot))
      XCTAssertTrue(lane.publishDeadlineSource(external, publication: .windowEnd(10)))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(lane.nextDeadline(at: now)?.boot, 10)
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)
    }
  }

  func testSleepPlanProgramsOnlyAFutureWakeSourceWindow() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var owed = SystemSleepTimers()
    owed.includeTimerObjects(nextWakeBoot: 1_000, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: owed),
      .alarm(counter: 1_000, boot: 1_000))
  }

  func testSleepPlanRefusesAMonotonicWakeSourceAndAWakeAlreadyOwed() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var monotonic = SystemSleepTimers()
    monotonic.includeTimerObjects(nextWakeBoot: nil, monotonicWakeSources: 1, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: monotonic),
      .refuseMonotonicWakeSource)

    var due = SystemSleepTimers()
    due.includeTimerObjects(nextWakeBoot: 0, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: due),
      .wakeAlreadyDue(boot: 0))
  }

  func testSleepPlanWithoutAWakeSourceNeedsNoAlarm() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: SystemSleepTimers()),
      .noAlarm)
  }

  func testSleepElapsedUsesTheIndependentCounterFrequency() throws {
    XCTAssertEqual(deepSleepElapsedNS(ticks: 500_000_000, frequency: 1_000_000_000), 500_000_000)
    XCTAssertEqual(deepSleepElapsedNS(ticks: 1, frequency: 3), 333_333_333)
    XCTAssertNil(deepSleepElapsedNS(ticks: 1, frequency: 0))
  }

  func testDirectClockStartCalibratesThenTakesItsEpoch() throws {
    var hardware = ExactOnlyHardware(counter: 42)
    let started = deepClockStart(
      report: .exact(1_000_000_000), reference: nil, hardware: &hardware)
    switch started {
    case .failure(let failure): XCTFail("clock start failed: \(failure)")
    case .success(let start):
      XCTAssertEqual(start.frequency, 1_000_000_000)
      XCTAssertEqual(start.originCounter, 42)
      XCTAssertEqual(start.evidence, .reported)
      let time = try XCTUnwrap(start.clocks.read(counter: 42))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 0)
    }
  }

  func testClockStartHasNoClockWhenNothingStatesAFrequency() throws {
    var hardware = ExactOnlyHardware(counter: 0)
    switch deepClockStart(report: .none, reference: nil, hardware: &hardware) {
    case .failure(.calibration(.noFrequency)): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("accepted no frequency")
    }
  }

  func testX64ClockStartDecodesCpuidAndTakesTheEpochAfterCalibration() throws {
    var memory = X64ClockStartMemory()
    var bus = X64ClockStartBus(counter: 42)
    let started = deepX64ClockStart(
      cpu: 0, currentCPU: { 0 },
      cpuid: x64ClockStartLeaf, acpiRootPointer: 0, memory: &memory, bus: &bus)
    switch started {
    case .failure(let failure): XCTFail("x64 clock start failed: \(failure)")
    case .success(let start):
      XCTAssertEqual(start.frequency, 1_000_000_000)
      XCTAssertEqual(start.evidence, .reported)
      XCTAssertEqual(start.cpu, 0)
      XCTAssertNil(start.reference)
      XCTAssertEqual(start.originCounter, 42)
      XCTAssertEqual(bus.counterReads, 1, "the only counter read is the post-calibration epoch")
      let time = try XCTUnwrap(start.clocks.read(counter: 42))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 0)
    }
    XCTAssertEqual(memory.reads, 0, "a zero ACPI root means no ACPI, not damaged firmware")
  }

  func testX64ClockStartCorroboratesThroughAcpiBeforeTakingTheEpoch() throws {
    var memory = X64ClockStartACPIMemory()
    var bus = X64ClockStartReferenceBus()
    let started = deepX64ClockStart(
      cpu: 0, currentCPU: { 0 },
      cpuid: x64ClockStartLeaf, acpiRootPointer: X64ClockStartACPIMemory.root,
      memory: &memory, bus: &bus)
    switch started {
    case .failure(let failure): XCTFail("x64 ACPI clock start failed: \(failure)")
    case .success(let start):
      XCTAssertEqual(start.frequency, 1_000_000_000)
      XCTAssertEqual(start.evidence, .corroborated)
      XCTAssertEqual(start.reference, .eventTimer)
      let first = try XCTUnwrap(bus.counterReads.first)
      let last = try XCTUnwrap(bus.counterReads.last)
      XCTAssertGreaterThan(bus.counterReads.count, 1, "the reference comparison read the counter")
      XCTAssertGreaterThan(last, first, "calibration time passes before the epoch sample")
      XCTAssertEqual(start.originCounter, last)
      XCTAssertFalse(bus.writes.isEmpty, "the halted event timer was started through its registers")
    }
    XCTAssertGreaterThan(memory.reads, 0)
  }

  func testX64ClockStartRefusesForeignOrUnknownCPUBeforeFirmwareEvidence() {
    var memory = X64ClockStartMemory()
    var bus = X64ClockStartBus(counter: 42)
    switch deepX64ClockStart(
      cpu: 0, currentCPU: { 1 },
      cpuid: x64ClockStartLeaf, acpiRootPointer: 1, memory: &memory, bus: &bus)
    {
    case .failure(.wrongCPU): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("CPU 1 evidence constructed a CPU 0 clock start")
    }
    XCTAssertEqual(memory.reads, 0)
    XCTAssertEqual(bus.counterReads, 0)

    switch deepX64ClockStart(
      cpu: 0, currentCPU: { nil },
      cpuid: x64ClockStartLeaf, acpiRootPointer: 1, memory: &memory, bus: &bus)
    {
    case .failure(.cpuUnavailable): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("unknown CPU evidence constructed a clock start")
    }
    XCTAssertEqual(memory.reads, 0)
    XCTAssertEqual(bus.counterReads, 0)

    var cpuReads = 0
    switch deepX64ClockStart(
      cpu: 0,
      currentCPU: {
        cpuReads += 1
        return cpuReads == 1 ? 0 : 1
      },
      cpuid: x64ClockStartLeaf, acpiRootPointer: 0, memory: &memory, bus: &bus)
    {
    case .failure(.wrongCPU): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("a migrated epoch sample constructed a clock start")
    }
    XCTAssertEqual(cpuReads, 2)
    XCTAssertEqual(bus.counterReads, 0)
  }

  func testX64ClockStartFailureNeverTakesAClockEpoch() {
    var memory = X64ClockStartMemory()
    var bus = X64ClockStartBus(counter: 42)
    switch deepX64ClockStart(
      cpu: 0, currentCPU: { 0 },
      cpuid: x64ClockStartLeaf, acpiRootPointer: 1, memory: &memory, bus: &bus)
    {
    case .failure(.calibration(.referenceUnreadable)): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("unreadable ACPI firmware became no-reference evidence")
    }
    XCTAssertEqual(bus.counterReads, 0)

    func nominalLeaf(_ leaf: UInt32) -> X64CpuidLeaf {
      switch leaf {
      case 0: return (0x16, 0, 0, 0)
      case 0x16: return (1_000, 0, 0, 0)
      default: return (0, 0, 0, 0)
      }
    }
    memory = X64ClockStartMemory()
    bus = X64ClockStartBus(counter: 42)
    switch deepX64ClockStart(
      cpu: 0, currentCPU: { 0 },
      cpuid: nominalLeaf, acpiRootPointer: 0, memory: &memory, bus: &bus)
    {
    case .failure(.calibration(.noFrequency)): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("nominal CPUID frequency became exact clock evidence")
    }
    XCTAssertEqual(bus.counterReads, 0)
  }

  /// The complete composition is boot-once evidence work. Repeating
  /// independent starts at machine scale keeps its fixed CPUID decode,
  /// calibration handoff and clock construction cost visible without
  /// measuring scheduler, timer or later clock-update work.
  func testX64ClockStartBenchmarkAtMachineScale() {
    measure {
      var started = 0
      for ordinal in 0..<4_096 {
        var memory = X64ClockStartMemory()
        var bus = X64ClockStartBus(counter: UInt64(ordinal))
        if case .success = deepX64ClockStart(
          cpu: 0, currentCPU: { 0 },
          cpuid: x64ClockStartLeaf, acpiRootPointer: 0, memory: &memory, bus: &bus)
        {
          started += 1
        }
      }
      XCTAssertEqual(started, 4_096)
    }
  }

  func testCounterSynchronizationPolicyScalesWithTheCounter() throws {
    let fast = try XCTUnwrap(DeepCounterSynchronization(frequency: 1_000_000_000))
    let slow = try XCTUnwrap(DeepCounterSynchronization(frequency: 1_000_000))
    XCTAssertGreaterThan(fast.minimumTicks, slow.minimumTicks)
    XCTAssertGreaterThan(fast.maximumSpan, slow.maximumSpan)
    XCTAssertLessThanOrEqual(fast.minimumTicks, fast.maximumSpan)
    XCTAssertNil(DeepCounterSynchronization(frequency: 0))
  }
}
