import TarwinSched
import XCTest

/// A machine of `threads` hardware threads per core, composed the way the
/// kernel does it: firmware descriptions in, attached run queues out.
private final class TopologyFixture {
  typealias Heart = SchedulerHeart<SMPMachine>
  let count: Int
  let hearts: UnsafeMutablePointer<Heart>
  let pointers: UnsafeMutableBufferPointer<UnsafeMutablePointer<Heart>>
  let cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>
  let lanes: UnsafeMutableBufferPointer<SchedulerCPULane>
  let siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<Heart>>
  var descriptions: [SchedulerCPUCoreDescription]
  var jobs: [UInt64: UInt64] = [:]

  init(_ descriptions: [SchedulerCPUCoreDescription], cores coreCount: Int) {
    count = descriptions.count
    self.descriptions = descriptions
    hearts = .allocate(capacity: count)
    pointers = .allocate(capacity: count)
    cores = .allocate(capacity: coreCount)
    lanes = .allocate(capacity: count)
    siblings = .allocate(capacity: count)
    cores.initialize(repeating: SchedulerCoreSlot())
    lanes.initialize(repeating: SchedulerCPULane())
    for i in 0..<count {
      hearts.advanced(by: i).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(i + 1), machine: SMPMachine()))
      pointers.initializeElement(at: i, to: hearts.advanced(by: i))
    }
    siblings.initialize(repeating: hearts)
  }

  convenience init(cores: Int, threads: Int, vulnerable: Bool = true) {
    var all: [SchedulerCPUCoreDescription] = []
    // Enumerate the way firmware often does: first threads of every core,
    // then second threads, so siblings are not adjacent CPU numbers.
    for _ in 0..<threads {
      for core in 0..<cores {
        all.append(.init(core: UInt32(core), vulnerableToSiblingLeak: vulnerable))
      }
    }
    self.init(all, cores: cores)
  }

  deinit {
    hearts.deinitialize(count: count)
    hearts.deallocate()
    pointers.deallocate()
    cores.deallocate()
    lanes.deallocate()
    siblings.deallocate()
  }

  func build(required: Bool) -> SchedulerCoreTopologyBuild<SMPMachine> {
    let described = UnsafeMutableBufferPointer<SchedulerCPUCoreDescription>.allocate(
      capacity: descriptions.count)
    _ = described.initialize(from: descriptions)
    defer { described.deallocate() }
    return unsafe SchedulerCoreTopology<SMPMachine>.build(
      hearts: UnsafeBufferPointer(pointers), descriptions: UnsafeBufferPointer(described),
      coreSchedulingRequired: required, cores: cores, lanes: lanes, siblings: siblings)
  }

  func topology(required: Bool = true) -> SchedulerCoreTopology<SMPMachine> {
    switch build(required: required) {
    case .built(let topology): return topology
    case .refused(let failure): preconditionFailure("topology refused: \(failure)")
    }
  }

  func refusal(required: Bool = true) -> SchedulerCoreTopologyFailure? {
    switch build(required: required) {
    case .built: return nil
    case .refused(let failure): return failure
    }
  }

  func start(_ id: UInt64, job: UInt64, on cpu: Int, now: UInt64 = 0) {
    precondition(hearts[cpu].create(id: id, qos: SchedClass.normal))
    precondition(hearts[cpu].assignJob(id, job: job))
    jobs[id] = job
    precondition(hearts[cpu].wake(id, now: now) != nil)
  }

  func runningJob(_ cpu: Int) -> UInt64 { jobs[hearts[cpu].running] ?? 0 }

  var attached: [Bool] { (0..<count).map { hearts[$0].enforcesCoreIsolation } }
}

