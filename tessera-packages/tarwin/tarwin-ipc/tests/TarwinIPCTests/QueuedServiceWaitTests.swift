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
  let slots: UnsafeMutableBufferPointer<QueuedServiceWaitSlot>
  let edges: UnsafeMutableBufferPointer<WaitPropagationSlot>
  let waiterIndex: UnsafeMutableBufferPointer<Int>
  let ownerIndex: UnsafeMutableBufferPointer<Int>
  var waits: QueuedServiceWaits
  var graph: WaitPropagation
  let threads = Threads()

  init(calls: Int, edges edgeCount: Int = 64) {
    slots = .allocate(capacity: calls)
    slots.initialize(repeating: QueuedServiceWaitSlot())
    edges = .allocate(capacity: edgeCount)
    edges.initialize(repeating: WaitPropagationSlot())
    var buckets = 1
    while buckets < edgeCount { buckets <<= 1 }
    waiterIndex = .allocate(capacity: buckets)
    waiterIndex.initialize(repeating: -1)
    ownerIndex = .allocate(capacity: buckets)
    ownerIndex.initialize(repeating: -1)
    waits = QueuedServiceWaits(slots: slots)!
    graph = WaitPropagation(storage: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
  }

  deinit {
    slots.deallocate()
    edges.deallocate()
    waiterIndex.deallocate()
    ownerIndex.deallocate()
  }

  func serve(_ service: UInt64, _ transaction: UInt64, by server: UInt64) -> QueuedServiceWaitServe {
    waits.serve(
      service: service, transaction: transaction, server: server, graph: &graph,
      baseClass: threads.baseClass, apply: threads.apply)
  }

  @discardableResult
  func end(_ service: UInt64, _ transaction: UInt64) -> UInt64? {
    waits.end(
      service: service, transaction: transaction, graph: &graph,
      baseClass: threads.baseClass, apply: threads.apply)
  }

  @discardableResult
  func releaseServer(_ thread: UInt64) -> Int {
    waits.releaseServer(
      thread, graph: &graph, baseClass: threads.baseClass, apply: threads.apply)
  }
}

final class QueuedServiceWaitTests: XCTestCase {
  private let caller: UInt64 = 11, server: UInt64 = 21, other: UInt64 = 31, last: UInt64 = 41

