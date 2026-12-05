/// What one x86-64 instruction does to the stack pointer or the call graph.
/// Everything else is `.other`.
public enum StackEffect: Equatable, Sendable {
  /// RSP moves by a constant; negative grows the stack.
  case adjust(Int64)
  /// RSP is loaded from a register or memory, or changed by a register amount.
  case dynamic
  /// `call rel32` to an absolute address.
  case call(UInt64)
  /// `jmp rel8/rel32` to an absolute address.
  case jump(UInt64)
  /// `jcc`, `loop` or `jrcxz` to an absolute address.
  case branch(UInt64)
  /// `call` through a register or memory.
  case indirectCall
  /// `jmp` through a register or memory.
  case indirectJump
  /// `ret`, `iretq`, `sysretq` and `sysexit`.
  case leave
  /// RSP is copied to RBP.
  case frameSave
  /// RSP is loaded with RBP plus this many bytes (`mov rsp, rbp`, `leave`,
  /// `lea rsp, [rbp + d]`).
  case frameRestore(Int64)
  /// An instruction that always traps (`ud0`, `ud1`, `ud2`); control does
  /// not continue.
  case stop
  /// `nop` and `int3`: alignment between functions.
  case padding
  /// Bytes that are not an instruction of 64-bit mode.
  case undecodable
  case other
}

/// ELF `e_machine` of the images this package checks (EM_X86_64).
let stackImageMachine = 62
/// Bytes a function owns on its stack before its first instruction runs: the
/// return address its caller's `call` pushed.
let stackEntryBytes: Int64 = 8

/// One decoded instruction: its length in bytes and its effect.
public struct StackInstruction: Equatable, Sendable {
  public var length: Int
  public var effect: StackEffect
}

private enum Immediate {
  case none, byte, word, wordByte
  /// 16 bits with an operand-size prefix, otherwise 32.
  case operand
  /// 64 bits with REX.W, otherwise as `operand` (`mov r, imm`).
  case wide
  /// A direct memory offset: 64 bits, 32 with an address-size prefix.
  case address
  /// 32-bit relative displacement, whatever the operand size.
  case relative
}

/// Shape of a one-byte opcode in 64-bit mode: nil is invalid there.
private func primaryShape(_ opcode: UInt8) -> (modrm: Bool, immediate: Immediate)? {
  switch opcode {
  case 0x00...0x3f:
    switch opcode & 7 {
    case 0...3: return (true, .none)
    case 4: return (false, .byte)
    case 5: return (false, .operand)
    default: return nil  // segment push/pop and BCD adjust
    }
  case 0x50...0x5f: return (false, .none)
  case 0x63: return (true, .none)
  case 0x68: return (false, .operand)
  case 0x69: return (true, .operand)
  case 0x6a: return (false, .byte)
  case 0x6b: return (true, .byte)
  case 0x6c...0x6f: return (false, .none)
  case 0x70...0x7f: return (false, .byte)
  case 0x80, 0x83: return (true, .byte)
  case 0x81: return (true, .operand)
  case 0x84...0x8f: return (true, .none)
  case 0x90...0x99, 0x9b...0x9f: return (false, .none)
  case 0xa0...0xa3: return (false, .address)
  case 0xa4...0xa7, 0xaa...0xaf: return (false, .none)
  case 0xa8: return (false, .byte)
  case 0xa9: return (false, .operand)
  case 0xb0...0xb7: return (false, .byte)
  case 0xb8...0xbf: return (false, .wide)
  case 0xc0, 0xc1, 0xc6: return (true, .byte)
  case 0xc2, 0xca: return (false, .word)
  case 0xc3, 0xc9, 0xcb, 0xcc, 0xcf: return (false, .none)
  case 0xc7: return (true, .operand)
  case 0xc8: return (false, .wordByte)
  case 0xcd: return (false, .byte)
  case 0xd0...0xd3, 0xd8...0xdf: return (true, .none)
  case 0xd7: return (false, .none)
  case 0xe0...0xe7, 0xeb: return (false, .byte)
  case 0xe8, 0xe9: return (false, .relative)
  case 0xec...0xef, 0xf1, 0xf4, 0xf5, 0xf8...0xfd: return (false, .none)
  case 0xf6, 0xf7, 0xfe, 0xff: return (true, .none)  // F6/F7 /0 and /1 add an immediate
  default: return nil
  }
}

