import Foundation
import XCTest

@testable import TarwinCriticalEntry
@testable import TarwinPanic
@testable import TarwinPanicEntry
import TarwinEntryTestPlatform

// The entries, called through their linked symbols as the kernel's process
// lifecycle and timer paths call them.
@_extern(c, "tarwin_critical_register_supervisor")
func registerSupervisorEntry(_ process: UInt64) -> Bool
@_extern(c, "tarwin_critical_register")
func registerEntry(_ service: UInt64, _ process: UInt64, _ caller: UInt64, _ now: UInt64) -> UInt8
@_extern(c, "tarwin_critical_process_lost")
func processLostEntry(_ process: UInt64, _ reason: UInt64, _ now: UInt64, _ cpu: UInt32) -> UInt8
@_extern(c, "tarwin_critical_process_ended")
func processEndedEntry(
  _ process: UInt64, _ reason: UInt64, _ now: UInt64, _ cpu: UInt32, _ critical: UInt8
) -> UInt8
@_extern(c, "tarwin_critical_process_would_jetsam")
func wouldJetsamEntry(
  _ process: UInt64, _ footprint: UInt64, _ cpu: UInt32, _ critical: UInt8
) -> UInt8
@_extern(c, "tarwin_critical_restart_failed")
func restartFailedEntry(_ service: UInt64, _ caller: UInt64, _ cpu: UInt32)
@_extern(c, "tarwin_critical_next_deadline")
func nextDeadlineEntry() -> UInt64
@_extern(c, "tarwin_critical_poll")
func pollEntry(_ now: UInt64, _ cpu: UInt32)

/// The machine boundary behind the critical-service entries. It records
/// whether restart publication really happened inside the interrupt-masked
/// serialized critical section the entry contract states.
final class CriticalWorld: @unchecked Sendable {
  private let lock = NSLock()
  private var maskDepth = 0
  private var masks = 0
  private(set) var maskImbalance = 0
  private(set) var relaxes = 0
  private(set) var restarts: [(service: UInt64, deadline: UInt64, masked: Bool)] = []

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  func mask() -> UInt64 {
    locked {
      maskDepth += 1
      masks += 1
      return UInt64(maskDepth)
    }
  }

  func unmask(_ token: UInt64) {
    locked {
      // Interrupt state is CPU-local on a machine; host threads stand in for
      // CPUs, so a token cannot be compared with one global depth. The mock
      // still proves every unmask had a mask.
      if maskDepth == 0 { maskImbalance += 1 } else { maskDepth -= 1 }
    }
  }

  func relax() {
    locked { relaxes += 1 }
  }

  func restart(_ service: UInt64, _ deadline: UInt64) {
    locked { restarts.append((service, deadline, maskDepth != 0)) }
  }

  func snapshot() -> (
    restarts: [(service: UInt64, deadline: UInt64, masked: Bool)], imbalance: Int,
    maskCalls: Int
  ) {
    locked { (restarts, maskImbalance, masks) }
  }
}

nonisolated(unsafe) var criticalWorld: CriticalWorld!

@_cdecl("tarwin_critical_platform_mask_interrupts") func criticalMockMask() -> UInt64 {
  criticalWorld.mask()
}
@_cdecl("tarwin_critical_platform_unmask_interrupts") func criticalMockUnmask(_ token: UInt64) {
  criticalWorld.unmask(token)
}
@_cdecl("tarwin_critical_platform_relax") func criticalMockRelax() {
  criticalWorld.relax()
}
@_cdecl("tarwin_critical_platform_restart") func criticalMockRestart(_ service: UInt64, _ deadline: UInt64) {
  criticalWorld.restart(service, deadline)
}

/// Thread-safe storage for the concurrent registration race's winners.
final class RegistrationWinners: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [UInt64] = []

  func append(_ process: UInt64) {
    lock.lock()
    values.append(process)
    lock.unlock()
  }

  func snapshot() -> [UInt64] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

final class CriticalEntryTests: XCTestCase {
  private var storage: UnsafeMutableRawBufferPointer?
  private let policy = CriticalServicePolicy(
    restartDeadlineNanoseconds: 100, maximumLosses: 3, windowNanoseconds: 1_000)!

