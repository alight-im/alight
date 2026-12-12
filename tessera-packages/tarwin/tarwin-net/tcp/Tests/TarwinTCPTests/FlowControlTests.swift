@testable import TarwinTCP
import XCTest

/// Send buffering and receive reassembly flow control in owner memory:
/// exact sequence-keyed retention, wraparound, overlap conflict evidence,
/// RFC 1122 receiver silly-window avoidance and SACK block production.
final class TcpFlowControlTests: XCTestCase {
  private final class Memory {
    let bytes: UnsafeMutableRawBufferPointer
    let bits: UnsafeMutableBufferPointer<UInt64>
    init(capacity: Int) {
      bytes = .allocate(byteCount: capacity, alignment: 8)
      bits = .allocate(capacity: (capacity + 63) / 64)
    }
    deinit {
      bytes.deallocate()
      bits.deallocate()
    }
  }

  private func sendBuffer(
    _ memory: Memory, first: UInt32 = 1000
  ) -> TcpSendBuffer {
    TcpSendBuffer(bytes: memory.bytes, firstSequence: TcpSequenceNumber(first))!
  }

  private func window(
    _ memory: Memory, first: UInt32 = 1000, sws: Int = 536
  ) -> TcpReassemblyWindow {
    TcpReassemblyWindow(
      bytes: memory.bytes, bits: memory.bits, receiveNext: TcpSequenceNumber(first),
      sillyWindowAvoidanceUnit: sws)!
  }

  private func payload(_ count: Int, from start: UInt8 = 0) -> [UInt8] {
    (0..<count).map { start &+ UInt8(truncatingIfNeeded: $0) }
  }

  private func insert(
    _ window: inout TcpReassemblyWindow, at sequence: UInt32, _ bytes: [UInt8]
  ) -> TcpReassemblyInsert {
    bytes.withUnsafeBufferPointer {
      window.insert(sequence: TcpSequenceNumber(sequence), payload: $0)
    }
  }

  // MARK: - TcpSendBuffer

  func testSendBufferRequiresPowerOfTwoMemory() {
    let memory = Memory(capacity: 1024)
    var odd = [UInt8](repeating: 0, count: 1000)
    let refused = odd.withUnsafeMutableBytes {
      TcpSendBuffer(bytes: $0, firstSequence: TcpSequenceNumber(0))
    }
    XCTAssertNil(refused)
    XCTAssertNotNil(sendBuffer(memory))
    _ = memory
  }

  func testAppendAssignsExactSequenceAndStopsAtCapacity() {
    let memory = Memory(capacity: 16)
    var buffer = sendBuffer(memory)
    let accepted = payload(20).withUnsafeBufferPointer { buffer.append($0) }
    XCTAssertEqual(accepted, 16)
    XCTAssertEqual(buffer.count, 16)
    XCTAssertEqual(buffer.remaining, 0)
    XCTAssertEqual(buffer.endSequence, TcpSequenceNumber(1016))
    _ = memory
  }

  func testCopyRetiresOnlyExactRetainedRanges() {
    let memory = Memory(capacity: 16)
    var buffer = sendBuffer(memory)
    _ = payload(8).withUnsafeBufferPointer { buffer.append($0) }
    var output = [UInt8](repeating: 0, count: 8)
    let copied = output.withUnsafeMutableBufferPointer {
      buffer.copy(
        range: TcpSequenceRange(start: TcpSequenceNumber(1002), length: 4), into: $0)
    }
    XCTAssertTrue(copied)
    XCTAssertEqual(Array(output.prefix(4)), Array(payload(8)[2..<6]))
    // Ahead of the retained end is not copyable.
    let ahead = output.withUnsafeMutableBufferPointer {
      buffer.copy(
        range: TcpSequenceRange(start: TcpSequenceNumber(1006), length: 4), into: $0)
    }
    XCTAssertFalse(ahead)
    _ = memory
  }

  func testDiscardThroughRetiresAndRefusesProtocolErrors() {
    let memory = Memory(capacity: 16)
    var buffer = sendBuffer(memory)
    _ = payload(8).withUnsafeBufferPointer { buffer.append($0) }
    XCTAssertEqual(buffer.discardThrough(TcpSequenceNumber(1005)), 5)
    XCTAssertEqual(buffer.count, 3)
    XCTAssertEqual(buffer.firstSequence, TcpSequenceNumber(1005))
    // Acknowledging beyond the accepted end retires nothing.
    XCTAssertEqual(buffer.discardThrough(TcpSequenceNumber(1100)), 0)
    XCTAssertEqual(buffer.count, 3)
    // Acknowledging what is already gone retires nothing.
    XCTAssertEqual(buffer.discardThrough(TcpSequenceNumber(1002)), 0)
    // Already-discarded bytes are no longer copyable.
    var output = [UInt8](repeating: 0, count: 2)
    XCTAssertFalse(
      output.withUnsafeMutableBufferPointer {
        buffer.copy(range: TcpSequenceRange(start: TcpSequenceNumber(1005 - 2), length: 2), into: $0)
      })
    _ = memory
  }

