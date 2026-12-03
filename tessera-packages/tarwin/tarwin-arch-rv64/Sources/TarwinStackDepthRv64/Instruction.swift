/// What one RV64 instruction does to the stack pointer or the call graph.
/// Everything else is `.other`.
public enum StackEffect: Equatable, Sendable {
  /// SP moves by a constant; negative grows the stack.
  case adjust(Int64)
  /// SP is loaded from a register or memory, or changed by a register amount.
  case dynamic
  /// Direct call to an absolute address (`jal` or `auipc`+`jalr` with a link
  /// register).
  case call(UInt64)
  /// Direct unconditional jump to an absolute address.
  case jump(UInt64)
  /// Direct conditional branch to an absolute address.
  case branch(UInt64)
  /// `jalr`/`c.jalr` through a register with a link register.
  case indirectCall
  /// `jalr`/`c.jr` through a register without a link register.
  case indirectJump
  /// An indirect jump the image proves stays inside its function: a jump
  /// table whose entries were read and checked (`JumpTable.swift`).
  case localJump
  /// `ret`, `sret` and `mret`.
  case leave
  /// SP is copied to the frame pointer.
  case frameSave
  /// SP is loaded with the frame pointer plus this many bytes.
  case frameRestore(Int64)
  /// An instruction that always traps (`unimp`); control does not continue.
  case stop
  /// `nop`: alignment between functions.
  case padding
  /// Bytes that are not a whole 16- or 32-bit instruction.
  case undecodable
  case other
}

/// ELF `e_machine` of the images this package checks (EM_RISCV).
let stackImageMachine = 243
/// Bytes a function owns on its stack before its first instruction runs: a
/// call writes the return address to `ra`, not the stack.
let stackEntryBytes: Int64 = 0

private func signExtend(_ value: UInt32, bits: UInt32) -> Int64 {
  let shift = 64 - UInt64(bits)
  return Int64(bitPattern: UInt64(value) << shift) >> Int64(shift)
}

/// x1 (`ra`) and x5 (`t0`) are the two link registers of the calling
/// convention; a jump that writes either one is a call.
private func isLink(_ register: UInt32) -> Bool { register == 1 || register == 5 }

