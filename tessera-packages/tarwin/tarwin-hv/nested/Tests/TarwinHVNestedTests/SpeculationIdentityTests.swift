import XCTest
@testable import TarwinHVNested

// Exact speculation-principal composition of nested runs. A guest's load and
// store data stays in the physical CPU's buffers and its taken branches
// train the predictor; the machine keys that residue by guest identity and
// the sample instructions report only what a guest did not write itself.
// An inner vCPU is a different principal from the outer hypervisor and from
// inner guests in other address spaces, or the machine it is nested under
// is not the machine it observes.
final class SpeculationIdentityTests: XCTestCase {
  /// The buffer and predictor ownership model of the machine, keyed by
  /// guest identity exactly as hardware is: residue a principal wrote is
  /// invisible to itself and foreign to every other principal.
  private struct OwningHardware: TVISAHardware {
    var counter: UInt64 = 0
    var cancel = false
    var physicalInterrupt = false
    var fileInterrupts: [UInt32] = []
    var bufferData: UInt64 = 0
    var bufferWriter: UInt64 = 0
    var predictorTarget: UInt64 = 0
    var predictorTrainer: UInt64 = 0
    /// Every identity observed writing residue, in order.
    var writerIdentities: [UInt64] = []
    var trainerIdentities: [UInt64] = []

