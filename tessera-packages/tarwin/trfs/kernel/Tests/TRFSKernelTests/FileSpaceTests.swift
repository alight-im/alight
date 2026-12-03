import TRFS
import TRFSKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import XCTest

final class FileSpaceTests: XCTestCase {
  func testADestroyedObjectsSlotIsReusedOnlyAfterTheGracePeriod() {
    let host = Host(objects: 2)
    let a = host.file(10), b = host.file(11)
    XCTAssertNotEqual(a.koid, b.koid)
    XCTAssertEqual(a.object, 10)
    XCTAssertEqual(host.files.pointee.liveCount, 2)
    XCTAssertNil(
      host.files.pointee.create(
        kind: TarwinKind.file, ownerJob: 1, volume: 1, mount: 1, object: 12, rights: 4))
    host.close(a)
    XCTAssertEqual(host.files.pointee.liveCount, 1)
    // Retired, not free: a reader of the epoch may still hold the header.
    XCTAssertNil(
      host.files.pointee.create(
        kind: TarwinKind.file, ownerJob: 1, volume: 1, mount: 1, object: 12, rights: 4))
    XCTAssertEqual(host.reclaimAll(), 1)
    let c = host.file(12)
    XCTAssertEqual(c.slot, a.slot)
    XCTAssertNotEqual(c.koid, a.koid)
    XCTAssertEqual(host.files.pointee.retiredCount, 0)
  }

  func testOnlyTheNamespaceResourceAuthorizesMinting() {
    let host = Host(objects: 1)
    XCTAssertTrue(host.files.pointee.authorizesNamespace(host.namespace))
    XCTAssertFalse(host.files.pointee.authorizesNamespace(host.other))
  }

  func testAHeaderOutsideTheSpaceIsNotItsObject() {
    let host = Host(objects: 1)
    XCTAssertNil(host.files.pointee.view(host.namespace))
    XCTAssertFalse(host.files.pointee.destroy(host.namespace) { _, _ in })
  }

  private func reservation(_ ports: inout OnePort, object: UInt64, key: UInt64) -> IoReservation? {
    IoReservation(port: OnePort.koid, object: object, key: key, kind: 3, ports: &ports)
  }

  /// Completions the port holds, as (key, error).
  private func completions(_ ports: inout OnePort) -> [(UInt64, UInt32)] {
    var out: [(UInt64, UInt32)] = []
    while let packet = ports.port.take() { out.append((packet.key, packet.error)) }
    return out
  }

