import XCTest
@testable import TarwinDeviceKit

/// Tests for the DK-0050 removal diagnostic: exact outstanding-request
/// ownership across the manager runtime's removal path (DV-164).
final class DeviceKitRemovalDiagnosticsTests: XCTestCase {
  private func candidate() -> MatchCandidate {
    MatchCandidate(
      package: "pkg", driver: "drv",
      dictionary: MatchDictionary(forms: [("pci.class", .scalar(.u64(3)))], score: 100)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func stable(_ low: UInt64) -> StableNodeID {
    StableNodeID(high: 0, low: low)
  }

  private func identity() -> DriverIdentity {
    DriverIdentity(package: "pkg", driver: "drv")
  }

  private func startNode(
    _ runtime: inout DeviceKitManagerRuntime, _ node: UInt64, instance: UInt64
  ) {
    _ = runtime.nodeDiscovered(
      node: node, stableID: stable(node), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(node, at: 1)
    _ = runtime.driverStarted(
      node: node, identity: identity(), model: .perDevice, instance: instance,
      families: ["Block"], at: 1)
    _ = runtime.drainLogs()
  }

  private func removalDiagnosticEvents(_ runtime: inout DeviceKitManagerRuntime)
    -> [DeviceKitLogEvent]
  {
    runtime.drainLogs().filter {
      if case .deviceRemovedWithOutstandingRequests = $0.payload { return true }
      return false
    }
  }

  func testRemovalWithOutstandingRequestsEmitsExactDiagnostic() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.outstandingRequests(node: 1, count: 5)
    _ = runtime.nodeRemoved(1, at: 2_000)
    let events = removalDiagnosticEvents(&runtime)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.category, .lifecycle)
    XCTAssertEqual(events.first?.level, .notice)
    XCTAssertEqual(events.first?.node, 1)
    XCTAssertEqual(events.first?.stableID, stable(1))
    XCTAssertEqual(
      events.first?.payload, .deviceRemovedWithOutstandingRequests(outstanding: 5))
  }

  func testRemovalDiagnosticIsExactlyOnceAcrossRepeatedRemovalEvents() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.outstandingRequests(node: 1, count: 3)
    _ = runtime.nodeRemoved(1, at: 2_000)
    _ = runtime.nodeRemoved(1, at: 2_001)
    XCTAssertEqual(removalDiagnosticEvents(&runtime).count, 1)
  }

  func testRemovalWithNoOutstandingRequestsEmitsNothing() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.outstandingRequests(node: 1, count: 4)
    runtime.outstandingRequests(node: 1, count: 0)
    _ = runtime.nodeRemoved(1, at: 2_000)
    XCTAssertTrue(removalDiagnosticEvents(&runtime).isEmpty)
  }

  func testRemovalNeverReportedEmitsNothing() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    _ = runtime.nodeRemoved(1, at: 2_000)
    XCTAssertTrue(removalDiagnosticEvents(&runtime).isEmpty)
  }

  func testReportsForUnknownAndRemovedNodesAreInert() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.outstandingRequests(node: 99, count: 8)
    runtime.outstandingRequests(node: 1, count: 2)
    _ = runtime.nodeRemoved(1, at: 2_000)
    _ = runtime.drainLogs()
    runtime.outstandingRequests(node: 1, count: 6)
    XCTAssertEqual(runtime.outstandingRequestCount(of: 1), 0)
    XCTAssertEqual(runtime.outstandingRequestCount(of: 99), 0)
  }

  func testRemovalOfOneNodeDoesNotDisturbAnothersCount() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    startNode(&runtime, 2, instance: 8)
    runtime.outstandingRequests(node: 1, count: 2)
    runtime.outstandingRequests(node: 2, count: 9)
    _ = runtime.nodeRemoved(1, at: 2_000)
    XCTAssertEqual(runtime.outstandingRequestCount(of: 2), 9)
  }

  func testDiagnosticCarriesExactDiagnosticCode() {
    XCTAssertEqual(
      DeviceKitLogPayload.deviceRemovedWithOutstandingRequests(outstanding: 1).diagnosticCode,
      .deviceRemovedWithOutstandingRequests)
    XCTAssertEqual(DeviceKitDiagnosticCode.deviceRemovedWithOutstandingRequests.rawValue, 50)
  }

  func testDiagnosticCodeMappingCoversTheNormativePayloads() {
    XCTAssertEqual(
      DeviceKitLogPayload.restart(cause: .crash, durationMilliseconds: 1, ordinal: 1)
        .diagnosticCode,
      .driverRestarted)
    XCTAssertEqual(
      DeviceKitLogPayload.restartBudgetExhausted(cause: .hung, failures: 5).diagnosticCode,
      .restartBudgetExhausted)
    XCTAssertEqual(
      DeviceKitLogPayload.matchFailure(.noDriver).diagnosticCode, .noDriverMatches)
    XCTAssertNil(DeviceKitLogPayload.stateChange(from: nil, to: .discovered).diagnosticCode)
  }

  func testSharedProcessRemovalAttributesDiagnosticToExactNode() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(1, at: 1)
    _ = runtime.driverStarted(
      node: 1, identity: identity(), model: .shared, instance: 7, families: ["Block"], at: 1)
    _ = runtime.nodeDiscovered(
      node: 2, stableID: stable(2), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(2, at: 1)
    _ = runtime.driverStarted(
      node: 2, identity: identity(), model: .shared, instance: 7, families: ["Block"], at: 1)
    _ = runtime.drainLogs()
    runtime.outstandingRequests(node: 2, count: 4)
    _ = runtime.nodeRemoved(2, at: 2_000)
    let events = removalDiagnosticEvents(&runtime)
    XCTAssertEqual(events.map(\.node), [2])
  }
}
