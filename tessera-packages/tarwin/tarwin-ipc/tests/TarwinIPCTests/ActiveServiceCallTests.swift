import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

private final class ActiveFixture {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  let areaBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  let areaNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let areaSizes = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  var sender: HandleTable
  var receiver: HandleTable
  var pair: ChannelPair

  init() {
    let ids = KoidSource()
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    (heads + 2).initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
    lengths.initialize(repeating: ChannelSize())
    areaNames.initialize(repeating: 0)
    areaSizes.initialize(repeating: ChannelSize())
    sender = HandleTable(storage: senderCells, salt: 21)!
    receiver = HandleTable(storage: receiverCells, salt: 22)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + index, count: 1),
        bytes: .init(start: payload.baseAddress! + index * 256, count: 256),
        grants: .init(start: grants.baseAddress! + index * 64, count: 64))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    sender.drain { _ in XCTFail() }
    receiver.drain { _ in XCTFail() }
    for index in 0..<3 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
    heads.deinitialize(count: 3)
    heads.deallocate()
    senderCells.deinitialize()
    senderCells.deallocate()
    receiverCells.deinitialize()
    receiverCells.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    areaBytes.deallocate()
    areaNames.deinitialize()
    areaNames.deallocate()
    areaSizes.deinitialize()
    areaSizes.deallocate()
  }

  var service: ServiceEnd { ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)! }

  func area(_ index: Int, _ table: borrowing HandleTable) -> ServiceArea {
    ServiceArea(
      bytes: .init(rebasing: areaBytes[index * 128..<(index + 1) * 128]),
      names: .init(rebasing: areaNames[index * 4..<(index + 1) * 4]),
      size: areaSizes.baseAddress! + index, table: table)
  }
  var serverArea: ServiceArea { area(1, receiver) }
  var clientArea: ServiceArea { area(0, sender) }
}