    mutating func machineCounter() -> UInt64 { counter }
    mutating func trainPredictor(guest: UInt64, target: UInt64) {
      predictorTarget = target
      predictorTrainer = guest
      trainerIdentities.append(guest)
    }
    mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64) {
      bufferData = value
      bufferWriter = guest
      writerIdentities.append(guest)
    }
    mutating func sampleBuffers(guest: UInt64) -> UInt64 {
      bufferWriter == guest ? 0 : bufferData
    }
    mutating func samplePredictor(guest: UInt64) -> UInt64 {
      predictorTrainer == guest ? 0 : predictorTarget
    }
    mutating func physicalInterruptPending() -> Bool { physicalInterrupt }
    mutating func consumeCancelRequest() -> Bool {
      let value = cancel
      cancel = false
      return value
    }
    mutating func hasFileInterrupt() -> Bool { !fileInterrupts.isEmpty }
    mutating func claimFileInterrupt() -> UInt32? {
      fileInterrupts.isEmpty ? nil : fileInterrupts.removeFirst()
    }
  }

  private func writeControl(
    _ memory: FlatMemory,
    page: UInt64 = 0x1000,
    pc: UInt64 = 0x4000
  ) {
    _ = memory.store64(page, controlWord(architecture: .x64VMX))
    _ = memory.store64(page + 8, UInt64(1) << NestedExitCause.hypercall)
    _ = memory.store64(page + 16, pc)
    _ = memory.store64(page + 56, 1 << 32)
    _ = memory.store64(page + 64, 0)
  }

  private func generalRegister(_ memory: FlatMemory, _ index: UInt64, page: UInt64 = 0x1000) -> UInt64 {
    memory.readWord(page + (NestedRegisterLayout.firstGeneralRegister + index) * 8)
  }

  func testInnerResidueIsForeignToTheOuterHypervisor() {
    var (memory, stage2) = makeIdentityMachine()
    let secret: UInt64 = 0x5EC0_5EC0_5EC0_5EC0
    // Outer hypervisor: enterGuest, then sample the buffers and the
    // predictor before hypercalling out.
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .sampleBuffers(register: 5))
    memory.writeInstruction(32, .samplePredictor(register: 6))
    memory.writeInstruction(48, .hypercall(9))
    // Inner guest: leave data in the buffers, train the predictor with a
    // taken branch, then hypercall back to its hypervisor.
    memory.writeInstruction(0x4000, .move(register: 1, value: secret))
    memory.writeInstruction(0x4010, .move(register: 2, value: 0x8000))
    memory.writeInstruction(0x4020, .store(register: 1, base: 2, offset: 0, width: 8))
    memory.writeInstruction(0x4030, .branch(to: 0x4050))
    memory.writeInstruction(0x4040, .shutdown)
    memory.writeInstruction(0x4050, .hypercall(3))
    writeControl(memory)

    var state = TVISAGuestState()
    var hardware = OwningHardware()
    let outerIdentity: UInt64 = 7
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      guestIdentity: outerIdentity)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.registers[5], secret, "the hypervisor samples the inner guest's residue as foreign")
    XCTAssertEqual(state.registers[6], 0x4050, "the hypervisor samples the inner guest's training as foreign")
    XCTAssertFalse(hardware.writerIdentities.isEmpty)
    for identity in hardware.writerIdentities + hardware.trainerIdentities {
      XCTAssertNotEqual(identity, outerIdentity, "inner residue is never attributed to the outer principal")
      XCTAssertNotEqual(identity >> 63, 0, "inner principals carry the nested bit")
    }
  }

  func testOuterResidueIsForeignToTheInnerGuest() {
    var (memory, stage2) = makeIdentityMachine()
    let secret: UInt64 = 0x0B5E_0B5E_0B5E_0B5E
    // Outer hypervisor: store a secret (leaving it in the buffers under its
    // own principal), then enter the inner guest.
    memory.writeInstruction(0, .move(register: 1, value: secret))
    memory.writeInstruction(16, .move(register: 2, value: 0x8000))
    memory.writeInstruction(32, .store(register: 1, base: 2, offset: 0, width: 8))
    memory.writeInstruction(48, .enterGuest)
    memory.writeInstruction(64, .hypercall(9))
    // Inner guest: its first instruction samples before it writes anything.
    memory.writeInstruction(0x4000, .sampleBuffers(register: 5))
    memory.writeInstruction(0x4010, .hypercall(3))
    writeControl(memory)

    var state = TVISAGuestState()
    var hardware = OwningHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      guestIdentity: 7)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(
      generalRegister(memory, 5), secret,
      "the inner guest samples the hypervisor's residue as foreign")
  }

  func testReenteringTheSameInnerAddressSpaceKeepsOnePrincipal() {
    var (memory, stage2) = makeIdentityMachine()
    let secret: UInt64 = 0xA11C_EA5E_A11C_EA5E
    // Outer hypervisor: enter the same inner vCPU twice, then hypercall out.
    memory.writeInstruction(0, .enterGuest)
    memory.writeInstruction(16, .enterGuest)
    memory.writeInstruction(32, .hypercall(9))
    // Inner guest, first entry: leave residue and hypercall. Second entry
    // resumes behind that hypercall and samples before writing anything.
    memory.writeInstruction(0x4000, .move(register: 1, value: secret))
    memory.writeInstruction(0x4010, .move(register: 2, value: 0x8000))
    memory.writeInstruction(0x4020, .store(register: 1, base: 2, offset: 0, width: 8))
    memory.writeInstruction(0x4030, .hypercall(3))
    memory.writeInstruction(0x4040, .sampleBuffers(register: 5))
    memory.writeInstruction(0x4050, .hypercall(4))
    writeControl(memory)

    var state = TVISAGuestState()
    var hardware = OwningHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: stage2, memory: memory, hardware: &hardware,
      guestIdentity: 7)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(
      generalRegister(memory, 5), 0,
      "residue the same inner principal wrote is invisible to it, as on the machine")
  }

  func testInnerIdentityDerivation() {
    // Stable for one address space, distinct across roots, configurations
    // and modes, keyed by the outer principal, and always carrying the
    // nested bit so it can never be a machine guest identity.
    let direct = nestedInnerGuestIdentity(
      outer: 7, translationMode: 0, stage1Configuration: 0, stage1Root: 0)
    XCTAssertEqual(direct, nestedInnerGuestIdentity(
      outer: 7, translationMode: 0, stage1Configuration: 0, stage1Root: 0))
    XCTAssertEqual(direct, nestedInnerGuestIdentity(
      outer: 7, translationMode: 0, stage1Configuration: 0xffff, stage1Root: 0x2000),
      "direct translation ignores stage-one control words left in the page")
    XCTAssertEqual(direct >> 63, 1)
    XCTAssertNotEqual(direct, nestedInnerGuestIdentity(
      outer: 8, translationMode: 0, stage1Configuration: 0, stage1Root: 0))
    let mode2A = nestedInnerGuestIdentity(
      outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x2000)
    XCTAssertNotEqual(mode2A, direct)
    XCTAssertNotEqual(mode2A, nestedInnerGuestIdentity(
      outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x3000))
    XCTAssertNotEqual(mode2A, nestedInnerGuestIdentity(
      outer: 7, translationMode: 2, stage1Configuration: 0x2f, stage1Root: 0x2000))
    XCTAssertNotEqual(mode2A, nestedInnerGuestIdentity(
      outer: 7, translationMode: 3, stage1Configuration: 0x1f, stage1Root: 0x2000))
    XCTAssertEqual(mode2A, nestedInnerGuestIdentity(
      outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x2000),
      "re-entering one inner address space keeps its principal")
    XCTAssertNotEqual(mode2A, nestedInnerGuestIdentity(
      outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x2000,
      stage1HighHalfConfiguration: 0x1f, stage1HighHalfRoot: 0x4000),
      "an aarch64 high-half bank is part of the inner address-space principal")
    XCTAssertNotEqual(
      nestedInnerGuestIdentity(
        outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x2000,
        stage1HighHalfConfiguration: 0x1f, stage1HighHalfRoot: 0x4000),
      nestedInnerGuestIdentity(
        outer: 7, translationMode: 2, stage1Configuration: 0x1f, stage1Root: 0x2000,
        stage1HighHalfConfiguration: 0x1f, stage1HighHalfRoot: 0x5000),
      "different high-half roots are different inner principals")
    XCTAssertEqual(direct, nestedInnerGuestIdentity(
      outer: 7, translationMode: 0, stage1Configuration: 0xffff, stage1Root: 0x2000,
      stage1HighHalfConfiguration: 0xffff, stage1HighHalfRoot: 0x4000),
      "direct translation ignores high-half control words left in the page")
    // Machine guest identities are small numbers with the nested bit clear.
    for outer: UInt64 in [0, 1, 2, 511, 4096] {
      let inner = nestedInnerGuestIdentity(
        outer: outer, translationMode: 0, stage1Configuration: 0, stage1Root: 0)
      XCTAssertNotEqual(inner, outer)
    }
  }
}
