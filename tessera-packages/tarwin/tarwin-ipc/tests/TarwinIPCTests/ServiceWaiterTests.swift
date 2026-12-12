import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched
import XCTest

private final class WaiterFixture {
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

  init(ids: borrowing KoidSource) {
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    (heads + 2).initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
    lengths.initialize(repeating: ChannelSize())
    areaBytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
    areaNames.initialize(repeating: 0)
    areaSizes.initialize(repeating: ChannelSize())
    sender = HandleTable(storage: senderCells, salt: 11)!
    receiver = HandleTable(storage: receiverCells, salt: 12)!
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

  convenience init() {
    let ids = KoidSource()
    self.init(ids: ids)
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

  var service: ServiceEnd {
    ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)!
  }

  func area(_ index: Int, _ table: borrowing HandleTable) -> ServiceArea {
    ServiceArea(
      bytes: .init(rebasing: areaBytes[index * 128..<(index + 1) * 128]),
      names: .init(rebasing: areaNames[index * 4..<(index + 1) * 4]),
      size: areaSizes.baseAddress! + index, table: table)
  }

  var serverArea: ServiceArea { area(1, receiver) }
  var clientArea: ServiceArea { area(0, sender) }
}


private func activeServiceSlots(
  _ capacity: Int
) -> UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>> {
  let storage = UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>>.allocate(
    capacity: capacity)
  for index in storage.indices { (storage.baseAddress! + index).initialize(to: .init()) }
  return storage
}

private func destroyActiveServiceSlots(
  _ storage: UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>>
) {
  storage.deinitialize()
  storage.deallocate()
}

private func waiterSlots(
  _ capacity: Int
) -> UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>> {
  let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
    capacity: capacity)
  storage.initialize(repeating: ServiceWaiterSlot())
  return storage
}

private func destroyWaiterSlots(
  _ storage: UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>
) {
  storage.deinitialize()
  storage.deallocate()
}

final class ServiceWaiterTests: XCTestCase {
  private func cpuWithServerAndClient() -> DirectSwitchHarness {
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    XCTAssertTrue(cpu.create(id: 2, qos: 1))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    return cpu
  }

