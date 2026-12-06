import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import TarwinDevice
import TarwinIoCompletion
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import XCTest

@testable import TarwinBlockKernel

private final class KernelPortFakeMachine: BlockKernelPortMachine {
  var events: [PortQueueEvent] = []
  var wakes: [(port: UInt64, count: Int)] = []
  func blockPortCPU() -> Int { 0 }
  func blockPortEvent(_ header: UnsafePointer<ObjectHeader>, _ event: PortQueueEvent) {
    events.append(event)
  }
  func wakeBlockPort(_ port: UInt64, count: Int) {
    wakes.append((port, count))
  }

}

private final class KernelPortFakeRecord {
  let header: UnsafeMutablePointer<ObjectHeader>
  let port: UnsafeMutablePointer<CompletionPort>
  let storage: UnsafeMutableBufferPointer<PortSlot>
  var open = true

  init?(koidSource: borrowing KoidSource) {
    storage = .allocate(capacity: 4)
    header = .allocate(capacity: 1)
    port = .allocate(capacity: 1)
    guard let object = ObjectHeader(source: koidSource, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff),
      let completion = CompletionPort(storage: storage)
    else {
      storage.deallocate()
      header.deallocate()
      port.deallocate()
      return nil
    }
    header.initialize(to: object)
    port.initialize(to: completion)
  }

  var koid: UInt64 { header.pointee.koid }

  @discardableResult
  func close() -> ReleaseAction {
    guard open else { return .alreadyReleased }
    open = false
    port.pointee.close()
    // The closeable handle's object reference goes with the close. A block
    // retention, if one exists, is then what keeps the header alive.
    return header.pointee.release()
  }

  deinit {
    port.deinitialize(count: 1)
    port.deallocate()
    header.deinitialize(count: 1)
    header.deallocate()
    storage.deinitialize()
    storage.deallocate()
  }

}

private final class KernelPortFakeSpaceState {
  var records: [KernelPortFakeRecord] = []
  var destroyed: [UInt64] = []
}

private struct KernelPortFakeSpace: BlockKernelPortSpace {
  let state = KernelPortFakeSpaceState()

  func makePort(koidSource: borrowing KoidSource) -> KernelPortFakeRecord? {
    guard let record = KernelPortFakeRecord(koidSource: koidSource) else { return nil }
    state.records.append(record)
    return record
  }

  func withOpenPort<R>(
    koid: UInt64, cpu: Int, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> R? {
    guard let record = state.records.first(where: { $0.koid == koid && $0.open }) else { return nil }
    return body(UnsafePointer(record.header))
  }

  func withRetainedPort<R>(
    _ header: UnsafePointer<ObjectHeader>, event: (PortQueueEvent) -> Void,
    _ body: (inout CompletionPort) -> R
  ) -> R? {
    guard let record = state.records.first(where: { $0.header == UnsafeMutablePointer(mutating: header) })
    else { return nil }
    return body(&record.port.pointee)
  }

  func destroyPort(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    state.destroyed.append(header.pointee.koid)
    return true
  }

}

private struct KernelPortExecutionContext: BlockQosExecutionContext {
  let effectiveClass: UInt8
  let process: UInt64

  mutating func executionReport() -> BlockQosExecutionReport? {
    BlockQosExecutionReport(effectiveClass: effectiveClass, process: process)
  }
}

private func initializedBlockSlots(_ count: Int) -> UnsafeMutableBufferPointer<BlockSlot> {
  let slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
  for index in slots.indices { slots.baseAddress!.advanced(by: index).initialize(to: BlockSlot()) }
  return slots
}

private func initializedCeilingStorage(
  _ count: Int
) -> (UnsafeMutableBufferPointer<BlockQosCeilingSlot>, UnsafeMutableBufferPointer<Int32>) {
  let slots = UnsafeMutableBufferPointer<BlockQosCeilingSlot>.allocate(capacity: count)
  slots.initialize(repeating: BlockQosCeilingSlot())
  let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
  buckets.initialize(repeating: -1)
  return (slots, buckets)
}

final class KernelPortsTests: XCTestCase {
  private func fakeSpace() -> UnsafeMutablePointer<KernelPortFakeSpace> {
    let pointer = UnsafeMutablePointer<KernelPortFakeSpace>.allocate(capacity: 1)
    pointer.initialize(to: KernelPortFakeSpace())
    return pointer
  }

