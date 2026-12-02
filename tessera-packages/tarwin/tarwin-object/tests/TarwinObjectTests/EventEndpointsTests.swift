import XCTest

@testable import TarwinObject

private func eventObject(
  _ source: borrowing KoidSource, kind: UInt32
) -> UnsafeMutablePointer<ObjectHeader> {
  let p = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  p.initialize(to: ObjectHeader(
    source: source, ownerJob: 1, kind: kind,
    maximumRights: EventEndpoints.initialRights)!)
  return p
}

private func destroyEventObject(_ p: UnsafeMutablePointer<ObjectHeader>) {
  p.deinitialize(count: 1)
  p.deallocate()
}

final class EventEndpointsTests: XCTestCase {
  func testPairPublicationFailureIsAtomic() {
    let ids = KoidSource()
    let first = eventObject(ids, kind: TarwinKind.eventPair)
    let second = eventObject(ids, kind: TarwinKind.eventPair)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: cells, salt: 17)!
    defer {
      cells.deinitialize()
      cells.deallocate()
      destroyEventObject(first)
      destroyEventObject(second)
    }
    guard var record = EventEndpoints(first: .init(first), second: .init(second)) else {
      return XCTFail("valid pair rejected")
    }
    XCTAssertEqual(record.publish(initial: 0, in: &table).status, .limit)
    XCTAssertEqual(table.count, 0)
    XCTAssertEqual(first.pointee.signals, 0)
    XCTAssertEqual(second.pointee.signals, 0)
    XCTAssertEqual(first.pointee.release(), .destroy)
    XCTAssertEqual(second.pointee.release(), .destroy)

