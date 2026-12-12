import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The allocation-free per-subflow integrity registry (decision NET-123)
/// over words the test owns.
final class MpIntegrityTableTests: XCTestCase {
  private final class Fixture {
    let words: UnsafeMutableBufferPointer<UInt64>
    let table: MpIntegrityTable
    init(capacity: Int) {
      words = .allocate(capacity: MpIntegrityTable.storageWords(capacity: capacity)!)
      words.initialize(repeating: 0)
      table = MpIntegrityTable(formatting: words, capacity: capacity)!
    }
    deinit { words.deallocate() }
    var ids: [UInt64] {
      var all: [UInt64] = []
      table.forEach { all.append($0) }
      return all
    }
  }

  func testRegistrationsBeyondTheWordsAreRefusedAndRemovalMakesRoom() {
    let f = Fixture(capacity: 2)
    var table = f.table
    XCTAssertTrue(table.insert(7, role: .initial))
    XCTAssertTrue(table.insert(9, role: .joined))
    XCTAssertFalse(table.insert(11, role: .joined))
    XCTAssertEqual(f.ids, [7, 9])
    XCTAssertEqual(table.count, 2)
    XCTAssertTrue(table.remove(7))
    XCTAssertFalse(table.remove(7))
    XCTAssertTrue(table.insert(11, role: .joined))
    XCTAssertEqual(f.ids, [11, 9])
  }

  func testReregistrationRestartsTheMachineWithoutConsumingAnEntry() {
    let f = Fixture(capacity: 1)
    var table = f.table
    XCTAssertTrue(table.insert(7, role: .initial))
    guard var machine = table.machine(of: 7) else { return XCTFail() }
    XCTAssertTrue(machine.dssMandatory)
    _ = machine.acknowledgment(hasDataAck: true, forData: true)
    XCTAssertTrue(table.store(machine, for: 7))
    XCTAssertFalse(table.machine(of: 7)!.dssMandatory)
    XCTAssertTrue(table.insert(7, role: .joined))
    XCTAssertEqual(table.count, 1)
    XCTAssertTrue(table.machine(of: 7)!.dssMandatory)
  }

  func testAClosedMachineKeepsItsDecisionsAcrossTheRoundTrip() {
    let f = Fixture(capacity: 2)
    var table = f.table
    XCTAssertTrue(table.insert(7, role: .joined))
    guard var machine = table.machine(of: 7) else { return XCTFail() }
    XCTAssertEqual(machine.unmappedDataExhausted(), .resetMiddleboxInterference)
    XCTAssertTrue(table.store(machine, for: 7))
    var restored = table.machine(of: 7)!
    XCTAssertFalse(restored.dssMandatory)
    XCTAssertEqual(restored.acknowledgment(hasDataAck: false, forData: true), .none)
    XCTAssertNil(table.machine(of: 8))
    XCTAssertFalse(table.store(machine, for: 8))
  }

  func testAttachingValidatesTheGeometry() {
    let f = Fixture(capacity: 2)
    XCTAssertNotNil(MpIntegrityTable(attaching: f.words))
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    XCTAssertNil(MpIntegrityTable(attaching: short))
  }

  func testHostedPipeRefusesTheSubflowBeyondItsTableAndKeepsServing() {
    var pipe = MpPipe(
      session: MpSession(role: .initiator, localKey: 1, peerKey: 2, entropy: 3))
    for id: UInt64 in 1...UInt64(MpPipeLayout.defaultSubflows) {
      XCTAssertTrue(pipe.addSubflow(id, mss: 1000, first: id == 1))
    }
    let extra = UInt64(MpPipeLayout.defaultSubflows) + 1
    XCTAssertFalse(pipe.addSubflow(extra, mss: 1000))
    XCTAssertFalse(pipe.hasSubflow(extra))
    XCTAssertTrue(pipe.hasSubflow(1))
    // A removal makes room again: the geometry refuses pressure, it does
    // not latch the session into failure.
    pipe.removeSubflow(2)
    XCTAssertTrue(pipe.addSubflow(extra, mss: 1000))
    XCTAssertTrue(pipe.hasSubflow(extra))
  }
}
