import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class FlowPacingTests: XCTestCase {
  func testDepartureSpacingMatchesRate() {
    // 1 GB/s = 1 byte per ns. 1500-byte packets depart 1500 ns apart.
    var p = FlowPacer(rate: 1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 10_000), 10_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 10_100), 11_500)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 11_600), 13_000)
  }

  func testQuietFlowRestartsAtNowWithoutBanking() {
    var p = FlowPacer(rate: 1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 0), 0)
    // Idle far past the departure time: no credit, next is now.
    XCTAssertEqual(p.schedule(bytes: 1500, now: 1_000_000), 1_000_000)
    // ...but a following packet still waits its own transmission time.
    XCTAssertEqual(p.schedule(bytes: 1500, now: 1_000_001), 1_001_500)
  }

  func testDisarmedPacerImposesNoDelay() {
    var p = FlowPacer(rate: 0)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 777), 777)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 778), 778)
    p.setRate(1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 779), 779)
    XCTAssertEqual(p.schedule(bytes: 1, now: 780), 779 + 1500)
  }

  func testTinyRateSaturatesInsteadOfWrapping() {
    var p = FlowPacer(rate: 1)  // 1 byte per second
    // Depart near the clock ceiling with centuries of gap ahead: the
    // accumulated departure saturates at .max instead of wrapping.
    _ = p.schedule(bytes: 65535, now: .max - 100)
    // Even after time passes (small `now`, monotonic test clock restart
    // impossible in practice — this exercises the stored saturating value),
    // the answer is the ceiling, never a small wrapped time.
    XCTAssertEqual(p.schedule(bytes: 1, now: 5), .max)
  }

  func testPacingRateConversion() {
    // 15000-byte window over 10 ms RTT = 1.5 MB/s.
    XCTAssertEqual(pacingRate(windowBytes: 15_000, srttNanos: 10_000_000), 1_500_000)
    XCTAssertEqual(pacingRate(windowBytes: 1500, srttNanos: 0), 0)
  }

  func testFlowKeyDiscriminatesEveryTupleElement() {
    let base = flowKey(
      family: .v4, source: [10, 0, 0, 1], destination: [10, 0, 0, 2], sourcePort: 1000,
      destinationPort: 80, transportProtocol: 6)
    XCTAssertNotEqual(base, 0)
    // Deterministic.
    XCTAssertEqual(
      base,
      flowKey(
        family: .v4, source: [10, 0, 0, 1], destination: [10, 0, 0, 2], sourcePort: 1000,
        destinationPort: 80, transportProtocol: 6))
    func variant(
      family: IpFamily = .v4, source: [UInt8] = [10, 0, 0, 1],
      destination: [UInt8] = [10, 0, 0, 2], sourcePort: UInt16 = 1000,
      destinationPort: UInt16 = 80, proto: UInt8 = 6
    ) -> UInt64 {
      flowKey(
        family: family, source: source, destination: destination, sourcePort: sourcePort,
        destinationPort: destinationPort, transportProtocol: proto)
    }
    XCTAssertNotEqual(base, variant(source: [10, 0, 0, 3]))
    XCTAssertNotEqual(base, variant(destination: [10, 0, 0, 3]))
    XCTAssertNotEqual(base, variant(sourcePort: 1001))
    XCTAssertNotEqual(base, variant(destinationPort: 81))
    XCTAssertNotEqual(base, variant(proto: 17))
    // The reversed tuple is a different flow.
    XCTAssertNotEqual(
      base, variant(source: [10, 0, 0, 2], destination: [10, 0, 0, 1], sourcePort: 80,
        destinationPort: 1000))
  }

  func testFlowKeyAvalancheAcrossManyInputs() {
    // Sanity: 1000 distinct flows should produce essentially distinct keys.
    var seen = Set<UInt64>()
    for i in 0..<1000 {
      seen.insert(
        flowKey(
          family: .v4, source: [10, 0, UInt8(i >> 8), UInt8(i & 0xff)], destination: [10, 1, 0, 1],
          sourcePort: UInt16(i), destinationPort: 443, transportProtocol: 6))
    }
    XCTAssertGreaterThan(seen.count, 990)
  }

  func testFlowPacerTableAgreesWithTheInlinePacer() {
    var words = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: 4)!)
    words.withUnsafeMutableBufferPointer { storage in
      let table = FlowPacerTable(formatting: storage, capacity: 4)!
      XCTAssertTrue(table.insert(0))
      XCTAssertTrue(table.insert(7))
      XCTAssertTrue(table.setRate(0, bytesPerSecond: 1_000_000_000))
      XCTAssertTrue(table.setRate(7, bytesPerSecond: 1))
      var zero = FlowPacer(rate: 1_000_000_000)
      var seven = FlowPacer(rate: 1)
      for (now, bytes) in [(10_000, 1500), (10_100, 1500), (1_000_000, 1), (1_000_001, 1500)] {
        XCTAssertEqual(
          table.schedule(0, bytes: UInt32(bytes), now: UInt64(now)),
          zero.schedule(bytes: UInt32(bytes), now: UInt64(now)))
        XCTAssertEqual(
          table.schedule(7, bytes: UInt32(bytes), now: UInt64(now)),
          seven.schedule(bytes: UInt32(bytes), now: UInt64(now)))
      }
      XCTAssertEqual(table.rate(of: 0), 1_000_000_000)
      XCTAssertEqual(table.rate(of: 7), 1)
      // Inserting a flow that already exists is idempotent, never a reset.
      XCTAssertTrue(table.insert(0))
      XCTAssertEqual(
        table.schedule(0, bytes: 1, now: 1_000_002), zero.schedule(bytes: 1, now: 1_000_002))
      XCTAssertNil(table.schedule(99, bytes: 1, now: 0))
      XCTAssertFalse(table.setRate(99, bytesPerSecond: 1))
      XCTAssertTrue(table.remove(7))
      XCTAssertNil(table.rate(of: 7))
      XCTAssertFalse(table.remove(7))
      XCTAssertTrue(table.contains(0))
    }
  }

  func testAFullFlowPacerTableRefusesAndMovesKeepingState() {
    var smallWords = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: 2)!)
    var largeWords = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: 5)!)
    smallWords.withUnsafeMutableBufferPointer { smallStorage in
      largeWords.withUnsafeMutableBufferPointer { largeStorage in
        let small = FlowPacerTable(formatting: smallStorage, capacity: 2)!
        let large = FlowPacerTable(formatting: largeStorage, capacity: 5)!
        XCTAssertTrue(small.insert(1))
        XCTAssertTrue(small.insert(2))
        XCTAssertTrue(small.setRate(1, bytesPerSecond: 1_000_000_000))
        let first = small.schedule(1, bytes: 1500, now: 0)
        XCTAssertFalse(small.insert(3))
        XCTAssertEqual(small.count, 2)
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertEqual(large.count, 2)
        XCTAssertEqual(large.rate(of: 1), 1_000_000_000)
        var oracle = FlowPacer(rate: 1_000_000_000)
        XCTAssertEqual(first, oracle.schedule(bytes: 1500, now: 0))
        XCTAssertEqual(large.schedule(1, bytes: 1500, now: 1), oracle.schedule(bytes: 1500, now: 1))
      }
    }
    let needed = FlowPacerTable.storageWords(capacity: 2)!
    var short = [UInt64](repeating: 0, count: needed)
    short.withUnsafeMutableBufferPointer { storage in
      let incomplete = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(FlowPacerTable(formatting: incomplete, capacity: 2))
      XCTAssertNil(FlowPacerTable(attaching: storage), "never formatted")
      XCTAssertNotNil(FlowPacerTable(formatting: storage, capacity: 2))
      XCTAssertNotNil(FlowPacerTable(attaching: storage))
      XCTAssertNil(FlowPacerTable(attaching: incomplete))
    }
    XCTAssertNil(FlowPacerTable.storageWords(capacity: 0))
  }

  func testHostedFlowPacerMapGrowsKeepingState() {
    var map = FlowPacerMap()
    map.setRateEnsured(3, bytesPerSecond: 1_000_000_000)
    XCTAssertEqual(map.schedule(3, bytes: 1500, now: 0), 0)
    for key in 0..<UInt64(40) { map.ensure(key) }
    XCTAssertTrue(map.contains(3))
    XCTAssertEqual(map.schedule(3, bytes: 1500, now: 1), 1500)
    var oracle = FlowPacer(rate: 1_000_000_000)
    XCTAssertEqual(oracle.schedule(bytes: 1500, now: 0), 0)
    XCTAssertEqual(oracle.schedule(bytes: 1500, now: 1), 1500)
    XCTAssertTrue(map.remove(3))
    XCTAssertFalse(map.contains(3))
  }
}

/// A pacer lookup/update is one keyed probe, never a scan of unrelated flows.
final class FlowPacerTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testSchedulingCostDoesNotGrowWithTheFlowsHeld() {
    func measure(flows: Int) -> UInt64 {
      var words = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: flows)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let table = FlowPacerTable(formatting: storage, capacity: flows)!
        for n in 0..<UInt64(flows) {
          XCTAssertTrue(table.insert(n))
          XCTAssertTrue(table.setRate(n, bytesPerSecond: 1_000_000_000))
        }
        var best = UInt64.max
        var total: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<100_000 {
            total &+= table.schedule(UInt64(round % flows), bytes: 1200, now: UInt64(round)) ?? 0
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertNotEqual(total, 0)
        XCTAssertEqual(table.count, flows)
        return best
      }
    }
    let sparse = measure(flows: 64)
    let dense = measure(flows: 131_072)
    print("flow-pacer sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "pacing grew from \(sparse) to \(dense) ns with the flows held")
  }
}
