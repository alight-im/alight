import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DriverUpdateCoordinatorTests: XCTestCase {
  private func offer(_ version: String, api: DriverAPIVersion? = nil) -> DriverUpdateOffer {
    DriverUpdateOffer(
      package: "com.tessera.virtio-block", driver: "VirtioBlock", version: version,
      packageDigest: 99, driverAPI: api ?? DriverAPIVersion(year: 26, month: 11)!)
  }

  func testIdlePointIsContinuousAndExactlyOneHundredMilliseconds() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 1_000))
    XCTAssertNil(c.outstandingRequests(0, at: 1_010))
    XCTAssertNil(c.idleTimer(at: 1_109))
    let instruction = c.idleTimer(at: 1_110)
    XCTAssertEqual(instruction?.offer.version, "2")
    XCTAssertEqual(instruction?.stopReason, .update)
    XCTAssertTrue(instruction?.zeroRestartState == true)
  }

  func testRepeatedZeroDoesNotRestartAndNonzeroDoesRestartIdleInterval() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    XCTAssertNil(c.outstandingRequests(0, at: 50))
    XCTAssertNil(c.outstandingRequests(3, at: 100))
    XCTAssertNil(c.outstandingRequests(0, at: 120))
    XCTAssertNil(c.idleTimer(at: 219))
    XCTAssertNotNil(c.idleTimer(at: 220))
  }

  func testSameVersionKeepsRestartStateAndInstallWhileAlreadyIdleStartsAtOnce() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("1"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    // A superseding same-version installation uses the already continuous idle
    // interval; at 110 ms it reaches the section 8.8 point immediately.
    let instruction = c.install(offer("1"), currentVersion: "1", outstandingRequests: 0, at: 110)
    XCTAssertEqual(instruction?.offer.version, "1")
    XCTAssertFalse(instruction?.zeroRestartState == true)
  }

  func testLatestInstallationSupersedesPendingOffer() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    XCTAssertNil(c.install(offer("3"), currentVersion: "1", outstandingRequests: 0, at: 20))
    let instruction = c.idleTimer(at: 110)
    XCTAssertEqual(instruction?.offer.version, "3")
  }

  func testNewOfferDuringReplacementGetsNoReplacementTimeAsIdleTime() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.outstandingRequests(0, at: 0))
    let first = c.install(offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100)
    XCTAssertNotNil(first)
    // The first replacement is in flight. A newer offer installed during it
    // must wait for a new continuous idle interval after that replacement.
    XCTAssertNil(c.install(offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150))
    XCTAssertNil(c.idleTimer(at: 249))
    XCTAssertNil(c.replacementFinished(outstandingRequests: 0, at: 250))
    XCTAssertNil(c.idleTimer(at: 349))
    let second = c.idleTimer(at: 350)
    XCTAssertEqual(second?.offer.version, "3")
  }

  func testInstallWithOutstandingRequestsDoesNotUsePriorIdleTime() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.outstandingRequests(0, at: 0))
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 110))
    XCTAssertNil(c.idleTimer(at: 1_000))
    XCTAssertNil(c.outstandingRequests(0, at: 1_010))
    XCTAssertNil(c.idleTimer(at: 1_109))
    XCTAssertEqual(c.idleTimer(at: 1_110)?.offer.version, "2")
  }

  func testOutstandingRequestsAtReplacementEndPreventTheNextIdlePoint() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.outstandingRequests(0, at: 0))
    XCTAssertNotNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100))
    XCTAssertNil(c.install(offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150))
    XCTAssertNil(c.replacementFinished(outstandingRequests: 2, at: 200))
    XCTAssertNil(c.idleTimer(at: 1_000))
    XCTAssertNil(c.outstandingRequests(0, at: 1_010))
    XCTAssertNil(c.idleTimer(at: 1_109))
    XCTAssertEqual(c.idleTimer(at: 1_110)?.offer.version, "3")
  }
}

private enum UpdateShellRecord: Equatable {
  case start(DeviceKitDriverUpdateStart)
  case timer(DeviceKitDriverUpdateTimer)
}

private final class UpdateShellRecorder: DeviceKitDriverUpdateShellCapabilities, @unchecked Sendable {
  private(set) var records: [UpdateShellRecord] = []

  func startDriverUpdate(_ start: DeviceKitDriverUpdateStart) {
    records.append(.start(start))
  }

