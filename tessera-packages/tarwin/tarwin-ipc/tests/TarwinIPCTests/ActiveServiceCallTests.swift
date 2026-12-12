import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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
    message: wireRequestMessage(transaction), replyTo: fixture.clientArea,
    sender: &fixture.sender, receiver: &fixture.receiver,
    invalidate: { _ in XCTFail() })
}

/// Build a harness with independent server/caller pairs. Each direct donation
/// leaves its caller asleep, exactly as a synchronous IPC caller is blocked
/// while the server consumes its scheduling context; that lets one test CPU
/// hold many outstanding donations without merging their scheduler ownership.
private func multiHarness(pairs: Int) -> DirectSwitchHarness {
  var cpu = DirectSwitchHarness(now: 0, identity: 1)
  for index in 0..<pairs {
    XCTAssertTrue(cpu.create(id: UInt64(1_000 + index), qos: 8))
    XCTAssertTrue(cpu.create(id: UInt64(5_000 + index), qos: 1))
  }
  return cpu
}

private func makeParkedCall(
  fixture: ActiveFixture, cpu: inout DirectSwitchHarness,
  server: UInt64, caller: UInt64, transaction: UInt64, deadline: UInt64
) -> DirectServiceCall<DirectSwitchHarness>? {
  guard cpu.wake(server, now: 0), cpu.select(now: 0) == server,
    let waiting = fixture.pair.waitForRequest(
      service: fixture.service, into: fixture.serverArea, cpu: &cpu, now: 0),
    cpu.wake(caller, now: 0), cpu.select(now: 0) == caller
  else { return nil }
  let call = fixture.pair.directCall(
    service: fixture.service, from: .a, waiting: waiting,
    transaction: transaction, deadline: deadline, now: 1, cpu: &cpu,
    message: wireRequestMessage(transaction), replyTo: fixture.clientArea,
    sender: &fixture.sender, receiver: &fixture.receiver,
    invalidate: { _ in XCTFail() })
  guard call != nil, cpu.sleepRunning(now: 1) else { return nil }
  return call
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

private func discardReservation(_ reservation: consuming ActiveServiceCallReservation) {}

private func activeNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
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
        service: fixture.service, transaction: 21, channel: &fixture.pair, now: 2, cpu: &cpu,
        message: wireReplyMessage(21), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 21, channel: &fixture.pair, now: 3, cpu: &cpu,
        message: wireReplyMessage(21), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .notFound)
  }

  func testLargeReplyUsesChannelPathAndRestoresCaller() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 41)
    install(call, into: &active, service: fixture.service, transaction: 41)
    call = nil

    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 41, channel: &fixture.pair, now: 2, cpu: &cpu,
        message: wireReplyMessage(41, byteCount: 129, fill: 0x5a),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)

    var size = ChannelSize()
    var output = [UInt8](repeating: 0, count: 129)
    output.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(
        fixture.pair.receive(
          at: .a, into: bytes, names: UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0),
          table: &fixture.sender, size: &size, notify: { _ in }), .ok)
    }
    XCTAssertEqual(size.bytes, 129)
    XCTAssertEqual(output[24], 0x5a)
    XCTAssertEqual(output[128], 0x5a)
  }

  func testLargeReplyWaitsForChannelSpaceWithoutConsumingDonation() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 42)
    install(call, into: &active, service: fixture.service, transaction: 42)
    call = nil

    [UInt8](repeating: 1, count: 1).withUnsafeBytes { bytes in
      XCTAssertEqual(
        fixture.pair.send(
          from: .b, bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0),
          table: &fixture.receiver, invalidate: { _ in XCTFail() }, retire: { _ in },
          notify: { _ in }), .ok)
    }
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 42, channel: &fixture.pair, now: 2, cpu: &cpu,
        message: wireReplyMessage(42, byteCount: 129, fill: 0x5a),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .wouldBlock)
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(cpu.running, 1)

    var size = ChannelSize()
    var output = [UInt8](repeating: 0, count: 129)
    output.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(
        fixture.pair.receive(
          at: .a, into: bytes, names: UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0),
          table: &fixture.sender, size: &size, notify: { _ in }), .ok)
    }
    XCTAssertEqual(size.bytes, 1)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 42, channel: &fixture.pair, now: 3, cpu: &cpu,
        message: wireReplyMessage(42, byteCount: 129, fill: 0x5a),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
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
        service: fixture.service, transaction: 22, channel: &fixture.pair, now: 5, cpu: &cpu,
        message: wireReplyMessage(22), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .notFound)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
  }

  func testExactCallerExpiryDoesNotSubstituteAnEarlierUnrelatedDeadline() {
    let fixture = ActiveFixture()
    var cpu = multiHarness(pairs: 2)
    let storage = slots(capacity: 2)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!

    var first = makeParkedCall(
      fixture: fixture, cpu: &cpu, server: 1_000, caller: 5_000,
      transaction: 61, deadline: 30)
    install(first, into: &active, service: fixture.service, transaction: 61)
    first = nil
    var second = makeParkedCall(
      fixture: fixture, cpu: &cpu, server: 1_001, caller: 5_001,
      transaction: 62, deadline: 10)
    install(second, into: &active, service: fixture.service, transaction: 62)
    second = nil
    XCTAssertEqual(active.nextDeadline, 10)

    XCTAssertEqual(
      active.expireForCaller(5_000, now: 29, cpu: &cpu, end: .deadline), .none)
    XCTAssertEqual(active.count, 2)
    XCTAssertEqual(cpu.terminalEvents, [])
    XCTAssertEqual(
      active.expireForCaller(5_000, now: 30, cpu: &cpu, end: .deadline),
      .cancelled(transaction: 61))
    XCTAssertEqual(active.count, 1)
    XCTAssertTrue(active.contains(service: fixture.service, transaction: 62))
    XCTAssertEqual(
      cpu.terminalEvents, [DirectSwitchHarness.TerminalEvent(thread: 5_000, end: .deadline)])

    XCTAssertEqual(
      active.expireForCaller(5_001, now: 30, cpu: &cpu, end: .deadline),
      .cancelled(transaction: 62))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(
      cpu.terminalEvents,
      [
        DirectSwitchHarness.TerminalEvent(thread: 5_000, end: .deadline),
        DirectSwitchHarness.TerminalEvent(thread: 5_001, end: .deadline),
      ])
  }

  func testExactCallerCancellationDoesNotWaitForTheDeadline() {
    let fixture = ActiveFixture()
    var cpu = multiHarness(pairs: 1)
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeParkedCall(
      fixture: fixture, cpu: &cpu, server: 1_000, caller: 5_000,
      transaction: 63, deadline: .max)
    install(call, into: &active, service: fixture.service, transaction: 63)
    call = nil

    XCTAssertEqual(
      active.cancelForCaller(5_000, now: 3, cpu: &cpu, end: .cancelled),
      .cancelled(transaction: 63))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(
      cpu.terminalEvents, [DirectSwitchHarness.TerminalEvent(thread: 5_000, end: .cancelled)])
    XCTAssertEqual(
      active.cancelForCaller(5_000, now: 4, cpu: &cpu, end: .cancelled), .none)
    XCTAssertEqual(cpu.terminalEvents.count, 1)
  }

  func testLateReplyDoesNotStealDeadlineVictim() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 32, deadline: 5)
    install(call, into: &active, service: fixture.service, transaction: 32)
    call = nil

    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 32, channel: &fixture.pair, now: 5, cpu: &cpu,
        message: wireReplyMessage(32), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .rejected)
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
    XCTAssertEqual(active.expireNext(now: 5, cpu: &cpu), .cancelled(transaction: 32))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 32, channel: &fixture.pair, now: 5, cpu: &cpu,
        message: wireReplyMessage(32), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .notFound)
  }

  func testLateReplyDoesNotStealPeerCloseVictim() {
    let fixture = ActiveFixture()
    var cpu = harness()
    let storage = slots(capacity: 1)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var call = makeCall(fixture: fixture, cpu: &cpu, transaction: 33)
    install(call, into: &active, service: fixture.service, transaction: 33)
    call = nil

    fixture.pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 33, channel: &fixture.pair, now: 2, cpu: &cpu,
        message: wireReplyMessage(33), sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .rejected)
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
    XCTAssertEqual(
      active.cancelNextOnPeerClose(endpoint: fixture.service.endpoint, now: 2, cpu: &cpu),
      .cancelled(transaction: 33))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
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
          service: fixture.service, transaction: 25, channel: &fixture.pair, now: 2, cpu: &cpu,
          message: ServiceMessage(
            bytes: bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0)),
          sender: &fixture.receiver, receiver: &fixture.sender,
          invalidate: { _ in XCTFail() }), .rejected)
    }
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 25, channel: &fixture.pair, now: 3, cpu: &cpu,
        message: wireReplyMessage(25), sender: &fixture.receiver, receiver: &fixture.sender,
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
          service: fixture.service, transaction: 26, channel: &fixture.pair, now: 1, cpu: &cpu,
          message: wireReplyMessage(26), sender: &fixture.receiver, receiver: &fixture.sender,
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

  /// Reservation duplicate lookup is on the synchronous-call submission path.
  /// Its cost must stay constant as unrelated transactions occupy the bounded
  /// table; embedded hash chains, not a scan of the slab, supply that shape.
  func testReservationLookupCostDoesNotGrowWithUnrelatedCalls() {
    let fixture = ActiveFixture()
    let capacity = 256
    let storage = slots(capacity: capacity)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var stageTimes: [UInt64] = []
    let stages = 8
    let decoysPerStage = capacity / (stages + 1)
    let iterations = 1000
    var transaction: UInt64 = 1
    var failures = 0
    for _ in 0..<stages {
      for _ in 0..<decoysPerStage {
        transaction &+= 1
        switch active.reserve(service: fixture.service, transaction: transaction) {
        case .reserved(let reservation): discardReservation(reservation)
        default: failures &+= 1
        }
      }
      let duplicate = transaction
      let start = activeNanoseconds()
      for _ in 0..<iterations {
        if case .duplicate = active.reserve(service: fixture.service, transaction: duplicate) {
        } else { failures &+= 1 }
      }
      stageTimes.append(activeNanoseconds() - start)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(stageTimes.count, stages)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    print("active-service duplicate lookup batch times: \(stageTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "lookup cost grew from \(first) to \(last) ns as unrelated reservations occupied the table")
  }

  /// Deadline order is a heap-order contract, not insertion order. Cancel
  /// victims in an arbitrary server order as well, so removal is exercised at
  /// interior heap positions before the remaining calls expire earliest first.
  func testDeadlineHeapExpiresEarliestAfterArbitraryCancellation() {
    let fixture = ActiveFixture()
    let capacity = 48
    var cpu = multiHarness(pairs: capacity)
    let storage = slots(capacity: capacity)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var deadlineByTransaction: [UInt64: UInt64] = [:]
    var serverByTransaction: [UInt64: UInt64] = [:]
    for index in 0..<capacity {
      let transaction = UInt64(1000 + index)
      let server = UInt64(1_000 + index)
      let caller = UInt64(5_000 + index)
      // 37 is coprime with 48, so this is a permutation with no tie order.
      let deadline = UInt64(100 + (index * 37) % capacity)
      var call = makeParkedCall(
        fixture: fixture, cpu: &cpu, server: server, caller: caller,
        transaction: transaction, deadline: deadline)
      install(call, into: &active, service: fixture.service, transaction: transaction)
      call = nil
      deadlineByTransaction[transaction] = deadline
      serverByTransaction[transaction] = server
    }
    XCTAssertEqual(active.count, capacity)
    XCTAssertEqual(active.nextDeadline, 100)

    for index in stride(from: 0, to: capacity, by: 3) {
      let expectedTransaction = UInt64(1000 + index)
      let server = UInt64(1_000 + index)
      guard case .cancelled(transaction: let transaction) = active.cancelNextForServer(
        server, now: 2, cpu: &cpu)
      else {
        XCTFail("server cancellation missed transaction \(expectedTransaction)")
        return
      }
      XCTAssertEqual(transaction, expectedTransaction)
      deadlineByTransaction[transaction] = nil
      serverByTransaction[transaction] = nil
      XCTAssertEqual(active.nextDeadline, deadlineByTransaction.values.min())
    }

    for deadline in deadlineByTransaction.values.sorted() {
      XCTAssertEqual(active.nextDeadline, deadline)
      guard case .cancelled(transaction: let transaction) = active.expireNext(
        now: deadline, cpu: &cpu)
      else {
        XCTFail("expiry missed deadline \(deadline)")
        return
      }
      XCTAssertEqual(deadlineByTransaction[transaction], deadline)
      deadlineByTransaction[transaction] = nil
      serverByTransaction[transaction] = nil
    }
    XCTAssertEqual(active.count, 0)
    XCTAssertNil(active.nextDeadline)
  }

  /// Reservations are not heap elements, but low-numbered reservation slots
  /// still hold heap array metadata once later calls install. Abandoning them
  /// must preserve that metadata; otherwise the first heap positions would be
  /// corrupted by exactly the dual-use layout that keeps the table fixed.
  func testDeadlineHeapMetadataSurvivesReservationSlotReuse() {
    let fixture = ActiveFixture()
    var cpu = multiHarness(pairs: 2)
    let storage = slots(capacity: 4)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    guard case .reserved(let firstReservation) = active.reserve(
      service: fixture.service, transaction: 90),
      case .reserved(let secondReservation) = active.reserve(
        service: fixture.service, transaction: 91)
    else {
      XCTFail("two empty slots did not accept reservations")
      return
    }
    for index in 0..<2 {
      let transaction = UInt64(100 + index)
      let deadline = UInt64(index == 0 ? 30 : 20)
      var call = makeParkedCall(
        fixture: fixture, cpu: &cpu,
        server: UInt64(1_000 + index), caller: UInt64(5_000 + index),
        transaction: transaction, deadline: deadline)
      install(call, into: &active, service: fixture.service, transaction: transaction)
      call = nil
    }
    active.abandon(firstReservation)
    active.abandon(secondReservation)
    XCTAssertEqual(active.count, 2)
    XCTAssertEqual(active.nextDeadline, 20)
    guard case .cancelled(transaction: 101) = active.expireNext(now: 20, cpu: &cpu) else {
      XCTFail("the earliest call was not at the heap root after reservation removal")
      return
    }
    XCTAssertEqual(active.nextDeadline, 30)
    guard case .cancelled(transaction: 100) = active.expireNext(now: 30, cpu: &cpu) else {
      XCTFail("the remaining call was not preserved after reservation removal")
      return
    }
    XCTAssertEqual(active.count, 0)
    XCTAssertNil(active.nextDeadline)
  }

  /// The timer-wheel query must not scan the fixed slab. Measure repeated
  /// not-yet-due expiry checks as increasingly many live calls occupy the
  /// table; the embedded heap root answers without visiting those calls.
  func testUndueDeadlineCheckCostDoesNotGrowWithLiveCalls() {
    let fixture = ActiveFixture()
    let capacity = 256
    let perStage = 64
    let iterations = 500
    var cpu = multiHarness(pairs: capacity)
    let storage = slots(capacity: capacity)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    var stageTimes: [UInt64] = []
    var failures = 0
    var transaction: UInt64 = 5000
    for stage in 0..<(capacity / perStage) {
      for index in 0..<perStage {
        transaction &+= 1
        let pairIndex = stage * perStage + index
        var call = makeParkedCall(
          fixture: fixture, cpu: &cpu,
          server: UInt64(1_000 + pairIndex), caller: UInt64(5_000 + pairIndex),
          transaction: transaction, deadline: 10_000)
        install(call, into: &active, service: fixture.service, transaction: transaction)
        call = nil
      }
      var best = UInt64.max
      for _ in 0..<3 {
        let start = activeNanoseconds()
        for _ in 0..<iterations {
          if active.expireNext(now: 1, cpu: &cpu) != .none { failures &+= 1 }
        }
        best = min(best, activeNanoseconds() - start)
      }
      stageTimes.append(best)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(stageTimes.count, capacity / perStage)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    print("active-service undue deadline batch times: \(stageTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "undue deadline check cost grew from \(first) to \(last) ns as live calls occupied the table")
    while active.expireNext(now: 10_000, cpu: &cpu) != .none {}
    XCTAssertEqual(active.count, 0)
  }

  func testTransactionChainsUnlinkAndReuseSlotsExactly() {
    let fixture = ActiveFixture()
    let storage = slots(capacity: 8)
    defer { destroy(storage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: storage)!
    guard case .reserved(let first) = active.reserve(service: fixture.service, transaction: 41),
      case .reserved(let middle) = active.reserve(service: fixture.service, transaction: 42),
      case .reserved(let third) = active.reserve(service: fixture.service, transaction: 43),
      case .reserved(let fourth) = active.reserve(service: fixture.service, transaction: 44)
    else {
      XCTFail("four empty slots did not accept reservations")
      return
    }
    active.abandon(middle)
    XCTAssertEqual(active.count, 3)
    for transaction in [UInt64(41), 43, 44] {
      if case .duplicate = active.reserve(service: fixture.service, transaction: transaction) {
      } else { XCTFail("live transaction \(transaction) was lost while unlinking a chain") }
    }
    guard case .reserved(let reused) = active.reserve(service: fixture.service, transaction: 45)
    else {
      XCTFail("unlinked slot was not reusable")
      active.abandon(first)
      active.abandon(third)
      active.abandon(fourth)
      return
    }
    XCTAssertEqual(active.count, 4)
    active.abandon(first)
    switch active.reserve(service: fixture.service, transaction: 41) {
    case .duplicate:
      XCTFail("abandoned transaction remained live")
    case .reserved(let replacement):
      active.abandon(replacement)
    default:
      XCTFail("abandoned transaction could not be reserved again")
    }
    active.abandon(third)
    active.abandon(fourth)
    active.abandon(reused)
    XCTAssertEqual(active.count, 0)
  }

}
