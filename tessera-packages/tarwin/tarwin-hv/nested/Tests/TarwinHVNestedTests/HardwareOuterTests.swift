import TarwinArchHostedMachine
import XCTest

@testable import TarwinHVNested

final class HardwareOuterTests: XCTestCase {
  private struct ScriptedOuterCPU: NestedOuterHardwareCPU {
    var nestedEntries: Int
    var finalExit: TVISAExit
    var outerInstructionsPerEntry: UInt64 = 0
    var completedNestedEntries = 0

    mutating func enter(instructionBudget: UInt64) -> NestedOuterHardwareRun {
      if nestedEntries != 0 {
        nestedEntries -= 1
        return NestedOuterHardwareRun(exit: .nestedEntry, outerInstructionsExecuted: 0)
      }
      return NestedOuterHardwareRun(
        exit: finalExit, outerInstructionsExecuted: outerInstructionsPerEntry)
    }

    mutating func completeNestedEntry() {
      completedNestedEntries += 1
    }
  }

  private func writeControl(
    _ memory: FlatMemory,
    page: UInt64 = 0x1000,
    interceptMask: UInt64 = 0,
    pc: UInt64 = 0x4000
  ) {
    _ = memory.store64(page, controlWord(architecture: .x64VMX))
    _ = memory.store64(page + 8, interceptMask)
    _ = memory.store64(page + 16, pc)
    _ = memory.store64(page + 56, 1 << 32)
  }

  func testHardwareOuterEntryReflectedExitReentersBehindNestedEntry() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory, interceptMask: UInt64(1) << NestedExitCause.hypercall)
    var cpu = ScriptedOuterCPU(nestedEntries: 1, finalExit: .hypercall(9))
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)

    let result = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(cpu.completedNestedEntries, 1)
    XCTAssertEqual(
      memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8),
      NestedExitCause.hypercall)
    XCTAssertEqual(
      memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 1)
  }

  func testHardwareOuterInterceptedInnerExitDoesNotCompleteNestedEntry() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory, interceptMask: UInt64(1) << NestedExitCause.hypercall)
    var cpu = ScriptedOuterCPU(nestedEntries: 1, finalExit: .shutdown)
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000,
      outerInterceptMask: UInt64(1) << NestedExitCause.hypercall)

    let result = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(3)))
    XCTAssertEqual(cpu.completedNestedEntries, 0)
  }

  func testHardwareOuterNestedEntryAndInnerInstructionsShareTheExactBudget() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory, interceptMask: UInt64(1) << NestedExitCause.hypercall)
    var cpu = ScriptedOuterCPU(nestedEntries: 1, finalExit: .shutdown)
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)

    // Two quanta are exactly the enterGuest reservation and the inner
    // hypercall. The reflected exit completes enterGuest even though no
    // quantum remains for another outer entry.
    let result = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 2)

    XCTAssertEqual(result, .exit(.budget))
    XCTAssertEqual(cpu.completedNestedEntries, 1)
  }

  func testHardwareOuterControlReadFaultIsOrdinaryMemoryFault() {
    var (memory, stage2) = makeIdentityMachine()
    stage2.unmap(intermediate: 0x1000, length: 0x1000)
    var cpu = ScriptedOuterCPU(nestedEntries: 1, finalExit: .shutdown)
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)

    let result = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .exit(.memoryFault(let fault)) = result else {
      XCTFail("expected memory fault, got \(result)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .read)
    XCTAssertEqual(fault.width, 0)
    XCTAssertEqual(fault.register, 0)
    XCTAssertFalse(fault.isPermission)
    XCTAssertEqual(cpu.completedNestedEntries, 0)
  }

  func testHardwareOuterCancellationWinsWhenPublishingAnOuterExit() {
    var (memory, stage2) = makeIdentityMachine()
    var cpu = ScriptedOuterCPU(nestedEntries: 0, finalExit: .shutdown)
    var hardware = TestHardware()
    hardware.cancel = true
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)

    let result = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel)
  }

  func testHardwareOuterPassesMalformedControlAndWritebackFailuresThrough() {
    var (memory, stage2) = makeIdentityMachine()
    writeControl(memory)
    _ = memory.store64(0x1000 + NestedRegisterLayout.firstListRegister * 8, 44)
    var cpu = ScriptedOuterCPU(nestedEntries: 1, finalExit: .shutdown)
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)

    let malformed = coordinator.run(
      cpu: &cpu, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .controlFailure(.control(let error)) = malformed else {
      XCTFail("expected malformed control, got \(malformed)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.firstListRegister)

    var (writeMemory, writeStage2) = makeIdentityMachine()
    writeMemory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      writeMemory, interceptMask: UInt64(1) << NestedExitCause.hypercall)
    writeMemory.failingStores.insert(0x1000)
    var writeCPU = ScriptedOuterCPU(nestedEntries: 1, finalExit: .shutdown)
    let writeback = coordinator.run(
      cpu: &writeCPU, stage2: writeStage2, memory: writeMemory, hardware: &hardware)
    guard case .writebackFailure(_, let exit) = writeback else {
      XCTFail("expected writeback failure, got \(writeback)")
      return
    }
    XCTAssertEqual(exit, .hypercall(3))
  }
}

