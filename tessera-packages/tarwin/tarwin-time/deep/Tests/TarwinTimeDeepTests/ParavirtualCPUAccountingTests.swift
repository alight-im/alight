import TarwinTime
import TarwinTimeDeep
import XCTest

private final class DeepParavirtualStealMemory: @unchecked Sendable {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)

  init() {
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    publish(stolen: 0)
  }

  deinit { memory.deallocate() }

  func publish(stolen: UInt64) {
    memory.storeBytes(of: UInt32(3), toByteOffset: 8, as: UInt32.self)
    memory.storeBytes(of: stolen, toByteOffset: 0, as: UInt64.self)
    memory.storeBytes(of: UInt8(0), toByteOffset: 16, as: UInt8.self)
    memory.storeBytes(of: UInt32(4), toByteOffset: 8, as: UInt32.self)
  }

  func beginUpdate() {
    memory.storeBytes(of: UInt32(5), toByteOffset: 8, as: UInt32.self)
  }

  func finishUpdate(stolen: UInt64) {
    memory.storeBytes(of: stolen, toByteOffset: 0, as: UInt64.self)
    memory.storeBytes(of: UInt8(0), toByteOffset: 16, as: UInt8.self)
    memory.storeBytes(of: UInt32(6), toByteOffset: 8, as: UInt32.self)
  }

  func lane(cpu: UInt64 = 0, cpuCount: UInt64 = 1) -> ParavirtualStealLane? {
    unsafe ParavirtualStealLane(
      cpu: cpu, cpuCount: cpuCount, format: .x64, record: UnsafeRawPointer(memory))
  }
}

private final class DeepParavirtualAccountingHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var events: [String] = []

  func readCounter() -> UInt64 {
    events.append("read")
    return counter
  }

  func programDeadline(_ counter: UInt64) -> Bool {
    events.append("program:\(counter)")
    programmed = counter
    return true
  }

  func cancelDeadline() {
    events.append("cancel")
    programmed = nil
  }
}

private struct DeepParavirtualAccountingBenchmarkHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?

  mutating func readCounter() -> UInt64 { counter }
  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }
  mutating func cancelDeadline() { programmed = nil }
}

