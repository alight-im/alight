import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The fixed per-subflow facts table (decision NET-127) over words the
/// test owns: reset obligations, MP_FAIL exchanges, removal probes and
/// address ids of one pipe's registered subflows.
final class MpSubflowFactsTests: XCTestCase {
  private final class Fixture {
    let words: UnsafeMutableBufferPointer<UInt64>
    let table: MpSubflowFacts
    init(capacity: Int) {
      words = .allocate(capacity: MpSubflowFacts.storageWords(capacity: capacity)!)
      words.initialize(repeating: 0)
      table = MpSubflowFacts(formatting: words, capacity: capacity)!
    }
    deinit { words.deallocate() }
  }

  func testRegistrationCapacityRefusesAndRemovalMakesRoom() {
    let f = Fixture(capacity: 2)
    var table = f.table
    XCTAssertTrue(table.insert(1))
    XCTAssertTrue(table.insert(2))
    XCTAssertFalse(table.insert(3))
    XCTAssertFalse(table.insert(1))
    XCTAssertEqual(table.count, 2)
    XCTAssertTrue(table.remove(1))
    XCTAssertFalse(table.remove(1))
    XCTAssertTrue(table.insert(3))
    XCTAssertEqual(table.count, 2)
  }

  func testOwedMarksArePerSubflowAndDieWithTheEntry() {
    let f = Fixture(capacity: 4)
    var table = f.table
    XCTAssertTrue(table.insert(7))
    XCTAssertTrue(table.insert(8))
    XCTAssertFalse(table.marked(7, .protocolReset))
    XCTAssertTrue(table.mark(7, .protocolReset))
    XCTAssertTrue(table.mark(8, .interferenceReset))
    XCTAssertTrue(table.marked(7, .protocolReset))
    XCTAssertFalse(table.marked(8, .protocolReset))
    XCTAssertTrue(table.marked(8, .interferenceReset))
    // Marking or clearing a subflow the table does not carry is refused.
    XCTAssertFalse(table.mark(9, .protocolReset))
    XCTAssertFalse(table.unmark(9, .protocolReset))
    XCTAssertTrue(table.unmark(7, .protocolReset))
    XCTAssertFalse(table.marked(7, .protocolReset))
    // Removal drops every obligation the entry carried.
    XCTAssertTrue(table.mark(7, .fastCloseReset))
    XCTAssertTrue(table.remove(7))
    XCTAssertTrue(table.insert(7))
    XCTAssertFalse(table.marked(7, .fastCloseReset))
  }

  func testFailResetRoundTripsThroughTheWords() {
    let f = Fixture(capacity: 1)
    var table = f.table
    XCTAssertTrue(table.insert(3))
    XCTAssertNil(table.failResetDsn(of: 3))
    XCTAssertNil(table.failResetDsn(of: 4))
    XCTAssertTrue(table.setFailReset(3, dsn: 42))
    XCTAssertEqual(table.failResetDsn(of: 3), 42)
    XCTAssertTrue(table.setFailReset(3, dsn: 43))
    XCTAssertEqual(table.failResetDsn(of: 3), 43)
    XCTAssertTrue(table.clearFailReset(3))
    XCTAssertNil(table.failResetDsn(of: 3))
    XCTAssertFalse(table.setFailReset(4, dsn: 1))
  }

  func testFailAckStatesAreExactlyOneAtATime() {
    let f = Fixture(capacity: 1)
    var table = f.table
    XCTAssertTrue(table.insert(5))
    guard case .none = table.failAck(of: 5) else { return XCTFail() }
    XCTAssertTrue(table.setFailAck(5, .owed(dsn: 10)))
    guard case .owed(let dsn) = table.failAck(of: 5) else { return XCTFail() }
    XCTAssertEqual(dsn, 10)
    XCTAssertTrue(table.setFailAck(5, .awaiting(dsn: 10, deadline: 99, interval: 4)))
    guard case .awaiting(let dsn2, let deadline, let interval) = table.failAck(of: 5)
    else { return XCTFail() }
    XCTAssertEqual(dsn2, 10)
    XCTAssertEqual(deadline, 99)
    XCTAssertEqual(interval, 4)
    // Replacing awaiting with owed drops the retransmission facts.
    XCTAssertTrue(table.setFailAck(5, .owed(dsn: 11)))
    guard case .owed(let dsn3) = table.failAck(of: 5) else { return XCTFail() }
    XCTAssertEqual(dsn3, 11)
    XCTAssertTrue(table.setFailAck(5, .none))
    guard case .none = table.failAck(of: 5) else { return XCTFail() }
    XCTAssertFalse(table.setFailAck(6, .owed(dsn: 1)))
  }

