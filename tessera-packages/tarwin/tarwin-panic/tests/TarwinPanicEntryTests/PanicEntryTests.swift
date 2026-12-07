import Foundation
import KCore
import XCTest

@testable import TarwinPanic
@testable import TarwinPanicEntry
import TarwinEntryTestPlatform

final class PanicEntryTests: XCTestCase {
  override func setUp() {
    super.setUp()
    panicInstallation = nil
    earlyPanic.storeRelease(0)
  }

  override func tearDown() {
    world?.finish()
    world = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)
    super.tearDown()
  }

  private func decode(_ bytes: [UInt8]?) -> PanicCause? {
    guard let bytes else { return nil }
    return PanicCauseEncoding.decode(byteCount: bytes.count) { bytes[$0] }?.cause
  }

  // MARK: The stack protector's failure entry

  func testStackCheckFailureStopsTheOtherCPUsRecordsMemoryCorruptionAndResets() {
    world = World(cpus: 4)
    XCTAssertFalse(tarwin_panic_in_progress_entry())
    for cpu in [0, 2, 3] as [UInt32] { world.idle(cpu) }
    world.run(on: 1) { tarwin_stack_check_failed_entry() }
    world.waitForHalt(of: [0, 1, 2, 3])

    XCTAssertTrue(world.returned.isEmpty, "a failed frame was returned to")
    XCTAssertTrue(tarwin_panic_in_progress_entry())
    let cause = decode(world.recorded.first)
    XCTAssertEqual(cause, .stackGuard(cpu: 1))
    XCTAssertEqual(cause?.code, .memoryCorruption)
    XCTAssertEqual(
      world.statuses,
      [
        .captured(.interrupt), .captured(.panicking), .captured(.interrupt),
        .captured(.interrupt),
      ])
    // Stopped, then recorded, then reset, and only then halted.
    let journal = world.journal
    let record = journal.firstIndex(of: "record")
    let reset = journal.firstIndex(of: "reset")
    let halt = journal.firstIndex(of: "halt 1")
    XCTAssertNotNil(record)
    XCTAssertEqual(journal.filter { $0 == "reset" }.count, 1)
    for cpu in [0, 2, 3] {
      let captured = journal.firstIndex(of: "capture \(cpu)")
      XCTAssertNotNil(captured)
      if let captured, let record { XCTAssertLessThan(captured, record) }
    }
    if let record, let reset, let halt {
      XCTAssertLessThan(record, reset)
      XCTAssertLessThan(reset, halt)
    } else {
      XCTFail("the sequence did not finish: \(journal)")
    }
    XCTAssertFalse(journal.contains("dump"), "a release image wrote a kernel dump")
  }

  func testEveryCPUsRegistersAndBacktraceReachTheRecordWriter() {
    world = World(cpus: 3)
    for cpu in [0, 1] as [UInt32] { world.idle(cpu) }
    world.run(on: 2) { tarwin_stack_check_failed_entry() }
    world.waitForHalt(of: [0, 1, 2])
    for cpu in 0..<3 {
      XCTAssertEqual(world.registers[cpu], (0..<8).map { UInt8(cpu * 16 + $0) })
      XCTAssertEqual(world.frames[cpu], [0x1000 + UInt64(cpu)])
    }
  }

  func testACPUWithInterruptsMaskedIsStoppedByTheForcedStop() {
    world = World(cpus: 3)
    world.setMasked(2)
    world.idle(0)
    world.idle(2, context: 0x7000)
    world.run(on: 1) { tarwin_stack_check_failed_entry() }
    world.waitForHalt(of: [0, 1, 2])
    XCTAssertEqual(
      world.statuses, [.captured(.interrupt), .captured(.panicking), .captured(.nonMaskable)])
    XCTAssertEqual(world.journal.filter { $0.hasPrefix("force") }, ["force 2"])
    // The stop handler's interrupted context is what the capture is given.
    XCTAssertEqual(world.captureContexts[2], 0x7000)
  }

  func testAnOfflineCPUIsNeitherStoppedNorWaitedFor() {
    world = World(cpus: 3)
    world.setOffline(2)
    world.idle(0)
    world.run(on: 1) { tarwin_stack_check_failed_entry() }
    world.waitForHalt(of: [0, 1])
    XCTAssertEqual(world.statuses, [.captured(.interrupt), .captured(.panicking), .offline])
    XCTAssertFalse(world.journal.contains { $0.hasPrefix("force") })
  }

  // MARK: The Swift entry

  func testPanicCarriesItsCauseAndContextIntoTheLogAndTheRecord() {
    world = World(cpus: 2, image: .debug)
    world.idle(1)
    let cause = PanicCause.kernelFault(cpu: 0, pc: 0xffff_8000_0000_4000, address: 8, syndrome: 5)
    world.run(on: 0) { tarwinPanic(cause, context: UnsafeRawPointer(bitPattern: 0x9000)) }
    world.waitForHalt(of: [0, 1])
    XCTAssertEqual(decode(world.published.first), cause)
    // One encoding, with one time, in the log tail and the record.
    XCTAssertEqual(world.recorded, world.published)
    XCTAssertEqual(world.captureContexts[0], 0x9000)
    // A debug image dumps between the record and the reset.
    let journal = world.journal
    if let record = journal.firstIndex(of: "record"), let dump = journal.firstIndex(of: "dump"),
      let reset = journal.firstIndex(of: "reset")
    {
      XCTAssertLessThan(record, dump)
      XCTAssertLessThan(dump, reset)
    } else {
      XCTFail("no dump on a debug image: \(journal)")
    }
  }

  func testALockupFoundOnAnotherCPUIsRunByTheObserver() {
    world = World(cpus: 3)
    world.setMasked(2)
    world.idle(0)
    world.idle(2)
    let cause = PanicCause.lockup(
      .hard, cpu: 2, detectedBy: 1, stalledNanoseconds: 21_000_000_000)
    world.run(on: 1) { tarwinPanic(cause) }
    world.waitForHalt(of: [0, 1, 2])
    XCTAssertEqual(decode(world.recorded.first), cause)
    XCTAssertEqual(
      world.statuses, [.captured(.interrupt), .captured(.panicking), .captured(.nonMaskable)])
  }

  func testASecondCPUThatPanicsParksUnderTheFirstCause() {
    world = World(cpus: 2)
    world.run(on: 0) { tarwin_stack_check_failed_entry() }
    // CPU 1 fails on its own before it takes the stop interrupt.
    world.waitForJournal("stop-all")
    world.run(on: 1) { tarwinPanic(.assertion(cpu: 1, pc: 1, site: 2)) }
    world.waitForHalt(of: [0, 1])
    XCTAssertEqual(world.recorded.count, 1)
    XCTAssertEqual(decode(world.recorded.first), .stackGuard(cpu: 0))
    XCTAssertEqual(world.statuses, [.captured(.panicking), .captured(.concurrentPanic)])
    XCTAssertEqual(world.journal.filter { $0 == "reset" }.count, 1)
  }

  // MARK: Invariant entries

  func testAssertionEntryPanicsWithTheAssertionSiteAndCheckingPC() {
    world = World(cpus: 2)
    world.idle(1)
    world.run(on: 0) { tarwin_assertion_failed_entry(0x5150, 0x60f0) }
    world.waitForHalt(of: [0, 1])
    XCTAssertEqual(decode(world.recorded.first), .assertion(cpu: 0, pc: 0x60f0, site: 0x5150))
  }

  func testAssertionCheckReturnsOnlyWhenTheInvariantHolds() {
    world = World(cpus: 1)
    tarwin_assert_entry(1, 0x5150, 0x60f0)
    XCTAssertTrue(world.journal.isEmpty)
    world.run(on: 0) { tarwin_assert_entry(0, 0x5150, 0x60f0) }
    world.waitForHalt(of: [0])
    XCTAssertEqual(decode(world.recorded.first), .assertion(cpu: 0, pc: 0x60f0, site: 0x5150))
  }

  func testAllocatorCorruptionEntryPreservesTheDamagedAddressTypeAndCheck() {
    world = World(cpus: 1)
    world.run(on: 0) { tarwin_allocator_corruption_entry(0xdead, 17, 23, 0xbeef) }
    world.waitForHalt(of: [0])
    XCTAssertEqual(
      decode(world.recorded.first),
      .allocatorCorruption(cpu: 0, pc: 0xbeef, address: 0xdead, type: 17, check: 23))
  }

  func testLockOrderEntryPanicsAsACycleOnlyOnADebugImage() {
    world = World(cpus: 1, image: .debug)
    world.run(on: 0) { tarwin_lock_order_cycle_entry(11, 13, 0x7000) }
    world.waitForHalt(of: [0])
    let cause = decode(world.recorded.first)
    XCTAssertEqual(cause, .lockOrderCycle(image: .debug, cpu: 0, pc: 0x7000, held: 11, acquiring: 13))
    XCTAssertEqual(cause?.code, .lockOrderCycle)
    world.finish()
    world = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)

    world = World(cpus: 1, image: .release)
    world.run(on: 0) { tarwin_lock_order_cycle_entry(11, 13, 0x7000) }
    world.waitForHalt(of: [0])
    let releaseCause = decode(world.recorded.first)
    XCTAssertEqual(
      releaseCause, .lockOrderCycle(image: .release, cpu: 0, pc: 0x7000, held: 11, acquiring: 13))
    XCTAssertEqual(releaseCause?.code, .unexpectedKernelFault)
  }

  // MARK: Stop requests

  func testAStopRequestWithNoPanicBehindItReturns() {
    world = World(cpus: 2)
    tarwin_panic_stop_entry(1, nil)
    tarwin_panic_stop_entry(2, nil)
    XCTAssertTrue(world.journal.isEmpty)
    XCTAssertTrue(world.halted.isEmpty)
    XCTAssertFalse(tarwin_panic_in_progress_entry())
  }

  // MARK: Before installation

  func testAPanicBeforeInstallationPublishesItsCauseResetsAndHalts() {
    world = World(cpus: 1, installed: false)
    XCTAssertFalse(tarwin_panic_in_progress_entry())
    tarwin_panic_stop_entry(1, nil)
    world.run(on: 0) { tarwin_stack_check_failed_entry() }
    world.waitForHalt(of: [0])
    XCTAssertEqual(decode(world.published.first), .stackGuard(cpu: 0))
    XCTAssertEqual(world.journal, ["publish", "reset", "halt 0"])
    XCTAssertTrue(tarwin_panic_in_progress_entry())
    XCTAssertTrue(world.returned.isEmpty)
  }

  func testInstallationRefusesStorageThatDoesNotFitAndASecondInstallation() {
    world = World(cpus: 1, installed: false)
    let bytes = panicEntryBytesRequired(cpuCount: 2, registerCapacity: 16, frameCapacity: 4)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 64, alignment: 64)
    defer { memory.deallocate() }
    func install(_ storage: UnsafeMutableRawBufferPointer) -> Bool {
      installPanicEntry(
        storage: storage, cpuCount: 2, registerCapacity: 16, frameCapacity: 4, image: .release)
    }
    XCTAssertFalse(install(UnsafeMutableRawBufferPointer(rebasing: memory[0..<(bytes - 1)])))
    XCTAssertFalse(install(UnsafeMutableRawBufferPointer(rebasing: memory[8...])))
    XCTAssertNil(withPanicState { _, _ in true })
    XCTAssertNil(panicEntryBytesRequired(cpuCount: 0, registerCapacity: 16, frameCapacity: 4))

    XCTAssertTrue(install(UnsafeMutableRawBufferPointer(rebasing: memory[0..<bytes])))
    XCTAssertEqual(withPanicState { _, area in area.cpuCount }, 2)
    XCTAssertFalse(install(UnsafeMutableRawBufferPointer(rebasing: memory[0..<bytes])))
    panicInstallation = nil
  }

  // MARK: Scale

  /// What healthy code pays: the watchdog thread's question and a stop
  /// interrupt with no panic behind it are one atomic load each, whatever
  /// the CPU count.
  func testHealthyPathBenchmarkAt4096CPUs() {
    world = World(cpus: 4096)
    measure {
      var panicking = 0
      for _ in 0..<200_000 {
        if tarwin_panic_in_progress_entry() { panicking += 1 }
        tarwin_panic_stop_entry(1, nil)
      }
      XCTAssertEqual(panicking, 0)
    }
  }
}