  private func releaseFakeSpace(_ pointer: UnsafeMutablePointer<KernelPortFakeSpace>) {
    pointer.deinitialize(count: 1)
    pointer.deallocate()
  }

  private func adapterStorage(
    _ slots: Int, _ buckets: Int
  ) -> (UnsafeMutableBufferPointer<BlockKernelPortSlot>, UnsafeMutableBufferPointer<Int32>) {
    let slotStorage = UnsafeMutableBufferPointer<BlockKernelPortSlot>.allocate(capacity: slots)
    let bucketStorage = UnsafeMutableBufferPointer<Int32>.allocate(capacity: buckets)
    return (slotStorage, bucketStorage)
  }

  /// A narrow bucket table can turn every retained-port lookup into a chain
  /// whose length follows the number of outstanding block operations. The
  /// adapter refuses that composition instead of inheriting the scan behind a
  /// fixed-capacity facade.
  func testAdapterRejectsBucketsNarrowerThanSlots() {
    let spacePointer = fakeSpace()
    defer { releaseFakeSpace(spacePointer) }
    let machine = KernelPortFakeMachine()
    let (slotStorage, bucketStorage) = adapterStorage(2, 1)
    defer {
      slotStorage.deallocate()
      bucketStorage.deallocate()
    }
    if case .some = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine,
      slots: slotStorage, buckets: bucketStorage)
    {
      XCTFail("narrow bucket storage must not initialize an adapter")
    }
  }

  func testRetainedPortSurvivesCloseForOutstandingWorkButRefusesNewWork() {
    let spacePointer = UnsafeMutablePointer<KernelPortFakeSpace>.allocate(capacity: 1)
    spacePointer.initialize(to: KernelPortFakeSpace())
    defer {
      spacePointer.deinitialize(count: 1)
      spacePointer.deallocate()
    }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (slotStorage, bucketStorage) = adapterStorage(2, 4)
    defer {
      slotStorage.deallocate()
      bucketStorage.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: slotStorage, buckets: bucketStorage)
    else { return XCTFail("adapter storage rejected") }

    XCTAssertTrue(ports.retainPort(record.koid))
    XCTAssertEqual(ports.count, 1)
    var visitedWhileOpen = false
    ports.withLockedPort(record.koid) { _ in visitedWhileOpen = true }
    XCTAssertTrue(visitedWhileOpen)

    XCTAssertEqual(record.close(), .stillLive)
    XCTAssertFalse(ports.retainPort(record.koid), "a closed port must not accept new work")
    var visitedAfterClose = false
    var closedAfterClose = false
    ports.withLockedPort(record.koid) {
      visitedAfterClose = true
      closedAfterClose = $0.closed
    }
    XCTAssertTrue(visitedAfterClose)
    XCTAssertTrue(closedAfterClose)

    ports.releasePort(record.koid)
    XCTAssertEqual(ports.count, 0)
    XCTAssertEqual(space.state.destroyed, [record.koid])
    ports.withLockedPort(record.koid) { _ in XCTFail("released port was visited") }
  }

