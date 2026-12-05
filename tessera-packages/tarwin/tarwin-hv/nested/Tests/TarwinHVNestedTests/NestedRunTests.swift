import XCTest
@testable import TarwinHVNested

final class NestedRunTests: XCTestCase {
  private func writeControl(
    _ memory: FlatMemory,
    page: UInt64 = 0x1000,
    architecture: NestedArchitecture = .x64VMX,
    interceptMask: UInt64 = 0,
    pc: UInt64 = 0x4000,
    translationMode: UInt64 = 0
  ) {
    _ = memory.store64(page, controlWord(architecture: architecture))
    _ = memory.store64(page + 8, interceptMask)
    _ = memory.store64(page + 16, pc)
    _ = memory.store64(page + 56, 1 << 32)
    _ = memory.store64(page + 64, translationMode)
  }

  func testNestedWindowSystemRegisterIsMemoryNotAnExit() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .move(register: 2, value: 0x1122_3344_5566_7788))
    memory.writeInstruction(
      16,
      .writeSystemRegister(
        id: nestedTVISASystemRegisterBase + UInt32(NestedRegisterLayout.programCounter), register: 2))
    memory.writeInstruction(
      32,
      .readSystemRegister(
        id: nestedTVISASystemRegisterBase + UInt32(NestedRegisterLayout.programCounter), register: 3))
    memory.writeInstruction(48, .hypercall(4))

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(4)))
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x1122_3344_5566_7788)
    XCTAssertEqual(state.registers[3], 0x1122_3344_5566_7788)
    XCTAssertEqual(state.pc, 64)
    XCTAssertEqual(state.executed, 4)
  }

  func testNestedWindowOutsidePageTrapsAsSystemRegister() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(
      0,
      .readSystemRegister(id: nestedTVISASystemRegisterBase + 512, register: 1))
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    XCTAssertEqual(
      result,
      .exit(.systemRegister(id: nestedTVISASystemRegisterBase + 512, isWrite: false, register: 1)))
    XCTAssertEqual(state.pc, 0)
  }

  func testReflectedInnerHypercallCompletesEnterGuestAndPublishesExitRecord() {
    var (memory, stage2) = makeIdentityMachine()
    // Outer guest hypervisor: enterGuest, then its own hypercall.
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    // Inner guest: one hypercall.
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32, "the outer hypercall is behind its instruction; enterGuest was skipped")
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 1)
    XCTAssertEqual(state.executed, 2, "enterGuest and the outer hypercall both completed")
  }

  func testReflectedEnterGuestConsumesOuterBudget() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 2)

    XCTAssertEqual(result, .exit(.budget))
    XCTAssertEqual(state.pc, 16, "enterGuest completed but the outer hypercall did not start")
    XCTAssertEqual(state.executed, 1)
  }

  func testOuterInterceptWinsAndEnterGuestIsNotSkipped() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000,
      outerInterceptMask: UInt64(1) << NestedExitCause.hypercall)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(3)))
    XCTAssertEqual(state.pc, 0, "an outer-consumed nested exit does not complete enterGuest")
    XCTAssertEqual(state.executed, 0)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
  }

  func testUninterceptedInnerExitDefaultsToOuter() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .breakpoint)
    writeControl(memory, interceptMask: 0, pc: 0x4000)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    XCTAssertEqual(
      coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware),
      .exit(.breakpoint))
    XCTAssertEqual(state.pc, 0)
  }

  func testRunControlExitIsNeverReflected() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .move(register: 0, value: 1))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.budget,
      pc: 0x4000)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 1)
    XCTAssertEqual(result, .exit(.budget))
    XCTAssertEqual(state.pc, 0)
  }

  func testMalformedControlFailsBeforeInnerExecution() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    writeControl(memory, pc: 0x4000)
    // Malformed list register: state empty with a nonzero interrupt number.
    _ = memory.store64(0x1000 + NestedRegisterLayout.firstListRegister * 8, 44)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected malformed control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.firstListRegister)
    XCTAssertEqual(error.reason, .badListRegister)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 0)
  }

  func testEnterGuestControlReadFaultIsOrdinaryMemoryFault() {
    var (memory, stage2) = makeIdentityMachine()
    stage2.unmap(intermediate: 0x1000, length: 0x1000)
    memory.writeInstruction(0, .enterGuest)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .exit(.memoryFault(let fault)) = result else {
      XCTFail("expected memory fault, got \(result)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .read)
    XCTAssertEqual(fault.width, 0)
    XCTAssertEqual(fault.register, 0)
    XCTAssertFalse(fault.isPermission)
    XCTAssertEqual(state.pc, 0)
    XCTAssertEqual(state.executed, 0)
  }

  func testNestedRegisterPageFaultIsOrdinaryMemoryFault() {
    var (memory, stage2) = makeIdentityMachine()
    stage2.unmap(intermediate: 0x1000, length: 0x1000)
    memory.writeInstruction(
      0,
      .readSystemRegister(id: nestedTVISASystemRegisterBase, register: 1))
    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .exit(.memoryFault(let fault)) = result else {
      XCTFail("expected memory fault, got \(result)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .read)
    XCTAssertEqual(fault.width, 8)
    XCTAssertEqual(fault.register, 1)
    XCTAssertFalse(fault.isPermission)
  }

  func testWritebackBackingFailureWritesNoControlSlot() {
    // IPA 0x1000 is backed by host page 0x4000, but host memory ends in the
    // middle of that page. The writeback must prove the whole page before
    // changing even its first slot.
    let memory = FlatMemory(size: 0x4100)
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0x1000, host: 0x4000, length: 0x1000)
    var innerState = TVISAGuestState()
    innerState.pc = 0x2000
    innerState.executed = 1
    var control = NestedControlState(architecture: .x64VMX, state: innerState)
    control.exitCause = NestedExitCause.hypercall
    guard let page = NestedRegisterPage(baseIntermediateAddress: 0x1000, pageBytes: 4096) else {
      XCTFail("the fixed test page is valid")
      return
    }

    let fault = control.store(page: page, stage2: stage2, memory: memory)

    XCTAssertEqual(fault, .memoryMissing(0x4100))
    XCTAssertEqual(memory.readWord(0x4000 + NestedRegisterLayout.formatControl * 8), 0)
    XCTAssertEqual(memory.readWord(0x4000 + NestedRegisterLayout.programCounter * 8), 0)
    XCTAssertEqual(memory.readWord(0x4000 + NestedRegisterLayout.executed * 8), 0)
  }

  func testWritebackStoreFailureRollsBackEveryControlSlot() {
    let (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)
    let failingHost = UInt64(0x1000 + NestedRegisterLayout.exitInstructionRegister * 8)
    memory.failingStores.insert(failingHost)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .writebackFailure(.memoryMissing(let host), exit: .hypercall(3)) = result else {
      XCTFail("expected writeback memory failure, got \(result)")
      return
    }
    XCTAssertEqual(host, failingHost)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4000)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 0)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), 0)
  }
}