  func testFailedInlineAttemptKeepsWaiterUntilSuccessfulDonation() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertEqual(waiters.count, 1)
    XCTAssertTrue(waiters.waiting(for: fixture.service))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    [UInt8](repeating: 21, count: 64).withUnsafeBytes { bytes in
      XCTAssertTrue(
        waiters.directCall(
          service: fixture.service, pair: fixture.pair, from: .a,
          transaction: 7, deadline: .max, now: 1, cpu: &cpu,
          message: ServiceMessage(
            bytes: bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0)),
          replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
          invalidate: { _ in XCTFail() }) == nil)
    }
    XCTAssertEqual(waiters.count, 1)
    XCTAssertTrue(waiters.waiting(for: fixture.service))

    guard var call = waiters.directCall(
      service: fixture.service, pair: fixture.pair, from: .a,
      transaction: 7, deadline: .max, now: 2, cpu: &cpu,
      message: wireRequestMessage(7), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() })
    else { return XCTFail("registered waiter was not reused") }
    XCTAssertEqual(waiters.count, 0)
    XCTAssertFalse(waiters.waiting(for: fixture.service))
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertTrue(
      call.reply(
        transaction: 7, channel: &fixture.pair, now: 3, cpu: &cpu, message: wireReplyMessage(7),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }))
    XCTAssertEqual(call.state, .replied)
    XCTAssertEqual(cpu.running, 2)
  }

  func testDeadlineWithdrawalConsumesWaiterAndPropagatesTheTerminalCause() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = waiterSlots(1)
    defer { destroyWaiterSlots(storage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))

    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &cpu, now: 9, end: .deadline))
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(
      cpu.terminalEvents, [DirectSwitchHarness.TerminalEvent(thread: 1, end: .deadline)])
    XCTAssertFalse(waiters.withdraw(thread: 1, cpu: &cpu, now: 10, end: .deadline))
    XCTAssertEqual(cpu.terminalEvents.count, 1)
  }

  func testQueuedFallbackWithdrawsWaiterSoServerDrainsOlderMessage() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    [UInt8](repeating: 33, count: 129).withUnsafeBytes { bytes in
      XCTAssertTrue(
        waiters.directCall(
          service: fixture.service, pair: fixture.pair, from: .a,
          transaction: 8, deadline: .max, now: 1, cpu: &cpu,
          message: ServiceMessage(
            bytes: bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0)),
          replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
          invalidate: { _ in XCTFail() }) == nil)
      XCTAssertFalse(
        waiters.wakeForQueuedMessage(
          service: fixture.service, pair: fixture.pair, cpu: &cpu, now: 1))
      XCTAssertEqual(waiters.count, 1)
      [UInt8](repeating: 33, count: 129).withUnsafeBytes { queued in
        XCTAssertEqual(
          fixture.pair.send(
            from: .a, queued, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0),
            table: &fixture.sender, invalidate: { _ in XCTFail() },
            retire: { _ in XCTFail() }, notify: { _ in }), .ok)
      }
    }
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 129)
    XCTAssertTrue(
      waiters.wakeForQueuedMessage(
        service: fixture.service, pair: fixture.pair, cpu: &cpu, now: 2))
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(cpu.select(now: 2), 1)
  }

  func testRegistryDrivesProductionSchedulerServiceCall() {
    let fixture = WaiterFixture()
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<BootstrapCPU>>.allocate(capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<BootstrapCPU>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    guard var call = waiters.directCall(
      service: fixture.service, pair: fixture.pair, from: .a,
      transaction: 11, deadline: 20, now: 1, cpu: &cpu,
      message: wireRequestMessage(11), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() })
    else { return XCTFail() }
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertTrue(
      call.reply(
        transaction: 11, channel: &fixture.pair, now: 2, cpu: &cpu, message: wireReplyMessage(11),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }))
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 2)
  }

  /// The production scheduler's fused reply-and-wait is what the IPC
  /// boundary publishes: its native result is converted at the composition
  /// edge, and the returned receiver is immediately consumable by the next
  /// direct call although the server never became runnable in between.
  func testProductionSchedulerReplyAndWaitFeedsTheNextDirectCall() {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let service: UInt64 = 77
    guard let waiting = cpu.waitForService(service, now: 0)
    else { return XCTFail("server was not parked") }
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    guard let loan = cpu.call(service, waiting: waiting, now: 1, deliver: { true })
    else { return XCTFail("parked server was not called") }
    XCTAssertEqual(cpu.running, 1)

    let ended = cpu.replyAndWaitResult(loan, now: 2, deliver: { true })
    guard case .parked(let receiver) = ended
    else { return XCTFail("production scheduler did not leave the server parked") }
    XCTAssertEqual(receiver.service, service)
    XCTAssertEqual(receiver.thread, 1)
    XCTAssertEqual(cpu.running, 2)

    XCTAssertNotNil(cpu.call(service, waiting: receiver, now: 3, deliver: { true }))
    XCTAssertEqual(cpu.running, 1)
  }

  func testSubmitUsesDirectPathWithoutQueueing() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let submission = waiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 12, deadline: .max, now: 1, cpu: &cpu,
      message: wireRequestMessage(12), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    switch submission {
    case .direct(var call):
      XCTAssertNil(fixture.pair.peek(at: .b))
      XCTAssertTrue(
        call.reply(
          transaction: 12, channel: &fixture.pair, now: 2, cpu: &cpu, message: wireReplyMessage(12),
          sender: &fixture.receiver, receiver: &fixture.sender,
          invalidate: { _ in XCTFail() }))
    default:
      XCTFail("inline-capable message did not use the waiter")
    }
  }

  func testSubmitFallbackQueuesOnceAndWakesWaiter() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let submission = waiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 13, deadline: .max, now: 1, cpu: &cpu,
      message: wireRequestMessage(13, byteCount: 129),
      replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    if case .queued = submission {} else { XCTFail("oversized message was not queued") }
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(fixture.areaSizes[1].bytes, 0)
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 129)
    XCTAssertEqual(cpu.select(now: 2), 1)
  }

  func testSubmitExpiryOrFailedFallbackNeverConsumesWaiter() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let expired = waiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 14, deadline: 1, now: 1, cpu: &cpu,
      message: wireRequestMessage(14), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    if case .expired = expired {} else { XCTFail("expired call was submitted") }
    XCTAssertEqual(waiters.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))

    [UInt64(99)].withUnsafeBufferPointer { names in
      let failed = waiters.submitCall(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 15, deadline: .max, now: 2, cpu: &cpu,
        message: ServiceMessage(
          bytes: UnsafeRawBufferPointer(start: nil, count: 0), names: names),
        replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in }, retire: { _ in XCTFail() }, notify: { _ in })
      if case .failed(.invalidHandle) = failed {} else {
        XCTFail("invalid handle did not preserve channel error semantics")
      }
    }
    XCTAssertEqual(waiters.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))
  }

  func testCapacityFailureDoesNotParkUnregisteredServer() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    XCTAssertTrue(cpu.create(id: 3, qos: 4))
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 1)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(3, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 3)
    XCTAssertFalse(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 1))
    XCTAssertEqual(waiters.count, 1)
    XCTAssertEqual(cpu.running, 3)
  }

  func testWithdrawByThreadAndWithdrawAllWakeRegisteredServers() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 2)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &cpu, now: 1))
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(cpu.select(now: 1), 1)
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 2))
    XCTAssertEqual(
      waiters.withdrawAll(service: fixture.service, pair: fixture.pair, cpu: &cpu, now: 3), 1)
    XCTAssertEqual(waiters.count, 0)
  }

  /// Independent services and server threads share one fixed registry. Lookup
  /// must follow the exact service/thread key rather than slot order: donating
  /// to the first service leaves the second registered, and withdrawing that
  /// thread does not disturb reuse of the first service's slot.
  func testMultipleServicesRemainIndependentAndSlotsReuseExactly() {
    let ids = KoidSource()
    let first = WaiterFixture(ids: ids)
    let second = WaiterFixture(ids: ids)
    XCTAssertNotEqual(first.service.service, second.service.service)
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    XCTAssertTrue(cpu.create(id: 2, qos: 1))
    XCTAssertTrue(cpu.create(id: 3, qos: 5))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: 3)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    XCTAssertTrue(
      waiters.receive(
        service: first.service, pair: first.pair, into: first.serverArea, cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(3, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 3)
    XCTAssertTrue(
      waiters.receive(
        service: second.service, pair: second.pair, into: second.serverArea, cpu: &cpu, now: 1))
    XCTAssertEqual(waiters.count, 2)
    XCTAssertTrue(waiters.waiting(for: first.service))
    XCTAssertTrue(waiters.waiting(for: second.service))

    XCTAssertTrue(cpu.wake(2, now: 1))
    XCTAssertEqual(cpu.select(now: 1), 2)
    guard var call = waiters.directCall(
      service: first.service, pair: first.pair, from: .a,
      transaction: 21, deadline: .max, now: 2, cpu: &cpu,
      message: wireRequestMessage(21), replyTo: first.clientArea,
      sender: &first.sender, receiver: &first.receiver,
      invalidate: { _ in XCTFail() })
    else { return XCTFail("the first service was not found independently") }
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(waiters.count, 1)
    XCTAssertFalse(waiters.waiting(for: first.service))
    XCTAssertTrue(waiters.waiting(for: second.service))
    XCTAssertTrue(
      call.reply(
        transaction: 21, channel: &first.pair, now: 3, cpu: &cpu, message: wireReplyMessage(21),
        sender: &first.receiver, receiver: &first.sender,
        invalidate: { _ in XCTFail() }))

    XCTAssertTrue(waiters.withdraw(thread: 3, cpu: &cpu, now: 4))
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(cpu.select(now: 4), 1)
    XCTAssertTrue(
      waiters.receive(
        service: first.service, pair: first.pair, into: first.serverArea, cpu: &cpu, now: 5))
    XCTAssertEqual(waiters.count, 1)
    XCTAssertTrue(waiters.waiting(for: first.service))
    XCTAssertEqual(
      waiters.withdrawAll(service: first.service, pair: first.pair, cpu: &cpu, now: 6), 1)
    XCTAssertEqual(waiters.count, 0)
  }

  /// The thirty-two sequential service keys used here collide in the
  /// thirty-two-bucket space. The exact-key chains must survive interleaved
  /// withdrawal and slot reuse without mistaking one service or thread for another.
  func testHashChainsSurviveCollisionsWithdrawalAndReuse() {
    let ids = KoidSource()
    let fixture = WaiterFixture(ids: ids)
    let serviceCount = 32
    let serviceHeads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: serviceCount)
    for index in 0..<serviceCount {
      (serviceHeads + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
    }
    defer {
      for index in 0..<serviceCount {
        XCTAssertEqual((serviceHeads + index).pointee.release(), .destroy)
      }
      serviceHeads.deinitialize(count: serviceCount)
      serviceHeads.deallocate()
    }
    let services = (0..<serviceCount).map {
      ServiceEnd(object: .init(serviceHeads + $0), pair: fixture.pair, end: .b)!
    }

    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    for index in 0..<serviceCount {
      XCTAssertTrue(cpu.create(id: UInt64(100 + index), qos: 5))
    }
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: serviceCount)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    for index in 0..<serviceCount {
      let thread = UInt64(100 + index)
      XCTAssertTrue(cpu.wake(thread, now: 0))
      XCTAssertEqual(cpu.select(now: 0), thread)
      XCTAssertTrue(
        waiters.receive(
          service: services[index], pair: fixture.pair, into: fixture.serverArea,
          cpu: &cpu, now: 0))
    }
    XCTAssertEqual(waiters.count, serviceCount)
    for service in services { XCTAssertTrue(waiters.waiting(for: service)) }

    let victim = 5
    XCTAssertEqual(
      waiters.withdrawAll(service: services[victim], pair: fixture.pair, cpu: &cpu, now: 1), 1)
    XCTAssertEqual(waiters.count, serviceCount - 1)
    XCTAssertFalse(waiters.waiting(for: services[victim]))
    for index in 0..<serviceCount where index != victim {
      XCTAssertTrue(waiters.waiting(for: services[index]))
    }

    for index in 0..<serviceCount where index != victim {
      XCTAssertTrue(waiters.withdraw(thread: UInt64(100 + index), cpu: &cpu, now: 2))
    }
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(cpu.select(now: 3), 100)
    XCTAssertTrue(
      waiters.receive(
        service: services[0], pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 4))
    XCTAssertEqual(waiters.count, 1)
    XCTAssertTrue(waiters.waiting(for: services[0]))
    XCTAssertFalse(waiters.waiting(for: services[1]))
  }

  /// The table-owned submission path makes the IP-008 reservation impossible
  /// to lose: a successful direct switch is installed before user code can
  /// observe the token, and its reply still consumes exactly once.
  func testTrackedSubmitInstallsDirectDonation() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 31, deadline: .max, now: 1, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(31), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .direct)
    XCTAssertEqual(active.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))
    XCTAssertTrue(active.contains(service: fixture.service, transaction: 31))
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertEqual(
      active.reply(
        service: fixture.service, transaction: 31, channel: &fixture.pair,
        now: 2, cpu: &cpu, message: wireReplyMessage(31),
        sender: &fixture.receiver, receiver: &fixture.sender,
        invalidate: { _ in XCTFail() }), .replied)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
  }

  /// A message too large for the register/per-thread path belongs to the
  /// channel FIFO. Its reservation is abandoned rather than making an
  /// unmatched synchronous reply invisible to the ordinary response path.
  func testTrackedSubmitFallbackAbandonsReservation() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 32, deadline: .max, now: 1, cpu: &cpu,
        waiters: &waiters,
        message: wireRequestMessage(32, byteCount: 129),
        replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .queued)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 129)
    switch active.reserve(service: fixture.service, transaction: 32) {
    case .reserved(let reservation): active.abandon(reservation)
    default: XCTFail("a queued fallback retained its reservation")
    }
  }

  /// Validation failure and capacity/duplicate rejection happen before a
  /// donation exists. Neither may consume the waiter, enqueue a request, or
  /// leak an active-table slot.
  func testTrackedSubmitRejectionAndFailureConsumeNoSlot() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    [UInt64(99)].withUnsafeBufferPointer { names in
      XCTAssertEqual(
        active.submitTracked(
          service: fixture.service, pair: &fixture.pair, from: .a,
          transaction: 33, deadline: .max, now: 1, cpu: &cpu,
          waiters: &waiters,
          message: ServiceMessage(
            bytes: UnsafeRawBufferPointer(start: nil, count: 0), names: names),
          replyTo: fixture.clientArea,
          sender: &fixture.sender, receiver: &fixture.receiver,
          invalidate: { _ in }, retire: { _ in XCTFail() }, notify: { _ in }),
        .failed(.invalidHandle))
    }
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(waiters.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))

    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 34, deadline: .max, now: 2, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(34), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .direct)
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 34, deadline: .max, now: 3, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(34), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .duplicate)
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 35, deadline: .max, now: 4, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(35), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .noSpace)
    XCTAssertEqual(active.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))
    XCTAssertEqual(
      active.cancelNextForServer(1, now: 5, cpu: &cpu), .cancelled(transaction: 34))
    XCTAssertEqual(active.count, 0)
  }

  /// Only an oversized valid request may use the channel fallback. A
  /// response-shaped message submitted as a request is invalid at the service
  /// boundary: it must not be queued as undrainable ordinary input, consume
  /// the parked server, or reserve an active-call slot.
  func testTrackedSubmitRejectsMalformedRequestInsteadOfQueueingIt() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 36, deadline: .max, now: 1, cpu: &cpu,
        waiters: &waiters, message: wireReplyMessage(36), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .failed(.invalidArgument))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(waiters.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .b))

    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 37, deadline: .max, now: 2, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(37), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .direct)
    XCTAssertEqual(
      active.cancelNextForServer(1, now: 3, cpu: &cpu), .cancelled(transaction: 37))
    XCTAssertEqual(active.count, 0)
  }

  /// A service submission is directed: writing from the bound server end, or
  /// through a witness for another channel, is not a request to this service.
  /// It must fail before the channel fallback can create undrainable traffic.
  func testTrackedSubmitRejectsSameEndAndUnboundService() {
    let ids = KoidSource()
    let fixture = WaiterFixture(ids: ids)
    let other = WaiterFixture(ids: ids)
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .b,
        transaction: 38, deadline: .max, now: 1, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(38), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .failed(.invalidArgument))
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &other.pair, from: .a,
        transaction: 39, deadline: .max, now: 2, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(39), replyTo: fixture.clientArea,
        sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .failed(.invalidArgument))

    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(waiters.count, 1)
    XCTAssertNil(fixture.pair.peek(at: .a))
    XCTAssertNil(fixture.pair.peek(at: .b))
    XCTAssertNil(other.pair.peek(at: .a))
    XCTAssertNil(other.pair.peek(at: .b))
  }

  /// When no server thread is waiting there is no donation target, so even an
  /// inline-sized valid request uses the ordered channel fallback. A later
  /// Service.receive drains it by transaction; direct switching is required
  /// only when a server thread is waiting (§16.4.2).
  func testInlineRequestWithoutWaiterUsesChannelFallback() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(cpu.sleepRunning(now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 40, deadline: .max, now: 1, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(40, byteCount: 64),
        replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .queued)
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 64)
  }

  /// One direct call of `transaction` from thread 2, served by thread 1
  /// and answered with the server asking to wait. Returns how the call was
  /// submitted and whether the reply left the server parked and published.
  private func callAndReplyWaiting(
    _ fixture: WaiterFixture, _ cpu: inout DirectSwitchHarness,
    _ waiters: inout ServiceWaiters<DirectSwitchHarness>,
    _ active: inout ActiveServiceCalls<DirectSwitchHarness>, transaction: UInt64
  ) -> (submitted: TrackedServiceSubmission, parked: Bool) {
    let submitted = active.submitTracked(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: transaction, deadline: .max, now: 1, cpu: &cpu,
      waiters: &waiters, message: wireRequestMessage(transaction),
      replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    guard submitted == .direct else { return (submitted, false) }
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    let wait = waiters.canAdopt(service: fixture.service, pair: fixture.pair)
    var parked: DirectSwitchHarness.Receiver? = nil
    XCTAssertEqual(
      withUnsafeMutablePointer(to: &fixture.sender) { peer in
        active.reply(
          service: fixture.service, transaction: transaction, channel: &fixture.pair,
          now: 2, cpu: &cpu, message: wireReplyMessage(transaction),
          sender: &fixture.receiver, peer: peer, wait: wait, parked: &parked,
          invalidate: { _ in XCTFail() })
      }, .replied)
    // The caller runs again, on its own context, with its reply.
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 24)
    guard let parked else { return (submitted, false) }
    waiters.adopt(parked, service: fixture.service, into: fixture.serverArea)
    return (submitted, true)
  }

  /// A server that replies and waits in one step is a receiver again
  /// before its caller runs: every later call switches to it directly
  /// although the server, which does not outrank the caller, never ran in
  /// between (IP-082).
  func testReplyThatWaitsLeavesTheServerParkedForTheNextCall() {
    let fixture = WaiterFixture()
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 1))
    XCTAssertTrue(cpu.create(id: 2, qos: 5))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    for transaction in UInt64(31)...40 {
      let round = callAndReplyWaiting(
        fixture, &cpu, &waiters, &active, transaction: transaction)
      XCTAssertEqual(round.submitted, .direct)
      XCTAssertTrue(round.parked)
      XCTAssertEqual(waiters.count, 1)
      XCTAssertEqual(active.count, 0)
      XCTAssertNil(fixture.pair.peek(at: .b))
      // The server is not runnable: it waits. Only the caller is.
      XCTAssertEqual(cpu.select(now: 3), 2)
    }
    // The parked server is an ordinary receiver: its wait can be withdrawn.
    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &cpu, now: 4))
    XCTAssertEqual(waiters.count, 0)
  }

  /// A reply at its caller's deadline is late even in the fused
  /// reply-and-wait form: the scheduler transition is not entered, no
  /// receiver is parked or adopted, the caller's output stays empty, and the
  /// deadline owner still revokes the donation exactly once.
  func testLateReplyThatWaitsDoesNotParkTheServerOrConsumeTheDonation() {
    let fixture = WaiterFixture()
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 1))
    XCTAssertTrue(cpu.create(id: 2, qos: 5))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertEqual(
      active.submitTracked(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 41, deadline: 5, now: 1, cpu: &cpu,
        waiters: &waiters, message: wireRequestMessage(41),
        replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
      .direct)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)

    var parked: DirectSwitchHarness.Receiver? = nil
    XCTAssertEqual(
      withUnsafeMutablePointer(to: &fixture.sender) { peer in
        active.reply(
          service: fixture.service, transaction: 41, channel: &fixture.pair,
          now: 5, cpu: &cpu, message: wireReplyMessage(41),
          sender: &fixture.receiver, peer: peer, wait: true, parked: &parked,
          invalidate: { _ in XCTFail() })
      }, .rejected)
    XCTAssertNil(parked)
    XCTAssertEqual(active.count, 1)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)

    XCTAssertEqual(active.expireNext(now: 5, cpu: &cpu), .cancelled(transaction: 41))
    XCTAssertEqual(active.count, 0)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertEqual(fixture.areaSizes[0].bytes, 0)
  }

  /// A call answered by a reply that waits, with the server adopted as a
  /// receiver again, costs the same in a table of 16 slots and of 16,384:
  /// adopting takes the free head and links two hash chains, never a scan.
  func testReplyThatWaitsCostsTheSameHoweverLargeTheTables() {
    func measure(capacity: Int) -> Double {
      let fixture = WaiterFixture()
      var cpu = DirectSwitchHarness(now: 0, identity: 1)
      XCTAssertTrue(cpu.create(id: 1, qos: 1))
      XCTAssertTrue(cpu.create(id: 2, qos: 5))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 1)
      let waiterStorage = waiterSlots(capacity)
      defer { destroyWaiterSlots(waiterStorage) }
      var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
      let activeStorage = activeServiceSlots(capacity)
      defer { destroyActiveServiceSlots(activeStorage) }
      var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
      XCTAssertTrue(
        waiters.receive(
          service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
          cpu: &cpu, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      let rounds: UInt64 = 2_000
      var parked = 0
      let start = DispatchTime.now().uptimeNanoseconds
      for transaction in 1...rounds {
        let round = callAndReplyWaiting(
          fixture, &cpu, &waiters, &active, transaction: transaction)
        if round.submitted == .direct && round.parked { parked += 1 }
      }
      let span = DispatchTime.now().uptimeNanoseconds - start
      XCTAssertEqual(parked, Int(rounds))
      return Double(span) / Double(rounds)
    }
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<5 {
      small = min(small, measure(capacity: 16))
      large = min(large, measure(capacity: 16_384))
    }
    print("call + reply-and-wait + adopt: \(small) ns at 16 slots, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }

  /// A scheduler that does not park a replying server answers as a plain
  /// reply does: the server is schedulable, nothing is published for it and
  /// the next call does not find a receiver until the server waits itself.
  func testReplyThatWaitsOnASchedulerWithoutTheOperationOnlyReplies() {
    let fixture = WaiterFixture()
    var cpu = cpuWithServerAndClient()
    cpu.parksOnReply = false
    let waiterStorage = waiterSlots(1)
    defer { destroyWaiterSlots(waiterStorage) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: waiterStorage)!
    let activeStorage = activeServiceSlots(1)
    defer { destroyActiveServiceSlots(activeStorage) }
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let round = callAndReplyWaiting(fixture, &cpu, &waiters, &active, transaction: 31)
    XCTAssertEqual(round.submitted, .direct)
    XCTAssertFalse(round.parked)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertFalse(waiters.waiting(for: fixture.service))
    // The server, which outranks the caller, runs and waits by itself.
    XCTAssertEqual(cpu.select(now: 3), 1)
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 3))
    XCTAssertEqual(cpu.select(now: 3), 2)
    XCTAssertEqual(
      callAndReplyWaiting(fixture, &cpu, &waiters, &active, transaction: 32).submitted, .direct)
  }

  /// A server may be left waiting only where `receive` would park it: not
  /// with a request already queued for its end, and not without a slot to
  /// record it in.
  func testAServerIsNotLeftWaitingBehindAQueuedRequestOrWithoutASlot() {
    let fixture = WaiterFixture()
    let none = waiterSlots(1)
    defer { destroyWaiterSlots(none) }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: none)!
    XCTAssertTrue(waiters.canAdopt(service: fixture.service, pair: fixture.pair))
    var cpu = cpuWithServerAndClient()
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0))
    // The only slot is taken.
    XCTAssertFalse(waiters.canAdopt(service: fixture.service, pair: fixture.pair))
    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &cpu, now: 1))
    XCTAssertTrue(waiters.canAdopt(service: fixture.service, pair: fixture.pair))
    let message = wireRequestMessage(77)
    XCTAssertEqual(
      fixture.pair.send(
        from: .a, message.bytes, names: message.names, table: &fixture.sender,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }), .ok)
    XCTAssertFalse(waiters.canAdopt(service: fixture.service, pair: fixture.pair))
  }
}

