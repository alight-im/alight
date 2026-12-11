import TarwinSyscall

// §23.3 `VirtualCpu.getRegisters(set)` / `setRegisters(set, values)` beyond
// the integer bank, and how a stopped exit is completed.
//
// Set 0 is the integer registers (IntegerRegisters.swift). Set 1 is the
// program state a VMM needs to start, reset or redirect a vCPU: the program
// counter and the flags word, validated so the guest can never be entered at
// the hypervisor's own privilege. Set 2 is the completion datum of the exit
// the vCPU is stopped on: the value an MMIO load, a port input or a
// system-register read returns. The kernel, which decoded the instruction,
// applies width, sign extension and the target register and steps past the
// instruction at the next `run`; the VMM supplies only the value.

public enum GuestRegisterSet {
  public static let integer: UInt64 = 0
  public static let program: UInt64 = 1
  public static let completion: UInt64 = 2
  public static let programWordCount = 2
  public static let completionWordCount = 1
  /// x64 only (X64SystemState.swift); other architectures refuse it.
  /// Selectors above three are architecture-specific context surfaces:
  /// X64ContextState.swift assigns x64 sets 4 through 6,
  /// RVVectorUnitState.swift assigns the rv64 length-variable set 7, and
  /// ArmScalableVectorState.swift uses the same architecture-specific
  /// selector for aarch64 SVE/SME state.
  public static let system: UInt64 = 3
}

/// What the kernel owes a stopped vCPU before it re-enters the guest.
public struct ExitCompletion: Equatable {
  public enum Pending: Equatable {
    case none
    /// Step past the trapped instruction.
    case advance(length: UInt8)
    /// Deliver a value to the instruction's target, then step past it.
    case load(length: UInt8, value: UInt64?)
  }

  public enum Resume: Equatable {
    case enter
    case advance(length: UInt8)
    case load(value: UInt64, length: UInt8)
    /// A load is pending and the VMM supplied no value: entering would
    /// re-execute or skip the access with an invented result.
    case incomplete
  }

  public private(set) var pending: Pending = .none

  public init() {}

  /// Record the exit being reported. `instructionLength` is the length the
  /// hardware or the kernel's decoder established for the trapped
  /// instruction (zero where the saved program counter is already past it).
  public mutating func exited(_ record: ExitRecord, instructionLength: UInt8) {
    switch record.reason {
    case .mmio, .systemRegister:
      // A vector-memory move owes the kernel no register write: the lanes of
      // a load are merged into the vector-state register set by the VMM
      // itself (the same division of labour as a string port transfer), so
      // completing the exit is only stepping past the instruction.
      let kernelApplies = !record.write && !(record.reason == .mmio && record.vector)
      pending =
        kernelApplies
        ? .load(length: instructionLength, value: nil) : .advance(length: instructionLength)
    case .portIo:
      // A string transfer moves guest memory, not a register: the VMM does
      // the copy and updates the index and count registers through set 0.
      let scalarInput = record.portIO.map { $0.input && !$0.string } ?? false
      pending =
        scalarInput
        ? .load(length: instructionLength, value: nil) : .advance(length: instructionLength)
    case .hypercall, .wait:
      pending = .advance(length: instructionLength)
    case .exception, .debug, .shutdown, .reset, .canceled:
      pending = .none
    }
  }

  /// Set 2 write. Refused unless a load is pending.
  public mutating func supply(_ value: UInt64) -> Bool {
    guard case .load(let length, _) = pending else { return false }
    pending = .load(length: length, value: value)
    return true
  }

  /// Set 2 read: the value supplied so far, nil when no load is pending.
  public var supplied: UInt64?? {
    guard case .load(_, let value) = pending else { return nil }
    return .some(value)
  }

  /// True while the stopped instruction still has to be completed at the
  /// next `run`: the register sets do not yet hold the state after it. A
  /// wait exit owes nothing (its program counter is already past the
  /// instruction).
  public var owed: Bool {
    switch pending {
    case .none, .advance(length: 0): return false
    default: return true
    }
  }

  /// The VMM rewrote the program state: the stopped instruction is
  /// abandoned, not completed (reset, CPU_ON, an injected jump).
  public mutating func redirected() { pending = .none }

