import TarwinArchAarch64
import TarwinSched
import TarwinSchedPorts
import XCTest

/// Section 12.10 rule 3 on aarch64: what a thread finds in its scalable
/// registers after first uses, switches, kernel brackets and migrations.
final class ArmLazyVectorTests: XCTestCase {
  private typealias Port = ArmLazyVectors<ArmCPU, Areas>
  private typealias Heart = SchedulerHeart<LazyVectorMachine<OrdinaryMachine, Port>>

  private let sve = ExtendedVectorUnit.sve
  private let sme = ExtendedVectorUnit.sme

  private func lengths(sve: Int = 64, streaming: Int = 32) -> ArmLazyVectorLengths {
    ArmLazyVectorLengths(sveBytes: UInt64(sve), streamingBytes: UInt64(streaming))!
  }

  private func heart(_ cpu: ArmCPU, _ areas: Areas, identity: UInt64 = 1, _ lengths: ArmLazyVectorLengths) -> Heart {
    SchedulerHeart(
      now: 0, identity: identity,
      machine: LazyVectorMachine(
        machine: OrdinaryMachine(),
        port: Port(hardware: cpu, storage: areas, lengths: lengths)))
  }

  private func give(_ areas: Areas, _ unit: ExtendedVectorUnit, _ thread: UInt64, _ lengths: ArmLazyVectorLengths) {
    areas.give(
      unit, thread: thread, bytes: lengths.areaBytes(of: unit)!,
      alignment: ArmLazyVectorLengths.areaAlignment)
  }

