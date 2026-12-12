import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The workspace rules make every operation's constant cost at scale part of
/// the change that lands it. Registration, discovery and withdrawal walk one
/// hash chain each, so they must cost the same with sixteen services live as
/// with sixteen thousand — a scan over the slots would diverge at once.
final class BootServiceBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(
    capacity: Int, preload: Int, iterations: Int
  ) -> (lookup: UInt64, cycle: UInt64) {
    let storage = TableStorage(count: capacity)
    defer { storage.destroy() }
    var table = storage.makeTable()

    // Preload distinct services so the measurement below runs with `preload`
    // unrelated registrations live.
    var names: [UnsafeRawBufferPointer] = []
    for index in 0..<preload {
      let name = nameBytes("preloaded.service.number.\(index)")
      names.append(name)
      guard case .registered = table.register(
        name: name, process: UInt64(index + 1), endpoint: UInt64(index + 1) &* 33 &+ 7)
      else { fatalError("preload failed at \(index)") }
    }
    let probe = names[preload / 2]
    let scratch = nameBytes("bench.scratch.service")

    // Discovery of one service with `preload` others live.
    var start = Self.nanoseconds()
    var found: UInt64 = 0
    for _ in 0..<iterations {
      if let registration = table.lookup(name: probe) { found &+= registration.token }
    }
    let lookup = (Self.nanoseconds() - start) / UInt64(iterations)
    XCTAssertNotEqual(found, 0)

    // A register + withdraw cycle — one slot's whole life in the registry —
    // with the same unrelated registrations live.
    var token: UInt64 = 0
    start = Self.nanoseconds()
    for _ in 0..<iterations {
      switch table.register(
        name: scratch, process: 0xBEEF, endpoint: 0xDEAD)
      {
      case .registered(let registration): token = registration.token
      default: fatalError("bench registration failed")
      }
      XCTAssertTrue(table.withdraw(token: token))
    }
    let cycle = (Self.nanoseconds() - start) / UInt64(iterations)
    return (lookup, cycle)
  }

  private func measureHandoff(capacity: Int, preload: Int, iterations: Int) -> UInt64 {
    let storage = TableStorage(count: capacity)
    defer { storage.destroy() }
    var table = storage.makeTable()
    for index in 0..<preload {
      let name = nameBytes("handoff.service.number.\(index)")
      guard case .registered = table.register(
        name: name, process: UInt64(index + 1), endpoint: UInt64(index + 1) &* 41 &+ 9)
      else { fatalError("handoff preload failed at \(index)") }
    }
    XCTAssertTrue(table.endBootWindow().newlyEnded)

    // Repeat the terminal edge. A correct implementation is the same flag
    // and two counters on the first and every later edge; measuring the
    // repeated edge catches any census scan in the terminal operation while
    // keeping table construction outside the measurement.
    let start = Self.nanoseconds()
    var census = 0
    for _ in 0..<iterations {
      let handoff = table.endBootWindow()
      XCTAssertFalse(handoff.newlyEnded)
      census &+= handoff.registrations
    }
    XCTAssertEqual(census, preload * iterations)
    return (Self.nanoseconds() - start) / UInt64(iterations)
  }

  func testRegistryCostIsFlatInUnrelatedServices() {
    let iterations = 2_000
    let small = measure(capacity: 32, preload: 16, iterations: iterations)
    let large = measure(capacity: 18_000, preload: 16_384, iterations: iterations)
    print("lookup: \(small.lookup) ns at 16 live, \(large.lookup) ns at 16,384 live")
    print("register+withdraw: \(small.cycle) ns at 16 live, \(large.cycle) ns at 16,384 live")
    // Hash chains share a bucket occasionally; a chain at 16,384 entries is
    // binomially a few deep where one at 16 is empty, so exact equality is
    // not the contract — absence of growth with scale is. The factor is
    // wide enough that only a scan can fail it.
    XCTAssertLessThanOrEqual(
      large.lookup, max(small.lookup * 8, 200),
      "discovery cost grew with unrelated registrations")
    XCTAssertLessThanOrEqual(
      large.cycle, max(small.cycle * 8, 400),
      "register/withdraw cost grew with unrelated registrations")
  }

  func testSupervisionHandoffCostIsFlatInUnrelatedServices() {
    let iterations = 2_000
    let small = measureHandoff(capacity: 32, preload: 16, iterations: iterations)
    let large = measureHandoff(capacity: 18_000, preload: 16_384, iterations: iterations)
    print("handoff: \(small) ns at 16 frozen, \(large) ns at 16,384 frozen")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 200),
      "supervision handoff cost grew with unrelated registrations")
  }
}