// MARK: Hosted-machine composition evidence

private struct RawHostMemory: NestedPhysicalMemory, NestedByteMemory {
  let baseAddress: UInt64
  let byteCount: Int

  private func pointer(_ hostAddress: UInt64, width: Int) -> UnsafeMutableRawPointer? {
    guard width >= 0, hostAddress >= baseAddress,
      UInt64(width) <= UInt64(byteCount),
      hostAddress - baseAddress <= UInt64(byteCount) - UInt64(width),
      let scalar = UInt(exactly: hostAddress)
    else { return nil }
    return UnsafeMutableRawPointer(bitPattern: scalar)
  }

  func load64(_ hostAddress: UInt64) -> UInt64? {
    guard hostAddress & 7 == 0, let pointer = pointer(hostAddress, width: 8) else { return nil }
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
    }
    return value
  }

  func store64(_ hostAddress: UInt64, _ value: UInt64) -> Bool {
    guard hostAddress & 7 == 0, let pointer = pointer(hostAddress, width: 8) else { return false }
    for index in 0..<8 {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
    return true
  }

  func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64? {
    guard width > 0, width <= 8, let pointer = pointer(hostAddress, width: width) else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
    }
    return value
  }

  func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool {
    guard width > 0, width <= 8, let pointer = pointer(hostAddress, width: width) else { return false }
    for index in 0..<width {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
    return true
  }
}

private struct HostedOuterCPUAdapter: NestedOuterHardwareCPU {
  let machine: HostedMachine
  let unit: HostedVirtualizationUnit
  let space: HostedGuestSpace
  let cpu: HostedGuestCPU

  private func convert(_ exit: HostedGuestExit) -> TVISAExit {
    switch exit {
    case .stageTwoFault(let fault):
      let operation: NestedMemoryOperation
      if fault.access == .read {
        operation = .read
      } else if fault.access == .write {
        operation = .write
      } else {
        operation = .execute
      }
      return .memoryFault(
        TVISAMemoryFault(
          address: fault.address, operation: operation, isPermission: fault.isPermission,
          width: fault.width, register: fault.register, value: fault.value,
          cause: fault.isPermission
            ? .stage2Permission(fault.address, operation) : .stage2Missing(fault.address)))
    case .hypercall(let immediate): return .hypercall(immediate)
    case .systemRegister(let id, let isWrite, let register):
      return .systemRegister(id: id, isWrite: isWrite, register: register)
    case .portIO(let access):
      return .portIO(
        TVISAPortAccess(
          port: access.port, isWrite: access.isWrite, width: access.width,
          register: access.register, value: access.value))
    case .waitForInterrupt: return .waitForInterrupt
    case .hostInterrupt: return .hostInterrupt
    case .maintenance: return .maintenance
    case .exception(let exception):
      switch exception {
      case .undefinedInstruction: return .exception(.undefinedInstruction)
      case .misalignedProgramCounter: return .exception(.misalignedProgramCounter)
      case .unprotectedAccess: return .exception(.unprotectedAccess)
      }
    case .breakpoint: return .breakpoint
    case .shutdown: return .shutdown
    case .reset: return .reset
    case .budget: return .budget
    case .canceled: return .canceled
    case .nestedEntry: return .nestedEntry
    }
  }

