import Foundation
import XCTest

@testable import TarwinSchedEnergy

private func accountingState(
  performance: UInt32, frequencyHz: UInt64, powerMicrowatts: UInt32
) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: frequencyHz, domainCapacityPpb: performance,
    machineCapacityPpb: performance, energyMicrowattsPerReferenceCPU: powerMicrowatts,
    powerMicrowatts: powerMicrowatts)
}

private func validPoint() -> SchedulerCPUEnergyPoint {
  SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!
}

/// Behavioral and scale tests for the exact section 26.5 CPU-energy model.
final class EnergyAccountingModelTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func build(
    cpus: [PerformanceCPUInput], states: [CPUPerformanceState],
    pointCapacity: Int, rangeCapacity: Int,
    pointsOut: inout [SchedulerCPUEnergyPoint], rangesOut: inout [SchedulerCPUEnergyRange]
  ) -> SchedulerEnergyAccountingBuild {
    pointsOut = [SchedulerCPUEnergyPoint](repeating: validPoint(), count: pointCapacity)
    rangesOut = [SchedulerCPUEnergyRange](
      repeating: SchedulerCPUEnergyRange(offset: 0, count: 0), count: rangeCapacity)
    return cpus.withUnsafeBufferPointer { cpuBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        pointsOut.withUnsafeMutableBufferPointer { pointBuffer in
          rangesOut.withUnsafeMutableBufferPointer { rangeBuffer in
            buildSchedulerCPUEnergyAccountingModel(
              cpus: cpuBuffer, normalizedStates: stateBuffer,
              points: pointBuffer, ranges: rangeBuffer)
          }
        }
      }
    }
  }

  func testBuildProducesExactPerCPUFrequencyPowerTables() throws {
    var states = [
      accountingState(performance: 600, frequencyHz: 2_000_000_000, powerMicrowatts: 900),
      accountingState(performance: 100, frequencyHz: 500_000_000, powerMicrowatts: 200),
      accountingState(performance: 300, frequencyHz: 1_000_000_000, powerMicrowatts: 450),
      accountingState(performance: 500, frequencyHz: 800_000_000, powerMicrowatts: 500),
      accountingState(performance: 200, frequencyHz: 400_000_000, powerMicrowatts: 220),
    ]
    let cpus = [
      PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 0, count: 3)),
      PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 5, count: 0)),
      PerformanceCPUInput(cluster: 1, states: PerformanceStateRange(offset: 3, count: 2)),
    ]
    var points: [SchedulerCPUEnergyPoint] = []
    var ranges: [SchedulerCPUEnergyRange] = []
    let build = build(
      cpus: cpus, states: states, pointCapacity: 5, rangeCapacity: 3,
      pointsOut: &points, rangesOut: &ranges)

    XCTAssertEqual(build, .built(cpuCount: 3, pointCount: 5))
    XCTAssertEqual(ranges[0], SchedulerCPUEnergyRange(offset: 0, count: 3))
    XCTAssertEqual(ranges[1], SchedulerCPUEnergyRange(offset: 3, count: 0))
    XCTAssertEqual(ranges[2], SchedulerCPUEnergyRange(offset: 3, count: 2))
    XCTAssertEqual(points.map(\.frequencyHz), [
      500_000_000, 1_000_000_000, 2_000_000_000, 400_000_000, 800_000_000,
    ])
    XCTAssertEqual(points.map(\.powerMicrowatts), [200, 450, 900, 220, 500])

    // The accounting copy is independent of later mutation of the normalized
    // placement table from which it was built.
    states[0] = accountingState(performance: 600, frequencyHz: 2_000_000_000, powerMicrowatts: 1)
    try points.withUnsafeBufferPointer { pointBuffer in
      try ranges.withUnsafeBufferPointer { rangeBuffer in
        let model = try XCTUnwrap(SchedulerCPUEnergyAccountingModel(
          points: pointBuffer, ranges: rangeBuffer))
        XCTAssertEqual(model.cpuCount, 3)
        XCTAssertEqual(model.powerMicrowatts(cpu: 0, frequencyHz: 2_000_000_000), 900)
        XCTAssertEqual(model.powerMicrowatts(cpu: 0, frequencyHz: 999_999_999), nil)
        XCTAssertEqual(model.powerMicrowatts(cpu: 1, frequencyHz: 400_000_000), nil)
        XCTAssertEqual(model.powerMicrowatts(cpu: 2, frequencyHz: 800_000_000), 500)
        XCTAssertEqual(model.powerMicrowatts(cpu: 3, frequencyHz: 800_000_000), nil)
        XCTAssertEqual(model.frequencyPoints(cpu: 1)?.count, 0)
      }
    }
  }

  func testDuplicateObservedFrequencyFailsClosedAfterSorting() {
    let states = [
      accountingState(performance: 500, frequencyHz: 1_000_000_000, powerMicrowatts: 600),
      accountingState(performance: 200, frequencyHz: 400_000_000, powerMicrowatts: 240),
      accountingState(performance: 600, frequencyHz: 1_000_000_000, powerMicrowatts: 700),
    ]
    let cpus = [PerformanceCPUInput(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 3))]
    var points: [SchedulerCPUEnergyPoint] = []
    var ranges: [SchedulerCPUEnergyRange] = []
    let build = build(
      cpus: cpus, states: states, pointCapacity: 3, rangeCapacity: 1,
      pointsOut: &points, rangesOut: &ranges)
    XCTAssertEqual(build, .refused(.invalidStateModel(cpu: 0)))
  }

  func testBuildRejectsMalformedGeometryAndStorage() {
    let states = [
      accountingState(performance: 100, frequencyHz: 400_000_000, powerMicrowatts: 200),
      accountingState(performance: 200, frequencyHz: 800_000_000, powerMicrowatts: 500),
    ]
    let validCPU = PerformanceCPUInput(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 2))
    var points: [SchedulerCPUEnergyPoint] = []
    var ranges: [SchedulerCPUEnergyRange] = []

    XCTAssertEqual(
      build(cpus: [], states: states, pointCapacity: 2, rangeCapacity: 1,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.malformedStorage))
    XCTAssertEqual(
      build(cpus: [PerformanceCPUInput](repeating: validCPU, count: 4_097), states: states,
        pointCapacity: 2, rangeCapacity: 4_097, pointsOut: &points, rangesOut: &ranges),
      .refused(.tooManyCPUs))
    XCTAssertEqual(
      build(cpus: [validCPU], states: states, pointCapacity: 2, rangeCapacity: 0,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.malformedStorage))
    XCTAssertEqual(
      build(cpus: [PerformanceCPUInput(
        cluster: 0, states: PerformanceStateRange(offset: 1, count: 2))],
        states: states, pointCapacity: 2, rangeCapacity: 1,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.invalidStateRange(cpu: 0)))
    XCTAssertEqual(
      build(cpus: [validCPU], states: states, pointCapacity: 1, rangeCapacity: 1,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.outputStorageTooSmall))

    let zeroFrequency = [
      accountingState(performance: 100, frequencyHz: 0, powerMicrowatts: 200),
    ]
    XCTAssertEqual(
      build(cpus: [PerformanceCPUInput(
        cluster: 0, states: PerformanceStateRange(offset: 0, count: 1))],
        states: zeroFrequency, pointCapacity: 1, rangeCapacity: 1,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.invalidStateModel(cpu: 0)))
    let zeroPower = [
      accountingState(performance: 100, frequencyHz: 400_000_000, powerMicrowatts: 0),
    ]
    XCTAssertEqual(
      build(cpus: [PerformanceCPUInput(
        cluster: 0, states: PerformanceStateRange(offset: 0, count: 1))],
        states: zeroPower, pointCapacity: 1, rangeCapacity: 1,
        pointsOut: &points, rangesOut: &ranges),
      .refused(.invalidStateModel(cpu: 0)))
  }

  func testModelValidationRefusesUnsortedDuplicateOrMalformedTables() throws {
    let low = try XCTUnwrap(SchedulerCPUEnergyPoint(
      frequencyHz: 400_000_000, powerMicrowatts: 200))
    let high = try XCTUnwrap(SchedulerCPUEnergyPoint(
      frequencyHz: 800_000_000, powerMicrowatts: 500))
    let validRange = SchedulerCPUEnergyRange(offset: 0, count: 2)

    var ascending = [low, high]
    var ranges = [validRange]
    var model = ascending.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNotNil(model)

    var descending = [high, low]
    model = descending.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNil(model)

    var duplicate = [low, low]
    model = duplicate.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNil(model)

    ranges = [SchedulerCPUEnergyRange(offset: -1, count: 2)]
    model = ascending.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNil(model)

    ranges = [SchedulerCPUEnergyRange(offset: 1, count: 2)]
    model = ascending.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNil(model)

    ranges = [SchedulerCPUEnergyRange(offset: 2, count: 0)]
    model = ascending.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        SchedulerCPUEnergyAccountingModel(points: pointBuffer, ranges: rangeBuffer)
      }
    }
    XCTAssertNotNil(model)
  }

  /// Measure exact lookup on the final CPU of a machine whose model has
  /// `cpus` independent four-state tables. Lookup must depend on the one
  /// table's small static size, never on the number of CPUs in the machine.
  private func measureLookup(cpus: Int) -> Double {
    var points = [SchedulerCPUEnergyPoint]()
    var ranges = [SchedulerCPUEnergyRange]()
    points.reserveCapacity(cpus * 4)
    ranges.reserveCapacity(cpus)
    for cpu in 0..<cpus {
      ranges.append(SchedulerCPUEnergyRange(offset: points.count, count: 4))
      for state in 0..<4 {
        points.append(SchedulerCPUEnergyPoint(
          frequencyHz: UInt64(100_000_000 + cpu % 17 * 1_000_000 + state * 100_000_000),
          powerMicrowatts: UInt32(100 + state * 50))!)
      }
    }
    var sink = UInt64(0)
    let batches = 10
    let rounds = 2_000
    var best = UInt64.max
    points.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let model = SchedulerCPUEnergyAccountingModel(
          points: pointBuffer, ranges: rangeBuffer)
        else {
          XCTFail("valid machine model must validate")
          return
        }
        let cpu = cpus - 1
        let frequency = UInt64(100_000_000 + cpu % 17 * 1_000_000 + 2 * 100_000_000)
        for _ in 0..<batches {
          let start = Self.nanoseconds()
          for _ in 0..<rounds {
            sink &+= UInt64(model.powerMicrowatts(cpu: cpu, frequencyHz: frequency) ?? 0)
          }
          best = min(best, Self.nanoseconds() - start)
        }
      }
    }
    XCTAssertNotEqual(sink, 0)
    print("cpus \(cpus): energy lookup \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testLookupCostIsIndependentOfMachineCPUCount() {
    let few = measureLookup(cpus: 16)
    let many = measureLookup(cpus: 4_096)
    // Both lookups binary-search one four-state table. Cache effects may add
    // a bounded constant; a machine-wide scan would be hundreds of times.
    XCTAssertLessThan(many, few * 4 + 1000)
  }
}
