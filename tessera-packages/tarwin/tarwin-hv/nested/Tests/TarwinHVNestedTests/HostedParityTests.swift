import TarwinArchHostedMachine
import XCTest

@testable import TarwinHVNested

/// TVISA is one instruction set with two implementations: the hosted
/// machine's hardware model executes it for outer guests, and the nested
/// engine interprets it for inner guests. An inner guest must observe exactly
/// the machine it is nested under, so the same program run both ways must
/// produce the same architectural state, memory and exit. These tests hold
/// the two to one another on programs that do not depend on the machine
/// counter, which is time and therefore not a parity input.
final class HostedParityTests: XCTestCase {
  private let memorySize = 1 << 20
  private let codeAddress: UInt64 = 0x10000
  private let dataAddress: UInt64 = 0x40000
  /// The region beyond this guest address is unmapped on both sides.
  private let mappedLimit: UInt64 = 0x60000

  private struct NormalizedExit: Equatable {
    var kind: String
    var word0: UInt64 = 0
    var word1: UInt64 = 0
    var word2: UInt64 = 0
    var word3: UInt64 = 0
    var word4: UInt64 = 0
  }

  private struct Outcome {
    var exit: NormalizedExit
    var registers: [UInt64]
    var pc: UInt64
    var executed: UInt64
    var data: [UInt8]
  }

  private func normalized(_ exit: TVISAExit) -> NormalizedExit {
    switch exit {
    case .memoryFault(let fault):
      var operation: UInt64
      switch fault.operation {
      case .read: operation = 0
      case .write: operation = 1
      case .execute: operation = 2
      }
      return NormalizedExit(
        kind: "memoryFault", word0: fault.address, word1: operation,
        word2: fault.isPermission ? 1 : 0, word3: UInt64(fault.width),
        word4: UInt64(fault.register) | fault.value << 32)
    case .portIO(let access):
      return NormalizedExit(
        kind: "portIO", word0: UInt64(access.port), word1: access.isWrite ? 1 : 0,
        word2: UInt64(access.width), word3: UInt64(access.register), word4: access.value)
    case .hypercall(let immediate):
      return NormalizedExit(kind: "hypercall", word0: UInt64(immediate))
    case .systemRegister(let id, let isWrite, let register):
      return NormalizedExit(
        kind: "systemRegister", word0: UInt64(id), word1: isWrite ? 1 : 0,
        word2: UInt64(register))
    case .waitForInterrupt: return NormalizedExit(kind: "waitForInterrupt")
    case .exception(let exception):
      var which: UInt64
      switch exception {
      case .undefinedInstruction: which = 0
      case .misalignedProgramCounter: which = 1
      case .unprotectedAccess: which = 2
      }
      return NormalizedExit(kind: "exception", word0: which)
    case .breakpoint: return NormalizedExit(kind: "breakpoint")
    case .shutdown: return NormalizedExit(kind: "shutdown")
    case .reset: return NormalizedExit(kind: "reset")
    case .canceled: return NormalizedExit(kind: "canceled")
    case .hostInterrupt: return NormalizedExit(kind: "hostInterrupt")
    case .budget: return NormalizedExit(kind: "budget")
    case .nestedEntry: return NormalizedExit(kind: "nestedEntry")
    case .maintenance: return NormalizedExit(kind: "maintenance")
    }
  }

  private func normalized(_ exit: HostedGuestExit) -> NormalizedExit {
    switch exit {
    case .stageTwoFault(let fault):
      let operation: UInt64
      if fault.access == .read {
        operation = 0
      } else if fault.access == .write {
        operation = 1
      } else {
        operation = 2
      }
      return NormalizedExit(
        kind: "memoryFault", word0: fault.address, word1: operation,
        word2: fault.isPermission ? 1 : 0, word3: UInt64(fault.width),
        word4: UInt64(fault.register) | fault.value << 32)
    case .portIO(let access):
      return NormalizedExit(
        kind: "portIO", word0: UInt64(access.port), word1: access.isWrite ? 1 : 0,
        word2: UInt64(access.width), word3: UInt64(access.register), word4: access.value)
    case .hypercall(let immediate):
      return NormalizedExit(kind: "hypercall", word0: UInt64(immediate))
    case .systemRegister(let id, let isWrite, let register):
      return NormalizedExit(
        kind: "systemRegister", word0: UInt64(id), word1: isWrite ? 1 : 0,
        word2: UInt64(register))
    case .waitForInterrupt: return NormalizedExit(kind: "waitForInterrupt")
    case .exception(let exception):
      var which: UInt64
      switch exception {
      case .undefinedInstruction: which = 0
      case .misalignedProgramCounter: which = 1
      case .unprotectedAccess: which = 2
      }
      return NormalizedExit(kind: "exception", word0: which)
    case .breakpoint: return NormalizedExit(kind: "breakpoint")
    case .shutdown: return NormalizedExit(kind: "shutdown")
    case .reset: return NormalizedExit(kind: "reset")
    case .canceled: return NormalizedExit(kind: "canceled")
    case .hostInterrupt: return NormalizedExit(kind: "hostInterrupt")
    case .budget: return NormalizedExit(kind: "budget")
    case .nestedEntry: return NormalizedExit(kind: "nestedEntry")
    case .maintenance: return NormalizedExit(kind: "maintenance")
    }
  }

