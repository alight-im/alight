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
    ports.releasePort(first.koid)
    XCTAssertTrue(space.state.destroyed.isEmpty, "the open handle still owns the first port")
    XCTAssertTrue(ports.retainPort(second.koid))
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

}
