/// Proof that an indirect jump is a compiler jump table whose every target is
/// an instruction of the function it is in, so the jump adds no call edge.
///
/// The compiler's sequence is recognized exactly and nothing is assumed about
/// it: the index bound comes from the constant and the unsigned branch that
/// guard the sequence, the table is read from the image, where it must lie in
/// memory that is never writable, and each target is computed the way the
/// instructions compute it. Anything else leaves the jump unproven, and the
/// check then asks for an annotation.
///
///     li    xB, N             ; or lui + addi(w)
///     bltu  xB, xI, elsewhere ; (bgeu xI, xB: one entry fewer)
///     slli  xS, xI, 2
///     auipc xT, hi            ; the table
///     addi  xT, xT, lo
///     add   xS, xS, xT
///     lw    xE, 0(xS)         ; lb, lbu, lh, lhu, lwu, ld with the matching shift
///     add   xJ, xT, xE
///     jr    xJ
///
/// A RISC-V branch compares whole registers, so the guard bounds all 64 bits
/// of the index. Between the guard and the jump only the instructions above,
/// register copies, constants and `nop` may appear, in any order that
/// computes the target, and no branch of the image may land there, since it
/// would arrive with an index nothing compared.

private func signExtend(_ value: UInt64, bits: UInt64) -> Int64 {
  let shift = 64 - bits
  return Int64(bitPattern: value << shift) >> Int64(shift)
}

/// The instructions a jump-table sequence is made of, compressed and
/// uncompressed forms alike.
private enum Step {
  case nop
  case constant(rd: Int, value: Int64)
  /// `lui`: the value is already shifted and sign-extended.
  case upper(rd: Int, value: Int64)
  case address(rd: Int, value: UInt64)
  /// `addi` (`word` false) or `addiw`.
  case addImmediate(rd: Int, rs: Int, value: Int64, word: Bool)
  case shiftLeft(rd: Int, rs: Int, amount: Int)
  case add(rd: Int, rs1: Int, rs2: Int)
  case load(rd: Int, rs: Int, offset: Int64, size: Int, signed: Bool)
  /// Taken when `low < high` is false for `bgeu low, high`, or true for
  /// `bltu low, high`: `strict` is the `bltu` form.
  case unsignedBranch(rs1: Int, rs2: Int, strict: Bool)
  case jump(rs: Int)
  case other
}