  override func setUp() {
    super.setUp()
    criticalWorld = CriticalWorld()
    world = World(cpus: 1, installed: false)
    criticalInstallation = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)
  }

  override func tearDown() {
    criticalInstallation = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)
    storage?.deallocate()
    storage = nil
    criticalWorld = nil
    world?.finish()
    world = nil
    super.tearDown()
  }

  private func install(capacity: UInt32 = 8) -> Bool {
    guard let bytes = criticalEntryBytesRequired(serviceCapacity: capacity) else { return false }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    storage = memory
    return installCriticalEntry(storage: memory, serviceCapacity: capacity, policy: policy)
  }

  private func waitForPanic(file: StaticString = #filePath, line: UInt = #line) -> [UInt8] {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if let first = world.published.first, world.journal.contains("reset"), !world.halted.isEmpty {
        return first
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTFail("the critical-service failure never reached the panic entry", file: file, line: line)
    return []
  }

  func testUninstalledEntriesAreInert() {
    XCTAssertFalse(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 0)
    XCTAssertEqual(processLostEntry(100, 0, 0, 0), 0)
    restartFailedEntry(7, 1, 0)
    pollEntry(.max, 0)
    XCTAssertEqual(nextDeadlineEntry(), .max)
    XCTAssertTrue(criticalWorld.snapshot().restarts.isEmpty)
  }

  func testInstallationGeometryAndSingleInstallation() {
    XCTAssertNil(criticalEntryBytesRequired(serviceCapacity: 0))
    guard let bytes = criticalEntryBytesRequired(serviceCapacity: 2) else {
      return XCTFail("no layout for two services")
    }
    let short = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes - 1, alignment: 64)
    defer { short.deallocate() }
    XCTAssertFalse(installCriticalEntry(storage: short, serviceCapacity: 2, policy: policy))

    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 1, alignment: 64)
    storage = memory
    let misaligned = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 1, count: bytes)
    XCTAssertFalse(installCriticalEntry(storage: misaligned, serviceCapacity: 2, policy: policy))
    XCTAssertTrue(installCriticalEntry(storage: memory, serviceCapacity: 2, policy: policy))
    XCTAssertFalse(installCriticalEntry(storage: memory, serviceCapacity: 2, policy: policy))
  }

  func testSupervisorAndServiceRegistrationThroughTheLinkedEntries() {
    XCTAssertTrue(install(capacity: 2))
    XCTAssertFalse(registerSupervisorEntry(0))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 0, "no supervisor yet")
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertFalse(registerSupervisorEntry(2), "the supervisor is never replaced")
    XCTAssertEqual(registerEntry(7, 100, 100, 0), 0, "only the supervisor registers")
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    XCTAssertEqual(registerEntry(7, 101, 1, 0), 0, "a running service is not replaced")
    XCTAssertEqual(registerEntry(8, 100, 1, 0), 0, "one process backs one service")
    XCTAssertEqual(registerEntry(8, 102, 1, 0), 1)
    XCTAssertEqual(registerEntry(9, 103, 1, 0), 0, "the fixed table is full")
    XCTAssertEqual(nextDeadlineEntry(), .max)
    XCTAssertEqual(criticalWorld.snapshot().imbalance, 0)
  }

  func testALossPublishesOneMaskedRestartAndAReplacementClearsTheDeadline() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)

    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)
    let afterLoss = criticalWorld.snapshot()
    XCTAssertEqual(afterLoss.restarts.count, 1)
    XCTAssertEqual(afterLoss.restarts.first?.service, 7)
    XCTAssertEqual(afterLoss.restarts.first?.deadline, 1_100)
    XCTAssertEqual(afterLoss.restarts.first?.masked, true)
    XCTAssertEqual(nextDeadlineEntry(), 1_100)

    XCTAssertEqual(registerEntry(7, 101, 1, 1_001), 2)
    XCTAssertEqual(nextDeadlineEntry(), .max)
    pollEntry(1_200, 0)
    XCTAssertTrue(world.published.isEmpty)
    XCTAssertEqual(criticalWorld.snapshot().imbalance, 0)
  }

  func testConcurrentRegistrationsAreSerializedToExactlyOneWinner() {
    XCTAssertTrue(install(capacity: 2))
    XCTAssertTrue(registerSupervisorEntry(1))
    let accepted = RegistrationWinners()
    var threads: [Thread] = []
    for process in 100..<108 as Range<UInt64> {
      threads.append(Thread {
        if registerEntry(7, process, 1, 0) == 1 {
          accepted.append(process)
        }
      })
    }
    threads.forEach { $0.start() }
    threads.forEach { while !$0.isFinished { Thread.sleep(forTimeInterval: 0.001) } }
    let winners = accepted.snapshot()
    XCTAssertEqual(winners.count, 1)
    guard let process = winners.first else { return }
    XCTAssertEqual(processLostEntry(process, 9, 1_000, 0), 1)
    XCTAssertEqual(criticalWorld.snapshot().restarts.count, 1)
    XCTAssertEqual(criticalWorld.snapshot().imbalance, 0)
  }

  func testIndependentLossesPublishIndependentRestartsAndTheEarliestDeadline() {
    XCTAssertTrue(install(capacity: 2))
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    XCTAssertEqual(registerEntry(8, 200, 1, 0), 1)
    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)
    XCTAssertEqual(processLostEntry(200, 9, 900, 0), 1)
    let snapshot = criticalWorld.snapshot()
    XCTAssertEqual(snapshot.restarts.map(\.service), [7, 8])
    XCTAssertEqual(snapshot.restarts.map(\.deadline), [1_100, 1_000])
    XCTAssertEqual(nextDeadlineEntry(), 1_000)
    XCTAssertEqual(snapshot.imbalance, 0)
  }

  func testALateReplacementThroughTheLinkedEntryLeavesTheDeadlineOutstanding() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)

    XCTAssertEqual(registerEntry(7, 101, 1, 1_100), 0)
    XCTAssertEqual(nextDeadlineEntry(), 1_100)

    Thread.detachNewThread {
      pollEntry(1_100, 2)
    }
    let bytes = waitForPanic()
    guard let decoded = PanicCauseEncoding.decode(byteCount: bytes.count, { bytes[$0] }) else {
      return XCTFail("the published cause is not canonical panic-cause evidence")
    }
    XCTAssertEqual(decoded.cause.reason, .criticalServiceNotRestarted)
    XCTAssertEqual(decoded.cause.subject, 7)
  }

  func testAMissedDeadlineEscapesTheTimerEntryAsTheSpecifiedPanic() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)

    Thread.detachNewThread {
      pollEntry(1_100, 2)
    }
    let bytes = waitForPanic()
    guard let decoded = PanicCauseEncoding.decode(byteCount: bytes.count, { bytes[$0] }) else {
      return XCTFail("the published cause is not canonical panic-cause evidence")
    }
    XCTAssertEqual(decoded.cause.code, .systemCriticalProcessLost)
    XCTAssertEqual(decoded.cause.reason, .criticalServiceNotRestarted)
    XCTAssertEqual(decoded.cause.subject, 7)
    XCTAssertEqual(decoded.cause.cpu, 2)
  }

  func testTheSupervisorsOwnFailureReportEscapesAsAPanic() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)

    Thread.detachNewThread {
      restartFailedEntry(7, 1, 3)
    }
    let bytes = waitForPanic()
    guard let decoded = PanicCauseEncoding.decode(byteCount: bytes.count, { bytes[$0] }) else {
      return XCTFail("the published cause is not canonical panic-cause evidence")
    }
    XCTAssertEqual(decoded.cause.reason, .criticalServiceNotRestarted)
    XCTAssertEqual(decoded.cause.subject, 7)
    XCTAssertEqual(decoded.cause.cpu, 3)
  }

  func testOrdinaryProcessEndingsDoNotSerializeOnTheSupervisionTable() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)
    let before = criticalWorld.snapshot().maskCalls

    for process in 1_000..<1_096 as Range<UInt64> {
      XCTAssertEqual(processEndedEntry(process, 9, 2_000, 0, 0), 0)
    }

    let after = criticalWorld.snapshot()
    XCTAssertEqual(after.maskCalls, before)
    XCTAssertTrue(after.restarts.isEmpty)
    XCTAssertTrue(world.published.isEmpty)
  }

  func testACriticalProcessEndingThroughTheLifecycleEntryReachesSupervision() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1, 0), 1)

    XCTAssertEqual(processEndedEntry(100, 9, 1_000, 0, 1), 1)
    let snapshot = criticalWorld.snapshot()
    XCTAssertEqual(snapshot.restarts.count, 1)
    XCTAssertEqual(snapshot.restarts.first?.service, 7)
    XCTAssertEqual(snapshot.restarts.first?.masked, true)
  }

  func testOrdinaryJetsamSelectionsReturnWithoutEnteringThePanicOrTablePaths() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    let before = criticalWorld.snapshot().maskCalls

    XCTAssertEqual(wouldJetsamEntry(200, 4096, 0, 0), 0)
    XCTAssertEqual(wouldJetsamEntry(0, 4096, 0, 1), 0)

    XCTAssertEqual(criticalWorld.snapshot().maskCalls, before)
    XCTAssertTrue(world.published.isEmpty)
  }

  func testJetsammingACriticalProcessPanicsBeforeTheProcessIsTaken() {
    Thread.detachNewThread {
      _ = wouldJetsamEntry(222, 64 * 1024 * 1024, 4, 1)
    }
    let bytes = waitForPanic()
    guard let decoded = PanicCauseEncoding.decode(byteCount: bytes.count, { bytes[$0] }) else {
      return XCTFail("the published cause is not canonical panic-cause evidence")
    }
    XCTAssertEqual(decoded.cause.code, .systemCriticalProcessLost)
    XCTAssertEqual(decoded.cause.reason, .criticalProcessJetsam)
    XCTAssertEqual(decoded.cause.subject, 222)
    XCTAssertEqual(decoded.cause.detail, 64 * 1024 * 1024)
    XCTAssertEqual(decoded.cause.cpu, 4)
  }

  func testOrdinaryProcessExitBenchmarkStaysOffTheSupervisionLock() {
    XCTAssertTrue(install())
    let before = criticalWorld.snapshot().maskCalls
    measure {
      for process in 1_000..<11_000 as Range<UInt64> {
        _ = processEndedEntry(process, 0, 0, 0, 0)
      }
    }
    XCTAssertEqual(criticalWorld.snapshot().maskCalls, before)
  }
}