  /// Called at the next `run` before entering. Everything except
  /// `.incomplete` consumes the pending completion.
  public mutating func resume() -> Resume {
    switch pending {
    case .none: return .enter
    case .advance(let length):
      pending = .none
      return .advance(length: length)
    case .load(let length, let value):
      guard let value else { return .incomplete }
      pending = .none
      return .load(value: value, length: length)
    }
  }
}

/// The two program-state slots of a stopped vCPU's private save area.
public struct GuestProgramRegisters {
  public enum Architecture { case arm64, x64, rv64 }

  public let architecture: Architecture
  private let pc: UnsafeMutablePointer<UInt64>
  private let flags: UnsafeMutablePointer<UInt64>

  /// arm64: ELR_EL2 and SPSR_EL2. x64: RIP and RFLAGS. rv64: `sepc` and a
  /// flags word whose bit 8 selects VS-mode (set) or VU-mode (clear), the
  /// position of `sstatus.SPP`.
  public init(
    architecture: Architecture, pc: UnsafeMutablePointer<UInt64>,
    flags: UnsafeMutablePointer<UInt64>
  ) {
    self.architecture = architecture
    self.pc = pc
    self.flags = flags
  }

  /// A flags word the guest may be entered with. Anything selecting the
  /// hypervisor's privilege, an execution state the machine was not created
  /// for, or a reserved bit is refused.
  public static func validFlags(_ flags: UInt64, architecture: Architecture) -> Bool {
    switch architecture {
    case .arm64:
      // AArch64 EL0t, EL1t or EL1h only; NZCV, TCO, DIT, UAO, PAN, SS, SSBS,
      // BTYPE and DAIF may be set, IL and everything reserved may not.
      let mode = flags & 0x1f
      let allowed: UInt64 = 0xf000_0000 | 0x03e0_0000 | 1 << 12 | 3 << 10 | 0xf << 6 | 0x1f
      return flags & ~allowed == 0 && (mode == 0 || mode == 4 || mode == 5)
    case .x64:
      // Bit 1 reads as one; bits 3, 5, 15 and 22 up are reserved; virtual
      // 8086 mode is not offered.
      let allowed: UInt64 = 0x003d_7fd7
      return flags & ~allowed == 0 && flags & 2 != 0
    case .rv64:
      return flags & ~(1 << 8) == 0
    }
  }

  public static func validProgramCounter(_ pc: UInt64, architecture: Architecture) -> Bool {
    switch architecture {
    case .arm64: return pc & 3 == 0
    case .x64: return true
    case .rv64: return pc & 1 == 0
    }
  }

  /// The caller holds the vCPU's state lock, as for the integer set.
  public func transfer(
    _ call: UInt64, cpu: VirtualCpuState, completion: inout ExitCompletion,
    words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError {
    guard call == TarwinCall.virtualCpuGetRegisters || call == TarwinCall.virtualCpuSetRegisters,
      words.count == GuestRegisterSet.programWordCount
    else { return .invalid }
    guard !cpu.running else { return .busy }
    if call == TarwinCall.virtualCpuSetRegisters {
      guard Self.validProgramCounter(words[0], architecture: architecture),
        Self.validFlags(words[1], architecture: architecture)
      else { return .invalid }
      pc.pointee = words[0]
      flags.pointee = words[1]
      completion.redirected()
    } else {
      words[0] = pc.pointee
      words[1] = flags.pointee
    }
    return .ok
  }
}

/// Set 2 transfer, under the same lock.
public func transferCompletion(
  _ call: UInt64, cpu: VirtualCpuState, completion: inout ExitCompletion,
  words: UnsafeMutableBufferPointer<UInt64>
) -> HvError {
  guard call == TarwinCall.virtualCpuGetRegisters || call == TarwinCall.virtualCpuSetRegisters,
    words.count == GuestRegisterSet.completionWordCount
  else { return .invalid }
  guard !cpu.running else { return .busy }
  if call == TarwinCall.virtualCpuSetRegisters {
    return completion.supply(words[0]) ? .ok : .invalid
  }
  guard let supplied = completion.supplied else { return .invalid }
  words[0] = supplied ?? 0
  return .ok
}