final class CoreTopologyTests: XCTestCase {
  func testVulnerableSiblingsRunOneJobWhileOtherCoresAreUnaffected() {
    let fixture = TopologyFixture(cores: 2, threads: 2)
    let topology = fixture.topology()
    XCTAssertEqual(topology.isolatedCoreCount, 2)
    // CPUs 0 and 2 are core 0; CPUs 1 and 3 are core 1.
    fixture.start(1, job: 7, on: 0)
    topology.settle(cpu: 0, now: 0)
    fixture.start(2, job: 9, on: 2)
    topology.settle(cpu: 2, now: 0)
    fixture.start(3, job: 9, on: 1)
    topology.settle(cpu: 1, now: 0)

    XCTAssertEqual(fixture.runningJob(0), 7)
    XCTAssertEqual(fixture.runningJob(2), 0, "another job must not share the core")
    XCTAssertEqual(topology.hold(cpu: 2)?.thread, 2)
    XCTAssertEqual(fixture.runningJob(1), 9, "the other core is free to run it")
    XCTAssertEqual(topology.runningSiblingJob(cpu: 2), 7)
    XCTAssertEqual(topology.runningSiblingJob(cpu: 0), 0)
    XCTAssertEqual(topology.runningSiblingJob(cpu: 3), 9)
    XCTAssertEqual(
      topology.environment(cpu: 3, online: true, thermalHeadroom: false),
      SchedulerCPUEnvironment(online: true, thermalHeadroom: false, runningSiblingJob: 9))

    // The held thread takes the core when the executing job leaves it; the
    // settle on the CPU that changed is what redispatches its sibling.
    XCTAssertNotNil(fixture.hearts[0].blockRunning(now: 100))
    XCTAssertGreaterThan(topology.settle(cpu: 0, now: 100), 0)
    XCTAssertEqual(fixture.runningJob(2), 9)
    XCTAssertNil(topology.hold(cpu: 2))
  }

  func testSettlingOneCoreNeverDispatchesAnother() {
    let fixture = TopologyFixture(cores: 2, threads: 2)
    let topology = fixture.topology()
    fixture.start(1, job: 7, on: 0)
    fixture.start(2, job: 9, on: 2)
    // Core 1 settles nothing of core 0: CPU 2's stale selection remains.
    XCTAssertEqual(topology.settle(cpu: 1, now: 0), 0)
    XCTAssertEqual(topology.settle(cpu: 3, now: 0), 0)
    topology.settle(cpu: 0, now: 0)
    let executing = [fixture.runningJob(0), fixture.runningJob(2)].filter { $0 != 0 }
    XCTAssertEqual(executing.count, 1)
  }

  func testNothingIsIsolatedWithoutTheHardeningRequirement() {
    let fixture = TopologyFixture(cores: 1, threads: 2)
    let topology = fixture.topology(required: false)
    XCTAssertEqual(topology.isolatedCoreCount, 0)
    XCTAssertEqual(fixture.attached, [false, false])
    XCTAssertFalse(topology.isolatesSiblings(cpu: 0))
    fixture.start(1, job: 7, on: 0)
    fixture.start(2, job: 9, on: 1)
    XCTAssertEqual(topology.settle(cpu: 0, now: 0), 0)
    XCTAssertEqual(fixture.runningJob(0), 7)
    XCTAssertEqual(fixture.runningJob(1), 9)
    XCTAssertEqual(topology.runningSiblingJob(cpu: 1), 0)
  }

  func testOnlyMultithreadedCoresOfVulnerableModelsAreIsolated() {
    // Core 0: two threads, sound model. Core 1: one thread, vulnerable.
    // Core 2: two threads, one of them reported vulnerable.
    let fixture = TopologyFixture(
      [
        .init(core: 0, vulnerableToSiblingLeak: false),
        .init(core: 0, vulnerableToSiblingLeak: false),
        .init(core: 1, vulnerableToSiblingLeak: true),
        .init(core: 2, vulnerableToSiblingLeak: false),
        .init(core: 2, vulnerableToSiblingLeak: true),
      ], cores: 3)
    let topology = fixture.topology()
    XCTAssertEqual(topology.isolatedCoreCount, 1)
    XCTAssertEqual(fixture.attached, [false, false, false, true, true])
    XCTAssertEqual((0..<5).map { topology.isolatesSiblings(cpu: $0) }, fixture.attached)
    XCTAssertEqual((0..<5).map { topology.hardwareThreads(ofCoreContaining: $0) }, [2, 2, 1, 2, 2])
  }