  func testPiecesWrapTheRingInTwoContiguousParts() {
    let memory = Memory(capacity: 8)
    var buffer = sendBuffer(memory)
    _ = payload(6).withUnsafeBufferPointer { buffer.append($0) }
    _ = buffer.discardThrough(TcpSequenceNumber(1004))
    // Ring positions 6,7 are free again: appending four bytes wraps.
    _ = payload(4, from: 0xf0).withUnsafeBufferPointer { buffer.append($0) }
    XCTAssertEqual(buffer.count, 6)
    guard
      let pieces = buffer.pieces(
        range: TcpSequenceRange(start: TcpSequenceNumber(1004), length: 6))
    else { return XCTFail("a retained range lends its pieces") }
    XCTAssertEqual(pieces.first.count + pieces.second.count, 6)
    // The wrap means both pieces carry bytes.
    XCTAssertGreaterThan(pieces.first.count, 0)
    XCTAssertGreaterThan(pieces.second.count, 0)
    var reassembled: [UInt8] = []
    reassembled += Array(pieces.first)
    reassembled += Array(pieces.second)
    // Bytes 1004...1005 are the retained tail of the first write, then the
    // wrapped second write.
    XCTAssertEqual(reassembled, [4, 5, 0xf0, 0xf1, 0xf2, 0xf3])
    // A range outside retained space lends nothing.
    XCTAssertNil(
      buffer.pieces(range: TcpSequenceRange(start: TcpSequenceNumber(990), length: 2)))
    _ = memory
  }

  // MARK: - TcpReassemblyWindow