  func testServerRunsAtTheBlockedCallersClassOnlyWhileItHoldsTheRequest() {
    let f = Fixture(calls: 4)
    f.threads.base = [caller: SchedClass.interactive, server: SchedClass.background]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 9, caller: caller), .admitted)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
    XCTAssertNil(f.waits.server(service: 5, transaction: 9))

    XCTAssertEqual(f.serve(5, 9, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.interactive)
    XCTAssertEqual(f.waits.server(service: 5, transaction: 9), server)
    XCTAssertEqual(f.threads.effective(caller), SchedClass.interactive)

    XCTAssertEqual(f.end(5, 9), caller)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.count, 0)
    XCTAssertNil(f.end(5, 9), "a late reply finds no blocked caller")
  }

  func testALowerClassCallerNeverLowersTheServer() {
    let f = Fixture(calls: 4)
    f.threads.base = [caller: SchedClass.background, server: SchedClass.initiated]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 9, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 9, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.initiated)
    f.end(5, 9)
    XCTAssertEqual(f.threads.effective(server), SchedClass.initiated)
  }

  func testAnAsynchronousRequestLendsNothing() {
    let f = Fixture(calls: 4)
    f.threads.base = [caller: SchedClass.interactive, server: SchedClass.background]
    XCTAssertEqual(f.serve(5, 9, by: server), .notWaiting)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
  }

  func testTheClassFollowsANestedQueuedCall() {
    let f = Fixture(calls: 4)
    f.threads.base = [
      caller: SchedClass.interactive, server: SchedClass.utility, other: SchedClass.background,
    ]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 1, by: server), .lent)
    // The server, while serving, calls a second service and blocks.
    XCTAssertEqual(f.waits.admit(service: 6, transaction: 1, caller: server), .admitted)
    XCTAssertEqual(f.serve(6, 1, by: other), .lent)
    XCTAssertEqual(f.threads.effective(other), SchedClass.interactive)

    // The first caller gives up: the inner server keeps only what the outer
    // server itself lends.
    XCTAssertEqual(f.end(5, 1), caller)
    XCTAssertEqual(f.threads.effective(server), SchedClass.utility)
    XCTAssertEqual(f.threads.effective(other), SchedClass.utility)
    XCTAssertEqual(f.end(6, 1), server)
    XCTAssertEqual(f.threads.effective(other), SchedClass.background)
  }

  func testAServerHoldingSeveralRequestsRunsAtTheHighestWaitingClass() {
    let f = Fixture(calls: 4)
    f.threads.base = [
      caller: SchedClass.interactive, other: SchedClass.normal, server: SchedClass.background,
    ]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 2, caller: other), .admitted)
    XCTAssertEqual(f.serve(5, 2, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.normal)
    XCTAssertEqual(f.serve(5, 1, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.interactive)
    f.end(5, 1)
    XCTAssertEqual(f.threads.effective(server), SchedClass.normal)
    f.end(5, 2)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
  }

  func testADeadlineCallerLendsTheHighestQoSClass() {
    let f = Fixture(calls: 4)
    f.threads.base = [caller: SchedClass.deadline, server: SchedClass.utility]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 9, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 9, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.interactive)
    f.end(5, 9)
    XCTAssertEqual(f.threads.effective(server), SchedClass.utility)
  }

  func testADeadlineServerInTheChainDoesNotStopPropagation() {
    let f = Fixture(calls: 4)
    f.threads.base = [
      caller: SchedClass.interactive, server: SchedClass.deadline, other: SchedClass.background,
    ]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 1, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.deadline)
    XCTAssertEqual(f.waits.admit(service: 6, transaction: 1, caller: server), .admitted)
    XCTAssertEqual(f.serve(6, 1, by: other), .lent)
    XCTAssertEqual(f.threads.effective(other), SchedClass.interactive)
  }

  func testTheCallersReclassificationReachesTheServer() {
    let f = Fixture(calls: 4)
    f.threads.base = [caller: SchedClass.utility, server: SchedClass.background]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 9, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 9, by: server), .lent)
    XCTAssertEqual(f.threads.effective(server), SchedClass.utility)
    f.threads.base[caller] = SchedClass.interactive
    XCTAssertTrue(
      f.waits.reclassify(
        service: 5, transaction: 9, graph: f.graph, baseClass: f.threads.baseClass,
        apply: f.threads.apply))
    XCTAssertEqual(f.threads.effective(server), SchedClass.interactive)
    XCTAssertFalse(
      f.waits.reclassify(
        service: 5, transaction: 10, graph: f.graph, baseClass: f.threads.baseClass,
        apply: f.threads.apply))
  }

  func testAnExitingServerStopsBorrowingAndItsCallersKeepWaiting() {
    let f = Fixture(calls: 4)
    f.threads.base = [
      caller: SchedClass.interactive, other: SchedClass.initiated, server: SchedClass.background,
      last: SchedClass.background,
    ]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 2, caller: other), .admitted)
    XCTAssertEqual(f.waits.admit(service: 7, transaction: 1, caller: last), .admitted)
    XCTAssertEqual(f.serve(5, 1, by: server), .lent)
    XCTAssertEqual(f.serve(5, 2, by: server), .lent)

    XCTAssertEqual(f.releaseServer(server), 2)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.count, 3)
    XCTAssertNil(f.waits.server(service: 5, transaction: 1))
    XCTAssertEqual(f.waits.caller(service: 5, transaction: 2), other)
    XCTAssertEqual(f.releaseServer(server), 0)
    // Each call still ends exactly once, for its own caller.
    XCTAssertEqual(f.end(5, 1), caller)
    XCTAssertEqual(f.end(5, 2), other)
    XCTAssertEqual(f.end(7, 1), last)
    XCTAssertEqual(f.waits.count, 0)
  }

  func testRefusalsChangeNothing() {
    let f = Fixture(calls: 2)
    f.threads.base = [caller: SchedClass.interactive, server: SchedClass.background]
    XCTAssertEqual(f.waits.admit(service: 0, transaction: 1, caller: caller), .invalid)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 0, caller: caller), .invalid)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: 0), .invalid)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: other), .duplicate)
    XCTAssertEqual(f.waits.caller(service: 5, transaction: 1), caller)

    XCTAssertEqual(f.serve(5, 1, by: caller), .refused, "a thread cannot wait on itself")
    XCTAssertEqual(f.serve(5, 1, by: 99), .refused, "unknown server thread")
    XCTAssertNil(f.waits.server(service: 5, transaction: 1))
    XCTAssertEqual(f.serve(5, 1, by: server), .lent)
    f.threads.base[other] = SchedClass.utility
    XCTAssertEqual(f.serve(5, 1, by: other), .refused, "a request is received once")
    XCTAssertEqual(f.waits.server(service: 5, transaction: 1), server)
    XCTAssertEqual(f.threads.effective(other), SchedClass.utility)

    XCTAssertEqual(f.waits.admit(service: 5, transaction: 2, caller: other), .admitted)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 3, caller: last), .noSpace)
    f.end(5, 1)
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 3, caller: last), .admitted)
  }

  func testARefusedSchedulerUpdateIsReportedAndTheWaitStillEnds() {
    let f = Fixture(calls: 2)
    f.threads.base = [caller: SchedClass.interactive, server: SchedClass.background]
    f.threads.refuse = [server]
    XCTAssertEqual(f.waits.admit(service: 5, transaction: 1, caller: caller), .admitted)
    XCTAssertEqual(f.serve(5, 1, by: server), .inconsistent)
    f.threads.refuse = []
    XCTAssertEqual(f.end(5, 1), caller)
    XCTAssertEqual(f.threads.effective(server), SchedClass.background)
    XCTAssertEqual(f.waits.count, 0)
  }

  /// Random admissions, receives, endings and server exits against a model
  /// that recomputes every thread's class from the live waits.
  func testAgreesWithAReferenceModelUnderRandomOperations() {
    struct Call { var caller: UInt64; var server: UInt64 }
    var seed: UInt64 = 0x5eed_1234_abcd_0001
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let threadCount = 24
    let f = Fixture(calls: 16, edges: 32)
    for thread in 1...threadCount {
      f.threads.base[UInt64(thread)] = UInt8(1 + random(6))
    }
    var model: [UInt64: Call] = [:]  // key: service << 16 | transaction
    func expected(_ thread: UInt64) -> UInt8 {
      var best = f.threads.base[thread]!
      var seen: Set<UInt64> = [thread]
      var frontier = [thread]
      while let owner = frontier.popLast() {
        for call in model.values where call.server == owner && !seen.contains(call.caller) {
          seen.insert(call.caller)
          best = max(best, min(f.threads.base[call.caller]!, SchedClass.interactive))
          frontier.append(call.caller)
        }
      }
      return best
    }
    func blocked(_ thread: UInt64) -> Bool { model.values.contains { $0.caller == thread } }

    for step in 0..<6_000 {
      let service = UInt64(1 + random(3))
      let transaction = UInt64(1 + random(6))
      let key = service << 16 | transaction
      switch random(4) {
      case 0:
        let caller = UInt64(1 + random(threadCount))
        guard !blocked(caller) else { continue }
        let result = f.waits.admit(service: service, transaction: transaction, caller: caller)
        if model[key] != nil {
          XCTAssertEqual(result, .duplicate)
        } else if model.count == f.waits.capacity {
          XCTAssertEqual(result, .noSpace)
        } else {
          XCTAssertEqual(result, .admitted)
          model[key] = Call(caller: caller, server: 0)
        }
      case 1:
        let server = UInt64(1 + random(threadCount))
        // A blocked thread cannot be executing Service.receive.
        guard !blocked(server) else { continue }
        let result = f.serve(service, transaction, by: server)
        if let call = model[key] {
          if call.server == 0 {
            XCTAssertEqual(result, .lent)
            model[key]!.server = server
          } else {
            XCTAssertEqual(result, .refused)
          }
        } else {
          XCTAssertEqual(result, .notWaiting)
        }
      case 2:
        XCTAssertEqual(f.end(service, transaction), model.removeValue(forKey: key)?.caller)
      default:
        let server = UInt64(1 + random(threadCount))
        let held = model.filter { $0.value.server == server }.map(\.key)
        XCTAssertEqual(f.releaseServer(server), held.count)
        for key in held { model[key]!.server = 0 }
      }
      XCTAssertEqual(f.waits.count, model.count)
      for thread in 1...threadCount where f.threads.inherited[UInt64(thread)] != nil {
        XCTAssertEqual(
          f.threads.effective(UInt64(thread)), expected(UInt64(thread)),
          "thread \(thread) after step \(step)")
      }
    }
  }
}

