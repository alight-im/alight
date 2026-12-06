import TarwinIPCChannels
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A scheduler stand-in: each thread's own class and the class last installed
/// by propagation. A thread runs at the higher of the two.
private final class Threads {
  var base: [UInt64: UInt8] = [:]
  var inherited: [UInt64: UInt8] = [:]
  var refuse: Set<UInt64> = []

  func effective(_ thread: UInt64) -> UInt8 { max(base[thread] ?? 0, inherited[thread] ?? 0) }
  func baseClass(_ thread: UInt64) -> UInt8? { base[thread] }
  func apply(_ thread: UInt64, _ qos: UInt8) -> Bool {
    guard !refuse.contains(thread) else { return false }
    inherited[thread] = qos
    return true
  }
}

private final class Fixture {
  let works: UnsafeMutableBufferPointer<PortCompletionWorkSlot>
  let waiters: UnsafeMutableBufferPointer<PortCompletionWaiterSlot>
  let ports: UnsafeMutableBufferPointer<PortCompletionPortSlot>
  let edges: UnsafeMutableBufferPointer<WaitPropagationSlot>
  let waiterIndex: UnsafeMutableBufferPointer<Int>
  let ownerIndex: UnsafeMutableBufferPointer<Int>
  var waits: PortCompletionWaits
  var graph: WaitPropagation
  let threads = Threads()

  init(works workCount: Int = 8, waiters waiterCount: Int = 8, ports portCount: Int = 4, edges edgeCount: Int = 64) {
    works = .allocate(capacity: workCount)
    works.initialize(repeating: PortCompletionWorkSlot())
    waiters = .allocate(capacity: waiterCount)
    waiters.initialize(repeating: PortCompletionWaiterSlot())
    ports = .allocate(capacity: portCount)
    ports.initialize(repeating: PortCompletionPortSlot())
    edges = .allocate(capacity: edgeCount)
    edges.initialize(repeating: WaitPropagationSlot())
    var buckets = 1
    while buckets < edgeCount { buckets <<= 1 }
    waiterIndex = .allocate(capacity: buckets)
    waiterIndex.initialize(repeating: -1)
    ownerIndex = .allocate(capacity: buckets)
    ownerIndex.initialize(repeating: -1)
    waits = PortCompletionWaits(works: works, waiters: waiters, ports: ports)!
    graph = WaitPropagation(storage: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
  }

  deinit {
    works.deallocate()
    waiters.deallocate()
    ports.deallocate()
    edges.deallocate()
    waiterIndex.deallocate()
    ownerIndex.deallocate()
  }

  @discardableResult
  func begin(port: UInt64, _ source: UInt64, _ operation: UInt64, by owner: UInt64)
    -> PortCompletionWaitResult
  {
    waits.beginWork(
      port: port, source: source, operation: operation, owner: owner, graph: &graph,
      baseClass: threads.baseClass, apply: threads.apply)
  }

  @discardableResult
  func end(port: UInt64, _ source: UInt64, _ operation: UInt64) -> PortCompletionWaitResult {
    waits.endWork(
      port: port, source: source, operation: operation, graph: &graph,
      baseClass: threads.baseClass, apply: threads.apply)
  }

  @discardableResult
  func block(_ waiter: UInt64, on port: UInt64) -> PortCompletionWaitResult {
    waits.block(
      port: port, waiter: waiter, graph: &graph,
      baseClass: threads.baseClass, apply: threads.apply)
  }

  @discardableResult
  func unblock(_ waiter: UInt64) -> PortCompletionWaitResult {
    waits.unblock(
      waiter: waiter, graph: &graph, baseClass: threads.baseClass, apply: threads.apply)
  }

  func reclassify(_ waiter: UInt64) -> PortCompletionWaitResult {
    waits.reclassify(
      waiter: waiter, graph: graph, baseClass: threads.baseClass, apply: threads.apply)
  }

  func releaseOwner(_ thread: UInt64) -> Int? {
    waits.releaseOwner(
      thread, graph: &graph, baseClass: threads.baseClass, apply: threads.apply)
  }
}

final class PortCompletionWaitTests: XCTestCase {
  private let port: UInt64 = 900, service: UInt64 = 5
  private let ui: UInt64 = 11, low: UInt64 = 12, mid: UInt64 = 13
  private let serverA: UInt64 = 21, serverB: UInt64 = 22, serverC: UInt64 = 23

