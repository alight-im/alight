import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The fixed per-subflow first-transmission assignment table (decision
/// NET-126) over words the test owns.
final class MpPendingTableTests: XCTestCase {
  private final class Fixture {
    let words: UnsafeMutableBufferPointer<UInt64>
    let table: MpPendingTable
    init(capacity: Int) {
      words = .allocate(capacity: MpPendingTable.storageWords(capacity: capacity)!)
      words.initialize(repeating: 0)
      table = MpPendingTable(formatting: words, capacity: capacity)!
    }
    deinit { words.deallocate() }
  }

  func testCapacityRefusesGrowthAndRemovalMakesRoom() {
    let f = Fixture(capacity: 2)
    var table = f.table
    XCTAssertTrue(table.insert(MpMapping(dsn: 10, subflow: 1, payloadBytes: 3, dataFin: false)))
    XCTAssertTrue(table.insert(MpMapping(dsn: 20, subflow: 2, payloadBytes: 4, dataFin: true)))
    XCTAssertFalse(table.insert(MpMapping(dsn: 30, subflow: 3, payloadBytes: 1, dataFin: false)))
    XCTAssertEqual(table.count, 2)
    XCTAssertTrue(table.remove(1))
    XCTAssertFalse(table.remove(1))
    XCTAssertTrue(table.insert(MpMapping(dsn: 30, subflow: 3, payloadBytes: 1, dataFin: false)))
    XCTAssertEqual(table.count, 2)
  }

  func testMappingsAndInstallationRoundTripThroughTheWords() {
    let f = Fixture(capacity: 1)
    var table = f.table
    let initial = MpMapping(dsn: 10, subflow: 7, payloadBytes: 3, dataFin: true)
    XCTAssertTrue(table.insert(initial))
    XCTAssertEqual(table.mapping(of: 7), initial)
    XCTAssertFalse(table.installed(7))
    XCTAssertTrue(table.markInstalled(7, true))
    XCTAssertTrue(table.installed(7))
    let shortened = MpMapping(dsn: 10, subflow: 7, payloadBytes: 2, dataFin: false)
    XCTAssertTrue(table.store(shortened, installed: true))
    XCTAssertEqual(table.mapping(of: 7), shortened)
    XCTAssertTrue(table.installed(7))
    XCTAssertNil(table.mapping(of: 8))
    XCTAssertFalse(table.markInstalled(8, true))
  }

  func testDuplicateSubflowAndMismatchedReplacementAreRefused() {
    let f = Fixture(capacity: 2)
    var table = f.table
    XCTAssertTrue(table.insert(MpMapping(dsn: 10, subflow: 7, payloadBytes: 3, dataFin: false)))
    XCTAssertFalse(table.insert(MpMapping(dsn: 11, subflow: 7, payloadBytes: 1, dataFin: false)))
    XCTAssertFalse(table.store(MpMapping(dsn: 10, subflow: 8, payloadBytes: 1, dataFin: false), installed: false))
    XCTAssertEqual(table.mapping(of: 7), MpMapping(dsn: 10, subflow: 7, payloadBytes: 3, dataFin: false))
  }

  func testAttachingValidatesTheGeometry() {
    let f = Fixture(capacity: 2)
    XCTAssertNotNil(MpPendingTable(attaching: f.words))
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    XCTAssertNil(MpPendingTable(attaching: short))
  }
}