  func testRetentionCapacityFailsClosedAndReuseDoesNotDropTheWrongReference() {
    let spacePointer = UnsafeMutablePointer<KernelPortFakeSpace>.allocate(capacity: 1)
    spacePointer.initialize(to: KernelPortFakeSpace())
    defer {
      spacePointer.deinitialize(count: 1)
      spacePointer.deallocate()
    }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let first = space.makePort(koidSource: ids), let second = space.makePort(koidSource: ids) else {
      return XCTFail("fake ports rejected")
    }
    let machine = KernelPortFakeMachine()
    let (slotStorage, bucketStorage) = adapterStorage(1, 4)
    defer {
      slotStorage.deallocate()
      bucketStorage.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: slotStorage, buckets: bucketStorage)
    else { return XCTFail("adapter storage rejected") }

    XCTAssertTrue(ports.retainPort(first.koid))
    XCTAssertFalse(ports.retainPort(second.koid))
    XCTAssertTrue(ports.didOverflow)
    ports.releasePort(first.koid)
    XCTAssertTrue(space.state.destroyed.isEmpty, "the open handle still owns the first port")
    XCTAssertTrue(ports.retainPort(second.koid))
    XCTAssertTrue(ports.didOverflow, "reuse must not erase undersized-composition evidence")
    XCTAssertFalse(ports.retainPort(first.koid))
    XCTAssertEqual(second.close(), .stillLive)
    ports.releasePort(second.koid)
    XCTAssertEqual(space.state.destroyed, [second.koid])
    XCTAssertEqual(first.close(), .destroy)
  }

  func testIoReservationUsesTheExactRetainedPortAndWakesThroughTheMachine() {
    let spacePointer = UnsafeMutablePointer<KernelPortFakeSpace>.allocate(capacity: 1)
    spacePointer.initialize(to: KernelPortFakeSpace())
    defer {
      spacePointer.deinitialize(count: 1)
      spacePointer.deallocate()
    }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (slotStorage, bucketStorage) = adapterStorage(2, 4)
    defer {
      slotStorage.deallocate()
      bucketStorage.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: slotStorage, buckets: bucketStorage)
    else { return XCTFail("adapter storage rejected") }

    guard let reservation = IoReservation(
      port: record.koid, object: 99, key: 77, kind: 3, ports: &ports)
    else { return XCTFail("reservation rejected") }
    var packetKey: UInt64 = 0
    reservation.finish(at: 10, ports: &ports) {
      var packet = PortPacket()
      packet.key = 77
      packetKey = packet.key
      return packet
    }
    XCTAssertEqual(packetKey, 77)
    XCTAssertEqual(ports.count, 0)
    XCTAssertEqual(machine.wakes.map(\.port), [record.koid])
    XCTAssertEqual(record.close(), .destroy)
  }


  func testFinishAfterCloseVisitsNoPacketButReleasesTheExactObject() {
    let spacePointer = fakeSpace()
    defer { releaseFakeSpace(spacePointer) }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (slotStorage, bucketStorage) = adapterStorage(2, 4)
    defer {
      slotStorage.deallocate()
      bucketStorage.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: slotStorage, buckets: bucketStorage)
    else { return XCTFail("adapter storage rejected") }

    guard let reservation = IoReservation(
      port: record.koid, object: 99, key: 77, kind: 3, ports: &ports)
    else { return XCTFail("reservation rejected") }
    XCTAssertEqual(record.close(), .stillLive)
    var resultRan = false
    reservation.finish(at: 10, ports: &ports) {
      resultRan = true
      return PortPacket()
    }
    XCTAssertFalse(resultRan)
    XCTAssertEqual(ports.count, 0)
    XCTAssertEqual(space.state.destroyed, [record.koid])
  }