  func testRefusedTopologyLeavesEveryQueueUnattached() {
    // A sibling that already runs a thread cannot join.
    let busy = TopologyFixture(cores: 2, threads: 2)
    busy.start(1, job: 7, on: 3)
    XCTAssertEqual(busy.refusal(), .queueNotAttachable(cpu: 3))
    XCTAssertEqual(busy.attached, [false, false, false, false])

    // One run queue offered as a hardware thread of two cores.
    let shared = TopologyFixture(cores: 2, threads: 2)
    shared.pointers[3] = shared.pointers[0]
    XCTAssertEqual(shared.refusal(), .duplicateQueue(cpu: 3))
    XCTAssertEqual(shared.attached, [false, false, false, false])
    // The same storage composes once the description is corrected.
    shared.pointers[3] = shared.hearts.advanced(by: 3)
    XCTAssertNil(shared.refusal())
    XCTAssertEqual(shared.attached, [true, true, true, true])

    // A queue that is a sibling of an isolated core and also the lone thread
    // of another core would run under a rule its second CPU never settles.
    let mixed = TopologyFixture(
      [
        .init(core: 0, vulnerableToSiblingLeak: true),
        .init(core: 0, vulnerableToSiblingLeak: true),
        .init(core: 1, vulnerableToSiblingLeak: true),
      ], cores: 2)
    mixed.pointers[2] = mixed.pointers[1]
    XCTAssertEqual(mixed.refusal(), .duplicateQueue(cpu: 2))
    XCTAssertEqual(mixed.attached, [false, false, false])
    let reversed = TopologyFixture(
      [
        .init(core: 0, vulnerableToSiblingLeak: true),
        .init(core: 1, vulnerableToSiblingLeak: true),
        .init(core: 1, vulnerableToSiblingLeak: true),
      ], cores: 2)
    reversed.pointers[0] = reversed.pointers[2]
    XCTAssertEqual(reversed.refusal(), .duplicateQueue(cpu: 2))
    XCTAssertEqual(reversed.attached, [false, false, false])

    // Isolation is not what makes the repetition invalid: even two
    // single-thread cores can never share one machine context.
    let unisolated = TopologyFixture(
      [
        .init(core: 0, vulnerableToSiblingLeak: true),
        .init(core: 1, vulnerableToSiblingLeak: true),
      ], cores: 2)
    unisolated.pointers[1] = unisolated.pointers[0]
    XCTAssertEqual(unisolated.refusal(), .duplicateQueue(cpu: 1))
    XCTAssertEqual(unisolated.attached, [false, false])

    // A queue some other composition already attached is not taken over.
    let foreign = TopologyFixture(cores: 1, threads: 2)
    _ = foreign.topology()
    XCTAssertEqual(foreign.refusal(), .queueNotAttachable(cpu: 0))
    XCTAssertEqual(foreign.refusal(required: false), .queueNotAttachable(cpu: 0))
    XCTAssertEqual(foreign.attached, [true, true])

    let twice = TopologyFixture(cores: 1, threads: 2)
    twice.pointers[1] = twice.pointers[0]
    XCTAssertEqual(twice.refusal(), .duplicateQueue(cpu: 1))
    XCTAssertEqual(twice.attached, [false, false])
  }

  func testMalformedFirmwareTopologyIsRefused() {
    let unknown = TopologyFixture(
      [.init(core: 0, vulnerableToSiblingLeak: true), .init(core: 5, vulnerableToSiblingLeak: true)],
      cores: 2)
    XCTAssertEqual(unknown.refusal(), .unknownCore(cpu: 1))

    let limit = SchedulerIsolatedCore.maximumSiblings
    let wide = TopologyFixture(cores: 1, threads: limit + 1)
    XCTAssertEqual(wide.refusal(), .tooManySiblings(core: 0))
    XCTAssertEqual(wide.attached, Array(repeating: false, count: limit + 1))
    let full = TopologyFixture(cores: 1, threads: limit)
    XCTAssertNil(full.refusal())

    let short = TopologyFixture(cores: 1, threads: 2)
    short.descriptions.removeLast()
    XCTAssertEqual(short.refusal(), .malformedStorage)
  }