private func step(_ instruction: StackInstruction) -> Step {
  let word = instruction.word
  if instruction.size == 2 {
    let funct3 = word >> 13
    let rd = Int(word >> 7 & 31)
    let rs2 = Int(word >> 2 & 31)
    let immediate6 = signExtend(UInt64((word >> 12 & 1) << 5 | word >> 2 & 31), bits: 6)
    switch (word & 3, funct3) {
    case (1, 0):
      if rd == 0 { return word == 1 ? .nop : .other }
      return .addImmediate(rd: rd, rs: rd, value: immediate6, word: false)
    case (1, 1):
      return rd == 0 ? .other : .addImmediate(rd: rd, rs: rd, value: immediate6, word: true)
    case (1, 2):
      return rd == 0 ? .other : .constant(rd: rd, value: immediate6)
    case (1, 3):
      guard rd != 0, rd != 2, immediate6 != 0 else { return .other }
      return .upper(rd: rd, value: immediate6 << 12)
    case (2, 0):
      let amount = Int((word >> 12 & 1) << 5 | word >> 2 & 31)
      return rd == 0 ? .other : .shiftLeft(rd: rd, rs: rd, amount: amount)
    case (2, 4):
      if word >> 12 & 1 == 0 {
        if rs2 == 0 { return rd == 0 ? .other : .jump(rs: rd) }
        return rd == 0 ? .other : .add(rd: rd, rs1: 0, rs2: rs2)  // c.mv
      }
      guard rs2 != 0, rd != 0 else { return .other }
      return .add(rd: rd, rs1: rd, rs2: rs2)
    case (0, 2), (0, 3):
      let rs1 = Int(8 + (word >> 7 & 7))
      let target = Int(8 + (word >> 2 & 7))
      if funct3 == 2 {
        let offset = (word >> 10 & 7) << 3 | (word >> 6 & 1) << 2 | (word >> 5 & 1) << 6
        return .load(rd: target, rs: rs1, offset: Int64(offset), size: 4, signed: true)
      }
      let offset = (word >> 10 & 7) << 3 | (word >> 5 & 3) << 6
      return .load(rd: target, rs: rs1, offset: Int64(offset), size: 8, signed: true)
    default:
      return .other
    }
  }
  let opcode = word & 0x7f
  let rd = Int(word >> 7 & 31)
  let rs1 = Int(word >> 15 & 31)
  let rs2 = Int(word >> 20 & 31)
  let funct3 = word >> 12 & 7
  let immediate = signExtend(UInt64(word >> 20), bits: 12)
  switch opcode {
  case 0x13 where funct3 == 0:
    if rd == 0 { return word == 0x13 ? .nop : .other }
    return rs1 == 0
      ? .constant(rd: rd, value: immediate)
      : .addImmediate(rd: rd, rs: rs1, value: immediate, word: false)
  case 0x13 where funct3 == 1 && word >> 26 == 0:
    return rd == 0 ? .other : .shiftLeft(rd: rd, rs: rs1, amount: Int(word >> 20 & 63))
  case 0x1b where funct3 == 0:
    return rd == 0 ? .other : .addImmediate(rd: rd, rs: rs1, value: immediate, word: true)
  case 0x37:
    return rd == 0 ? .other : .upper(rd: rd, value: signExtend(UInt64(word & 0xffff_f000), bits: 32))
  case 0x17:
    guard rd != 0 else { return .other }  // `auipc x0` is a landing pad
    let value = Int64(bitPattern: instruction.address)
      &+ signExtend(UInt64(word & 0xffff_f000), bits: 32)
    return .address(rd: rd, value: UInt64(bitPattern: value))
  case 0x33 where funct3 == 0 && word >> 25 == 0:
    return rd == 0 ? .other : .add(rd: rd, rs1: rs1, rs2: rs2)
  case 0x03:
    guard rd != 0 else { return .other }
    switch funct3 {
    case 0: return .load(rd: rd, rs: rs1, offset: immediate, size: 1, signed: true)
    case 1: return .load(rd: rd, rs: rs1, offset: immediate, size: 2, signed: true)
    case 2: return .load(rd: rd, rs: rs1, offset: immediate, size: 4, signed: true)
    case 3: return .load(rd: rd, rs: rs1, offset: immediate, size: 8, signed: true)
    case 4: return .load(rd: rd, rs: rs1, offset: immediate, size: 1, signed: false)
    case 5: return .load(rd: rd, rs: rs1, offset: immediate, size: 2, signed: false)
    case 6: return .load(rd: rd, rs: rs1, offset: immediate, size: 4, signed: false)
    default: return .other
    }
  case 0x63 where funct3 == 6:
    return .unsignedBranch(rs1: rs1, rs2: rs2, strict: true)
  case 0x63 where funct3 == 7:
    return .unsignedBranch(rs1: rs1, rs2: rs2, strict: false)
  case 0x67 where funct3 == 0 && rd == 0 && immediate == 0:
    return .jump(rs: rs1)
  default:
    return .other
  }
}

private enum Value: Equatable {
  case unknown
  /// The compared index, known to be below the entry count.
  case index
  case constant(Int64)
  case address(UInt64)
  /// `index << shift`.
  case scaled(shift: Int)
  /// `table + (index << shift)`.
  case slot(table: UInt64, shift: Int)
  /// A table entry of `size` bytes loaded from `table + index * size`.
  case entry(table: UInt64, size: Int, signed: Bool)
  /// `base + entry`.
  case target(base: UInt64, table: UInt64, size: Int, signed: Bool)
}

/// A proven jump table: where its entries lead, and the addresses of the
/// instructions the proof relied on having been entered only from the guard.
public struct JumpTableProof: Equatable, Sendable {
  public var targets: [UInt64]
  public var guarded: [UInt64]
}