/// The table sits on the queued Service.receive and reply paths. Admitting,
/// serving and ending one call must cost the same whether a handful or tens
/// of thousands of unrelated callers are blocked.
final class QueuedServiceWaitBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    let f = Fixture(calls: population + 8, edges: population + 8)
    // Unrelated blocked callers, each served by its own server thread.
    for index in 0..<population {
      let caller = UInt64(1_000_000 + index)
      let server = UInt64(5_000_000 + index)
      f.threads.base[caller] = SchedClass.normal
      f.threads.base[server] = SchedClass.utility
      XCTAssertEqual(
        f.waits.admit(service: UInt64(100 + index / 8), transaction: UInt64(index + 1), caller: caller),
        .admitted)
      XCTAssertEqual(f.serve(UInt64(100 + index / 8), UInt64(index + 1), by: server), .lent)
    }
    f.threads.base[1] = SchedClass.interactive
    f.threads.base[2] = SchedClass.background
    let rounds = 100_000
    var lent = 0
    let start = Self.nanoseconds()
    for round in 0..<rounds {
      let transaction = UInt64(round + 1)
      guard f.waits.admit(service: 7, transaction: transaction, caller: 1) == .admitted,
        f.serve(7, transaction, by: 2) == .lent
      else { return .infinity }
      lent &+= Int(f.threads.inherited[2] ?? 0)
      guard f.end(7, transaction) == 1 else { return .infinity }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(lent, rounds * Int(SchedClass.interactive))
    XCTAssertEqual(f.waits.count, population)
    return Double(elapsed) / Double(rounds)
  }

  func testAdmitServeEndCostDoesNotGrowWithBlockedCallers() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 65_536)
    print("QueuedServiceWaits admit+serve+end: \(small) ns at 16 blocked, \(large) ns at 65536")
    XCTAssertLessThan(large, max(small * 4, 4_000))
  }
}
