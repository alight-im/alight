import XCTest

@testable import TarwinNet

/// Fixed-memory multipath control queues: ordering, exact event contents,
/// deduplicated echo publication and full-memory refusal.
final class MpControlTests: XCTestCase {
  private func withControl<R>(
    capacity: Int, _ body: (MpControlQueue) throws -> R
  ) rethrows -> R {
    var words = [UInt64](repeating: 0, count: MpControlQueue.storageWords(capacity: capacity)!)
    return try words.withUnsafeMutableBufferPointer {
      try body(MpControlQueue(formatting: $0, capacity: capacity)!)
    }
  }

  private func withEcho<R>(
    capacity: Int, _ body: (MpAddressEchoQueue) throws -> R
  ) rethrows -> R {
    var words = [UInt64](repeating: 0, count: MpAddressEchoQueue.storageWords(capacity: capacity)!)
    return try words.withUnsafeMutableBufferPointer {
      try body(MpAddressEchoQueue(formatting: $0, capacity: capacity)!)
    }
  }

  func testControlEventsRoundTripInWireOrderAcrossKinds() {
    var removed = MpRemoveAddr()
    XCTAssertTrue(removed.append(9))
    XCTAssertTrue(removed.append(3))
    let events = [
      MpControlEvent.addressAdded(
        id: 7, address: NetAddress(v6High: 0x2001_0db8, low: 5), port: 443, echo: true),
      .priority(backup: true),
      .subflowReset(id: 44, transient: true, reason: 6),
      .fastClose,
      .fail,
      .addressRemoved(removed),
    ]
    withControl(capacity: events.count) { queue in
      for event in events { XCTAssertTrue(queue.append(event)) }
      XCTAssertTrue(queue.isFull)
      for event in events { XCTAssertEqual(queue.take(), event) }
      XCTAssertNil(queue.take())
    }
  }

  func testControlQueueFullRefusesAndReleasedSlotIsReused() {
    withControl(capacity: 2) { queue in
      XCTAssertTrue(queue.append(.priority(backup: false)))
      XCTAssertTrue(queue.append(.fail))
      XCTAssertFalse(queue.append(.fastClose))
      XCTAssertEqual(queue.count, 2)
      XCTAssertEqual(queue.take(), .priority(backup: false))
      XCTAssertTrue(queue.append(.fastClose))
      XCTAssertEqual(queue.take(), .fail)
      XCTAssertEqual(queue.take(), .fastClose)
      XCTAssertNil(queue.take())
    }
  }

  func testEchoQueueDeduplicatesKeepsOrderAndPublishesBeforeDropping() {
    let first: [UInt8] = [0x31, 7, 1, 2, 3, 4]
    let second: [UInt8] = [0x31, 8, 5, 6, 7, 8]
    withEcho(capacity: 2) { queue in
      XCTAssertTrue(first.withUnsafeBytes { queue.append(PacketBytes($0)) })
      XCTAssertTrue(second.withUnsafeBytes { queue.append(PacketBytes($0)) })
      XCTAssertTrue(first.withUnsafeBytes { queue.append(PacketBytes($0)) })
      XCTAssertEqual(queue.count, 2)

      var room = [UInt8](repeating: 0, count: MpAddressEchoQueue.bodyLimit)
      let emitted = room.withUnsafeMutableBytes { raw -> [UInt8] in
        var writer = PacketWriter(raw)
        XCTAssertTrue(queue.peek(into: &writer))
        return Array(writer.written.base)
      }
      XCTAssertEqual(emitted, first)
      queue.dropFirst()
      room.withUnsafeMutableBytes { raw in
        var writer = PacketWriter(raw)
        XCTAssertTrue(queue.peek(into: &writer))
        XCTAssertEqual(Array(writer.written.base), second)
      }
      queue.dropFirst()
      XCTAssertFalse(room.withUnsafeMutableBytes { raw in
        var writer = PacketWriter(raw)
        return queue.peek(into: &writer)
      })
    }
  }

  func testEchoQueueFullRefusesDistinctObligation() {
    withEcho(capacity: 1) { queue in
      XCTAssertTrue(([1, 2] as [UInt8]).withUnsafeBytes { queue.append(PacketBytes($0)) })
      XCTAssertFalse(([1, 3] as [UInt8]).withUnsafeBytes { queue.append(PacketBytes($0)) })
      XCTAssertTrue(([1, 2] as [UInt8]).withUnsafeBytes { queue.append(PacketBytes($0)) })
      queue.dropFirst()
      XCTAssertTrue(([1, 3] as [UInt8]).withUnsafeBytes { queue.append(PacketBytes($0)) })
    }
  }
}
