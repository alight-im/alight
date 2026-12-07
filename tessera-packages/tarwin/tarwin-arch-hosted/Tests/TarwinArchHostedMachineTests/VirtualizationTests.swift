import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Zeroed whole host pages for a guest.
final class GuestPages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes = hostPageBytes()
  let count: Int
  init(_ count: Int) {
    self.count = count
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func word(_ index: Int, at offset: Int = 0) -> UInt64 {
    page(index).loadUnaligned(fromByteOffset: offset, as: UInt64.self)
  }
}

final class VirtualizationTests: XCTestCase {
  private let codeAddress: UInt64 = 0x10_0000
  private let dataAddress: UInt64 = 0x80_0000
  private let deviceAddress: UInt64 = 0x900_0000
  private let size = UInt64(HostedGuestInstruction.byteCount)

  /// A guest with one page of code (page 0 of `memory`) and `dataPages`
  /// pages of data after it.
  private struct Guest {
    let machine: HostedMachine
    let unit: HostedVirtualizationUnit
    let space: HostedGuestSpace
    let cpu: HostedGuestCPU
    let memory: GuestPages
  }

  private func makeGuest(
    _ program: [HostedGuestInstruction], dataPages: Int = 2, cpus: Int = 1, lines: Int = 0,
    counter: HostedCounterKind = .host, broadcast: Bool = true, portIO: Bool = false
  ) throws -> Guest {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines, counter: counter))
    let unit = try XCTUnwrap(
      HostedVirtualizationUnit(machine: machine, broadcast: broadcast, portIO: portIO))
    let memory = GuestPages(1 + dataPages)
    HostedGuestInstruction.assemble(program, into: memory.page(0))
    let space = unit.makeSpace()
    XCTAssertTrue(space.map(codeAddress, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(
      space.map(dataAddress, host: memory.page(1), pageCount: dataPages, access: [.read, .write]))
    let cpu = HostedGuestCPU()
    XCTAssertTrue(cpu.setProgramCounter(codeAddress))
    return Guest(machine: machine, unit: unit, space: space, cpu: cpu, memory: memory)
  }

  func testEveryInstructionDecodesToItself() {
    let all: [HostedGuestInstruction] = [
      .move(register: 30, value: .max), .add(register: 3, value: 7),
      .load(register: 1, base: 2, offset: 24, width: 4),
      .store(register: 5, base: 6, offset: 8, width: 8), .branch(to: 0x4000),
      .branchIfNotZero(register: 9, to: 0x20), .hypercall(0xFFFF),
      .readSystemRegister(id: 0xDEAD_BEEF, register: 4),
      .writeSystemRegister(id: 12, register: 0), .waitForInterrupt, .readCounter(register: 2),
      .maskInterrupts, .unmaskInterrupts, .setInterruptVector(0x8000),
      .acknowledgeInterrupt(register: 1), .endInterrupt(register: 1), .returnFromInterrupt,
      .breakpoint, .shutdown, .reset, .sampleBuffers(register: 6), .samplePredictor(register: 7),
      .attest(challenge: 1, report: 2), .enterGuest,
      .readPort(port: 0x3F8, register: 8, width: 1),
      .writePort(port: 0xCF9, register: 9, width: 4),
    ]
    for instruction in all {
      let (first, second) = instruction.encoded
      XCTAssertEqual(HostedGuestInstruction(first, second), instruction)
    }
    XCTAssertNil(HostedGuestInstruction(0, 0))
    XCTAssertNil(HostedGuestInstruction(3 | 3 << 24, 0), "a width no load has")
    XCTAssertNil(HostedGuestInstruction(1 | 31 << 8, 0), "a register no guest has")
    XCTAssertNil(HostedGuestInstruction(25, UInt64(8) << 16), "a width no port access has")
    XCTAssertNil(HostedGuestInstruction(26, UInt64(1) << 24), "port metadata beyond its fields")
  }

  func testGuestRunsThroughStageTwoUntilItCallsTheHypervisor() throws {
    let guest = try makeGuest([
      .move(register: 1, value: dataAddress),
      .move(register: 2, value: 5),
      .move(register: 3, value: 0),
      // loop:
      .add(register: 3, value: 10),
      .add(register: 2, value: UInt64.max),  // -1
      .branchIfNotZero(register: 2, to: codeAddress + 3 * size),
      .store(register: 3, base: 1, offset: 8, width: 8),
      .load(register: 4, base: 1, offset: 8, width: 2),
      .hypercall(7),
      .shutdown,
    ])
    XCTAssertNil(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), "no CPU")
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(7))
      XCTAssertEqual(guest.memory.word(1, at: 8), 50)
      XCTAssertEqual(guest.cpu.register(4), 50)
      XCTAssertEqual(guest.cpu.programCounter, codeAddress + 9 * size, "left behind the call")
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .shutdown)
      XCTAssertEqual(guest.cpu.programCounter, codeAddress + 9 * size)
    }
  }

  func testEntryNeedsMaskedInterruptsAndAKnownIdentifier() throws {
    let guest = try makeGuest([.hypercall(1)])
    guest.machine.run(cpu: 0) {
      guest.machine.restoreInterrupts(0)
      XCTAssertNil(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1))
      _ = guest.machine.maskInterrupts()
      let small = HostedVirtualizationUnit(machine: guest.machine, identifierBits: 1)!
      XCTAssertNil(small.enter(guest.cpu, space: guest.space, identifier: 2))
      XCTAssertEqual(guest.cpu.instructionCount, 0)
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(1))
    }
  }

  func testUnmappedAccessIsReportedAndTheKernelCompletesIt() throws {
    let guest = try makeGuest([
      .move(register: 1, value: deviceAddress),
      .load(register: 2, base: 1, offset: 4, width: 4),
      .move(register: 3, value: 0x1_2345_6789),
      .store(register: 3, base: 1, offset: 16, width: 2),
      .store(register: 2, base: 0, offset: dataAddress, width: 8),
      .shutdown,
    ])
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: deviceAddress + 4, access: .read, isPermission: false, width: 4, register: 2,
            value: 0)))
      XCTAssertEqual(guest.cpu.programCounter, codeAddress + size, "left at the load")
      // The device model answers; the kernel completes the instruction.
      XCTAssertTrue(guest.cpu.setRegister(2, 0xABCD))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: deviceAddress + 16, access: .write, isPermission: false, width: 2,
            register: 3, value: 0x6789)))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .shutdown)
      XCTAssertEqual(guest.memory.word(1), 0xABCD)
    }
  }

  func testPortIOLeavesTheGuestWithDirectionWidthAndData() throws {
    let guest = try makeGuest(
      [
        .move(register: 1, value: 0x1234_5678_9ABC_DEF0),
        .writePort(port: 0x3F8, register: 1, width: 2),
        .readPort(port: 0x3F9, register: 2, width: 4),
        .shutdown,
      ], portIO: true)
    XCTAssertTrue(guest.unit.hasPortIO)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .portIO(
          HostedPortIOAccess(
            port: 0x3F8, isWrite: true, width: 2, register: 1, value: 0xDEF0)))
      XCTAssertEqual(guest.cpu.programCounter, codeAddress + size, "left at the port write")
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .portIO(
          HostedPortIOAccess(port: 0x3F9, isWrite: false, width: 4, register: 2, value: 0)))
      XCTAssertTrue(guest.cpu.setRegister(2, 0xA5A5_5A5A))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .shutdown)
    }
  }

  func testPortIOIsNoInstructionWhereTheArchitectureHasNone() throws {
    let guest = try makeGuest([.writePort(port: 0x80, register: 1, width: 1)])
    XCTAssertFalse(guest.unit.hasPortIO)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .exception(.undefinedInstruction))
      XCTAssertEqual(guest.cpu.instructionCount, 0)
    }
  }

  func testAccessBeyondWhatAMappingAllowsFaultsAndWritesNothing() throws {
    let page = UInt64(hostPageBytes())
    let guest = try makeGuest([
      .move(register: 1, value: dataAddress + page - 4),
      .move(register: 2, value: UInt64.max),
      // Crosses from a writable page into a read-only one.
      .store(register: 2, base: 1, offset: 0, width: 8),
      .branch(to: dataAddress),
    ])
    XCTAssertTrue(guest.space.protect(dataAddress + page, pageCount: 1, access: .read))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: dataAddress + page, access: .write, isPermission: true, width: 8, register: 2,
            value: .max)))
      XCTAssertEqual(guest.memory.word(1, at: Int(page) - 8), 0, "nothing of a faulting store lands")
      XCTAssertEqual(guest.space.dirtyPageCount, 1, "the first page was walked for the store")
      XCTAssertTrue(guest.cpu.skipInstruction())
      // Data is not executable.
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: dataAddress, access: .execute, isPermission: true, width: 0, register: 0,
            value: 0)))
      // Beyond the guest's physical addresses.
      XCTAssertTrue(guest.cpu.setProgramCounter(UInt64(1) << 45))
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: UInt64(1) << 45, access: .execute, isPermission: false, width: 0, register: 0,
            value: 0)))
    }
  }

  func testBytesThatAreNoInstructionAreAGuestException() throws {
    let guest = try makeGuest([.branch(to: codeAddress + 8)])
    guest.memory.page(0).storeBytes(of: UInt64(0xFF), toByteOffset: 32, as: UInt64.self)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .exception(.misalignedProgramCounter))
      XCTAssertTrue(guest.cpu.setProgramCounter(codeAddress + 32))
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .exception(.undefinedInstruction))
    }
  }

  func testTrappedInstructionsLeaveTheGuestWithWhatTheyAskedFor() throws {
    let guest = try makeGuest([
      .writeSystemRegister(id: 77, register: 5),
      .readSystemRegister(id: 78, register: 6),
      .breakpoint,
      .reset,
    ])
    guest.machine.run(cpu: 0) {
      func enter() -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1)
      }
      XCTAssertEqual(enter(), .systemRegister(id: 77, isWrite: true, register: 5))
      XCTAssertEqual(enter(), .systemRegister(id: 77, isWrite: true, register: 5), "retried")
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(enter(), .systemRegister(id: 78, isWrite: false, register: 6))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(enter(), .breakpoint)
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(enter(), .reset)
    }
  }

  func testAPendingPhysicalInterruptEndsTheGuestEvenWhileMasked() throws {
    let guest = try makeGuest([.branch(to: codeAddress)], lines: 1, counter: .manual(start: 100))
    let delivered = Flag()
    guest.machine.setInterruptHandler { _ in delivered.add() }
    guest.machine.enableLine(0, target: 0)
    guest.machine.run(cpu: 0) {
      func enter(_ budget: UInt64) -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1, instructionBudget: budget)
      }
      XCTAssertEqual(enter(50), .budget)
      XCTAssertEqual(guest.cpu.instructionCount, 50)
      guest.machine.raiseLine(0)
      XCTAssertEqual(enter(50), .hostInterrupt)
      XCTAssertEqual(enter(50), .hostInterrupt, "still pending: the kernel has not taken it")
      XCTAssertEqual(guest.cpu.instructionCount, 50, "nothing ran")
      XCTAssertEqual(delivered.total, 0, "the guest's exit delivers nothing by itself")
      guest.machine.restoreInterrupts(0)
      _ = guest.machine.maskInterrupts()
      XCTAssertEqual(delivered.total, 1)
      XCTAssertEqual(enter(50), .budget)
      // The CPU's deadline comparator ends the guest as well.
      XCTAssertTrue(guest.machine.armDeadline(200))
      XCTAssertEqual(enter(50), .budget)
      XCTAssertTrue(guest.machine.advanceCounter(by: 100))
      XCTAssertEqual(enter(50), .hostInterrupt)
    }
  }

  func testAGuestCPUBelongsToTheHardwareUntilItIsKickedOut() throws {
    let guest = try makeGuest([.add(register: 1, value: 1), .branch(to: codeAddress)], cpus: 2)
    guest.machine.setInterruptHandler { _ in }
    let exit = Flag()
    let thread = try XCTUnwrap(
      guest.machine.start(cpu: 1) {
        if guest.unit.enter(guest.cpu, space: guest.space, identifier: 1) == .hostInterrupt {
          exit.set()
        }
        guest.machine.restoreInterrupts(0)
      })
    guest.machine.run(cpu: 0) {
      while !guest.cpu.isInGuest, !exit.isSet { hostedSpinPause() }
      XCTAssertNil(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), "one CPU at a time")
      XCTAssertNil(guest.cpu.register(1))
      XCTAssertFalse(guest.cpu.setRegister(1, 0))
      XCTAssertFalse(guest.cpu.setListRegister(0, .pending(40)))
      XCTAssertNil(guest.cpu.programCounter)
      XCTAssertTrue(guest.machine.sendReschedule(to: 1))
    }
    thread.join()
    XCTAssertTrue(exit.isSet)
    XCTAssertFalse(guest.cpu.isInGuest)
    XCTAssertGreaterThan(try XCTUnwrap(guest.cpu.register(1)), 0)
  }

  func testARequestedExitIsLatchedForTheNextRunAndConsumedOnce() throws {
    let guest = try makeGuest([.hypercall(3)])
    guest.cpu.requestExit()
    guest.cpu.requestExit()
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .canceled)
      XCTAssertEqual(guest.cpu.instructionCount, 0, "nothing ran")
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(3))
    }
  }

  func testRequestExitEndsARunWithoutAHostInterrupt() throws {
    let guest = try makeGuest([.add(register: 1, value: 1), .branch(to: codeAddress)], cpus: 2)
    let interrupted = Flag()
    let canceled = Flag()
    guest.machine.setInterruptHandler { _ in interrupted.set() }
    let thread = try XCTUnwrap(
      guest.machine.start(cpu: 1) {
        if guest.unit.enter(guest.cpu, space: guest.space, identifier: 1) == .canceled {
          canceled.set()
        }
        guest.machine.restoreInterrupts(0)
      })
    guest.machine.run(cpu: 0) {
      while !guest.cpu.isInGuest, !canceled.isSet { hostedSpinPause() }
      guest.cpu.requestExit()
    }
    thread.join()
    XCTAssertTrue(canceled.isSet)
    XCTAssertFalse(interrupted.isSet, "the request itself is no physical interrupt")
    XCTAssertFalse(guest.cpu.isInGuest)
  }

  func testTheGuestTakesListRegisterInterruptsOnlyWhileUnmasked() throws {
    let handler = codeAddress + 8 * size
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .move(register: 1, value: 1),  // runs masked
      .hypercall(1),
      .unmaskInterrupts,
      .move(register: 1, value: 2),  // interrupted before this runs
      .hypercall(2),
      .shutdown, .shutdown,
      // handler:
      .acknowledgeInterrupt(register: 10),
      .acknowledgeInterrupt(register: 11),
      .endInterrupt(register: 10),
      .returnFromInterrupt,
    ])
    guest.machine.run(cpu: 0) {
      func enter() -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1)
      }
      XCTAssertTrue(guest.cpu.setListRegister(2, .pending(40)))
      XCTAssertFalse(guest.cpu.setListRegister(HostedGuestCPU.listRegisterCount, .pending(1)))
      XCTAssertEqual(enter(), .hypercall(1))
      XCTAssertEqual(guest.cpu.listRegister(2), .pending(40), "a masked guest takes nothing")
      XCTAssertEqual(guest.cpu.register(10), 0)
      XCTAssertEqual(enter(), .hypercall(2))
      XCTAssertEqual(guest.cpu.register(10), 40)
      XCTAssertEqual(guest.cpu.register(11), HostedGuestCPU.spuriousInterrupt)
      XCTAssertEqual(guest.cpu.listRegister(2), .empty)
      XCTAssertEqual(guest.cpu.register(1), 2, "resumed where it was interrupted")
      XCTAssertEqual(guest.cpu.interruptsMasked, false, "the return unmasked again")
    }
  }

  func testWaitingEndsTheGuestUntilAnInterruptIsPendingForIt() throws {
    let handler = codeAddress + 4 * size
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .waitForInterrupt,
      .unmaskInterrupts,
      .hypercall(3),
      // handler:
      .acknowledgeInterrupt(register: 10),
      .endInterrupt(register: 10),
      .returnFromInterrupt,
    ])
    guest.machine.run(cpu: 0) {
      func enter() -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1)
      }
      XCTAssertEqual(enter(), .waitForInterrupt)
      XCTAssertEqual(enter(), .waitForInterrupt, "still nothing for it")
      XCTAssertTrue(guest.cpu.setMaintenanceExit(true))
      XCTAssertTrue(guest.cpu.setListRegister(0, .pending(33)))
      // A masked pending interrupt ends the wait; unmasking takes it, and
      // ending the last one asks the kernel for more.
      XCTAssertEqual(enter(), .maintenance)
      XCTAssertEqual(guest.cpu.register(10), 33)
      XCTAssertEqual(guest.cpu.listRegister(0), .empty)
      XCTAssertEqual(enter(), .hypercall(3))
    }
  }

  func testTheGuestCounterReadsBelowTheMachineByItsOffset() throws {
    let guest = try makeGuest(
      [.readCounter(register: 1), .hypercall(0)], counter: .manual(start: 5_000))
    XCTAssertTrue(guest.cpu.setCounterOffset(4_000))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(1), 1_000)
    }
  }

  func testTheGuestCounterScalesBeforeItsOffsetAndWrapsWithTheCounter() throws {
    let guest = try makeGuest(
      [.readCounter(register: 1), .hypercall(0)], counter: .manual(start: 5_000))
    XCTAssertEqual(guest.cpu.counterScaling, HostedVirtualizationUnit.guestCounterScaleOne)
    XCTAssertTrue(guest.unit.setCounterScaling(guest.cpu, multiplier: 0x1_8000_0000))
    XCTAssertEqual(guest.cpu.counterScaling, 0x1_8000_0000)
    XCTAssertTrue(guest.cpu.setCounterOffset(500))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(1), 7_000, "5,000 at 1.5, less 500")
    }

    // Fractions are truncated at the fixed point, and the scaled value is
    // the counter's own modulo-2^64 value rather than a wider one.
    XCTAssertEqual(
      HostedVirtualizationUnit.scaledGuestCounter(5, multiplier: 0x8000_0000), 2)
    XCTAssertEqual(
      HostedVirtualizationUnit.scaledGuestCounter(
        .max - 1, multiplier: 2 * HostedVirtualizationUnit.guestCounterScaleOne),
      .max - 3)
  }

  func testCounterScalingIsAFeatureAndAZeroRatioIsNoCounter() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unscaled = try XCTUnwrap(
      HostedVirtualizationUnit(machine: machine, counterScaling: false))
    let scaled = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    let cpu = HostedGuestCPU()
    XCTAssertFalse(unscaled.hasCounterScaling)
    XCTAssertFalse(unscaled.setCounterScaling(cpu, multiplier: HostedVirtualizationUnit.guestCounterScaleOne))
    XCTAssertTrue(scaled.hasCounterScaling)
    XCTAssertFalse(scaled.setCounterScaling(cpu, multiplier: 0))
    XCTAssertEqual(cpu.counterScaling, HostedVirtualizationUnit.guestCounterScaleOne)
  }

  func testAnUnmappedPageStaysReachableUntilItsTranslationIsInvalidated() throws {
    let guest = try makeGuest([
      .load(register: 2, base: 0, offset: dataAddress, width: 8),
      .hypercall(0),
      .branch(to: codeAddress),
    ])
    guest.memory.page(1).storeBytes(of: UInt64(111), as: UInt64.self)
    guest.memory.page(2).storeBytes(of: UInt64(222), as: UInt64.self)
    guest.machine.run(cpu: 0) {
      func enter(_ identifier: UInt16 = 1) -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: identifier)
      }
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(2), 111)
      XCTAssertEqual(guest.space.unmap(dataAddress, pageCount: 1), 1)
      XCTAssertTrue(
        guest.space.map(dataAddress, host: guest.memory.page(2), pageCount: 1, access: .read))
      XCTAssertEqual(guest.unit.staleTranslationCount, 1)
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(2), 111, "the cached translation still reaches the old page")
      // Another identifier shares nothing with it.
      XCTAssertEqual(enter(2), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(2), 222)
      XCTAssertFalse(guest.unit.invalidateLocal(identifier: 1, address: dataAddress + 1, pageCount: 1))
      XCTAssertTrue(guest.unit.invalidateLocal(identifier: 1, address: dataAddress, pageCount: 1))
      XCTAssertEqual(guest.unit.staleTranslationCount, 0)
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(guest.cpu.register(2), 222)
    }
    XCTAssertFalse(guest.unit.invalidateLocal(identifier: 1), "no CPU")
  }

  func testBroadcastInvalidationReachesEveryCPUWhereTheUnitHasIt() throws {
    for broadcast in [true, false] {
      let guest = try makeGuest(
        [.load(register: 2, base: 0, offset: dataAddress, width: 8), .hypercall(0)], cpus: 2,
        broadcast: broadcast)
      guest.machine.setInterruptHandler { _ in }
      // CPU 1 runs the guest once, caching the data page, and goes offline.
      guest.machine.run(cpu: 1) {
        XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(0))
      }
      XCTAssertEqual(guest.space.unmap(dataAddress, pageCount: 1), 1)
      XCTAssertEqual(guest.unit.staleTranslationCount(cpu: 1), 1)
      XCTAssertEqual(
        guest.unit.invalidateBroadcast(identifier: 1, address: dataAddress, pageCount: 1), broadcast)
      XCTAssertEqual(guest.unit.staleTranslationCount(cpu: 1), broadcast ? 0 : 1)
      XCTAssertEqual(guest.unit.invalidateBroadcast(identifier: 1), broadcast)
      // Without broadcast the kernel runs the local one on the CPU itself.
      guest.machine.run(cpu: 1) {
        XCTAssertTrue(guest.unit.invalidateLocal(identifier: 1))
        XCTAssertTrue(guest.cpu.setProgramCounter(codeAddress))
        guard case .stageTwoFault(let fault) = guest.unit.enter(
          guest.cpu, space: guest.space, identifier: 1)
        else { return XCTFail("the page is gone") }
        XCTAssertEqual(fault.address, dataAddress)
        XCTAssertFalse(fault.isPermission)
      }
      XCTAssertEqual(guest.unit.staleTranslationCount, 0)
    }
  }

  func testStoresAreLoggedDirtyAndAClearedLogNeedsAnInvalidation() throws {
    let page = UInt64(hostPageBytes())
    let guest = try makeGuest(
      [
        .store(register: 1, base: 0, offset: dataAddress + 2 * page, width: 1),
        .load(register: 2, base: 0, offset: dataAddress + page, width: 1),
        .hypercall(0),
        .branch(to: codeAddress),
      ], dataPages: 70)
    var bitmap = [UInt64](repeating: .max, count: 2)
    func collect(clear: Bool) -> Int? {
      bitmap.withUnsafeMutableBufferPointer {
        guest.space.collectDirty(dataAddress, pageCount: 70, clear: clear, into: $0)
      }
    }
    guest.machine.run(cpu: 0) {
      func enter() -> HostedGuestExit? {
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1)
      }
      XCTAssertEqual(collect(clear: false), 0)
      XCTAssertEqual(bitmap, [0, 0])
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(collect(clear: false), 1, "the page stored to, not the page read")
      XCTAssertEqual(bitmap, [4, 0])
      XCTAssertEqual(collect(clear: true), 1)
      XCTAssertEqual(guest.space.dirtyPageCount, 0)
      // The CPU still holds the translation it stored through.
      XCTAssertEqual(guest.unit.staleTranslationCount, 1)
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(collect(clear: false), 0, "a store through the cached translation is not seen")
      XCTAssertTrue(guest.unit.invalidateLocal(identifier: 1, address: dataAddress, pageCount: 70))
      XCTAssertEqual(guest.unit.staleTranslationCount, 0)
      XCTAssertEqual(enter(), .hypercall(0))
      XCTAssertEqual(collect(clear: true), 1)
      XCTAssertEqual(bitmap, [4, 0])
    }
    // Write protection is the other way to log: the store faults.
    XCTAssertTrue(guest.space.protect(dataAddress, pageCount: 70, access: .read))
    guest.machine.run(cpu: 0) {
      XCTAssertTrue(guest.unit.invalidateLocal(identifier: 1))
      guard case .stageTwoFault(let fault) = guest.unit.enter(
        guest.cpu, space: guest.space, identifier: 1)
      else { return XCTFail("a read-only page takes no store") }
      XCTAssertEqual(fault.address, dataAddress + 2 * page)
      XCTAssertTrue(fault.isPermission)
    }
    XCTAssertEqual(guest.space.dirtyPageCount, 0)
    var short = [UInt64](repeating: 0, count: 1)
    XCTAssertNil(
      short.withUnsafeMutableBufferPointer {
        guest.space.collectDirty(dataAddress, pageCount: 70, clear: false, into: $0)
      })
    // A dirty page's mark goes with its mapping.
    XCTAssertTrue(guest.space.protect(dataAddress, pageCount: 70, access: [.read, .write]))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(0))
    }
    XCTAssertEqual(guest.space.dirtyPageCount, 1)
    XCTAssertEqual(guest.space.unmap(dataAddress, pageCount: 70), 70)
    XCTAssertEqual(guest.space.dirtyPageCount, 0)
  }

  func testUncachedTranslationReflectsEditsAndMarksOnlyWritableWalksDirty() throws {
    let guest = try makeGuest([.shutdown])
    let offset: UInt64 = 8
    let hostBase = UInt64(UInt(bitPattern: guest.memory.page(1)))

    guard case .translated(let host, let access) = guest.space.translation(
      at: dataAddress + offset, for: .read)
    else { return XCTFail("a mapped byte did not translate") }
    XCTAssertEqual(host, hostBase + offset)
    XCTAssertEqual(access, [.read, .write])
    XCTAssertEqual(guest.space.dirtyPageCount, 0, "a read walk is not a write")

    guard case .translated = guest.space.translation(at: dataAddress + offset, for: .write)
    else { return XCTFail("a writable byte did not translate") }
    XCTAssertEqual(guest.space.dirtyPageCount, 1, "a write lookup is hardware dirty evidence")
    XCTAssertEqual(
      guest.space.translation(at: dataAddress + offset, for: .execute), .permission)
    XCTAssertEqual(guest.space.translation(at: deviceAddress, for: .read), .missing)

    XCTAssertTrue(guest.space.protect(dataAddress, pageCount: 2, access: .read))
    XCTAssertEqual(
      guest.space.translation(at: dataAddress + offset, for: .write), .permission)
    guard case .translated(_, let readOnly) = guest.space.translation(
      at: dataAddress + offset, for: .read)
    else { return XCTFail("a readable byte did not translate after protection") }
    XCTAssertEqual(readOnly, .read)
    XCTAssertEqual(guest.space.dirtyPageCount, 1, "a refused write walk writes no dirty evidence")
  }

  func testMappingsOutsideTheGuestOrOverOneAnotherAreRefused() throws {
    let guest = try makeGuest([.shutdown])
    let limit = UInt64(1) << UInt64(guest.unit.guestAddressBits)
    XCTAssertEqual(guest.space.addressLimit, limit)
    let page = guest.memory.page(1)
    XCTAssertFalse(guest.space.map(limit, host: page, pageCount: 1, access: .read))
    XCTAssertFalse(guest.space.map(limit - UInt64(hostPageBytes()), host: page, pageCount: 2, access: .read))
    XCTAssertFalse(guest.space.map(0x1001, host: page, pageCount: 1, access: .read))
    XCTAssertFalse(guest.space.map(0x4000_0000, host: page + 8, pageCount: 1, access: .read))
    XCTAssertFalse(guest.space.map(0x4000_0000, host: page, pageCount: 1, access: []))
    XCTAssertFalse(guest.space.map(codeAddress, host: page, pageCount: 1, access: .read), "mapped")
    XCTAssertFalse(guest.space.protect(0x4000_0000, pageCount: 1, access: .read), "not mapped")
    XCTAssertEqual(guest.space.unmap(0x4000_0000, pageCount: 4), 0)
    XCTAssertEqual(guest.space.mappedPageCount, 3)
    XCTAssertNil(HostedVirtualizationUnit(machine: guest.machine, cacheEntries: 100))
    XCTAssertNil(HostedVirtualizationUnit(machine: guest.machine, guestAddressBits: 8))
  }
}
