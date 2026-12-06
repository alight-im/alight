/// One instruction of Tarwin's virtual instruction-set architecture used by
/// hosted and conformance guests.
///
/// The encoding is exact: every instruction is two little-endian 64-bit
/// words. In the first word bits 0...7 are the opcode, bits 8...15 operand A,
/// bits 16...23 operand B, bits 24...31 operand C, and bits 32...63 are zero.
/// Operand bytes that an instruction does not use are still part of the
/// encoding and are accepted when they name existing registers; this mirrors
/// the hardware contract rather than treating them as reserved opcode bits.
public enum TVISAInstruction: Equatable, Sendable {
  case move(register: Int, value: UInt64)
  case add(register: Int, value: UInt64)
  case load(register: Int, base: Int, offset: UInt64, width: Int)
  case store(register: Int, base: Int, offset: UInt64, width: Int)
  case branch(to: UInt64)
  case branchIfNotZero(register: Int, to: UInt64)
  case hypercall(UInt16)
  case readSystemRegister(id: UInt32, register: Int)
  case writeSystemRegister(id: UInt32, register: Int)
  case waitForInterrupt
  case readCounter(register: Int)
  case maskInterrupts
  case unmaskInterrupts
  case setInterruptVector(UInt64)
  case acknowledgeInterrupt(register: Int)
  case endInterrupt(register: Int)
  case returnFromInterrupt
  case breakpoint
  case shutdown
  case reset
  case sampleBuffers(register: Int)
  case samplePredictor(register: Int)
  case attest(challenge: Int, report: Int)
  case enterGuest
  case readPort(port: UInt16, register: Int, width: Int)
  case writePort(port: UInt16, register: Int, width: Int)

  public static let byteCount = 16
  public static let registerCount = 31

  public var encoded: (UInt64, UInt64) {
    func word(_ opcode: UInt64, _ a: Int = 0, _ b: Int = 0, _ c: UInt64 = 0) -> UInt64 {
      opcode | UInt64(UInt8(truncatingIfNeeded: a)) << 8
        | UInt64(UInt8(truncatingIfNeeded: b)) << 16 | c << 24
    }
    switch self {
    case .move(let register, let value): return (word(1, register), value)
    case .add(let register, let value): return (word(2, register), value)
    case .load(let register, let base, let offset, let width):
      return (word(3, register, base, UInt64(UInt8(truncatingIfNeeded: width))), offset)
    case .store(let register, let base, let offset, let width):
      return (word(4, register, base, UInt64(UInt8(truncatingIfNeeded: width))), offset)
    case .branch(let to): return (word(5), to)
    case .branchIfNotZero(let register, let to): return (word(6, register), to)
    case .hypercall(let immediate): return (word(7), UInt64(immediate))
    case .readSystemRegister(let id, let register): return (word(8, register), UInt64(id))
    case .writeSystemRegister(let id, let register): return (word(9, register), UInt64(id))
    case .waitForInterrupt: return (word(10), 0)
    case .readCounter(let register): return (word(11, register), 0)
    case .maskInterrupts: return (word(12), 0)
    case .unmaskInterrupts: return (word(13), 0)
    case .setInterruptVector(let address): return (word(14), address)
    case .acknowledgeInterrupt(let register): return (word(15, register), 0)
    case .endInterrupt(let register): return (word(16, register), 0)
    case .returnFromInterrupt: return (word(17), 0)
    case .breakpoint: return (word(18), 0)
    case .shutdown: return (word(19), 0)
    case .reset: return (word(20), 0)
    case .sampleBuffers(let register): return (word(21, register), 0)
    case .samplePredictor(let register): return (word(22, register), 0)
    case .attest(let challenge, let report): return (word(23, challenge, report), 0)
    case .enterGuest: return (word(24), 0)
    case .readPort(let port, let register, let width):
      return (word(25, register), UInt64(port) | UInt64(width) << 16)
    case .writePort(let port, let register, let width):
      return (word(26, register), UInt64(port) | UInt64(width) << 16)
    }
  }

