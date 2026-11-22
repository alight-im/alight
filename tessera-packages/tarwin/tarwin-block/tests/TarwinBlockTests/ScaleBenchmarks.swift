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

  /// One enqueue, dispatch and completion against a standing backlog of
  /// `backlog` accepted operations: writes held behind an in-flight write to
  /// the same blocks, on a second hardware queue, so every one of them is
  /// scheduled and none can leave.
  private func cycleCost(backlog: Int, cycles: Int) -> UInt64 {
    let slab = BlockTestSlotSlab(count: backlog + 8)
    let wide = BlockLimits(
      capacity: 1 << 40, blockBytes: 512, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, atomicUnit: 1)!
    var queue = BlockQueue(
      limits: wide, queueCount: 2, pendingLimit: backlog + 8, depth: 4, slots: slab.slots)!
    var failures = 0
    for index in 0..<backlog {
      let lba = UInt64(1 << 30) + UInt64(index / 2) * 8
      let id = queue.enqueue(
        BlockCommand(op: .write, lba: lba, blocks: 8, qos: .standard, queue: 1))
      if id == 0 { failures += 1 }
    }
    // Half of the backlog is issuable; put the queue's depth in flight.
    while queue.dispatch(1) != 0 {}
    var best = UInt64.max
    for _ in 0..<5 {
      let start = Self.nanoseconds()
      for cycle in 0..<cycles {
        let lba = UInt64(cycle % 4096) * 8
        let id = queue.enqueue(
          BlockCommand(
            op: cycle % 3 == 0 ? .write : .read, lba: lba, blocks: 8, qos: .interactive, queue: 0))
        if id == 0 || queue.dispatch(0) != id || !queue.complete(0, queue.epoch, id) {
          failures += 1
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(queue.count, backlog)
    return best
  }

  func testCycleCostDoesNotGrowWithTheStandingBacklog() {
    let cycles = 20_000
    let small = cycleCost(backlog: 64, cycles: cycles)
    let large = cycleCost(backlog: 32_768, cycles: cycles)
    print(
      "block cycle: \(Double(small) / Double(cycles)) ns behind 64 operations, "
        + "\(Double(large) / Double(cycles)) ns behind 32,768")
    // 512 times the backlog; a scheduler that rereads it costs hundreds of
    // times more, an indexed one a few tree levels more.
    XCTAssertLessThanOrEqual(large, small * 6)
  }

  func testCompletingABlockerCostsTheWorkItReleasesNotTheBacklog() {
    func cost(backlog: Int) -> UInt64 {
      let slab = BlockTestSlotSlab(count: backlog + 8)
      let wide = BlockLimits(
        capacity: 1 << 40, blockBytes: 512, maxVectors: 8, flush: true, fua: true,
        discard: true, zero: true, readOnly: false, atomicUnit: 1)!
      var queue = BlockQueue(
        limits: wide, queueCount: 2, pendingLimit: backlog + 8, depth: 1, slots: slab.slots)!
      for index in 0..<backlog {
        _ = queue.enqueue(
          BlockCommand(
            op: .read, lba: UInt64(1 << 30) + UInt64(index) * 8, blocks: 8, qos: .utility,
            queue: 1))
      }
      var best = UInt64.max
      var failures = 0
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for cycle in 0..<5_000 {
          // A write, then a read of the same blocks that must wait for it.
          let lba = UInt64(cycle % 512) * 8
          let write = queue.enqueue(
            BlockCommand(op: .write, lba: lba, blocks: 8, qos: .standard, queue: 0))
          let read = queue.enqueue(
            BlockCommand(op: .read, lba: lba, blocks: 8, qos: .deadline, queue: 0))
          if queue.dispatch(0) != write || !queue.complete(0, queue.epoch, write) { failures += 1 }
          if queue.dispatch(0) != read || !queue.complete(0, queue.epoch, read) { failures += 1 }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(failures, 0)
      return best
    }
    let small = cost(backlog: 64)
    let large = cost(backlog: 32_768)
    print("block conflict release: \(small / 5_000) ns behind 64, \(large / 5_000) ns behind 32,768")
    XCTAssertLessThanOrEqual(large, small * 6)
  }
}
