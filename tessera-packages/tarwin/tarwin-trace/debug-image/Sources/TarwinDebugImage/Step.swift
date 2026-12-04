// §28.5: one instruction of one processor for the debugger's `s` packet.
// The other processors stay stopped (`DebugStopBoard.step`); the stepping
// processor returns from its stop with the step armed in the registers it
// takes back, executes one instruction, and traps into the stop again.
//
// x64 steps with the trap flag and aarch64 with the software-step state
// bit; both are in the flags register the debugger's register set holds, so
// arming is a change of that set. rv64 has no step in supervisor mode: the
// stub works out where the instruction at the program counter goes next,
// from the stopped registers, and puts a break instruction there.
public struct DebugStep: Sendable {
  /// Where the temporary break instruction is, when one was written.
  public internal(set) var temporary: UInt64 = 0
  var original: UInt32 = 0
  var length: UInt8 = 0
  /// Flag bits the step changed that go back when it ends.
  var flags: UInt32 = 0
  /// Where an rv64 step ends: the temporary break instruction, or a
  /// breakpoint of the debugger's already there.
  public internal(set) var target: UInt64 = 0

  /// No arming: what `finishStep` takes for a step trap whose step this
  /// stub did not arm, to clear the architecture's step state.
  public init() {}
}

extension DebugTargetArchitecture {
  private var flagsOffset: UInt64 { self == .aarch64 ? 264 : 136 }

  private func word(_ offset: UInt64, _ bytes: UInt64, _ register: (UInt64) -> UInt8) -> UInt64 {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      value |= UInt64(register(offset + index)) << (index * 8)
      index += 1
    }
    return value
  }

  private func setFlags(_ value: UInt32, _ setRegister: (UInt64, UInt8) -> Bool) -> Bool {
    var whole = true
    var index: UInt64 = 0
    while index < 4 {
      if !setRegister(flagsOffset + index, UInt8(truncatingIfNeeded: value >> (index * 8))) {
        whole = false
      }
      index += 1
    }
    return whole
  }

  /// Arms one step of the stopped processor whose register set `register`
  /// reads and `setRegister` writes. `read` and `write` are kernel memory as
  /// the processor has it (not the debugger's view), and `breakpoints` the
  /// debugger's. Nil, with registers and memory as they were, when the
  /// instruction cannot be stepped: on rv64 one that returns from a trap or
  /// is itself a break instruction, or a next instruction that cannot be
  /// read or replaced.
  ///
  /// On aarch64 the composition also sets `MDSCR_EL1.SS` and `KDE` on the
  /// stepping processor for the step; the step unmasks debug exceptions in
  /// the saved state (`PSTATE.D`) and `finishStep` masks them again if they
  /// were masked.
  public func armStep(
    register: (UInt64) -> UInt8, setRegister: (UInt64, UInt8) -> Bool,
    read: (UInt64) -> UInt8?, write: (UInt64, UInt8) -> Bool,
    breakpoints: borrowing DebugBreakpointTable
  ) -> DebugStep? {
    var step = DebugStep()
    switch self {
    case .x64:
      let flags = UInt32(truncatingIfNeeded: word(flagsOffset, 4, register))
      guard setFlags(flags | 1 << 8, setRegister) else {
        _ = setFlags(flags, setRegister)
        return nil
      }
      return step
    case .aarch64:
      let flags = UInt32(truncatingIfNeeded: word(flagsOffset, 4, register))
      step.flags = flags & 1 << 9
      guard setFlags(flags & ~(1 << 9) | 1 << 21, setRegister) else {
        _ = setFlags(flags, setRegister)
        return nil
      }
      return step
    case .rv64:
      let pc = word(256, 8, register)
      guard
        let next = rv64NextProgramCounter(
          pc, read: read, register: { $0 == 0 ? 0 : word($0 * 8, 8, register) })
      else { return nil }
      step.target = next
      if breakpoints.contains(next) { return step }
      guard let first = read(next) else { return nil }
      let kind: UInt64 = first & 3 == 3 ? 4 : 2
      guard let instruction = breakInstruction(kind: kind, address: next) else { return nil }
      var index: UInt64 = 0
      while index < kind {
        guard let byte = read(next + index) else { return nil }
        step.original |= UInt32(byte) << (index * 8)
        index += 1
      }
      let original = step.original
      guard
        plant(
          next, instruction.word, kind,
          original: { UInt8(truncatingIfNeeded: original >> ($0 * 8)) }, read: read, write: write)
      else { return nil }
      step.temporary = next
      step.length = UInt8(kind)
      return step
    }
  }

  /// Whether the trap a processor took ends `step`: `singleStep` says the
  /// trap was the architecture's step trap (x64 debug exception with the
  /// step bit, aarch64 software step exception), `programCounter` is where
  /// a break-instruction trap was reported.
  public func stepEnded(_ step: DebugStep, singleStep: Bool, programCounter: UInt64) -> Bool {
    self == .rv64 ? !singleStep && programCounter == step.target : singleStep
  }

  /// Takes a step's arming back out of the stepped processor's registers
  /// and of memory, whether or not the step ran. False when the temporary
  /// break instruction could not be replaced by what was there.
  public func finishStep(
    _ step: DebugStep, register: (UInt64) -> UInt8, setRegister: (UInt64, UInt8) -> Bool,
    write: (UInt64, UInt8) -> Bool
  ) -> Bool {
    switch self {
    case .x64:
      let flags = UInt32(truncatingIfNeeded: word(flagsOffset, 4, register))
      return setFlags(flags & ~(1 << 8), setRegister)
    case .aarch64:
      let flags = UInt32(truncatingIfNeeded: word(flagsOffset, 4, register))
      return setFlags(flags & ~(1 << 21) | step.flags, setRegister)
    case .rv64:
      var whole = true
      var index: UInt64 = 0
      while index < UInt64(step.length) {
        let byte = UInt8(truncatingIfNeeded: step.original >> (index * 8))
        if !write(step.temporary + index, byte) { whole = false }
        index += 1
      }
      return whole
    }
  }
}

