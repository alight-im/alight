import TarwinTime
import Testing

/// Host-writeable x64 steal record for charge-composition tests. The writer
/// follows the versioned consistent-copy contract rather than mutating the
/// payload atomically, so torn and committed samples have their real wire
/// meanings.
private final class ChargeStealMemory: @unchecked Sendable {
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

@Suite struct ParavirtualCPUChargeTests {
  @Test func threadOccupancyAdvancesOnlyTheHostRunPartAndIdleNeverCharges() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 100)
    let lane = try #require(memory.lane())
    var charge = try #require(
      ParavirtualCPUChargeLane(lane: lane, at: 1_000, barrier: {}))
    #expect(charge.chargeCounter == 0)

    memory.finishUpdate(stolen: 130)
    let first = charge.account(occupancy: .thread, at: 1_100, barrier: {})
    #expect(
      first == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 100, ran: 70, stolen: 30,
        chargeable: 70)))
    #expect(charge.chargeCounter == 70)

    let idle = charge.account(occupancy: .idle, at: 1_200, barrier: {})
    #expect(
      idle == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .idle, elapsed: 100, ran: 100, stolen: 0,
        chargeable: 70)))
    #expect(charge.chargeCounter == 70)

    memory.finishUpdate(stolen: 150)
    let second = charge.account(occupancy: .thread, at: 1_300, barrier: {})
    #expect(
      second == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 100, ran: 80, stolen: 20,
        chargeable: 150)))
    #expect(charge.chargeCounter == 150)
  }

  @Test func tornSampleConsumesNoIntervalAndRetryAccountsTheWholeElapsedTime() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 10)
    let lane = try #require(memory.lane())
    var charge = try #require(ParavirtualCPUChargeLane(lane: lane, at: 0, barrier: {}))

    memory.beginUpdate()
    #expect(charge.account(occupancy: .thread, at: 100, barrier: {}) == .unavailable)
    #expect(charge.chargeCounter == 0)

    memory.finishUpdate(stolen: 20)
    let retry = charge.account(occupancy: .thread, at: 250, barrier: {})
    #expect(
      retry == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 250, ran: 240, stolen: 10,
        chargeable: 240)))
  }

  @Test func monotonicRegressionAndBackwardsHostTotalsTerminateDistinctly() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 100)
    let lane = try #require(memory.lane())
    var backwardsMonotonic = try #require(
      ParavirtualCPUChargeLane(lane: lane, at: 100, barrier: {}))
    #expect(
      backwardsMonotonic.account(occupancy: .thread, at: 99, barrier: {})
        == .monotonicRegressed(previous: 100, current: 99))
    #expect(
      backwardsMonotonic.account(occupancy: .thread, at: 200, barrier: {}) == .corrupted)

    var stealRegression = try #require(
      ParavirtualCPUChargeLane(lane: lane, at: 100, barrier: {}))
    memory.finishUpdate(stolen: 90)
    #expect(
      stealRegression.account(occupancy: .thread, at: 200, barrier: {})
        == .stealRegressed(previous: 100, current: 90))
    memory.finishUpdate(stolen: 200)
    #expect(
      stealRegression.account(occupancy: .thread, at: 300, barrier: {}) == .corrupted)
  }

  @Test func machineAdmissionBindsExactCPUIdentityAndExposesCounterSamples() throws {
    let firstMemory = ChargeStealMemory()
    let secondMemory = ChargeStealMemory()
    firstMemory.publish(stolen: 7)
    secondMemory.publish(stolen: 11)
    var slots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      guard var machine = unsafe ParavirtualCPUChargeMachine(storage: storage)
      else { Issue.record("machine table must construct"); return }
      #expect(machine.cpuCount == 2)
      #expect(machine.sample(cpu: 0) == nil)

      guard let wrongLane = secondMemory.lane(cpu: 1, cpuCount: 2)
      else { Issue.record("second lane must bind"); return }
      #expect(
        machine.admit(cpu: 0, lane: wrongLane, at: 0, barrier: {}) == .laneMismatch)
      #expect(
        machine.account(
          cpu: 2, occupancy: ParavirtualCPUOccupancy.thread, at: 0, barrier: {})
          == .invalidCPU)
      #expect(
        machine.account(
          cpu: 0, occupancy: ParavirtualCPUOccupancy.thread, at: 0, barrier: {})
          == .unadmitted)

      guard let lane0 = firstMemory.lane(cpu: 0, cpuCount: 2)
      else { Issue.record("first lane must bind"); return }
      #expect(machine.admit(cpu: 0, lane: lane0, at: 0, barrier: {}) == .admitted)
      #expect(machine.sample(cpu: 0) == 0)
      #expect(machine.admit(cpu: 0, lane: lane0, at: 0, barrier: {}) == .duplicate)

      firstMemory.finishUpdate(stolen: 27)
      let boundary = machine.account(
        cpu: 0, occupancy: ParavirtualCPUOccupancy.thread, at: 50, barrier: {})
      #expect(
        boundary == ParavirtualCPUChargeBoundary.outcome(.advanced(ParavirtualCPUChargeSample(
          cpu: 0, occupancy: .thread, elapsed: 50, ran: 30, stolen: 20,
          chargeable: 30))))
      #expect(machine.sample(cpu: 0) == 30)
    }
  }

  @Test func chargeCursorDrivesExistingThreadAndProcessCPUAccountingExactly() throws {
    let memory = ChargeStealMemory()
    guard let lane = memory.lane(cpu: 0, cpuCount: 1)
    else { Issue.record("lane must bind"); return }
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 1)
    var cpuLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 1)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      cpuLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 10, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread = ThreadCPUTime(id: 7, process: 10)
        else { Issue.record("accounting composition must construct"); return }
        #expect(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}) == .admitted)

        guard let initial = machine.sample(cpu: 0),
          let run = process.begin(&thread, on: 0, counter: initial)
        else { Issue.record("initial run must begin"); return }
        memory.finishUpdate(stolen: 30)
        guard case .outcome(.advanced(let first)) = machine.account(
          cpu: 0, occupancy: ParavirtualCPUOccupancy.thread, at: 100, barrier: {})
        else { Issue.record("first thread boundary did not account"); return }
        #expect(first.chargeable == 70)
        #expect(process.end(run, thread: &thread, counter: first.chargeable))
        #expect(process.processAccounting { machine.sample(cpu: $0) } == ProcessCPUAccountingSample(
          nanoseconds: 70, activeConsumers: 0))

        // A coarse 200 ns stolen publication covers more than this 100 ns
        // interval. The cursor does not move backwards and does not invent time:
        // this boundary charges zero and the uncharged theft carries forward.
        guard let secondStart = machine.sample(cpu: 0),
          let secondRun = process.begin(&thread, on: 0, counter: secondStart)
        else { Issue.record("second run must begin"); return }
        memory.finishUpdate(stolen: 200)
        guard case .outcome(.advanced(let second)) = machine.account(
          cpu: 0, occupancy: ParavirtualCPUOccupancy.thread, at: 200, barrier: {})
        else { Issue.record("coarse theft boundary did not account"); return }
        #expect(second.ran == 0)
        #expect(second.stolen == 100)
        #expect(second.chargeable == 70)
        #expect(process.end(secondRun, thread: &thread, counter: second.chargeable))

        guard let thirdStart = machine.sample(cpu: 0),
          let thirdRun = process.begin(&thread, on: 0, counter: thirdStart)
        else { Issue.record("third run must begin"); return }
        guard case .outcome(.advanced(let third)) = machine.account(
          cpu: 0, occupancy: ParavirtualCPUOccupancy.thread, at: 300, barrier: {})
        else { Issue.record("carry-over boundary did not account"); return }
        #expect(third.ran == 30)
        #expect(third.stolen == 70)
        #expect(third.chargeable == 100)
        #expect(process.end(thirdRun, thread: &thread, counter: third.chargeable))
        #expect(process.processAccounting { machine.sample(cpu: $0) } == ProcessCPUAccountingSample(
          nanoseconds: 100, activeConsumers: 0))
      }
    }
  }

  @Test func idleIntervalsDoNotContaminateTheNextRunBaseline() throws {
    let memory = ChargeStealMemory()
    let lane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var charge = try #require(ParavirtualCPUChargeLane(lane: lane, at: 0, barrier: {}))
    _ = charge.account(occupancy: .idle, at: 1_000, barrier: {})
    #expect(charge.chargeCounter == 0)

    memory.finishUpdate(stolen: 40)
    let boundary = charge.account(occupancy: .thread, at: 1_100, barrier: {})
    #expect(
      boundary == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 100, ran: 60, stolen: 40,
        chargeable: 60)))
  }

  @Test func previewProjectsLiveThreadTimeWithoutConsumingTheInterval() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 10)
    let lane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var charge = try #require(ParavirtualCPUChargeLane(lane: lane, at: 0, barrier: {}))

    memory.finishUpdate(stolen: 40)
    let first = charge.preview(occupancy: .thread, at: 100, barrier: {})
    #expect(
      first == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 100, ran: 70, stolen: 30,
        chargeable: 70)))
    #expect(charge.chargeCounter == 0)

    // The same host publication projected farther into the future remains
    // monotonic. Had the first preview consumed either monotonic or stolen
    // state, this answer would be smaller; had it charged the lifetime theft
    // again, it would be larger.
    let second = charge.preview(occupancy: .thread, at: 150, barrier: {})
    #expect(
      second == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .thread, elapsed: 150, ran: 120, stolen: 30,
        chargeable: 120)))
    #expect(charge.chargeCounter == 0)

    let committed = charge.account(occupancy: .thread, at: 150, barrier: {})
    #expect(committed == second)
    #expect(charge.chargeCounter == 120)
  }

  @Test func previewPreservesOccupancyTornSamplesAndExactFailureEvidence() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 100)
    let lane = try #require(memory.lane(cpu: 0, cpuCount: 1))
    var charge = try #require(ParavirtualCPUChargeLane(lane: lane, at: 50, barrier: {}))

    let idle = charge.preview(occupancy: .idle, at: 150, barrier: {})
    #expect(
      idle == .advanced(ParavirtualCPUChargeSample(
        cpu: 0, occupancy: .idle, elapsed: 100, ran: 100, stolen: 0,
        chargeable: 0)))

    memory.beginUpdate()
    #expect(charge.preview(occupancy: .thread, at: 200, barrier: {}) == .unavailable)
    #expect(charge.chargeCounter == 0)

    memory.finishUpdate(stolen: 130)
    #expect(
      charge.preview(occupancy: .thread, at: 49, barrier: {})
        == .monotonicRegressed(previous: 50, current: 49))
    #expect(
      charge.account(occupancy: .thread, at: 150, barrier: {})
        == .advanced(ParavirtualCPUChargeSample(
          cpu: 0, occupancy: .thread, elapsed: 100, ran: 70, stolen: 30,
          chargeable: 70)))

    memory.finishUpdate(stolen: 90)
    #expect(
      charge.preview(occupancy: .thread, at: 250, barrier: {})
        == .stealRegressed(previous: 130, current: 90))
    // Previewing corruption does not consume or terminate the interval; the
    // real boundary is the operation that turns the same evidence terminal.
    #expect(
      charge.account(occupancy: .thread, at: 250, barrier: {})
        == .stealRegressed(previous: 130, current: 90))
    #expect(charge.account(occupancy: .thread, at: 300, barrier: {}) == .corrupted)
  }

  @Test func machinePreviewAndActiveThreadSampleKeepExactLaneBoundaries() throws {
    let memory = ChargeStealMemory()
    memory.publish(stolen: 5)
    let lane = try #require(memory.lane(cpu: 0, cpuCount: 2))
    var slots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      guard var machine = unsafe ParavirtualCPUChargeMachine(storage: storage)
      else { Issue.record("machine table must construct"); return }
      #expect(
        machine.preview(cpu: 1, occupancy: .thread, at: 0, barrier: {}) == .unadmitted)
      #expect(
        machine.preview(cpu: 2, occupancy: .thread, at: 0, barrier: {}) == .invalidCPU)
      #expect(machine.activeThreadSample(cpu: 0, at: 100, barrier: {}) == nil)

      #expect(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}) == .admitted)
      memory.finishUpdate(stolen: 45)
      #expect(machine.activeThreadSample(cpu: 0, at: 100, barrier: {}) == 60)
      // A live active-thread sample is itself an accounting boundary: making
      // it merely speculative would let a later coarse steal publication move
      // the already returned CPU clock backwards.
      #expect(machine.sample(cpu: 0) == 60)
      #expect(
        machine.preview(cpu: 0, occupancy: .thread, at: 100, barrier: {})
          == .outcome(.advanced(ParavirtualCPUChargeSample(
            cpu: 0, occupancy: .thread, elapsed: 0, ran: 0, stolen: 0,
            chargeable: 60))))

      guard case .outcome(.advanced(let committed)) = machine.account(
        cpu: 0, occupancy: .thread, at: 100, barrier: {})
      else { Issue.record("boundary must commit"); return }
      #expect(committed.elapsed == 0)
      #expect(committed.chargeable == 60)
      #expect(machine.sample(cpu: 0) == 60)
    }
  }

  @Test func liveSamplesDriveActiveProcessAccountingThenCommitExactlyOnce() throws {
    let memory = ChargeStealMemory()
    guard let lane = memory.lane(cpu: 0, cpuCount: 1)
    else { Issue.record("lane must bind"); return }
    var chargeSlots = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: 1)
    var cpuLanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 1)
    chargeSlots.withUnsafeMutableBufferPointer { chargeStorage in
      cpuLanes.withUnsafeMutableBufferPointer { laneStorage in
        guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage),
          var process = ProcessCPUTime(
            id: 11, frequency: ParavirtualCPUChargeLane.frequency, lanes: laneStorage),
          var thread = ThreadCPUTime(id: 8, process: 11)
        else { Issue.record("accounting composition must construct"); return }
        #expect(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}) == .admitted)

        guard let start = machine.sample(cpu: 0),
          let run = process.begin(&thread, on: 0, counter: start)
        else { Issue.record("run must begin"); return }
        memory.finishUpdate(stolen: 30)

        #expect(process.threadNanoseconds(thread) { cpu in
          machine.activeThreadSample(cpu: cpu, at: 100, barrier: {})
        } == 70)
        #expect(process.processAccounting { cpu in
          machine.activeThreadSample(cpu: cpu, at: 100, barrier: {})
        } == ProcessCPUAccountingSample(nanoseconds: 70, activeConsumers: 1))
        // The live reads consumed their instants as same-occupancy accounting
        // boundaries. The later scheduler boundary therefore covers only the
        // remaining fifty nanoseconds; added to the live boundary it produces
        // exactly the same 120 nanoseconds of host-run time once, never a
        // double charge and never a backwards CPU clock.
        guard case .outcome(.advanced(let boundary)) = machine.account(
          cpu: 0, occupancy: .thread, at: 150, barrier: {})
        else { Issue.record("boundary must account"); return }
        #expect(boundary.elapsed == 50)
        #expect(boundary.ran == 50)
        #expect(boundary.stolen == 0)
        #expect(boundary.chargeable == 120)
        #expect(process.end(run, thread: &thread, counter: boundary.chargeable))
        #expect(process.threadNanoseconds(thread) { cpu in
          machine.activeThreadSample(cpu: cpu, at: 150, barrier: {})
        } == 120)
      }
    }
  }
}