  func testAConflictingLockWaitsAndIsGrantedByTheUnlock() {
    let host = Host(objects: 4)
    var ports = host.port()
    let a = host.file(10), b = host.file(10)
    var none: IoReservation? = nil
    XCTAssertEqual(
      host.files.pointee.lock(a, offset: 0, length: 100, mode: .exclusive, reservation: &none),
      .acquired)
    var waiting = reservation(&ports, object: b.koid, key: 5)
    XCTAssertEqual(
      host.files.pointee.lock(b, offset: 50, length: 10, mode: .shared, reservation: &waiting),
      .waiting)
    if waiting != nil { XCTFail("the space keeps the completion it owes") }
    XCTAssertTrue(completions(&ports).isEmpty)
    var done: [UInt32] = []
    let unlocked = host.files.pointee.unlock(a, offset: 0, length: 100) { r, code in
      done.append(code)
      r.finish(at: 0, ports: &ports) {
        var p = PortPacket()
        p.error = code
        return p
      }
    }
    XCTAssertEqual(unlocked, .ok)
    XCTAssertEqual(done, [0])
    let seen = completions(&ports)
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.0, 5)
    XCTAssertEqual(seen.first?.1, 0)
    // b now holds the range: a third file's exclusive request conflicts.
    let c = host.file(10)
    var third = reservation(&ports, object: c.koid, key: 6)
    XCTAssertEqual(
      host.files.pointee.lock(c, offset: 55, length: 1, mode: .exclusive, reservation: &third),
      .waiting)
    XCTAssertEqual(ports.retained, 1)
  }

  func testClosingAFileReleasesItsLocksAndEndsItsOwnWaits() {
    let host = Host(objects: 4)
    var ports = host.port()
    let a = host.file(10), b = host.file(10), c = host.file(10)
    var none: IoReservation? = nil
    XCTAssertEqual(
      host.files.pointee.lock(a, offset: 0, length: 0, mode: .exclusive, reservation: &none),
      .acquired)
    var forB = reservation(&ports, object: b.koid, key: 1)
    var forC = reservation(&ports, object: c.koid, key: 2)
    XCTAssertEqual(
      host.files.pointee.lock(b, offset: 0, length: 8, mode: .exclusive, reservation: &forB),
      .waiting)
    XCTAssertEqual(
      host.files.pointee.lock(c, offset: 100, length: 8, mode: .exclusive, reservation: &forC),
      .waiting)
    var ended: [UInt32] = []
    func post(_ r: consuming IoReservation, _ code: UInt32) {
      ended.append(code)
      r.finish(at: 0, ports: &ports) { PortPacket() }
    }
    // b goes away while waiting: its wait ends cancelled, a keeps the lock.
    host.close(b, finish: post)
    XCTAssertEqual(ended, [26])
    // a goes away: its lock is released and c is granted.
    host.close(a, finish: post)
    XCTAssertEqual(ended, [26, 0])
    XCTAssertEqual(ports.retained, 0)
    // The table went back to the pool with the last user.
    host.close(c, finish: post)
    for object in 20..<24 as Range<UInt64> {
      let f = host.reclaimAll() >= 0 ? host.file(object) : host.file(object)
      XCTAssertEqual(
        host.files.pointee.lock(f, offset: 0, length: 1, mode: .exclusive, reservation: &none),
        .acquired)
      host.close(f, finish: post)
    }
  }

  func testCancellingAWaitingLockCompletesItCancelledAndLeavesTheHolder() {
    let host = Host(objects: 4)
    var ports = host.port()
    let a = host.file(10), b = host.file(10)
    var none: IoReservation? = nil
    _ = host.files.pointee.lock(a, offset: 0, length: 4, mode: .exclusive, reservation: &none)
    var operation: PortOperation? = nil
    var waiting = reservation(&ports, object: b.koid, key: 9)
    XCTAssertEqual(
      host.files.pointee.lock(b, offset: 0, length: 4, mode: .exclusive, reservation: &waiting),
      .waiting)
    _ = ports.port.cancel(key: 9) { operation = $0 }
    var codes: [UInt32] = []
    XCTAssertTrue(
      host.files.pointee.cancelLock(source: b.koid, port: OnePort.koid, operation: operation!) {
        r, code in
        codes.append(code)
        r.finish(at: 0, ports: &ports) { PortPacket() }
      })
    XCTAssertEqual(codes, [26])
    XCTAssertFalse(
      host.files.pointee.cancelLock(source: b.koid, port: OnePort.koid, operation: operation!) {
        _, _ in XCTFail("nothing waits")
      })
    // The holder is untouched: b still cannot take the range at once.
    var again = reservation(&ports, object: b.koid, key: 10)
    XCTAssertEqual(
      host.files.pointee.lock(b, offset: 0, length: 4, mode: .shared, reservation: &again),
      .waiting)
  }

  func testAnEventReachesTheWatchesOfItsNodeAndRaisesReadable() {
    let host = Host(objects: 4)
    let onDirectory = host.watch(5, mask: TrfsWatchMask.created)
    let elsewhere = host.watch(6, mask: TrfsWatchMask.created)
    let otherMount = host.watch(5, mask: TrfsWatchMask.created, mount: 2)
    var notified: [UInt64] = []
    let name = Array("new".utf8)
    name.withUnsafeBufferPointer { name in
      host.files.pointee.post(
        volume: 1, mount: 1, object: 5, event: TrfsWatchMask.created, node: 40, cookie: 0,
        name: name, recursiveOnly: false
      ) { notified.append($0.pointee.koid) }
    }
    XCTAssertEqual(notified, [onDirectory.koid])
    let header = host.files.pointee.header(of: onDirectory.slot)
    XCTAssertEqual(header.pointee.signals & TarwinSignal.readable, TarwinSignal.readable)
    XCTAssertEqual(host.files.pointee.header(of: elsewhere.slot).pointee.signals, 0)
    XCTAssertEqual(host.files.pointee.header(of: otherMount.slot).pointee.signals, 0)

    guard case .bytes(let bytes) = host.files.pointee.drain(onDirectory, limit: 256, notify: { _ in })
    else { return XCTFail("no event") }
    // WatchEvent: nodeId at 8, name at 16 (LibTessera §13.3).
    XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self), 40)
    XCTAssertEqual(Array(bytes[16..<19]), name)
    // The staging area is the reader's until it ends the read.
    guard case .busy = host.files.pointee.drain(onDirectory, limit: 256, notify: { _ in }) else {
      return XCTFail("second reader admitted")
    }
    host.files.pointee.finishDrain(onDirectory, delivered: true) { _ in }
    XCTAssertEqual(header.pointee.signals & TarwinSignal.readable, 0)
    guard case .empty = host.files.pointee.drain(onDirectory, limit: 256, notify: { _ in }) else {
      return XCTFail("event repeated")
    }
  }

  func testEventsThatNeverReachedTheReaderBecomeAnOverrun() {
    let host = Host(objects: 2)
    let watch = host.watch(5, mask: TrfsWatchMask.deleted)
    UnsafeBufferPointer<UInt8>(start: nil, count: 0).withMemoryRebound(to: UInt8.self) { name in
      host.files.pointee.post(
        volume: 1, mount: 1, object: 5, event: TrfsWatchMask.deleted, node: 41, cookie: 0,
        name: name, recursiveOnly: false
      ) { _ in }
    }
    guard case .bytes = host.files.pointee.drain(watch, limit: 256, notify: { _ in }) else {
      return XCTFail("no event")
    }
    host.files.pointee.finishDrain(watch, delivered: false) { _ in }
    let header = host.files.pointee.header(of: watch.slot)
    XCTAssertEqual(header.pointee.signals & TarwinSignal.overrun, TarwinSignal.overrun)
    guard case .overrun = host.files.pointee.drain(watch, limit: 256, notify: { _ in }) else {
      return XCTFail("overrun not reported")
    }
    guard case .empty = host.files.pointee.drain(watch, limit: 256, notify: { _ in }) else {
      return XCTFail("overrun reported twice")
    }
    XCTAssertEqual(header.pointee.signals & TarwinSignal.overrun, 0)
  }

  func testOnlyRecursiveWatchesOfTheMountTakeASubtreeEventOrOverflow() {
    let host = Host(objects: 4)
    let flat = host.watch(5, mask: TrfsWatchMask.modified)
    let deep = host.watch(5, mask: TrfsWatchMask.modified | TrfsWatchMask.recursive)
    XCTAssertEqual(host.files.pointee.recursiveCount, 1)
    var notified: [UInt64] = []
    UnsafeBufferPointer<UInt8>(start: nil, count: 0).withMemoryRebound(to: UInt8.self) { name in
      host.files.pointee.post(
        volume: 1, mount: 1, object: 5, event: TrfsWatchMask.modified, node: 90, cookie: 0,
        name: name, recursiveOnly: true
      ) { notified.append($0.pointee.koid) }
    }
    XCTAssertEqual(notified, [deep.koid])
    notified = []
    host.files.pointee.overflowRecursive(volume: 1, mount: 2) { notified.append($0.pointee.koid) }
    XCTAssertEqual(notified, [])
    host.files.pointee.overflowRecursive(volume: 1, mount: 1) { notified.append($0.pointee.koid) }
    XCTAssertEqual(notified, [deep.koid])
    XCTAssertEqual(host.files.pointee.header(of: flat.slot).pointee.signals, 0)
    host.close(deep)
    XCTAssertEqual(host.files.pointee.recursiveCount, 0)
    // The queue went back with the watch.
    XCTAssertEqual(host.reclaimAll(), 1)
    _ = host.watch(7, mask: TrfsWatchMask.created)
    _ = host.watch(8, mask: TrfsWatchMask.created)
    _ = host.watch(9, mask: TrfsWatchMask.created)
    XCTAssertEqual(host.files.pointee.takeWatch(), -1)
  }
}