  /// The production kernel port provider is the `IoPorts` half of the
  /// completion-port QoS boundary: the authenticated class is stamped before
  /// the reservation, reaches the driver wire unchanged, and the terminal
  /// packet comes back through the exact retained port object.
  func testQosStampedSubmissionPublishesAndCompletesThroughTheKernelPort() {
    let spacePointer = fakeSpace()
    defer { releaseFakeSpace(spacePointer) }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (portSlots, portBuckets) = adapterStorage(2, 4)
    let queueSlots = initializedBlockSlots(8)
    let (ceilingSlots, ceilingBuckets) = initializedCeilingStorage(4)
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      portSlots.deallocate()
      portBuckets.deallocate()
      queueSlots.deinitialize()
      queueSlots.deallocate()
      ceilingSlots.deinitialize()
      ceilingSlots.deallocate()
      ceilingBuckets.deinitialize()
      ceilingBuckets.deallocate()
      ringMemory.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: portSlots, buckets: portBuckets)
    else { return XCTFail("adapter storage rejected") }
    guard let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false),
      var queue = PortBlockQueue(limits: limits, queueCount: 1, depth: 4, slots: queueSlots),
      let ceilings = BlockQosProcessCeilings(slots: ceilingSlots, buckets: ceilingBuckets),
      let mapping = IoRingMapping(initializing: ringMemory, count: 64, stride: 64),
      var requestWriter = mapping.endpoint(completion: false, producer: true),
      var requestReader = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("fixture storage rejected") }
    var threading = BlockQosProcessThreading(
      context: KernelPortExecutionContext(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))

    let submitted = BlockQosSubmission.stamped(
      &queue,
      BlockCommand(op: .read, lba: 0, blocks: 1, qos: .background, queue: 0),
      requested: .deadline, object: 9, key: 11, port: record.koid,
      ports: &ports, threading: &threading)
    guard let id = submitted, id != 0 else { return XCTFail("stamped submission rejected") }
    XCTAssertEqual(ports.count, 1)

    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: 16, vectors: 1) },
      ring: &requestWriter)
    else { return XCTFail("stamped command did not publish") }
    var wireRecord = RingRecord()
    guard case .transferred = requestReader.pop(into: &wireRecord),
      let wire = BlockRequest(record: wireRecord, epoch: queue.epoch, queue: 0)
    else { return XCTFail("published request did not decode") }
    XCTAssertEqual(wire.id, id)
    XCTAssertEqual(wire.qos, .utility, "the client's deadline request may not raise the job ceiling")

    let reply = BlockCompletion(id: id, epoch: queue.epoch, queue: 0, status: .ok).record()
    XCTAssertEqual(queue.receive(queue: 0, record: reply), id)
    XCTAssertEqual(
      queue.release(id: id, at: 33, ports: &ports) { retiring in retiring == id }, true)
    XCTAssertEqual(ports.count, 0)
    let packet = record.port.pointee.take()
    XCTAssertEqual(packet?.key, 11)
    XCTAssertEqual(packet?.result0, 512)
    XCTAssertEqual(machine.wakes.map(\.port), [record.koid])
    XCTAssertEqual(record.close(), .destroy)
  }

  /// Operation-handle teardown reaches exactly the mediated block operation
  /// whose reservation carries that owner, even when another tenant's work is
  /// queued beside it on the same kernel port. The cancelled operation never
  /// reaches the driver wire, its credit still finishes as a cancellation
  /// after backend retirement, and the surviving owner's operation keeps its
  /// stamped class and successful completion path.
  func testQosStampedOwnerCancellationSelectsExactlyThatOwnersKernelPortOperation() {
    let spacePointer = fakeSpace()
    defer { releaseFakeSpace(spacePointer) }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (portSlots, portBuckets) = adapterStorage(3, 4)
    let queueSlots = initializedBlockSlots(8)
    let (ceilingSlots, ceilingBuckets) = initializedCeilingStorage(4)
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      portSlots.deallocate()
      portBuckets.deallocate()
      queueSlots.deinitialize()
      queueSlots.deallocate()
      ceilingSlots.deinitialize()
      ceilingSlots.deallocate()
      ceilingBuckets.deinitialize()
      ceilingBuckets.deallocate()
      ringMemory.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: portSlots, buckets: portBuckets)
    else { return XCTFail("adapter storage rejected") }
    guard let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false),
      var queue = PortBlockQueue(limits: limits, queueCount: 1, depth: 4, slots: queueSlots),
      let ceilings = BlockQosProcessCeilings(slots: ceilingSlots, buckets: ceilingBuckets),
      let mapping = IoRingMapping(initializing: ringMemory, count: 64, stride: 64),
      var requestWriter = mapping.endpoint(completion: false, producer: true),
      var requestReader = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("fixture storage rejected") }
    var threading = BlockQosProcessThreading(
      context: KernelPortExecutionContext(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))
    guard let cancelledOwner = OperationHandle(process: 44, name: 91),
      let survivingOwner = OperationHandle(process: 44, name: 92)
    else { return XCTFail("operation-handle fixture rejected") }

    let cancelledSubmission = BlockQosSubmission.stamped(
      &queue,
      BlockCommand(op: .read, lba: 0, blocks: 1, qos: .background, queue: 0),
      requested: .deadline, object: 9, key: 11, owner: cancelledOwner, port: record.koid,
      ports: &ports, threading: &threading)
    let survivingSubmission = BlockQosSubmission.stamped(
      &queue,
      BlockCommand(op: .read, lba: 1, blocks: 1, qos: .background, queue: 0),
      requested: .deadline, object: 10, key: 22, owner: survivingOwner, port: record.koid,
      ports: &ports, threading: &threading)
    guard let cancelledID = cancelledSubmission, cancelledID != 0,
      let survivingID = survivingSubmission, survivingID != 0
    else { return XCTFail("stamped owner submissions rejected") }
    XCTAssertEqual(ports.count, 1)

    var cancellation: PortOperation?
    XCTAssertEqual(record.port.pointee.cancel(owner: cancelledOwner) { cancellation = $0 }, 1)
    guard let token = cancellation else { return XCTFail("owner cancellation named no operation") }
    XCTAssertEqual(token.attachment, cancelledID)
    XCTAssertEqual(queue.cancel(port: record.koid, operation: token), cancelledID)
    XCTAssertEqual(
      queue.releaseTerminal(at: 30, ports: &ports) { retiring in retiring == cancelledID },
      .released(cancelledID))
    XCTAssertEqual(ports.count, 1)
    let cancelledPacket = record.port.pointee.take()
    XCTAssertEqual(cancelledPacket?.key, 11)
    XCTAssertEqual(cancelledPacket?.result0, 0)
    XCTAssertNotEqual(cancelledPacket?.error, 0)

    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: 16, vectors: 1) },
      ring: &requestWriter)
    else { return XCTFail("surviving command did not publish") }
    var wireRecord = RingRecord()
    guard case .transferred = requestReader.pop(into: &wireRecord),
      let wire = BlockRequest(record: wireRecord, epoch: queue.epoch, queue: 0)
    else { return XCTFail("published request did not decode") }
    XCTAssertEqual(wire.id, survivingID)
    XCTAssertEqual(wire.lba, 1)
    XCTAssertEqual(wire.qos, .utility)
    var extraRecord = RingRecord()
    if case .transferred = requestReader.pop(into: &extraRecord) {
      XCTFail("the cancelled operation reached the driver wire")
    }

    let reply = BlockCompletion(id: survivingID, epoch: queue.epoch, queue: 0, status: .ok).record()
    XCTAssertEqual(queue.receive(queue: 0, record: reply), survivingID)
    XCTAssertEqual(
      queue.releaseTerminal(at: 33, ports: &ports) { retiring in retiring == survivingID },
      .released(survivingID))
    XCTAssertEqual(ports.count, 0)
    let survivingPacket = record.port.pointee.take()
    XCTAssertEqual(survivingPacket?.key, 22)
    XCTAssertEqual(survivingPacket?.result0, 512)
    XCTAssertEqual(record.close(), .destroy)
  }

  /// Enforcement is decided once, at submission: a driver restart replays
  /// exactly the stamped command, so the wire class of the replay is the
  /// authenticated class of the original submission — never the client's
  /// request byte and never a restamped answer from a later machine state.
  /// The replay keeps the one port credit the operation was reserved with,
  /// a reply of the dead driver's epoch is not a completion, and the
  /// operation still finishes through the exact retained port object.
  func testQosStampedReplayKeepsTheEnforcedClassAcrossDriverRestart() {
    let spacePointer = fakeSpace()
    defer { releaseFakeSpace(spacePointer) }
    let space = spacePointer.pointee
    let ids = KoidSource()
    guard let record = space.makePort(koidSource: ids) else { return XCTFail("fake port rejected") }
    let machine = KernelPortFakeMachine()
    let (portSlots, portBuckets) = adapterStorage(2, 4)
    let queueSlots = initializedBlockSlots(8)
    let (ceilingSlots, ceilingBuckets) = initializedCeilingStorage(4)
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      portSlots.deallocate()
      portBuckets.deallocate()
      queueSlots.deinitialize()
      queueSlots.deallocate()
      ceilingSlots.deinitialize()
      ceilingSlots.deallocate()
      ceilingBuckets.deinitialize()
      ceilingBuckets.deallocate()
      ringMemory.deallocate()
    }
    guard var ports = BlockKernelPorts(
      space: UnsafePointer(spacePointer), machine: machine, slots: portSlots, buckets: portBuckets)
    else { return XCTFail("adapter storage rejected") }
    guard let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false),
      var queue = PortBlockQueue(limits: limits, queueCount: 1, depth: 4, slots: queueSlots),
      let ceilings = BlockQosProcessCeilings(slots: ceilingSlots, buckets: ceilingBuckets),
      let mapping = IoRingMapping(initializing: ringMemory, count: 64, stride: 64),
      var requestWriter = mapping.endpoint(completion: false, producer: true),
      var requestReader = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("fixture storage rejected") }
    var threading = BlockQosProcessThreading(
      context: KernelPortExecutionContext(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))

    let submitted = BlockQosSubmission.stamped(
      &queue,
      BlockCommand(op: .read, lba: 4, blocks: 2, qos: .background, queue: 0),
      requested: .deadline, object: 9, key: 11, port: record.koid,
      ports: &ports, threading: &threading)
    guard let id = submitted, id != 0 else { return XCTFail("stamped submission rejected") }
    let firstEpoch = queue.epoch

    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: 16, vectors: 1) },
      ring: &requestWriter)
    else { return XCTFail("stamped command did not publish") }
    var firstRecord = RingRecord()
    guard case .transferred = requestReader.pop(into: &firstRecord),
      let firstWire = BlockRequest(record: firstRecord, epoch: firstEpoch, queue: 0)
    else { return XCTFail("published request did not decode") }
    XCTAssertEqual(firstWire.id, id)
    XCTAssertEqual(firstWire.qos, .utility)

    queue.stop()
    XCTAssertTrue(queue.recover(removed: false) { true })
    XCTAssertNotEqual(queue.epoch, firstEpoch)
    XCTAssertEqual(ports.count, 1, "replay must not reserve a second port credit")

    let staleReply = BlockCompletion(id: id, epoch: firstEpoch, queue: 0, status: .ok).record()
    XCTAssertNil(queue.receive(queue: 0, record: staleReply))

    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: 16, vectors: 1) },
      ring: &requestWriter)
    else { return XCTFail("replay did not publish") }
    var replayRecord = RingRecord()
    guard case .transferred = requestReader.pop(into: &replayRecord),
      let replay = BlockRequest(record: replayRecord, epoch: queue.epoch, queue: 0)
    else { return XCTFail("replayed request did not decode") }
    XCTAssertEqual(replay.id, id)
    XCTAssertEqual(replay.lba, 4)
    XCTAssertEqual(replay.blocks, 2)
    XCTAssertEqual(replay.qos, .utility, "replay carries the enforced class, byte-exactly")
    var extraRecord = RingRecord()
    if case .transferred = requestReader.pop(into: &extraRecord) {
      XCTFail("restart republished work the driver never accepted")
    }

    let reply = BlockCompletion(id: id, epoch: queue.epoch, queue: 0, status: .ok).record()
    XCTAssertEqual(queue.receive(queue: 0, record: reply), id)
    XCTAssertEqual(
      queue.release(id: id, at: 41, ports: &ports) { retiring in retiring == id }, true)
    XCTAssertEqual(ports.count, 0)
    let packet = record.port.pointee.take()
    XCTAssertEqual(packet?.key, 11)
    XCTAssertEqual(packet?.result0, 1024)
    XCTAssertEqual(machine.wakes.map(\.port), [record.koid])
    XCTAssertEqual(record.close(), .destroy)
  }

}
