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
}
