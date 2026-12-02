import TarwinDevice
import XCTest

private struct RestartPlatform: DriverRestartPlatform {
  var events: [String] = []
  var failOnce: [String: Int] = [:]
  var removed = false

  private mutating func step(_ name: String) -> Bool {
    events.append(name)
    if (failOnce[name] ?? 0) > 0 {
      failOnce[name]! -= 1
      return false
    }
    return true
  }
  mutating func preserveOutstandingRequests() -> Bool { step("preserve") }
  mutating func quiesceInterrupts() -> Bool { step("interrupts") }
  mutating func revokeMmio() -> Bool { step("mmio") }
  mutating func retireDma() -> Bool { step("dma") }
  mutating func resetDevice() -> Bool { step("reset") }
  mutating func replayBlockRequests() -> Bool { step("block") }
  mutating func resumeNetworkQueues() -> Bool { step("network") }
  mutating func signalStreamOverrun() -> Bool { step("overrun") }
  mutating func completeDeviceRemoved() {
    events.append("removed")
    removed = true
  }
}

final class DriverRestartTests: XCTestCase {
  func testTeardownOrderRetryAndReplacementResume() {
    var platform = RestartPlatform()
    platform.failOnce["dma"] = 1
    var coordinator = DeviceRestartCoordinator(group: 7, epoch: 20, budget: .storage)!

    XCTAssertFalse(coordinator.begin(failure: .hung, at: 100, platform: &platform))
    XCTAssertEqual(coordinator.phase, .stopping(.dma))
    XCTAssertEqual(platform.events, ["preserve", "interrupts", "mmio", "dma"])
    XCTAssertFalse(coordinator.admitsReplacement(group: 7, epoch: 21))

    XCTAssertTrue(coordinator.advanceStop(platform: &platform))
    XCTAssertEqual(
      platform.events, ["preserve", "interrupts", "mmio", "dma", "dma", "reset"])
    XCTAssertEqual(coordinator.phase, .awaitingReplacement)
    XCTAssertFalse(coordinator.admitsReplacement(group: 8, epoch: 21))
    XCTAssertFalse(coordinator.admitsReplacement(group: 7, epoch: 20))
    XCTAssertTrue(coordinator.admitsReplacement(group: 7, epoch: 21))

    platform.failOnce["network"] = 1
    XCTAssertNil(coordinator.resume(group: 7, epoch: 21, at: 450, platform: &platform))
    XCTAssertEqual(coordinator.phase, .resuming(.network))
    XCTAssertEqual(Array(platform.events.suffix(3)), ["reset", "block", "network"])

    guard let report = coordinator.resume(group: 7, epoch: 21, at: 450, platform: &platform)
    else { return XCTFail("idempotent network resume was not retried") }
    XCTAssertEqual(report.failure, .hung)
    XCTAssertEqual(report.startedAt, 100)
    XCTAssertEqual(report.resumedAt, 450)
    XCTAssertEqual(report.elapsedMilliseconds, 350)
    XCTAssertFalse(report.missedBudget)
    XCTAssertEqual(coordinator.phase, .running)
    XCTAssertEqual(coordinator.epoch, 21)
    XCTAssertEqual(coordinator.restartCount, 1)
    XCTAssertEqual(Array(platform.events.suffix(4)), ["block", "network", "network", "overrun"])
  }

  func testBudgetIsMeasuredWithoutFailingResumedService() {
    var platform = RestartPlatform()
    var coordinator = DeviceRestartCoordinator(group: 3, epoch: 1, budget: .network)!
    XCTAssertTrue(coordinator.begin(failure: .terminated, at: 10, platform: &platform))
    guard let report = coordinator.resume(group: 3, epoch: 2, at: 1_011, platform: &platform)
    else { return XCTFail() }
    XCTAssertEqual(report.elapsedMilliseconds, 1_001)
    XCTAssertTrue(report.missedBudget)
    XCTAssertEqual(coordinator.phase, .running)
  }

  func testSurpriseRemovalCompletesPendingOperationsAndForbidsReplacement() {
    var platform = RestartPlatform()
    var coordinator = DeviceRestartCoordinator(group: 9, epoch: 40, budget: .storage)!
    coordinator.remove(platform: &platform)
    XCTAssertTrue(platform.removed)
    XCTAssertEqual(
      platform.events, ["preserve", "interrupts", "mmio", "dma", "removed"])
    XCTAssertEqual(coordinator.phase, .removed)
    XCTAssertFalse(coordinator.admitsReplacement(group: 9, epoch: 41))
    XCTAssertNil(coordinator.resume(group: 9, epoch: 41, at: 0, platform: &platform))
  }

