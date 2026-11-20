import XCTest

@testable import TvGpuGuest

final class TvGpuDiagnosticsTests: XCTestCase {
  func testFaultReportScopeRulesRejectUnknownOrOvernarrowIdentities() {
    XCTAssertNil(TvGpuLaneIdentity(adapter: 0, queue: 1))
    XCTAssertNil(TvGpuLaneIdentity(adapter: 1, queue: 0))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .command, adapter: 0, context: 2, queue: 3, serial: 4,
        kind: .executionFailure, addressClass: .gpuVirtual, recoveryPossible: true))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .command, adapter: 1, context: 2, queue: 3, serial: 0,
        kind: .executionFailure, addressClass: .gpuVirtual, recoveryPossible: true))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .queue, adapter: 1, context: 2, queue: 0,
        kind: .transportCorruption, addressClass: .none, recoveryPossible: false))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .queue, adapter: 1, context: 2, queue: 3, serial: 4,
        kind: .transportCorruption, addressClass: .none, recoveryPossible: false))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .context, adapter: 1, context: 0, queue: 3,
        kind: .reset, addressClass: .none, recoveryPossible: true))
    XCTAssertNil(
      TvGpuFaultReport(
        scope: .device, adapter: 1, context: 2, queue: 3, serial: 4,
        kind: .removal, addressClass: .none, recoveryPossible: false))

    let command = TvGpuFaultReport(
      scope: .command, adapter: 1, context: 2, queue: 3, serial: 4,
      kind: .executionFailure, addressClass: .gpuVirtual, recoveryPossible: true)
    XCTAssertEqual(command?.scope, .command)
    XCTAssertEqual(command?.addressClass, .gpuVirtual)
    XCTAssertTrue(command?.recoveryPossible == true)
    XCTAssertNotNil(
      TvGpuFaultReport(
        scope: .device, adapter: 1, context: 0, queue: 0,
        kind: .removal, addressClass: .none, recoveryPossible: false))
  }

  func testCountersSaturateAndRetainOnlyAggregatePresentationEvidence() {
    var counters = TvGpuLaneCounters()
    counters.setMemoryPressure(bytes: 900)
    counters.recordReset()
    counters.recordPowerTransition()
    counters.recordPresentationLatency(nanoseconds: 10)
    counters.recordPresentationLatency(nanoseconds: .max)
    counters.recordPresentationLatency(nanoseconds: 20)
    XCTAssertEqual(counters.memoryPressureBytes, 900)
    XCTAssertEqual(counters.resets, 1)
    XCTAssertEqual(counters.powerTransitions, 1)
    XCTAssertEqual(counters.presentationLatencySamples, 3)
    XCTAssertEqual(counters.presentationLatencyNanosecondsTotal, .max)
    XCTAssertEqual(counters.presentationLatencyNanosecondsMaximum, .max)
    counters.setMemoryPressure(bytes: 0)
    XCTAssertEqual(counters.memoryPressureBytes, 0)
  }
}