  private func hostedInstruction(_ instruction: TVISAInstruction) -> HostedGuestInstruction {
    switch instruction {
    case .move(let register, let value): return .move(register: register, value: value)
    case .add(let register, let value): return .add(register: register, value: value)
    case .load(let register, let base, let offset, let width):
      return .load(register: register, base: base, offset: offset, width: width)
    case .store(let register, let base, let offset, let width):
      return .store(register: register, base: base, offset: offset, width: width)
    case .branch(let to): return .branch(to: to)
    case .branchIfNotZero(let register, let to): return .branchIfNotZero(register: register, to: to)
    case .hypercall(let immediate): return .hypercall(immediate)
    case .readSystemRegister(let id, let register):
      return .readSystemRegister(id: id, register: register)
    case .writeSystemRegister(let id, let register):
      return .writeSystemRegister(id: id, register: register)
    case .waitForInterrupt: return .waitForInterrupt
    case .readCounter(let register): return .readCounter(register: register)
    case .maskInterrupts: return .maskInterrupts
    case .unmaskInterrupts: return .unmaskInterrupts
    case .setInterruptVector(let address): return .setInterruptVector(address)
    case .acknowledgeInterrupt(let register): return .acknowledgeInterrupt(register: register)
    case .endInterrupt(let register): return .endInterrupt(register: register)
    case .returnFromInterrupt: return .returnFromInterrupt
    case .breakpoint: return .breakpoint
    case .shutdown: return .shutdown
    case .reset: return .reset
    case .sampleBuffers(let register): return .sampleBuffers(register: register)
    case .samplePredictor(let register): return .samplePredictor(register: register)
    case .attest(let challenge, let report): return .attest(challenge: challenge, report: report)
    case .enterGuest: return .enterGuest
    case .readPort(let port, let register, let width):
      return .readPort(port: port, register: register, width: width)
    case .writePort(let port, let register, let width):
      return .writePort(port: port, register: register, width: width)
    }
  }