  /// Decodes one instruction, or nil when the bytes are no instruction.
  public init?(_ first: UInt64, _ second: UInt64) {
    let a = Int((first >> 8) & 0xff)
    let b = Int((first >> 16) & 0xff)
    let c = Int((first >> 24) & 0xff)
    guard first >> 32 == 0, a < Self.registerCount, b < Self.registerCount,
      c < Self.registerCount
    else { return nil }
    let opcode = first & 0xff
    switch opcode {
    case 1: self = .move(register: a, value: second)
    case 2: self = .add(register: a, value: second)
    case 3, 4:
      guard c == 1 || c == 2 || c == 4 || c == 8 else { return nil }
      self = opcode == 3
        ? .load(register: a, base: b, offset: second, width: c)
        : .store(register: a, base: b, offset: second, width: c)
    case 5: self = .branch(to: second)
    case 6: self = .branchIfNotZero(register: a, to: second)
    case 7:
      guard second <= UInt64(UInt16.max) else { return nil }
      self = .hypercall(UInt16(second))
    case 8, 9:
      guard second <= UInt64(UInt32.max) else { return nil }
      self = opcode == 8
        ? .readSystemRegister(id: UInt32(second), register: a)
        : .writeSystemRegister(id: UInt32(second), register: a)
    case 10: self = .waitForInterrupt
    case 11: self = .readCounter(register: a)
    case 12: self = .maskInterrupts
    case 13: self = .unmaskInterrupts
    case 14: self = .setInterruptVector(second)
    case 15: self = .acknowledgeInterrupt(register: a)
    case 16: self = .endInterrupt(register: a)
    case 17: self = .returnFromInterrupt
    case 18: self = .breakpoint
    case 19: self = .shutdown
    case 20: self = .reset
    case 21: self = .sampleBuffers(register: a)
    case 22: self = .samplePredictor(register: a)
    case 23: self = .attest(challenge: a, report: b)
    case 24: self = .enterGuest
    case 25, 26:
      let width = Int((second >> 16) & 0xff)
      guard second >> 24 == 0, width == 1 || width == 2 || width == 4 else { return nil }
      self = opcode == 25
        ? .readPort(port: UInt16(truncatingIfNeeded: second), register: a, width: width)
        : .writePort(port: UInt16(truncatingIfNeeded: second), register: a, width: width)
    default: return nil
    }
  }

  /// Writes instructions in their exact memory representation.
  public static func assemble(
    _ instructions: [TVISAInstruction], into memory: UnsafeMutableRawPointer
  ) {
    for (index, instruction) in instructions.enumerated() {
      let (first, second) = instruction.encoded
      memory.storeBytes(of: first.littleEndian, toByteOffset: index * byteCount, as: UInt64.self)
      memory.storeBytes(of: second.littleEndian, toByteOffset: index * byteCount + 8, as: UInt64.self)
    }
  }
}

public enum TVISAListRegister: UInt64, Sendable {
  case empty = 0
  case pending = 1
  case active = 2
}

/// The architectural interrupt state of one list register.
public enum TVISAListRegisterState: Equatable, Sendable {
  case empty
  case pending(UInt32)
  case active(UInt32)

  var isPending: Bool {
    if case .pending = self { return true }
    return false
  }
}

/// The complete non-confidential architectural state the TVISA instruction
/// interpreter owns. Interrupt files and machine-wide predictor/buffer state
/// belong to the hardware port supplied to a run.
public struct TVISAGuestState: Equatable, Sendable {
  public var registers: InlineArray<31, UInt64>
  public var pc: UInt64
  public var interruptsMasked: Bool
  public var interruptVector: UInt64
  public var linkPC: UInt64
  public var linkInterruptsMasked: Bool
  public var counterOffset: UInt64
  public var counterScale: UInt64
  public var maintenanceRequested: Bool
  public var executed: UInt64
  public var listRegisters: InlineArray<4, TVISAListRegisterState>

