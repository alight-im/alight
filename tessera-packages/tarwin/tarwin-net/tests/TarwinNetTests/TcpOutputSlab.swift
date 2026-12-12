import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The connection's not yet transmitted payload on fixed slab storage
/// (NET-107): the send budget never grows past the memory made at
/// creation, a referenced write is refused when every range record is
/// taken, and a withdrawal that owes more memory than the fixed byte ring
/// has is refused rather than silently lost. Ordinary queued payload
/// behaves exactly as it did over growing storage.
final class TcpOutputSlabTests: XCTestCase {
  /// Established connection, large peer window, no timestamps — mirror of
  /// the options harness.
  private func opened() -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    return c
  }

  func testBudgetMovesInsideFixedMemoryButNeverPastIt() {
    var c = opened()
    XCTAssertTrue(c.setSendBufferLimit(TcpConnection.outputByteCapacity))
    XCTAssertFalse(c.setSendBufferLimit(TcpConnection.outputByteCapacity + 1))
    XCTAssertEqual(c.sendBufferLimit, TcpConnection.outputByteCapacity)
    // Shrinking and regrowing inside the memory move freely, and the
    // grown budget honestly admits payload again.
    XCTAssertTrue(c.setSendBufferLimit(100))
    func emit(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(
      c.writeBuffered([UInt8](repeating: 3, count: 500)[...], at: 2, emit: emit), 100)
    XCTAssertTrue(c.setSendBufferLimit(TcpConnection.outputByteCapacity))
    XCTAssertEqual(
      c.writeBuffered([UInt8](repeating: 3, count: 500)[...], at: 3, emit: emit), 500)
  }

  func testReferencedWriteRefusedWhileEveryRecordIsTaken() {
    var c = opened()
    // Small-segment avoidance would hold one-byte ranges behind the first
    // flight; the refusal being tested is independent of it.
    c.corkSmallWrites = false
    var sources = 0
    while true {
      sources += 1
      guard
        c.enqueueReferencedOutput(
          TcpReference(source: UInt64(sources), offset: 0, count: 1),
          release: { _, _ in }, at: 10)
      else { break }
    }
    // The ring took exactly its records and the refused source was never
    // held: nothing committed, which is what lets the caller copy instead.
    XCTAssertEqual(sources - 1, TcpConnectionLayout.referenceRecords)
    XCTAssertEqual(c.heldReferenceCount, TcpConnectionLayout.referenceRecords)
    // Consumption into flights frees the records, so the refusal is
    // backpressure and not a permanent condition.
    XCTAssertTrue(c.pump(at: 11) { _ in true })
    XCTAssertTrue(
      c.enqueueReferencedOutput(
        TcpReference(source: UInt64(sources), offset: 0, count: 1),
        release: { _, _ in }, at: 12))
  }

  func testWithdrawnSourceBytesAreOwnedAndEmittedExactly() {
    var c = opened()
    c.corkSmallWrites = false
    func pattern(_ i: Int) -> UInt8 { UInt8(truncatingIfNeeded: i &* 7 &+ 3) }
    var outcomes: [Bool] = []
    XCTAssertTrue(
      c.enqueueReferencedOutput(
        TcpReference(source: 5, offset: 100, count: 300),
        release: { source, delivered in
          XCTAssertEqual(source, 5)
          outcomes.append(delivered)
        }, at: 10))
    // The sender withdraws before anything drains: perfectly readable
    // memory, small enough for the fixed ring.
    XCTAssertTrue(
      c.adoptReferences(5) { offset, room in
        for i in 0..<room.count { room[i] = pattern(offset + i) }
        return true
      })
    XCTAssertEqual(outcomes, [false])
    // What was pinned is now kernel-owned payload, emitted byte for byte.
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      payloads.append(Array(segment.payload))
      return true
    }
    XCTAssertTrue(c.pump(at: 11, emit: emit))
    XCTAssertEqual(payloads, [(100..<400).map(pattern)])
  }

  func testWithdrawalOwingMoreThanFixedMemoryIsRefusedNotLost() {
    var c = opened()
    // A referenced range needs only admission room, not memory: the pin
    // is the sender's own. This one is larger than the whole byte ring.
    XCTAssertTrue(
      c.enqueueReferencedOutput(
        TcpReference(source: 9, offset: 0, count: TcpConnection.outputByteCapacity + 1),
        release: { _, _ in }, at: 10))
    // Withdrawing it owes real memory the fixed ring does not have. The
    // answer is false — the caller resets the connection — and never a
    // silent truncation of committed sequence space.
    XCTAssertFalse(c.adoptReferences(9) { _, _ in true })
    // The source is still held: the connection reports it exactly once,
    // when it is discarded or reset, never twice.
    XCTAssertEqual(c.heldReferenceCount, 1)
  }

  func testQueuedPayloadDrainsByteForByteInWriteOrder() {
    var c = opened()
    c.corkSmallWrites = false
    // More than one segment of payload held kernel-owned, then drained:
    // the slab's bytes come out in exact write order across the pieces.
    let first = (0..<2000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
    func drop(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(c.writeBuffered(first[...], at: 2, drain: false, emit: drop), 2000)
    var payload: [UInt8] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      payload.append(contentsOf: segment.payload)
      return true
    }
    XCTAssertTrue(c.pump(at: 3, emit: emit))
    XCTAssertEqual(payload, first)
  }
}