  func testInOrderArrivalAdvancesTheProtocolEdge() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    let result = insert(&window, at: 1000, payload(100))
    XCTAssertEqual(result.newlyReceivedBytes, 100)
    XCTAssertEqual(result.duplicateBytes, 0)
    XCTAssertFalse(result.conflictingOverlap)
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1100))
    XCTAssertEqual(window.occupancy, 100)
    // Arrival never advances the advertised right edge.
    XCTAssertEqual(window.receiveRightEdge, TcpSequenceNumber(1000 + 1024))
    _ = memory
  }

  func testOutOfOrderArrivalHoldsTheEdgeAndSacksTheRun() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    let result = insert(&window, at: 1100, payload(100))
    XCTAssertEqual(result.newlyReceivedBytes, 100)
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1000))
    XCTAssertTrue(window.hasOutOfOrderBytes)
    XCTAssertEqual(window.outOfOrderBytes, 100)
    let sacks = window.sackBlocks()
    XCTAssertEqual(sacks.count, 1)
    XCTAssertEqual(
      sacks[0], TcpSequenceRange(start: TcpSequenceNumber(1100), length: 100))
    // Filling the gap merges the run invisibly into the contiguous edge.
    let gap = insert(&window, at: 1000, payload(100))
    XCTAssertEqual(gap.newlyReceivedBytes, 100)
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1200))
    XCTAssertFalse(window.hasOutOfOrderBytes)
    XCTAssertEqual(window.sackBlocks().count, 0)
    _ = memory
  }

  func testExactDuplicateIsNotAConflict() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    // Only out-of-order bytes reach the bit comparison: retransmissions
    // behind RCV.NXT clip at the left edge before it.
    _ = insert(&window, at: 1100, payload(64))
    let duplicate = insert(&window, at: 1100, payload(64))
    XCTAssertEqual(duplicate.newlyReceivedBytes, 0)
    XCTAssertEqual(duplicate.duplicateBytes, 64)
    XCTAssertFalse(duplicate.conflictingOverlap)
    _ = memory
  }

  func testRetransmissionBehindTheEdgeClipsWithoutTouchingMemory() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(64))
    let duplicate = insert(&window, at: 1000, payload(64))
    XCTAssertEqual(duplicate.clippedBytes, 64)
    XCTAssertEqual(duplicate.duplicateBytes, 0)
    XCTAssertEqual(duplicate.newlyReceivedBytes, 0)
    XCTAssertEqual(window.occupancy, 64)
    _ = memory
  }

  func testInconsistentOverlapIsExplicitEvidence() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1100, payload(64))
    var conflicting = payload(64)
    conflicting[10] ^= 0xff
    let result = insert(&window, at: 1100, conflicting)
    XCTAssertTrue(result.conflictingOverlap)
    XCTAssertEqual(result.duplicateBytes, 64)
    XCTAssertEqual(result.newlyReceivedBytes, 0)
    _ = memory
  }

  func testLeadingDuplicateClipDoesNotHideALaterHole() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(100))
    // Read the contiguous bytes so the window has occupants behind the
    // edge, then retransmit spanning received space into a hole beyond it.
    var out = [UInt8](repeating: 0, count: 100)
    XCTAssertEqual(out.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }, 100)
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1100))
    // A retransmission of 1000...1200 must accept the hole at 1100...1200
    // even though its first hundred bytes clip as duplicates of read data.
    let spanning = insert(&window, at: 1000, payload(200))
    XCTAssertEqual(spanning.clippedBytes, 100)
    XCTAssertEqual(spanning.duplicateBytes, 0)
    XCTAssertEqual(spanning.newlyReceivedBytes, 100)
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1200))
    _ = memory
  }

  func testArrivalBeyondTheRightEdgeClips() {
    let memory = Memory(capacity: 256)
    var window = window(memory)
    // The window covers 1000...1256; bytes past 1256 cannot be admitted.
    let result = insert(&window, at: 1240, payload(32))
    XCTAssertEqual(result.newlyReceivedBytes, 16)
    XCTAssertEqual(result.clippedBytes, 16)
    _ = memory
  }

  func testTakeContiguousStopsAtGapsAndKeepsTheProtocolEdge() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(50))
    _ = insert(&window, at: 1100, payload(50))
    var out = [UInt8](repeating: 0, count: 200)
    let taken = out.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }
    XCTAssertEqual(taken, 50)
    XCTAssertEqual(Array(out.prefix(50)), payload(50))
    // The read edge moved; the protocol edge did not.
    XCTAssertEqual(window.readNext, TcpSequenceNumber(1050))
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1050))
    XCTAssertEqual(window.occupancy, 50)
    // The out-of-order run remains reported.
    XCTAssertEqual(window.sackBlocks().count, 1)
    _ = memory
  }

  func testSmallReadsWithholdTheRightEdgeUntilTheIncrement() {
    // Capacity 1024, SWS unit 536: the threshold is min(536, 512) = 512.
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(900))
    XCTAssertEqual(window.advertisedWindow, 124)
    var out = [UInt8](repeating: 0, count: 900)
    // Reading fewer bytes than the threshold must not reopen the window.
    var small = [UInt8](repeating: 0, count: 100)
    XCTAssertEqual(small.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }, 100)
    XCTAssertEqual(window.advertisedWindow, 124)
    // Accumulated freed memory crossing the threshold reopens it at once.
    var rest = [UInt8](repeating: 0, count: 500)
    XCTAssertEqual(rest.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }, 500)
    XCTAssertGreaterThan(window.advertisedWindow, 124)
    XCTAssertEqual(window.receiveRightEdge, window.receiveNext + window.freeBytes)
    _ = memory
    _ = out
  }

  func testAcceptSequenceUnitConsumesNoMemory() {
    let memory = Memory(capacity: 256)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(10))
    window.acceptSequenceUnit()
    XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1011))
    XCTAssertEqual(window.occupancy, 10)
    _ = memory
  }

  func testUnreadContiguousDataProducesNoPhantomSackBlocks() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    // Contiguous arrival the application has not read: the presence bits
    // remain set below RCV.NXT, but they are connection history, not
    // out-of-order evidence, and no block may name sequence numbers the
    // peer has not sent.
    _ = insert(&window, at: 1000, payload(900))
    XCTAssertEqual(window.sackBlocks().count, 0)
    XCTAssertFalse(window.hasOutOfOrderBytes)
    _ = memory
  }

  func testSackBlocksReportOnlyTheGenuineRunBesideUnreadData() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1000, payload(100))
    _ = insert(&window, at: 1200, payload(100))
    // Unread contiguous bytes occupy 1000...1099 below the edge; the
    // out-of-order run at 1200...1299 is the one block the wire form may
    // carry, at exactly its own sequence numbers.
    let sacks = window.sackBlocks()
    XCTAssertEqual(sacks.count, 1)
    XCTAssertEqual(
      sacks[0], TcpSequenceRange(start: TcpSequenceNumber(1200), length: 100))
    _ = memory
  }

  func testSackBlocksReportUpToFourRunsInOrder() {
    let memory = Memory(capacity: 2048)
    var window = window(memory)
    // Five disjoint out-of-order runs; the wire form carries four.
    for run in 0..<5 {
      _ = insert(&window, at: 1000 + UInt32(100 + run * 200), payload(50))
    }
    let sacks = window.sackBlocks()
    XCTAssertEqual(sacks.count, 4)
    XCTAssertEqual(
      sacks[0], TcpSequenceRange(start: TcpSequenceNumber(1100), length: 50))
    XCTAssertEqual(
      sacks[1], TcpSequenceRange(start: TcpSequenceNumber(1300), length: 50))
    _ = memory
  }

  func testReadsAfterReorderingDeliverInSequence() {
    let memory = Memory(capacity: 1024)
    var window = window(memory)
    _ = insert(&window, at: 1100, payload(100, from: 100))
    _ = insert(&window, at: 1000, payload(100))
    var out = [UInt8](repeating: 0, count: 200)
    let taken = out.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }
    XCTAssertEqual(taken, 200)
    XCTAssertEqual(Array(out.prefix(100)), payload(100))
    XCTAssertEqual(Array(out.suffix(100)), payload(100, from: 100))
    _ = memory
  }
}
