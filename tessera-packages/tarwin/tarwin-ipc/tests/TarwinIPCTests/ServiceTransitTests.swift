import TarwinIPCChannels
import TarwinObject
import XCTest

/// Handles in transit in a thread's message area (Tarwin §16.4 rule 3,
/// IP-080): the thread the area belongs to takes all of them or none, and
/// handles nobody takes are closed.
private final class TransitFixture {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
  let transit = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 4)
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  var sender: HandleTable
  var receiver: HandleTable
  var sent: [UInt64] = []

  init() {
    let ids = KoidSource()
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    names.initialize(repeating: 0)
    sender = HandleTable(storage: senderCells, salt: 3)!
    receiver = HandleTable(storage: receiverCells, salt: 4)!
    for index in 0..<2 {
      guard case .installed(let name) = sender.install(.init(heads + index), rights: 15) else {
        XCTFail("the sender's table was full")
        continue
      }
      sent.append(name)
    }
  }

  deinit {
    sender.drain { _ in XCTFail("the test still holds a reference") }
    receiver.drain { _ in XCTFail("the test still holds a reference") }
    // Every reference but the test's own was given back.
    for index in 0..<2 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
    heads.deinitialize(count: 2)
    heads.deallocate()
    senderCells.deinitialize()
    senderCells.deallocate()
    receiverCells.deinitialize()
    receiverCells.deallocate()
    transit.deallocate()
    names.deinitialize()
    names.deallocate()
  }

  /// Move both of the sender's handles into the transit storage.
  func send() {
    var index = 0
    let transit = self.transit
    let moved = sent.withUnsafeBufferPointer {
      sender.moveForChannel($0) { (grant: consuming ObjectGrant) in
        (transit.baseAddress! + index).initialize(to: grant)
        index += 1
      }
    }
    guard case .allowed = moved else { return XCTFail("the handles were not moved") }
    XCTAssertEqual(index, 2)
  }

  func koid(_ name: UInt64, in table: borrowing HandleTable) -> UInt64? {
    guard case .found(let grant) = table.reader.pinWithinEpoch(name, kind: 0, need: 0) else {
      return nil
    }
    let koid = grant.header.pointee.koid
    grant.drop { _ in XCTFail("a named object was destroyed") }
    return koid
  }
}

final class ServiceTransitTests: XCTestCase {
  func testInstallingGivesTheReceiverEveryHandleInOrder() {
    let fixture = TransitFixture()
    fixture.send()
    XCTAssertNil(fixture.koid(fixture.sent[0], in: fixture.sender))
    XCTAssertTrue(ServiceTransit.install(fixture.transit, count: 2, into: &fixture.receiver, names: fixture.names))
    XCTAssertEqual(fixture.koid(fixture.names[0], in: fixture.receiver), fixture.heads.pointee.koid)
    XCTAssertEqual(fixture.koid(fixture.names[1], in: fixture.receiver), (fixture.heads + 1).pointee.koid)
  }

  func testATableWithoutRoomForAllTakesNoneAndTheHandlesStayInTransit() {
    let fixture = TransitFixture()
    // Leave room for one handle only.
    var filler: [UInt64] = []
    while fixture.receiver.freeCount > 1 {
      guard case .installed(let name) = fixture.receiver.install(.init(fixture.heads), rights: 15) else {
        return XCTFail("the receiver's table was full")
      }
      filler.append(name)
    }
    fixture.send()
    let free = fixture.receiver.freeCount
    XCTAssertFalse(ServiceTransit.install(fixture.transit, count: 2, into: &fixture.receiver, names: fixture.names))
    XCTAssertEqual(fixture.receiver.freeCount, free)
    // Once there is room the same handles are installed.
    XCTAssertTrue(fixture.receiver.close(filler[0]) { _ in XCTFail("a named object was destroyed") })
    XCTAssertTrue(ServiceTransit.install(fixture.transit, count: 2, into: &fixture.receiver, names: fixture.names))
    XCTAssertEqual(fixture.koid(fixture.names[0], in: fixture.receiver), fixture.heads.pointee.koid)
    XCTAssertEqual(fixture.koid(fixture.names[1], in: fixture.receiver), (fixture.heads + 1).pointee.koid)
  }

  func testDroppingClosesTheHandlesNobodyTook() {
    let fixture = TransitFixture()
    fixture.send()
    // The test's own references keep the objects: nothing is destroyed, and
    // the fixture finds its reference the last one when it ends.
    ServiceTransit.drop(fixture.transit, count: 2) { _ in XCTFail("an object was destroyed") }
    XCTAssertNil(fixture.koid(fixture.sent[0], in: fixture.sender))
    XCTAssertNil(fixture.koid(fixture.sent[1], in: fixture.sender))
  }
}
