import XCTest
@testable import TarwinHVNested

final class TVISATests: XCTestCase {
  func testEncodingRoundTripsAndRejectsMalformedShapes() {
    let instructions: [TVISAInstruction] = [
      .move(register: 3, value: 0x1122_3344_5566_7788),
      .add(register: 4, value: 99),
      .load(register: 1, base: 2, offset: 0x88, width: 4),
      .store(register: 5, base: 6, offset: 0x99, width: 8),
      .branch(to: 0x400),
      .branchIfNotZero(register: 7, to: 0x500),
      .hypercall(0xface),
      .readSystemRegister(id: 0x8765_4321, register: 2),
      .writeSystemRegister(id: 3, register: 4),
      .waitForInterrupt,
      .readCounter(register: 8),
      .maskInterrupts,
      .unmaskInterrupts,
      .setInterruptVector(0x800),
      .acknowledgeInterrupt(register: 9),
      .endInterrupt(register: 10),
      .returnFromInterrupt,
      .breakpoint,
      .shutdown,
      .reset,
      .sampleBuffers(register: 11),
      .samplePredictor(register: 12),
      .attest(challenge: 1, report: 2),
      .enterGuest,
      .readPort(port: 0x3f8, register: 5, width: 1),
      .writePort(port: 0x2f8, register: 6, width: 4),
    ]
    for instruction in instructions {
      let (low, high) = instruction.encoded
      XCTAssertEqual(TVISAInstruction(low, high), instruction)
    }

    let (enterLow, enterHigh) = TVISAInstruction.enterGuest.encoded
    XCTAssertNil(TVISAInstruction(enterLow | UInt64(1) << 32, enterHigh))
    XCTAssertNil(TVISAInstruction(enterLow | UInt64(31) << 8, enterHigh))
    XCTAssertNotNil(TVISAInstruction(enterLow | UInt64(30) << 8, 0xffff_ffff_ffff_ffff),
      "unused operand bytes below the register count are part of the exact encoding, not reserved bits")
    XCTAssertNotNil(TVISAInstruction(enterLow | UInt64(30) << 24, enterHigh),
      "operand C follows the same unused-register-byte rule when the instruction has no width there")
    XCTAssertNil(TVISAInstruction(enterLow | UInt64(31) << 24, enterHigh))

    let (loadLow, _) = TVISAInstruction.load(register: 0, base: 1, offset: 0, width: 1).encoded
    for width in [UInt64(0), 3, 5, 16, 255] {
      XCTAssertNil(TVISAInstruction((loadLow & ~(UInt64(0xff) << 24)) | width << 24, 0))
    }
    XCTAssertNil(TVISAInstruction((TVISAInstruction.hypercall(0).encoded.0), 0x1_0000))

    let (portLow, _) = TVISAInstruction.readPort(port: 1, register: 0, width: 1).encoded
    XCTAssertNil(TVISAInstruction(portLow, 1 | UInt64(8) << 16))
    XCTAssertNil(TVISAInstruction(portLow, 1 | UInt64(1) << 24))
  }

