import Foundation
import KCore
import XCTest

@testable import TarwinSecurityKernel

/// Protection-key hardware whose CPU identity is per-thread host state. The
/// activation operation records the CPU and whether interrupts were masked;
/// keys otherwise behave as a closed runtime port.
private final class AdmissionHardware: ProtectionKeyActivationHardware, @unchecked Sendable {
  let cpuCount: Int
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    pthread_key_create(&key, nil)
    return key
  }()

  private let lock = NSLock()
  private var maskDepths: [Int]
  private var installs: [Int: Int] = [:]

  private var failingCPUs: Set<Int> = []
  private var migrationTargets: [Int: Int] = [:]
  private var maskMigrationTargets: [Int: Int] = [:]
  private var installedWhileMasked: [Int: Bool] = [:]

  init(
    cpuCount: Int, failingCPUs: Set<Int> = [], migrationTargets: [Int: Int] = [:],
    maskMigrationTargets: [Int: Int] = [:]
  ) {
    self.cpuCount = cpuCount
    maskDepths = [Int](repeating: 0, count: cpuCount)
    self.failingCPUs = failingCPUs
    self.migrationTargets = migrationTargets
    self.maskMigrationTargets = maskMigrationTargets
  }

  private static func encodedCPU(_ cpu: Int) -> UnsafeRawPointer? {
    UnsafeRawPointer(bitPattern: cpu + 1)
  }

  func run<R>(cpu: Int?, _ body: () throws -> R) rethrows -> R {
    let before = pthread_getspecific(Self.key).map { UnsafeRawPointer($0) }
    pthread_setspecific(Self.key, cpu.flatMap { Self.encodedCPU($0) })
    defer { pthread_setspecific(Self.key, before) }
    return try body()
  }

  func currentCPU() -> Int? {
    guard let value = pthread_getspecific(Self.key) else { return nil }
    return Int(bitPattern: value) - 1
  }

  func maskInterrupts() -> UInt64 {
    guard var cpu = currentCPU(), cpu >= 0, cpu < cpuCount else { return 0 }
    lock.lock()
    if let target = maskMigrationTargets.removeValue(forKey: cpu) {
      pthread_setspecific(Self.key, Self.encodedCPU(target))
      cpu = target
    }
    let before = maskDepths[cpu]
    maskDepths[cpu] = before + 1
    lock.unlock()
    return UInt64(before)
  }

  func restoreInterrupts(_ state: UInt64) {
    guard let cpu = currentCPU(), cpu >= 0, cpu < cpuCount else { return }
    lock.lock()
    maskDepths[cpu] = Int(state)
    lock.unlock()
  }

  func spinPause() { sched_yield() }

  func interruptsMasked(on cpu: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return maskDepths[cpu] != 0
  }

  func installWritesClosed() -> Bool {
    guard let cpu = currentCPU() else { return false }
    lock.lock()
    installs[cpu, default: 0] += 1
    installedWhileMasked[cpu] = maskDepths[cpu] != 0
    let succeeds = !failingCPUs.contains(cpu)
    let migrationTarget = migrationTargets[cpu]
    lock.unlock()
    if let migrationTarget {
      pthread_setspecific(Self.key, Self.encodedCPU(migrationTarget))
    }
    return succeeds
  }

  func installCount(on cpu: Int) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return installs[cpu] ?? 0
  }

  func installedMasked(on cpu: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return installedWhileMasked[cpu] ?? false
  }

  func openWrites() -> Bool { true }
  func closeWrites() -> Bool { true }
}

private final class AdmissionOutcomes: @unchecked Sendable {
  private let lock = NSLock()
  private var outcomes: [ProtectionKeyCPUAdmissionOutcome] = []

  func record(_ outcome: ProtectionKeyCPUAdmissionOutcome) {
    lock.lock()
    outcomes.append(outcome)
    lock.unlock()
  }

  var values: [ProtectionKeyCPUAdmissionOutcome] {
    lock.lock()
    defer { lock.unlock() }
    return outcomes
  }
}

private final class AdmissionFixture {
  let hardware: AdmissionHardware
  let admission: ProtectionKeyAdmission
  private let bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  private let control: UnsafeMutablePointer<KernelAtomicUInt64>

  init?(
    cpuCount: Int, failingCPUs: Set<Int> = [], migrationTargets: [Int: Int] = [:],
    maskMigrationTargets: [Int: Int] = [:]
  ) {
    guard let words = ProtectionKeyAdmission.bitmapWords(cpuCount: cpuCount) else { return nil }
    bitmap = .allocate(capacity: words)
    control = .allocate(capacity: 1)
    hardware = AdmissionHardware(
      cpuCount: cpuCount, failingCPUs: failingCPUs, migrationTargets: migrationTargets,
      maskMigrationTargets: maskMigrationTargets)
    guard let admission = ProtectionKeyAdmission(
      cpuCount: cpuCount, bitmap: bitmap, control: control)
    else {
      bitmap.deallocate()
      control.deallocate()
      return nil
    }
    self.admission = admission
  }

