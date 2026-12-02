import TarwinBlockWire
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinBlock

private func blockMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

final class BlockWireTests: XCTestCase {
  func request(
    _ op: BlockOp, at: UInt64 = 8, count: UInt64 = 8, vector: Bool = true, zone: ZoneAction = .none
  ) -> BlockRequest {
    BlockRequest(
      id: 1, epoch: 2, lba: at, blocks: count, queue: 3, op: op, qos: .interactive,
      payload: BlockPayload(list: vector ? 0x1000 : 0, vectors: vector ? 1 : 0, zone: zone))!
  }
  func testRejectsReservedFieldsWrongQueueEpochAndInvalidCompletionStatus() {
    let r = request(.fua)
    var row = r.record()
    XCTAssertEqual(BlockRequest(record: row, epoch: 2, queue: 3)?.op, .fua)
    XCTAssertNil(BlockRequest(record: row, epoch: 1, queue: 3))
    XCTAssertNil(BlockRequest(record: row, epoch: 2, queue: 4))
    row.words[31] = 1
    XCTAssertNil(BlockRequest(record: row, epoch: 2, queue: 3))
    var completion = BlockCompletion(id: 1, epoch: 2, queue: 3, status: .media).record()
    XCTAssertEqual(BlockCompletion(record: completion)?.status, .media)
    completion.words[0] = 0xff0001
    XCTAssertNil(BlockCompletion(record: completion))
  }
  func testAtomicZonesAndVectorGrantsMustMatchRegisteredGeometry() {
    let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false, discard: true,
      zero: false, readOnly: false, atomicUnit: 8, zoneBlocks: 16)!
    XCTAssertTrue(limits.supports(request(.atomic)))
    XCTAssertFalse(limits.supportsShape(op: .read, lba: 8, blocks: 0))
    XCTAssertFalse(limits.supportsShape(op: .write, lba: 8, blocks: 0))
    XCTAssertFalse(limits.supports(request(.atomic, at: 3)))
    XCTAssertFalse(limits.supports(request(.fua)))
    XCTAssertFalse(limits.supports(request(.zero, vector: false)))
    XCTAssertTrue(limits.supports(request(.zone, at: 0, count: 16, vector: false, zone: .reset)))
    XCTAssertFalse(limits.supports(request(.zone, at: 0, count: 8, vector: false, zone: .reset)))
    XCTAssertTrue(limits.supportsShape(op: .write, lba: 8, blocks: 8))
    XCTAssertFalse(limits.supportsShape(op: .write, lba: 9, blocks: 8))
    XCTAssertTrue(limits.supportsShape(op: .write, lba: 16, blocks: 8))
    let r = request(.read)
    let allow: (UInt64, UInt64, Bool) -> Bool = { addr, n, w in
      (addr == 0x1000 && n == 16 && !w) || (addr == 0x2000 && n == 4096 && w)
    }
    func check(_ addr: UInt64, _ n: UInt32, _ f: (UInt64, UInt64, Bool) -> Bool) -> Bool {
      [BlockDmaVector(address: addr, bytes: n)].withUnsafeBufferPointer {
        limits.checkVectors(r, snapshot: $0, validate: f)
      }
    }
    XCTAssertTrue(check(0x2000, 4096, allow))
    XCTAssertFalse(check(0x2000, 4096) { _, _, _ in false })
    XCTAssertFalse(check(0x1008, 4096) { _, _, _ in true })
    XCTAssertFalse(check(.max - 10, 4096) { _, _, _ in true })
    XCTAssertFalse(check(0x2000, 1024) { _, _, _ in true })
  }

  func testDisjointVectorValidationRejectsOverlapsInAnyOrder() {
    let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
    func disjoint(_ vectors: [BlockDmaVector], scratchCount: Int? = nil) -> Bool {
      let r = BlockRequest(
        id: 1, epoch: 2, lba: 8, blocks: 8, queue: 3, op: .read, qos: .interactive,
        payload: BlockPayload(list: 0x1000, vectors: UInt32(vectors.count)))!
      var scratch = [UInt32](repeating: 0, count: scratchCount ?? vectors.count)
      return vectors.withUnsafeBufferPointer { snapshot in
        scratch.withUnsafeMutableBufferPointer { order in
          limits.checkDisjointVectors(r, snapshot: snapshot, scratch: order) { _, _, _ in true }
        }
      }
    }
    XCTAssertTrue(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 2048),
      BlockDmaVector(address: 0x2800, bytes: 2048),
    ]))
    XCTAssertTrue(disjoint([
      BlockDmaVector(address: 0x2800, bytes: 2048),
      BlockDmaVector(address: 0x2000, bytes: 2048),
    ]))
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 2048),
      BlockDmaVector(address: 0x2400, bytes: 2048),
    ]))
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2400, bytes: 2048),
      BlockDmaVector(address: 0x2000, bytes: 2048),
    ]))
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2400, bytes: 1024),
      BlockDmaVector(address: 0x2000, bytes: 3072),
    ]))
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 2048),
      BlockDmaVector(address: 0x2800, bytes: 2048),
    ], scratchCount: 1))
  }

  func testDisjointVectorValidationHandlesTheEndOfTheIOVAAddressSpace() {
    let limits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
    func disjoint(_ vectors: [BlockDmaVector]) -> Bool {
      let r = BlockRequest(
        id: 1, epoch: 2, lba: 8, blocks: 8, queue: 3, op: .read, qos: .interactive,
        payload: BlockPayload(list: 0x1000, vectors: UInt32(vectors.count)))!
      var scratch = [UInt32](repeating: 0, count: vectors.count)
      return vectors.withUnsafeBufferPointer { snapshot in
        scratch.withUnsafeMutableBufferPointer { order in
          limits.checkDisjointVectors(r, snapshot: snapshot, scratch: order) { _, _, _ in true }
        }
      }
    }

    // A vector may validly occupy the final byte of the u64 IOVA space: its
    // last byte is representable even though its exclusive end is not. Such a
    // vector remains valid when it is disjoint from the rest of the list.
    XCTAssertTrue(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 1),
      BlockDmaVector(address: .max - 4094, bytes: 4095),
    ]))

    // The same edge must not make overlap evidence wrap away. These two
    // one-byte vectors both occupy the final byte while their lengths still
    // add up with the lower vector to the request's exact transfer length.
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 4094),
      BlockDmaVector(address: .max, bytes: 1),
      BlockDmaVector(address: .max, bytes: 1),
    ]))
    XCTAssertFalse(disjoint([
      BlockDmaVector(address: 0x2000, bytes: 4093),
      BlockDmaVector(address: .max - 1, bytes: 2),
      BlockDmaVector(address: .max, bytes: 1),
    ]))
  }

  func testDisjointValidationCostDoesNotBecomeQuadraticAtScale() {
    func measure(_ count: Int) -> UInt64 {
      let limits = BlockLimits(
        capacity: UInt64(count + 16), blockBytes: 512, maxVectors: UInt32(count),
        flush: true, fua: false, discard: false, zero: false, readOnly: false)!
      let r = BlockRequest(
        id: 1, epoch: 2, lba: 8, blocks: UInt64(count), queue: 3, op: .read, qos: .interactive,
        payload: BlockPayload(list: 0x1000, vectors: UInt32(count)))!
      var vectors: [BlockDmaVector] = []
      vectors.reserveCapacity(count)
      for index in 0..<count {
        // Reverse address order forces real heap-sort work on every validation.
        let reversed = count - index - 1
        vectors.append(BlockDmaVector(address: 0x1_0000 + UInt64(reversed) * 512, bytes: 512))
      }
      var scratch = [UInt32](repeating: 0, count: count)
      var failures = 0
      func validateOnce() {
        let valid = vectors.withUnsafeBufferPointer { snapshot in
          scratch.withUnsafeMutableBufferPointer { order in
            limits.checkDisjointVectors(r, snapshot: snapshot, scratch: order) { _, _, _ in true }
          }
        }
        if !valid { failures += 1 }
      }
      validateOnce()
      var best = UInt64.max
      for _ in 0..<3 {
        let start = blockMonotonicNanoseconds()
        for _ in 0..<100 { validateOnce() }
        best = min(best, blockMonotonicNanoseconds() - start)
      }
      XCTAssertEqual(failures, 0)
      return best
    }
    let small = measure(256)
    let large = measure(2048)
    print("disjoint vector validation times for 256/2048 vectors, 100 iterations: \(small)/\(large) ns")
    XCTAssertLessThan(Double(large) / Double(max(1, small)), 24)
  }
}
