import TarwinIPCChannels
import TarwinObject
import XCTest

private final class ResponseHandleFixture {
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  var sender: HandleTable
  var receiver: HandleTable
  var invalidated: [UInt64] = []

  init() {
    let ids = KoidSource()
    for index in 0..<2 {
      headers.advanced(by: index).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1, kind: TarwinKind.event,
          maximumRights: TarwinRights.defaultCreated)!)
    }
    sender = HandleTable(storage: senderCells, salt: 31)!
    receiver = HandleTable(storage: receiverCells, salt: 32)!
  }

  deinit {
    sender.drain { _ in XCTFail("fixture reference still live") }
    receiver.drain { _ in XCTFail("fixture reference still live") }
    for index in 0..<2 {
      XCTAssertEqual(headers.advanced(by: index).pointee.release(), .destroy)
    }
    headers.deinitialize(count: 2)
    headers.deallocate()
    senderCells.deinitialize()
    senderCells.deallocate()
    receiverCells.deinitialize()
    receiverCells.deallocate()
  }

  func install(_ object: Int = 0, rights: UInt64 = TarwinRights.transfer) -> UInt64 {
    guard case .installed(let name) = sender.install(
      UnsafePointer(headers.advanced(by: object)), rights: rights)
    else { XCTFail("install failed"); return 0 }
    return name
  }

  func liveInSender(_ name: UInt64) -> Bool {
    if case .found(let grant) = sender.reader.pinWithinEpoch(name, kind: 0, need: 0) {
      grant.drop { _ in XCTFail() }
      return true
    }
    return false
  }

  func liveInReceiver(_ name: UInt64) -> Bool {
    if case .found(let grant) = receiver.reader.pinWithinEpoch(name, kind: 0, need: 0) {
      grant.drop { _ in XCTFail() }
      return true
    }
    return false
  }

  func move(
    _ names: [UInt64], install: Bool, output: inout [UInt64]
  ) -> ChannelResponseHandleMove {
    names.withUnsafeBufferPointer { names in
      output.withUnsafeMutableBufferPointer { output in
        moveChannelResponseHandles(
          names: names, install: install, sender: &sender, receiver: &receiver,
          output: output, invalidate: { self.invalidated.append($0) },
          retire: { _ in XCTFail("fixture reference still live") })
      }
    }
  }
}

final class ChannelResponseHandleTests: XCTestCase {
  func testSuccessfulResponseMoveInstallsNamesInOrderAndConsumesSender() {
    let fixture = ResponseHandleFixture()
    let first = fixture.install()
    let second = fixture.install(1)
    var output = [UInt64](repeating: 0, count: 2)
    XCTAssertEqual(fixture.move([first, second], install: true, output: &output), .installed(2))
    XCTAssertEqual(fixture.invalidated, [first, second])
    XCTAssertFalse(fixture.liveInSender(first))
    XCTAssertFalse(fixture.liveInSender(second))
    XCTAssertTrue(output.allSatisfy { fixture.liveInReceiver($0) })
    XCTAssertEqual(fixture.receiver.count, 2)
  }

  func testSmallOutputDiscardsEveryValidatedHandleExactlyOnce() {
    let fixture = ResponseHandleFixture()
    let first = fixture.install()
    let second = fixture.install(1)
    var output = [UInt64](repeating: 0, count: 1)
    XCTAssertEqual(fixture.move([first, second], install: true, output: &output), .discarded(2))
    XCTAssertEqual(fixture.invalidated, [first, second])
    XCTAssertEqual(output, [0])
    XCTAssertEqual(fixture.receiver.count, 0)
    XCTAssertFalse(fixture.liveInSender(first))
    XCTAssertFalse(fixture.liveInSender(second))
  }

  func testFullReceiverAndErrorReplyAlsoDiscardAfterValidation() {
    let fixture = ResponseHandleFixture()
    // Fill both receiver slots with unrelated objects, then prove a response
    // whose completion is an error does not install even when space exists.
    let fillerA = fixture.install()
    let fillerB = fixture.install(1)
    var ignored = [UInt64](repeating: 0, count: 2)
    XCTAssertEqual(fixture.move([fillerA, fillerB], install: true, output: &ignored), .installed(2))
    let full = fixture.install()
    XCTAssertEqual(fixture.move([full], install: true, output: &ignored), .discarded(1))
    XCTAssertEqual(fixture.receiver.count, 2)

    let errorResponse = fixture.install()
    var output = [UInt64](repeating: 0, count: 1)
    XCTAssertEqual(fixture.move([errorResponse], install: false, output: &output), .discarded(1))
    XCTAssertEqual(output, [0])
    XCTAssertEqual(fixture.receiver.count, 2)
  }

  func testInvalidOrUntransferableListMovesNothing() {
    let fixture = ResponseHandleFixture()
    let missing: UInt64 = 0xffff_ffff
    var output = [UInt64](repeating: 0, count: 1)
    XCTAssertEqual(fixture.move([missing], install: true, output: &output), .invalidHandle)

    let noTransfer = fixture.install(rights: 0)
    XCTAssertEqual(fixture.move([noTransfer], install: true, output: &output), .accessDenied)
    XCTAssertTrue(fixture.liveInSender(noTransfer))

    let duplicate = fixture.install()
    XCTAssertEqual(fixture.move([duplicate, duplicate], install: true, output: &output), .invalidHandle)
    XCTAssertTrue(fixture.liveInSender(duplicate))
    XCTAssertEqual(fixture.invalidated, [])
    XCTAssertEqual(fixture.receiver.count, 0)
  }
}