  deinit {
    bitmap.deallocate()
    control.deallocate()
  }
}

final class ProtectionKeyAdmissionTests: XCTestCase {
  private func makeFixture(
    cpuCount: Int, failingCPUs: Set<Int> = [], migrationTargets: [Int: Int] = [:],
    maskMigrationTargets: [Int: Int] = [:]
  ) throws -> AdmissionFixture {
    try XCTUnwrap(
      AdmissionFixture(
        cpuCount: cpuCount, failingCPUs: failingCPUs, migrationTargets: migrationTargets,
        maskMigrationTargets: maskMigrationTargets))
  }

  func testAdmissionStorageShapeIsExact() throws {
    XCTAssertNil(ProtectionKeyAdmission.bitmapWords(cpuCount: 0))
    let wordsFor64 = try XCTUnwrap(ProtectionKeyAdmission.bitmapWords(cpuCount: 64))
    XCTAssertNotNil(ProtectionKeyAdmission.bitmapWords(cpuCount: 65))

    let bitmap = UnsafeMutableBufferPointer<KernelAtomicUInt64>.allocate(capacity: wordsFor64)
    let control = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: 1)
    defer {
      bitmap.deallocate()
      control.deallocate()
    }
    XCTAssertNil(ProtectionKeyAdmission(cpuCount: 65, bitmap: bitmap, control: control))
    XCTAssertNotNil(ProtectionKeyAdmission(cpuCount: 64, bitmap: bitmap, control: control))
  }

  /// Claim bits and the machine count/failure latch cannot share storage:
  /// initialization of one would overwrite the other before activation began.
  func testOverlappingAdmissionStorageRefusesBeforeWriting() throws {
    let byteCount = max(64, MemoryLayout<KernelAtomicUInt64>.stride)
    let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
    for index in overlapping.indices { overlapping[index] = 0 }
    let before = Array(UnsafeRawBufferPointer(overlapping))
    defer { overlapping.deallocate() }

    let bitmap = UnsafeMutableBufferPointer<KernelAtomicUInt64>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: KernelAtomicUInt64.self), count: 1)
    let control = overlapping.baseAddress!.assumingMemoryBound(to: KernelAtomicUInt64.self)
    XCTAssertNil(ProtectionKeyAdmission(cpuCount: 1, bitmap: bitmap, control: control))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(overlapping)), before)
  }

  func testEveryCPUInstallsExactlyOnceBeforeMachineAdmission() throws {
    let cpus = 130
    let fixture = try makeFixture(cpuCount: cpus)
    XCTAssertFalse(fixture.admission.machineAdmitted)
    for cpu in 0..<cpus {
      fixture.hardware.run(cpu: cpu) {
        if cpu == cpus - 1 { XCTAssertFalse(fixture.admission.machineAdmitted) }
        XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .admitted)
      }
      XCTAssertTrue(fixture.admission.cpuClaimed(cpu))
      XCTAssertEqual(fixture.hardware.installCount(on: cpu), 1)
      XCTAssertTrue(fixture.hardware.installedMasked(on: cpu))
      XCTAssertFalse(fixture.hardware.interruptsMasked(on: cpu))
    }
    XCTAssertTrue(fixture.admission.machineAdmitted)
    XCTAssertFalse(fixture.admission.machineFailed)
  }

  func testConcurrentStartersForOneCPURunOneHardwareActivation() throws {
    let fixture = try makeFixture(cpuCount: 1)
    let hardware = fixture.hardware
    let admission = fixture.admission
    let recorder = AdmissionOutcomes()
    DispatchQueue.concurrentPerform(iterations: 128) { _ in
      hardware.run(cpu: 0) {
        recorder.record(admission.admitCurrentCPU(hardware))
      }
    }
    let outcomes = recorder.values
    XCTAssertEqual(outcomes.count, 128)
    XCTAssertEqual(outcomes.filter { $0 == .admitted }.count, 1)
    XCTAssertEqual(outcomes.filter { $0 == .alreadyClaimed }.count, 127)
    XCTAssertEqual(fixture.hardware.installCount(on: 0), 1)
    XCTAssertTrue(fixture.admission.machineAdmitted)
  }

  func testConcurrentCPUStartsCountEveryCPUExactlyOnce() throws {
    let cpus = 64
    let fixture = try makeFixture(cpuCount: cpus)
    let hardware = fixture.hardware
    let admission = fixture.admission
    let recorder = AdmissionOutcomes()
    DispatchQueue.concurrentPerform(iterations: cpus) { cpu in
      hardware.run(cpu: cpu) {
        recorder.record(admission.admitCurrentCPU(hardware))
      }
    }
    let outcomes = recorder.values
    XCTAssertEqual(outcomes.count, cpus)
    XCTAssertEqual(outcomes.filter { $0 == .admitted }.count, cpus)
    for cpu in 0..<cpus {
      XCTAssertEqual(fixture.hardware.installCount(on: cpu), 1)
      XCTAssertTrue(fixture.admission.cpuClaimed(cpu))
    }
    XCTAssertTrue(fixture.admission.machineAdmitted)
    XCTAssertFalse(fixture.admission.machineFailed)
  }

  func testDuplicateAndForeignCPUAttemptsDoNotInstallAgain() throws {
    let fixture = try makeFixture(cpuCount: 2)
    fixture.hardware.run(cpu: 0) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .admitted)
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .alreadyClaimed)
    }
    XCTAssertEqual(fixture.hardware.installCount(on: 0), 1)
    fixture.hardware.run(cpu: nil) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .compositionRefused)
    }
    fixture.hardware.run(cpu: 2) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .compositionRefused)
    }
    XCTAssertEqual(fixture.hardware.installCount(on: 0), 1)
    XCTAssertEqual(fixture.hardware.installCount(on: 1), 0)
    XCTAssertFalse(fixture.admission.machineAdmitted)
    XCTAssertFalse(fixture.admission.machineFailed)
  }

  func testMismatchedHardwarePopulationIsCompositionRefusal() throws {
    let fixture = try makeFixture(cpuCount: 1)
    let foreign = AdmissionHardware(cpuCount: 2)
    foreign.run(cpu: 0) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(foreign), .compositionRefused)
    }
    XCTAssertFalse(fixture.admission.cpuClaimed(0))
    XCTAssertEqual(foreign.installCount(on: 0), 0)
    XCTAssertFalse(fixture.admission.machineAdmitted)
    XCTAssertFalse(fixture.admission.machineFailed)
  }

  /// A migration in the small window before masking must not consume the
  /// old CPU's exact-once claim. The stable post-mask CPU is the one whose
  /// activation runs and whose proof is counted.
  func testMigrationImmediatelyBeforeMaskClaimsTheActualCPU() throws {
    let fixture = try makeFixture(cpuCount: 2, maskMigrationTargets: [0: 1])
    fixture.hardware.run(cpu: 0) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .admitted)
    }
    XCTAssertFalse(fixture.admission.cpuClaimed(0))
    XCTAssertTrue(fixture.admission.cpuClaimed(1))
    XCTAssertEqual(fixture.hardware.installCount(on: 0), 0)
    XCTAssertEqual(fixture.hardware.installCount(on: 1), 1)
    XCTAssertFalse(fixture.admission.machineFailed)
  }

  func testMigrationAfterActivationIsTerminalRatherThanMiscounted() throws {
    let fixture = try makeFixture(cpuCount: 2, migrationTargets: [0: 1])
    fixture.hardware.run(cpu: 0) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .installFailed)
    }
    XCTAssertTrue(fixture.admission.cpuClaimed(0))
    XCTAssertFalse(fixture.admission.cpuClaimed(1))
    XCTAssertEqual(fixture.hardware.installCount(on: 0), 1)
    XCTAssertTrue(fixture.admission.machineFailed)
    XCTAssertFalse(fixture.admission.machineAdmitted)
  }

  func testInstallFailureIsTerminalForTheWholeMachine() throws {
    let fixture = try makeFixture(cpuCount: 2, failingCPUs: [0])
    fixture.hardware.run(cpu: 0) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .installFailed)
    }
    XCTAssertTrue(fixture.admission.cpuClaimed(0))
    XCTAssertTrue(fixture.admission.machineFailed)
    XCTAssertFalse(fixture.admission.machineAdmitted)

    fixture.hardware.run(cpu: 1) {
      XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .machineFailed)
    }
    XCTAssertFalse(fixture.admission.cpuClaimed(1))
    XCTAssertEqual(fixture.hardware.installCount(on: 1), 0)
  }

  private func admissionEvidenceCost(cpus: Int, samples: Int) throws -> UInt64 {
    let fixture = try makeFixture(cpuCount: cpus)
    for cpu in 0..<cpus {
      fixture.hardware.run(cpu: cpu) {
        XCTAssertEqual(fixture.admission.admitCurrentCPU(fixture.hardware), .admitted)
      }
    }
    var best = UInt64.max
    for _ in 0..<5 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<samples {
        _ = fixture.admission.machineAdmitted
      }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  func testMachineAdmissionEvidenceCostDoesNotGrowWithCPUs() throws {
    let samples = 10_000
    _ = try admissionEvidenceCost(cpus: 1, samples: samples)
    let small = try admissionEvidenceCost(cpus: 1, samples: samples)
    let large = try admissionEvidenceCost(cpus: 512, samples: samples)
    print("protection-key admission evidence, \(samples) reads: 1 CPU \(small) ns, 512 CPUs \(large) ns")
    XCTAssertLessThan(large, small * 4 + 1_000_000)
  }
}