  func armDriverUpdateTimer(_ timer: DeviceKitDriverUpdateTimer) {
    records.append(.timer(timer))
  }
}

/// Tests for DV-167 fleet-wide driver-update ownership: live-node admission,
/// exact idle timer tokens, exact replacement completion tokens and removal
/// of all update state before hot-unplug.
final class DeviceKitDriverUpdateCenterTests: XCTestCase {
  private func offer(_ version: String, packageSuffix: String = "") -> DriverUpdateOffer {
    DriverUpdateOffer(
      package: "com.tessera.virtio-block" + packageSuffix,
      driver: "VirtioBlock", version: version, packageDigest: 99,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
  }

  private func center(_ nodes: [UInt64]) -> DeviceKitDriverUpdateCenter {
    var center = DeviceKitDriverUpdateCenter()
    for node in nodes { center.nodeDiscovered(node) }
    return center
  }

  func testUnknownNodeReportsAreInertAndDoNotCreateRows() {
    var updates = DeviceKitDriverUpdateCenter()
    XCTAssertTrue(
      updates.install(
        node: 9, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 0
      ).isEmpty)
    XCTAssertTrue(updates.outstandingRequests(node: 9, count: 0, at: 1).isEmpty)
    XCTAssertTrue(updates.idleTimerFired(node: 9, generation: 1, at: 100).isEmpty)
    XCTAssertTrue(
      updates.replacementFinished(node: 9, generation: 1, outstandingRequests: 0, at: 200).isEmpty)
    XCTAssertEqual(updates.supervisedNodeCount, 0)
  }

  func testIdleTimerUsesExactGenerationAndStartsAtContinuousDeadline() {
    var updates = center([1])
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 1, at: 1_000
      ).isEmpty)

    let armed = updates.outstandingRequests(node: 1, count: 0, at: 1_010)
    XCTAssertEqual(armed.starts, [])
    XCTAssertEqual(armed.timers.count, 1)
    let first = try! XCTUnwrap(armed.timers.first)
    XCTAssertEqual(first.dueAt, 1_110)
    XCTAssertEqual(updates.pendingTimer(for: 1)?.generation, first.generation)

    XCTAssertTrue(updates.idleTimerFired(node: 1, generation: 0, at: 1_110).isEmpty)
    XCTAssertTrue(
      updates.idleTimerFired(node: 1, generation: first.generation &+ 1, at: 1_110).isEmpty)

    let early = updates.idleTimerFired(node: 1, generation: first.generation, at: 1_109)
    XCTAssertEqual(early.starts, [])
    XCTAssertEqual(early.timers.count, 1)
    let rearmed = try! XCTUnwrap(early.timers.first)
    XCTAssertEqual(rearmed.dueAt, 1_110)
    XCTAssertNotEqual(rearmed.generation, first.generation)

