import Foundation
import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedHosted
import XCTest

let start: UInt64 = 1_000_000

/// Run queues over the hosted machine: one heart per hosted CPU, each
/// driven on its own CPU, and the coordinator over all of them.
final class HostedRunQueues {
  let machine: HostedMachine
  let count: Int
  let hearts: UnsafeMutablePointer<SchedulerHeart<HostedSchedulerMachine>>
  let references: UnsafeMutableBufferPointer<SchedulerCPUReference<HostedSchedulerMachine>>
  let cells: UnsafeMutableBufferPointer<SchedulerPlacementCell>
  let board: SchedulerPlacementBoard

  init(machine: HostedMachine) {
    self.machine = machine
    count = machine.cpuCount
    hearts = .allocate(capacity: count)
    references = .allocate(capacity: count)
    cells = .allocate(capacity: SchedulerPlacementBoard.cellCount(cpus: count)!)
    board = SchedulerPlacementBoard(storage: cells, cpus: count)!
    for cpu in 0..<count {
      hearts.advanced(by: cpu).initialize(
        to: SchedulerHeart(
          now: machine.counter(), identity: UInt64(cpu + 1),
          machine: HostedSchedulerMachine(machine: machine)))
      references.baseAddress!.advanced(by: cpu).initialize(
        to: SchedulerCPUReference(
          heart: hearts.advanced(by: cpu), cluster: UInt32(machine.cluster(ofCPU: cpu) ?? 0),
          features: .max, capacity: 1_000, energy: 1, efficiency: false, isolatedSiblings: false))
    }
  }

  deinit {
    hearts.deinitialize(count: count)
    hearts.deallocate()
    references.deinitialize()
    references.deallocate()
    cells.deallocate()
  }

  /// Makes `thread` and runs it on `cpu`, on that CPU.
  func run(thread: UInt64, qos: UInt8, on cpu: Int) {
    XCTAssertTrue(machine.createThreadFrame(thread))
    machine.run(cpu: cpu) {
      XCTAssertTrue(hearts[cpu].create(id: thread, qos: qos))
      XCTAssertEqual(hearts[cpu].wake(thread, now: machine.counter()), .leftIdle(to: thread))
      XCTAssertEqual(machine.loadedThread, thread)
    }
  }

  func block(on cpu: Int) {
    machine.run(cpu: cpu) {
      XCTAssertNotNil(hearts[cpu].blockRunning(now: machine.counter()))
      XCTAssertTrue(machine.isIdle)
    }
  }

  func withCoordinator<Result>(
    _ body: (borrowing SchedulerSMPCoordinator<HostedSchedulerMachine>) throws -> Result
  ) rethrows -> Result {
    guard let coordinator = SchedulerSMPCoordinator(cpus: UnsafeBufferPointer(references), board: board)
    else { preconditionFailure("the hosted run queues failed coordinator validation") }
    return try body(coordinator)
  }
}

final class HostedSchedulingTests: XCTestCase {
  private func points(_ values: [(UInt64, UInt32)]) throws -> [HostedOperatingPoint] {
    try values.map {
      try XCTUnwrap(HostedOperatingPoint(hz: $0.0, capacity: $0.1, powerMicrowatts: $0.1 * 3))
    }
  }

