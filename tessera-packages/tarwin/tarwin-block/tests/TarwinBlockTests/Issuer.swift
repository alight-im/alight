import TarwinBlock
import TarwinBlockWire
import XCTest

/// Section 20.2: a command is queued at the class of the thread that issued
/// it, never above its job's I/O ceiling.
final class IssuerTests: XCTestCase {
  /// Urgency as the scheduler ranks it: a Deadline command leaves before an
  /// interactive one, and so on down.
  private func urgency(_ qos: IoQos) -> Int { 7 - Int(qos.rawValue) }

  func testAMoreUrgentThreadIssuesAtNoLowerClassAndTheCeilingBoundsIt() {
    for ceiling in UInt8(0)...8 {
      var last = -1
      for thread in UInt8(0)...8 {
        let issued = urgency(IoQos(threadQos: thread, ioCeiling: ceiling))
        XCTAssertGreaterThanOrEqual(issued, last)
        XCTAssertLessThanOrEqual(issued, urgency(IoQos(threadQos: 255, ioCeiling: ceiling)))
        XCTAssertLessThanOrEqual(issued, urgency(IoQos(threadQos: thread, ioCeiling: 255)))
        last = issued
      }
    }
    // The six thread classes are six distinct I/O classes when uncapped.
    XCTAssertEqual(Set((UInt8(0)...5).map { IoQos(threadQos: $0, ioCeiling: 255) }).count, 6)
  }

  func testAThreadsClassDecidesWhichOfTwoQueuedCommandsLeavesFirst() throws {
    let slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: 8)
    for index in slots.indices { (slots.baseAddress! + index).initialize(to: BlockSlot()) }
    defer { slots.deallocate() }
    let limits = try XCTUnwrap(
      BlockLimits(
        capacity: 1024, blockBytes: 512, maxVectors: 1, flush: true, fua: false, discard: false,
        zero: false, readOnly: false))
    var queue = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 8, depth: 1, slots: slots)!
    func command(_ lba: UInt64, thread: UInt8, ceiling: UInt8) -> BlockCommand {
      BlockCommand(
        op: .read, lba: lba, blocks: 1, qos: IoQos(threadQos: thread, ioCeiling: ceiling), queue: 0)
    }
    // A utility thread first, then an interactive thread whose job is capped
    // at Background, then an interactive thread under no cap.
    let utility = queue.enqueue(command(0, thread: 1, ceiling: 5))
    let capped = queue.enqueue(command(8, thread: 4, ceiling: 0))
    let interactive = queue.enqueue(command(16, thread: 4, ceiling: 5))
    XCTAssertEqual(queue.dispatch(0), interactive)
    XCTAssertTrue(queue.complete(0, queue.epoch, interactive))
    XCTAssertEqual(queue.dispatch(0), utility)
    XCTAssertTrue(queue.complete(0, queue.epoch, utility))
    XCTAssertEqual(queue.dispatch(0), capped)
  }
}
