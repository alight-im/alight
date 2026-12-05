import Foundation
import TarwinArchHostedMachine
import TarwinArchHostedTrace
import TarwinBoot
import TarwinPanic
import TarwinPanicRecord
import TarwinTrace
import XCTest

/// Section 30 across resets of one hosted machine: each test boots a kernel
/// on a reset domain, lets it fail, and reads what the next boot finds.
final class HostedPanicTests: XCTestCase {
  private let cpus: UInt32 = 4

  private func domain() throws -> HostedResetDomain {
    try XCTUnwrap(HostedResetDomain(reservedBytes: Int(PanicLayout.maxBytes)))
  }

  /// What the boot after a panic finds: a warm software reset asked for by
  /// `owner`, and a valid record naming `cause` with every CPU accounted
  /// for the way it was stopped. Collects the record.
  private func checkLeftRecord(
    _ domain: HostedResetDomain, of kernel: HostedKernel, owner: UInt32, cause: PanicCause,
    forced: Set<UInt32> = [], file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let indication = try XCTUnwrap(domain.takeResetIndication(), file: file, line: line)
    XCTAssertEqual(indication.kind, .warm, file: file, line: line)
    XCTAssertEqual(indication.cause, .software, file: file, line: line)
    XCTAssertEqual(indication.cpu, Int(owner), file: file, line: line)
    XCTAssertNil(domain.takeResetIndication(), "reported once", file: file, line: line)

    let record = LeftRecord(region: domain.reservedRegion)
    XCTAssertGreaterThan(record.length, 0, file: file, line: line)
    XCTAssertLessThanOrEqual(record.length, PanicLayout.maxBytes, file: file, line: line)
    XCTAssertEqual(record.diagnostic, panicRecordDiagnostic(cause.code), file: file, line: line)
    XCTAssertEqual(record.cause, cause, file: file, line: line)
    // The log tail is the kernel log (its boot line, then what the panic
    // reported to it) followed by the cause; the trace tail is every CPU's
    // ring.
    let entries = record.logEntries
    XCTAssertEqual(entries.first?.category, .boot, file: file, line: line)
    XCTAssertEqual(entries.count, 3, file: file, line: line)
    XCTAssertEqual(
      record.tracedCPUs, Set(0..<cpus), file: file, line: line)
    for cpu in 0..<cpus {
      let saved = try XCTUnwrap(record.registers(cpu), file: file, line: line)
      let expected: PanicStopSource =
        cpu == owner ? .panicking : forced.contains(cpu) ? .nonMaskable : .interrupt
      XCTAssertEqual(saved.status, expected.rawValue, "CPU \(cpu)", file: file, line: line)
      XCTAssertEqual(saved.words.first, UInt64(cpu), file: file, line: line)
      let frames = try XCTUnwrap(record.frames(cpu), file: file, line: line)
      XCTAssertFalse(frames.isEmpty, "CPU \(cpu) has a backtrace", file: file, line: line)
      XCTAssertEqual(frames, kernel.capturedFrames[cpu], file: file, line: line)
    }
    let archive = try XCTUnwrap(record.collect(), file: file, line: line)
    XCTAssertFalse(archive.isEmpty, file: file, line: line)
    XCTAssertEqual(record.length, 0, "collection clears the region", file: file, line: line)
  }