/// §16.4 on a multiprocessor: a receiver parked on one CPU must be reachable
/// from a request queued on another.
final class ServiceParkingTests: XCTestCase {
  private func parkSlots(_ capacity: Int) -> UnsafeMutableBufferPointer<ServiceParkSlot> {
    let storage = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: capacity)
    storage.initialize(repeating: ServiceParkSlot())
    return storage
  }

  /// CPU 1 runs the server (thread 1); CPU 0 runs the client (thread 2).
  private func twoCPUs() -> (client: DirectSwitchHarness, server: DirectSwitchHarness) {
    var client = DirectSwitchHarness(now: 0, identity: 1)
    var server = DirectSwitchHarness(now: 0, identity: 2)
    XCTAssertTrue(server.create(id: 1, qos: 5))
    XCTAssertTrue(server.wake(1, now: 0))
    XCTAssertEqual(server.select(now: 0), 1)
    XCTAssertTrue(client.create(id: 2, qos: 1))
    XCTAssertTrue(client.wake(2, now: 0))
    XCTAssertEqual(client.select(now: 0), 2)
    return (client, server)
  }

  func testRequestQueuedFromAnotherCPUWakesTheParkedReceiver() {
    let fixture = WaiterFixture()
    var (clientCPU, serverCPU) = twoCPUs()
    let clientStorage = waiterSlots(2)
    let serverStorage = waiterSlots(2)
    let parkStorage = parkSlots(4)
    defer {
      destroyWaiterSlots(clientStorage)
      destroyWaiterSlots(serverStorage)
      parkStorage.deallocate()
    }
    var clientWaiters = ServiceWaiters<DirectSwitchHarness>(slots: clientStorage)!
    var serverWaiters = ServiceWaiters<DirectSwitchHarness>(slots: serverStorage)!
    var parking = ServiceParking(slots: parkStorage)!

    XCTAssertTrue(
      serverWaiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 1), 1)

    // The client's CPU has no local receiver: no direct switch, the request
    // is queued, and the result names the CPU that must be notified.
    let submission = clientWaiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 9, deadline: .max, now: 1, cpu: &clientCPU,
      message: wireRequestMessage(9), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in },
      parking: &parking, on: 0)
    switch consume submission {
    case .queued(let wake): XCTAssertEqual(wake, .remote(cpu: 1))
    default: XCTFail("a remote receiver cannot be switched to directly")
    }
    XCTAssertEqual(clientCPU.running, 2)
    XCTAssertNotNil(fixture.pair.peek(at: .b))
    // Still parked until its own CPU handles the notification.
    XCTAssertEqual(serverCPU.select(now: 1), 0)

    XCTAssertEqual(
      serverWaiters.wakeForQueuedMessage(
        service: fixture.service, pair: fixture.pair, cpu: &serverCPU, now: 2,
        parking: &parking, on: 1), .local)
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 1), 0)
    XCTAssertEqual(parking.count, 0)
    XCTAssertEqual(serverCPU.select(now: 2), 1)

    // A duplicate notification finds nobody parked and is harmless.
    XCTAssertEqual(
      serverWaiters.wakeForQueuedMessage(
        service: fixture.service, pair: fixture.pair, cpu: &serverCPU, now: 3,
        parking: &parking, on: 1), ServiceQueuedWake.none)
  }

  func testTerminalWithdrawalKeepsTheParkingDirectoryExact() {
    let fixture = WaiterFixture()
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let storage = waiterSlots(2)
    let parkStorage = parkSlots(4)
    defer {
      destroyWaiterSlots(storage)
      parkStorage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0, parking: &parking, on: 3))
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 3), 1)

    XCTAssertTrue(
      waiters.withdraw(
        thread: 1, cpu: &cpu, now: 8, end: .deadline, parking: &parking, on: 3))
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 3), 0)
    XCTAssertEqual(parking.count, 0)
    XCTAssertEqual(
      cpu.terminalEvents, [DirectSwitchHarness.TerminalEvent(thread: 1, end: .deadline)])
    XCTAssertFalse(
      waiters.withdraw(
        thread: 1, cpu: &cpu, now: 9, end: .deadline, parking: &parking, on: 3))
    XCTAssertEqual(parking.count, 0)
  }

  func testLocalReceiverIsPreferredAndDirectCallClearsTheDirectory() {
    let fixture = WaiterFixture()
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    XCTAssertTrue(cpu.create(id: 2, qos: 1))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let storage = waiterSlots(2)
    let parkStorage = parkSlots(4)
    defer {
      destroyWaiterSlots(storage)
      parkStorage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0, parking: &parking, on: 3))
    XCTAssertEqual(parking.parkedCPU(service: fixture.service.service, preferring: 0), 3)
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)

    let submission = waiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 4, deadline: .max, now: 1, cpu: &cpu,
      message: wireRequestMessage(4), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in },
      parking: &parking, on: 3)
    switch consume submission {
    case .direct(var call):
      XCTAssertEqual(cpu.running, 1)
      XCTAssertEqual(parking.count, 0)
      XCTAssertNil(parking.parkedCPU(service: fixture.service.service, preferring: 0))
      XCTAssertTrue(
        call.reply(
          transaction: 4, channel: &fixture.pair, now: 2, cpu: &cpu,
          message: wireReplyMessage(4), sender: &fixture.receiver, receiver: &fixture.sender,
          invalidate: { _ in XCTFail() }))
      XCTAssertEqual(cpu.running, 2)
    default: XCTFail("a local receiver takes the direct switch")
    }
  }

  func testOversizedLocalRequestWakesLocalReceiverAndClearsDirectory() {
    let fixture = WaiterFixture()
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    XCTAssertTrue(cpu.create(id: 2, qos: 1))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let storage = waiterSlots(2)
    let parkStorage = parkSlots(4)
    defer {
      destroyWaiterSlots(storage)
      parkStorage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &cpu, now: 0, parking: &parking, on: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let submission = waiters.submitCall(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 5, deadline: .max, now: 1, cpu: &cpu,
      message: wireRequestMessage(5, byteCount: 200), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in },
      parking: &parking, on: 0)
    switch consume submission {
    case .queued(let wake): XCTAssertEqual(wake, .local)
    default: XCTFail("an oversized request uses the channel path")
    }
    XCTAssertEqual(parking.count, 0)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(cpu.select(now: 1), 1)
  }

  func testWithdrawalsKeepTheDirectoryExact() {
    let fixture = WaiterFixture()
    var (_, serverCPU) = twoCPUs()
    XCTAssertTrue(serverCPU.create(id: 3, qos: 4))
    let storage = waiterSlots(4)
    let parkStorage = parkSlots(1)
    defer {
      destroyWaiterSlots(storage)
      parkStorage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    XCTAssertTrue(serverCPU.wake(3, now: 0))
    XCTAssertEqual(serverCPU.select(now: 0), 3)
    // A second receiver of the same service on the same CPU shares the entry.
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.clientArea,
        cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 1), 2)
    XCTAssertEqual(parking.count, 1)
    // The directory is full for any other (service, CPU): refused, not hidden.
    XCTAssertFalse(parking.canPark(service: fixture.service.service, cpu: 2))

    XCTAssertFalse(waiters.withdraw(thread: 99, cpu: &serverCPU, now: 1, parking: &parking, on: 1))
    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &serverCPU, now: 1, parking: &parking, on: 1))
    XCTAssertEqual(parking.parked(service: fixture.service.service, cpu: 1), 1)
    XCTAssertEqual(
      waiters.withdrawAll(
        service: fixture.service, pair: fixture.pair, cpu: &serverCPU, now: 2,
        parking: &parking, on: 1), 1)
    XCTAssertEqual(parking.count, 0)
    XCTAssertNil(parking.parkedCPU(service: fixture.service.service, preferring: 1))
    XCTAssertTrue(parking.canPark(service: fixture.service.service, cpu: 2))
  }

  func testFullDirectoryRefusesBeforeParking() {
    let fixture = WaiterFixture()
    var (_, serverCPU) = twoCPUs()
    let storage = waiterSlots(2)
    let parkStorage = parkSlots(1)
    defer {
      destroyWaiterSlots(storage)
      parkStorage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(parking.canPark(service: 77, cpu: 0))
    XCTAssertTrue(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    XCTAssertTrue(waiters.withdraw(thread: 1, cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    XCTAssertEqual(serverCPU.select(now: 0), 1)
    // Occupy the single entry on another CPU through a second registry.
    let otherStorage = waiterSlots(1)
    defer { destroyWaiterSlots(otherStorage) }
    var other = ServiceWaiters<DirectSwitchHarness>(slots: otherStorage)!
    var otherCPU = DirectSwitchHarness(now: 0, identity: 3)
    XCTAssertTrue(otherCPU.create(id: 8, qos: 1))
    XCTAssertTrue(otherCPU.wake(8, now: 0))
    XCTAssertEqual(otherCPU.select(now: 0), 8)
    XCTAssertTrue(
      other.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.clientArea,
        cpu: &otherCPU, now: 0, parking: &parking, on: 2))
    XCTAssertFalse(
      waiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &serverCPU, now: 1, parking: &parking, on: 1))
    // The refused thread kept running: it was never parked.
    XCTAssertEqual(serverCPU.running, 1)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(other.withdrawAll(
      service: fixture.service, pair: fixture.pair, cpu: &otherCPU, now: 2,
      parking: &parking, on: 2), 1)
  }

  func testTrackedSubmissionReportsRemoteWakeWithoutHoldingATableSlot() {
    let fixture = WaiterFixture()
    var (clientCPU, serverCPU) = twoCPUs()
    let clientStorage = waiterSlots(1)
    let serverStorage = waiterSlots(1)
    let activeStorage = activeServiceSlots(1)
    let parkStorage = parkSlots(2)
    defer {
      destroyWaiterSlots(clientStorage)
      destroyWaiterSlots(serverStorage)
      destroyActiveServiceSlots(activeStorage)
      parkStorage.deallocate()
    }
    var clientWaiters = ServiceWaiters<DirectSwitchHarness>(slots: clientStorage)!
    var serverWaiters = ServiceWaiters<DirectSwitchHarness>(slots: serverStorage)!
    var active = ActiveServiceCalls<DirectSwitchHarness>(slots: activeStorage)!
    var parking = ServiceParking(slots: parkStorage)!
    XCTAssertTrue(
      serverWaiters.receive(
        service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
        cpu: &serverCPU, now: 0, parking: &parking, on: 1))
    let (result, wake) = active.submitTracked(
      service: fixture.service, pair: &fixture.pair, from: .a,
      transaction: 6, deadline: .max, now: 1, cpu: &clientCPU, waiters: &clientWaiters,
      message: wireRequestMessage(6), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in },
      parking: &parking, on: 0)
    guard case .queued = result else { return XCTFail("remote receiver means a queued call") }
    XCTAssertEqual(wake, .remote(cpu: 1))
    XCTAssertEqual(active.count, 0)
    XCTAssertFalse(active.contains(service: fixture.service, transaction: 6))
    XCTAssertEqual(
      serverWaiters.wakeForQueuedMessage(
        service: fixture.service, pair: fixture.pair, cpu: &serverCPU, now: 2,
        parking: &parking, on: 1), .local)
    XCTAssertEqual(serverCPU.select(now: 2), 1)
  }
}