    let large = eventObject(ids, kind: TarwinKind.eventPair)
    let other = eventObject(ids, kind: TarwinKind.eventPair)
    defer {
      destroyEventObject(large)
      destroyEventObject(other)
    }
    guard var invalid = EventEndpoints(first: .init(large), second: .init(other)) else {
      return XCTFail("valid pair rejected")
    }
    XCTAssertEqual(invalid.publish(initial: 1, in: &table).status, .invalidMask)
    XCTAssertEqual(table.count, 0)
    XCTAssertEqual(large.pointee.release(), .destroy)
    XCTAssertEqual(other.pointee.release(), .destroy)
  }

  func testPairSignalsCrossToPeerAndPeerClosePublishesOnce() {
    let ids = KoidSource()
    let first = eventObject(ids, kind: TarwinKind.eventPair)
    let second = eventObject(ids, kind: TarwinKind.eventPair)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
    var table = HandleTable(storage: cells, salt: 17)!
    var notifications = 0
    defer {
      table.drain { _ in }
      cells.deinitialize()
      cells.deallocate()
      destroyEventObject(first)
      destroyEventObject(second)
    }
    guard var record = EventEndpoints(first: .init(first), second: .init(second)) else {
      return XCTFail("valid pair rejected")
    }
    let names = record.publish(initial: 0, in: &table)
    guard names.status == .ok else { return XCTFail("pair publication failed") }
    XCTAssertEqual(first.pointee.release(), .stillLive)
    XCTAssertEqual(second.pointee.release(), .stillLive)

    func notify(_: UnsafePointer<ObjectHeader>) { notifications += 1 }
    XCTAssertEqual(
      record.signal(
        name: names.first, set: 1 << 24, clear: 0, in: table, notify: notify), .ok)
    XCTAssertEqual(first.pointee.signals, 0)
    XCTAssertEqual(second.pointee.signals, 1 << 24)
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(
      record.signal(
        name: names.first, set: 1 << 24, clear: 0, in: table, notify: notify), .ok)
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(
      record.signal(
        name: names.first, set: 0, clear: 1 << 24, in: table, notify: notify), .ok)
    XCTAssertEqual(second.pointee.signals, 0)
    XCTAssertEqual(notifications, 2)
    XCTAssertEqual(
      record.signal(
        name: names.first, set: TarwinSignal.readable, clear: 0, in: table, notify: notify),
      .invalidMask)

    let narrowedRights = EventEndpoints.initialRights & ~TarwinRights.signal
    guard case .installed(let narrowed) = table.derive(
      names.first, rights: narrowedRights, duplicate: true)
    else { return XCTFail("narrowing duplicate failed") }
    XCTAssertEqual(
      record.signal(name: narrowed, set: 1 << 24, clear: 0, in: table, notify: notify), .denied)
    XCTAssertTrue(table.close(narrowed) { _ in XCTFail("narrowed handle owns the object") })

    XCTAssertTrue(table.close(names.first) { h in XCTAssertEqual(h, .init(first)) })
    record.destroy(.init(first), notify: notify)
    XCTAssertEqual(second.pointee.signals, TarwinSignal.peerClosed)
    XCTAssertEqual(notifications, 3)
    record.destroy(.init(first), notify: notify)
    XCTAssertEqual(notifications, 3)
    XCTAssertEqual(
      record.signal(
        name: names.second, set: 1 << 24, clear: 0, in: table, notify: notify), .peerClosed)
    XCTAssertTrue(table.close(names.second) { h in XCTAssertEqual(h, .init(second)) })
    record.destroy(.init(second), notify: notify)
    XCTAssertEqual(notifications, 3)
  }

  func testPeerCloseFollowsLastHandleRatherThanObjectDestruction() {
    let ids = KoidSource()
    let first = eventObject(ids, kind: TarwinKind.eventPair)
    let second = eventObject(ids, kind: TarwinKind.eventPair)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: cells, salt: 17)!
    var notifications = 0
    defer {
      table.drain { _ in }
      cells.deinitialize()
      cells.deallocate()
      destroyEventObject(first)
      destroyEventObject(second)
    }
    guard var record = EventEndpoints(first: .init(first), second: .init(second)) else {
      return XCTFail("valid pair rejected")
    }
    let names = record.publish(initial: 0, in: &table)
    guard names.status == .ok else { return XCTFail("pair publication failed") }
    XCTAssertEqual(first.pointee.release(), .stillLive)
    XCTAssertEqual(second.pointee.release(), .stillLive)

    // An in-flight operation or kernel reference may outlive the endpoint's
    // last closeable handle. That reference must not postpone PEER_CLOSED:
    // the endpoint lifecycle is capability ownership, not object storage reuse.
    XCTAssertTrue(first.pointee.retainIfLive())
    let close = table.closeDetailed(names.first, retire: { _ in
      XCTFail("the kernel reference keeps the object live")
    })
    XCTAssertTrue(close.closed)
    XCTAssertTrue(close.lastHandle)
    XCTAssertEqual(close.koid, first.pointee.koid)
    XCTAssertFalse(first.pointee.released)
    XCTAssertEqual(second.pointee.signals, 0)

    func notify(_: UnsafePointer<ObjectHeader>) { notifications += 1 }
    XCTAssertTrue(record.lastHandleClosed(koid: close.koid, notify: notify))
    XCTAssertEqual(second.pointee.signals, TarwinSignal.peerClosed)
    XCTAssertEqual(notifications, 1)
    XCTAssertTrue(record.lastHandleClosed(koid: first.pointee.koid, notify: notify))
    XCTAssertEqual(notifications, 1)
    XCTAssertFalse(record.lastHandleClosed(koid: UInt64.max, notify: notify))
    XCTAssertEqual(
      record.signal(
        name: names.second, set: 1 << 24, clear: 0, in: table, notify: notify), .peerClosed)

    XCTAssertEqual(first.pointee.release(), .destroy)
    record.destroy(.init(first), notify: notify)
    XCTAssertEqual(notifications, 1)
    XCTAssertTrue(table.close(names.second) { _ in })
  }

  func testStandaloneEventPublishesInitialMaskAndRights() {
    let ids = KoidSource()
    let event = eventObject(ids, kind: TarwinKind.event)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: cells, salt: 17)!
    defer {
      table.drain { _ in }
      cells.deinitialize()
      cells.deallocate()
      destroyEventObject(event)
    }
    guard var record = EventEndpoints(first: .init(event)) else {
      return XCTFail("valid event rejected")
    }
    let initial = TarwinSignal.signaled | (1 << 31)
    let names = record.publish(initial: initial, in: &table)
    guard names.status == .ok else { return XCTFail("event publication failed") }
    XCTAssertEqual(names.second, 0)
    XCTAssertEqual(event.pointee.signals, initial)
    guard case .found(let pin) = table.reader.pinWithinEpoch(
      names.first, kind: TarwinKind.event, need: EventEndpoints.initialRights)
    else { return XCTFail("published rights missing") }
    XCTAssertEqual(pin.rights, EventEndpoints.initialRights)
    pin.drop { _ in XCTFail("table owns the published event") }
    XCTAssertEqual(event.pointee.release(), .stillLive)
    var notifications = 0
    XCTAssertTrue(table.close(names.first) { h in XCTAssertEqual(h, .init(event)) })
    record.destroy(.init(event)) { _ in notifications += 1 }
    XCTAssertEqual(notifications, 0)
  }
}
