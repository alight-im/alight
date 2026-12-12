import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The reference-release table over storage the test owns, against a plain
/// model of source to delivery and reporting order.
final class TcpReferenceReleaseTableTests: XCTestCase {
  private func withTable(_ capacity: Int, _ body: (TcpReferenceReleaseTable) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpReferenceReleaseTable.storageWords(capacity: capacity)!)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    body(TcpReferenceReleaseTable(formatting: words, capacity: capacity)!)
  }

  private func order(of table: TcpReferenceReleaseTable) -> [UInt64] {
    var out: [UInt64] = []
    var name = table.first
    while let current = name {
      out.append(table.entry(current)!.source)
      name = table.next(after: current)
    }
    return out
  }

  func testReportsAreFoundInOrderAndRetire() {
    withTable(8) { table in
      XCTAssertNil(table.first)
      XCTAssertNotNil(table.append(source: 7, delivered: true))
      XCTAssertNotNil(table.append(source: 9, delivered: false))
      XCTAssertNotNil(table.append(source: 11, delivered: true))
      XCTAssertEqual(table.count, 3)
      XCTAssertEqual(order(of: table), [7, 9, 11])
      let middle = table.number(of: 9)!
      XCTAssertEqual(table.entry(middle), TcpReferenceRelease(source: 9, delivered: false))
      XCTAssertEqual(table.remove(middle), TcpReferenceRelease(source: 9, delivered: false))
      XCTAssertNil(table.number(of: 9))
      XCTAssertEqual(order(of: table), [7, 11])
      XCTAssertNil(table.remove(middle))
    }
  }

  func testAttachingStorageHoldsTheSameTable() {
    let needed = TcpReferenceReleaseTable.storageWords(capacity: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let formatted = TcpReferenceReleaseTable(formatting: words, capacity: 4)!
    XCTAssertNotNil(formatted.append(source: 7, delivered: true))
    let copy = formatted
    XCTAssertEqual(copy.count, 1)
    let attached = TcpReferenceReleaseTable(attaching: words)!
    XCTAssertEqual(attached.entry(attached.number(of: 7)!), TcpReferenceRelease(source: 7, delivered: true))
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    XCTAssertNil(TcpReferenceReleaseTable(attaching: short))
    XCTAssertNil(TcpReferenceReleaseTable.storageWords(capacity: 0))
  }

  func testAFullTableRefusesAndMoveKeepsOrderNamesAndFreeRecords() {
    withTable(8) { table in
      for source: UInt64 in 1...6 {
        XCTAssertNotNil(table.append(source: source, delivered: source & 1 == 0))
      }
      _ = table.remove(table.number(of: 2)!)
      _ = table.remove(table.number(of: 4)!)
      XCTAssertNotNil(table.append(source: 7, delivered: false))
      let names = Dictionary(uniqueKeysWithValues: (UInt64(1)...7).compactMap { source in
        table.number(of: source).map { (source, $0) }
      })
      XCTAssertEqual(names.count, 5)

      let needed = TcpReferenceReleaseTable.storageWords(capacity: 16)!
      let larger = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
      larger.initialize(repeating: 0)
      defer { larger.deallocate() }
      let moved = TcpReferenceReleaseTable(formatting: larger, capacity: 16)!
      XCTAssertTrue(table.move(into: moved))
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(moved.count, 5)
      XCTAssertEqual(order(of: moved), [1, 3, 5, 6, 7])
      for (source, name) in names {
        XCTAssertEqual(moved.number(of: source), name)
        XCTAssertEqual(moved.entry(name)?.delivered, source & 1 == 0)
      }
      // Retired and newly added records both admit again: the table fills exactly.
      for source: UInt64 in 8...18 { XCTAssertNotNil(moved.append(source: source, delivered: false)) }
      XCTAssertEqual(moved.count, 16)
      XCTAssertNil(moved.append(source: 19, delivered: false))
      for source: UInt64 in 8...18 { XCTAssertNotNil(moved.number(of: source)) }
    }
  }

  func testChurnAgainstAModel() {
    withTable(32) { table in
      var state: UInt64 = 41
      func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
      }
      var model: [UInt64: Bool] = [:]
      var source: UInt64 = 0
      for _ in 0..<4_000 {
        if model.count < 24, next(3) != 0 {
          source += 1
          XCTAssertNotNil(table.append(source: source, delivered: source & 1 == 0))
          model[source] = source & 1 == 0
        } else if !model.isEmpty {
          let victim = model.keys.sorted()[next(model.count)]
          let name = table.number(of: victim)
          XCTAssertNotNil(name)
          XCTAssertEqual(table.remove(name!)?.delivered, model[victim])
          model[victim] = nil
        }
        XCTAssertEqual(table.count, model.count)
      }
      for (source, delivered) in model {
        let name = table.number(of: source)
        XCTAssertNotNil(name)
        XCTAssertEqual(table.entry(name!)?.delivered, delivered)
        XCTAssertTrue(order(of: table).contains(source))
      }
    }
  }

  func testHostedSinkGrowsDrainsInOrderAndDiscardsBySource() {
    let sink = TcpReferenceSink()
    for source: UInt64 in 1...40 { sink.report(source: source, delivered: source & 1 == 0) }
    XCTAssertEqual(sink.count, 40)
    XCTAssertTrue(sink.discardReport(source: 20))
    XCTAssertFalse(sink.discardReport(source: 20))
    XCTAssertEqual(sink.count, 39)
    let drained = sink.drain()
    XCTAssertEqual(drained.count, 39)
    XCTAssertEqual(drained.map(\.source), (UInt64(1)...40).filter { $0 != 20 })
    XCTAssertEqual(drained.first?.delivered, false)
    XCTAssertTrue(sink.isEmpty)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds to find and retire one report, then report the source
  /// again, among `unrelated` reports of other sources.
  private func withdrawCost(unrelated: Int) -> Double {
    let capacity = unrelated + 8
    let needed = TcpReferenceReleaseTable.storageWords(capacity: capacity)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let table = TcpReferenceReleaseTable(formatting: words, capacity: capacity)!
    XCTAssertNotNil(table.append(source: 7, delivered: false))
    for index in 0..<unrelated {
      XCTAssertNotNil(table.append(source: UInt64(100 + index), delivered: false))
    }
    let rounds = 20_000
    var best = Double.infinity
    for _ in 0..<5 {
      var delivered = false
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let name = table.number(of: 7)!
        delivered = table.remove(name)!.delivered
        XCTAssertNotNil(table.append(source: 7, delivered: delivered))
      }
      precondition(!delivered)
      best = min(best, Double(Self.nanoseconds() - start) / Double(rounds))
    }
    return best
  }

  func testWithdrawalCostDoesNotGrowWithUnrelatedReports() {
    let small = withdrawCost(unrelated: 64)
    let large = withdrawCost(unrelated: 32_768)
    print("TcpReferenceReleaseTable: \(Int(small)) ns/withdrawal beside 64 unrelated, \(Int(large)) ns beside 32768")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }

  /// Nanoseconds to drain four reports after `unrelated` reports have come
  /// and gone, leaving the sink's storage large.
  private func drainCost(unrelated: Int) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let sink = TcpReferenceSink()
      for index in 0..<unrelated {
        let source = UInt64(100 + index)
        sink.report(source: source, delivered: false)
      }
      for index in 0..<unrelated { sink.discardReport(source: UInt64(100 + index)) }
      for source: UInt64 in 1...4 { sink.report(source: source, delivered: false) }
      let start = Self.nanoseconds()
      let drained = sink.drain()
      best = min(best, Double(Self.nanoseconds() - start))
      precondition(drained.count == 4)
    }
    return best
  }

  func testDrainCostDoesNotGrowWithStorageLeftByUnrelatedReports() {
    let small = drainCost(unrelated: 64)
    let large = drainCost(unrelated: 32_768)
    print("TcpReferenceSink: \(Int(small)) ns/drain after 64 unrelated, \(Int(large)) ns after 32768")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}