/// Decode the stack and control-flow effect of the 32-bit instruction `word`
/// at `address`. `upper` is the immediately preceding instruction when it was
/// an `auipc`: its destination register and the absolute address it formed,
/// which makes a following `jalr` through that register a direct transfer.
/// Only encodings that write `sp` or transfer control are classified; a write
/// to `sp` the decoder cannot size is `.dynamic`.
public func stackEffect(
  word: UInt32, address: UInt64, upper: (register: UInt32, value: UInt64)? = nil
) -> StackEffect {
  let opcode = word & 0x7f
  let rd = word >> 7 & 31
  let rs1 = word >> 15 & 31
  let funct3 = word >> 12 & 7
  let immediate = signExtend(word >> 20, bits: 12)
  if word == 0x0000_0013 { return .padding }  // nop
  if word == 0xc000_1073 { return .stop }  // unimp
  switch opcode {
  case 0x63:  // BRANCH
    let raw = (word >> 31 & 1) << 12 | (word >> 7 & 1) << 11 | (word >> 25 & 0x3f) << 5
      | (word >> 8 & 0xf) << 1
    return .branch(UInt64(bitPattern: Int64(bitPattern: address) &+ signExtend(raw, bits: 13)))
  case 0x6f:  // JAL
    let raw = (word >> 31 & 1) << 20 | (word >> 12 & 0xff) << 12 | (word >> 20 & 1) << 11
      | (word >> 21 & 0x3ff) << 1
    let target = UInt64(bitPattern: Int64(bitPattern: address) &+ signExtend(raw, bits: 21))
    if rd == 2 { return .dynamic }
    return isLink(rd) ? .call(target) : .jump(target)
  case 0x67 where funct3 == 0:  // JALR
    if rd == 2 { return .dynamic }
    if let upper, upper.register == rs1 {
      let target = upper.value &+ UInt64(bitPattern: immediate)
      return isLink(rd) ? .call(target) : .jump(target)
    }
    if isLink(rd) { return .indirectCall }
    // `ret` is `jalr x0, 0(ra)`; a return through the alternate link
    // register is the same edge.
    return isLink(rs1) ? .leave : .indirectJump
  case 0x73:
    if word == 0x1020_0073 || word == 0x3020_0073 { return .leave }  // sret, mret
    // Zicsr: every form writes rd (csrrw sp, sscratch, sp at trap entry).
    return funct3 != 0 && funct3 != 4 && rd == 2 ? .dynamic : .other
  case 0x13 where funct3 == 0 && rd == 2:  // addi sp, rs1, imm
    return rs1 == 2 ? .adjust(immediate) : .dynamic
  // Every other major opcode with an integer destination register: loads,
  // OP-IMM, AUIPC, OP-IMM-32, AMO, OP, LUI, OP-32. Stores (0x23), FENCE (0x0f) and the floating-point and vector opcodes whose rd
  // is not an x register never write sp. Floating-point compares, classify,
  // moves and conversions to integer (OP-FP) and vsetvl* (OP-V) do.
  case 0x03, 0x13, 0x17, 0x1b, 0x2f, 0x33, 0x37, 0x3b:
    return rd == 2 ? .dynamic : .other
  case 0x53:
    // OP-FP writes an x register for FCVT to integer (0x60, 0x61), FMV.X and
    // FCLASS (0x70, 0x71) and compares (0x50, 0x51, 0x52).
    let funct7 = word >> 25
    let integerResult = funct7 & 0x7c == 0x60 || funct7 & 0x7c == 0x70 || funct7 & 0x7c == 0x50
    return integerResult && rd == 2 ? .dynamic : .other
  case 0x57:
    // OP-V: vsetvli/vsetivli/vsetvl (funct3 7) and the vector-to-scalar
    // moves and reductions of OPMVV (funct3 2) write an x register.
    return (funct3 == 7 || funct3 == 2) && rd == 2 ? .dynamic : .other
  default:
    return .other
  }
}

/// Decode the effect of the 16-bit compressed instruction `half` (RV64C).
public func stackEffect(compressed half: UInt16, address: UInt64) -> StackEffect {
  let word = UInt32(half)
  let quadrant = word & 3
  let funct3 = word >> 13
  let rd = word >> 7 & 31
  let rs2 = word >> 2 & 31
  if word == 0 { return .stop }  // c.unimp, and zero fill
  if word == 1 { return .padding }  // c.nop
  switch (quadrant, funct3) {
  case (1, 6), (1, 7):  // c.beqz, c.bnez
    let raw = (word >> 12 & 1) << 8 | (word >> 5 & 3) << 6 | (word >> 2 & 1) << 5
      | (word >> 10 & 3) << 3 | (word >> 3 & 3) << 1
    return .branch(UInt64(bitPattern: Int64(bitPattern: address) &+ signExtend(raw, bits: 9)))
  case (1, 0):  // c.addi rd, imm (c.nop when rd = 0)
    guard rd == 2 else { return .other }
    return .adjust(signExtend((word >> 12 & 1) << 5 | rs2, bits: 6))
  case (1, 1), (1, 2):  // c.addiw, c.li
    return rd == 2 ? .dynamic : .other
  case (1, 3):  // c.addi16sp when rd = 2, else c.lui
    guard rd == 2 else { return .other }
    let raw = (word >> 12 & 1) << 9 | (word >> 3 & 3) << 7 | (word >> 5 & 1) << 6
      | (word >> 2 & 1) << 5 | (word >> 6 & 1) << 4
    return .adjust(signExtend(raw, bits: 10))
  case (1, 5):  // c.j
    let raw = (word >> 12 & 1) << 11 | (word >> 8 & 1) << 10 | (word >> 9 & 3) << 8
      | (word >> 6 & 1) << 7 | (word >> 7 & 1) << 6 | (word >> 2 & 1) << 5
      | (word >> 11 & 1) << 4 | (word >> 3 & 7) << 1
    return .jump(UInt64(bitPattern: Int64(bitPattern: address) &+ signExtend(raw, bits: 12)))
  case (2, 0), (2, 2), (2, 3):  // c.slli, c.lwsp, c.ldsp write rd
    return rd == 2 ? .dynamic : .other
  case (2, 4):
    if word >> 12 & 1 == 0 {
      if rs2 != 0 { return rd == 2 ? .dynamic : .other }  // c.mv
      return isLink(rd) ? .leave : .indirectJump  // c.jr (rd is the source)
    }
    if rs2 != 0 { return rd == 2 ? .dynamic : .other }  // c.add
    return rd == 0 ? .other : .indirectCall  // c.ebreak, c.jalr
  default:
    // Quadrant 0 and the register-register forms of quadrant 1 write only
    // x8...x15; the stack-relative stores write nothing.
    return .other
  }
}