  public init() {
    registers = InlineArray(repeating: 0)
    listRegisters = InlineArray(repeating: .empty)
    pc = 0
    interruptsMasked = true
    interruptVector = 0
    linkPC = 0
    linkInterruptsMasked = true
    counterOffset = 0
    counterScale = 1 << 32
    maintenanceRequested = false
    executed = 0
  }

  public static let spuriousInterrupt: UInt64 = 1023

  public var hasPendingListInterrupt: Bool {
    for index in listRegisters.indices where listRegisters[index].isPending { return true }
    return false
  }

  public var listRegistersEmpty: Bool {
    for index in listRegisters.indices where listRegisters[index] != .empty { return false }
    return true
  }

  public static func == (lhs: TVISAGuestState, rhs: TVISAGuestState) -> Bool {
    guard lhs.pc == rhs.pc,
      lhs.interruptsMasked == rhs.interruptsMasked,
      lhs.interruptVector == rhs.interruptVector,
      lhs.linkPC == rhs.linkPC,
      lhs.linkInterruptsMasked == rhs.linkInterruptsMasked,
      lhs.counterOffset == rhs.counterOffset,
      lhs.counterScale == rhs.counterScale,
      lhs.maintenanceRequested == rhs.maintenanceRequested,
      lhs.executed == rhs.executed
    else { return false }
    for index in 0..<TVISAInstruction.registerCount
      where lhs.registers[index] != rhs.registers[index]
    { return false }
    for index in 0..<4 where lhs.listRegisters[index] != rhs.listRegisters[index] {
      return false
    }
    return true
  }

  /// Skips the instruction the program counter names. In a confidential
  /// guest the hardware port narrows when this is allowed; the architectural
  /// operation itself is exactly one wrapping instruction-width advance.
  public mutating func skipInstruction() {
    pc &+= UInt64(TVISAInstruction.byteCount)
  }
}

public enum TVISAGuestException: Equatable, Sendable {
  case undefinedInstruction
  case misalignedProgramCounter
  case unprotectedAccess
}

public struct TVISAMemoryFault: Error, Equatable, Sendable {
  public let address: UInt64
  public let operation: NestedMemoryOperation
  public let isPermission: Bool
  public let width: Int
  public let register: Int
  public let value: UInt64
  public let cause: NestedFault

  public init(
    address: UInt64, operation: NestedMemoryOperation, isPermission: Bool,
    width: Int, register: Int, value: UInt64, cause: NestedFault
  ) {
    self.address = address
    self.operation = operation
    self.isPermission = isPermission
    self.width = width
    self.register = register
    self.value = value
    self.cause = cause
  }
}

public struct TVISAPortAccess: Equatable, Sendable {
  public let port: UInt16
  public let isWrite: Bool
  public let width: Int
  public let register: Int
  public let value: UInt64

  public init(port: UInt16, isWrite: Bool, width: Int, register: Int, value: UInt64) {
    self.port = port
    self.isWrite = isWrite
    self.width = width
    self.register = register
    self.value = value
  }
}

public enum TVISAExit: Equatable, Sendable {
  case memoryFault(TVISAMemoryFault)
  case hypercall(UInt16)
  case systemRegister(id: UInt32, isWrite: Bool, register: Int)
  case portIO(TVISAPortAccess)
  case waitForInterrupt
  case hostInterrupt
  case maintenance
  case exception(TVISAGuestException)
  case breakpoint
  case shutdown
  case reset
  case budget
  case canceled
  case nestedEntry
}

/// The machine-dependent facts an instruction needs. Implementations are the
/// hardware port of the machine running the guest; conformance memory in
/// tests gives deterministic answers. Cancellation follows the run contract:
/// once latched, it wins over any exit the run was otherwise taking.
public protocol TVISAHardware {
  /// Whether this machine combination can produce attestation reports for
  /// the supplied principal. This is machine evidence, not a guest mode bit;
  /// evidence for an ordinary confidential outer guest never by itself
  /// admits the independent nested/confidential hardware combination.
  mutating func supportsConfidentialAttestation(guest: UInt64) -> Bool
  mutating func machineCounter() -> UInt64
  mutating func trainPredictor(guest: UInt64, target: UInt64)
  mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64)
  mutating func sampleBuffers(guest: UInt64) -> UInt64
  mutating func samplePredictor(guest: UInt64) -> UInt64
  mutating func physicalInterruptPending() -> Bool
  mutating func consumeCancelRequest() -> Bool
  mutating func hasFileInterrupt() -> Bool
  mutating func claimFileInterrupt() -> UInt32?
  /// Produce the platform-authenticated report for this exact challenge.
  /// Nil means the principal is not protected by the admitted confidential
  /// combination and is surfaced as an unprotected-access exception.
  mutating func attestationReport(
    guest: UInt64, challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport?
}