  func testAnAsynchronousOperationLendsNothingUntilAThreadBlocksOnItsPort() {
    let f = Fixture()
    f.threads.base = [ui: SchedClass.interactive, serverA: SchedClass.background]
    XCTAssertEqual(f.begin(port: port, service, 1, by: serverA), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)

    XCTAssertEqual(f.block(ui, on: port), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
    XCTAssertEqual(f.waits.worker(for: ui), serverA)

    XCTAssertEqual(f.unblock(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)
    XCTAssertEqual(f.unblock(ui), .absent)
  }

  func testThreadsAlreadyBlockedLendToTheFirstOperationThatGainsAWorker() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, low: SchedClass.background, serverA: SchedClass.utility,
    ]
    XCTAssertEqual(f.block(low, on: port), .done)
    XCTAssertEqual(f.block(ui, on: port), .done)
    XCTAssertNil(f.waits.worker(for: ui))

    XCTAssertEqual(f.begin(port: port, service, 1, by: serverA), .done)
    XCTAssertEqual(f.waits.worker(for: ui), serverA)
    XCTAssertEqual(f.waits.worker(for: low), serverA)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 1), 2)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)

    // The high-class thread is woken; the low one keeps waiting and never
    // lowers the worker below its own class.
    XCTAssertEqual(f.unblock(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.utility)
  }

  func testOperationsOfAnotherPortAreNotRaised() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, serverA: SchedClass.background, serverB: SchedClass.background,
    ]
    f.begin(port: port, service, 1, by: serverA)
    f.begin(port: port + 1, service, 2, by: serverB)
    f.block(ui, on: port)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.background)
  }

  func testAPoolOfWaitersIsSpreadOverThePortsOperations() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, mid: SchedClass.initiated, low: SchedClass.utility,
      serverA: SchedClass.background, serverB: SchedClass.background,
      serverC: SchedClass.background,
    ]
    f.begin(port: port, service, 1, by: serverA)
    f.begin(port: port, service, 2, by: serverB)
    f.block(ui, on: port)
    f.block(mid, on: port)
    // Two waiters, two operations: both are raised, each by one waiter.
    let first = f.waits.worker(for: ui)!
    let second = f.waits.worker(for: mid)!
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(f.threads.effective(first), SchedClass.interactive)
    XCTAssertEqual(f.threads.effective(second), SchedClass.initiated)

    // A third waiter doubles up; a third operation then takes one lender
    // from the doubly served one rather than staying unraised.
    f.block(low, on: port)
    XCTAssertEqual(f.threads.effective(serverC), SchedClass.background)
    f.begin(port: port, service, 3, by: serverC)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 1), 1)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 2), 1)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 3), 1)
    XCTAssertGreaterThan(f.threads.effective(serverC), SchedClass.background)
    let raised = [serverA, serverB, serverC].map { f.threads.effective($0) }.sorted()
    XCTAssertEqual(raised, [SchedClass.utility, SchedClass.initiated, SchedClass.interactive])
  }

  func testALeavingWaiterIsReplacedFromADoublyServedOperation() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, mid: SchedClass.initiated, low: SchedClass.utility,
      serverA: SchedClass.background, serverB: SchedClass.background,
    ]
    f.begin(port: port, service, 1, by: serverA)
    f.begin(port: port, service, 2, by: serverB)
    f.block(ui, on: port)
    f.block(mid, on: port)
    f.block(low, on: port)
    // One operation has two lenders, the other one. Wake the lone lender.
    let lone = [ui, mid, low].first {
      let worker = f.waits.worker(for: $0)!
      let operation: UInt64 = worker == serverA ? 1 : 2
      return f.waits.lenders(port: port, source: service, operation: operation) == 1
    }!
    f.unblock(lone)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 1), 1)
    XCTAssertEqual(f.waits.lenders(port: port, source: service, operation: 2), 1)
    XCTAssertGreaterThan(f.threads.effective(serverA), SchedClass.background)
    XCTAssertGreaterThan(f.threads.effective(serverB), SchedClass.background)
  }

  func testACompletedOperationsLendersMoveToWhatIsStillOutstanding() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, serverA: SchedClass.background, serverB: SchedClass.utility,
    ]
    f.begin(port: port, service, 1, by: serverA)
    f.block(ui, on: port)
    f.begin(port: port, service, 2, by: serverB)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.utility)

    XCTAssertEqual(f.end(port: port, service, 1), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.interactive)

    XCTAssertEqual(f.end(port: port, service, 2), .done)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.utility)
    XCTAssertNil(f.waits.worker(for: ui))
    XCTAssertEqual(f.end(port: port, service, 2), .absent)

    // Still blocked: the next operation is raised at once.
    f.begin(port: port, service, 3, by: serverA)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
  }

  func testTheClassReachesWhatTheWorkerItselfWaitsOn() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, serverA: SchedClass.utility, serverB: SchedClass.background,
    ]
    // The worker is blocked on a mutex held by another thread.
    XCTAssertNotNil(
      f.graph.begin(
        .mutex, waiter: serverA, owner: serverB, waiterClass: SchedClass.utility,
        ownerClass: SchedClass.background))
    f.begin(port: port, service, 1, by: serverA)
    f.block(ui, on: port)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.interactive)
    f.unblock(ui)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.utility)
  }

  func testAWorkerWaitingOnThePortOfItsOwnOperationLendsNothing() {
    let f = Fixture()
    f.threads.base = [serverA: SchedClass.utility, ui: SchedClass.interactive]
    f.begin(port: port, service, 1, by: serverA)
    XCTAssertEqual(f.block(serverA, on: port), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.utility)
    XCTAssertEqual(f.block(ui, on: port), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
    XCTAssertEqual(f.unblock(serverA), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
    XCTAssertEqual(f.unblock(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.utility)
  }

  func testAReclassifiedWaiterLendsItsNewClass() {
    let f = Fixture()
    f.threads.base = [ui: SchedClass.utility, serverA: SchedClass.background]
    f.begin(port: port, service, 1, by: serverA)
    f.block(ui, on: port)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.utility)
    f.threads.base[ui] = SchedClass.interactive
    XCTAssertEqual(f.reclassify(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
    f.threads.base[ui] = SchedClass.background
    XCTAssertEqual(f.reclassify(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)
    XCTAssertEqual(f.reclassify(low), .absent)
  }

  func testADeadlineWaiterLendsTheHighestQoSClass() {
    let f = Fixture()
    f.threads.base = [ui: SchedClass.deadline, serverA: SchedClass.background]
    f.begin(port: port, service, 1, by: serverA)
    f.block(ui, on: port)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.interactive)
  }

  func testAnExitingWorkerStopsBeingRaisedAndItsLendersMoveOn() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, serverA: SchedClass.background, serverB: SchedClass.background,
    ]
    f.begin(port: port, service, 1, by: serverA)
    f.begin(port: port + 1, service, 2, by: serverA)
    f.block(ui, on: port)
    f.begin(port: port, service, 3, by: serverB)
    XCTAssertEqual(f.waits.worker(for: ui), serverA)

    XCTAssertEqual(f.releaseOwner(serverA), 2)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)
    XCTAssertEqual(f.waits.worker(for: ui), serverB)
    XCTAssertEqual(f.threads.effective(serverB), SchedClass.interactive)
    XCTAssertEqual(f.waits.workCount, 1)
    XCTAssertEqual(f.releaseOwner(serverA), 0)
  }

  func testIdentitiesAreExclusiveAndStorageIsBoundedAndReused() {
    let f = Fixture(works: 2, waiters: 2, ports: 1)
    f.threads.base = [ui: SchedClass.interactive, low: 1, mid: 1, serverA: 1]
    XCTAssertEqual(f.begin(port: 0, service, 1, by: serverA), .invalid)
    XCTAssertEqual(f.block(0, on: port), .invalid)
    XCTAssertEqual(f.begin(port: port, service, 1, by: serverA), .done)
    XCTAssertEqual(f.begin(port: port, service, 1, by: serverB), .duplicate)
    XCTAssertEqual(f.waits.owner(port: port, source: service, operation: 1), serverA)
    XCTAssertEqual(f.begin(port: port + 1, service, 2, by: serverA), .noSpace, "no port record")
    XCTAssertEqual(f.begin(port: port, service, 2, by: serverA), .done)
    XCTAssertEqual(f.begin(port: port, service, 3, by: serverA), .noSpace)
    XCTAssertEqual(f.block(ui, on: port), .done)
    XCTAssertEqual(f.block(ui, on: port), .duplicate)
    XCTAssertEqual(f.block(low, on: port), .done)
    XCTAssertEqual(f.block(mid, on: port), .noSpace)

    f.end(port: port, service, 1)
    f.end(port: port, service, 2)
    f.unblock(ui)
    f.unblock(low)
    XCTAssertEqual(f.waits.portCount, 0)
    XCTAssertEqual(f.waits.workCount, 0)
    XCTAssertEqual(f.waits.waiterCount, 0)
    // Everything is free again, for a different port.
    XCTAssertEqual(f.begin(port: port + 1, service, 7, by: serverA), .done)
    XCTAssertEqual(f.begin(port: port + 1, service, 8, by: serverA), .done)
    XCTAssertEqual(f.block(mid, on: port + 1), .done)
  }

  /// Completion identity is the exact triple of port, source object and
  /// operation serial. Two completion ports may issue the same serial for
  /// work on the same object without one terminal path ending the other.
  func testEqualOperationSerialsOnDifferentPortsDoNotCollide() {
    let f = Fixture()
    f.threads.base = [
      ui: SchedClass.interactive, serverA: SchedClass.background,
      serverB: SchedClass.utility,
    ]
    XCTAssertEqual(f.begin(port: port, service, 1, by: serverA), .done)
    XCTAssertEqual(f.begin(port: port + 1, service, 1, by: serverB), .done)
    XCTAssertEqual(f.waits.owner(port: port, source: service, operation: 1), serverA)
    XCTAssertEqual(f.waits.owner(port: port + 1, source: service, operation: 1), serverB)

    XCTAssertEqual(f.end(port: port, service, 1), .done)
    XCTAssertNil(f.waits.owner(port: port, source: service, operation: 1))
    XCTAssertEqual(f.waits.owner(port: port + 1, source: service, operation: 1), serverB)
    XCTAssertEqual(f.end(port: port + 1, service, 1), .done)
  }

  func testARefusedSchedulerUpdateIsReportedAndTheTablesStillChange() {
    let f = Fixture()
    f.threads.base = [ui: SchedClass.interactive, serverA: SchedClass.background]
    f.begin(port: port, service, 1, by: serverA)
    f.threads.refuse = [serverA]
    XCTAssertEqual(f.block(ui, on: port), .inconsistent)
    XCTAssertEqual(f.waits.worker(for: ui), serverA)
    f.threads.refuse = []
    XCTAssertEqual(f.unblock(ui), .done)
    XCTAssertEqual(f.threads.effective(serverA), SchedClass.background)
  }

  /// Random histories against a model: whatever the order of events, each
  /// worker runs at the highest class among itself and the threads paired
  /// with its operations, every blocked thread on a port with operations is
  /// paired, and lenders are spread as evenly as the pairing rule promises.
  func testRandomHistoriesKeepThePairingAndTheLentClasses() {
    var seed: UInt64 = 0x51ed_270b_9f3a_6c11
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let f = Fixture(works: 24, waiters: 24, ports: 3, edges: 64)
    let portIDs: [UInt64] = [900, 901, 902]
    let waiterIDs = (0..<16).map { UInt64(100 + $0) }
    let workerIDs = (0..<6).map { UInt64(200 + $0) }
    for id in waiterIDs { f.threads.base[id] = UInt8(1 + random(6)) }
    for id in workerIDs { f.threads.base[id] = UInt8(1 + random(5)) }
    var blocked: [UInt64: UInt64] = [:]  // waiter -> port
    var live: [UInt64: (port: UInt64, owner: UInt64)] = [:]  // operation -> ...
    var nextOperation: UInt64 = 1

    for step in 0..<6_000 {
      switch random(6) {
      case 0, 1:
        let waiter = waiterIDs[random(waiterIDs.count)]
        if blocked[waiter] == nil {
          let port = portIDs[random(portIDs.count)]
          XCTAssertEqual(f.block(waiter, on: port), .done)
          blocked[waiter] = port
        } else {
          XCTAssertEqual(f.unblock(waiter), .done)
          blocked[waiter] = nil
        }
      case 2:
        guard live.count < 20 else { break }
        let port = portIDs[random(portIDs.count)]
        let owner = workerIDs[random(workerIDs.count)]
        XCTAssertEqual(f.begin(port: port, 7, nextOperation, by: owner), .done)
        live[nextOperation] = (port, owner)
        nextOperation += 1
      case 3:
        guard let operation = live.keys.sorted().dropFirst(random(max(live.count, 1))).first
        else { break }
        XCTAssertEqual(f.end(port: live[operation]!.port, 7, operation), .done)
        live[operation] = nil
      case 4:
        let waiter = waiterIDs[random(waiterIDs.count)]
        f.threads.base[waiter] = UInt8(1 + random(6))
        if blocked[waiter] != nil { XCTAssertEqual(f.reclassify(waiter), .done) }
      default:
        guard random(8) == 0 else { break }
        let owner = workerIDs[random(workerIDs.count)]
        let held = live.filter { $0.value.owner == owner }
        XCTAssertEqual(f.releaseOwner(owner), held.count)
        for operation in held.keys { live[operation] = nil }
      }

      XCTAssertEqual(f.waits.workCount, live.count)
      XCTAssertEqual(f.waits.waiterCount, blocked.count)
      var lent: [UInt64: UInt8] = [:]
      for port in portIDs {
        let operations = live.filter { $0.value.port == port }
        let waiting = blocked.filter { $0.value == port }.keys
        for waiter in waiting {
          let worker = f.waits.worker(for: waiter)
          XCTAssertEqual(worker == nil, operations.isEmpty, "step \(step)")
          if let worker {
            lent[worker] = max(lent[worker] ?? 0, min(f.threads.base[waiter]!, SchedClass.interactive))
          }
        }
        let counts = operations.keys.map { f.waits.lenders(port: live[$0]!.port, source: 7, operation: $0)! }
        XCTAssertEqual(counts.reduce(0, +), operations.isEmpty ? 0 : waiting.count, "step \(step)")
        if counts.contains(0) {
          XCTAssertFalse(counts.contains { $0 > 1 }, "an operation is unraised beside a doubly served one at step \(step)")
        }
      }
      for worker in workerIDs {
        XCTAssertEqual(
          f.threads.effective(worker), max(f.threads.base[worker]!, lent[worker] ?? 0),
          "worker \(worker) after step \(step)")
      }
    }
  }
}

