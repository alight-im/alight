import XCTest

@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class TvGpuLogScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func checkScale(_ batchTimes: [UInt64], batch: Int, iterations: Int, _ label: String) {
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let half = batchTimes.count / 2
    guard let first = batchTimes[1..<half].min(), let second = batchTimes[half...].min()
    else { return }
    print("tvgpu \(label): \(Double(second) / Double(batch)) ns per operation")
    print("tvgpu \(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
  }

  func testLogAdmissionCostDoesNotGrowWithHistory() {
    guard let enabledTriple = TvGpuLogTriple(subsystem: 1, category: 1, level: .info),
      let sampledTriple = TvGpuLogTriple(subsystem: 1, category: 2, level: .debug),
      let unmatchedTriple = TvGpuLogTriple(subsystem: 1, category: 3, level: .fault)
    else {
      XCTFail("log benchmark rules rejected")
      return
    }
    let enable = TvGpuLogListEntry(triple: enabledTriple, action: .enable)
    let sample = TvGpuLogListEntry(triple: sampledTriple, action: .sample)
    let entries = UnsafeMutableBufferPointer<TvGpuLogEntrySlot>.allocate(capacity: 2)
    let points = UnsafeMutableBufferPointer<TvGpuLogPointSlot>.allocate(capacity: 3)
    let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 3)
    entries.initialize(repeating: TvGpuLogEntrySlot())
    points.initialize(repeating: TvGpuLogPointSlot())
    decisions.initialize(repeating: 0)
    defer {
      entries.deinitialize()
      entries.deallocate()
      points.deinitialize()
      points.deallocate()
      decisions.deinitialize()
      decisions.deallocate()
    }
    guard var control = TvGpuLogControl(entries: entries, points: points, decisions: decisions),
      control.registerPoint(0, triple: enabledTriple),
      control.registerPoint(1, triple: unmatchedTriple),
      control.registerPoint(2, triple: sampledTriple),
      control.setEntry(0, entry: enable),
      control.setEntry(1, entry: sample)
    else {
      XCTFail("log benchmark control rejected")
      return
    }
    let iterations = 5000
    let batch = 500
    var times: [UInt64] = []
    var admitted: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if control.shouldLog(0) { admitted &+= 1 }
      if control.shouldLog(1) { admitted &+= 1 }
      if control.shouldLog(2) { admitted &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(
      admitted,
      UInt64(iterations + (iterations + Int(TvGpuLogSampling.interval) - 1) / Int(TvGpuLogSampling.interval)))
    checkScale(times, batch: batch, iterations: iterations, "log admission")
  }
}
