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
}
