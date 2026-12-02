import TarwinBlockWire
import XCTest

@testable import TarwinBlock

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale benchmarks for the block scheduler's reusable state machines. The
/// pending slab is deliberately fixed, but request identifiers and completion
/// history are unbounded: recycling must not scan completed history, allocate
/// fresh backing store per operation, or degrade as a device accrues I/O.
final class QueueScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func command(
    _ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos
  ) -> BlockCommand {
    BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: 0)
  }

  private func limits() -> BlockLimits {
    BlockLimits(
      capacity: 4096, blockBytes: 512, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, atomicUnit: 1)!
  }


  private func checkScale(
    _ batchTimes: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    let window = max(1, batchTimes.count / 4)
    guard let first = batchTimes.prefix(window).min(), let last = batchTimes.suffix(window).min(),
      let finalBatch = batchTimes.last
    else { return }
    let perOperation = Double(finalBatch) / Double(batch)
    print("\(name): \(perOperation) ns per operation in the final batch")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    // Compare each side's least-interrupted batch. One machine-sharing spike
    // must not fail the gate, while a scheduler that scans accumulated history
    // still diverges even at its best.
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) operations",
      file: file, line: line)
    XCTAssertLessThan(
      perOperation, 200_000,
      "\(name) cost \(perOperation) ns exceeds the constant-time scheduler bound",
      file: file, line: line)
  }

  func testEnqueueDispatchCompletionCostDoesNotGrowWithCompletedHistory() {
    let slab = BlockTestSlotSlab(count: 8)
    var queue = BlockQueue(limits: limits(), queueCount: 1, pendingLimit: 8, depth: 1, slots: slab.slots)!
    let iterations = 40_000
    let batch = 2_000
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let lba = UInt64(iteration % 2048)
      let id = queue.enqueue(command(.read, lba, 1, .standard))
      if id == 0 { failures &+= 1 }
      if queue.dispatch(0) != id { failures &+= 1 }
      if !queue.complete(0, queue.epoch, id) { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(queue.count, 0)
    checkScale(
      batchTimes, batch: batch, iterations: iterations, "block enqueue+dispatch+complete")
  }

  func testRestartReplayCompletionCostDoesNotGrowWithEpochHistory() {
    let slab = BlockTestSlotSlab(count: 8)
    var queue = BlockQueue(limits: limits(), queueCount: 1, pendingLimit: 8, depth: 1, slots: slab.slots)!
    let iterations = 20_000
    let batch = 1_000
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let id = queue.enqueue(command(.write, UInt64(iteration % 2048), 1, .utility))
      if id == 0 { failures &+= 1 }
      if !queue.restart() { failures &+= 1 }
      let epoch = queue.epoch
      if queue.dispatch(0) != id { failures &+= 1 }
      if !queue.complete(0, epoch, id) { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(queue.count, 0)
    checkScale(batchTimes, batch: batch, iterations: iterations, "block restart+replay+complete")
  }
}
