import Foundation
import XCTest

@testable import TarwinCriticalEntry
@testable import TarwinPanic
@testable import TarwinPanicEntry

// The entries, called through their linked symbols as the kernel's process
// lifecycle and timer paths call them.
@_extern(c, "tarwin_critical_register_supervisor")
func registerSupervisorEntry(_ process: UInt64) -> Bool
@_extern(c, "tarwin_critical_register")
func registerEntry(_ service: UInt64, _ process: UInt64, _ caller: UInt64) -> UInt8
@_extern(c, "tarwin_critical_process_lost")
func processLostEntry(_ process: UInt64, _ reason: UInt64, _ now: UInt64, _ cpu: UInt32) -> UInt8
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

  func snapshot() -> (restarts: [(service: UInt64, deadline: UInt64, masked: Bool)], imbalance: Int) {
    locked { (restarts, maskImbalance) }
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

/// The panic machine reached by a critical-service failure. The panic entry
/// halts forever after publishing and reset, so panic tests invoke the
/// critical entry on a thread they never join.
final class CriticalPanicProbe: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var published: [[UInt8]] = []
  private(set) var reset = false
  private(set) var haltEntered = false

  func publish(_ bytes: [UInt8]) {
    lock.lock()
    published.append(bytes)
    lock.unlock()
  }

  func noteReset() {
    lock.lock()
    reset = true
    lock.unlock()
  }

  func noteHalt() {
    lock.lock()
    haltEntered = true
    lock.unlock()
  }

  func snapshot() -> (published: [[UInt8]], reset: Bool, halt: Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (published, reset, haltEntered)
  }
}

nonisolated(unsafe) var criticalPanicProbe: CriticalPanicProbe!

@_cdecl("tarwin_panic_platform_cpu") func criticalPanicMockCPU() -> UInt32 { 0 }
@_cdecl("tarwin_panic_platform_mask_interrupts") func criticalPanicMockMask() {}
@_cdecl("tarwin_panic_platform_monotonic_now") func criticalPanicMockNow() -> UInt64 { 100 }
@_cdecl("tarwin_panic_platform_relax") func criticalPanicMockRelax() {}
@_cdecl("tarwin_panic_platform_is_online") func criticalPanicMockOnline(_ cpu: UInt32) -> Bool { false }
@_cdecl("tarwin_panic_platform_capture") func criticalPanicMockCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?) {}
@_cdecl("tarwin_panic_platform_extend_watchdog") func criticalPanicMockExtend() {}
@_cdecl("tarwin_panic_platform_publish")
func criticalPanicMockPublish(_ bytes: UnsafePointer<UInt8>, _ count: Int) {
  criticalPanicProbe.publish(Array(UnsafeBufferPointer(start: bytes, count: count)))
}
@_cdecl("tarwin_panic_platform_request_stop") func criticalPanicMockRequestStop(_ cpu: UInt32) {}
@_cdecl("tarwin_panic_platform_force_stop") func criticalPanicMockForceStop(_ cpu: UInt32) {}
@_cdecl("tarwin_panic_platform_write_record")
func criticalPanicMockWriteRecord(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt8 { 1 }
@_cdecl("tarwin_panic_platform_write_kernel_dump") func criticalPanicMockDump() -> Bool { false }
@_cdecl("tarwin_panic_platform_reset") func criticalPanicMockReset() {
  criticalPanicProbe.noteReset()
}
@_cdecl("tarwin_panic_platform_halt") func criticalPanicMockHalt() {
  criticalPanicProbe.noteHalt()
  while true { Thread.sleep(forTimeInterval: 3600) }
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
    criticalPanicProbe = CriticalPanicProbe()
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
    criticalPanicProbe = nil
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
      let snapshot = criticalPanicProbe.snapshot()
      if let first = snapshot.published.first, snapshot.reset, snapshot.halt { return first }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTFail("the critical-service failure never reached the panic entry", file: file, line: line)
    return []
  }

  func testUninstalledEntriesAreInert() {
    XCTAssertFalse(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1), 0)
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
    XCTAssertEqual(registerEntry(7, 100, 1), 0, "no supervisor yet")
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertFalse(registerSupervisorEntry(2), "the supervisor is never replaced")
    XCTAssertEqual(registerEntry(7, 100, 100), 0, "only the supervisor registers")
    XCTAssertEqual(registerEntry(7, 100, 1), 1)
    XCTAssertEqual(registerEntry(7, 101, 1), 0, "a running service is not replaced")
    XCTAssertEqual(registerEntry(8, 100, 1), 0, "one process backs one service")
    XCTAssertEqual(registerEntry(8, 102, 1), 1)
    XCTAssertEqual(registerEntry(9, 103, 1), 0, "the fixed table is full")
    XCTAssertEqual(nextDeadlineEntry(), .max)
    XCTAssertEqual(criticalWorld.snapshot().imbalance, 0)
  }

  func testALossPublishesOneMaskedRestartAndAReplacementClearsTheDeadline() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1), 1)

    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)
    let afterLoss = criticalWorld.snapshot()
    XCTAssertEqual(afterLoss.restarts.count, 1)
    XCTAssertEqual(afterLoss.restarts.first?.service, 7)
    XCTAssertEqual(afterLoss.restarts.first?.deadline, 1_100)
    XCTAssertEqual(afterLoss.restarts.first?.masked, true)
    XCTAssertEqual(nextDeadlineEntry(), 1_100)

    XCTAssertEqual(registerEntry(7, 101, 1), 2)
    XCTAssertEqual(nextDeadlineEntry(), .max)
    pollEntry(1_200, 0)
    XCTAssertTrue(criticalPanicProbe.snapshot().published.isEmpty)
    XCTAssertEqual(criticalWorld.snapshot().imbalance, 0)
  }

  func testConcurrentRegistrationsAreSerializedToExactlyOneWinner() {
    XCTAssertTrue(install(capacity: 2))
    XCTAssertTrue(registerSupervisorEntry(1))
    let accepted = RegistrationWinners()
    var threads: [Thread] = []
    for process in 100..<108 as Range<UInt64> {
      threads.append(Thread {
        if registerEntry(7, process, 1) == 1 {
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
    XCTAssertEqual(registerEntry(7, 100, 1), 1)
    XCTAssertEqual(registerEntry(8, 200, 1), 1)
    XCTAssertEqual(processLostEntry(100, 9, 1_000, 0), 1)
    XCTAssertEqual(processLostEntry(200, 9, 900, 0), 1)
    let snapshot = criticalWorld.snapshot()
    XCTAssertEqual(snapshot.restarts.map(\.service), [7, 8])
    XCTAssertEqual(snapshot.restarts.map(\.deadline), [1_100, 1_000])
    XCTAssertEqual(nextDeadlineEntry(), 1_000)
    XCTAssertEqual(snapshot.imbalance, 0)
  }

  func testAMissedDeadlineEscapesTheTimerEntryAsTheSpecifiedPanic() {
    XCTAssertTrue(install())
    XCTAssertTrue(registerSupervisorEntry(1))
    XCTAssertEqual(registerEntry(7, 100, 1), 1)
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
    XCTAssertEqual(registerEntry(7, 100, 1), 1)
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
}