extension TVISAHardware {
  public mutating func supportsConfidentialAttestation(guest _: UInt64) -> Bool { false }
  public mutating func attestationReport(
    guest _: UInt64, challenge _: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? { nil }
}

/// The memory interface one TVISA guest access uses. Scalar widths are byte
/// counts, at most sixteen. Loads return the little-endian value in the low
/// bytes; stores supply the low bytes in the same form. An implementation
/// preflights every guest page the access touches before moving any byte, so
/// a faulting store writes nothing; it never performs a partial multi-page
/// access. Attestation uses separate fixed-shape entry points because its
/// 32-byte challenge and 104-byte report are architectural objects rather
/// than scalar little-endian values.
public protocol TVISAMemoryBus {
  func load(address: UInt64, width: Int, operation: NestedMemoryOperation) -> Result<UInt64, TVISAMemoryFault>
  func store(address: UInt64, width: Int, value: UInt64) -> TVISAMemoryFault?
  /// Fixed-shape attestation accesses use the same translation rules as
  /// scalar accesses but stronger publication behaviour. Both resolve every
  /// touched page first; report stores also copy and restore original bytes
  /// around a backing failure so no partial report is visible.
  func loadAttestationChallenge(address: UInt64) -> Result<TVISAAttestationChallenge, TVISAMemoryFault>
  /// Prove the whole report destination before platform evidence is
  /// generated. This ordering keeps an unattestable memory access from
  /// consuming or depending on attestation hardware state.
  func validateAttestationReportDestination(address: UInt64) -> TVISAMemoryFault?
  func storeAttestationReport(address: UInt64, report: TVISAAttestationReport) -> TVISAMemoryFault?
}

/// The exact world-switch and instruction semantics of the TVISA subset
/// relevant to nested virtualization. Confidential attestation is admitted
/// only when the hardware port supplies the nested/confidential combination;
/// the instruction remains undefined on ordinary hardware evidence. When it
/// is admitted, challenge collection and report publication are exact
/// fixed-shape private-memory accesses rather than a paravirtual byte copy.
public struct TVISAInterpreter: Sendable {
  public var hasPortIO: Bool
  public var nestedVirtualizationEnabled: Bool

  public init(hasPortIO: Bool = false, nestedVirtualizationEnabled: Bool = false) {
    self.hasPortIO = hasPortIO
    self.nestedVirtualizationEnabled = nestedVirtualizationEnabled
  }

  public static func scaledCounter(_ counter: UInt64, multiplier: UInt64) -> UInt64 {
    let product = counter.multipliedFullWidth(by: multiplier)
    return (product.high &<< 32) | (product.low >> 32)
  }

  private mutating func finish<H: TVISAHardware>(
    _ exit: TVISAExit, hardware: inout H
  ) -> TVISAExit {
    hardware.consumeCancelRequest() ? .canceled : exit
  }