private func signExtend(_ value: UInt64, bits: UInt64) -> UInt64 {
  let shift = 64 - bits
  return UInt64(bitPattern: Int64(bitPattern: value << shift) >> Int64(shift))
}

/// Where an rv64 hart goes after the instruction at `pc`, decided from its
/// registers as they are before the instruction (`register(n)` is x`n`).
/// Nil when memory at `pc` cannot be read or the instruction does not go
/// on in the stepped context: a trap return (`sret`, `mret`) or a break
/// instruction.
public func rv64NextProgramCounter(
  _ pc: UInt64, read: (UInt64) -> UInt8?, register: (UInt64) -> UInt64
) -> UInt64? {
  guard let b0 = read(pc), let b1 = read(pc &+ 1) else { return nil }
  let low = UInt64(b0) | UInt64(b1) << 8
  if low & 3 != 3 {
    // A compressed instruction.
    let function = low >> 13
    let quadrant = low & 3
    if quadrant == 1 && function == 5 {  // c.j
      let offset =
        (low >> 12 & 1) << 11 | (low >> 11 & 1) << 4 | (low >> 9 & 3) << 8 | (low >> 8 & 1) << 10
        | (low >> 7 & 1) << 6 | (low >> 6 & 1) << 7 | (low >> 3 & 7) << 1 | (low >> 2 & 1) << 5
      return pc &+ signExtend(offset, bits: 12)
    }
    if quadrant == 1 && function >= 6 {  // c.beqz, c.bnez
      let value = register(8 + (low >> 7 & 7))
      guard (value == 0) == (function == 6) else { return pc &+ 2 }
      let offset =
        (low >> 12 & 1) << 8 | (low >> 10 & 3) << 3 | (low >> 5 & 3) << 6 | (low >> 3 & 3) << 1
        | (low >> 2 & 1) << 5
      return pc &+ signExtend(offset, bits: 9)
    }
    if quadrant == 2 && function == 4 && low >> 2 & 31 == 0 {
      let source = low >> 7 & 31
      if source != 0 { return register(source) & ~1 }  // c.jr, c.jalr
      if low >> 12 & 1 == 1 { return nil }  // c.ebreak
    }
    return pc &+ 2
  }
  guard let b2 = read(pc &+ 2), let b3 = read(pc &+ 3) else { return nil }
  let word = low | UInt64(b2) << 16 | UInt64(b3) << 24
  let first = register(word >> 15 & 31)
  switch word & 0x7f {
  case 0x6f:  // jal
    let offset =
      (word >> 31 & 1) << 20 | (word >> 21 & 0x3ff) << 1 | (word >> 20 & 1) << 11
      | (word >> 12 & 0xff) << 12
    return pc &+ signExtend(offset, bits: 21)
  case 0x67:  // jalr
    return (first &+ signExtend(word >> 20, bits: 12)) & ~1
  case 0x63:  // conditional branches
    let second = register(word >> 20 & 31)
    let taken: Bool
    switch word >> 12 & 7 {
    case 0: taken = first == second
    case 1: taken = first != second
    case 4: taken = Int64(bitPattern: first) < Int64(bitPattern: second)
    case 5: taken = Int64(bitPattern: first) >= Int64(bitPattern: second)
    case 6: taken = first < second
    case 7: taken = first >= second
    default: taken = false
    }
    guard taken else { return pc &+ 4 }
    let offset =
      (word >> 31 & 1) << 12 | (word >> 25 & 0x3f) << 5 | (word >> 8 & 15) << 1
      | (word >> 7 & 1) << 11
    return pc &+ signExtend(offset, bits: 13)
  default:
    break
  }
  if word & 0x7f == 0x73 && word >> 12 & 7 == 0 {
    // ebreak, sret and mret leave the stepped context; ecall and wfi come back.
    let function = word >> 20
    if function == 1 || function == 0x102 || function == 0x302 { return nil }
  }
  return pc &+ 4
}
