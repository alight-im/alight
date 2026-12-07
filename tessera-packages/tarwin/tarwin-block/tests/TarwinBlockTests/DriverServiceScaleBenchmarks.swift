import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for terminal driver removal. Removal is a teardown-time
/// operation, but it still must not scan every hardware queue: large storage
/// devices may expose many queues and endpoint memory may already be leaving
/// the driver instance. The measured operations are the fixed-state removal
/// proof, terminal transition and inert service turn.
final class BlockDriverServiceScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private struct LaneStorage {
    let memories: [UnsafeMutableRawBufferPointer]
    let pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
    let slabs: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>]

    init(count: Int, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var slabs: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>] = []
      let pairs = UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>.allocate(capacity: count)
      for index in 0..<count {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        let slab = UnsafeMutableBufferPointer<BlockDriverAsyncSlot>.allocate(capacity: 1)
        slab.initializeElement(at: 0, to: BlockDriverAsyncSlot())
        slabs.append(slab)
        precondition(
          BlockDriverAsyncRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping, slots: slab))
      }
      self.memories = memories
      self.pairs = pairs
      self.slabs = slabs
    }

    func teardown() {
      for slab in slabs {
        slab.deinitialize()
        slab.deallocate()
      }
      pairs.deinitialize()
      pairs.deallocate()
      for memory in memories { memory.deallocate() }
    }
  }

  private func removalBatchTimes(lanes: Int, iterations: Int, batch: Int) -> [UInt64] {
    let storage = LaneStorage(count: lanes, epoch: 1)
    defer { storage.teardown() }
    var service = BlockDriverAsyncService(
      fanout: BlockDriverAsyncRingSet(
        queueCount: UInt32(lanes), epoch: 1, pairs: storage.pairs)!)
    service.beginDrain()
    XCTAssertTrue(service.isRemovalDrained)
    XCTAssertTrue(service.finishRemoval())

    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if !service.isRemovalDrained { failures &+= 1 }
      if service.isFailed { failures &+= 1 }
      if !service.finishRemoval() { failures &+= 1 }
      let drain = service.drain(
        laneBudget: UInt32(lanes), perLaneRequestBudget: 1,
        perLaneCompletionBudget: 1, operationBudget: 1
      ) { _, _ in
        failures &+= 1
        return .completed(.media)
      }
      if drain.stop != .removed { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    return batchTimes
  }

  func testTerminalRemovalOperationsDoNotScanHardwareQueues() {
    let iterations = 12_000
    let batch = 1_000
    let small = removalBatchTimes(lanes: 4, iterations: iterations, batch: batch)
    let large = removalBatchTimes(lanes: 256, iterations: iterations, batch: batch)
    guard let smallBest = small.min(), let largeBest = large.min() else {
      return XCTFail("missing removal scale measurements")
    }
    print("terminal block-driver removal: 4 lanes \(smallBest) ns, 256 lanes \(largeBest) ns per \(batch)")
    XCTAssertLessThanOrEqual(
      largeBest, smallBest * 4 + 20_000,
      "terminal removal cost grew from \(smallBest) to \(largeBest) ns per batch when lanes grew from 4 to 256")
  }
}