  /// Runs until an exit or exhaustion of the instruction budget. The program
  /// counter remains at the trapping instruction for every instruction exit
  /// except a hypercall and a maintenance exit, which are already behind it.
  public mutating func run<B: TVISAMemoryBus, H: TVISAHardware>(
    state: inout TVISAGuestState,
    memory: B,
    hardware: inout H,
    instructionBudget: UInt64 = .max,
    guestIdentity: UInt64 = 0
  ) -> TVISAExit {
    var remaining = instructionBudget
    while true {
      if hardware.physicalInterruptPending() { return finish(.hostInterrupt, hardware: &hardware) }
      if hardware.consumeCancelRequest() { return .canceled }
      if remaining == 0 { return finish(.budget, hardware: &hardware) }
      if !state.interruptsMasked,
        state.hasPendingListInterrupt || hardware.hasFileInterrupt()
      {
        state.linkPC = state.pc
        state.linkInterruptsMasked = false
        state.interruptsMasked = true
        state.pc = state.interruptVector
      }
      if let exit = step(state: &state, memory: memory, hardware: &hardware, guestIdentity: guestIdentity) {
        return finish(exit, hardware: &hardware)
      }
      state.executed &+= 1
      remaining &-= 1
    }
  }

  /// Executes one instruction. Nil means it completed and the program counter
  /// advanced normally.
  public mutating func step<B: TVISAMemoryBus, H: TVISAHardware>(
    state: inout TVISAGuestState,
    memory: B,
    hardware: inout H,
    guestIdentity: UInt64 = 0
  ) -> TVISAExit? {
    let pc = state.pc
    let size = TVISAInstruction.byteCount
    guard pc & UInt64(size - 1) == 0 else { return .exception(.misalignedProgramCounter) }
    // PC alignment to sixteen puts both instruction words in one guest page,
    // so two aligned word fetches have the same fault boundary as the exact
    // sixteen-byte instruction access: either that page permits execution or
    // no byte is fetched.
    let lowRead = memory.load(address: pc, width: 8, operation: .execute)
    let instruction: TVISAInstruction
    switch lowRead {
    case .failure(let fault):
      return .memoryFault(fetchFault(fault))
    case .success(let low):
      let highRead = memory.load(address: pc &+ 8, width: 8, operation: .execute)
      switch highRead {
      case .failure(let fault): return .memoryFault(fetchFault(fault))
      case .success(let high):
        guard let decoded = TVISAInstruction(low, high) else {
          return .exception(.undefinedInstruction)
        }
        instruction = decoded
      }
    }

    var next = pc &+ UInt64(size)
    switch instruction {
    case .move(let register, let value):
      state.registers[register] = value
    case .add(let register, let value):
      state.registers[register] &+= value
    case .load(let register, let base, let offset, let width):
      let address = state.registers[base] &+ offset
      switch memory.load(address: address, width: width, operation: .read) {
      case .failure(let fault):
        return .memoryFault(enriched(fault, width: width, register: register, value: 0))
      case .success(let value):
        state.registers[register] = value
        hardware.leaveDataInBuffers(value, guest: guestIdentity)
      }
    case .store(let register, let base, let offset, let width):
      let address = state.registers[base] &+ offset
      let mask = width == 8 ? UInt64.max : (UInt64(1) << UInt64(width * 8)) - 1
      let stored = state.registers[register] & mask
      if let fault = memory.store(address: address, width: width, value: stored) {
        return .memoryFault(enriched(fault, width: width, register: register, value: stored))
      }
      hardware.leaveDataInBuffers(stored, guest: guestIdentity)
    case .branch(let to):
      next = to
      hardware.trainPredictor(guest: guestIdentity, target: to)
    case .branchIfNotZero(let register, let to):
      if state.registers[register] != 0 {
        next = to
        hardware.trainPredictor(guest: guestIdentity, target: to)
      }
    case .hypercall(let immediate):
      state.pc = next
      state.executed &+= 1
      return .hypercall(immediate)
    case .readSystemRegister(let id, let register):
      return .systemRegister(id: id, isWrite: false, register: register)
    case .writeSystemRegister(let id, let register):
      return .systemRegister(id: id, isWrite: true, register: register)
    case .waitForInterrupt:
      if !state.hasPendingListInterrupt && !hardware.hasFileInterrupt() {
        return .waitForInterrupt
      }
    case .readCounter(let register):
      let counter = hardware.machineCounter()
      state.registers[register] = Self.scaledCounter(counter, multiplier: state.counterScale)
        &- state.counterOffset
    case .maskInterrupts:
      state.interruptsMasked = true
    case .unmaskInterrupts:
      state.interruptsMasked = false
    case .setInterruptVector(let address):
      state.interruptVector = address
    case .acknowledgeInterrupt(let register):
      var value = TVISAGuestState.spuriousInterrupt
      for index in state.listRegisters.indices {
        if case .pending(let interrupt) = state.listRegisters[index] {
          state.listRegisters[index] = .active(interrupt)
          value = UInt64(interrupt)
          break
        }
      }
      if value == TVISAGuestState.spuriousInterrupt, let interrupt = hardware.claimFileInterrupt() {
        value = UInt64(interrupt)
      }
      state.registers[register] = value
    case .endInterrupt(let register):
      for index in state.listRegisters.indices {
        if case .active(let interrupt) = state.listRegisters[index],
          UInt64(interrupt) == state.registers[register]
        {
          state.listRegisters[index] = .empty
          if state.maintenanceRequested, state.listRegistersEmpty {
            state.pc = next
            state.executed &+= 1
            return .maintenance
          }
          break
        }
      }
    case .returnFromInterrupt:
      next = state.linkPC
      state.interruptsMasked = state.linkInterruptsMasked
    case .breakpoint:
      return .breakpoint
    case .shutdown:
      return .shutdown
    case .reset:
      return .reset
    case .sampleBuffers(let register):
      state.registers[register] = hardware.sampleBuffers(guest: guestIdentity)
    case .samplePredictor(let register):
      state.registers[register] = hardware.samplePredictor(guest: guestIdentity)
    case .attest(let challengeRegister, let reportRegister):
      guard hardware.supportsConfidentialAttestation(guest: guestIdentity) else {
        return .exception(.undefinedInstruction)
      }
      let challengeAddress = state.registers[challengeRegister]
      let reportAddress = state.registers[reportRegister]
      let challenge: TVISAAttestationChallenge
      switch memory.loadAttestationChallenge(address: challengeAddress) {
      case .failure(let fault):
        return .memoryFault(
          enriched(
            fault, width: TVISAAttestationFormat.challengeByteCount,
            register: challengeRegister, value: 0))
      case .success(let value): challenge = value
      }
      if let fault = memory.validateAttestationReportDestination(address: reportAddress) {
        return .memoryFault(
          enriched(
            fault, width: TVISAAttestationFormat.reportByteCount,
            register: reportRegister, value: 0))
      }
      guard let report = hardware.attestationReport(guest: guestIdentity, challenge: challenge)
      else { return .exception(.unprotectedAccess) }
      if let fault = memory.storeAttestationReport(address: reportAddress, report: report) {
        return .memoryFault(
          enriched(
            fault, width: TVISAAttestationFormat.reportByteCount,
            register: reportRegister, value: 0))
      }
    case .enterGuest:
      guard nestedVirtualizationEnabled else { return .exception(.undefinedInstruction) }
      return .nestedEntry
    case .readPort(let port, let register, let width):
      guard hasPortIO else { return .exception(.undefinedInstruction) }
      return .portIO(TVISAPortAccess(port: port, isWrite: false, width: width, register: register, value: 0))
    case .writePort(let port, let register, let width):
      guard hasPortIO else { return .exception(.undefinedInstruction) }
      let value = state.registers[register] & ((UInt64(1) << UInt64(width * 8)) - 1)
      return .portIO(TVISAPortAccess(port: port, isWrite: true, width: width, register: register, value: value))
    }
    state.pc = next
    return nil
  }

  private func fetchFault(_ fault: TVISAMemoryFault) -> TVISAMemoryFault {
    TVISAMemoryFault(
      address: fault.address, operation: .execute, isPermission: fault.isPermission,
      width: 0, register: 0, value: 0, cause: fault.cause)
  }

  private func enriched(
    _ fault: TVISAMemoryFault, width: Int, register: Int, value: UInt64
  ) -> TVISAMemoryFault {
    TVISAMemoryFault(
      address: fault.address, operation: fault.operation, isPermission: fault.isPermission,
      width: width, register: register, value: value, cause: fault.cause)
  }
}