  mutating func enter(instructionBudget: UInt64) -> NestedOuterHardwareRun {
    let before = cpu.instructionCount ?? 0
    let entered = machine.run(cpu: 0) {
      unit.enter(cpu, space: space, identifier: 1, instructionBudget: instructionBudget)
    }
    guard let entered, let exit = entered else {
      preconditionFailure("the hosted machine refused a valid outer entry")
    }
    let after = cpu.instructionCount ?? before
    return NestedOuterHardwareRun(
      exit: convert(exit), outerInstructionsExecuted: after &- before)
  }

  mutating func completeNestedEntry() {
    guard cpu.skipInstruction() else {
      preconditionFailure("nested entry did not leave a completable instruction")
    }
  }
}

final class HostedHardwareOuterTests: XCTestCase {
  private func writeRawInstruction(
    _ memory: UnsafeMutableRawPointer, _ ipa: UInt64, _ instruction: TVISAInstruction
  ) {
    let (low, high) = instruction.encoded
    for index in 0..<8 {
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: low >> UInt64(index * 8)),
        toByteOffset: Int(ipa) + index, as: UInt8.self)
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: high >> UInt64(index * 8)),
        toByteOffset: Int(ipa) + 8 + index, as: UInt8.self)
    }
  }

  private func writeRawWord(_ memory: UnsafeMutableRawPointer, _ ipa: UInt64, _ value: UInt64) {
    for index in 0..<8 {
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: Int(ipa) + index, as: UInt8.self)
    }
  }

  private func readRawWord(_ memory: UnsafeMutableRawPointer, _ ipa: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(memory.load(fromByteOffset: Int(ipa) + index, as: UInt8.self))
        << UInt64(index * 8)
    }
    return value
  }

  private struct HostedScenarioOutcome {
    var result: NestedOuterRunResult
    var outerPC: UInt64
    var exitCause: UInt64
    var innerPC: UInt64
    var innerExecuted: UInt64
    var observedInnerPC: UInt64
  }

  /// Runs one standard hosted composition: the outer guest first reads the
  /// inner PC through the hardware-redirected nested register window, enters
  /// the inner guest, and then hypercalls; the inner guest hypercalls once.
  /// The nested engine and the hardware model share the same bytes and the
  /// same identity stage-two shape, so differences are composition behavior,
  /// not fixture differences.
  private func runStandardHostedScenario(
    outerInterceptMask: UInt64 = 0,
    instructionBudget: UInt64 = .max
  ) throws -> HostedScenarioOutcome {
    let memorySize = 1 << 20
    let memory = UnsafeMutableRawPointer.allocate(byteCount: memorySize, alignment: 16384)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: memorySize)

    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, nested: true, portIO: false))
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(
        0, host: memory, pageCount: memorySize / unit.pageBytes,
        access: [.read, .write, .execute]))

    let registerPage: UInt64 = 0x8000
    let innerPC: UInt64 = 0x1_0000
    let pcSlot = UInt32(NestedRegisterLayout.programCounter) + nestedTVISASystemRegisterBase
    writeRawInstruction(memory, 0, .readSystemRegister(id: pcSlot, register: 7))
    writeRawInstruction(memory, 16, .enterGuest)
    writeRawInstruction(memory, 32, .hypercall(9))
    writeRawInstruction(memory, innerPC, .hypercall(3))
    writeRawWord(
      memory, registerPage + NestedRegisterLayout.formatControl * 8,
      controlWord(architecture: .x64VMX))
    writeRawWord(
      memory, registerPage + NestedRegisterLayout.interceptMask * 8,
      UInt64(1) << NestedExitCause.hypercall)
    writeRawWord(memory, registerPage + NestedRegisterLayout.programCounter * 8, innerPC)
    writeRawWord(memory, registerPage + NestedRegisterLayout.counterScale * 8, 1 << 32)

    let cpu = HostedGuestCPU()
    XCTAssertTrue(cpu.setProgramCounter(0))
    XCTAssertTrue(unit.setNestedVirtualization(cpu, registerPage: registerPage))

    let base = UInt64(UInt(bitPattern: memory))
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0, host: base, length: UInt64(memorySize))
    let rawMemory = RawHostMemory(baseAddress: base, byteCount: memorySize)
    var outer = HostedOuterCPUAdapter(machine: machine, unit: unit, space: space, cpu: cpu)
    var hardware = TestHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .x64VMX, registerPageBase: registerPage,
      registerPageBytes: UInt64(unit.pageBytes), outerInterceptMask: outerInterceptMask)

    let result = coordinator.run(
      cpu: &outer, stage2: stage2, memory: rawMemory, hardware: &hardware,
      instructionBudget: instructionBudget)

    return HostedScenarioOutcome(
      result: result,
      outerPC: try XCTUnwrap(cpu.programCounter),
      exitCause: readRawWord(memory, registerPage + NestedRegisterLayout.exitCause * 8),
      innerPC: readRawWord(memory, registerPage + NestedRegisterLayout.programCounter * 8),
      innerExecuted: readRawWord(memory, registerPage + NestedRegisterLayout.executed * 8),
      observedInnerPC: (try XCTUnwrap(cpu.register(7))))
  }

  /// The hosted hardware runs the outer guest and redirects the nested
  /// register window; the nested engine runs the inner guest over exactly
  /// the same machine memory and outer stage-two shape. This is the hardware
  /// port composition the interpreted coordinator is the oracle for.
  func testHostedOuterHardwareComposesWithTheNestedEngine() throws {
    let outcome = try runStandardHostedScenario()

    XCTAssertEqual(outcome.result, .exit(.hypercall(9)))
    XCTAssertEqual(outcome.outerPC, 48)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.hypercall)
    XCTAssertEqual(outcome.innerPC, 0x1_0010)
    XCTAssertEqual(outcome.innerExecuted, 1)
    // The first outer instruction never reached the VMM: hardware serviced
    // it as a nested-window memory read before the nested entry.
    XCTAssertEqual(outcome.observedInnerPC, 0x1_0000)
  }

  /// An outer-intercepted inner exit leaves `enterGuest` incomplete on real
  /// outer hardware. The composition must publish that inner exit directly,
  /// not complete the instruction and lose the exact resume point.
  func testHostedOuterInterceptedInnerExitDoesNotCompleteNestedEntry() throws {
    let outcome = try runStandardHostedScenario(
      outerInterceptMask: UInt64(1) << NestedExitCause.hypercall)

    XCTAssertEqual(outcome.result, .exit(.hypercall(3)))
    XCTAssertEqual(outcome.outerPC, 16)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.hypercall)
    XCTAssertEqual(outcome.innerExecuted, 1)
  }

  /// The redirected register-window read, the nested-entry quantum and the
  /// one inner instruction are exactly the whole budget. Reflection still
  /// completes the outer instruction so the next entry resumes behind it,
  /// while no further outer instruction runs.
  func testHostedOuterNestedEntryAndInnerInstructionShareTheExactBudget() throws {
    let outcome = try runStandardHostedScenario(instructionBudget: 3)

    XCTAssertEqual(outcome.result, .exit(.budget))
    XCTAssertEqual(outcome.outerPC, 32)
    XCTAssertEqual(outcome.innerExecuted, 1)
  }

  /// When the redirected window read and the enterGuest reservation consume
  /// the whole budget, no quantum exists for the inner guest. Budget is a
  /// run-control exit and must leave the outer instruction incomplete.
  func testHostedOuterBudgetBeforeTheInnerQuantumLeavesNestedEntryIncomplete() throws {
    let outcome = try runStandardHostedScenario(instructionBudget: 2)

    XCTAssertEqual(outcome.result, .exit(.budget))
    XCTAssertEqual(outcome.outerPC, 16)
    XCTAssertEqual(outcome.exitCause, NestedExitCause.budget)
    XCTAssertEqual(outcome.innerExecuted, 0)
  }
}