  func testDmaFaultRestartReportsD0003OnceWithTheFencedEpoch() {
    var platform = RestartPlatform()
    var coordinator = DeviceRestartCoordinator(group: 5, epoch: 18, budget: .storage)!
    var diagnostics: [DeviceDiagnostic] = []
    XCTAssertTrue(
      coordinator.begin(failure: .dmaFault, at: 20, platform: &platform) { diagnostic in
        diagnostics.append(diagnostic)
      })
    XCTAssertFalse(
      coordinator.begin(failure: .terminated, at: 21, platform: &platform) { diagnostic in
        diagnostics.append(diagnostic)
      })
    XCTAssertEqual(diagnostics, [
      DeviceDiagnostic(code: .dmaFault, group: 5, epoch: 18, failure: .dmaFault)
    ])
    guard let report = coordinator.resume(group: 5, epoch: 19, at: 100, platform: &platform)
    else { return XCTFail() }
    XCTAssertEqual(report.failure, .dmaFault)
  }

  func testRestartCannotBeginTwiceOrBeforeTeardown() {
    var platform = RestartPlatform()
    var coordinator = DeviceRestartCoordinator(group: 1, epoch: 1, budget: .input)!
    XCTAssertTrue(coordinator.begin(failure: .terminated, at: 0, platform: &platform))
    XCTAssertFalse(coordinator.begin(failure: .hung, at: 1, platform: &platform))
    XCTAssertNil(coordinator.resume(group: 1, epoch: 1, at: 1, platform: &platform))
    XCTAssertEqual(platform.events.filter { $0 == "preserve" }.count, 1)
  }

  /// Device-suite fault injection for every teardown primitive: a lost or
  /// uncertain acknowledgement leaves the coordinator at that exact step,
  /// admits no replacement, and retries only the uncertain primitive. Every
  /// completed destructive operation before it happens exactly once.
  func testEveryTeardownStepRetriesOnlyTheUncertainPrimitive() {
    for injected in ["preserve", "interrupts", "mmio", "dma", "reset"] {
      var platform = RestartPlatform()
      platform.failOnce[injected] = 1
      var coordinator = DeviceRestartCoordinator(group: 21, epoch: 30, budget: .storage)!

      XCTAssertFalse(coordinator.begin(failure: .hung, at: 10, platform: &platform))
      XCTAssertFalse(coordinator.admitsReplacement(group: 21, epoch: 31))
      let failedPrefix = Array(
        ["preserve", "interrupts", "mmio", "dma", "reset"].prefix(
          through: ["preserve", "interrupts", "mmio", "dma", "reset"].firstIndex(of: injected)!))
      XCTAssertEqual(platform.events, failedPrefix)

      XCTAssertTrue(coordinator.advanceStop(platform: &platform))
      var expected = ["preserve", "interrupts", "mmio", "dma", "reset"]
      if let index = expected.firstIndex(of: injected) {
        expected.insert(injected, at: index)
      }
      XCTAssertEqual(platform.events, expected)
      for step in ["preserve", "interrupts", "mmio", "dma", "reset"] {
        XCTAssertEqual(
          platform.events.filter { $0 == step }.count, step == injected ? 2 : 1,
          "\(step) repeated incorrectly when \(injected) was uncertain")
      }
      XCTAssertEqual(coordinator.phase, .awaitingReplacement)
      XCTAssertTrue(coordinator.admitsReplacement(group: 21, epoch: 31))
    }
  }

  /// Device-suite fault injection for every resume primitive: replay,
  /// network-queue recovery and the single stream gap notification are each
  /// idempotent. A lost completion does not duplicate earlier recovery work
  /// or turn the preserved requests into application errors.
  func testEveryResumeStepRetriesOnlyTheUncertainPrimitive() {
    for injected in ["block", "network", "overrun"] {
      var platform = RestartPlatform()
      var coordinator = DeviceRestartCoordinator(group: 22, epoch: 40, budget: .network)!
      XCTAssertTrue(coordinator.begin(failure: .terminated, at: 100, platform: &platform))
      platform.events.removeAll()
      platform.failOnce[injected] = 1

      XCTAssertNil(coordinator.resume(group: 22, epoch: 41, at: 200, platform: &platform))
      let failedPrefix = Array(
        ["block", "network", "overrun"].prefix(
          through: ["block", "network", "overrun"].firstIndex(of: injected)!))
      XCTAssertEqual(platform.events, failedPrefix)

      guard let report = coordinator.resume(group: 22, epoch: 41, at: 200, platform: &platform)
      else { return XCTFail("uncertain \(injected) step did not retry") }
      XCTAssertFalse(report.missedBudget)
      var expected = ["block", "network", "overrun"]
      if let index = expected.firstIndex(of: injected) {
        expected.insert(injected, at: index)
      }
      XCTAssertEqual(platform.events, expected)
      for step in ["block", "network", "overrun"] {
        XCTAssertEqual(
          platform.events.filter { $0 == step }.count, step == injected ? 2 : 1,
          "\(step) repeated incorrectly when \(injected) was uncertain")
      }
      XCTAssertEqual(coordinator.phase, .running)
    }
  }
}
