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
    rawBytes: [(address: UInt64, bytes: [UInt8])] = [],
    protections: [(address: UInt64, bytes: UInt64, access: HostedGuestAccess)] = [],
    portIO: Bool = false,
    budget: UInt64 = .max,
    configure: (HostedGuestCPU) -> Void = { _ in }
  ) throws -> Outcome {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(
      HostedVirtualizationUnit(machine: machine, nested: false, portIO: portIO))
    // Sixteen kibibytes satisfies the host-page alignment of every host.
    let memory = UnsafeMutableRawPointer.allocate(
      byteCount: memorySize, alignment: 16384)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: memorySize)
    for raw in rawBytes {
      for (index, byte) in raw.bytes.enumerated() {
        memory.storeBytes(of: byte, toByteOffset: Int(raw.address) + index, as: UInt8.self)
      }
    }
    HostedGuestInstruction.assemble(
      program.map(hostedInstruction), into: memory.advanced(by: Int(codeAddress)))
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(
        0, host: memory, pageCount: Int(mappedLimit) / space.pageBytes,
        access: [.read, .write, .execute]))
    for protection in protections {
      XCTAssertTrue(
        space.protect(
          protection.address, pageCount: Int(protection.bytes) / space.pageBytes,
          access: protection.access))
    }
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
    let data = Array(
      UnsafeBufferPointer(start: memory.assumingMemoryBound(to: UInt8.self), count: memorySize))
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
    protections: [(address: UInt64, bytes: UInt64, access: HostedGuestAccess)] = [],
    portIO: Bool = false,
    budget: UInt64 = .max,
    configure: (inout TVISAGuestState) -> Void = { _ in }
  ) -> Outcome {
    let memory = FlatMemory(size: memorySize)
    var stage2 = FlatStage2()
    stage2.map(intermediate: 0, host: 0, length: mappedLimit)
    for protection in protections {
      var access = NestedPermissions()
      if protection.access.contains(.read) { access.insert(.read) }
      if protection.access.contains(.write) { access.insert(.write) }
      if protection.access.contains(.execute) { access.insert(.execute) }
      var page = protection.address
      let end = protection.address + protection.bytes
      while page < end {
        if let entry = stage2.entries[page / stage2.pageBytes] {
          stage2.entries[page / stage2.pageBytes] = (host: entry.host, permissions: access)
        }
        page += stage2.pageBytes
      }
    }
    var state = TVISAGuestState()
    state.pc = codeAddress
    configure(&state)
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter(hasPortIO: portIO)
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
    return Outcome(
      exit: normalized(exit), registers: registers, pc: state.pc,
      executed: state.executed, data: memory.bytes)
  }

  private func compare(
    _ program: [TVISAInstruction],
    rawBytes: [(address: UInt64, bytes: [UInt8])] = [],
    protections: [(address: UInt64, bytes: UInt64, access: HostedGuestAccess)] = [],
    portIO: Bool = false,
    budget: UInt64 = .max,
    configureHosted: (HostedGuestCPU) -> Void = { _ in },
    configureNested: (inout TVISAGuestState) -> Void = { _ in },
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let hosted = try runHosted(
      program, rawBytes: rawBytes, protections: protections, portIO: portIO,
      budget: budget, configure: configureHosted)
    let interpreted = runInterpreted(
      program, rawBytes: rawBytes, protections: protections, portIO: portIO,
      budget: budget, configure: configureNested)
    XCTAssertEqual(interpreted.exit, hosted.exit, "exit", file: file, line: line)
    XCTAssertEqual(interpreted.registers, hosted.registers, "registers", file: file, line: line)
    XCTAssertEqual(interpreted.pc, hosted.pc, "program counter", file: file, line: line)
    XCTAssertEqual(interpreted.executed, hosted.executed, "instruction count", file: file, line: line)
    XCTAssertEqual(interpreted.data, hosted.data, "machine memory", file: file, line: line)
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

  /// The machine is whole memory on both sides: a page-crossing load inside
  /// the mapped region reassembles little-endian bytes across the boundary,
  /// with the staged initial bytes identical on the hardware and the
  /// interpreter.
  func testPageCrossingLoadReassemblesBytesOnBothSides() throws {
    try compare(
      [
        .move(register: 1, value: 0x4FFC),
        .load(register: 2, base: 1, offset: 0, width: 8),
        .move(register: 3, value: dataAddress),
        .store(register: 2, base: 3, offset: 0, width: 8),
        .hypercall(0),
      ],
      rawBytes: [(address: 0x4FFC, bytes: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])])
  }

  /// A store whose bytes cross into an unmapped page is a fault and writes
  /// no byte, including the bytes of the mapped first page.
  func testCrossingStoreIntoUnmappedMemoryWritesNothingOnBothSides() throws {
    try compare([
      .move(register: 1, value: 0x5FFFC),
      .move(register: 2, value: UInt64.max),
      .store(register: 2, base: 1, offset: 0, width: 8),
      .hypercall(0),
    ])
  }

  func testCrossingLoadIntoUnmappedMemoryFaultsOnBothSides() throws {
    try compare([
      .move(register: 1, value: 0x5FFFC),
      .load(register: 2, base: 1, offset: 0, width: 8),
      .hypercall(0),
    ])
  }

  /// The fault's width, register and stored-value detail is part of the
  /// exit shape at every access width.
  func testNarrowFaultShapeAgrees() throws {
    for width in [1, 2, 4] {
      try compare([
        .move(register: 1, value: 0x70000),
        .move(register: 9, value: 0xABCD),
        .load(register: 9, base: 1, offset: 0, width: width),
        .hypercall(0),
      ])
      try compare([
        .move(register: 1, value: 0x70000),
        .move(register: 9, value: 0xABCD),
        .store(register: 9, base: 1, offset: 0, width: width),
        .hypercall(0),
      ])
    }
  }

  func testStoreToReadOnlyMemoryIsAPermissionFaultWritingNothing() throws {
    try compare(
      [
        .move(register: 1, value: dataAddress),
        .move(register: 2, value: UInt64.max),
        .store(register: 2, base: 1, offset: 0, width: 8),
        .hypercall(0),
      ],
      protections: [(address: dataAddress, bytes: 0x4000, access: [.read])])
  }

  func testLoadFromWriteOnlyMemoryIsAPermissionFault() throws {
    try compare(
      [
        .move(register: 1, value: dataAddress),
        .load(register: 2, base: 1, offset: 0, width: 8),
        .hypercall(0),
      ],
      protections: [(address: dataAddress, bytes: 0x4000, access: [.write])])
  }

  /// Fetching an instruction from a page without execute permission is the
  /// execute fault, never a decode of its bytes.
  func testExecutionFromNonExecutableMemoryIsAnExecuteFault() throws {
    try compare(
      [.branch(to: dataAddress)],
      protections: [(address: dataAddress, bytes: 0x4000, access: [.read, .write])])
  }

  func testLoadWidthsZeroExtendOnBothSides() throws {
    try compare(
      [
        .move(register: 1, value: dataAddress),
        .load(register: 2, base: 1, offset: 0, width: 1),
        .load(register: 3, base: 1, offset: 0, width: 2),
        .load(register: 4, base: 1, offset: 0, width: 4),
        .hypercall(0),
      ],
      rawBytes: [
        (address: dataAddress, bytes: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
      ])
  }

  func testUnalignedAccessWithinOnePageAgrees() throws {
    try compare([
      .move(register: 1, value: dataAddress),
      .move(register: 2, value: 0xDEAD_BEEF),
      .store(register: 2, base: 1, offset: 3, width: 4),
      .load(register: 3, base: 1, offset: 3, width: 4),
      .hypercall(0),
    ])
  }

  func testWritePortExitMasksTheValueToItsWidth() throws {
    try compare(
      [
        .move(register: 3, value: 0x1FF),
        .writePort(port: 0x42, register: 3, width: 1),
      ], portIO: true)
    try compare(
      [
        .move(register: 3, value: 0x1_FFFF),
        .writePort(port: 0x43, register: 3, width: 2),
      ], portIO: true)
    try compare(
      [
        .move(register: 3, value: 0x1_FFFF_FFFF),
        .writePort(port: 0x44, register: 3, width: 4),
      ], portIO: true)
  }

  func testReadPortExitShapeAgrees() throws {
    try compare(
      [.readPort(port: 0x1234, register: 5, width: 4)],
      portIO: true)
  }

  /// Neither implementation offers port instructions on a machine without
  /// port I/O: they are the undefined-instruction exception, not an exit.
  func testPortInstructionsAreUndefinedWithoutPortSupport() throws {
    try compare([.writePort(port: 1, register: 1, width: 4)])
    try compare([.readPort(port: 1, register: 1, width: 4)])
  }

  func testAcknowledgeWithoutAnInterruptIsSpuriousOnBothSides() throws {
    try compare([
      .acknowledgeInterrupt(register: 4),
      .hypercall(0),
    ])
  }

  func testEndInterruptWithoutAMatchingActiveInterruptIsANoop() throws {
    try compare([
      .move(register: 4, value: 77),
      .endInterrupt(register: 4),
      .hypercall(0),
    ])
  }

  /// With several list registers pending the architectural scan order decides
  /// which interrupt an acknowledgement takes first, and a second pending
  /// interrupt vectors again only after the handler returns.
  func testMultiplePendingInterruptsVectorInOrderOnBothSides() throws {
    let handler = codeAddress + UInt64(6 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .move(register: 5, value: 1),
        .hypercall(0),
        .breakpoint,
        .breakpoint,
        // The handler: acknowledge, end and return. Entered once per
        // pending interrupt; the first acknowledgement's register shows
        // which one the architecture serves first.
        .acknowledgeInterrupt(register: 8),
        .endInterrupt(register: 8),
        .returnFromInterrupt,
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
        XCTAssertTrue(cpu.setListRegister(2, .pending(17)))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
        state.listRegisters[2] = .pending(17)
      })
  }

  /// With the interrupt unmasked the pending interrupt vectors before the
  /// wait instruction itself: the handler runs first and the wait, reached
  /// with nothing left pending, is the exit on both sides.
  func testWaitWithAPendingInterruptDoesNotStopOnEitherSide() throws {
    let handler = codeAddress + UInt64(5 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .waitForInterrupt,
        .hypercall(0),
        .breakpoint,
        // The handler.
        .acknowledgeInterrupt(register: 8),
        .endInterrupt(register: 8),
        .returnFromInterrupt,
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(1, .pending(42)))
      },
      configureNested: { state in
        state.listRegisters[1] = .pending(42)
      })
  }

  /// Interrupt entry masks further interrupts: a second interrupt pending
  /// while the handler runs cannot vector until the return restores the
  /// outer mask state, even though the handler itself never re-enables them.
  func testInterruptsDoNotNestInsideAHandlerOnEitherSide() throws {
    let handler = codeAddress + UInt64(6 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .move(register: 5, value: 1),
        .hypercall(0),
        .breakpoint,
        .breakpoint,
        // The handler. While it runs the second pending interrupt must not
        // vector; after the return it does, and the second pass reads it.
        .acknowledgeInterrupt(register: 8),
        .endInterrupt(register: 8),
        .returnFromInterrupt,
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
        XCTAssertTrue(cpu.setListRegister(1, .pending(9)))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
        state.listRegisters[1] = .pending(9)
      })
  }

  /// Maintenance is the empty-file event: ending one interrupt while a
  /// second is still active or pending raises no maintenance exit.
  func testNoMaintenanceWhileListRegistersRemainOnEitherSide() throws {
    let handler = codeAddress + UInt64(5 * TVISAInstruction.byteCount)
    try compare(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .move(register: 5, value: 1),
        .hypercall(3),
        .breakpoint,
        // The handler acknowledges both but ends only the first: the list
        // registers are not empty, so no maintenance exit may form and the
        // handler's own hypercall, not a maintenance exit, stops the run.
        .acknowledgeInterrupt(register: 8),
        .acknowledgeInterrupt(register: 9),
        .endInterrupt(register: 8),
        .hypercall(7),
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
        XCTAssertTrue(cpu.setListRegister(1, .pending(9)))
        XCTAssertTrue(cpu.setMaintenanceExit(true))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
        state.listRegisters[1] = .pending(9)
        state.maintenanceRequested = true
      })
  }

  /// The wait itself observes the pending interrupt even while delivery is
  /// masked: it completes as a no-op instead of stopping the vCPU, and the
  /// interrupt stays pending in its list register.
  func testWaitCompletesWhenAnInterruptIsPendingAndMasked() throws {
    try compare(
      [
        .setInterruptVector(codeAddress),
        .waitForInterrupt,
        .hypercall(0),
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(1, .pending(42)))
      },
      configureNested: { state in
        state.listRegisters[1] = .pending(42)
      })
  }

  /// A masked pending interrupt never vectors; the program runs straight
  /// through and the machine state agrees in full.
  func testMaskedInterruptNeverVectorsOnEitherSide() throws {
    try compare(
      [
        .move(register: 5, value: 1),
        .move(register: 6, value: 2),
        .hypercall(0),
      ],
      configureHosted: { cpu in
        XCTAssertTrue(cpu.setListRegister(0, .pending(42)))
      },
      configureNested: { state in
        state.listRegisters[0] = .pending(42)
      })
  }

  /// Neither side admits `enterGuest` on a machine without nested
  /// virtualization: it is the undefined-instruction exception, not an entry.
  func testEnterGuestIsUndefinedWithoutNestedSupport() throws {
    try compare([.enterGuest])
  }

  /// A read system-register exit carries its direction and register in the
  /// same shape as a write.
  func testSystemRegisterReadExitAgrees() throws {
    try compare([
      .readSystemRegister(id: 500, register: 1)
    ])
  }
}
