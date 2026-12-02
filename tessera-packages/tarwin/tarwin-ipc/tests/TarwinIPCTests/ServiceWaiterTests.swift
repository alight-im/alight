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

}
