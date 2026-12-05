import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCServices
import TarwinObject
import XCTest

/// A real pair and source table underneath the production startup transport.
/// The test host's allocated storage stands in for the kernel's pinned slabs;
/// no second write path or message encoding is involved.
final class StartupChannelFixture {
  let ids = KoidSource()
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var sender: HandleTable
  var receiver: HandleTable
  var pair: ChannelPair
  var notifications = 0

  init() {
    for index in 0..<2 {
      (headers + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    (headers + 2).initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 15)!)
    lengths.initialize(repeating: ChannelSize())
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    sender = HandleTable(storage: senderCells, salt: 31)!
    receiver = HandleTable(storage: receiverCells, salt: 37)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + index, count: 1),
        bytes: .init(start: payload.baseAddress! + index * 256, count: 256),
        grants: .init(start: grants.baseAddress! + index * 64, count: 64))!
    }
    pair = ChannelPair(a: .init(headers), b: .init(headers + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    sender.drain { _ in XCTFail() }
    receiver.drain { _ in XCTFail() }
    for index in 0..<3 {
      XCTAssertEqual((headers + index).pointee.release(), .destroy)
      _ = (headers + index).move()
    }
    headers.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    senderCells.deinitialize()
    senderCells.deallocate()
    receiverCells.deinitialize()
    receiverCells.deallocate()
  }

  func install(rights: UInt64) -> UInt64 {
    guard case .installed(let name) = sender.install(.init(headers + 2), rights: rights) else {
      XCTFail("fixture handle installation failed")
      return 0
    }
    return name
  }

  func transferable(_ name: UInt64) -> Bool {
    switch sender.reader.pinWithinEpoch(name, kind: 0, need: TarwinRights.transfer) {
    case .found(let grant):
      grant.drop { _ in XCTFail("fixture object unexpectedly retired") }
      return true
    default:
      return false
    }
  }
}

extension StartupChannelFixture: StartupChannelWriteOwner {
  func withStartupWrite<R>(
    _ body: (
      inout ChannelPair,
      inout HandleTable,
      (UInt64) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void
    ) -> R
  ) -> R {
    body(
      &pair, &sender,
      { _ in },
      { _ in XCTFail("fixture object unexpectedly retired") },
      { _ in self.notifications += 1 })
  }
}

final class StartupChannelWriteTests: XCTestCase {
  private func identity() -> StartupIdentity {
    StartupIdentity(flags: 1, app: 7, process: 42, job: 9)!
  }

  func testProductionTransportPublishesEncodedStartupMessageAndMovesHandle() {
    let fixture = StartupChannelFixture()
    let source = fixture.install(rights: TarwinRights.transfer | TarwinRights.write)
    var transport = StartupChannelWrite(owner: fixture, end: .b)
    var scratch = [UInt8](repeating: 0, count: 128)
    let outcome = scratch.withUnsafeMutableBytes { bytes in
      [UInt32(13)].withUnsafeBufferPointer { tags in
        [source].withUnsafeBufferPointer { handles in
          StartupWritePlan.write(
            identity: identity(), tags: tags, handles: handles,
            scratch: bytes, authority: fixture.transferable, transport: &transport)
        }
      }
    }
    guard case .written(let byteCount) = outcome else { return XCTFail("startup write refused") }
    XCTAssertEqual(fixture.sender.count, 0)
    XCTAssertEqual(fixture.pair.peek(at: .a)?.bytes, byteCount)
    XCTAssertEqual(fixture.pair.peek(at: .a)?.handles, 1)

    var receivedBytes = [UInt8](repeating: 0xcc, count: 128)
    var receivedNames = [UInt64](repeating: 0, count: 2)
    var size = ChannelSize()
    let status = receivedBytes.withUnsafeMutableBytes { bytes in
      receivedNames.withUnsafeMutableBufferPointer { names in
        fixture.pair.receive(
          at: .a, into: bytes, names: names, table: &fixture.receiver, size: &size,
          notify: { _ in })
      }
    }
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(size.bytes, byteCount)
    XCTAssertEqual(size.handles, 1)
    switch fixture.receiver.reader.pinWithinEpoch(
      receivedNames[0], kind: TarwinKind.port, need: TarwinRights.write)
    {
    case .found(let grant):
      XCTAssertEqual(grant.header, UnsafePointer(fixture.headers + 2))
      grant.drop { _ in XCTFail("fixture object unexpectedly retired") }
    default:
      XCTFail("moved startup handle did not arrive as the same object")
    }
    XCTAssertNil(fixture.pair.peek(at: .a))
  }

  func testAuthorityRefusalWithdrawsWithoutMovingOrPublishing() {
    let fixture = StartupChannelFixture()
    let denied = fixture.install(rights: TarwinRights.write)
    var transport = StartupChannelWrite(owner: fixture, end: .b)
    var scratch = [UInt8](repeating: 0, count: 128)
    let outcome = scratch.withUnsafeMutableBytes { bytes in
      [UInt32(13)].withUnsafeBufferPointer { tags in
        [denied].withUnsafeBufferPointer { handles in
          StartupWritePlan.write(
            identity: identity(), tags: tags, handles: handles,
            scratch: bytes, authority: fixture.transferable, transport: &transport)
        }
      }
    }
    XCTAssertEqual(outcome, .untransferable(0))
    XCTAssertEqual(fixture.sender.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .a))
  }

  func testFullExclusiveQueueReservesNothingAndMovesNothing() {
    let fixture = StartupChannelFixture()
    var transport = StartupChannelWrite(owner: fixture, end: .b)
    let emptyBytes = UnsafeRawBufferPointer(start: nil, count: 0)
    let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.pair.send(
        from: .b, emptyBytes, names: emptyNames, table: &fixture.sender,
        invalidate: { _ in }, retire: { _ in XCTFail() }, notify: { _ in }),
      .ok)
    let source = fixture.install(rights: TarwinRights.transfer)
    XCTAssertNil([UInt64(1)].withUnsafeBufferPointer {
      transport.reserve(byteCount: 1, handles: $0)
    })
    XCTAssertEqual(fixture.sender.count, 1)
    XCTAssertTrue(fixture.transferable(source))
  }
}