/// Validation, ordering and the whole chain boot are once-a-boot operations
/// over at most 64 services; their cost is constant in everything else by
/// construction. These benchmarks prove the constant is small enough that
/// the boot chain is never a boot-time cost center, and that validation of a
/// validated wiring never diverges with its depth.
final class BootChainBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// A wiring of `count` services in a dependency chain — the deepest shape
  /// the selection sort can meet: service 0 references 1, 1 references 2,
  /// and so on, each peer end with exactly one consumer.
  private func chainWiring(
    _ count: Int
  ) -> (
    UnsafeMutableBufferPointer<BootWiringService>, [UnsafeRawBufferPointer],
    [UnsafeMutableBufferPointer<BootWiringEntry>]
  ) {
    var names: [UnsafeRawBufferPointer] = []
    var entries: [UnsafeMutableBufferPointer<BootWiringEntry>] = []
    let services = UnsafeMutableBufferPointer<BootWiringService>.allocate(capacity: count)
    for index in 0..<count {
      let name = nameBytes("bench.chain.service.\(index)")
      names.append(name)
      let entryCount = index + 1 < count ? 1 : 0
      let entryStorage = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(
        capacity: max(entryCount, 1))
      if entryCount == 1 {
        entryStorage[0] = BootWiringEntry(
          tag: 4096, kind: .servicePeer, operand: UInt32(index + 1))
      }
      entries.append(entryStorage)
      services[index] = BootWiringService(
        name: name,
        entries: UnsafeBufferPointer(start: entryStorage.baseAddress, count: entryCount))
    }
    return (services, names, entries)
  }

  func testValidateAndOrderAtTheCeiling() {
    let count = 64
    let (services, _, _) = chainWiring(count)
    defer {
      for index in 0..<count {
        UnsafeMutableBufferPointer<BootWiringEntry>(
          start: UnsafeMutablePointer(mutating: services[index].entries.baseAddress),
          count: 1
        ).deallocate()
      }
      services.deallocate()
    }
    let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    defer { order.deallocate() }

    var start = Self.nanoseconds()
    var verdicts = 0
    for _ in 0..<100 {
      if case .valid = BootWiring.validate(UnsafeBufferPointer(services)) { verdicts += 1 }
    }
    let validate = (Self.nanoseconds() - start) / 100
    XCTAssertEqual(verdicts, 100)

    start = Self.nanoseconds()
    var ordered = 0
    for _ in 0..<100 {
      if BootWiring.startOrder(UnsafeBufferPointer(services), into: order) { ordered += 1 }
    }
    let sort = (Self.nanoseconds() - start) / 100
    XCTAssertEqual(ordered, 100)
    print("validate at 64 deep: \(validate) ns, startOrder: \(sort) ns")
    // Once a boot each, at the fixed ceiling of 64 — the cost cannot grow
    // with anything. The bounds exist to catch a divergence or a hidden
    // allocation, not to tune microseconds, and are wide because this
    // machine runs fifty unoptimized builds at once.
    XCTAssertLessThan(validate, 50_000_000, "validation diverged")
    XCTAssertLessThan(sort, 50_000_000, "ordering diverged")
  }

  func testChainBootAtTheCeiling() {
    let count = 64
    let (services, _, _) = chainWiring(count)
    defer {
      for index in 0..<count {
        UnsafeMutableBufferPointer<BootWiringEntry>(
          start: UnsafeMutablePointer(mutating: services[index].entries.baseAddress),
          count: 1
        ).deallocate()
      }
      services.deallocate()
    }
    let storage = TableStorage(count: count)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let harness = BootHarness()
    var machine = harness
    let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 48 + 8 * 64, alignment: 8)
    let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 64)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
    defer {
      order.deallocate()
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    let start = Self.nanoseconds()
    let outcome = BootChain.run(
      wiring: UnsafeBufferPointer(services), registry: &table, machine: &machine,
      process: { index in UInt64(1000 + index) },
      identity: { _ in harness.makeIdentity() },
      objects: { ordinal in ordinal < 64 ? UInt64(500 + ordinal) : nil },
      order: order, scratch: scratch, tags: tags, handles: handles)
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(outcome, .ready(count))
    print("full boot of the 64-service chain: \(elapsed) ns")
    XCTAssertEqual(table.count, count)
    // Every peer end consumed by the chain has no endpoint reverse lookup;
    // the one end nobody consumed — the chain head started last — is closed
    // exactly once by terminal cleanup instead of remaining kernel-held.
    for pair in harness.pairs.dropLast() {
      XCTAssertNil(table.lookupEndpoint(harness.koid(of: pair.peer)))
    }
    XCTAssertEqual(table.consumedEndpointCount, count - 1)
    XCTAssertEqual(table.closedEndpointCount, 1)
    XCTAssertEqual(harness.closed, [harness.pairs.last!.peer])
    XCTAssertNil(table.lookupEndpoint(harness.koid(of: harness.pairs.last!.peer)))
    XCTAssertLessThan(elapsed, 50_000_000, "the boot chain diverged")
  }
}