/// One instruction of the image: where it is, its bits (a compressed
/// instruction in the low half) and what it does to the stack and the call
/// graph.
public struct StackInstruction: Equatable, Sendable {
  public var address: UInt64
  public var word: UInt32
  /// 2 or 4 bytes; 0 for bytes that are not an instruction.
  public var size: Int
  public var effect: StackEffect

  public init(address: UInt64, word: UInt32, size: Int, effect: StackEffect) {
    self.address = address
    self.word = word
    self.size = size
    self.effect = effect
  }
}

/// Decode a run of instructions starting at `address`. An `auipc` is paired
/// with a directly following `jalr` through its destination register, the
/// shape of the `call` and `tail` pseudo-instructions before relaxation.
public func stackInstructions(code: ArraySlice<UInt8>, address: UInt64) -> [StackInstruction] {
  var instructions: [StackInstruction] = []
  instructions.reserveCapacity(code.count / 4)
  var upper: (register: UInt32, value: UInt64)?
  var index = code.startIndex
  var pc = address
  while index < code.endIndex {
    let low = code[index]
    if low & 3 != 3 {
      guard index + 2 <= code.endIndex else {
        instructions.append(StackInstruction(address: pc, word: 0, size: 0, effect: .undecodable))
        break
      }
      let half = UInt16(low) | UInt16(code[index + 1]) << 8
      instructions.append(
        StackInstruction(
          address: pc, word: UInt32(half), size: 2,
          effect: stackEffect(compressed: half, address: pc)))
      upper = nil
      index += 2
      pc &+= 2
      continue
    }
    // Longer than 32 bits (low five bits all ones) is reserved here.
    guard low & 0x1f != 0x1f, index + 4 <= code.endIndex else {
      instructions.append(StackInstruction(address: pc, word: 0, size: 0, effect: .undecodable))
      break
    }
    let word = UInt32(low) | UInt32(code[index + 1]) << 8 | UInt32(code[index + 2]) << 16
      | UInt32(code[index + 3]) << 24
    instructions.append(
      StackInstruction(
        address: pc, word: word, size: 4,
        effect: stackEffect(word: word, address: pc, upper: upper)))
    if word & 0x7f == 0x17 {
      let value = UInt64(bitPattern: Int64(bitPattern: pc) &+ signExtend(word & 0xffff_f000, bits: 32))
      upper = (word >> 7 & 31, value)
    } else {
      upper = nil
    }
    index += 4
    pc &+= 4
  }
  return instructions
}

/// The effects of a run of instructions starting at `address`.
public func stackEffects(code: ArraySlice<UInt8>, address: UInt64) -> [StackEffect] {
  stackInstructions(code: code, address: address).map(\.effect)
}