  func testInterpreterExactMemoryAndHypercallProgramCounterBehavior() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .move(register: 0, value: 0x1234_5678_9abc_def0))
    memory.writeInstruction(16, .move(register: 1, value: 0x2000))
    memory.writeInstruction(32, .store(register: 0, base: 1, offset: 3, width: 1))
    memory.writeInstruction(48, .load(register: 2, base: 1, offset: 3, width: 1))
    memory.writeInstruction(64, .hypercall(7))

    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    let exit = interpreter.run(state: &state, memory: bus, hardware: &hardware)

    XCTAssertEqual(exit, .hypercall(7))
    XCTAssertEqual(memory.bytes[0x2003], 0xf0)
    XCTAssertEqual(state.registers[2], 0xf0)
    XCTAssertEqual(state.pc, 80)
    XCTAssertEqual(state.executed, 5)
    XCTAssertEqual(hardware.bufferData, 0xf0)
  }

  func testStoreWidthsAreMaskedAndLittleEndian() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .move(register: 0, value: 0xaabb_ccdd_eeff_0102))
    memory.writeInstruction(16, .move(register: 1, value: 0x1000))
    memory.writeInstruction(32, .store(register: 0, base: 1, offset: 0, width: 2))
    memory.writeInstruction(48, .shutdown)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(interpreter.run(state: &state, memory: bus, hardware: &hardware), .shutdown)
    XCTAssertEqual(memory.bytes[0x1000], 0x02)
    XCTAssertEqual(memory.bytes[0x1001], 0x01)
    XCTAssertEqual(memory.bytes[0x1002], 0)
    XCTAssertEqual(state.pc, 48)
  }

  func testBreakpointAndWaitLeaveProgramCounterAtInstruction() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .breakpoint)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(interpreter.run(state: &state, memory: bus, hardware: &hardware), .breakpoint)
    XCTAssertEqual(state.pc, 0)

    memory.writeInstruction(0, .waitForInterrupt)
    state = TVISAGuestState()
    XCTAssertEqual(interpreter.run(state: &state, memory: bus, hardware: &hardware), .waitForInterrupt)
    XCTAssertEqual(state.pc, 0)
  }

  func testInterruptEntryAcknowledgeEndAndMaintenance() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .acknowledgeInterrupt(register: 1))
    memory.writeInstruction(16, .endInterrupt(register: 1))
    memory.writeInstruction(32, .shutdown)
    var state = TVISAGuestState()
    state.pc = 0
    state.interruptsMasked = false
    state.interruptVector = 0
    state.maintenanceRequested = true
    state.listRegisters[1] = .pending(77)
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)

    // Before the first fetch the pending interrupt vectors the CPU: it masks,
    // links the interrupted PC, and starts at the vector.
    XCTAssertEqual(interpreter.run(state: &state, memory: bus, hardware: &hardware), .maintenance)
    XCTAssertEqual(state.linkPC, 0)
    XCTAssertTrue(state.interruptsMasked)
    XCTAssertEqual(state.pc, 32)
    XCTAssertEqual(state.listRegisters[1], .empty)
  }

  func testCancellationWinsOverInstructionExit() {
    var (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .breakpoint)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    hardware.cancel = true
    XCTAssertEqual(interpreter.run(state: &state, memory: bus, hardware: &hardware), .canceled)
  }

  private func prepareAttestationProgram(
    _ memory: inout FlatMemory, challenge: UInt64, report: UInt64
  ) {
    memory.writeInstruction(0, .move(register: 1, value: challenge))
    memory.writeInstruction(16, .move(register: 2, value: report))
    memory.writeInstruction(32, .attest(challenge: 1, report: 2))
    memory.writeInstruction(48, .shutdown)
  }

  func testAttestationUsesTheExactReportShapeAndChallenge() {
    var (memory, _) = makeIdentityMachine()
    var stage2 = FlatStage2()
    // Instructions, challenge and the two report halves deliberately live on
    // non-contiguous host pages. Exact attestation is a translated object
    // transfer, not an assumption that guest-contiguous memory is physically
    // contiguous.
    stage2.map(intermediate: 0, host: 0, length: 4096)
    stage2.map(intermediate: 0x1_0000, host: 0x2000, length: 4096)
    stage2.map(intermediate: 0x1_f000, host: 0x3000, length: 4096)
    stage2.map(intermediate: 0x2_0000, host: 0x5000, length: 4096)
    prepareAttestationProgram(&memory, challenge: 0x1_0010, report: 0x1_fff0)
    for index in 0..<32 { memory.bytes[0x2010 + index] = UInt8(0xa0 + index) }

    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(
      interpreter.run(state: &state, memory: bus, hardware: &hardware, guestIdentity: 77),
      .shutdown)
    XCTAssertEqual(state.pc, 48)
    XCTAssertEqual(state.executed, 3)
    XCTAssertEqual(hardware.attestedGuests, [77])
    XCTAssertEqual(hardware.attestedChallenges.count, 1)
    for index in 0..<32 {
      XCTAssertEqual(hardware.attestedChallenges[0][index], UInt8(0xa0 + index))
    }

    XCTAssertEqual(Array(memory.bytes[0x3ff0..<0x3ff8]), Array("TWHCGRPT".utf8))
    for index in 0..<8 {
      XCTAssertEqual(memory.bytes[0x3ff8 + index], UInt8(index ^ 0x5a))
    }
    for index in 0..<24 {
      XCTAssertEqual(memory.bytes[0x5000 + index], UInt8((index + 8) ^ 0x5a))
    }
    for index in 0..<32 {
      XCTAssertEqual(memory.bytes[0x5018 + index], UInt8(0xa0 + index))
      XCTAssertEqual(memory.bytes[0x5038 + index], UInt8(0xa0 + 2 * index))
    }
  }

  func testAttestationChallengeIsCapturedBeforeAnOverlappingReport() {
    var (memory, stage2) = makeIdentityMachine()
    prepareAttestationProgram(&memory, challenge: 0x3000, report: 0x3008)
    for index in 0..<32 { memory.bytes[0x3000 + index] = UInt8(0x70 + index) }
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(
      interpreter.run(state: &state, memory: bus, hardware: &hardware), .shutdown)
    XCTAssertEqual(hardware.attestedChallenges.count, 1)
    for index in 0..<32 {
      XCTAssertEqual(hardware.attestedChallenges[0][index], UInt8(0x70 + index))
    }
    XCTAssertEqual(Array(memory.bytes[0x3008..<0x3010]), Array("TWHCGRPT".utf8))
    for index in 0..<32 {
      XCTAssertEqual(memory.bytes[0x3030 + index], UInt8(0x70 + index))
      XCTAssertEqual(memory.bytes[0x3050 + index], UInt8(0x70 + 2 * index))
    }
  }

  func testAttestationComposesAcrossSixteenKilobytePages() {
    var (memory, _) = makeIdentityMachine()
    var stage2 = FlatStage2(pageBytes: 16384)
    stage2.map(intermediate: 0, host: 0, length: 32768)
    prepareAttestationProgram(&memory, challenge: 0x2100, report: 0x3ff0)
    for index in 0..<32 { memory.bytes[0x2100 + index] = UInt8(0x40 + index) }
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(
      mode: .direct, memory: memory, stage2: stage2, pageBytes: 16384)
    XCTAssertEqual(
      interpreter.run(state: &state, memory: bus, hardware: &hardware), .shutdown)
    XCTAssertEqual(Array(memory.bytes[0x3ff0..<0x3ff8]), Array("TWHCGRPT".utf8))
    for index in 0..<32 {
      XCTAssertEqual(memory.bytes[0x4018 + index], UInt8(0x40 + index))
    }
  }

  func testAttestationIsUndefinedWithoutConfidentialHardwareEvidence() {
    var (memory, stage2) = makeIdentityMachine()
    prepareAttestationProgram(&memory, challenge: 0x2100, report: 0x3000)
    for index in 0..<32 { memory.bytes[0x2100 + index] = 0xff }
    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(
      interpreter.run(state: &state, memory: bus, hardware: &hardware),
      .exception(.undefinedInstruction))
    XCTAssertEqual(state.pc, 32)
    XCTAssertTrue(hardware.attestedChallenges.isEmpty)
    XCTAssertTrue(memory.bytes[0x3000..<0x3068].allSatisfy { $0 == 0 })
  }

  func testAttestationOfUnprotectedPrincipalIsExplicitlyRefused() {
    var (memory, stage2) = makeIdentityMachine()
    prepareAttestationProgram(&memory, challenge: 0x2100, report: 0x3000)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    hardware.attestationRefusesPrincipal = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    XCTAssertEqual(
      interpreter.run(state: &state, memory: bus, hardware: &hardware),
      .exception(.unprotectedAccess))
    XCTAssertEqual(state.pc, 32)
    XCTAssertTrue(memory.bytes[0x3000..<0x3068].allSatisfy { $0 == 0 })
  }

  func testAttestationFaultOnALaterPagePublishesNoBytes() {
    var (memory, _) = makeIdentityMachine()
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0, host: 0, length: 4096)
    prepareAttestationProgram(&memory, challenge: 0x200, report: 0xff0)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    let exit = interpreter.run(state: &state, memory: bus, hardware: &hardware)
    guard case .memoryFault(let fault) = exit else {
      XCTFail("expected a memory fault, got \(exit)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .write)
    XCTAssertEqual(fault.width, TVISAAttestationFormat.reportByteCount)
    XCTAssertEqual(fault.register, 2)
    XCTAssertEqual(fault.cause, .stage2Missing(0x1000))
    XCTAssertTrue(hardware.attestedChallenges.isEmpty,
      "destination validation precedes platform report generation")
    XCTAssertEqual(state.pc, 32)
    XCTAssertTrue(memory.bytes[0xff0..<0x1000].allSatisfy { $0 == 0 })
    XCTAssertTrue(memory.bytes[0x1000..<0x1058].allSatisfy { $0 == 0 })
  }

  func testMissingAttestationBackingIsFaultedBeforeReportGeneration() {
    var (memory, _) = makeIdentityMachine()
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0, host: 0, length: 4096)
    // The translation exists but its host page is outside the backing RAM.
    stage2.map(intermediate: 0x1000, host: 0x20_0000, length: 4096)
    prepareAttestationProgram(&memory, challenge: 0x200, report: 0x1000)
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    let exit = interpreter.run(state: &state, memory: bus, hardware: &hardware)
    guard case .memoryFault(let fault) = exit else {
      XCTFail("expected a memory fault, got \(exit)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .write)
    XCTAssertEqual(fault.cause, .memoryMissing(0x20_0000))
    XCTAssertTrue(hardware.attestedChallenges.isEmpty)
    XCTAssertEqual(state.pc, 32)
  }

  func testFailedAttestationBackingStoreRollsBackEveryWrittenByte() {
    var (memory, stage2) = makeIdentityMachine()
    prepareAttestationProgram(&memory, challenge: 0x2100, report: 0x3ff0)
    memory.failingByteStores.insert(0x4000)
    for index in 0..<TVISAAttestationFormat.reportByteCount {
      memory.bytes[0x3ff0 + index] = 0xcc
    }
    var state = TVISAGuestState()
    var hardware = TestHardware()
    hardware.attestationAvailable = true
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    let exit = interpreter.run(state: &state, memory: bus, hardware: &hardware)
    guard case .memoryFault(let fault) = exit else {
      XCTFail("expected a memory fault, got \(exit)")
      return
    }
    XCTAssertEqual(fault.operation, .write)
    XCTAssertEqual(fault.width, TVISAAttestationFormat.reportByteCount)
    XCTAssertEqual(fault.register, 2)
    XCTAssertEqual(state.pc, 32)
    XCTAssertTrue(memory.bytes[0x3ff0..<0x4058].allSatisfy { $0 == 0xcc })
  }
}
