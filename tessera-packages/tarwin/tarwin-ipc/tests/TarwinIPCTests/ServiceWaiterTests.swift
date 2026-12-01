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

  init() {
    let ids = KoidSource()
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

private func emptyMessage() -> ServiceMessage {
  ServiceMessage(
    bytes: UnsafeRawBufferPointer(start: nil, count: 0),
    names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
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

    [UInt8](repeating: 21, count: 129).withUnsafeBytes { bytes in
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
      message: emptyMessage(), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() })
    else { return XCTFail("registered waiter was not reused") }
    XCTAssertEqual(waiters.count, 0)
    XCTAssertFalse(waiters.waiting(for: fixture.service))
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertTrue(
      call.reply(
        transaction: 7, channel: fixture.pair, now: 3, cpu: &cpu, message: emptyMessage(),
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
      message: emptyMessage(), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() })
    else { return XCTFail() }
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 2)
    XCTAssertTrue(
      call.reply(
        transaction: 11, channel: fixture.pair, now: 2, cpu: &cpu, message: emptyMessage(),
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
      message: emptyMessage(), replyTo: fixture.clientArea,
      sender: &fixture.sender, receiver: &fixture.receiver,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    switch submission {
    case .direct(var call):
      XCTAssertNil(fixture.pair.peek(at: .b))
      XCTAssertTrue(
        call.reply(
          transaction: 12, channel: fixture.pair, now: 2, cpu: &cpu, message: emptyMessage(),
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
    [UInt8](repeating: 44, count: 129).withUnsafeBytes { bytes in
      let submission = waiters.submitCall(
        service: fixture.service, pair: &fixture.pair, from: .a,
        transaction: 13, deadline: .max, now: 1, cpu: &cpu,
        message: ServiceMessage(
          bytes: bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0)),
        replyTo: fixture.clientArea, sender: &fixture.sender, receiver: &fixture.receiver,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
      if case .queued = submission {} else { XCTFail("oversized message was not queued") }
    }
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
      message: emptyMessage(), replyTo: fixture.clientArea,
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
}
