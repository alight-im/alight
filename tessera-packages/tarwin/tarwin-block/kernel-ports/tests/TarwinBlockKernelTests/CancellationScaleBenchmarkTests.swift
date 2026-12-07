import TarwinBlock
import TarwinBlockKernel
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale proof for cancellation routing and ingress. Cancellation reports
/// are on client-close hot paths and arrive beneath a port lock, so routing,
/// copying and settlement handoff must stay constant as the number of block
/// source objects grows. This benchmark keeps 4,096 routes live and a
/// 128-report FIFO backlog constant through the whole run: each iteration
/// settles the oldest copied report, then routes the same still-valid port
/// token back into ingress. Reusing the token is a load pump rather than a
/// second semantic cancellation of one operation; it exercises exactly the
/// fixed hash lookup, slot copy, FIFO unlink and free-list relink that a
/// production report performs.
final class BlockKernelCancellationScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func checkBatches(
    _ batchTimes: [UInt64], batch: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertGreaterThanOrEqual(batchTimes.count, 8, file: file, line: line)
    let window = max(1, batchTimes.count / 4)
    guard let first = batchTimes.prefix(window).min(), let last = batchTimes.suffix(window).min(),
      let finalBatch = batchTimes.last
    else { return }
    print("\(name): \(Double(finalBatch) / Double(batch)) ns per report in the final batch")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over the run",
      file: file, line: line)
  }

  func testRoutedCancellationCostDoesNotGrowWithSourcesOrBacklog() {
    let routeCount = 4096
    let tokenCount = 256
    let steadyBacklog = 128
    let routeSlots = UnsafeMutableBufferPointer<BlockKernelCancellationRouteSlot>.allocate(
      capacity: routeCount)
    let routeBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: routeCount)
    let queueSlots = UnsafeMutableBufferPointer<BlockKernelCancellationSlot>.allocate(
      capacity: tokenCount)
    let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: tokenCount)
    portSlots.initialize(repeating: PortSlot())
    let routerStorage = UnsafeMutablePointer<BlockKernelCancellationRouter>.allocate(capacity: 1)
    let queueStorage = UnsafeMutablePointer<BlockKernelCancellationQueue>.allocate(capacity: 1)
    defer {
      routerStorage.deinitialize(count: 1)
      routerStorage.deallocate()
      queueStorage.deinitialize(count: 1)
      queueStorage.deallocate()
      routeSlots.deinitialize()
      routeSlots.deallocate()
      routeBuckets.deinitialize()
      routeBuckets.deallocate()
      queueSlots.deinitialize()
      queueSlots.deallocate()
      portSlots.deinitialize()
      portSlots.deallocate()
    }
    routerStorage.initialize(
      to: BlockKernelCancellationRouter(slots: routeSlots, buckets: routeBuckets)!)
    queueStorage.initialize(to: BlockKernelCancellationQueue(slots: queueSlots)!)
    let router = UnsafePointer(routerStorage)
    let queue = UnsafePointer(queueStorage)
    var port = CompletionPort(storage: portSlots)!
    let handle = BlockKernelCancellationHandle(queue)
    for index in 0..<routeCount {
      XCTAssertTrue(
        router.pointee.register(source: UInt64(index + 1) &* 1_000_003 &+ 17, queue: handle))
    }

    var tokens: [PortOperation] = []
    for index in 0..<tokenCount {
      let source = UInt64(index + 1) &* 1_000_003 &+ 17
      guard let token = port.reserve(
        object: source, key: UInt64(index + 1), kind: blockPortCompletionKind,
        attachment: UInt64(index + 1))
      else {
        XCTFail("fixed port storage refused a benchmark reservation")
        return
      }
      tokens.append(token)
    }
    for index in 0..<steadyBacklog {
      XCTAssertTrue(
        router.pointee.cancelOperation(port: 7, source: tokens[index].source, operation: tokens[index]))
    }
    XCTAssertEqual(queue.pointee.pendingCount, steadyBacklog)

    let iterations = 160_000
    let batch = 20_000
    var batchTimes: [UInt64] = []
    var routingFailures = 0
    var consumed = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      // Take first, then re-ingest that exact token. The backlog therefore
      // stays at its steady occupancy and no token is concurrently duplicated.
      if let oldest = queue.pointee.take() {
        consumed += 1
        if router.pointee.routeOperation(
          port: 7, source: oldest.operation.source, operation: oldest.operation) != .routed
        { routingFailures += 1 }
      } else {
        routingFailures += 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(routingFailures, 0)
    XCTAssertEqual(consumed, iterations)
    XCTAssertEqual(queue.pointee.pendingCount, steadyBacklog)
    XCTAssertFalse(queue.pointee.didOverflow)
    checkBatches(batchTimes, batch: batch, "block cancellation routing")
  }
}