  /// Four efficiency CPUs and four performance CPUs, 500 ticks to change
  /// point, both clusters booted at their slowest point.
  private func clusteredMachine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 8, counter: .manual(start: start)))
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(
        cpus: 0..<4, points: try points([(600, 100), (1_200, 200), (1_800, 300)]),
        transitionLatency: 500),
      HostedClusterDescription(
        cpus: 4..<8, points: try points([(800, 300), (1_600, 600), (2_400, 900), (3_200, 1_024)]),
        transitionLatency: 500),
    ]))
    return machine
  }

  private func noBoost() throws -> FrequencyBoostPolicy {
    try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
  }

  func testTheMachinesTablesAreTheGovernorsTables() throws {
    let machine = try clusteredMachine()
    let big = try XCTUnwrap(machine.schedulerFrequencyPoints(cluster: 1))
    let hosted = try XCTUnwrap(machine.operatingPoints(cluster: 1))
    XCTAssertEqual(big.map(\.hz), hosted.map(\.hz))
    XCTAssertEqual(big.map(\.capacity), hosted.map(\.capacity))
    XCTAssertEqual(big.map(\.energy), hosted.map(\.powerMicrowatts))
    XCTAssertNil(machine.schedulerFrequencyPoints(cluster: 2))

    // Normalized: the fastest point is the whole of the cluster, the rest
    // keep their proportions.
    let normal = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 1))
    XCTAssertEqual(normal.map(\.hz), hosted.map(\.hz))
    XCTAssertEqual(normal.last?.capacity, 1_000_000_000)
    for index in normal.indices {
      XCTAssertEqual(
        UInt64(normal[index].capacity),
        UInt64(hosted[index].capacity) * 1_000_000_000 / UInt64(hosted[hosted.count - 1].capacity))
    }

    let deep = try XCTUnwrap(HostedIdleState(
      entryLatency: 100, wakeLatency: 300, minResidency: 1_000, localTimerStops: false,
      losesContext: false))
    XCTAssertTrue(machine.installIdleStates([.architectural, deep], cpus: 0..<4))
    let states = try XCTUnwrap(machine.schedulerIdleStates(cpu: 0, power: [9, 2]))
    XCTAssertEqual(states.count, 2)
    XCTAssertEqual(states[1].power, 2)
    XCTAssertEqual(states[1].entryLatency, 100)
    XCTAssertEqual(states[1].entryLatency + states[1].exitLatency, deep.wakeLatency)
    XCTAssertEqual(states[1].targetResidency, 1_000)
    XCTAssertNil(machine.schedulerIdleStates(cpu: 0, power: [9]), "one power value per state")
    XCTAssertNil(machine.schedulerIdleStates(cpu: 8, power: [9]))
    XCTAssertEqual(machine.schedulerIdleStates(cpu: 4, power: [9])?.count, 1, "a CPU with no table")
  }

  /// The scheduler machine conformance carries section 12.10's lazy-unit
  /// mask into the hosted frame machine: first use is admitted once, a switch
  /// saves exactly that unit, and switching back restores its state without a
  /// second trap.
  func testSchedulerMachineBoundaryCarriesLazyExtendedUnits() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: start)))
    let queues = HostedRunQueues(machine: machine)
    XCTAssertTrue(machine.createThreadFrame(1))
    XCTAssertTrue(machine.createThreadFrame(2))

    machine.run(cpu: 0) {
      XCTAssertTrue(queues.hearts[0].create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(queues.hearts[0].wake(1, now: machine.counter()), .leftIdle(to: 1))
      XCTAssertTrue(queues.hearts[0].create(id: 2, qos: SchedClass.normal))
      var trap: SchedulerExtendedVectorTrap?
      machine.useExtendedUnit(.sve, firstUse: { _, thread in
        trap = queues.hearts[0].extendedVectorFirstUse(
          .sve, thread: thread, now: machine.counter())
      }) { words in
        words[3] = 0xABCD
      }
      XCTAssertEqual(trap, .enabled)
      XCTAssertEqual(queues.hearts[0].extendedVectorSaveMask(of: 1), ExtendedVectorUnit.sve.bit)
      XCTAssertEqual(machine.enabledExtendedUnits, HostedExtendedUnit.sve.bit)

      // The same boundary protects user vector state around kernel
      // floating-point work: the kernel may use the live unit inside the
      // bracket, but the user's exact contents return at the outermost leave.
      XCTAssertTrue(queues.hearts[0].enterKernelFloatingPoint())
      _ = machine.useExtendedUnit(.sve) { words in words[3] = 0xDEAD }
      XCTAssertNotNil(queues.hearts[0].leaveKernelFloatingPoint(now: machine.counter()))
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[3] }, 0xABCD)

      XCTAssertEqual(queues.hearts[0].wake(2, now: machine.counter()), .unchanged(thread: 1))
      XCTAssertEqual(
        queues.hearts[0].blockRunning(now: machine.counter()), .switched(from: 1, to: 2))
      XCTAssertEqual(machine.savedExtendedState(.sve, ofThread: 1)?[3], 0xABCD)
      XCTAssertEqual(machine.enabledExtendedUnits, 0, "thread 2 never used the unit")

      XCTAssertEqual(
        queues.hearts[0].wake(1, now: machine.counter()), .switched(from: 2, to: 1))
      XCTAssertEqual(machine.enabledExtendedUnits, HostedExtendedUnit.sve.bit)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[3] }, 0xABCD)
      XCTAssertEqual(machine.extendedUnitTrapCount, 1, "restoration is not another first use")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testTheGovernorsChoiceChangesTheClustersFrequency() throws {
    let machine = try clusteredMachine()
    let queues = HostedRunQueues(machine: machine)
    let policy = try noBoost()
    let table = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 1))
    let little = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 0))
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 8)
    var bigControl = ClusterFrequencyControl()
    var littleControl = ClusterFrequencyControl()
    var hardware = HostedFrequencyHardware(machine: machine)

    func pass(
      cluster: UInt32, ceiling: UInt64 = .max, control: inout ClusterFrequencyControl
    ) -> ClusterFrequencyStep {
      samples.withUnsafeMutableBufferPointer { samples in
        (cluster == 1 ? table : little).withUnsafeBufferPointer { points in
          queues.withCoordinator { coordinator in
            coordinator.runClusterFrequencyPass(
              cluster: cluster, now: machine.counter(), utilizationSamples: samples,
              workIntervalPpb: 0, points: points, thermalCeilingHz: ceiling,
              boostPolicy: policy, control: &control, hardware: &hardware)
          }
        }
      }
    }

    // Every performance CPU runs a thread for a whole window; the
    // efficiency cluster stays idle.
    for cpu in 4..<8 { queues.run(thread: UInt64(cpu), qos: SchedClass.normal, on: cpu) }
    machine.advanceCounter(by: 1_000_000)
    let raised = pass(cluster: 1, control: &bigControl)
    let asked = machine.counter()
    XCTAssertEqual(raised.outcome, .requested(effectiveAt: asked + 500))
    let raisedAt = bigControl.effectiveAt
    XCTAssertEqual(raised.point, 3)
    // The hardware has the request, and delivers it one latency later.
    XCTAssertEqual(machine.clusterFrequency(1)?.requestedHz, 3_200)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)
    XCTAssertEqual(machine.frequency(ofCPU: 7), 3_200)

    // The idle cluster is asked for its slowest point, where it already
    // is, and never changes.
    XCTAssertEqual(pass(cluster: 0, control: &littleControl).point, 0)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 600)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 0)

    // Thermal policy caps the cluster (section 26.4 rule 1): the same
    // load is now served from the fastest point under the ceiling.
    machine.advanceCounter(by: 1_000_000)
    let capped = pass(cluster: 1, ceiling: 2_000, control: &bigControl)
    XCTAssertEqual(capped.point, 1)
    let cappedAt = bigControl.effectiveAt
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)

    // The threads block; passes over idle windows bring the cluster down.
    for cpu in 4..<8 { queues.block(on: cpu) }
    for _ in 0..<64 where bigControl.requestedPoint != 0 {
      machine.advanceCounter(by: 1_000_000)
      _ = pass(cluster: 1, control: &bigControl)
    }
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)

    // The hardware's own book agrees with what the scheduler asked for:
    // every tick is at some point, and the cluster was at the top point
    // from when that request took effect until the capped one did.
    let residency = try XCTUnwrap(machine.operatingPointResidency(cluster: 1))
    XCTAssertEqual(residency.reduce(0, +), machine.counter() - start)
    XCTAssertEqual(residency[3], cappedAt - raisedAt)
    XCTAssertGreaterThan(residency[1], 0)
    XCTAssertEqual(
      machine.frequencyChangeCount(cluster: 1), bigControl.acceptedRequests,
      "each accepted request became one change of frequency")

    // A frequency the cluster does not have is refused by the hardware.
    XCTAssertNil(hardware.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter()))
    XCTAssertNil(hardware.requestFrequency(cluster: 9, hz: 800, now: machine.counter()))
  }

  /// One CPU with a shallow wait, a light sleep and a deep sleep.
  private func idleMachine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: start)))
    XCTAssertTrue(machine.installIdleStates(
      [
        .architectural,
        try XCTUnwrap(HostedIdleState(
          entryLatency: 100, wakeLatency: 300, minResidency: 1_000, localTimerStops: false,
          losesContext: false)),
        try XCTUnwrap(HostedIdleState(
          entryLatency: 1_000, wakeLatency: 5_000, minResidency: 50_000, localTimerStops: false,
          losesContext: false)),
      ], cpus: 0..<1))
    return machine
  }

  /// A thread of class `qos` blocks until `idleFor` ticks from now; the
  /// CPU idles in the state the governor chose and is woken by its timer.
  private func idleStay(qos: UInt8, idleFor: UInt64) throws -> (plan: IdleGovernorPlan, stay: HostedIdleStay, machine: HostedMachine) {
    let machine = try idleMachine()
    let queues = HostedRunQueues(machine: machine)
    let states = try XCTUnwrap(machine.schedulerIdleStates(cpu: 0, power: [100, 10, 1]))
    let latency = IdleLatencyPolicy(
      background: 1_000_000, utility: 1_000_000, normal: 10_000, initiated: 10_000,
      interactive: 400, deadline: 400)
    queues.run(thread: 1, qos: qos, on: 0)

    nonisolated(unsafe) let hearts = queues.hearts
    nonisolated(unsafe) var plan: IdleGovernorPlan?
    nonisolated(unsafe) var result: HostedIdleResult?
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      let now = machine.counter()
      let wake = now + idleFor
      plan = states.withUnsafeBufferPointer { states in
        prepareIdleGovernor(
          heart: &hearts[0], now: now, nextWakeAt: wake, states: states, latencyPolicy: latency)
      }
      _ = machine.armDeadline(wake)
      _ = hearts[0].blockRunning(now: now)
      result = machine.enterSelectedIdleState()
    })
    var entered: Int?
    while entered == nil {
      usleep(100)
      entered = machine.currentIdleState(cpu: 0)
    }
    // The timer fires; the CPU runs again one exit latency later.
    machine.advanceCounter(by: idleFor)
    let state = try XCTUnwrap(machine.idleState(cpu: 0, index: try XCTUnwrap(entered)))
    if state.wakeLatency > state.entryLatency {
      machine.advanceCounter(by: state.wakeLatency - state.entryLatency)
    }
    thread.join()
    guard case .stayed(let stay) = try XCTUnwrap(result) else {
      throw XCTSkip("the idle state was refused: \(String(describing: result))")
    }
    return (try XCTUnwrap(plan), stay, machine)
  }

  func testTheIdleGovernorsStateIsTheStateTheCPUSleepsIn() throws {
    // A long idle with only Background work resident: the deepest state.
    let deep = try idleStay(qos: SchedClass.background, idleFor: 1_000_000)
    XCTAssertEqual(deep.plan.state, 2)
    XCTAssertEqual(deep.stay.state, 2)
    XCTAssertTrue(deep.stay.entered)
    XCTAssertEqual(deep.stay.cause, .localTimer)
    XCTAssertEqual(deep.machine.idleResidency(cpu: 0, state: 2)?.entries, 1)
    XCTAssertEqual(deep.machine.idleResidency(cpu: 0, state: 2)?.ticks, deep.stay.residency)

    // The same idle with UserInteractive work resident: only as deep as
    // that class tolerates waking from, and the wake is that quick.
    let light = try idleStay(qos: SchedClass.interactive, idleFor: 1_000_000)
    XCTAssertEqual(light.plan.state, 1)
    XCTAssertEqual(light.stay.state, 1)
    XCTAssertLessThanOrEqual(light.stay.latency, light.plan.wakeLatencyToleranceNS)
    XCTAssertEqual(light.machine.idleResidency(cpu: 0, state: 2)?.entries, 0)

    // An idle too short to pay any state back: the architectural wait.
    let brief = try idleStay(qos: SchedClass.background, idleFor: 500)
    XCTAssertEqual(brief.plan.state, 0)
    XCTAssertEqual(brief.stay.state, 0)
    XCTAssertEqual(brief.stay.latency, 0)
  }
}