/// A service usually has a pool of receivers parked on a CPU. The registry
/// keeps a pool as one entry of its bucket, so the services beside it do not
/// pay for its size.
final class ServiceWaiterPoolTests: XCTestCase {
  private final class Services {
    let heads: UnsafeMutablePointer<ObjectHeader>
    let count: Int
    init(ids: borrowing KoidSource, count: Int) {
      self.count = count
      heads = .allocate(capacity: count)
      for index in 0..<count {
        (heads + index).initialize(
          to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
      }
    }
    deinit {
      for index in 0..<count { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
      heads.deinitialize(count: count)
      heads.deallocate()
    }
    func end(_ index: Int, _ fixture: WaiterFixture) -> ServiceEnd {
      ServiceEnd(object: .init(heads + index), pair: fixture.pair, end: .b)!
    }
  }

  private func slots(_ capacity: Int) -> UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>> {
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
      capacity: capacity)
    storage.initialize(repeating: ServiceWaiterSlot())
    return storage
  }

  /// Every sequence of parks, single withdrawals and whole-service
  /// withdrawals leaves the registry answering as a plain map from thread to
  /// service does, in a table small enough that services share buckets.
  func testTheRegistryAgreesWithAMapUnderRandomParksAndWithdrawals() {
    let ids = KoidSource()
    let fixture = WaiterFixture(ids: ids)
    let services = Services(ids: ids, count: 7)
    let ends = (0..<services.count).map { services.end($0, fixture) }
    let capacity = 12
    let threads = 20
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    for thread in 1...threads {
      XCTAssertTrue(cpu.create(id: UInt64(thread), qos: 5))
      XCTAssertTrue(cpu.wake(UInt64(thread), now: 0))
    }
    let storage = slots(capacity)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    var model: [UInt64: Int] = [:]
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next(_ bound: Int) -> Int {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      return Int(seed % UInt64(bound))
    }
    for step in 0..<40_000 {
      let now = UInt64(step)
      let service = next(ends.count)
      switch next(8) {
      case 0..<5:
        let thread = cpu.select(now: now)
        guard thread != 0 else { break }
        let room = model.count < capacity
        XCTAssertEqual(
          waiters.receive(
            service: ends[service], pair: fixture.pair, into: fixture.serverArea, cpu: &cpu,
            now: now), room)
        if room { model[thread] = service }
      case 5..<7:
        let thread = UInt64(1 + next(threads))
        XCTAssertEqual(waiters.withdraw(thread: thread, cpu: &cpu, now: now), model[thread] != nil)
        model[thread] = nil
      default:
        let held = model.filter { $0.value == service }
        XCTAssertEqual(
          waiters.withdrawAll(service: ends[service], pair: fixture.pair, cpu: &cpu, now: now),
          UInt32(held.count))
        for thread in held.keys { model[thread] = nil }
      }
      XCTAssertEqual(waiters.count, model.count)
      for index in ends.indices {
        XCTAssertEqual(waiters.waiting(for: ends[index]), model.values.contains(index))
      }
    }
    for thread in model.keys { XCTAssertTrue(waiters.withdraw(thread: thread, cpu: &cpu, now: 0)) }
    XCTAssertEqual(waiters.count, 0)
  }