private func emptyMessage() -> ServiceMessage {
  ServiceMessage(
    bytes: UnsafeRawBufferPointer(start: nil, count: 0),
    names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
}

private func harness() -> DirectSwitchHarness {
  var cpu = DirectSwitchHarness(now: 0, identity: 1)
  _ = cpu.create(id: 1, qos: 5)
  _ = cpu.create(id: 2, qos: 1)
  _ = cpu.wake(1, now: 0)
  _ = cpu.select(now: 0)
  return cpu
}

private func makeCall(
  fixture: ActiveFixture, cpu: inout DirectSwitchHarness, transaction: UInt64, deadline: UInt64 = .max
) -> DirectServiceCall<DirectSwitchHarness>? {
  XCTAssertEqual(cpu.select(now: 0), 1)
  guard let waiting = fixture.pair.waitForRequest(
    service: fixture.service, into: fixture.serverArea, cpu: &cpu, now: 0)
  else { return nil }
  _ = cpu.wake(2, now: 0)
  XCTAssertEqual(cpu.select(now: 0), 2)
  return fixture.pair.directCall(
    service: fixture.service, from: .a, waiting: waiting,
    transaction: transaction, deadline: deadline, now: 1, cpu: &cpu,
    message: emptyMessage(), replyTo: fixture.clientArea,
    sender: &fixture.sender, receiver: &fixture.receiver,
    invalidate: { _ in XCTFail() })
}

private func install(
  _ call: consuming DirectServiceCall<DirectSwitchHarness>?,
  into active: inout ActiveServiceCalls<DirectSwitchHarness>, service: ServiceEnd,
  transaction: UInt64, file: StaticString = #filePath, line: UInt = #line
) {
  let result = active.reserve(service: service, transaction: transaction)
  switch consume result {
  case .reserved(let reservation):
    guard let created = call else {
      active.abandon(reservation)
      XCTFail("direct call was not created", file: file, line: line)
      return
    }
    active.install(created, reservation: reservation)
  default:
    XCTFail("reservation failed", file: file, line: line)
  }
}

final class ActiveServiceCallTests: XCTestCase {
  private func slots(capacity: Int) -> UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>> {
    let storage = UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>>.allocate(
      capacity: capacity)
    for index in storage.indices { (storage.baseAddress! + index).initialize(to: .init()) }
    return storage
  }

  private func destroy(
    _ storage: UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>>
  ) {
    storage.deinitialize()
    storage.deallocate()
  }

  func testReplyConsumesExactlyOnceAndRestoresCaller() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 21)
    install(call, into: &active, service: fixture.service, transaction: 21)
    call = nil
    XCTAssertEqual(active.count, 1)
    XCTAssertTrue(active.contains(service: fixture.service, transaction: 21))
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 21, channel: fixture.pair, now: 2, cpu: &cpu,
        message: emptyMessage(), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 21, channel: fixture.pair, now: 3, cpu: &cpu,
        message: emptyMessage(), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .notFound)
  }

  func testDeadlineWinsAndLateReplyIsDiscarded() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 22, deadline: 5)
    install(call, into: &active, service: fixture.service, transaction: 22)
    call = nil
    XCTAssertEqual(active.expireNext(now: 5, cpu: &cpu), .cancelled(transaction: 22))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 22, channel: fixture.pair, now: 5, cpu: &cpu,
        message: emptyMessage(), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .notFound)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
  }

  func testPeerCloseAndServerExitCancelExactlyOnce() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 2)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var first = makeCall(fixture: fixture, cpu: &cpu, transaction: 23)
    install(first, into: &active, service: fixture.service, transaction: 23)
    first = nil
    XCTAssertEqual(
      active.cancelNextOnPeerClose(endpoint: fixture.service.endpoint, now: 3, cpu: &cpu),
      .cancelled(transaction: 23))
    XCTAssertEqual(active.cancelNextOnPeerClose(endpoint: fixture.service.endpoint, now: 3, cpu: &cpu), .none)

    var second = makeCall(fixture: fixture, cpu: &cpu, transaction: 24)
    install(second, into: &active, service: fixture.service, transaction: 24)
    second = nil
    XCTAssertEqual(active.cancelNextForServer(1, now: 4, cpu: &cpu), .cancelled(transaction: 24))
    XCTAssertEqual(active.cancelNextForServer(1, now: 4, cpu: &cpu), .none)
    XCTAssertEqual(active.count, 0)
  }

  func testMalformedReplyStaysOwnedUntilCorrected() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 25)
    install(call, into: &active, service: fixture.service, transaction: 25)
    call = nil
    [UInt8](repeating: 9, count: 129).withUnsafeBytes { bytes in
      XCTAssertEqual(
        active.reply(
          service: fixture.service, transaction: 25, channel: fixture.pair, now: 2, cpu: &cpu,
          message: ServiceMessage(
            bytes: bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0)),
          sender: &fixture.receiver, receiver: &fixture.sender,
          invalidate: { _ in XCTFail() }), .rejected)
    }
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 25, channel: fixture.pair, now: 3, cpu: &cpu,
        message: emptyMessage(), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
  }

  func testReservationRulesAndInvisibility() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    switch active.reserve(service: fixture.service, transaction: 26) {
    case .reserved(let reservation):
      XCTAssertEqual(active.count, 1)
      if case .duplicate = active.reserve(service: fixture.service, transaction: 26) {} else {
        XCTFail("a live reservation did not reject a duplicate transaction")
      }
      XCTAssertEqual(
        active.reply(
          service: fixture.service, transaction: 26, channel: fixture.pair, now: 1, cpu: &cpu,
          message: emptyMessage(), sender: &fixture.receiver, receiver: &fixture.sender,
          invalidate: { _ in XCTFail() }), .notFound)
      active.abandon(reservation)
    default: XCTFail("reservation failed")
    }
    XCTAssertEqual(active.count, 0)
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 26)
    install(call, into: &active, service: fixture.service, transaction: 26)
    call = nil
    if case .noSpace = active.reserve(service: fixture.service, transaction: 27) {} else {
      XCTFail("occupied table admitted another reservation")
    }
    XCTAssertEqual(active.cancelNextOnPeerClose(endpoint: fixture.service.endpoint, now: 2, cpu: &cpu), .cancelled(transaction: 26))
  }
}
