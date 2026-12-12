import TarwinNetIPv6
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

  func testControlBodyWritesAndReadsItsExactInlinePrefix() {
    var body = MpControlBody()
    XCTAssertTrue(body.write { writer in
      writer.append(0x31) && writer.append(7) && writer.append(word: 443)
    })
    XCTAssertEqual(body.count, 4)
    XCTAssertEqual(body.withBytes { $0.count }, 4)
    XCTAssertEqual(body.withBytes { $0[0] }, 0x31)
    XCTAssertEqual(body.withBytes { $0[1] }, 7)
    XCTAssertEqual(body.withBytes { $0[2] }, 1)
    XCTAssertEqual(body.withBytes { $0[3] }, 0xbb)
    var full = MpControlBody()
    XCTAssertTrue(full.write { writer in writer.append(zeros: MpControlBody.capacity) })
    XCTAssertFalse(full.append(1))
    XCTAssertEqual(full.count, MpControlBody.capacity)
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
      var inline: [UInt8] = []
      XCTAssertNotNil(queue.peek())
      queue.peek()?.withBytes { body in
        var index = 0
        while index < body.count {
          inline.append(body[index])
          index += 1
        }
      }
      XCTAssertEqual(inline, first)
      XCTAssertEqual(queue.count, 2)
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