/// Shape of a `0F xx` opcode: nil is invalid or an escape handled elsewhere.
private func secondaryShape(_ opcode: UInt8) -> (modrm: Bool, immediate: Immediate)? {
  switch opcode {
  case 0x00...0x03, 0x0d: return (true, .none)
  case 0x05...0x09, 0x0b, 0x0e: return (false, .none)
  case 0x10...0x23, 0x28...0x2f: return (true, .none)
  case 0x30...0x35, 0x37: return (false, .none)
  case 0x40...0x6f: return (true, .none)
  case 0x70...0x73: return (true, .byte)
  case 0x74...0x76, 0x78, 0x79, 0x7c...0x7f: return (true, .none)
  case 0x77: return (false, .none)
  case 0x80...0x8f: return (false, .relative)
  case 0x90...0x9f: return (true, .none)
  case 0xa0...0xa2, 0xa8...0xaa: return (false, .none)
  case 0xa3, 0xa5, 0xab, 0xad...0xaf: return (true, .none)
  case 0xa4, 0xac: return (true, .byte)
  case 0xb0...0xb9, 0xbb...0xbf: return (true, .none)
  case 0xba: return (true, .byte)
  case 0xc0, 0xc1, 0xc3, 0xc7: return (true, .none)
  case 0xc2, 0xc4...0xc6: return (true, .byte)
  case 0xc8...0xcf: return (false, .none)
  case 0xd0...0xff: return (true, .none)
  default: return nil
  }
}

