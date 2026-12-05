import TarwinPower
import TarwinThermal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The pressure fan-out is on the kernel's thermal policy path. These
/// benchmarks prove that the fixed capacity backing it does not become cost:
/// publication follows live subscribers, and registration is a fixed-slot
/// operation independent of how many generations came before it.
final class ThermalPressureScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private static func batches(
    iterations: Int, batch: Int, operation: (Int) -> Void
  ) -> [UInt64] {
    var result: [UInt64] = []
    var start = nanoseconds()
    for iteration in 0..<iterations {
      operation(iteration)
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        result.append(end - start)
        start = end
      }
    }
    return result
  }

  private static func checkScale(
    _ batches: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batches.count, iterations / batch, file: file, line: line)
    let half = batches.count / 2
    guard let first = batches[..<half].min(), let last = batches[half...].min() else {
      XCTFail("too few batches", file: file, line: line)
      return
    }
    print("\(name) batch times (ns per \(batch)): \(batches)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) operations",
      file: file, line: line)
  }

  func testSubscriptionRegisterAndUnregisterCostDoesNotGrowAtScale() {
    withThermalBroadcaster(64) { broadcaster in
      var failures = 0
      let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
        let id = broadcaster.register(owner: 7, subscriber: UInt64(iteration + 1))
        if id == 0 || !broadcaster.unregister(owner: 7, id: id) { failures &+= 1 }
      }
      XCTAssertEqual(failures, 0)
      Self.checkScale(
        measured, batch: 1_000, iterations: 8_000,
        "thermal-pressure register+unregister")
    }
  }

  func testPublishAndDrainCostDoesNotGrowWithSubscriberCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withThermalBroadcaster(capacity) { broadcaster in
        XCTAssertNotEqual(broadcaster.register(owner: 7, subscriber: 10), 0)
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
          let publication = broadcaster.publishChange(
            band: iteration & 1 == 0 ? .fair : .serious,
            evaluatedAt: UInt64(iteration + 1), complete: true)
          let batch = broadcaster.drain(limit: 1) { _, notice in
            notice.level == (iteration & 1 == 0 ? 1 : 2) ? .delivered : .gone
          }
          if !publication.changed || batch.delivered != 1 || batch.remaining != 0 {
            failures &+= 1
          }
        }
        XCTAssertEqual(failures, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print(
      "thermal-pressure publish+drain quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-pressure publish+drain cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  func testPropagationCostDoesNotGrowWithClusterCapacity() {
    let limits = ClusterThermalLimits(
      nominalHz: 3_000, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
      windowNs: 1_000, utilityBackgroundNs: 250, userInitiatedNs: 500)!
    func measure(_ capacity: Int) -> UInt64 {
      withThermalPropagationTable(capacity) { table in
        XCTAssertTrue(table.register(cluster: 0, limits: limits))
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
          let band: ThermalBand = iteration & 1 == 0 ? .fair : .serious
          let evaluation = ThermalZoneEvaluation(
            band: band, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
          let round = table.propagate(
            evaluation: evaluation,
            programFrequency: { _, evaluation in
              ThermalFrequencyApplication(
                measuredBand: evaluation.band, inputComplete: evaluation.complete,
                ceilingHz: evaluation.band == .fair ? 2_400 : 1_600,
                actuatorAccepted: true, cpuThrottlePercent: 20)
            },
            frequencyKept: { _, _ in true },
            enforce: { cluster, _ in
              if cluster != 0 { failures &+= 1 }
            })
          if round.targets != 1 || round.programmed != 1 || round.frequencyEnforced != 1 {
            failures &+= 1
          }
        }
        XCTAssertEqual(failures, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print(
      "thermal-propagation quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-propagation cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  func testFrequencyEvidenceRefreshCostDoesNotGrowWithClusterCapacity() {
    let limits = ClusterThermalLimits(
      nominalHz: 3_000, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
      windowNs: 1_000, utilityBackgroundNs: 250, userInitiatedNs: 500)!
    let evaluation = ThermalZoneEvaluation(
      band: .fair, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
    func measure(_ capacity: Int) -> UInt64 {
      withThermalPropagationTable(capacity) { table in
        XCTAssertTrue(table.register(cluster: 0, limits: limits))
        _ = table.propagate(
          evaluation: evaluation,
          programFrequency: { _, evaluation in
            ThermalFrequencyApplication(
              measuredBand: evaluation.band, inputComplete: evaluation.complete,
              ceilingHz: 2_400, actuatorAccepted: true, cpuThrottlePercent: 20)
          },
          frequencyKept: { _, _ in false },
          enforce: { _, _ in })
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
          let refresh = table.refreshFrequencyEvidence(
            cluster: 0, ceilingKept: iteration & 1 == 0
          ) { cluster, _ in
            if cluster != 0 { failures &+= 1 }
          }
          if refresh?.changed != true { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print(
      "thermal-evidence-refresh quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-evidence-refresh cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// A thermal revision reads and republishes the same fixed nine-word page
  /// however many evaluations came before it; history must not become cost.
  func testPowerPageThermalRevisionCostDoesNotGrowAtScale() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    let baseline = PowerSample(
      percent: 80, state: 1, external: 0, thermal: .nominal, lowPower: false,
      timeToEmpty: 0, timeToFull: 0, drawMilliwatts: 1_000, cpuThrottle: 0,
      gpuThrottle: 0, updated: 0)!
    XCTAssertTrue(writer.publish(baseline, notify: {}))
    let evaluation = ThermalZoneEvaluation(
      band: .serious, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
    var failures = 0
    let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
      let time = UInt64(iteration + 1)
      if !writer.publishThermalEvaluation(evaluation, cpuThrottle: 33, at: time, notify: {})
        || readPowerPage(UnsafeRawBufferPointer(page))?.updated != time
      {
        failures &+= 1
      }
    }
    XCTAssertEqual(failures, 0)
    Self.checkScale(measured, batch: 1_000, iterations: 8_000, "power-page thermal revision")
  }
}
