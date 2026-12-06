import Synchronization
import TarwinKMetal
import XCTest

/// Behavioral tests of the section 22.8 user-mode queue ring transport.
/// Both endpoints share one aligned allocation, exactly as a charged queue
/// ring the client and the device or driver each hold one serialized
/// endpoint of.
private func withRingPair(
  capacity: Int = 64, slotBytes: Int = 64,
  _ body: (inout KMetalUserRing, inout KMetalUserRing, UnsafeMutableRawBufferPointer) -> Void
) {
  guard let bytes = KMetalUserRing.byteCount(capacity: capacity, slotBytes: slotBytes)
  else { return XCTFail("geometry refused") }
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 64, alignment: 64)
  defer { raw.deallocate() }
  let aligned = UnsafeMutableRawBufferPointer(
    start: raw.baseAddress, count: bytes)
  guard var producer = KMetalUserRing.initialize(
    memory: aligned, capacity: capacity, slotBytes: slotBytes, role: .producer),
    var consumer = KMetalUserRing(
      opening: aligned, capacity: capacity, slotBytes: slotBytes, role: .consumer)
  else { return XCTFail("endpoint setup refused") }
  body(&producer, &consumer, aligned)
}

private func slotBytes(_ seed: UInt8, count: Int) -> [UInt8] {
  (0..<count).map { seed &+ UInt8(truncatingIfNeeded: $0) }
}

final class KMetalUserRingTests: XCTestCase {

  func testGeometryEnvelope() {
    XCTAssertNotNil(KMetalUserRing.byteCount(capacity: 64, slotBytes: 64))
    XCTAssertNotNil(KMetalUserRing.byteCount(capacity: 65_536, slotBytes: 128))
    XCTAssertNil(KMetalUserRing.byteCount(capacity: 63, slotBytes: 64))
    XCTAssertNil(KMetalUserRing.byteCount(capacity: 65_536 * 2, slotBytes: 64))
    XCTAssertNil(KMetalUserRing.byteCount(capacity: 96, slotBytes: 64))
    XCTAssertNil(KMetalUserRing.byteCount(capacity: 64, slotBytes: 32))
    XCTAssertNil(KMetalUserRing.byteCount(capacity: 64, slotBytes: 256))
    if let count = KMetalUserRing.byteCount(capacity: 128, slotBytes: 128) {
      XCTAssertEqual(count, 128 + 128 * 128)
    }
  }

  func testWrittenSlotIsConsumedByteExactInOrder() {
    withRingPair { producer, consumer, _ in
      for round: UInt8 in 1...3 {
        var written = 0
        var outcome = KMetalRingWrite.written
        while outcome == .written {
          var slot = slotBytes(UInt8(truncatingIfNeeded: written &+ 1), count: 64)
          outcome = slot.withUnsafeBytes { producer.write($0) }
          if outcome == .written { written += 1 }
        }
        XCTAssertEqual(outcome, .full)
        XCTAssertEqual(written, 64)
        for position in 0..<written {
          let expected = slotBytes(UInt8(truncatingIfNeeded: position &+ 1), count: 64)
          var copy = [UInt8](repeating: 0, count: 64)
          let read = copy.withUnsafeMutableBytes { consumer.read(into: $0) }
          XCTAssertEqual(read, .copied)
          XCTAssertEqual(copy, expected)
        }
        var extra = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(extra.withUnsafeMutableBytes { consumer.read(into: $0) }, .empty)
        _ = round
      }
    }
  }

  func testFullRingFreesExactlyAsMuchAsConsumed() {
    withRingPair { producer, consumer, _ in
      var slot = slotBytes(9, count: 64)
      while slot.withUnsafeBytes({ producer.write($0) }) == .written {}
      var copy = [UInt8](repeating: 0, count: 64)
      for _ in 0..<3 {
        XCTAssertEqual(copy.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      }
      for _ in 0..<3 {
        XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      }
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .full)
    }
  }

  func testWriteOnConsumerAndReadOnProducerAreMalformed() {
    withRingPair { producer, consumer, _ in
      var slot = slotBytes(1, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { consumer.write($0) }, .malformed)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(copy.withUnsafeMutableBytes { producer.read(into: $0) }, .malformed)
    }
  }

  func testWrongSlotWidthIsMalformed() {
    withRingPair { producer, _, _ in
      var short = slotBytes(1, count: 63)
      XCTAssertEqual(short.withUnsafeBytes { producer.write($0) }, .malformed)
      var long = slotBytes(1, count: 65)
      XCTAssertEqual(long.withUnsafeBytes { producer.write($0) }, .malformed)
    }
  }

  func testCallerMemoryOverlappingTheRingIsRefused() {
    withRingPair(capacity: 64, slotBytes: 64) { producer, consumer, ring in
      // A write sourcing its bytes from inside the ring itself would let a
      // peer mutate the evidence while it is copied.
      let inside = UnsafeRawBufferPointer(start: ring.baseAddress, count: 64)
      XCTAssertEqual(producer.write(inside), .malformed)
      let insideSlots = UnsafeRawBufferPointer(
        start: ring.baseAddress!.advanced(by: 128), count: 64)
      XCTAssertEqual(producer.write(insideSlots), .malformed)
      var mutableInside = UnsafeMutableRawBufferPointer(
        start: ring.baseAddress!.advanced(by: 256), count: 64)
      XCTAssertEqual(consumer.read(into: mutableInside), .malformed)
    }
  }