/// Decode the instruction that starts at `index` of `code` and runs at
/// `address`. The result is nil when the bytes are not one whole instruction
/// of 64-bit mode.
///
/// Lengths cover the one-byte, `0F`, `0F 38` and `0F 3A` maps and their VEX
/// and EVEX forms. An instruction is classified when it pushes or pops, adds
/// a constant to RSP, moves between RSP and RBP, or transfers control; any
/// other general-purpose instruction whose destination is RSP is `.dynamic`.
public func stackInstruction(
  code: ArraySlice<UInt8>, at index: Int, address: UInt64
) -> StackInstruction? {
  if index + 4 <= code.endIndex,
    (code[index] == 0xf2 || code[index] == 0xf3),
    code[index + 1] == 0x0f, code[index + 2] == 0x01, code[index + 3] == 0xca
  {
    return StackInstruction(length: 4, effect: .leave)  // ERETS / ERETU
  }
  var cursor = index
  // Architectural limit on one instruction.
  let limit = min(code.endIndex, index + 15)
  func next() -> UInt8? {
    guard cursor < limit else { return nil }
    cursor += 1
    return code[cursor - 1]
  }
  func signed(_ count: Int) -> Int64? {
    guard cursor + count <= limit else { return nil }
    var value: UInt64 = 0
    for offset in 0..<count { value |= UInt64(code[cursor + offset]) << UInt64(offset * 8) }
    cursor += count
    let shift = UInt64(64 - count * 8)
    return Int64(bitPattern: value << shift) >> Int64(shift)
  }

  var operand16 = false
  var address32 = false
  var repeatF3 = false
  var rex: UInt8 = 0
  var opcode: UInt8 = 0
  prefixes: while true {
    guard let byte = next() else { return nil }
    switch byte {
    case 0x66: operand16 = true
    case 0x67: address32 = true
    case 0xf3: repeatF3 = true
    case 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65, 0xf0, 0xf2: break
    default:
      opcode = byte
      break prefixes
    }
  }
  if opcode & 0xf0 == 0x40 {
    rex = opcode
    guard let byte = next() else { return nil }
    opcode = byte
  }
  let rexW = rex & 8 != 0
  let rexR = rex & 4 != 0
  let rexB = rex & 1 != 0

  /// ModRM, SIB and displacement. `base`/`displacement` describe a memory
  /// operand `[base + displacement]` with no index, else base is nil.
  struct Operand { var mod, reg, rm: UInt8, base: UInt8?, displacement: Int64 }
  func operand() -> Operand? {
    guard let modrm = next() else { return nil }
    var result = Operand(
      mod: modrm >> 6, reg: modrm >> 3 & 7, rm: modrm & 7, base: nil, displacement: 0)
    guard result.mod != 3 else { return result }
    var base: UInt8? = result.rm
    if result.rm == 4 {
      guard let sib = next() else { return nil }
      // Index 4 without REX.X is no index.
      base = sib >> 3 & 7 == 4 && rex & 2 == 0 ? sib & 7 : nil
      if result.mod == 0, sib & 7 == 5 {
        guard signed(4) != nil else { return nil }
        return result
      }
    } else if result.mod == 0, result.rm == 5 {
      guard signed(4) != nil else { return nil }  // RIP-relative
      return result
    }
    if result.mod == 1 {
      guard let value = signed(1) else { return nil }
      result.displacement = value
    } else if result.mod == 2 {
      guard let value = signed(4) else { return nil }
      result.displacement = value
    }
    if let base, !rexB { result.base = base }
    return result
  }
  func done(_ effect: StackEffect) -> StackInstruction {
    StackInstruction(length: cursor - index, effect: effect)
  }
  func target(_ relative: Int64) -> UInt64 {
    address &+ UInt64(cursor - index) &+ UInt64(bitPattern: relative)
  }

  // VEX and EVEX: vector and BMI instructions. All take ModRM except
  // `vzeroupper`/`vzeroall`; the immediate is one byte where there is one.
  if opcode == 0xc4 || opcode == 0xc5 || opcode == 0x62 {
    guard rex == 0 else { return nil }
    var map: UInt8 = 1
    var vexR = false
    if opcode == 0xc5 {
      guard let byte = next() else { return nil }
      vexR = byte & 0x80 == 0
    } else if opcode == 0xc4 {
      guard let first = next(), next() != nil else { return nil }
      map = first & 0x1f
      vexR = first & 0x80 == 0
      guard (1...3).contains(map) else { return nil }
    } else {
      guard let first = next(), next() != nil, next() != nil else { return nil }
      map = first & 7
      vexR = first & 0x80 == 0
      guard map != 0, map != 4, map != 7 else { return nil }
    }
    guard let vectorOpcode = next() else { return nil }
    if map == 1, vectorOpcode == 0x77 { return done(.other) }
    guard let memory = operand() else { return nil }
    let hasImmediate =
      map == 3 || (map == 1 && [0x70, 0x71, 0x72, 0x73, 0xc2, 0xc4, 0xc5, 0xc6].contains(vectorOpcode))
    if hasImmediate { guard signed(1) != nil else { return nil } }
    // Results in a general register: BMI (`andn`, `bzhi`, `pext`, `pdep`,
    // `mulx`, `bextr`, shifts, `rorx`), the moves and extracts to a
    // general register, and mask extraction.
    let registerResult: Bool
    switch (map, vectorOpcode) {
    case (2, 0xf2), (2, 0xf5), (2, 0xf6), (2, 0xf7), (3, 0xf0), (1, 0x2c), (1, 0x2d), (1, 0x50),
      (1, 0xd7), (1, 0xc5), (1, 0x93):
      registerResult = memory.reg == 4 && !vexR
    case (1, 0x7e), (3, 0x14), (3, 0x15), (3, 0x16), (3, 0x17):
      registerResult = memory.mod == 3 && memory.rm == 4
    default:
      registerResult = false
    }
    return done(registerResult ? .dynamic : .other)
  }

  /// Whether a register-direct ModRM names RSP in `rm` / in `reg`.
  func rmIsRSP(_ o: Operand) -> Bool { o.mod == 3 && o.rm == 4 && !rexB }
  func regIsRSP(_ o: Operand) -> Bool { o.reg == 4 && !rexR }

  if opcode == 0x0f {
    guard let second = next() else { return nil }
    if second == 0x38 || second == 0x3a {
      guard let third = next(), let memory = operand() else { return nil }
      if second == 0x3a { guard signed(1) != nil else { return nil } }
      let writes: Bool
      if second == 0x38 {
        // movbe r, m (F0), crc32 (F2 F0/F1), adcx/adox (F6): result in `reg`.
        // F1 without F2 is movbe m, r, which the check may only overstate.
        writes = [0xf0, 0xf1, 0xf6].contains(third) && regIsRSP(memory)
      } else {
        writes = (0x14...0x17).contains(third) && rmIsRSP(memory)  // pextr*
      }
      return done(writes ? .dynamic : .other)
    }
    guard let shape = secondaryShape(second) else { return nil }
    switch second {
    case 0x80...0x8f:
      guard let relative = signed(4) else { return nil }
      return done(.branch(target(relative)))
    case 0x05: return done(.other)  // syscall
    case 0x07, 0x35: return done(.leave)  // sysret, sysexit
    case 0x0b: return done(.stop)  // ud2
    case 0xa0, 0xa8: return done(.adjust(-8))  // push fs / gs
    case 0xa1, 0xa9: return done(.adjust(8))  // pop fs / gs
    case 0xc8...0xcf:  // bswap
      return done(second == 0xcc && !rexB ? .dynamic : .other)
    default: break
    }
    guard shape.modrm else { return done(.other) }
    guard let memory = operand() else { return nil }
    if shape.immediate == .byte { guard signed(1) != nil else { return nil } }
    switch second {
    case 0x1f: return done(.padding)  // multi-byte nop
    case 0xb9, 0xff: return done(.stop)  // ud1, ud0
    // lar, lsl, cmovcc, imul, movzx/movsx, popcnt/tzcnt/lzcnt, bsf/bsr,
    // cvt*2si, movmskp*, pmovmskb: result in `reg`.
    case 0x02, 0x03, 0x40...0x4f, 0xaf, 0xb6, 0xb7, 0xb8, 0xbc...0xbf, 0x2c, 0x2d, 0x50, 0xd7:
      return done(regIsRSP(memory) ? .dynamic : .other)
    case 0xc5:  // pextrw r, mm/xmm
      return done(regIsRSP(memory) ? .dynamic : .other)
    // mov r, cr/dr; movd/movq r/m, xmm; setcc; bts/btr/btc; shld/shrd;
    // cmpxchg; bit-test group; rdssp (F3 0F 1E /1): result in `rm`.
    case 0x20, 0x21, 0x7e, 0x90...0x9f, 0xab, 0xb3, 0xbb, 0xa4, 0xa5, 0xac, 0xad, 0xb0, 0xb1, 0xba:
      return done(rmIsRSP(memory) ? .dynamic : .other)
    case 0x1e:
      return done(repeatF3 && memory.reg == 1 && rmIsRSP(memory) ? .dynamic : .other)
    case 0xc0, 0xc1:  // xadd writes both
      return done(rmIsRSP(memory) || regIsRSP(memory) ? .dynamic : .other)
    case 0xc7:  // rdrand/rdseed r (/6, /7 register forms)
      return done(memory.reg >= 6 && rmIsRSP(memory) ? .dynamic : .other)
    default:
      return done(.other)
    }
  }

  guard let shape = primaryShape(opcode) else { return nil }
  var memory: Operand?
  if shape.modrm {
    guard let decoded = operand() else { return nil }
    memory = decoded
  }
  var immediate: Int64 = 0
  let immediateBytes: Int
  switch shape.immediate {
  case .none: immediateBytes = 0
  case .byte: immediateBytes = 1
  case .word: immediateBytes = 2
  case .wordByte: immediateBytes = 3
  case .operand: immediateBytes = operand16 ? 2 : 4
  case .wide: immediateBytes = rexW ? 8 : operand16 ? 2 : 4
  case .address: immediateBytes = address32 ? 4 : 8
  case .relative: immediateBytes = 4
  }
  if immediateBytes > 0 {
    guard let value = signed(immediateBytes) else { return nil }
    immediate = value
  }

  switch opcode {
  case 0x50...0x57, 0x68, 0x6a, 0x9c:  // push r / imm, pushfq
    return done(.adjust(-8))
  case 0x58...0x5f:  // pop r
    return done(opcode == 0x5c && !rexB ? .dynamic : .adjust(8))
  case 0x9d: return done(.adjust(8))  // popfq
  case 0x70...0x7f, 0xe0...0xe3: return done(.branch(target(immediate)))
  case 0xeb, 0xe9: return done(.jump(target(immediate)))
  case 0xe8: return done(.call(target(immediate)))
  case 0xc2, 0xc3, 0xca, 0xcb, 0xcf: return done(.leave)
  case 0xc8: return done(.dynamic)  // enter
  case 0xc9: return done(.frameRestore(8))  // leave: RSP = RBP, then pop
  case 0xcc: return done(.padding)  // int3
  case 0x90: return done(repeatF3 || rexB ? .other : .padding)  // nop (not pause, xchg r8)
  case 0x94: return done(rexB ? .other : .dynamic)  // xchg rax, rsp
  case 0xb4: return done(rex != 0 && !rexB ? .dynamic : .other)  // mov spl, imm
  case 0xbc: return done(rexB ? .other : .dynamic)  // mov rsp, imm
  default: break
  }
  guard let memory else { return done(.other) }
  let wide = opcode & 1 == 1  // the low bit selects the full-width form
  // A byte operation reaches SPL only under a REX prefix (else rm 4 is AH).
  let rmWritten = rmIsRSP(memory) && (wide || rex != 0)
  let regWritten = regIsRSP(memory) && (wide || rex != 0)
  switch opcode {
  case 0x00...0x3b where opcode & 7 < 4:
    let compare = opcode & 0x38 == 0x38
    let toRegister = opcode & 2 != 0
    return done(!compare && (toRegister ? regWritten : rmWritten) ? .dynamic : .other)
  case 0x63, 0x69, 0x6b:  // movsxd, imul
    return done(regIsRSP(memory) ? .dynamic : .other)
  case 0x80, 0x81, 0x83:
    guard rmWritten, memory.reg != 7 else { return done(.other) }  // /7 is cmp
    guard wide, rexW, !operand16 else { return done(.dynamic) }
    switch memory.reg {
    case 0: return done(.adjust(immediate))  // add rsp, imm
    case 5: return done(.adjust(-immediate))  // sub rsp, imm
    case 4:
      // and rsp, -2^k aligns down: at most 2^k - 1 bytes deeper.
      let size = 0 &- immediate
      guard immediate < 0, size & (size - 1) == 0 else { return done(.dynamic) }
      return done(.adjust(-(size - 1)))
    default: return done(.dynamic)
    }
  case 0x86, 0x87:  // xchg writes both
    return done(rmWritten || regWritten ? .dynamic : .other)
  case 0x88, 0x89:
    guard memory.mod == 3, wide, rexW, !operand16, !rexR, !rexB else {
      return done(rmWritten ? .dynamic : .other)
    }
    if memory.reg == 4, memory.rm == 5 { return done(.frameSave) }  // mov rbp, rsp
    if memory.reg == 5, memory.rm == 4 { return done(.frameRestore(0)) }  // mov rsp, rbp
    return done(rmWritten ? .dynamic : .other)
  case 0x8a, 0x8b:
    guard memory.mod == 3, wide, rexW, !operand16, !rexR, !rexB else {
      return done(regWritten ? .dynamic : .other)
    }
    if memory.reg == 5, memory.rm == 4 { return done(.frameSave) }
    if memory.reg == 4, memory.rm == 5 { return done(.frameRestore(0)) }
    return done(regWritten ? .dynamic : .other)
  case 0x8d:  // lea
    guard memory.mod != 3 else { return nil }
    guard regIsRSP(memory) else { return done(.other) }
    guard rexW, !operand16, !address32 else { return done(.dynamic) }
    if memory.base == 4 { return done(.adjust(memory.displacement)) }
    if memory.base == 5, memory.mod != 0 { return done(.frameRestore(memory.displacement)) }
    return done(.dynamic)
  case 0x8f:  // pop r/m
    guard memory.reg == 0 else { return nil }
    return done(rmIsRSP(memory) ? .dynamic : .adjust(8))
  case 0xc0, 0xc1, 0xd0...0xd3:  // shifts and rotates
    return done(rmWritten ? .dynamic : .other)
  case 0xc6, 0xc7:
    guard memory.reg == 0 else { return done(.other) }  // /7 is xabort/xbegin
    return done(rmWritten ? .dynamic : .other)
  case 0xf6, 0xf7:
    if memory.reg < 2 {  // test r/m, imm
      guard signed(opcode == 0xf6 ? 1 : operand16 ? 2 : 4) != nil else { return nil }
      return done(.other)
    }
    return done(memory.reg < 4 && rmWritten ? .dynamic : .other)  // not, neg
  case 0xfe:
    guard memory.reg < 2 else { return nil }
    return done(rmWritten ? .dynamic : .other)
  case 0xff:
    switch memory.reg {
    case 0, 1: return done(rmWritten ? .dynamic : .other)  // inc, dec
    case 2, 3: return done(.indirectCall)
    case 4, 5: return done(.indirectJump)
    case 6: return done(.adjust(-8))  // push r/m
    default: return nil
    }
  default:
    return done(.other)
  }
}