  /// Runs the program on the hosted hardware model with the identity
  /// stage-two layout the interpreted side uses.
  private func runHosted(
    _ program: [TVISAInstruction],
    budget: UInt64 = .max,
    configure: (HostedGuestCPU) -> Void = { _ in }
  ) throws -> Outcome {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, nested: false))
    // Sixteen kibibytes satisfies the host-page alignment of every host.
    let memory = UnsafeMutableRawPointer.allocate(
      byteCount: memorySize, alignment: 16384)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: memorySize)
    HostedGuestInstruction.assemble(
      program.map(hostedInstruction), into: memory.advanced(by: Int(codeAddress)))
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(
        0, host: memory, pageCount: Int(mappedLimit) / space.pageBytes,
        access: [.read, .write, .execute]))
    let cpu = HostedGuestCPU()
    XCTAssertTrue(cpu.setProgramCounter(codeAddress))
    configure(cpu)
    let entered = try XCTUnwrap(
      machine.run(cpu: 0) { unit.enter(cpu, space: space, identifier: 1, instructionBudget: budget) })
    let exit = try XCTUnwrap(entered, "the hardware refused the entry")
    var registers = [UInt64](repeating: 0, count: HostedGuestCPU.registerCount)
    for index in 0..<HostedGuestCPU.registerCount {
      registers[index] = try XCTUnwrap(cpu.register(index))
    }
    let data = (0..<256).map { memory.load(fromByteOffset: Int(dataAddress) + $0, as: UInt8.self) }
    return Outcome(
      exit: normalized(exit), registers: registers,
      pc: try XCTUnwrap(cpu.programCounter),
      executed: try XCTUnwrap(cpu.instructionCount), data: data)
  }

  /// Runs the same program through the nested engine's interpreter over the
  /// same identity layout.
  private func runInterpreted(
    _ program: [TVISAInstruction],
    rawBytes: [(address: UInt64, bytes: [UInt8])] = [],
    budget: UInt64 = .max,
    configure: (inout TVISAGuestState) -> Void = { _ in }
  ) -> Outcome {
    let memory = FlatMemory(size: memorySize)
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0, host: 0, length: mappedLimit)
    var state = TVISAGuestState()
    state.pc = codeAddress
    configure(&state)
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    for (index, instruction) in program.enumerated() {
      memory.writeInstruction(codeAddress + UInt64(index * TVISAInstruction.byteCount), instruction)
    }
    for raw in rawBytes { memory.writeBytes(raw.address, raw.bytes) }
    let bus = NestedTranslatedMemoryBus(
      mode: .direct, memory: memory, stage2: stage2, privilege: .supervisor)
    let exit = interpreter.run(
      state: &state, memory: bus, hardware: &hardware, instructionBudget: budget)
    var registers = [UInt64](repeating: 0, count: TVISAInstruction.registerCount)
    for index in 0..<TVISAInstruction.registerCount { registers[index] = state.registers[index] }
    let data = (0..<256).map { memory.bytes[Int(dataAddress) + $0] }
    return Outcome(
      exit: normalized(exit), registers: registers, pc: state.pc,
      executed: state.executed, data: data)
  }

  private func compare(
    _ program: [TVISAInstruction],
    rawBytes: [(address: UInt64, bytes: [UInt8])] = [],
    budget: UInt64 = .max,
    configureHosted: (HostedGuestCPU) -> Void = { _ in },
    configureNested: (inout TVISAGuestState) -> Void = { _ in },
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let hosted = try runHosted(program, budget: budget, configure: configureHosted)
    let interpreted = runInterpreted(
      program, rawBytes: rawBytes, budget: budget, configure: configureNested)
    XCTAssertEqual(interpreted.exit, hosted.exit, "exit", file: file, line: line)
    XCTAssertEqual(interpreted.registers, hosted.registers, "registers", file: file, line: line)
    XCTAssertEqual(interpreted.pc, hosted.pc, "program counter", file: file, line: line)
    XCTAssertEqual(interpreted.executed, hosted.executed, "instruction count", file: file, line: line)
    XCTAssertEqual(interpreted.data, hosted.data, "data memory", file: file, line: line)
  }

  func testScalarMemoryArithmeticAndHypercallAgree() throws {
    try compare([
      .move(register: 1, value: 0x1122_3344_5566_7788),
      .move(register: 2, value: dataAddress),
      .store(register: 1, base: 2, offset: 0, width: 8),
      .move(register: 3, value: 0xA5A5_5A5A),
      .store(register: 3, base: 2, offset: 8, width: 2),
      .load(register: 4, base: 2, offset: 0, width: 8),
      .load(register: 5, base: 2, offset: 8, width: 2),
      .add(register: 4, value: 1),
      .move(register: 6, value: 0x1FF),
      .store(register: 6, base: 2, offset: 16, width: 1),
      .load(register: 7, base: 2, offset: 16, width: 1),
      .load(register: 8, base: 2, offset: 24, width: 4),
      .hypercall(7),
    ])
  }

  func testBranchesLoopsAndShutdownAgree() throws {
    let loop = codeAddress + UInt64(2 * TVISAInstruction.byteCount)
    try compare([
      .move(register: 1, value: 64),
      .move(register: 2, value: 0),
      // The loop body: r2 accumulates three per iteration.
      .add(register: 2, value: 3),
      .add(register: 1, value: UInt64(bitPattern: -1)),
      .branchIfNotZero(register: 1, to: loop),
      .move(register: 3, value: 0xdead),
      .shutdown,
    ])
  }

  func testInterruptEntryAcknowledgeEndAndReturnAgree() throws {
    let handler = codeAddress + UInt64(6 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        // The interrupt enters before this instruction; the handler returns
        // to it.
        .move(register: 5, value: 1),
        .move(register: 6, value: 2),
        .hypercall(0),
        .breakpoint,
        // The handler.
        .acknowledgeInterrupt(register: 8),
        .endInterrupt(register: 8),
        .returnFromInterrupt,
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
      })
  }

  func testMaintenanceExitAgreesWhenLastInterruptEnds() throws {
    let handler = codeAddress + UInt64(5 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .move(register: 5, value: 1),
        .hypercall(0),
        .breakpoint,
        // The handler.
        .acknowledgeInterrupt(register: 8),
        .endInterrupt(register: 8),
        .returnFromInterrupt,
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
        XCTAssertTrue(cpu.setMaintenanceExit(true))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
        state.maintenanceRequested = true
      })
  }

  func testWaitForInterruptAgrees() throws {
    try compare([
      .move(register: 1, value: 9),
      .waitForInterrupt,
    ])
  }

  func testUndefinedInstructionAgrees() throws {
    // An encoding whose high word operand bits name no instruction: opcode
    // zero is unassigned.
    try compare(
      [],
      rawBytes: [(address: codeAddress, bytes: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])])
  }

  func testMisalignedProgramCounterAgrees() throws {
    try compare([
      .branch(to: codeAddress + 8)
    ])
  }

  func testInstructionBudgetIsExact() throws {
    try compare(
      [
        .branch(to: codeAddress)
      ], budget: 100)
  }

  func testStageTwoLoadFaultShapeAgrees() throws {
    // The hole begins at the mapped limit; a load there faults missing.
    try compare([
      .move(register: 1, value: 0x70000),
      .load(register: 4, base: 1, offset: 0, width: 8),
      .hypercall(0),
    ])
  }

  func testStageTwoStoreFaultWritesNothingOnEitherSide() throws {
    try compare([
      .move(register: 1, value: 0x70000),
      .move(register: 2, value: 0xFFFF),
      .store(register: 2, base: 1, offset: 0, width: 8),
      .hypercall(0),
    ])
  }

  func testSystemRegisterExitAgrees() throws {
    try compare([
      .move(register: 1, value: 77),
      .writeSystemRegister(id: 500, register: 1),
    ])
  }

  func testResetAndBreakpointsAgree() throws {
    try compare([.reset])
    try compare([.breakpoint])
  }
}
