import XCTest

@testable import TRFS

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Fixed kernel slabs are allowed bounded scans, but request, lease and ticket
/// histories are unbounded. These benchmarks prove recycling does not scan or
/// retain completed history.
final class FixedStateScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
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
    print("\(name): \(Double(finalBatch) / Double(batch)) ns per operation in the final batch")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) operations",
      file: file, line: line)
    XCTAssertLessThan(
      Double(finalBatch) / Double(batch), 20_000,
      "\(name) exceeded the fixed-state operation bound", file: file, line: line)
  }

  private func batches(
    iterations: Int, batch: Int, operation: () -> Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) -> [UInt64] {
    var times: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if !operation() { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0, file: file, line: line)
    return times
  }

  func testLockUnlockCostDoesNotGrowWithTicketAndSegmentHistory() {
    withUnsafeTemporaryAllocation(of: TrfsLockSegment.self, capacity: 4) { segments in
      withUnsafeTemporaryAllocation(of: TrfsLockWaiter.self, capacity: 4) { waiters in
        segments.initialize(repeating: TrfsLockSegment())
        waiters.initialize(repeating: TrfsLockWaiter())
        defer {
          segments.deinitialize()
          waiters.deinitialize()
        }
        var table = TrfsFileLockTable(segments: segments, waiters: waiters)!
        let iterations = 20_000, batch = 1_000
        let times = batches(iterations: iterations, batch: batch) {
          table.lock(file: 7, offset: 0, length: 4096, mode: .exclusive) == .acquired
            && table.unlock(file: 7, offset: 0, length: 4096) == .ok
        }
        checkScale(times, batch: batch, iterations: iterations, "file lock+unlock")
      }
    }
  }


  func testConfinedPathWalkCostDoesNotGrowWithUse() {
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: TrfsWalkStorage.byteCount, alignment: 8)
    defer { bytes.deallocate() }
    let walk = TrfsWalkStorage(bytes: bytes)!
    var path: [UInt8] = []
    for _ in 0..<7 { path.append(contentsOf: [97, 47]) }
    path.append(97)
    let lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry = {
      dir, _, _ in
      if dir < 12 { return .directory(dir + 1) }
      if dir == 12 { return .file(9000) }
      return .missing
    }
    let iterations = 20_000, batch = 1_000
    let times = batches(iterations: iterations, batch: batch) {
      scopedLookup(5, path, true, storage: walk, lookup: lookup) == .found(9000)
    }
    checkScale(times, batch: batch, iterations: iterations, "confined path walk")
  }

  private final class BenchStore: TrfsPageStore {
    func mayFault(object: UInt64, write: Bool) -> Bool { true }
    func acquireFrame(bytes: UInt64) -> UInt64? { 0x100000 }
    func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool { true }
    func clear(frame: UInt64, from: UInt64, to: UInt64) {}
    func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64) -> Bool { true }
    func releaseFrame(_ frame: UInt64, bytes: UInt64) {}
  }

  func testCachedPageLeaseCostDoesNotGrowWithTokenHistory() {
    withUnsafeTemporaryAllocation(of: CachedFilePage.self, capacity: 1) { pages in
      withUnsafeTemporaryAllocation(of: FileLeaseRecord.self, capacity: 1) { leases in
        pages.initialize(repeating: CachedFilePage())
        leases.initialize(repeating: FileLeaseRecord())
        defer {
          pages.deinitialize()
          leases.deinitialize()
        }
        var state = TrfsPagerState(store: BenchStore(), pages: pages, leases: leases)
        withUnsafeMutablePointer(to: &state) { pointer in
          var pager = TrfsFilePager(state: pointer)
          let iterations = 20_000, batch = 1_000
          let times = batches(iterations: iterations, batch: batch) {
            let lease = pager.pinFilePage(8, offset: 0, validBytes: 17, pageSize: 4096, write: false)
            guard lease.token != 0 else { return false }
            pager.unpinFilePage(lease.token, dirty: false)
            return true
          }
          checkScale(times, batch: batch, iterations: iterations, "cached file-page lease")
        }
      }
    }
  }

  func testFsRequestCompletionCostDoesNotGrowWithIdentifierHistory() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 1)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var channel = FsChannel(volume: 9, epoch: 2, slots: slots)!
    let primary = VolumeNode(volume: 9, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let iterations = 20_000, batch = 1_000
    let times = batches(iterations: iterations, batch: batch) {
      guard channel.begin(
        .flush, primary, none, 0, 0, 0, 0, 0, { _ in nil }, { _ in true })
      else { return false }
      return channel.finish(2, channel.last, 0) { _ in true }
    }
    checkScale(times, batch: batch, iterations: iterations, "A.5 begin+finish")
  }

  func testFsWriteCompletionCostDoesNotGrowWithIdentifierHistory() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 1)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var channel = FsChannel(volume: 9, epoch: 2, slots: slots)!
    let primary = VolumeNode(volume: 9, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let share = FsShare(volume: 9, id: 7, backing: 30, offset: 0, length: 64, writable: false)
    let iterations = 20_000, batch = 1_000
    let times = batches(iterations: iterations, batch: batch) {
      guard channel.begin(
        .write, primary, none, 0, 7, 64, 0, 0, { $0 == 7 ? share : nil }, { _ in true })
      else { return false }
      return channel.finish(2, channel.last, 64) { _ in true }
    }
    checkScale(times, batch: batch, iterations: iterations, "A.5 write begin+finish")
  }
}