  /// Nanoseconds per 32 lookups of one service, half with its receiver parked
  /// and half without, while the service sharing its bucket has `pool` receivers parked.
  private func measure(pool: Int, threads: Int) -> Double {
    let ids = KoidSource()
    let fixture = WaiterFixture(ids: ids)
    let capacity = threads + 8
    // Service 0 has the pool; find a second service in its bucket.
    let services = Services(ids: ids, count: 40 * capacity)
    let heavy = services.end(0, fixture)
    let home = fixedBucket(heavy.service, slots: capacity)
    guard let beside = (1..<services.count).first(where: {
      fixedBucket(services.end($0, fixture).service, slots: capacity) == home
    }) else {
      XCTFail("no service shares the bucket")
      return .infinity
    }
    let light = services.end(beside, fixture)
    var cpu = DirectSwitchHarness(now: 0, identity: 1)
    // The measured thread is created first; the harness finds it at once.
    XCTAssertTrue(cpu.create(id: 1, qos: 5))
    for thread in 0..<threads { XCTAssertTrue(cpu.create(id: UInt64(100 + thread), qos: 5)) }
    let storage = slots(capacity)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<DirectSwitchHarness>(slots: storage)!
    for thread in 0..<pool {
      XCTAssertTrue(cpu.wake(UInt64(100 + thread), now: 0))
      XCTAssertEqual(cpu.select(now: 0), UInt64(100 + thread))
      XCTAssertTrue(
        waiters.receive(
          service: heavy, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 0))
    }
    XCTAssertTrue(cpu.wake(1, now: 0))
    // Only the registry's lookups are timed: the harness scheduler's own
    // cost depends on how many threads it holds.
    // The figure is the fastest batch: a preemption on the shared host only
    // adds time.
    let rounds = 1_000
    let batch = 100
    var found = 0
    var elapsed: UInt64 = 0
    var best = UInt64.max
    func nanoseconds() -> UInt64 {
      var clock = timespec()
      clock_gettime(CLOCK_MONOTONIC, &clock)
      return UInt64(clock.tv_sec) &* 1_000_000_000 &+ UInt64(clock.tv_nsec)
    }
    for round in 0..<rounds {
      guard cpu.select(now: 1) == 1,
        waiters.receive(
          service: light, pair: fixture.pair, into: fixture.serverArea, cpu: &cpu, now: 1)
      else { return .infinity }
      var start = nanoseconds()
      for _ in 0..<16 where waiters.waiting(for: light) { found += 1 }
      elapsed += nanoseconds() - start
      guard waiters.withdraw(thread: 1, cpu: &cpu, now: 1) else { return .infinity }
      start = nanoseconds()
      for _ in 0..<16 where waiters.waiting(for: light) { found += 1 }
      elapsed += nanoseconds() - start
      if (round + 1) % batch == 0 {
        best = min(best, elapsed)
        elapsed = 0
      }
    }
    XCTAssertEqual(found, rounds * 16)
    XCTAssertEqual(waiters.count, pool)
    return Double(best) / Double(batch)
  }

  func testCostDoesNotGrowWithThePoolOfAServiceInTheSameBucket() {
    // Alternating runs, the fastest of each: a busy host slows whole runs.
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measure(pool: 1, threads: 2_048))
      large = min(large, measure(pool: 2_048, threads: 2_048))
    }
    print("ServiceWaiters beside a pool of 1: \(small) ns, of 2048: \(large) ns")
    XCTAssertLessThan(large, max(small * 3, 5_000))
  }
}
