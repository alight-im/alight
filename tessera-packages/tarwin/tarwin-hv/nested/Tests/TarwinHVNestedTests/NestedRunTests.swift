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
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitQualification * 8), 3)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 1)
    XCTAssertEqual(state.executed, 2, "enterGuest and the outer hypercall both completed")
  }

  func testReflectedExceptionPublishesItsExactKind() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    // The zero word pair at the inner program counter is no TVISA instruction.
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.guestException,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), NestedExitCause.guestException)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitQualification * 8), 1)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4000)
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

  func testEnterGuestReservesItsBudgetBeforeInnerExecution() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    // Two inner instructions: one ordinary instruction and the hypercall its
    // hypervisor intercepts. Two quanta are the enterGuest itself and that
    // ordinary instruction alone, so the hypercall must never execute.
    memory.writeInstruction(0x4000, .move(register: 0, value: 1))
    memory.writeInstruction(0x4010, .hypercall(3))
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
    XCTAssertEqual(state.pc, 0, "the inner work never reached an exit that completes enterGuest")
    XCTAssertEqual(state.executed, 0)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), NestedExitCause.budget)
  }

  func testReflectedNestedWorkLeavesExactlyTheUnspentBudget() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .move(register: 0, value: 1))
    memory.writeInstruction(0x4010, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 4)

    // enterGuest, the inner move and the inner hypercall consume three of
    // four quanta. The last is the outer hypervisor's own hypercall, which
    // therefore runs rather than stopping at the budget boundary.
    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32)
    XCTAssertEqual(state.executed, 2)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4020)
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

  func testNestedAttestationKeepsMachineEvidenceAndUsesInnerPrincipal() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .move(register: 1, value: 0x5000))
    memory.writeInstruction(0x4010, .move(register: 2, value: 0x6000))
    memory.writeInstruction(0x4020, .attest(challenge: 1, report: 2))
    memory.writeInstruction(0x4030, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)
    for index in 0..<32 { memory.bytes[0x5000 + index] = UInt8(0x30 + index) }

    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    hardware.attestationUnsupportedGuest = 77
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      guestIdentity: 77)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(hardware.attestedGuests.count, 1)
    XCTAssertNotEqual(hardware.attestedGuests[0], 77,
      "the report is for the nested principal, never its outer hypervisor")
    XCTAssertEqual(Array(memory.bytes[0x6000..<0x6008]), Array("TWHCGRPT".utf8))
    for index in 0..<32 {
      XCTAssertEqual(memory.bytes[0x6028 + index], UInt8(0x30 + index))
    }
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4040)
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

  func testReservedInterceptMaskBitsAreMalformedControl() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(memory, interceptMask: 1 | (UInt64(1) << 15), pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected malformed control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.interceptMask)
    XCTAssertEqual(error.reason, .reservedBits)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 0)
  }

  func testProtectionKeyControlIsExactForItsArchitecture() {
    for (architecture, value, malformed) in [
      (NestedArchitecture.x64VMX, UInt64(1) << 32, true),
      (.x64VMX, UInt64(UInt32.max), false),
      (.x64SVM, UInt64(UInt32.max), false),
      (.aarch64, UInt64(1), true),
      (.rv64, UInt64(1), true),
    ] {
      var (memory, stage2) = makeIdentityMachine()
      memory.writeInstruction(0, .enterGuest)
      memory.writeInstruction(0x4000, .hypercall(3))
      writeControl(
        memory, architecture: architecture,
        interceptMask: UInt64(1) << NestedExitCause.hypercall, pc: 0x4000)
      _ = memory.store64(
        0x1000 + NestedRegisterLayout.x64ProtectionKey * 8, value)
      var state = TVISAGuestState()
      var hardware = TestHardware()
      let coordinator = NestedOuterCoordinator(
        architecture: architecture, registerPageBase: 0x1000,
        outerInterceptMask: UInt64(1) << NestedExitCause.hypercall)
      let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
      if malformed {
        guard case .controlFailure(.control(let error)) = result else {
          XCTFail("expected malformed PKRU control for \(architecture), got \(result)")
          return
        }
        XCTAssertEqual(error.slot, NestedRegisterLayout.x64ProtectionKey)
        XCTAssertEqual(error.reason, .reservedBits)
      } else {
        XCTAssertEqual(result, .exit(.hypercall(3)))
        XCTAssertEqual(
          memory.readWord(0x1000 + NestedRegisterLayout.x64ProtectionKey * 8), value)
      }
    }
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

  func testInnerCounterComposesWithOuterVirtualCounter() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    // Inner guest: read the counter into x5, then hypercall.
    memory.writeInstruction(0x4000, .readCounter(register: 5))
    memory.writeInstruction(0x4010, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)
    // Inner counter: identity scale, offset 3.
    _ = memory.store64(0x1000 + NestedRegisterLayout.counterOffset * 8, 3)

    var state = TVISAGuestState()
    state.counterScale = 1 << 31
    state.counterOffset = 7
    var hardware = TestHardware()
    hardware.counter = 1 << 33
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    // The machine count 2^33 scaled by the outer 2^-1 is 2^32; less the outer
    // offset 7 the inner machine count is 2^32 - 7, and the inner offset 3
    // makes the guest value 2^32 - 10. Raw machine time never reaches the
    // inner guest.
    XCTAssertEqual(
      memory.readWord(0x1000 + (NestedRegisterLayout.firstGeneralRegister + 5) * 8),
      (UInt64(1) << 32) - 10)
  }

  func testInnerCounterScalingAppliesToTheComposedOuterCounter() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .readCounter(register: 5))
    memory.writeInstruction(0x4010, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)
    // Inner counter: doubling scale, zero offset.
    _ = memory.store64(0x1000 + NestedRegisterLayout.counterScale * 8, UInt64(2) << 32)

    var state = TVISAGuestState()
    state.counterScale = 1 << 31
    state.counterOffset = 7
    var hardware = TestHardware()
    hardware.counter = 1 << 33
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    // Outer virtual count 2^32 - 7 doubled is 2^33 - 14.
    XCTAssertEqual(
      memory.readWord(0x1000 + (NestedRegisterLayout.firstGeneralRegister + 5) * 8),
      (UInt64(1) << 33) - 14)
  }

  func testUnscaledOuterCounterReachesTheInnerGuestUnchanged() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .readCounter(register: 5))
    memory.writeInstruction(0x4010, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.counter = 0x1234_5678
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(
      memory.readWord(0x1000 + (NestedRegisterLayout.firstGeneralRegister + 5) * 8),
      0x1234_5678)
  }

  func testInnerRunHardwareMutationsSurviveCounterComposition() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .hypercall(9))
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000)

    var state = TVISAGuestState()
    state.counterScale = 1 << 31
    state.counterOffset = 7
    var hardware = TestHardware()
    // The first two cancel checks are the outer interpreter's: before
    // enterGuest and while publishing that exit. The third is the inner
    // run's first check. Latching the cancel there proves the composing
    // port mutates the real hardware rather than a lost copy.
    hardware.cancel = true
    hardware.cancelAfterChecks = 2
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel, "the inner run consumed the cancel on the real hardware port")
    XCTAssertEqual(hardware.cancelChecks, 3, "the cancel was consumed inside the inner run")
  }

  func testCancellationWinsWhenPublishingAnOuterExit() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .hypercall(7))
    var state = TVISAGuestState()
    var hardware = TestHardware()
    // Checks one and two are the interpreter's run-entry and hypercall
    // publication checks. The cancellation becomes visible only after them,
    // but still before the coordinator publishes the run result.
    hardware.cancel = true
    hardware.cancelAfterChecks = 2
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel)
    XCTAssertEqual(state.pc, 16)
  }

  func testCancellationWinsAtSystemRegisterBudgetBoundary() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(
      0,
      .writeSystemRegister(
        id: nestedTVISASystemRegisterBase + UInt32(NestedRegisterLayout.programCounter),
        register: 0))
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.cancel = true
    hardware.cancelAfterChecks = 2
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 1)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel)
    XCTAssertEqual(state.pc, 16)
    XCTAssertEqual(state.executed, 1)
  }

  func testCancellationWinsOverAnOuterConsumedInnerExit() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(memory, interceptMask: 0, pc: 0x4000)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    // The inner hypercall's own publication check is the fourth. Cancellation
    // arrives after the inner architectural state and exit record exist, but
    // before the outer run publishes the unintercepted inner exit.
    hardware.cancel = true
    hardware.cancelAfterChecks = 4
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel)
    XCTAssertEqual(state.pc, 0, "an outer-consumed nested exit does not complete enterGuest")
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4010)
  }

  func testCancellationWinsAtNestedBudgetBoundary() {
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
    // As above, cancellation is latched after the inner exit's own final
    // check. The reflected exit has already completed enterGuest; only the
    // coordinator's exact budget-boundary result remains to publish.
    hardware.cancel = true
    hardware.cancelAfterChecks = 4
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      instructionBudget: 2)

    XCTAssertEqual(result, .exit(.canceled))
    XCTAssertFalse(hardware.cancel)
    XCTAssertEqual(state.pc, 16)
    XCTAssertEqual(state.executed, 1)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
  }

  func testUnalignedStageOneRootIsMalformedControlBeforeExecution() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(memory, pc: 0x4000, translationMode: 2)
    let stageOne = X64StageOneConfiguration()
    _ = memory.store64(
      0x1000 + NestedRegisterLayout.stage1Configuration * 8,
      NestedStageOneDescription(
        mode: 2, packedConfiguration: NestedStageOneDescription.x64(
          configuration: stageOne, rootIntermediateAddress: 0).packedConfiguration,
        rootIntermediateAddress: 0)?.packedConfiguration ?? 0)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1Root * 8, 0x2001)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected malformed control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.stage1Root)
    XCTAssertEqual(error.reason, .badStageOneRoot)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4000)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 0)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.exitCause * 8), 0)
  }


  func testStageOneRootOutsidePhysicalWidthIsMalformedControlBeforeExecution() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(0x4000, .hypercall(3))
    writeControl(
      memory, architecture: .aarch64, pc: 0x4000, translationMode: 1)
    let stageOne = NestedStageOneDescription.arm(
      configuration: ArmStageOneConfiguration(physicalBits: 48),
      rootIntermediateAddress: 0)
    _ = memory.store64(
      0x1000 + NestedRegisterLayout.stage1Configuration * 8,
      stageOne.packedConfiguration)
    _ = memory.store64(
      0x1000 + NestedRegisterLayout.stage1Root * 8, UInt64(1) << 48)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected malformed control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.stage1Root)
    XCTAssertEqual(error.reason, .badStageOneRoot)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), 0x4000)
    XCTAssertEqual(memory.readWord(0x1000 + NestedRegisterLayout.executed * 8), 0)
  }

  func testUnadmittedInnerPortIOIsAFeatureFailureNotReservedControl() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    writeControl(memory, pc: 0x4000)
    _ = memory.store64(
      0x1000 + NestedRegisterLayout.formatControl * 8,
      controlWord(architecture: .x64VMX, portIO: true))

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000, supportsPortIO: false)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected unadmitted-feature control failure, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.formatControl)
    XCTAssertEqual(error.reason, .unadmittedFeature)
  }

  func testUnadmittedInnerCounterScalingIsAFeatureFailureNotBadScale() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    writeControl(memory, pc: 0x4000)
    _ = memory.store64(
      0x1000 + NestedRegisterLayout.counterScale * 8, UInt64(2) << 32)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(
      architecture: .x64VMX, registerPageBase: 0x1000, supportsCounterScaling: false)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected unadmitted-feature control failure, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.counterScale)
    XCTAssertEqual(error.reason, .unadmittedFeature)
  }

  func testAarch64HighHalfControlFetchesInnerInstructionsThroughTTBR1Bank() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)

    let lowRoot: UInt64 = 0x10000
    let highRoot: UInt64 = 0x20000
    let highLevel2: UInt64 = 0x24000
    let highLevel3: UInt64 = 0x28000
    let instructionIntermediate: UInt64 = 0x40000
    let lowVA: UInt64 = 0x2000
    let highVA = (UInt64.max << 37) | lowVA
    let leaf = instructionIntermediate | 3 | UInt64(1) << 6 | UInt64(1) << 10
    _ = memory.store64(highRoot, highLevel2 | 3)
    _ = memory.store64(highLevel2, highLevel3 | 3)
    _ = memory.store64(highLevel3, leaf)
    memory.writeInstruction(instructionIntermediate + lowVA, .hypercall(3))

    let configuration = ArmStageOneConfiguration(virtualBits: 37, granuleShift: 14)
    let packed = NestedStageOneDescription.arm(
      configuration: configuration, rootIntermediateAddress: lowRoot).packedConfiguration
    _ = memory.store64(
      0x1000, controlWord(architecture: .aarch64) | NestedRegisterLayout.stage1HighHalf)
    _ = memory.store64(0x1000 + NestedRegisterLayout.programCounter * 8, highVA)
    _ = memory.store64(0x1000 + NestedRegisterLayout.counterScale * 8, 1 << 32)
    _ = memory.store64(0x1000 + NestedRegisterLayout.translationMode * 8, 1)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1Configuration * 8, packed)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1Root * 8, lowRoot)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1HighHalfConfiguration * 8, packed)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1HighHalfRoot * 8, highRoot)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)

    XCTAssertEqual(
      result, .exit(.hypercall(3)),
      "the inner fetch must use the high-half table rather than the empty low root")
    XCTAssertEqual(
      memory.readWord(0x1000 + NestedRegisterLayout.programCounter * 8), highVA + 16)
  }

  func testAarch64HighHalfRequiresStageOneAndRejectsStrayDisabledState() {
    for strayRoot in [false, true] {
      var (memory, stage2) = makeIdentityMachine()
      memory.writeInstruction(0, .enterGuest)
      _ = memory.store64(
        0x1000,
        controlWord(architecture: .aarch64)
          | (strayRoot ? 0 : NestedRegisterLayout.stage1HighHalf))
      _ = memory.store64(0x1000 + NestedRegisterLayout.counterScale * 8, 1 << 32)
      if strayRoot {
        _ = memory.store64(
          0x1000 + NestedRegisterLayout.stage1HighHalfRoot * 8, 0x20000)
      }

      var state = TVISAGuestState()
      var hardware = TestHardware()
      let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x1000)
      let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
      guard case .controlFailure(.control(let error)) = result else {
        XCTFail("expected malformed high-half control, got \(result)")
        return
      }
      if strayRoot {
        XCTAssertEqual(error.slot, NestedRegisterLayout.stage1HighHalfRoot)
        XCTAssertEqual(error.reason, .reservedBits)
      } else {
        XCTAssertEqual(error.slot, NestedRegisterLayout.translationMode)
        XCTAssertEqual(error.reason, .badTranslationMode)
      }
    }
  }

  func testHighHalfBitIsReservedOnX64() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    writeControl(memory, pc: 0x4000)
    _ = memory.store64(
      0x1000, memory.readWord(0x1000) | NestedRegisterLayout.stage1HighHalf)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected reserved x64 high-half control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.formatControl)
    XCTAssertEqual(error.reason, .reservedBits)
  }



  func testAarch64HighHalfRejectsAMalformedHighRootBeforeEntry() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .enterGuest)
    let configuration = ArmStageOneConfiguration(virtualBits: 37, granuleShift: 14)
    let packed = NestedStageOneDescription.arm(
      configuration: configuration, rootIntermediateAddress: 0x10000).packedConfiguration
    _ = memory.store64(
      0x1000, controlWord(architecture: .aarch64) | NestedRegisterLayout.stage1HighHalf)
    _ = memory.store64(0x1000 + NestedRegisterLayout.counterScale * 8, 1 << 32)
    _ = memory.store64(0x1000 + NestedRegisterLayout.translationMode * 8, 1)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1Configuration * 8, packed)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1Root * 8, 0x10000)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1HighHalfConfiguration * 8, packed)
    _ = memory.store64(0x1000 + NestedRegisterLayout.stage1HighHalfRoot * 8, 0x20001)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x1000)
    let result = coordinator.run(state: &state, stage2: stage2, memory: memory, hardware: &hardware)
    guard case .controlFailure(.control(let error)) = result else {
      XCTFail("expected malformed high root control, got \(result)")
      return
    }
    XCTAssertEqual(error.slot, NestedRegisterLayout.stage1HighHalfRoot)
    XCTAssertEqual(error.reason, .badStageOneRoot)
  }


}