    let fired = updates.idleTimerFired(node: 1, generation: rearmed.generation, at: 1_110)
    XCTAssertEqual(fired.timers, [])
    XCTAssertEqual(fired.starts.count, 1)
    let start = try! XCTUnwrap(fired.starts.first)
    XCTAssertEqual(start.instruction.offer.version, "2")
    XCTAssertEqual(start.instruction.stopReason, .update)
    XCTAssertTrue(start.instruction.zeroRestartState)
    XCTAssertEqual(updates.replacementInFlight(for: 1), start.generation)
    XCTAssertNil(updates.pendingTimer(for: 1))
    XCTAssertTrue(
      updates.idleTimerFired(node: 1, generation: rearmed.generation, at: 1_110).isEmpty)
  }

  func testActivityRetiresDeadlineAndRepeatedZeroDoesNotRearmSameTimer() {
    var updates = center([1])
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 1, at: 0
      ).isEmpty)
    let first = updates.outstandingRequests(node: 1, count: 0, at: 10)
    XCTAssertEqual(first.timers.count, 1)
    XCTAssertEqual(first.timers.first?.dueAt, 110)

    XCTAssertTrue(updates.outstandingRequests(node: 1, count: 0, at: 50).isEmpty)
    XCTAssertTrue(updates.outstandingRequests(node: 1, count: 2, at: 100).isEmpty)
    let second = updates.outstandingRequests(node: 1, count: 0, at: 120)
    XCTAssertEqual(second.timers.count, 1)
    XCTAssertEqual(second.timers.first?.dueAt, 220)
    XCTAssertNotEqual(second.timers.first?.generation, first.timers.first?.generation)

    // The older fire is stale because activity superseded its deadline.
    XCTAssertTrue(
      updates.idleTimerFired(
        node: 1, generation: first.timers.first!.generation, at: 220).isEmpty)
  }

  func testNewestInstallationSupersedesPendingOfferWithoutMovingIdleDeadline() {
    var updates = center([1])
    let initial = updates.install(
      node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 0)
    XCTAssertEqual(initial.timers.count, 1)
    // At time zero the first installation itself only begins the interval. A
    // superseding installation before the deadline does not emit another
    // timer because the continuous interval and deadline are unchanged.
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("3"), currentVersion: "1", outstandingRequests: 0, at: 20
      ).isEmpty)
    XCTAssertTrue(updates.waitingForIdle(node: 1))

    let timer = try! XCTUnwrap(updates.pendingTimer(for: 1))
    XCTAssertEqual(timer.dueAt, 100)
    let fired = updates.idleTimerFired(node: 1, generation: timer.generation, at: 100)
    XCTAssertEqual(fired.starts.first?.instruction.offer.version, "3")
  }

  func testReplacementCompletionMustMatchExactGenerationAndNewOfferGetsFreshIdleTime() {
    var updates = center([1])
    XCTAssertTrue(updates.outstandingRequests(node: 1, count: 0, at: 0).isEmpty)
    let initial = updates.install(
      node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100)
    XCTAssertEqual(initial.starts.count, 1)
    let firstStart = try! XCTUnwrap(initial.starts.first)

    // A newer offer installed during replacement cannot use replacement time
    // as idle time, and a wrong completion token ends nothing.
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150
      ).isEmpty)
    XCTAssertTrue(
      updates.replacementFinished(
        node: 1, generation: firstStart.generation &+ 1, outstandingRequests: 0, at: 250
      ).isEmpty)

    let completed = updates.replacementFinished(
      node: 1, generation: firstStart.generation, outstandingRequests: 0, at: 250)
    XCTAssertEqual(completed.starts, [])
    XCTAssertEqual(completed.timers.count, 1)
    let timer = try! XCTUnwrap(completed.timers.first)
    XCTAssertEqual(timer.dueAt, 350)
    XCTAssertNil(updates.replacementInFlight(for: 1))

    // The replacement generation is not an idle timer token.
    XCTAssertTrue(
      updates.idleTimerFired(node: 1, generation: firstStart.generation, at: 350).isEmpty)
    let early = updates.idleTimerFired(node: 1, generation: timer.generation, at: 349)
    XCTAssertEqual(early.starts, [])
    let rearmed = try! XCTUnwrap(early.timers.first)
    let second = updates.idleTimerFired(node: 1, generation: rearmed.generation, at: 350)
    XCTAssertEqual(second.starts.count, 1)
    XCTAssertEqual(second.starts.first?.instruction.offer.version, "3")
    XCTAssertNotEqual(second.starts.first?.generation, firstStart.generation)
  }

  func testOutstandingRequestsAtReplacementEndStartTheNextIntervalThere() {
    var updates = center([1])
    XCTAssertTrue(updates.outstandingRequests(node: 1, count: 0, at: 0).isEmpty)
    let initial = updates.install(
      node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100)
    let generation = try! XCTUnwrap(initial.starts.first?.generation)
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150
      ).isEmpty)

    XCTAssertTrue(
      updates.replacementFinished(
        node: 1, generation: generation, outstandingRequests: 2, at: 200).isEmpty)
    XCTAssertNil(updates.pendingTimer(for: 1))
    let zero = updates.outstandingRequests(node: 1, count: 0, at: 210)
    XCTAssertEqual(zero.timers.first?.dueAt, 310)
  }

  func testRemovalCommitmentRetiresPendingAndInFlightUpdateOwnership() {
    var updates = center([1, 2])
    let installed = updates.install(
      node: 1, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 0)
    XCTAssertEqual(installed.timers.count, 1)
    let timer = try! XCTUnwrap(updates.pendingTimer(for: 1))
    updates.nodeRemovalBegan(1)
    XCTAssertNil(updates.pendingTimer(for: 1))
    XCTAssertTrue(updates.idleTimerFired(node: 1, generation: timer.generation, at: 100).isEmpty)
    XCTAssertTrue(
      updates.install(
        node: 1, offer: offer("3"), currentVersion: "1", outstandingRequests: 0, at: 100
      ).isEmpty)
    XCTAssertEqual(updates.supervisedNodeCount, 1)

    XCTAssertTrue(updates.outstandingRequests(node: 2, count: 0, at: 0).isEmpty)
    let initial = updates.install(
      node: 2, offer: offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100)
    let start = try! XCTUnwrap(initial.starts.first)
    updates.nodeRemovalBegan(2)
    XCTAssertTrue(
      updates.replacementFinished(
        node: 2, generation: start.generation, outstandingRequests: 0, at: 200).isEmpty)

    // A new lifetime of the same boot-local node identifier cannot make the
    // old lifetime's completion token valid again.
    updates.nodeDiscovered(2)
    XCTAssertTrue(
      updates.replacementFinished(
        node: 2, generation: start.generation, outstandingRequests: 0, at: 201).isEmpty)
  }

  func testShellExecutorInvokesExactTimerAndStartEffectsOnce() {
    var updates = center([1])
    let recorder = UpdateShellRecorder()
    let executor = DeviceKitDriverUpdateShellExecutor(capabilities: recorder)

    let installed = executor.install(
      center: &updates, node: 1, offer: offer("2"), currentVersion: "1",
      outstandingRequests: 1, at: 1_000)
    XCTAssertTrue(installed.isEmpty)
    XCTAssertEqual(recorder.records, [])

    let armed = executor.outstandingRequests(center: &updates, node: 1, count: 0, at: 1_010)
    let timer = try! XCTUnwrap(armed.timers.first)
    XCTAssertEqual(recorder.records, [.timer(timer)])

    XCTAssertTrue(
      executor.idleTimerFired(
        center: &updates, node: 1, generation: timer.generation &+ 1, at: 1_110).isEmpty)
    XCTAssertEqual(recorder.records, [.timer(timer)])

    let fired = executor.idleTimerFired(
      center: &updates, node: 1, generation: timer.generation, at: 1_110)
    let start = try! XCTUnwrap(fired.starts.first)
    XCTAssertEqual(recorder.records, [.timer(timer), .start(start)])
    XCTAssertEqual(recorder.records.count, 2)

    let completed = executor.replacementFinished(
      center: &updates, node: 1, generation: start.generation,
      outstandingRequests: 0, at: 1_200)
    XCTAssertTrue(completed.isEmpty)
    XCTAssertEqual(recorder.records.count, 2)
  }
}

final class DeviceKitDriverUpdateCenterBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func offer(_ version: String) -> DriverUpdateOffer {
    DriverUpdateOffer(
      package: "com.tessera.virtio-block", driver: "VirtioBlock", version: version,
      packageDigest: 99, driverAPI: DriverAPIVersion(year: 26, month: 11)!)
  }

  private func populated(_ count: UInt64) -> DeviceKitDriverUpdateCenter {
    var center = DeviceKitDriverUpdateCenter()
    for node: UInt64 in 1...count { center.nodeDiscovered(node) }
    return center
  }

  private func measure(population: UInt64, iterations: Int) -> UInt64 {
    var center = populated(population)
    let first = offer("2")
    let second = offer("3")
    var sink = 0
    // Warm the target row outside the measured loop.
    _ = center.install(
      node: 1, offer: first, currentVersion: "1", outstandingRequests: 0, at: 0)
    let start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let decision = center.install(
        node: 1, offer: (iteration & 1) == 0 ? first : second,
        currentVersion: "1", outstandingRequests: 0, at: 1)
      sink &+= decision.starts.count &+ decision.timers.count
    }
    let elapsed = Self.nanoseconds() &- start
    XCTAssertEqual(sink, 0)
    XCTAssertEqual(center.supervisedNodeCount, Int(population))
    return elapsed
  }

  func testInstallCostDoesNotGrowWithUnrelatedLiveNodes() {
    let iterations = 512
    _ = measure(population: 16, iterations: 32)
    _ = measure(population: 4_096, iterations: 32)
    let small = measure(population: 16, iterations: iterations)
    let large = measure(population: 4_096, iterations: iterations)
    print("DeviceKit driver-update install benchmark: \(small) ns small, \(large) ns large for \(iterations) reports")
    XCTAssertLessThan(
      large, small &* 4 &+ 2_000_000,
      "driver-update installation cost grew toward a scan of unrelated nodes")
  }
}
