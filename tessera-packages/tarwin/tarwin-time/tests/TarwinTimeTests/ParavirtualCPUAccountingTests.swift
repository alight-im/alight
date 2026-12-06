import TarwinTime
import Testing

/// Versioned x64 steal-memory backing for scheduler-accounting composition
/// tests. Committed updates and deliberately torn updates use the real wire
/// shape so retry behavior is tested rather than simulated by a flag.
private final class CPUAccountingStealMemory: @unchecked Sendable {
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

  func lane(cpu: UInt64, cpuCount: UInt64) -> ParavirtualStealLane? {
    unsafe ParavirtualStealLane(
      cpu: cpu, cpuCount: cpuCount, format: .x64, record: UnsafeRawPointer(memory))
  }
}

@Suite struct ParavirtualCPUAccountingCompositionTests {
  @Test func endAndBeginPairChargeCursorWithExactProcessRunTokens() throws {
    let memory = CPUAccountingStealMemory()
    memory.publish(stolen: 100)
    let stealLane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 1)
    var processLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 1)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      processLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 22, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread = ThreadCPUTime(id: 7, process: 22)
        else { Issue.record("accounting objects must construct"); return }
        #expect(machine.admit(cpu: 0, lane: stealLane, at: 0, barrier: {}) == .admitted)

        let begin = machine.beginThreadAccounting(
          process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
        guard case .begun(let beginSample, let firstRun) = begin else {
          Issue.record("initial thread run did not begin")
          return
        }
        #expect(beginSample.elapsed == 0)
        #expect(beginSample.chargeable == 0)
        #expect(firstRun.cpu == 0)

        memory.finishUpdate(stolen: 130)
        let end = machine.endThreadAccounting(
          process: &process, thread: &thread, run: firstRun, at: 100, barrier: {})
        #expect(
          end == .ended(ParavirtualCPUChargeSample(
            cpu: 0, occupancy: .thread, elapsed: 100, ran: 70, stolen: 30,
            chargeable: 70)))
        #expect(
          machine.sampleThreadCPUTime(
            process: process, thread: thread, at: 100, barrier: {}) == 70)

        // The 20 ns handoff gap is consumed but never enters the cursor. The
        // next run therefore starts at 70 rather than inheriting kernel-only time.
        let secondBegin = machine.beginThreadAccounting(
          process: &process, thread: &thread, cpu: 0, at: 120, barrier: {})
        guard case .begun(let handoff, let secondRun) = secondBegin else {
          Issue.record("second thread run did not begin")
          return
        }
        #expect(handoff.elapsed == 20)
        #expect(handoff.ran == 20)
        #expect(handoff.chargeable == 70)

        let secondEnd = machine.endThreadAccounting(
          process: &process, thread: &thread, run: secondRun, at: 200, barrier: {})
        #expect(
          secondEnd == .ended(ParavirtualCPUChargeSample(
            cpu: 0, occupancy: .thread, elapsed: 80, ran: 80, stolen: 0,
            chargeable: 150)))
        #expect(
          machine.sampleThreadCPUTime(
            process: process, thread: thread, at: 200, barrier: {}) == 150)
        #expect(
          machine.sampleProcessCPUAccounting(
            process: process, at: 200, barrier: {}) == ProcessCPUAccountingSample(
              nanoseconds: 150, activeConsumers: 0))
      }
    }
  }

  @Test func tornEndConsumesNothingAndRetryClosesTheWholeRun() throws {
    let memory = CPUAccountingStealMemory()
    memory.publish(stolen: 10)
    let stealLane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 1)
    var processLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 1)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      processLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 23, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread = ThreadCPUTime(id: 8, process: 23)
        else { Issue.record("accounting objects must construct"); return }
        #expect(machine.admit(cpu: 0, lane: stealLane, at: 0, barrier: {}) == .admitted)
        guard case .begun(_, let run) = machine.beginThreadAccounting(
          process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
        else { Issue.record("run must begin"); return }

        memory.beginUpdate()
        #expect(
          machine.endThreadAccounting(
            process: &process, thread: &thread, run: run, at: 100, barrier: {})
            == .chargeRefused(.unavailable))

        memory.finishUpdate(stolen: 20)
        let retry = machine.endThreadAccounting(
          process: &process, thread: &thread, run: run, at: 250, barrier: {})
        #expect(
          retry == .ended(ParavirtualCPUChargeSample(
            cpu: 0, occupancy: .thread, elapsed: 250, ran: 240, stolen: 10,
            chargeable: 240)))
        #expect(
          machine.sampleThreadCPUTime(
            process: process, thread: thread, at: 250, barrier: {}) == 240)
      }
    }
  }

  @Test func processClockRefusalPreservesTheConsumedChargeBoundaryAsEvidence() throws {
    let memory = CPUAccountingStealMemory()
    memory.publish(stolen: 40)
    let stealLane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 1)
    var processLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 1)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      processLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 24, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread = ThreadCPUTime(id: 9, process: 24),
          var wrongThread = ThreadCPUTime(id: 10, process: 24)
        else { Issue.record("accounting objects must construct"); return }
        #expect(machine.admit(cpu: 0, lane: stealLane, at: 0, barrier: {}) == .admitted)
        guard case .begun(_, let run) = machine.beginThreadAccounting(
          process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
        else { Issue.record("run must begin"); return }

        memory.finishUpdate(stolen: 50)
        let refusal = machine.endThreadAccounting(
          process: &process, thread: &wrongThread, run: run, at: 100, barrier: {})
        #expect(
          refusal == .processClockRefused(ParavirtualCPUChargeSample(
            cpu: 0, occupancy: .thread, elapsed: 100, ran: 90, stolen: 10,
            chargeable: 90)))
        #expect(machine.sample(cpu: 0) == 90)
      }
    }
  }

  @Test func processSampleUsesOneMonotonicInstantAcrossActiveVirtualCPUs() throws {
    let firstMemory = CPUAccountingStealMemory()
    let secondMemory = CPUAccountingStealMemory()
    firstMemory.publish(stolen: 0)
    secondMemory.publish(stolen: 0)
    let firstLane = try #require(firstMemory.lane(cpu: 0, cpuCount: 2))
    let secondLane = try #require(secondMemory.lane(cpu: 1, cpuCount: 2))
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 2)
    var processLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 2)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      processLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 25, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread0 = ThreadCPUTime(id: 11, process: 25),
          var thread1 = ThreadCPUTime(id: 12, process: 25)
        else { Issue.record("machine accounting objects must construct"); return }
        #expect(machine.admit(cpu: 0, lane: firstLane, at: 0, barrier: {}) == .admitted)
        #expect(machine.admit(cpu: 1, lane: secondLane, at: 0, barrier: {}) == .admitted)
        guard case .begun(_, let run0) = machine.beginThreadAccounting(
          process: &process, thread: &thread0, cpu: 0, at: 0, barrier: {}),
          case .begun(_, let run1) = machine.beginThreadAccounting(
            process: &process, thread: &thread1, cpu: 1, at: 0, barrier: {})
        else { Issue.record("both process lanes must begin"); return }

        firstMemory.finishUpdate(stolen: 30)
        secondMemory.finishUpdate(stolen: 10)
        #expect(
          machine.sampleProcessCPUAccounting(process: process, at: 100, barrier: {})
            == ProcessCPUAccountingSample(nanoseconds: 160, activeConsumers: 2))
        #expect(
          machine.sampleThreadCPUTime(
            process: process, thread: thread0, at: 100, barrier: {}) == 70)
        #expect(
          machine.sampleThreadCPUTime(
            process: process, thread: thread1, at: 100, barrier: {}) == 90)

        // Live reads committed host evidence in the charge lanes but not in
        // the process clock. Closing the runs still charges exactly the full
        // cursor deltas since their starts; nothing is lost or double-counted.
        #expect(
          machine.endThreadAccounting(
            process: &process, thread: &thread0, run: run0, at: 150, barrier: {})
            == .ended(ParavirtualCPUChargeSample(
              cpu: 0, occupancy: .thread, elapsed: 50, ran: 50, stolen: 0,
              chargeable: 120)))
        #expect(
          machine.endThreadAccounting(
            process: &process, thread: &thread1, run: run1, at: 150, barrier: {})
            == .ended(ParavirtualCPUChargeSample(
              cpu: 1, occupancy: .thread, elapsed: 50, ran: 50, stolen: 0,
              chargeable: 140)))
        #expect(
          machine.sampleProcessCPUAccounting(process: process, at: 150, barrier: {})
            == ProcessCPUAccountingSample(nanoseconds: 260, activeConsumers: 0))
      }
    }
  }
}