/// Decode a run of instructions starting at `address`, keeping the address
/// and length of each beside its effect. The image reader needs the positions
/// to prove compiler jump tables; callers of `stackEffects` do not.
func stackInstructionTrace(
  code: ArraySlice<UInt8>, address: UInt64
) -> [(effect: StackEffect, address: UInt64, length: Int)] {
  var instructions: [(effect: StackEffect, address: UInt64, length: Int)] = []
  instructions.reserveCapacity(code.count / 3)
  var index = code.startIndex
  var ended = false
  while index < code.endIndex {
    let pc = address &+ UInt64(index - code.startIndex)
    if ended, code[index] == 0 {
      instructions.append((.padding, pc, 1))
      index += 1
      continue
    }
    guard let instruction = stackInstruction(code: code, at: index, address: pc) else {
      instructions.append((.undecodable, pc, 1))
      break
    }
    instructions.append((instruction.effect, pc, instruction.length))
    index += instruction.length
    switch instruction.effect {
    case .leave, .jump, .indirectJump, .stop: ended = true
    case .padding: break
    default: ended = false
    }
  }
  return instructions
}

/// Decode a run of instructions starting at `address`. Decoding stops at the
/// first bytes that are not an instruction. Zero bytes after an instruction
/// that never continues are fill (`.space`, section padding), not `add`.
public func stackEffects(code: ArraySlice<UInt8>, address: UInt64) -> [StackEffect] {
  stackInstructionTrace(code: code, address: address).map(\.effect)
}