  func testRegressedPeerPositionLatchesCorruption() {
    withRingPair { producer, consumer, ring in
      var slot = slotBytes(4, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      // The producer observes the consumer's batch progress, then the
      // consumer position moves backward: a peer position may batch forward
      // but never regress.
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      let tail = ring.baseAddress!.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      tail.pointee.store(0, ordering: .releasing)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .violation)
      XCTAssertTrue(producer.isViolated)
      // The latch never clears, whatever later bytes say.
      tail.pointee.store(2, ordering: .releasing)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .violation)
    }
  }

  func testRewrittenConsumerPositionIsCorruptionForTheConsumer() {
    withRingPair { producer, consumer, ring in
      var slot = slotBytes(4, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      // The consumer's own position word is exactly its last publication;
      // any external rewrite of it is corruption of the shared transport.
      let tail = ring.baseAddress!.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      tail.pointee.store(0, ordering: .releasing)
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumer.read(into: $0) }, .violation)
      XCTAssertTrue(consumer.isViolated)
    }
  }

  func testExternallyRewrittenOwnPositionIsCorruption() {
    withRingPair { producer, consumer, ring in
      var slot = slotBytes(7, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      // Even a forward external rewrite of the producer's own position is
      // corruption: exactly one serialized endpoint owns that word.
      let head = ring.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(5, ordering: .releasing)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .violation)
      XCTAssertTrue(producer.isViolated)
    }
  }

  func testCapacityWindowViolationIsCorruptionNotFullness() {
    withRingPair(capacity: 64, slotBytes: 64) { producer, _, ring in
      // A peer cannot legitimately publish more than capacity unconsumed
      // slots; such bytes are corruption, never backpressure.
      let head = ring.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      var slot = slotBytes(1, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .violation)
    }
  }

  func testOpeningCorruptPositionsIsRefused() {
    guard let bytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
    else { return XCTFail("geometry refused") }
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    defer { raw.deallocate() }
    guard var producer = KMetalUserRing.initialize(
      memory: raw, capacity: 64, slotBytes: 64, role: .producer)
    else { return XCTFail("initialize refused") }
    var slot = slotBytes(2, count: 64)
    XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
    // A consumer position ahead of production is not a canonically ordered
    // ring; opening it as a fresh endpoint is refused rather than adopted.
    let tail = raw.baseAddress!.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
    tail.pointee.store(9, ordering: .releasing)
    if case .some = KMetalUserRing(opening: raw, capacity: 64, slotBytes: 64, role: .consumer) {
      XCTFail("corrupt ring opened")
    }
  }

  func testReopenedEndpointsContinueOneSerialization() {
    withRingPair { producer, consumer, ring in
      var slot = slotBytes(11, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producer.write($0) }, .written)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      // Reopening the same memory (as a driver restart with an intact epoch
      // would) continues the positions rather than restarting them.
      guard var producerAgain = KMetalUserRing(
        opening: ring, capacity: 64, slotBytes: 64, role: .producer),
        var consumerAgain = KMetalUserRing(
          opening: ring, capacity: 64, slotBytes: 64, role: .consumer)
      else { return XCTFail("reopen refused") }
      slot = slotBytes(12, count: 64)
      XCTAssertEqual(slot.withUnsafeBytes { producerAgain.write($0) }, .written)
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumerAgain.read(into: $0) }, .copied)
      XCTAssertEqual(copy, slotBytes(12, count: 64))
      XCTAssertEqual(copy.withUnsafeMutableBytes { consumerAgain.read(into: $0) }, .empty)
    }
  }

  func testZeroedInitializationCarriesNoPriorGenerationBytes() {
    guard let bytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
    else { return XCTFail("geometry refused") }
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    defer { raw.deallocate() }
    raw.initializeMemory(as: UInt8.self, repeating: 0xAB)
    guard var producer = KMetalUserRing.initialize(
      memory: raw, capacity: 64, slotBytes: 64, role: .producer)
    else { return XCTFail("initialize refused") }
    XCTAssertEqual(producer.occupancy, 0)
    XCTAssertTrue(raw.allSatisfy { $0 == 0 })
  }

  func testUnalignedOrShortMemoryIsRefused() {
    guard let bytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
    else { return XCTFail("geometry refused") }
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 128, alignment: 64)
    defer { raw.deallocate() }
    let shifted = UnsafeMutableRawBufferPointer(
      start: raw.baseAddress!.advanced(by: 8), count: bytes)
    if case .some = KMetalUserRing.initialize(
      memory: shifted, capacity: 64, slotBytes: 64, role: .producer)
    { XCTFail("unaligned ring initialized") }
    let short = UnsafeMutableRawBufferPointer(start: raw.baseAddress, count: bytes - 1)
    if case .some = KMetalUserRing.initialize(
      memory: short, capacity: 64, slotBytes: 64, role: .producer)
    { XCTFail("short ring initialized") }
  }
}
