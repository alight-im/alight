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
      if let stamped = BlockQosCommands.stamped(command, threading: &threading) {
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

  /// The whole public submission path — resolve, stamp and enqueue — inside
  /// a device whose live scheduler occupancy does not change. Thirty-two
  /// reads stay queued throughout: every iteration admits one, issues one
  /// and completes one. Submission history and operation IDs grow while the
  /// ready trees hold the same shape, so growth across the run is cost the
  /// history itself added, not a deeper live queue. Dispatch and completion
  /// are part of the measured step because they are what keep that shape
  /// constant; they exercise the same fixed-summary scheduler paths every
  /// time. Assertions live outside the timed loop.
  func testQueueSubmissionCostDoesNotGrowWithSubmissionHistory() {
    let slab = QosTestSlotSlab(count: 64)
    var q = BlockQueue(
      limits: BlockLimits(
        capacity: 4096, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
        discard: true, zero: true, readOnly: false, atomicUnit: 1)!,
      queueCount: 1, pendingLimit: 64, depth: 4, slots: slab.slots)!
    for index in 0..<32 {
      let id = q.enqueue(
        BlockCommand(op: .read, lba: UInt64(index * 8), blocks: 1, qos: .standard, queue: 0))
      XCTAssertNotEqual(id, 0)
    }

    let iterations = 160_000
    let batch = 20_000
    var batchTimes: [UInt64] = []
    var threading = ModelThreading(
      effective: BlockThreadClass.standard, ceiling: BlockThreadClass.deadline)
    var submitFailures = 0
    var dispatchFailures = 0
    var completeFailures = 0
    var completions = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let command = BlockCommand(
        op: .read, lba: UInt64((iteration % 512) * 8), blocks: 1, qos: .standard, queue: 0)
      if let id = BlockQosSubmission.stamped(
        &q, command, requested: .standard, threading: &threading), id != 0
      {
        let issued = q.dispatch(0)
        if issued == 0 {
          dispatchFailures += 1
        } else if q.complete(0, q.epoch, issued) {
          completions += 1
        } else {
          completeFailures += 1
        }
      } else {
        submitFailures += 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(submitFailures, 0)
    XCTAssertEqual(dispatchFailures, 0)
    XCTAssertEqual(completeFailures, 0)
    XCTAssertEqual(completions, iterations)
    checkBatches(batchTimes, batch: batch, "block QoS queue submission")
  }

  /// The production process-ceiling resolution path: one execution report,
  /// one fixed-table lookup and the enforcement mapping. Occupancy stays at
  /// thousands of live process projections for the whole run. If resolution
  /// scanned process history or table capacity, later batches would grow;
  /// the assertions remain outside the timed loop.
  func testProcessCeilingResolutionCostDoesNotGrowWithProjectedProcesses() {
    let projectionCount = 4096
    let storage = QosCeilingStorage(slotCount: projectionCount, bucketCount: projectionCount)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(report: nil)
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    var processIDs: [UInt64] = []
    processIDs.reserveCapacity(projectionCount)
    for index in 0..<projectionCount {
      // Nonsequential IDs keep this from measuring one convenient bucket or
      // insertion-order layout. The directory's mixer is part of the path.
      let process = UInt64(index + 1) &* 1_000_003 &+ 17
      processIDs.append(process)
      XCTAssertTrue(
        threading.apply(ioCeiling: UInt8(truncatingIfNeeded: index % 6), process: process))
    }
    XCTAssertEqual(threading.processCount, projectionCount)

    let iterations = 160_000
    let batch = 20_000
    var batchTimes: [UInt64] = []
    var missing = 0
    var stampRanks = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let process = processIDs[iteration % projectionCount]
      threading.context.report = BlockQosExecutionReport(
        effectiveClass: UInt8(truncatingIfNeeded: iteration / 7), process: process)
      if let report = threading.threadReport() {
        stampRanks += blockClassRank(
          IoQos(threadQos: report.effectiveClass, ioCeiling: report.ioCeiling))
      } else {
        missing += 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(missing, 0)
    XCTAssertGreaterThan(stampRanks, 0)
    checkBatches(batchTimes, batch: batch, "block QoS process-ceiling resolution")
  }

  /// Lifecycle publication is rarer than submission, but it is still a
  /// kernel hot path with no right to scan history. Existing projections are
  /// updated at constant occupancy; removal plus re-admission exercises the
  /// same fixed bucket links a process replacement takes.
  func testCeilingPublicationCostDoesNotGrowWithProjectedProcesses() {
    let projectionCount = 4096
    let storage = QosCeilingStorage(slotCount: projectionCount, bucketCount: projectionCount)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(report: nil)
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    var processIDs: [UInt64] = []
    processIDs.reserveCapacity(projectionCount)
    for index in 0..<projectionCount {
      let process = UInt64(index + 1) &* 1_000_003 &+ 17
      processIDs.append(process)
      XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.standard, process: process))
    }

    let iterations = 160_000
    let batch = 20_000
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let process = processIDs[iteration % projectionCount]
      if !threading.apply(
        ioCeiling: UInt8(truncatingIfNeeded: iteration / 11), process: process)
      {
        failures += 1
      }
      if iteration % 16 == 0 {
        // Replace one projection in place at the same occupancy. The pair is
        // inside the measured operation because exact teardown/admission is
        // the lifecycle mutation this table exists for.
        if !threading.remove(process: process)
          || !threading.apply(ioCeiling: BlockThreadClass.utility, process: process)
        {
          failures += 1
        }
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(threading.processCount, projectionCount)
    checkBatches(batchTimes, batch: batch, "block QoS ceiling publication")
  }
}