/// The proof for the indirect jump at `instructions[position]`, when the
/// instructions before it are a guarded jump table. `read` returns bytes of
/// the image at a virtual address when they lie in memory that is mapped and
/// never writable. `landings` are the targets of every direct transfer in the
/// image.
public func jumpTableProof(
  instructions: [StackInstruction], position: Int, landings: Set<UInt64>,
  read: (UInt64, Int) -> [UInt8]?
) -> JumpTableProof? {
  guard case .jump(let jumpRegister) = step(instructions[position]),
    jumpRegister != 1, jumpRegister != 5
  else { return nil }

  // The nearest unsigned compare-and-branch above, within a short window.
  var guardPosition: Int?
  var scan = position - 1
  while scan >= 1, position - scan <= 16 {
    if case .unsignedBranch = step(instructions[scan]) {
      guardPosition = scan
      break
    }
    scan -= 1
  }
  guard let guardPosition,
    case .unsignedBranch(let rs1, let rs2, let strict) = step(instructions[guardPosition])
  else { return nil }
  // bltu xB, xI: an index above the bound leaves. bgeu xI, xB: an index at
  // or above the bound leaves.
  let boundRegister = strict ? rs1 : rs2
  let indexRegister = strict ? rs2 : rs1
  guard boundRegister != 0, indexRegister != 0, boundRegister != indexRegister else { return nil }

  // The bound: a constant formed directly before the guard.
  var first = guardPosition - 1
  var bound: Int64
  switch step(instructions[first]) {
  case .constant(let rd, let value) where rd == boundRegister:
    bound = value
  case .addImmediate(let rd, let rs, let value, let word)
  where rd == boundRegister && rs == boundRegister && first >= 1:
    guard case .upper(let upperRegister, let high) = step(instructions[first - 1]),
      upperRegister == boundRegister
    else { return nil }
    bound = high &+ value
    if word { bound = Int64(Int32(truncatingIfNeeded: bound)) }
    first -= 1
  default:
    return nil
  }
  guard bound >= 0 else { return nil }
  let count = strict ? bound + 1 : bound
  guard count > 0, count <= 1 << 16 else { return nil }

  // One straight run of instructions, entered only at its first.
  var guarded: [UInt64] = []
  for index in first..<position {
    let next = instructions[index + 1]
    guard next.address == instructions[index].address + UInt64(instructions[index].size),
      !landings.contains(next.address)
    else { return nil }
    guarded.append(next.address)
  }

  var registers = [Value](repeating: .unknown, count: 32)
  registers[indexRegister] = .index
  for index in (guardPosition + 1)..<position {
    let destination: Int
    var written = Value.unknown
    switch step(instructions[index]) {
    case .nop:
      continue
    case .constant(let rd, let value):
      destination = rd
      written = .constant(value)
    case .upper(let rd, let value):
      destination = rd
      written = .constant(value)
    case .address(let rd, let value):
      destination = rd
      written = .address(value)
    case .addImmediate(let rd, let rs, let value, let word):
      destination = rd
      if !word, case .address(let base) = registers[rs] {
        written = .address(base &+ UInt64(bitPattern: value))
      } else if !word, value == 0 {
        written = registers[rs]  // a register copy
      }
    case .shiftLeft(let rd, let rs, let amount):
      destination = rd
      if registers[rs] == .index, amount <= 3 { written = .scaled(shift: amount) }
    case .add(let rd, let rs1, let rs2):
      destination = rd
      let left: Value = rs1 == 0 ? .constant(0) : registers[rs1]
      let right: Value = rs2 == 0 ? .constant(0) : registers[rs2]
      switch (left, right) {
      case (.constant(0), let value), (let value, .constant(0)):
        written = value  // a register copy
      case (.address(let table), .scaled(let shift)), (.scaled(let shift), .address(let table)):
        written = .slot(table: table, shift: shift)
      case (.address(let table), .index), (.index, .address(let table)):
        written = .slot(table: table, shift: 0)
      case (.address(let base), .entry(let table, let size, let signed)),
        (.entry(let table, let size, let signed), .address(let base)):
        written = .target(base: base, table: table, size: size, signed: signed)
      default:
        break
      }
    case .load(let rd, let rs, let offset, let size, let signed):
      destination = rd
      if offset == 0, case .slot(let table, let shift) = registers[rs], 1 << shift == size {
        written = .entry(table: table, size: size, signed: signed || size == 8)
      }
    case .unsignedBranch, .jump, .other:
      return nil
    }
    guard destination != 2 else { return nil }
    registers[destination] = written
  }
  guard case .target(let base, let table, let size, let signed) = registers[jumpRegister],
    let bytes = read(table, Int(count) * size), bytes.count == Int(count) * size
  else { return nil }
  var targets: [UInt64] = []
  targets.reserveCapacity(Int(count))
  for entry in 0..<Int(count) {
    var raw: UInt64 = 0
    for byte in 0..<size { raw |= UInt64(bytes[entry * size + byte]) << UInt64(8 * byte) }
    let value = signed ? signExtend(raw, bits: UInt64(size * 8)) : Int64(bitPattern: raw)
    targets.append(UInt64(bitPattern: Int64(bitPattern: base) &+ value))
  }
  return JumpTableProof(targets: targets, guarded: guarded)
}