  /// Random activity on a composed machine: no core ever executes two jobs,
  /// through the topology's own settle and nothing else.
  func testComposedMachineNeverMixesJobsOnACore() {
    let coreCount = 4
    let fixture = TopologyFixture(cores: coreCount, threads: 2)
    let topology = fixture.topology()
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return seed >> 33
    }
    for cpu in 0..<fixture.count {
      for k in 0..<4 {
        let id = UInt64(cpu * 4 + k + 1)
        precondition(fixture.hearts[cpu].create(id: id, qos: SchedClass.normal))
        precondition(fixture.hearts[cpu].assignJob(id, job: 1 + next() % 3))
        fixture.jobs[id] = fixture.hearts[cpu].job(of: id)
      }
    }
    var now: UInt64 = 0
    var ran = Set<UInt64>()
    for _ in 0..<6_000 {
      now += 200_000 + next() % 900_000
      let cpu = Int(next() % UInt64(fixture.count))
      let id = UInt64(cpu * 4) + next() % 4 + 1
      switch next() % 3 {
      case 0: _ = fixture.hearts[cpu].wake(id, now: now)
      case 1: if fixture.hearts[cpu].running != 0 { _ = fixture.hearts[cpu].blockRunning(now: now) }
      default: _ = fixture.hearts[cpu].dispatch(now: now)
      }
      topology.settle(cpu: cpu, now: now)
      for core in 0..<coreCount {
        let a = fixture.runningJob(core), b = fixture.runningJob(core + coreCount)
        if fixture.hearts[core].running != 0 { ran.insert(fixture.hearts[core].running) }
        if fixture.hearts[core + coreCount].running != 0 {
          ran.insert(fixture.hearts[core + coreCount].running)
        }
        XCTAssertTrue(a == 0 || b == 0 || a == b, "core \(core) executes jobs \(a) and \(b)")
      }
    }
    XCTAssertEqual(ran.count, fixture.count * 4, "every thread got the processor")
  }

  /// Boot composition validates the section 32 CPU ceiling without comparing
  /// heart pointers pairwise, finds a duplicate however far apart the pair
  /// sits, and leaves the reusable output storage valid for another pass.
  func testMaximumScaleCompositionDuplicateValidation() {
    let cores = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs / 8
    let fixture = TopologyFixture(cores: cores, threads: 8)
    let topology = fixture.topology()
    XCTAssertEqual(topology.cpuCount, SchedulerSMPCoordinator<SMPMachine>.maximumCPUs)
    XCTAssertEqual(topology.isolatedCoreCount, cores)

    let duplicate = TopologyFixture(cores: cores, threads: 8)
    let last = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs - 1
    duplicate.pointers[last] = duplicate.pointers[0]
    XCTAssertEqual(duplicate.refusal(), .duplicateQueue(cpu: last))
    duplicate.pointers[last] = duplicate.hearts.advanced(by: last)
    XCTAssertNil(duplicate.refusal(), "the same scratch storage composes after correction")
  }

  /// Machine composition, including its duplicate-heart validation, at the
  /// CPU ceiling. `required: false` leaves the queues unattached, so the
  /// measured iterations repeat the complete boot layout over the same
  /// pinned output storage rather than only the first accepted pass.
  func testMaximumScaleCompositionBenchmark() {
    let fixture = TopologyFixture(
      cores: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs / 8, threads: 8)
    XCTAssertNil(fixture.refusal(required: false))
    measure {
      for _ in 0..<4 {
        XCTAssertNil(fixture.refusal(required: false))
      }
    }
  }

  /// Settling a core and reading its sibling state cost the same on a
  /// two-core machine and on one with the section 32 CPU ceiling.
  func testPerCoreOperationsAreIndependentOfMachineSize() {
    func round(cores: Int) -> Double {
      let fixture = TopologyFixture(cores: cores, threads: 2)
      let topology = fixture.topology()
      XCTAssertEqual(topology.isolatedCoreCount, cores)
      let probe = cores - 1
      fixture.start(1, job: 7, on: probe)
      fixture.start(2, job: 9, on: probe + cores)
      topology.settle(cpu: probe, now: 0)
      let rounds = 20_000
      var now: UInt64 = 0
      var observed: UInt64 = 0
      let clock = ContinuousClock()
      let begin = clock.now
      for i in 0..<rounds {
        now += 4_000_000
        let cpu = i & 1 == 0 ? probe : probe + cores
        _ = fixture.hearts[cpu].dispatch(now: now)
        topology.settle(cpu: cpu, now: now)
        observed &+= topology.runningSiblingJob(cpu: cpu)
      }
      let elapsed = clock.now - begin
      XCTAssertNotEqual(observed, 0)
      let a = fixture.runningJob(probe), b = fixture.runningJob(probe + cores)
      XCTAssertTrue(a == 0 || b == 0 || a == b)
      return (Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds)
    }
    let small = round(cores: 2)
    let large = round(cores: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs / 2)
    print("core settle round: \(small) ns on 4 CPUs, \(large) ns on \(SchedulerSMPCoordinator<SMPMachine>.maximumCPUs)")
    XCTAssertLessThan(large, small * 6 + 2_000)
  }
}