/// The table sits on the Port.wait sleep and wake paths and on asynchronous
/// Service.receive and reply. Blocking, pairing and waking must cost the same
/// whether a handful or tens of thousands of unrelated ports, operations and
/// waiters are recorded.
final class PortCompletionWaitBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    let f = Fixture(
      works: population + 8, waiters: population + 8, ports: population + 8,
      edges: population + 8)
    for index in 0..<population {
      let waiter = UInt64(1_000_000 + index)
      let worker = UInt64(5_000_000 + index)
      f.threads.base[waiter] = SchedClass.normal
      f.threads.base[worker] = SchedClass.utility
      let port = UInt64(10_000_000 + index / 4)
      XCTAssertEqual(f.begin(port: port, 100, UInt64(index + 1), by: worker), .done)
      XCTAssertEqual(f.block(waiter, on: port), .done)
    }
    f.threads.base[1] = SchedClass.interactive
    f.threads.base[2] = SchedClass.background
    let rounds = 100_000
    var lent = 0
    let start = Self.nanoseconds()
    for round in 0..<rounds {
      let operation = UInt64(round + 1)
      guard f.begin(port: 7, 9, operation, by: 2) == .done, f.block(1, on: 7) == .done
      else { return .infinity }
      lent &+= Int(f.threads.inherited[2] ?? 0)
      guard f.end(port: 7, 9, operation) == .done, f.unblock(1) == .done else { return .infinity }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(lent, rounds * Int(SchedClass.interactive))
    XCTAssertEqual(f.waits.workCount, population)
    return Double(elapsed) / Double(rounds)
  }

  func testBlockPairCompleteCostDoesNotGrowWithRecordedPortsAndWaiters() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 65_536)
    print("PortCompletionWaits begin+block+end+unblock: \(small) ns at 16 recorded, \(large) ns at 65536")
    XCTAssertLessThan(large, max(small * 4, 4_000))
  }
}