final class DeepParavirtualCPUAccountingTests: XCTestCase {
  private func withCPUAccountingComposition<Result>(
    domain: TimerDomain, binding: TimerClockBinding, capacity: Int = 4,
    _ body: (
      inout DeepTimerLane, inout OneShotTimers, DeepDeadlineKey,
      inout ParavirtualCPUChargeMachine, inout ProcessCPUTime, inout ThreadCPUTime,
      DeepParavirtualStealMemory
    ) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var cpuSlots = Array(repeating: TimerSlot(), count: capacity)
    var chargeSlots = Array(repeating: ParavirtualCPUChargeSlot(), count: 1)
    var processLanes = Array(repeating: CPUTimeLane(), count: 1)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            try chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
              try processLanes.withUnsafeMutableBufferPointer { processStorage in
                guard let identities = DeepTimerLaneIdentities(
                  monotonicQueue: 401, bootQueue: 402, center: 403),
                  var lane = DeepTimerLane(
                    monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                    centerStorage: centerStorage, identities: identities, wakesSystem: false),
                  var queue = OneShotTimers(
                    storage: cpuStorage, identity: 404, domain: domain,
                    wakesSystem: false, clockBinding: binding),
                  let source = lane.registerDeadlineSource(token: 404, domain: .monotonic),
                  var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
                  var process = ProcessCPUTime(
                    id: 77, frequency: ParavirtualCPUChargeLane.frequency,
                    lanes: processStorage),
                  var thread = ThreadCPUTime(id: 19, process: 77)
                else {
                  XCTFail("paravirtual CPU accounting composition refused valid storage")
                  throw XCTSkip("composition construction failed")
                }
                let memory = DeepParavirtualStealMemory()
                guard let stealLane = memory.lane(),
                  machine.admit(cpu: 0, lane: stealLane, at: 0, barrier: {}) == .admitted
                else {
                  XCTFail("steal lane must admit")
                  throw XCTSkip("steal lane admission failed")
                }
                return try body(
                  &lane, &queue, source, &machine, &process, &thread, memory)
              }
            }
          }
        }
      }
    }
  }

  func testThreadCPUProjectionUsesTheCoherentChargeSampleAndProgramsComparator() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun(_, let run) = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      memory.finishUpdate(stolen: 30)
      guard case .ended = machine.endThreadAccounting(
        process: &process, thread: &thread, run: run, at: 100, barrier: {})
      else {
        XCTFail("thread run must end")
        return
      }
      let now = try XCTUnwrap(clock.read(counter: 100))
      var hardware = DeepParavirtualAccountingBenchmarkHardware(counter: 100)

      let result = deepPublishParavirtualThreadCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock,
        hardware: &hardware, barrier: {})

      XCTAssertEqual(result.consumedCPUTime, 70)
      XCTAssertTrue(result.replan.mutation)
      XCTAssertEqual(result.replan.comparator, .armed(counter: 331, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 331)
    }
  }

  func testTornChargeEvidencePublishesUnavailableRatherThanAStaleCompare() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      memory.beginUpdate()
      let now = try XCTUnwrap(clock.read(counter: 100))
      var hardware = DeepParavirtualAccountingBenchmarkHardware(counter: 100)

      let result = deepPublishParavirtualThreadCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock,
        hardware: &hardware, barrier: {})

      XCTAssertNil(result.consumedCPUTime)
      XCTAssertTrue(result.replan.mutation)
      XCTAssertEqual(result.replan.comparator, .idle(cancelled: false, uncertain: true))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertNil(hardware.programmed)
    }
  }

  func testWrongCenterKeyIsRejectedBeforeChargeSamplingOrHardwareAccess() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      _ = source
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 999, domain: .boot))
      let now = try XCTUnwrap(clock.read(counter: 100))
      let hardware = DeepParavirtualAccountingHardware()
      var hardwareReference = hardware

      let result = deepPublishParavirtualThreadCPUAccountingAndReplan(
        lane: &lane, source: wrong, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock,
        hardware: &hardwareReference, barrier: {})

      XCTAssertNil(result.consumedCPUTime)
      XCTAssertFalse(result.replan.mutation)
      XCTAssertNil(result.replan.comparator)
      XCTAssertEqual(machine.sample(cpu: 0), 0)
      XCTAssertTrue(hardware.events.isEmpty)
    }
  }

  func testMismatchedMonotonicTokenIsRejectedBeforeParavirtualChargeSampling() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      _ = source
      _ = memory
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      let wrongToken = try XCTUnwrap(
        lane.registerDeadlineSource(token: 999, domain: .monotonic))
      let now = try XCTUnwrap(clock.read(counter: 100))
      let hardware = DeepParavirtualAccountingHardware()
      var hardwareReference = hardware

      let local = deepPublishParavirtualThreadCPUAccountingAndReplan(
        lane: &lane, source: wrongToken, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock,
        hardware: &hardwareReference, barrier: {})
      let remote = deepPublishParavirtualProcessCPUAccountingAndRemoteNeed(
        lane: &lane, source: wrongToken, queue: queue, chargeMachine: &machine,
        process: process, at: now, clock: clock, counter: 100, barrier: {})

      XCTAssertNil(local.consumedCPUTime)
      XCTAssertFalse(local.replan.mutation)
      XCTAssertNil(local.replan.comparator)
      XCTAssertNil(remote.sample)
      XCTAssertFalse(remote.remote.mutation)
      XCTAssertNil(remote.remote.need)
      XCTAssertEqual(machine.sample(cpu: 0), 0)
      XCTAssertTrue(hardware.events.isEmpty)
    }
  }

  func testInterruptSafeThreadFormMasksSamplingPublicationAndProgram() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun(_, let run) = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      memory.finishUpdate(stolen: 30)
      guard case .ended = machine.endThreadAccounting(
        process: &process, thread: &thread, run: run, at: 100, barrier: {})
      else {
        XCTFail("thread run must end")
        return
      }
      let now = try XCTUnwrap(clock.read(counter: 100))
      let hardware = DeepParavirtualAccountingHardware()
      hardware.counter = 100
      var hardwareReference = hardware

      let result = deepPublishParavirtualThreadCPUAccountingAndReplanInterrupts(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock,
        hardware: &hardwareReference, barrier: {},
        mask: {
          hardware.events.append("mask")
          return 55
        },
        restore: { token in
          hardware.events.append("restore:\(token)")
        })

      XCTAssertEqual(result.consumedCPUTime, 70)
      XCTAssertEqual(hardware.events, ["mask", "read", "program:331", "restore:55"])
    }
  }

  func testProcessCPUProjectionSnapshotsConsumersThenStoppedPublicationDisarms() throws {
    try withCPUAccountingComposition(domain: .processCpu, binding: .process(77)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun(_, let run) = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301,
          at: start.withCPUTime(process: 0), tolerance: .strict, cookie: 1))
      memory.finishUpdate(stolen: 30)
      let now = try XCTUnwrap(clock.read(counter: 100))
      var hardware = DeepParavirtualAccountingBenchmarkHardware(counter: 100)

      let running = deepPublishParavirtualProcessCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, at: now, clock: clock, hardware: &hardware, barrier: {})

      XCTAssertEqual(
        running.sample, ProcessCPUAccountingSample(nanoseconds: 70, activeConsumers: 1))
      XCTAssertEqual(running.replan.comparator, .armed(counter: 331, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 331)

      guard case .ended = machine.endThreadAccounting(
        process: &process, thread: &thread, run: run, at: 100, barrier: {})
      else {
        XCTFail("thread run must end")
        return
      }
      let stopped = deepPublishParavirtualProcessCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, at: now, clock: clock, hardware: &hardware, barrier: {})

      XCTAssertEqual(
        stopped.sample, ProcessCPUAccountingSample(nanoseconds: 70, activeConsumers: 0))
      XCTAssertTrue(stopped.replan.mutation)
      XCTAssertEqual(stopped.replan.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testInterruptSafeProcessFormRestoresTheExactMaskTokenOnWrongKey() throws {
    try withCPUAccountingComposition(domain: .processCpu, binding: .process(77)) {
      lane, queue, source, machine, process, thread, memory in
      _ = source
      _ = memory
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 100))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 998, domain: .boot))
      var hardware = DeepParavirtualAccountingBenchmarkHardware(counter: 100)
      var restored = UInt64(0)
      var masks = 0

      let result = deepPublishParavirtualProcessCPUAccountingAndReplanInterrupts(
        lane: &lane, source: wrong, queue: queue, chargeMachine: &machine,
        process: process, at: now, clock: clock, hardware: &hardware, barrier: {},
        mask: {
          masks += 1
          return 91
        },
        restore: { token in restored = token })

      XCTAssertNil(result.sample)
      XCTAssertFalse(result.replan.mutation)
      XCTAssertNil(result.replan.comparator)
      XCTAssertEqual(masks, 1)
      XCTAssertEqual(restored, 91)
    }
  }

  func testThreadRemoteAccountingUsesTheChargeSampleForExactKickEvidence() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun(_, let run) = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      memory.finishUpdate(stolen: 30)
      guard case .ended = machine.endThreadAccounting(
        process: &process, thread: &thread, run: run, at: 100, barrier: {})
      else {
        XCTFail("thread run must end")
        return
      }
      let now = try XCTUnwrap(clock.read(counter: 100))

      let result = deepPublishParavirtualThreadCPUAccountingAndRemoteNeed(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock, counter: 100,
        barrier: {})

      XCTAssertEqual(result.consumedCPUTime, 70)
      XCTAssertTrue(result.remote.mutation)
      XCTAssertEqual(
        result.remote.need,
        DeepRemoteComparatorNeed(action: .program(counter: 331), uncertain: false))
    }
  }

  func testThreadRemoteAccountingTurnsTornChargeEvidenceIntoAKick() throws {
    try withCPUAccountingComposition(domain: .threadCpu, binding: .thread(19)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(thread: 0), tolerance: .strict,
          cookie: 1))
      memory.beginUpdate()
      let now = try XCTUnwrap(clock.read(counter: 100))

      let result = deepPublishParavirtualThreadCPUAccountingAndRemoteNeed(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, thread: thread, at: now, clock: clock, counter: 100,
        barrier: {})

      XCTAssertNil(result.consumedCPUTime)
      XCTAssertTrue(result.remote.mutation)
      let need = try XCTUnwrap(result.remote.need)
      XCTAssertTrue(need.uncertain)
      XCTAssertTrue(need.requiresKick)
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
    }
  }

  func testProcessRemoteAccountingKeepsConsumersAndKickEvidenceCoherent() throws {
    try withCPUAccountingComposition(domain: .processCpu, binding: .process(77)) {
      lane, queue, source, machine, process, thread, memory in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: start.withCPUTime(process: 0), tolerance: .strict,
          cookie: 1))
      memory.finishUpdate(stolen: 30)
      let now = try XCTUnwrap(clock.read(counter: 100))

      let result = deepPublishParavirtualProcessCPUAccountingAndRemoteNeed(
        lane: &lane, source: source, queue: queue, chargeMachine: &machine,
        process: process, at: now, clock: clock, counter: 100, barrier: {})

      XCTAssertEqual(
        result.sample, ProcessCPUAccountingSample(nanoseconds: 70, activeConsumers: 1))
      XCTAssertTrue(result.remote.mutation)
      XCTAssertEqual(
        result.remote.need,
        DeepRemoteComparatorNeed(action: .program(counter: 331), uncertain: false))
    }
  }

  /// The foreign-CPU paravirtual projection is the same scheduler hot path as
  /// the owner-local form, except it must not touch comparator hardware. At a
  /// full queue its cost remains the bounded host sample, root conversion and
  /// center/belief inspection.
  func testParavirtualThreadRemoteProjectionBenchmarkAtFullQueueScale() throws {
    try withCPUAccountingComposition(
      domain: .threadCpu, binding: .thread(19), capacity: 1_024
    ) { lane, queue, source, machine, process, thread, memory in
      _ = memory
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      for index in 0..<1_024 {
        XCTAssertNotNil(
          queue.arm(
            deadline: 500 + UInt64(index) * 3, at: start.withCPUTime(thread: 0),
            tolerance: .strict, cookie: UInt64(index + 1)))
      }
      var tick = UInt64(0)
      var observed = UInt64(0)
      withUnsafePointer(to: process) { processPointer in
        withUnsafePointer(to: thread) { threadPointer in
          withUnsafePointer(to: queue) { queuePointer in
            withUnsafeMutablePointer(to: &lane) { lanePointer in
              withUnsafeMutablePointer(to: &machine) { machinePointer in
                measure {
                  for _ in 0..<64 {
                    tick &+= 1
                    let now = SystemTime(monotonic: tick, boot: tick, utc: nil)
                    let result = deepPublishParavirtualThreadCPUAccountingAndRemoteNeed(
                      lane: &lanePointer.pointee, source: source, queue: queuePointer.pointee,
                      chargeMachine: &machinePointer.pointee,
                      process: processPointer.pointee, thread: threadPointer.pointee,
                      at: now, clock: clock, counter: tick, barrier: {})
                    if case .program(let counter)? = result.remote.need?.action {
                      observed &+= counter
                    }
                  }
                }
              }
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
      XCTAssertEqual(queue.count, 1_024)
    }
  }

  /// The paravirtual projection is a scheduler hot path. A full queue must
  /// cost a bounded host-record read, heap-root checkpoint conversion, center
  /// repair and comparator update — never a scan of the timers behind it.
  func testParavirtualThreadCPUProjectionBenchmarkAtFullQueueScale() throws {
    try withCPUAccountingComposition(
      domain: .threadCpu, binding: .thread(19), capacity: 1_024
    ) { lane, queue, source, machine, process, thread, memory in
      _ = memory
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      guard case .begun = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
      else {
        XCTFail("thread run must begin")
        return
      }
      for index in 0..<1_024 {
        XCTAssertNotNil(
          queue.arm(
            deadline: 500 + UInt64(index) * 3, at: start.withCPUTime(thread: 0),
            tolerance: .strict, cookie: UInt64(index + 1)))
      }
      var hardware = DeepParavirtualAccountingBenchmarkHardware()
      var tick = UInt64(0)
      var observed = UInt64(0)
      withUnsafePointer(to: process) { processPointer in
        withUnsafePointer(to: thread) { threadPointer in
          withUnsafePointer(to: queue) { queuePointer in
            withUnsafeMutablePointer(to: &lane) { lanePointer in
              withUnsafeMutablePointer(to: &machine) { machinePointer in
                measure {
                  for _ in 0..<64 {
                    tick &+= 1
                    hardware.counter = tick
                    let now = SystemTime(monotonic: tick, boot: tick, utc: nil)
                    let result = deepPublishParavirtualThreadCPUAccountingAndReplan(
                      lane: &lanePointer.pointee, source: source, queue: queuePointer.pointee,
                      chargeMachine: &machinePointer.pointee,
                      process: processPointer.pointee, thread: threadPointer.pointee,
                      at: now, clock: clock, hardware: &hardware, barrier: {})
                    if case .armed(let counter, _, _)? = result.replan.comparator {
                      observed &+= counter
                    }
                  }
                }
              }
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
      XCTAssertEqual(queue.count, 1_024)
    }
  }
}