  /// §30.2 items 1 and 2, §30.1: a scheduling kernel is serviced and never
  /// reset; a CPU that stops taking interrupts is found by another CPU's
  /// timer interrupt, stopped by NMI and recorded.
  func testAHardLockupIsFoundByAnotherCPUAndRecordedAcrossTheReset() throws {
    let domain = try domain()
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 1_000))
    defer { kernel.shutDown() }
    let timeout = kernel.policy.timeoutNanoseconds
    // Several watchdog timeouts of ordinary scheduling.
    XCTAssertTrue(kernel.advance(seconds: 4 * timeout / HostedKernel.tick + 1))
    XCTAssertFalse(kernel.machine.isReset)
    XCTAssertFalse(kernel.state.pointee.isPanicking)
    XCTAssertGreaterThan(kernel.serviceTimes.count, 4, "the watchdog was serviced")
    for (earlier, later) in zip(kernel.serviceTimes, kernel.serviceTimes.dropFirst()) {
      XCTAssertLessThan(later - earlier, timeout, "never a timeout apart")
    }

    let stalledAt = kernel.machine.counter()
    kernel.set(2, .stallMasked)
    let hard = LockupThresholds.specified.hardNanoseconds
    XCTAssertFalse(kernel.advance(seconds: 2 * hard / HostedKernel.tick), "the machine reset")
    XCTAssertEqual(kernel.machine.watchdogResetCount, 0, "by the panic, not the watchdog")

    let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
    XCTAssertNotEqual(owned.cpu, 2, "a stalled CPU cannot report itself")
    let cause = owned.outcome.cause
    XCTAssertEqual(
      cause,
      .lockup(.hard, cpu: 2, detectedBy: owned.cpu, stalledNanoseconds: cause.detail))
    XCTAssertGreaterThanOrEqual(cause.detail, hard)
    // Found within two ticks of the threshold, not at some later time.
    XCTAssertLessThan(
      kernel.machine.resetDomain.lastReset?.counter ?? .max,
      stalledAt + hard + 2 * HostedKernel.tick + PanicStopBudget.standard.interruptNanoseconds
        + PanicStopBudget.standard.forcedNanoseconds)
    XCTAssertEqual(owned.outcome.stoppedCPUs, cpus - 1)
    XCTAssertEqual(owned.outcome.unresponsiveCPUs, 0)
    XCTAssertTrue(owned.outcome.resetRequested)
    try checkLeftRecord(domain, of: kernel, owner: owned.cpu, cause: cause, forced: [2])
  }

  /// §30.2 item 2: a CPU that takes interrupts but no longer schedules is
  /// found by its own timer interrupt.
  func testASoftLockupIsFoundByTheCPUsOwnTimer() throws {
    let domain = try domain()
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 5_000))
    defer { kernel.shutDown() }
    let soft = LockupThresholds.specified.softNanoseconds
    XCTAssertTrue(kernel.advance(seconds: 3))
    kernel.set(3, .spin)
    // Under the threshold nothing happens.
    XCTAssertTrue(kernel.advance(seconds: soft / HostedKernel.tick - 2))
    XCTAssertFalse(kernel.state.pointee.isPanicking)
    XCTAssertFalse(kernel.advance(seconds: 6), "the machine reset")

    let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
    XCTAssertEqual(owned.cpu, 3)
    let cause = owned.outcome.cause
    XCTAssertEqual(
      cause, .lockup(.soft, cpu: 3, detectedBy: 3, stalledNanoseconds: cause.detail))
    XCTAssertGreaterThanOrEqual(cause.detail, soft)
    XCTAssertLessThan(cause.detail, LockupThresholds.specified.hardNanoseconds)
    try checkLeftRecord(domain, of: kernel, owner: 3, cause: cause)
  }

  /// §30.2 item 1: a kernel that stops scheduling everywhere, with
  /// interrupts masked so that no detector runs, is reset by the hardware
  /// watchdog one timeout after its last service, and leaves no record.
  func testAKernelThatStopsSchedulingIsResetByTheWatchdog() throws {
    let domain = try domain()
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 9_000))
    defer { kernel.shutDown() }
    let timeout = kernel.policy.timeoutNanoseconds
    XCTAssertTrue(kernel.advance(seconds: timeout / HostedKernel.tick + 3))
    kernel.set(Array(0..<cpus), .stallMasked)
    XCTAssertFalse(kernel.advance(seconds: 2 * timeout / HostedKernel.tick), "the machine reset")

    XCTAssertFalse(kernel.state.pointee.isPanicking)
    XCTAssertTrue(kernel.outcomes.isEmpty)
    XCTAssertEqual(kernel.machine.watchdogResetCount, 1)
    let indication = try XCTUnwrap(domain.takeResetIndication())
    XCTAssertEqual(indication.cause, .watchdog)
    XCTAssertEqual(indication.kind, .warm)
    let lastService = try XCTUnwrap(kernel.serviceTimes.last)
    XCTAssertGreaterThanOrEqual(indication.counter, lastService + timeout)
    XCTAssertLessThan(indication.counter, lastService + timeout + HostedKernel.tick)
    XCTAssertEqual(LeftRecord(region: domain.reservedRegion).length, 0, "no panic, no record")
  }

  /// §30.1: two CPUs fail at once. One owns the panic, the other records
  /// itself and halts, and the record names the owner's cause.
  func testTwoCPUsFailingAtOnceLeaveOneRecord() throws {
    let domain = try domain()
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 2_000))
    defer { kernel.shutDown() }
    XCTAssertTrue(kernel.advance(seconds: 2))
    kernel.set([1, 3], .fail)
    kernel.finishPanic()
    // Every CPU has halted, so the second failing CPU's outcome is in.
    kernel.shutDown()

    let owners = kernel.outcomes.filter { $0.outcome.role == .owner }
    XCTAssertEqual(owners.count, 1)
    let owned = try XCTUnwrap(owners.first)
    XCTAssertTrue([1, 3].contains(owned.cpu))
    let other: UInt32 = owned.cpu == 1 ? 3 : 1
    XCTAssertEqual(
      owned.outcome.cause, .assertion(cpu: owned.cpu, pc: 0x1000 + UInt64(owned.cpu), site: 7))

    let indication = try XCTUnwrap(domain.takeResetIndication())
    XCTAssertEqual(indication.cpu, Int(owned.cpu))
    let record = LeftRecord(region: domain.reservedRegion)
    XCTAssertEqual(record.cause, owned.outcome.cause)
    XCTAssertEqual(record.diagnostic, panicRecordDiagnostic(owned.outcome.cause.code))
    XCTAssertEqual(record.registers(owned.cpu)?.status, PanicStopSource.panicking.rawValue)
    // The other failing CPU either lost the race for the panic and parked
    // itself, or was stopped by the owner's interrupt before it failed.
    let parked = kernel.outcomes.contains { $0.cpu == other && $0.outcome.role == .parked(owner: owned.cpu) }
    XCTAssertEqual(
      record.registers(other)?.status,
      (parked ? PanicStopSource.concurrentPanic : .interrupt).rawValue)
    for cpu in 0..<cpus where cpu != owned.cpu && cpu != other {
      XCTAssertEqual(record.registers(cpu)?.status, PanicStopSource.interrupt.rawValue)
    }
    XCTAssertNotNil(record.collect())
  }

  /// §30.1: "Repeated panics on an unconfirmed slot exhaust its tries and
  /// fall back to the other slot." Every boot goes through the section 6.5
  /// selector; slot A's kernel panics before it confirms the boot.
  func testRepeatedPanicsOnAnUnconfirmedSlotFallBackToTheOtherSlot() throws {
    let domain = try domain()
    var active: UInt8 = 0
    var a = SlotState(tries: 3, confirmed: false)
    var b = SlotState(tries: 0, confirmed: true)
    let granted = a.tries
    var panics: UInt8 = 0
    var clock: UInt64 = 1_000
    var fellBack = false

    for _ in 0..<(Int(granted) + 2) {
      // tarboot: choose, and persist the charge before entering the kernel.
      let selection = chooseSlot(active, a: a, b: b, recover: false)
      if selection.persist {
        active = selection.slot
        if selection.slot == 0 { a.tries = selection.remaining } else { b.tries = selection.remaining }
      }
      let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: clock))
      defer { kernel.shutDown() }
      // The boot after a panic finds and collects the previous kernel's record.
      if panics > 0 {
        let record = LeftRecord(region: domain.reservedRegion)
        XCTAssertEqual(domain.takeResetIndication()?.cause, .software)
        XCTAssertEqual(record.cause?.reason, .assertion)
        XCTAssertNotNil(record.collect())
      }
      if selection.slot != 0 {
        XCTAssertEqual(selection.slot, 1)
        XCTAssertEqual(panics, granted, "slot A was tried exactly as often as it had tries")
        XCTAssertTrue(kernel.advance(seconds: 30), "slot B runs")
        XCTAssertFalse(kernel.state.pointee.isPanicking)
        fellBack = true
        kernel.shutDown()
        break
      }
      XCTAssertTrue(kernel.advance(seconds: 1))
      kernel.set(2, .fail)
      kernel.finishPanic()
      XCTAssertTrue(kernel.machine.isReset)
      XCTAssertEqual(domain.lastReset?.kind, .warm, "through firmware, so the tries are charged")
      panics += 1
      clock = kernel.machine.counter() + 1_000
      kernel.shutDown()
    }
    XCTAssertTrue(fellBack)
  }

  // MARK: The firmware's persistent error store (§28.4 rule 2)

  /// A CPER record another operating system or the firmware left behind.
  private func foreignErrorRecord(identifier: UInt64, bytes: Int = 300) -> [UInt8] {
    var record = [UInt8](repeating: 0x5a, count: bytes)
    record.replaceSubrange(0..<4, with: Array("CPER".utf8))
    for index in 0..<4 { record[20 + index] = UInt8(truncatingIfNeeded: bytes >> (8 * index)) }
    for index in 0..<8 { record[96 + index] = UInt8(truncatingIfNeeded: identifier >> UInt64(8 * index)) }
    return record
  }

  /// The store a kernel booted after the panic composes from the platform.
  private func nextBootErrorStore(
    _ domain: HostedResetDomain, at start: UInt64, file: StaticString = #filePath, line: UInt = #line
  ) throws -> HostedPanicStores {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: start), resetDomain: domain),
      file: file, line: line)
    return HostedPanicStores(machine: machine)
  }

  /// What the next boot collects from the firmware store, and whether it did.
  private func collect<Platform: ErstPlatform>(
    from store: ErstStore<Platform>
  ) throws -> (taken: Bool, record: [UInt8]) {
    var archive: [UInt8] = []
    var expected: UInt64 = 0
    let taken = collectFirmwarePanic(
      store,
      beginArchive: {
        expected = $0
        return true
      },
      archiveByte: { _, byte in
        archive.append(byte)
        return true
      }, finishArchive: { UInt64(archive.count) == expected })
    return (taken, archive)
  }

  /// A panic's record also goes to the firmware store, and the boot after a
  /// power cut, which finds the reserved RAM empty, collects it from there:
  /// the same record, once, leaving another system's records alone.
  func testAPanicRecordIsCollectedFromTheFirmwareStoreAfterThePowerIsCut() throws {
    let domain = try domain()
    let firmware = try XCTUnwrap(domain.installErrorStore())
    XCTAssertTrue(firmware.deposit(foreignErrorRecord(identifier: 0x1234)))
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 3_000))
    defer { kernel.shutDown() }
    XCTAssertTrue(kernel.advance(seconds: 2))
    kernel.set(1, .fail)
    kernel.finishPanic()
    kernel.shutDown()
    let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
    XCTAssertEqual(owned.outcome.record, .ramAndFirmware)
    XCTAssertTrue(kernel.machine.isReset, "the mirror did not keep the machine from resetting")

    let left = LeftRecord(region: domain.reservedRegion)
    let inRAM = Array(domain.reservedRegion[0..<Int(left.length)])
    XCTAssertFalse(inRAM.isEmpty)
    // The power is cut: nothing of the reserved RAM survives.
    domain.reservedRegion.initializeMemory(as: UInt8.self, repeating: 0)
    XCTAssertEqual(LeftRecord(region: domain.reservedRegion).length, 0)

    let nextStore = try nextBootErrorStore(domain, at: kernel.machine.counter() + 1_000)
    defer {
      _ = nextStore.close()
      nextStore.machine.powerOff()
    }
    let firmwareStore = try XCTUnwrap(nextStore.firmware)
    let collected = try collect(from: firmwareStore)
    XCTAssertTrue(collected.taken)
    XCTAssertEqual(collected.record, inRAM)
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: collected.record.count, alignment: 8)
    defer { copy.deallocate() }
    copy.copyBytes(from: collected.record)
    let record = LeftRecord(region: copy)
    XCTAssertEqual(record.cause, owned.outcome.cause)
    XCTAssertEqual(record.registers(1)?.status, PanicStopSource.panicking.rawValue)
    XCTAssertEqual(record.frames(1), kernel.capturedFrames[1])

    XCTAssertNotNil(firmware.record(identifier: 0x1234), "another system's record was left")
    XCTAssertNil(
      firmware.record(identifier: PanicErrorRecordLayout.recordIdentifier),
      "only the panic record was removed")
    XCTAssertFalse(try collect(from: firmwareStore).taken, "collected once")
  }

  /// A second panic before the first was collected replaces it in the store,
  /// as it does in the reserved RAM: the store does not fill with panics.
  func testALaterPanicReplacesTheUncollectedOneInTheFirmwareStore() throws {
    let domain = try domain()
    let firmware = try XCTUnwrap(domain.installErrorStore())
    var causes: [PanicCause] = []
    var clock: UInt64 = 1_000
    for cpu in [UInt32(1), 2] {
      let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: clock))
      defer { kernel.shutDown() }
      XCTAssertTrue(kernel.advance(seconds: 1))
      kernel.set(cpu, .fail)
      kernel.finishPanic()
      kernel.shutDown()
      let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
      XCTAssertEqual(owned.outcome.record, .ramAndFirmware)
      causes.append(owned.outcome.cause)
      clock = kernel.machine.counter() + 100 * HostedKernel.tick
    }
    XCTAssertEqual(firmware.recordCount, 1)
    let nextStore = try nextBootErrorStore(domain, at: clock)
    defer {
      _ = nextStore.close()
      nextStore.machine.powerOff()
    }
    let firmwareStore = try XCTUnwrap(nextStore.firmware)
    let collected = try collect(from: firmwareStore)
    XCTAssertTrue(collected.taken)
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: collected.record.count, alignment: 8)
    defer { copy.deallocate() }
    copy.copyBytes(from: collected.record)
    XCTAssertEqual(LeftRecord(region: copy).cause, causes.last)
    XCTAssertNotEqual(causes.first, causes.last)
    XCTAssertEqual(firmware.recordCount, 0)
  }

  /// Firmware that never finishes costs the panic a bounded wait: the
  /// machine still resets and the record is in the reserved RAM.
  func testAFirmwareStoreThatNeverAnswersDoesNotKeepThePanicFromResetting() throws {
    let domain = try domain()
    let firmware = try XCTUnwrap(
      domain.installErrorStore(
        HostedErrorStoreConfiguration(
          operationMicroseconds: 20, advertisedMaximumMicroseconds: 200)))
    let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 7_000))
    defer { kernel.shutDown() }
    XCTAssertTrue(kernel.advance(seconds: 2))
    firmware.setHung(true)
    kernel.set(0, .fail)
    kernel.finishPanic()
    kernel.shutDown()

    let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
    XCTAssertEqual(owned.outcome.record, .ramOnly)
    XCTAssertTrue(owned.outcome.resetRequested)
    XCTAssertTrue(kernel.machine.isReset)
    XCTAssertEqual(firmware.executedOperationCount, 1, "asked once, not retried")
    XCTAssertEqual(
      firmware.interruptedOperationCount, 1,
      "the bounded wait ended before firmware completion; the reset cut the operation short")
    try checkLeftRecord(domain, of: kernel, owner: 0, cause: owned.outcome.cause)
    XCTAssertEqual(firmware.recordCount, 0)
  }

  /// A store with no room for the record, and a machine whose firmware has
  /// no usable store, leave the panic as it is without a store: recorded in
  /// RAM, reset.
  func testAFullOrUnusableFirmwareStoreLeavesTheRecordInRAM() throws {
    for full in [true, false] {
      let domain = try domain()
      // Full: room for less than a record. Unusable: a range that cannot
      // hold a record header, which the platform itself refuses to publish.
      let firmware = domain.installErrorStore(
        HostedErrorStoreConfiguration(
          rangeBytes: full ? 256 * 1024 : 64, capacityBytes: full ? 64 : 4 << 20))
      XCTAssertEqual(firmware != nil, full)
      let kernel = try XCTUnwrap(HostedKernel(domain: domain, cpus: cpus, bootedAt: 4_000))
      defer { kernel.shutDown() }
      XCTAssertEqual(kernel.errorStore != nil, full)
      XCTAssertTrue(kernel.advance(seconds: 1))
      kernel.set(3, .fail)
      kernel.finishPanic()
      kernel.shutDown()
      let owned = try XCTUnwrap(kernel.outcomes.first { $0.outcome.role == .owner })
      XCTAssertEqual(owned.outcome.record, .ramOnly)
      XCTAssertEqual(firmware?.executedOperationCount ?? 0, full ? 1 : 0)
      XCTAssertEqual(firmware?.recordCount ?? 0, 0)
      try checkLeftRecord(domain, of: kernel, owner: 3, cause: owned.outcome.cause)
    }
  }
}
