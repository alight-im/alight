import XCTest

import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV
import TarwinHVNested

/// Exercises the nested hardware port, not a second copy of the nested
/// contract: the outer stream runs as real hosted guest instructions while
/// the production nested engine runs the inner stream over the same bytes.
final class HostedNestedOuterTests: XCTestCase {
  private let memoryBytes = 1 << 20
  private let registerPage: UInt64 = 0x8000
  private let innerPC: UInt64 = 0x1_0000

  private struct Outcome {
    var result: NestedOuterRunResult
    var outerPC: UInt64
    var exitCause: UInt64
    var innerPC: UInt64
    var innerExecuted: UInt64
    var observedInnerPC: UInt64
    var translationDirty: Bool
  }

  private func writeWord(_ memory: UnsafeMutableRawPointer, _ address: UInt64, _ value: UInt64) {
    for index in 0..<8 {
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: Int(address) + index, as: UInt8.self)
    }
  }

  private func readWord(_ memory: UnsafeMutableRawPointer, _ address: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(memory.load(fromByteOffset: Int(address) + index, as: UInt8.self))
        << UInt64(index * 8)
    }
    return value
  }

  private func controlWord() -> UInt64 {
    NestedRegisterLayout.version
      | (UInt64(NestedArchitecture.x64VMX.rawValue) + 1) << NestedRegisterLayout.architectureShift
      | NestedRegisterLayout.interruptsMasked
  }

  private func runScenario(
    outerInterceptMask: UInt64 = 0,
    instructionBudget: UInt64 = .max
  ) throws -> Outcome {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: memoryBytes, alignment: 16384)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: memoryBytes)

    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, nested: true, portIO: false))
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(
        0, host: memory, pageCount: memoryBytes / unit.pageBytes,
        access: [.read, .write, .execute]))

    let pcSlot = UInt32(NestedRegisterLayout.programCounter) + HostedGuestCPU.nestedRegisterBase
    HostedGuestInstruction.assemble(
      [
        .readSystemRegister(id: pcSlot, register: 7),
        .enterGuest,
        .hypercall(9),
      ],
      into: memory)
    HostedGuestInstruction.assemble([.hypercall(3)], into: memory + Int(innerPC))
    writeWord(memory, registerPage + NestedRegisterLayout.formatControl * 8, controlWord())
    writeWord(
      memory, registerPage + NestedRegisterLayout.interceptMask * 8,
      UInt64(1) << NestedExitCause.hypercall)
    writeWord(memory, registerPage + NestedRegisterLayout.programCounter * 8, innerPC)
    writeWord(memory, registerPage + NestedRegisterLayout.counterScale * 8, 1 << 32)

    let guest = HostedGuestCPU()
    XCTAssertTrue(guest.setProgramCounter(0))
    XCTAssertTrue(unit.setNestedVirtualization(guest, registerPage: registerPage))

    var outer = HostedNestedOuterCPU(
      machineCPU: 0, unit: unit, space: space, cpu: guest, identifier: 1)
    var hardware = HostedNestedHardware(machine: machine, outerCPU: guest)
    let stage2 = HostedNestedStageTwo(space: space)
    let nestedMemory = HostedNestedMemory(memory: memory, byteCount: memoryBytes)
    let coordinator = try XCTUnwrap(
      unit.hostedNestedCoordinator(
        for: .x64, registerPageBase: registerPage, outerInterceptMask: outerInterceptMask))
    XCTAssertEqual(coordinator.architecture, .x64VMX)
    XCTAssertEqual(coordinator.registerPageBytes, UInt64(unit.pageBytes))

    let result = try XCTUnwrap(
      machine.run(cpu: 0) {
        coordinator.run(
          cpu: &outer, stage2: stage2, memory: nestedMemory, hardware: &hardware,
          instructionBudget: instructionBudget, guestIdentity: 0x51)
      })

    let writeTranslation = space.translation(at: registerPage, for: .write)
    return Outcome(
      result: result,
      outerPC: try XCTUnwrap(guest.programCounter),
      exitCause: readWord(memory, registerPage + NestedRegisterLayout.exitCause * 8),
      innerPC: readWord(memory, registerPage + NestedRegisterLayout.programCounter * 8),
      innerExecuted: readWord(memory, registerPage + NestedRegisterLayout.executed * 8),
      observedInnerPC: try XCTUnwrap(guest.register(7)),
      translationDirty: {
        if case .translated = writeTranslation { return space.dirtyPageCount != 0 }
        return false
      }())
  }

  func testHostedNestedHardwareComposesOuterExecutionWithTheProductionEngine() throws {
    let outcome = try runScenario()

    XCTAssertEqual(outcome.result, .exit(.hypercall(9)))
    XCTAssertEqual(outcome.outerPC, 48)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.hypercall)
    XCTAssertEqual(outcome.innerPC, innerPC + UInt64(HostedGuestInstruction.byteCount))
    XCTAssertEqual(outcome.innerExecuted, 1)
    XCTAssertEqual(outcome.observedInnerPC, innerPC)
    XCTAssertTrue(
      outcome.translationDirty,
      "the nested engine's writeback reached the same dirty-logged stage-two table")
  }

  func testOuterInterceptPublishesTheInnerExitWithoutCompletingNestedEntry() throws {
    let outcome = try runScenario(
      outerInterceptMask: UInt64(1) << NestedExitCause.hypercall)

    XCTAssertEqual(outcome.result, .exit(.hypercall(3)))
    XCTAssertEqual(outcome.outerPC, 16)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.hypercall)
    XCTAssertEqual(outcome.innerExecuted, 1)
  }

  func testNestedEntryAndInnerInstructionsShareTheExactBudget() throws {
    let outcome = try runScenario(instructionBudget: 3)

    XCTAssertEqual(outcome.result, .exit(.budget))
    XCTAssertEqual(outcome.outerPC, 32)
    XCTAssertEqual(outcome.innerExecuted, 1)
  }

  func testBudgetBeforeTheInnerQuantumLeavesNestedEntryIncomplete() throws {
    let outcome = try runScenario(instructionBudget: 2)

    XCTAssertEqual(outcome.result, .exit(.budget))
    XCTAssertEqual(outcome.outerPC, 16)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.budget)
    XCTAssertEqual(outcome.innerExecuted, 0)
  }

  func testHostedExitConversionPreservesRealFaultRegisterAndPortEvidence() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, portIO: true))
    let space = unit.makeSpace()
    let pageBytes = unit.pageBytes
    let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
    let missingData: UInt64 = 0x80_0000
    HostedGuestInstruction.assemble(
      [
        .move(register: 1, value: missingData),
        .move(register: 2, value: 0xA5A5),
        .store(register: 2, base: 1, offset: 0, width: 8),
      ], into: memory)
    XCTAssertTrue(space.map(0, host: memory, pageCount: 1, access: [.read, .execute]))
    let guest = HostedGuestCPU()
    XCTAssertTrue(guest.setProgramCounter(0))

    let exit = try XCTUnwrap(
      try XCTUnwrap(machine.run(cpu: 0) { unit.enter(guest, space: space, identifier: 1) }))
    guard case .memoryFault(let fault) = hostedNestedTVISAExit(exit) else {
      XCTFail("a missing stage-two store did not convert to a memory fault")
      return
    }
    XCTAssertEqual(fault.address, missingData)
    XCTAssertEqual(fault.operation, .write)
    XCTAssertFalse(fault.isPermission)
    XCTAssertEqual(fault.width, 8)
    XCTAssertEqual(fault.register, 2)
    XCTAssertEqual(fault.value, 0xA5A5)
    XCTAssertEqual(fault.cause, .stage2Missing(missingData))

    HostedGuestInstruction.assemble(
      [
        .readSystemRegister(id: 42, register: 3),
        .readPort(port: 0x3F8, register: 5, width: 2),
      ], into: memory)
    XCTAssertTrue(guest.setProgramCounter(0))
    let registerExit = try XCTUnwrap(
      try XCTUnwrap(machine.run(cpu: 0) { unit.enter(guest, space: space, identifier: 1) }))
    XCTAssertEqual(
      hostedNestedTVISAExit(registerExit), .systemRegister(id: 42, isWrite: false, register: 3))
    XCTAssertTrue(guest.skipInstruction())
    let portExit = try XCTUnwrap(
      try XCTUnwrap(machine.run(cpu: 0) { unit.enter(guest, space: space, identifier: 1) }))
    guard case .portIO(let port) = hostedNestedTVISAExit(portExit) else {
      XCTFail("a port read did not convert to port I/O")
      return
    }
    XCTAssertEqual(port.port, 0x3F8)
    XCTAssertFalse(port.isWrite)
    XCTAssertEqual(port.width, 2)
    XCTAssertEqual(port.register, 5)
    XCTAssertEqual(port.value, 0)
  }

  func testStageTwoPortKeepsMissingPermissionAndDirtyEvidenceDistinct() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, nested: true))
    let space = unit.makeSpace()
    let page = UnsafeMutableRawPointer.allocate(byteCount: unit.pageBytes, alignment: unit.pageBytes)
    defer { page.deallocate() }
    XCTAssertTrue(space.map(0x4000, host: page, pageCount: 1, access: [.read, .write]))
    let stage2 = HostedNestedStageTwo(space: space)

    guard case .translated(let host, let permissions) = stage2.translate(
      intermediateAddress: 0x4008, operation: .read)
    else {
      XCTFail("a mapped readable byte did not translate")
      return
    }
    XCTAssertEqual(host, UInt64(UInt(bitPattern: page)) + 8)
    XCTAssertEqual(permissions, [.read, .write])
    XCTAssertEqual(space.dirtyPageCount, 0)

    guard case .translated = stage2.translate(intermediateAddress: 0x4008, operation: .write)
    else {
      XCTFail("a mapped writable byte did not translate")
      return
    }
    XCTAssertEqual(space.dirtyPageCount, 1, "the write walk is hardware dirty-mark evidence")

    XCTAssertEqual(
      stage2.translate(intermediateAddress: 0x8000, operation: .read),
      .missing(intermediateAddress: 0x8000))
    XCTAssertTrue(space.protect(0x4000, pageCount: 1, access: .read))
    XCTAssertEqual(
      stage2.translate(intermediateAddress: 0x4008, operation: .write),
      .permission(intermediateAddress: 0x4008, operation: .write))
  }

  func testNestedMemoryMovesExactBytesAndRejectsPartialWindows() throws {
    let allocation = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
    defer { allocation.deallocate() }
    allocation.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
    let memory = HostedNestedMemory(memory: allocation, byteCount: 32)
    let base = UInt64(UInt(bitPattern: allocation))

    XCTAssertTrue(memory.store64(base + 8, 0x0807_0605_0403_0201))
    XCTAssertEqual(memory.load64(base + 8), 0x0807_0605_0403_0201)
    XCTAssertEqual(allocation.load(fromByteOffset: 8, as: UInt8.self), 1)
    XCTAssertEqual(allocation.load(fromByteOffset: 15, as: UInt8.self), 8)
    XCTAssertTrue(memory.storeBytes(base + 3, width: 4, value: 0xA1B2_C3D4))
    XCTAssertEqual(memory.loadBytes(base + 3, width: 4), 0xA1B2_C3D4)
    XCTAssertNil(memory.load64(base + 4), "word accesses are naturally aligned")

    allocation.storeBytes(of: UInt8(0x55), toByteOffset: 25, as: UInt8.self)
    XCTAssertFalse(memory.storeBytes(base + 25, width: 8, value: .max))
    XCTAssertEqual(allocation.load(fromByteOffset: 25, as: UInt8.self), 0x55)
    XCTAssertNil(memory.loadBytes(base + 25, width: 8))
    XCTAssertFalse(memory.store64(base + 32, 1))
    XCTAssertNil(memory.loadBytes(base, width: 0))
    XCTAssertFalse(memory.storeBytes(base, width: 9, value: 0))
  }

  func testNestedHardwareUsesMachineCounterInterruptAndCancellationEdges() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 1, counter: .manual(start: 40)))
    machine.installProcessorModel(
      HostedProcessorModel(
        identifier: 9, isolatesPrivilege: true, hasHistoryClear: false,
        hasPredictionBarrier: true, historyDepth: 8, isolatesGuests: false,
        buffersHoldStaleData: true, hasBufferClear: false))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, directInjection: true))
    let noNestedMachine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let noNestedUnit = try XCTUnwrap(HostedVirtualizationUnit(machine: noNestedMachine, nested: false))
    XCTAssertNil(
      noNestedUnit.hostedNestedCoordinator(for: .x64, registerPageBase: 0),
      "a unit without nested hardware has no nested coordinator")
    let outer = HostedGuestCPU()
    let file = try XCTUnwrap(unit.makeInterruptFile(interruptCount: 64))
    var hardware = HostedNestedHardware(machine: machine, outerCPU: outer, interruptFile: file)

    machine.run(cpu: 0) {
      XCTAssertEqual(hardware.machineCounter(), 40)
      XCTAssertTrue(machine.advanceCounter(by: 17))
      XCTAssertEqual(hardware.machineCounter(), 57)
      XCTAssertFalse(hardware.physicalInterruptPending())
      XCTAssertTrue(machine.armDeadline(60))
      XCTAssertTrue(machine.advanceCounter(by: 3))
      XCTAssertTrue(hardware.physicalInterruptPending())
      hardware.trainPredictor(guest: 1, target: 0x51)
      hardware.leaveDataInBuffers(0xA5, guest: 1)
      XCTAssertEqual(hardware.samplePredictor(guest: 1), 0)
      XCTAssertEqual(hardware.sampleBuffers(guest: 1), 0)
      XCTAssertEqual(hardware.samplePredictor(guest: 2), 0x51)
      XCTAssertEqual(hardware.sampleBuffers(guest: 2), 0xA5)
    }

    XCTAssertTrue(file.post(19))
    XCTAssertTrue(hardware.hasFileInterrupt())
    XCTAssertEqual(hardware.claimFileInterrupt(), 19)
    XCTAssertNil(hardware.claimFileInterrupt())
    XCTAssertEqual(file.directDeliveryCount, 1)

    XCTAssertFalse(hardware.consumeCancelRequest())
    outer.requestExit()
    XCTAssertTrue(hardware.consumeCancelRequest())
    XCTAssertFalse(hardware.consumeCancelRequest(), "the one cancellation latch is consumed once")
  }
}
