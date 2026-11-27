import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale proof for section 20.2 enforcement. Stamping is on every block
/// submission, so it must remain a constant-time function of the one
/// request being admitted: no allocation, no scan of prior commands and no
/// cost that grows with the submission history of the device.
final class QosScaleBenchmarkTests: XCTestCase {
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
    print("\(name): \(Double(finalBatch) / Double(batch)) ns per stamp in the final batch")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over the run",
      file: file, line: line)
  }

  func testClassStampingCostDoesNotGrowWithSubmissionHistory() {
    let iterations = 160_000
    let batch = 20_000
    let requests: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    var batchTimes: [UInt64] = []
    var stampRanks = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let requested = requests[iteration % requests.count]
      let effective = UInt8(truncatingIfNeeded: iteration / 7)
      let ceiling = UInt8(truncatingIfNeeded: iteration / 11)
      let stamped = BlockQosEnforcement.stampedClass(
        requested: requested, effectiveClass: effective, ioCeiling: ceiling)
      stampRanks += blockClassRank(stamped)
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertGreaterThan(stampRanks, 0)
    checkBatches(batchTimes, batch: batch, "block QoS class stamping")
  }

  func testWholeCommandStampingCostDoesNotGrowWithSubmissionHistory() {
    let iterations = 160_000
    let batch = 20_000
    let requests: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    var batchTimes: [UInt64] = []
    var stampRanks = 0
    var threading = ModelThreading(effective: 0, ceiling: 0)
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      threading.effective = UInt8(truncatingIfNeeded: iteration / 5)
      threading.ceiling = UInt8(truncatingIfNeeded: iteration / 13)
      let command = BlockCommand(
        op: iteration % 2 == 0 ? .read : .write,
        lba: UInt64(truncatingIfNeeded: iteration) * 8,
        blocks: UInt64(iteration % 31 + 1),
        qos: requests[iteration % requests.count], queue: UInt32(iteration % 4))
      if let stamped = BlockQosCommands.stamped(command, threading: threading) {
        stampRanks += blockClassRank(stamped.qos)
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertGreaterThan(stampRanks, 0)
    checkBatches(batchTimes, batch: batch, "block QoS command stamping")
  }
}