  func testRemovalProbeStatesAreExactlyOneAtATime() {
    let f = Fixture(capacity: 1)
    var table = f.table
    XCTAssertTrue(table.insert(5))
    guard case .none = table.probe(of: 5) else { return XCTFail() }
    XCTAssertTrue(table.setProbe(5, .owed))
    guard case .owed = table.probe(of: 5) else { return XCTFail() }
    XCTAssertTrue(table.setProbe(5, .awaiting(deadline: 7, interval: 2, attempts: 3, activity: 88)))
    guard case .awaiting(let deadline, let interval, let attempts, let activity) = table.probe(of: 5)
    else { return XCTFail() }
    XCTAssertEqual(deadline, 7)
    XCTAssertEqual(interval, 2)
    XCTAssertEqual(attempts, 3)
    XCTAssertEqual(activity, 88)
    XCTAssertTrue(table.setProbe(5, .closing(activity: 91)))
    guard case .closing(let closingActivity) = table.probe(of: 5) else { return XCTFail() }
    XCTAssertEqual(closingActivity, 91)
    XCTAssertTrue(table.setProbe(5, .none))
    guard case .none = table.probe(of: 5) else { return XCTFail() }
    XCTAssertFalse(table.setProbe(6, .owed))
  }

  func testAddressIdsSurviveProbeWritesAndIterationSeesLiveEntries() {
    let f = Fixture(capacity: 3)
    var table = f.table
    XCTAssertTrue(table.insert(1))
    XCTAssertTrue(table.insert(2))
    XCTAssertNil(table.peerId(of: 1))
    XCTAssertNil(table.localId(of: 1))
    XCTAssertTrue(table.setAddressIds(1, peer: 4, local: 6))
    XCTAssertEqual(table.peerId(of: 1), 4)
    XCTAssertEqual(table.localId(of: 1), 6)
    // Partial association updates leave the other id untouched.
    XCTAssertTrue(table.setAddressIds(1, peer: nil, local: 9))
    XCTAssertEqual(table.peerId(of: 1), 4)
    XCTAssertEqual(table.localId(of: 1), 9)
    // Probe state shares the entry's packed word without touching the ids.
    XCTAssertTrue(table.setProbe(1, .awaiting(deadline: 1, interval: 1, attempts: 2, activity: 1)))
    XCTAssertEqual(table.peerId(of: 1), 4)
    XCTAssertEqual(table.localId(of: 1), 9)
    XCTAssertFalse(table.setAddressIds(3, peer: 1, local: 1))
    // Iteration visits exactly the live entries.
    var seen: [UInt64] = []
    table.forEach { seen.append($0) }
    XCTAssertEqual(seen.count, 2)
    XCTAssertTrue(seen.contains(1))
    XCTAssertTrue(seen.contains(2))
    // Address id zero is a valid wire id distinct from absent.
    XCTAssertTrue(table.setAddressIds(2, peer: 0, local: 0))
    XCTAssertEqual(table.peerId(of: 2), 0)
    XCTAssertEqual(table.localId(of: 2), 0)
  }

  func testAttachingValidatesTheGeometry() {
    let f = Fixture(capacity: 2)
    XCTAssertNotNil(MpSubflowFacts(attaching: f.words))
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    XCTAssertNil(MpSubflowFacts(attaching: short))
  }
}