  /// Two runnable threads, thread 1 on the CPU.
  private func twoThreads(_ heart: inout Heart) {
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .unchanged(thread: 1))
  }

  private var clock = UInt64(0)

  /// The running thread yields, as often as the scheduler's fairness asks,
  /// until `next` is on the CPU.
  private func yield(_ heart: inout Heart, to next: UInt64) {
    for _ in 0..<8 where heart.running != next {
      clock += tick
      _ = heart.dispatch(now: clock, yield: true)
    }
    XCTAssertEqual(heart.running, next)
  }

  func testAThreadCannotExecuteAUnitBeforeItsFirstUseAndCanAfter() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)

    XCTAssertFalse(cpu.userFillScalable(0x11))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x11))
    // The other unit still traps, and so does everything for the thread
    // that has used nothing.
    XCTAssertFalse(cpu.userSetStatus(1))
    yield(&heart, to: 2)
    XCTAssertFalse(cpu.userFillScalable(0x22))
    XCTAssertNil(cpu.userScalable())
    XCTAssertEqual(cpu.kernelTraps, 0)
  }

  func testAFirstUseKeepsTheOrdinaryRegistersAndShowsNothingOfAnotherThread() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    give(areas, sve, 2, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x5c))
    yield(&heart, to: 2)

    // Thread 2 has ordinary registers of its own, then touches SVE.
    for register in 0..<32 { XCTAssertTrue(cpu.userSetVector(register, UInt8(0x80 + register))) }
    // What thread 1 left above the ordinary registers is still in the CPU.
    cpu.z[3][40] = 0x5c
    cpu.p[2][1] = 0x5c
    cpu.ffr[0] = 0x5c
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 2, now: clock), .enabled)
    let seen = cpu.userScalable()!
    for register in 0..<32 {
      XCTAssertEqual(Array(seen[register][..<16]), [UInt8](repeating: UInt8(0x80 + register), count: 16))
      XCTAssertEqual(Array(seen[register][16...]), [UInt8](repeating: 0, count: 48))
    }
    for other in seen[32...] { XCTAssertEqual(other, [UInt8](repeating: 0, count: 8)) }
    XCTAssertEqual(cpu.kernelTraps, 0)
  }

  func testEachThreadFindsItsOwnScalableRegistersAfterSwitches() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    give(areas, sve, 2, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x10))
    let first = cpu.userScalable()!
    yield(&heart, to: 2)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 2, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x60))
    let second = cpu.userScalable()!
    XCTAssertNotEqual(first, second)

    for _ in 0..<3 {
      yield(&heart, to: 1)
      XCTAssertEqual(cpu.userScalable(), first)
      yield(&heart, to: 2)
      XCTAssertEqual(cpu.userScalable(), second)
    }
    XCTAssertEqual(cpu.kernelTraps, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }

  func testAStreamingThreadComesBackInItsModeWithItsMatrixAndItsStatus() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sme, 1, lengths)

    XCTAssertFalse(cpu.userSetStatus(3))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userSetStatus(3))
    XCTAssertTrue(cpu.userFillScalable(0x31))
    XCTAssertTrue(cpu.userFillMatrix(0x47))
    cpu.fpsr = 0x1b
    let registers = cpu.userScalable()!
    let matrix = cpu.za
    let table = cpu.zt0

    yield(&heart, to: 2)
    // The next thread, and the kernel, are not in the first one's mode,
    // and the unit is closed to a thread that never used it.
    XCTAssertEqual(cpu.svcr, 0)
    XCTAssertFalse(cpu.userSetStatus(1))
    XCTAssertTrue(cpu.userSetVector(0, 0xee))
    cpu.fpsr = 0x02

    yield(&heart, to: 1)
    XCTAssertEqual(cpu.svcr, 3)
    XCTAssertEqual(cpu.userScalable(), registers)
    XCTAssertEqual(cpu.za, matrix)
    XCTAssertEqual(cpu.zt0, table)
    // The mode change on the way in did not replace the status the
    // ordinary restore gave the thread (which this machine leaves as is).
    XCTAssertEqual(cpu.fpsr, 0x02)
    XCTAssertEqual(cpu.kernelTraps, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }

  func testAThreadWithBothUnitsKeepsWhicheverRegistersItsModeHas() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    give(areas, sme, 1, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .enabled)

    // Out of streaming mode with ZA on: the SVE registers and the matrix.
    XCTAssertTrue(cpu.userSetStatus(2))
    XCTAssertTrue(cpu.userFillScalable(0x21))
    XCTAssertTrue(cpu.userFillMatrix(0x09))
    let plain = cpu.userScalable()!
    let matrix = cpu.za
    yield(&heart, to: 2)
    XCTAssertEqual(cpu.svcr, 0)
    yield(&heart, to: 1)
    XCTAssertEqual(cpu.svcr, 2)
    XCTAssertEqual(cpu.userScalable(), plain)
    XCTAssertEqual(cpu.za, matrix)

    // In streaming mode: the streaming registers, at their own length.
    XCTAssertTrue(cpu.userSetStatus(3))
    XCTAssertTrue(cpu.userFillScalable(0x77))
    let streamed = cpu.userScalable()!
    yield(&heart, to: 2)
    yield(&heart, to: 1)
    XCTAssertEqual(cpu.svcr, 3)
    XCTAssertEqual(cpu.userScalable(), streamed)
    XCTAssertEqual(cpu.za, matrix)
    XCTAssertEqual(cpu.kernelTraps, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }

  func testAKernelFloatingPointBracketRunsOutsideTheThreadsModeAndGivesItBack() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    give(areas, sme, 1, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x44))
    let registers = cpu.userScalable()!

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    // Kernel vector code: it writes ordinary registers, clearing the rest.
    for register in 0..<32 { XCTAssertTrue(cpu.userSetVector(register, 0xff)) }
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: clock), .completed(.unchanged(thread: 1)))
    XCTAssertEqual(cpu.userScalable(), registers)

    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userSetStatus(1))
    XCTAssertTrue(cpu.userFillScalable(0x66))
    let streamed = cpu.userScalable()!
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(cpu.svcr, 0)
    for register in 0..<32 { XCTAssertTrue(cpu.userSetVector(register, 0xff)) }
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: clock), .completed(.unchanged(thread: 1)))
    XCTAssertEqual(cpu.svcr, 1)
    XCTAssertEqual(cpu.userScalable(), streamed)
    XCTAssertEqual(cpu.kernelTraps, 0)
  }

  func testAMigratedThreadFindsItsUnitsOnTheOtherCPUWithoutATrap() throws {
    let first = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let second = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var source = heart(first, areas, identity: 1, lengths)
    var destination = heart(second, areas, identity: 2, lengths)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(1, now: 0), .leftIdle(to: 1))
    give(areas, sve, 1, lengths)
    give(areas, sme, 1, lengths)
    XCTAssertEqual(source.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertEqual(source.extendedVectorFirstUse(.sme, thread: 1, now: clock), .enabled)
    XCTAssertTrue(first.userSetStatus(2))
    XCTAssertTrue(first.userFillScalable(0x3a))
    XCTAssertTrue(first.userFillMatrix(0x51))
    let registers = first.userScalable()!
    let matrix = first.za
    XCTAssertEqual(source.blockRunning(now: clock), .enteredIdle(from: 1))

    let migration = try XCTUnwrap(source.migrationSnapshot(1, now: clock))
    XCTAssertTrue(source.exportMigration(migration, now: clock))
    XCTAssertNotNil(destination.importMigration(
      migration, now: clock, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(destination.wake(1, now: clock), .leftIdle(to: 1))
    XCTAssertEqual(second.svcr, 2)
    XCTAssertEqual(second.userScalable(), registers)
    XCTAssertEqual(second.za, matrix)
    XCTAssertEqual(first.kernelTraps + second.kernelTraps, 0)
  }

  func testAUnitIsRefusedWithoutStorageOrWithoutTheUnit() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 0)
    let areas = Areas()
    let lengths = lengths(sve: 64, streaming: 0)
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)

    // No area yet.
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .refused)
    XCTAssertFalse(cpu.userFillScalable(1))
    // An area too small for the machine's length.
    areas.give(sve, thread: 1, bytes: lengths.areaBytes(of: sve)! - 16, alignment: 16)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .refused)
    // A unit the machine does not have, and one aarch64 never has.
    XCTAssertNil(lengths.areaBytes(of: sme))
    areas.give(sme, thread: 1, bytes: 65_536, alignment: 16)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
    XCTAssertEqual(cpu.access, .ordinaryFloatingPoint)

    give(areas, sve, 1, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertEqual(cpu.kernelTraps, 0)
  }

  func testAnSVETrapInStreamingModeIsNotAFirstUse() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    give(areas, sme, 1, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userSetStatus(1))
    XCTAssertTrue(cpu.userFillScalable(0x12))
    let streamed = cpu.userScalable()!
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .refused)
    XCTAssertEqual(cpu.userScalable(), streamed)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), sme.bit)
  }

  func testLostStorageIsReportedAndNeverReadsAnotherThreadsState() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .enabled)
    XCTAssertFalse(heart.machine.port.stateLost)
    areas.take(sve, thread: 1)
    yield(&heart, to: 2)
    XCTAssertTrue(heart.machine.port.stateLost)
  }

  func testTheAccessControlIsWrittenOnlyWhenTheMaskChanges() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    yield(&heart, to: 2)
    let settled = cpu.accessWrites
    for _ in 0..<8 {
      clock += tick
      _ = heart.dispatch(now: clock, yield: true)
    }
    // Two threads with the same (empty) mask: no write per switch.
    XCTAssertEqual(cpu.accessWrites, settled)
    heart.machine.port.forgetPublishedAccess()
    clock += tick
    _ = heart.dispatch(now: clock, yield: true)
    XCTAssertEqual(cpu.accessWrites, settled + 1)
  }

  func testAFailedFirstUseCopyIsReportedAndDoesNotEnterTheMask() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sve, 1, lengths)
    cpu.failRestoreSVE = true

    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
    XCTAssertTrue(heart.machine.port.stateLost)
    XCTAssertEqual(cpu.access, .ordinaryFloatingPoint)
  }

  func testARefusedSMEControlResetIsReported() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 32)
    let areas = Areas()
    let lengths = lengths()
    var heart = heart(cpu, areas, lengths)
    twoThreads(&heart)
    give(areas, sme, 1, lengths)
    cpu.svcr = 1
    cpu.failSetStatusControl = true

    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
    XCTAssertTrue(heart.machine.port.stateLost)
    XCTAssertEqual(cpu.access, .ordinaryFloatingPoint)
  }

  /// A full resident set of threads that all own SVE at the architecture's
  /// longest vector, rotated: a switch copies two images and looks two
  /// areas up, whatever the number of threads.
  func testSwitchBenchmarkWithEveryThreadOwningTheLongestVectors() {
    let cpu = ArmCPU(sveBytes: 256, streamingBytes: 0)
    let areas = Areas()
    let lengths = lengths(sve: 256, streaming: 0)
    var heart = heart(cpu, areas, lengths)
    for id in UInt64(1)...64 {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
      give(areas, sve, id, lengths)
    }
    var now = UInt64(0)
    for _ in 0..<64 {
      XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: heart.running, now: now), .enabled)
      now += 1_000
      _ = heart.dispatch(now: now, yield: true)
    }
    let before = areas.lookups
    var switches = 0
    measureOperations {
      for _ in 0..<256 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
        switches += 1
      }
    }
    XCTAssertEqual(areas.lookups - before, 2 * switches)
    XCTAssertEqual(cpu.kernelTraps, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }
}
