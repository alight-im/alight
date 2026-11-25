import Synchronization
import XCTest

@testable import TvGpuGuest

final class TvGpuRingTests: XCTestCase {
  private func memory(
    _ bytes: Int, alignment: Int = 64,
    _ body: (UnsafeMutableRawBufferPointer) -> Void
  ) {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: alignment)
    defer { pointer.deallocate() }
    body(UnsafeMutableRawBufferPointer(start: pointer, count: bytes))
  }

  private func bytes(_ seed: UInt8, count: Int = 64) -> [UInt8] {
    (0..<count).map { seed &+ UInt8($0) }
  }

  func testLayoutRequiresKMetalGeometryAndAlignedStorage() {
    let ringBytes = 128 + 64 * 64
    memory(ringBytes) { storage in
      storage.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0xaa, count: storage.count)
      for capacity in [0, 1, 2, 4, 32, 63, 65, 96, 131_072] {
        if case .some = TvGpuSpscRing.initialize(memory: storage, capacity: capacity, slotBytes: 64, role: .producer) {
          XCTFail("accepted invalid capacity \(capacity)")
        }
      }
      for slotBytes in [0, 32, 63, 96, 256] {
        if case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: slotBytes, role: .producer) {
          XCTFail("accepted invalid slot width \(slotBytes)")
        }
      }
      if case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 1 << 60, slotBytes: 128, role: .producer) { XCTFail() }
      let slice = UnsafeMutableRawBufferPointer(
        start: storage.baseAddress!.advanced(by: 64), count: storage.count - 64)
      if case .some = TvGpuSpscRing.initialize(memory: slice, capacity: 64, slotBytes: 64, role: .producer) { XCTFail() }
      guard case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer) else {
        XCTFail("valid minimum KMetal geometry rejected")
        return
      }
      for byte in 128..<ringBytes {
        XCTAssertEqual(storage[byte], 0, "initial ring byte \(byte) was not zeroed")
      }
    }
    memory(ringBytes, alignment: 8) { storage in
      if UInt(bitPattern: storage.baseAddress) % 64 != 0 {
        if case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer) { XCTFail() }
      }
    }
    memory(ringBytes - 1) { storage in
      if case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer) { XCTFail() }
    }
  }

  func testFifoCopyWrapsSlotIndexesWithoutOverwritingLiveSlots() {
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer)
      else {
        XCTFail("valid shared ring rejected")
        return
      }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(producer.occupancy, 0)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .empty)
      for round: UInt8 in 0..<64 {
        let value = bytes(round &* 17)
        XCTAssertEqual(value.withUnsafeBytes { producer.write($0) }, .written)
      }
      XCTAssertEqual(producer.occupancy, 64)
      XCTAssertEqual(bytes(99).withUnsafeBytes { producer.write($0) }, .full)
      for round: UInt8 in 0..<64 {
        XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
        XCTAssertEqual(output, bytes(round &* 17))
        output = [UInt8](repeating: 0, count: 64)
      }
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .empty)
      XCTAssertEqual(producer.occupancy, 0)
      // Position 64 wraps to slot zero while retaining its monotonic FIFO identity.
      XCTAssertEqual(bytes(136).withUnsafeBytes { producer.write($0) }, .written)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      XCTAssertEqual(output, bytes(136))
    }
  }

  func testWriteCopiesBeforePublicationAndBadSlotSizesAreRejected() {
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer)
      else {
        XCTFail("valid shared ring rejected")
        return
      }
      var value = bytes(4)
      XCTAssertEqual(value.withUnsafeBytes { producer.write($0) }, .written)
      value[0] = 255
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      XCTAssertEqual(output, bytes(4))
      XCTAssertEqual(bytes(1, count: 63).withUnsafeBytes { producer.write($0) }, .malformed)
      var shortOutput = [UInt8](repeating: 0, count: 63)
      XCTAssertEqual(shortOutput.withUnsafeMutableBytes { consumer.read(into: $0) }, .malformed)
    }
  }

  func testCorruptOrOverlappingSharedMemoryNeverBecomesQueueEvidence() {
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer),
        let base = storage.baseAddress
      else {
        XCTFail("valid shared ring rejected")
        return
      }
      for overlap in [0, 64, 128, 192, 224] {
        let overlappingInput = UnsafeRawBufferPointer(start: base.advanced(by: overlap), count: 64)
        XCTAssertEqual(producer.write(overlappingInput), .malformed, "accepted ring overlap at \(overlap)")
      }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(bytes(9).withUnsafeBytes { producer.write($0) }, .written)
      for overlap in [0, 64, 128, 192, 224] {
        let overlappingOutput = UnsafeMutableRawBufferPointer(start: base.advanced(by: overlap), count: 64)
        XCTAssertEqual(consumer.read(into: overlappingOutput), .malformed, "accepted ring overlap at \(overlap)")
      }
      let head = base.assumingMemoryBound(to: Atomic<UInt64>.self)
      let tail = base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(1, ordering: .relaxed)
      tail.pointee.store(.max, ordering: .relaxed)
      XCTAssertEqual(bytes(10).withUnsafeBytes { producer.write($0) }, .violation)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .violation)
    }
  }

  func testPresentationLaneSubmitsThroughRingAndReceiverReadsCopiedCommand() {
    memory(128 + 64 * 64) { storage in
      guard var commands = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var device = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer)
      else {
        XCTFail("valid shared ring rejected")
        return
      }
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
        width: 64, height: 48, chargedBytes: 64 * 48 * 4)!
      var lane = MetalPresentationLane(grant)
      let command = lane.present(
        by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0080),
        canRead: { _ in false }
      ) { bytes in
        bytes.withUnsafeBytes { commands.write($0) } == .written ? .accepted : .notSubmitted
      }
      XCTAssertEqual(command?.serial, 1)
      var wire = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(wire.withUnsafeMutableBytes { device.read(into: $0) }, .copied)
      XCTAssertEqual(MetalSurfaceCommand(bytes: wire, grant: grant), command)
      XCTAssertEqual(wire.withUnsafeMutableBytes { device.read(into: $0) }, .empty)
    }
  }

  func testFaultInjectedPositionRewritesAreTransportViolations() {
    // Producer regression after the consumer has observed a later position.
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer),
        let base = storage.baseAddress
      else { return XCTFail("valid shared ring rejected") }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(bytes(1).withUnsafeBytes { producer.write($0) }, .written)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      XCTAssertEqual(bytes(2).withUnsafeBytes { producer.write($0) }, .written)
      XCTAssertEqual(bytes(3).withUnsafeBytes { producer.write($0) }, .written)
      output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      base.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(2, ordering: .relaxed)
      output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .violation)
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 64), "regressed producer position became a copied slot")
    }

    // Consumer regression after the producer has observed consumption.
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer),
        let base = storage.baseAddress
      else { return XCTFail("valid shared ring rejected") }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(bytes(4).withUnsafeBytes { producer.write($0) }, .written)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .copied)
      XCTAssertEqual(bytes(5).withUnsafeBytes { producer.write($0) }, .written)
      base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(0, ordering: .relaxed)
      XCTAssertEqual(bytes(6).withUnsafeBytes { producer.write($0) }, .violation)
    }

    // Even a forward rewrite of this endpoint's own position is corruption:
    // only the serialized role owner may publish it, one slot at a time.
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer),
        let base = storage.baseAddress
      else { return XCTFail("valid shared ring rejected") }
      XCTAssertEqual(bytes(7).withUnsafeBytes { producer.write($0) }, .written)
      base.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(2, ordering: .relaxed)
      XCTAssertEqual(bytes(8).withUnsafeBytes { producer.write($0) }, .violation)

      base.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(1, ordering: .relaxed)
      XCTAssertEqual(bytes(8).withUnsafeBytes { producer.write($0) }, .violation,
        "restoring shared bytes must not unquarantine a violated endpoint")
      base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(1, ordering: .relaxed)
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes { consumer.read(into: $0) }, .violation)
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 64), "rewritten consumer position became a copied slot")
    }
  }

  func testEndpointRolesAndInitiallyNoncanonicalPositionsAreRejected() {
    memory(128 + 64 * 64) { storage in
      guard var producer = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        var consumer = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer)
      else { return XCTFail("valid shared ring rejected") }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes { producer.read(into: $0) }, .malformed)
      XCTAssertEqual(bytes(9).withUnsafeBytes { consumer.write($0) }, .malformed)
    }

    memory(128 + 64 * 64) { storage in
      guard case .some = TvGpuSpscRing.initialize(memory: storage, capacity: 64, slotBytes: 64, role: .producer),
        let base = storage.baseAddress
      else { return XCTFail("valid shared ring rejected") }
      let head = base.assumingMemoryBound(to: Atomic<UInt64>.self)
      let tail = base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(0, ordering: .relaxed)
      tail.pointee.store(1, ordering: .relaxed)
      if case .some = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .consumer) {
        XCTFail("consumer-ahead opening accepted")
      }
      head.pointee.store(65, ordering: .relaxed)
      tail.pointee.store(0, ordering: .relaxed)
      if case .some = TvGpuSpscRing(opening: storage, capacity: 64, slotBytes: 64, role: .producer) {
        XCTFail("over-capacity opening accepted")
      }
    }
  }

}
