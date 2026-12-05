/// Proof that an indirect `jmp` is a compiler jump table whose every target
/// is an instruction of the function it is in, so the jump adds no call edge.
///
/// Both forms the compiler emits are recognized exactly:
///
///     cmpq  $N, %i            ; or cmpl when the write before it zero-extended
///     ja    elsewhere         ; (jae: one entry fewer)
///     jmpq  *table(,%i,8)     ; entries are absolute target addresses
///
/// and the position-independent form:
///
///     cmpq  $N, %i
///     ja    elsewhere
///     leaq  table(%rip), %t
///     movslq (%t,%i,4), %e
///     addq  %t, %e
///     jmpq  *%e               ; entries are signed offsets from the table
///
/// The bound comes from the compare that guards the sequence, the table is
/// read from memory of the image that is never writable, and each target is
/// computed the way the instructions compute it. Anything else leaves the
/// jump unproven, and the check then asks for an annotation. No branch of the
/// image may land between the compare and the jump: such a branch would enter
/// the sequence with an index nothing compared.

private func signExtend(_ value: UInt64, bits: Int) -> Int64 {
  let shift = 64 - bits
  return Int64(bitPattern: value << UInt64(shift)) >> Int64(shift)
}

private func littleEndian(_ bytes: [UInt8], at start: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[start + index]) << UInt64(index * 8) }
  return value
}

/// The opcode-independent part of one instruction's encoding. Only the
/// legacy encodings of a jump-table sequence are interpreted here.
private struct Encoding {
  var opcode: UInt8
  var opcodeOffset: Int
  var twoByte: Bool
  var rex: UInt8
  var operand16: Bool
  var address32: Bool

  var rexW: Bool { rex & 8 != 0 }
  var rexR: Bool { rex & 4 != 0 }
  var rexX: Bool { rex & 2 != 0 }
  var rexB: Bool { rex & 1 != 0 }
}

private func encoding(of bytes: [UInt8]) -> Encoding? {
  var offset = 0
  var operand16 = false
  var address32 = false
  var restrictedPrefix = false
  while offset < bytes.count {
    switch bytes[offset] {
    case 0x66: operand16 = true
    case 0x67:
      address32 = true
      restrictedPrefix = true
    case 0x26, 0x2e, 0x36, 0x3e: break
    // A segment base, lock or repeat prefix is not part of the exact compiler
    // sequences this proof models.
    case 0x64, 0x65, 0xf0, 0xf2, 0xf3: restrictedPrefix = true
    default:
      var rex: UInt8 = 0
      var byte = bytes[offset]
      if byte & 0xf0 == 0x40 {
        rex = byte
        offset += 1
        guard offset < bytes.count else { return nil }
        byte = bytes[offset]
      }
      guard !restrictedPrefix else { return nil }
      if byte == 0x0f {
        offset += 1
        guard offset < bytes.count else { return nil }
        return Encoding(
          opcode: bytes[offset], opcodeOffset: offset, twoByte: true, rex: rex,
          operand16: operand16, address32: address32)
      }
      return Encoding(
        opcode: byte, opcodeOffset: offset, twoByte: false, rex: rex,
        operand16: operand16, address32: address32)
    }
    offset += 1
  }
  return nil
}

/// A ModRM operand, with extension bits already applied to register numbers.
/// For memory, nil `base` with `ripRelative` means RIP-relative; nil base
/// without it means the no-base SIB form with a 32-bit absolute displacement.
private struct Operand {
  var mod: UInt8
  var reg: Int
  var rm: Int?
  var base: Int?
  var index: Int?
  var scale: Int
  var displacement: Int64
  var ripRelative: Bool
  var end: Int
}

private func operand(of bytes: [UInt8], at start: Int, encoding: Encoding) -> Operand? {
  guard start < bytes.count else { return nil }
  let modrm = bytes[start]
  let mod = modrm >> 6
  let reg = Int(modrm >> 3 & 7) + (encoding.rexR ? 8 : 0)
  let rmLow = modrm & 7
  var cursor = start + 1
  if mod == 3 {
    return Operand(
      mod: mod, reg: reg, rm: Int(rmLow) + (encoding.rexB ? 8 : 0), base: nil, index: nil,
      scale: 1, displacement: 0, ripRelative: false, end: cursor)
  }

  var base: Int? = Int(rmLow) + (encoding.rexB ? 8 : 0)
  var index: Int?
  var scale = 1
  var ripRelative = false
  var displacement: Int64 = 0
  var displacementBytes = 0
  if rmLow == 4 {
    guard cursor < bytes.count else { return nil }
    let sib = bytes[cursor]
    cursor += 1
    scale = 1 << (sib >> 6)
    let indexLow = sib >> 3 & 7
    if indexLow != 4 || encoding.rexX { index = Int(indexLow) + (encoding.rexX ? 8 : 0) }
    let baseLow = sib & 7
    if mod == 0, baseLow == 5 {
      base = nil
      displacementBytes = 4
    } else {
      base = Int(baseLow) + (encoding.rexB ? 8 : 0)
    }
  } else if mod == 0, rmLow == 5 {
    base = nil
    ripRelative = true
    displacementBytes = 4
  }
  if mod == 1 { displacementBytes = 1 } else if mod == 2 { displacementBytes = 4 }
  if displacementBytes != 0 {
    guard cursor + displacementBytes <= bytes.count else { return nil }
    displacement = signExtend(
      littleEndian(bytes, at: cursor, count: displacementBytes), bits: displacementBytes * 8)
    cursor += displacementBytes
  }
  return Operand(
    mod: mod, reg: reg, rm: nil, base: base, index: index, scale: scale,
    displacement: displacement, ripRelative: ripRelative, end: cursor)
}

/// The register, immediate bound and operand width of `cmp r, imm`, when the
/// bytes are exactly that instruction.
private func comparedImmediate(_ bytes: [UInt8]) -> (register: Int, bound: Int64, bits: Int)? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte else { return nil }
  let immediateBytes: Int
  let register: Int
  if encoding.opcode == 0x3d {
    register = 0
    immediateBytes = encoding.operand16 ? 2 : 4
    guard encoding.opcodeOffset + 1 + immediateBytes == bytes.count else { return nil }
  } else if encoding.opcode == 0x81 || encoding.opcode == 0x83 {
    guard let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
      operand.mod == 3, operand.reg == 7, let rm = operand.rm
    else { return nil }
    register = rm
    immediateBytes = encoding.opcode == 0x83 ? 1 : (encoding.operand16 ? 2 : 4)
    guard operand.end + immediateBytes == bytes.count else { return nil }
  } else {
    return nil
  }
  let immediate = signExtend(
    littleEndian(bytes, at: bytes.count - immediateBytes, count: immediateBytes),
    bits: immediateBytes * 8)
  return (register, immediate, encoding.rexW ? 64 : 32)
}

/// Whether the bytes are the unsigned conditional branch of a table guard.
/// `ja` falls through for an index at most the bound; `jae` for one below it.
private func unsignedGuardBranch(_ bytes: [UInt8]) -> UInt8? {
  guard let encoding = encoding(of: bytes) else { return nil }
  if !encoding.twoByte {
    guard encoding.opcode == 0x73 || encoding.opcode == 0x77, bytes.count == encoding.opcodeOffset + 2
    else { return nil }
    return encoding.opcode
  }
  guard encoding.opcode == 0x83 || encoding.opcode == 0x87, bytes.count == encoding.opcodeOffset + 5
  else { return nil }
  return encoding.opcode == 0x83 ? 0x73 : 0x77
}

/// Conservative proof that an instruction wrote a 32-bit register, whose high
/// half is zero on x86-64. This is needed only when a table guard uses cmpl.
private func writesZeroExtended32(_ bytes: [UInt8], register: Int) -> Bool {
  guard let encoding = encoding(of: bytes), !encoding.twoByte, !encoding.rexW else { return false }
  if (0xb8...0xbf).contains(encoding.opcode) {
    return Int(encoding.opcode & 7) + (encoding.rexB ? 8 : 0) == register
  }
  guard let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    operand.mod == 3
  else { return false }
  switch encoding.opcode {
  case 0x8b:
    return operand.reg == register
  case 0x89, 0x01, 0x09, 0x11, 0x19, 0x21, 0x29, 0x31:
    return operand.rm == register
  case 0x03, 0x0b, 0x13, 0x1b, 0x23, 0x2b, 0x33:
    return operand.reg == register
  case 0x81, 0x83:
    return operand.reg != 7 && operand.rm == register
  default:
    return false
  }
}

private enum Value: Equatable {
  case unknown
  /// The compared index, known to be below the table's entry count.
  case index
  case address(UInt64)
  /// An entry holding the target itself (the absolute form).
  case absoluteTarget(table: UInt64, size: Int, signed: Bool)
  /// An entry holding `target - base` (the position-independent form).
  case relativeTarget(base: UInt64, table: UInt64, size: Int, signed: Bool)
}

/// The destination and value of `mov r, imm`, zero-extended as the processor
/// writes it. The 64-bit form is how a large-code-model jump table receives
/// its base address.
private func constantLoad(_ bytes: [UInt8]) -> (register: Int, value: UInt64)? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte,
    (0xb8...0xbf).contains(encoding.opcode), !encoding.operand16
  else { return nil }
  let immediateBytes = encoding.rexW ? 8 : 4
  guard encoding.opcodeOffset + 1 + immediateBytes == bytes.count else { return nil }
  return (
    Int(encoding.opcode & 7) + (encoding.rexB ? 8 : 0),
    littleEndian(bytes, at: encoding.opcodeOffset + 1, count: immediateBytes)
  )
}

/// The destination and RIP-relative target of `leaq target(%rip), %r`.
private func ripRelativeLoadAddress(_ bytes: [UInt8], address: UInt64) -> (register: Int, target: UInt64)? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte, encoding.opcode == 0x8d,
    encoding.rexW,
    let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    operand.ripRelative, operand.end == bytes.count
  else { return nil }
  return (
    operand.reg,
    address &+ UInt64(bytes.count) &+ UInt64(bitPattern: operand.displacement)
  )
}

/// A memory load that can form a jump-table entry: `movslq` for the
/// position-independent form or a 64-bit `mov` for the absolute form.
private func tableEntryLoad(
  _ bytes: [UInt8]
) -> (destination: Int, memory: Operand, size: Int, signed: Bool)? {
  guard let encoding = encoding(of: bytes), encoding.rexW,
    let memory = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    memory.mod != 3, memory.end == bytes.count
  else { return nil }
  if !encoding.twoByte, encoding.opcode == 0x63 {
    return (memory.reg, memory, 4, true)
  }
  if !encoding.twoByte, encoding.opcode == 0x8b {
    return (memory.reg, memory, 8, false)
  }
  return nil
}

/// The destination and source registers of a 64-bit register-to-register add.
private func registerAdd(_ bytes: [UInt8]) -> (destination: Int, source: Int)? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte, encoding.rexW,
    encoding.opcode == 0x01 || encoding.opcode == 0x03,
    let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    operand.mod == 3, operand.end == bytes.count, let rm = operand.rm
  else { return nil }
  if encoding.opcode == 0x01 { return (rm, operand.reg) }
  return (operand.reg, rm)
}

/// Whether an instruction may appear in the table sequence without being part
/// of the address computation. Only ordinary register writes are ignored;
/// anything with control flow, memory semantics the proof does not model or
/// an unknown register effect leaves the jump unproven.
private func ignoredRegisterWrite(_ bytes: [UInt8]) -> Int? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte else { return nil }
  if bytes == [0x90] || bytes == [0x66, 0x90] { return -1 }
  if (0xb8...0xbf).contains(encoding.opcode) {
    return Int(encoding.opcode & 7) + (encoding.rexB ? 8 : 0)
  }
  guard let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    operand.end == bytes.count
  else { return nil }
  switch encoding.opcode {
  case 0x8b:
    return operand.mod == 3 ? operand.reg : nil
  case 0x89:
    return operand.mod == 3 ? operand.rm : -1
  case 0x8d:
    return operand.mod == 3 ? nil : operand.reg
  default:
    return nil
  }
}

private enum IndirectJump {
  case register(Int)
  case memory(Operand)
}

/// Decode `jmp *r` and `jmp *memory` (`ff /4`); the far-jump form `/5` is not
/// a compiler table jump.
private func indirectJumpOperand(_ bytes: [UInt8]) -> IndirectJump? {
  guard let encoding = encoding(of: bytes), !encoding.twoByte, encoding.opcode == 0xff,
    let operand = operand(of: bytes, at: encoding.opcodeOffset + 1, encoding: encoding),
    operand.reg == 4, operand.end == bytes.count
  else { return nil }
  if operand.mod == 3, let register = operand.rm { return .register(register) }
  return .memory(operand)
}

private func readTable(
  table: UInt64, count: UInt64, size: Int, signed: Bool, base: UInt64?,
  read: (UInt64, Int) -> [UInt8]?
) -> [UInt64]? {
  guard count > 0, count <= 1 << 16, let entries = Int(exactly: count)
  else { return nil }
  let byteCount = entries * size
  guard let bytes = read(table, byteCount), bytes.count == byteCount
  else { return nil }
  var targets: [UInt64] = []
  targets.reserveCapacity(Int(count))
  for entry in 0..<Int(count) {
    let raw = littleEndian(bytes, at: entry * size, count: size)
    if let base {
      let value = signed ? signExtend(raw, bits: size * 8) : Int64(raw)
      targets.append(UInt64(bitPattern: Int64(bitPattern: base) &+ value))
    } else {
      targets.append(raw)
    }
  }
  return targets
}

/// The targets of the indirect jump at `instructions[position]`, when the
/// instructions before it are a guarded compiler jump table. `read` returns
/// bytes of the image at a virtual address only when they lie in memory that
/// is mapped and never writable. `landings` are the targets of every direct
/// control transfer in the image.
public func jumpTableTargets(
  instructions: [(address: UInt64, bytes: [UInt8])], position: Int,
  landings: Set<UInt64>, read: (UInt64, Int) -> [UInt8]?
) -> [UInt64]? {
  jumpTableProof(instructions: instructions, position: position, landings: landings, read: read)?.targets
}

func jumpTableProof(
  instructions: [(address: UInt64, bytes: [UInt8])], position: Int,
  landings: Set<UInt64>, read: (UInt64, Int) -> [UInt8]?
) -> (targets: [UInt64], guarded: Range<UInt64>)? {
  guard instructions.indices.contains(position),
    let indirect = indirectJumpOperand(instructions[position].bytes)
  else { return nil }

  // The nearest compare-and-branch guard above, within a short window.
  var guardPosition: Int?
  var count: UInt64 = 0
  var indexRegister = 0
  var compareIs64 = false
  var scan = position - 1
  while scan >= 1, position - scan <= 16 {
    if let condition = unsignedGuardBranch(instructions[scan].bytes),
      let compared = comparedImmediate(instructions[scan - 1].bytes), compared.bound >= 0
    {
      let bound = UInt64(bitPattern: compared.bound)
      switch condition {
      case 0x77: count = bound + 1  // ja: index <= bound falls through
      case 0x73: count = bound  // jae: index < bound falls through
      default: return nil
      }
      indexRegister = compared.register
      compareIs64 = compared.bits == 64
      // A 32-bit compare bounds the whole register when the instruction just
      // before it wrote that register's low word, which clears the high half.
      if !compareIs64, scan >= 2,
        instructions[scan - 1].address == instructions[scan - 2].address
          + UInt64(instructions[scan - 2].bytes.count),
        !landings.contains(instructions[scan - 1].address),
        writesZeroExtended32(instructions[scan - 2].bytes, register: indexRegister)
      {
        compareIs64 = true
      }
      guardPosition = scan
      break
    }
    scan -= 1
  }
  guard let guardPosition, count > 0, count <= 1 << 16, compareIs64 else { return nil }

  // One straight run of instructions, entered only through the guard.
  guard instructions[guardPosition].address == instructions[guardPosition - 1].address
    + UInt64(instructions[guardPosition - 1].bytes.count),
    !landings.contains(instructions[guardPosition].address),
    !landings.contains(instructions[guardPosition - 1].address)
  else { return nil }
  var firstProven = guardPosition - 1
  if scan >= 2, instructions[scan - 1].address == instructions[scan - 2].address
    + UInt64(instructions[scan - 2].bytes.count),
    writesZeroExtended32(instructions[scan - 2].bytes, register: indexRegister)
  {
    firstProven = scan - 2
  }
  for index in guardPosition..<position {
    guard instructions[index + 1].address == instructions[index].address
      + UInt64(instructions[index].bytes.count),
      !landings.contains(instructions[index + 1].address)
    else { return nil }
  }
  // x86 instructions are variable-length: a branch into the middle of the
  // compare or sequence is just as much an unchecked entry as one to an
  // instruction boundary.
  let jumpEnd = instructions[position].address &+ UInt64(instructions[position].bytes.count)
  let guardedBytes = instructions[firstProven].address..<jumpEnd
  guard guardedBytes.upperBound > guardedBytes.lowerBound else { return nil }
  for address in guardedBytes where landings.contains(address) { return nil }

  switch indirect {
  case .memory(let memory):
    // The absolute form reads the target directly from table[index]. Its
    // base is a constant or RIP-relative table address in the sequences the
    // compiler emits; small-model code folds that address into the memory
    // operand's displacement instead.
    var memoryRegisters = [Value](repeating: .unknown, count: 16)
    memoryRegisters[indexRegister] = .index
    for index in (guardPosition + 1)..<position {
      let bytes = instructions[index].bytes
      if let constant = constantLoad(bytes) {
        memoryRegisters[constant.register] = .address(constant.value)
        continue
      }
      if let load = ripRelativeLoadAddress(bytes, address: instructions[index].address) {
        memoryRegisters[load.register] = .address(load.target)
        continue
      }
      if let ignored = ignoredRegisterWrite(bytes) {
        if ignored >= 0 { memoryRegisters[ignored] = .unknown }
        continue
      }
      return nil
    }
    guard !memory.ripRelative, memory.index == indexRegister,
      memoryRegisters[indexRegister] == .index, memory.scale == 8
    else { return nil }
    let table: UInt64
    if let baseRegister = memory.base {
      guard case .address(let base) = memoryRegisters[baseRegister] else { return nil }
      table = base &+ UInt64(bitPattern: memory.displacement)
    } else {
      table = UInt64(bitPattern: memory.displacement)
    }
    guard
      let targets = readTable(
        table: table, count: count, size: 8, signed: false, base: nil, read: read)
    else { return nil }
    let start = instructions[firstProven].address
    let end = instructions[position].address + UInt64(instructions[position].bytes.count)
    return (targets, start..<end)

  case .register(let jumpRegister):
    var registers = [Value](repeating: .unknown, count: 16)
    registers[indexRegister] = .index
    for index in (guardPosition + 1)..<position {
      let bytes = instructions[index].bytes
      if let constant = constantLoad(bytes) {
        registers[constant.register] = .address(constant.value)
        continue
      }
      if let load = ripRelativeLoadAddress(bytes, address: instructions[index].address) {
        registers[load.register] = .address(load.target)
        continue
      }
      if let entry = tableEntryLoad(bytes) {
        let memory = entry.memory
        guard memory.scale == entry.size, memory.displacement == 0,
          memory.index == indexRegister, registers[indexRegister] == .index,
          let baseRegister = memory.base, case .address(let table) = registers[baseRegister]
        else { return nil }
        registers[entry.destination] = .absoluteTarget(
          table: table, size: entry.size, signed: entry.signed)
        continue
      }
      if let add = registerAdd(bytes) {
        let left = registers[add.destination]
        let right = registers[add.source]
        switch (left, right) {
        case (.absoluteTarget(let table, let size, let signed), .address(let base)),
          (.address(let base), .absoluteTarget(let table, let size, let signed)):
          registers[add.destination] = .relativeTarget(
            base: base, table: table, size: size, signed: signed)
        default:
          registers[add.destination] = .unknown
        }
        continue
      }
      if let ignored = ignoredRegisterWrite(bytes) {
        if ignored >= 0 { registers[ignored] = .unknown }
        continue
      }
      return nil
    }

    let targets: [UInt64]?
    switch registers[jumpRegister] {
    case .absoluteTarget(let table, let size, let signed) where size == 8 && !signed:
      targets = readTable(table: table, count: count, size: size, signed: signed, base: nil, read: read)
    case .relativeTarget(let base, let table, let size, let signed) where size == 4 && signed:
      targets = readTable(table: table, count: count, size: size, signed: signed, base: base, read: read)
    default:
      targets = nil
    }
    guard let targets else { return nil }
    let start = instructions[firstProven].address
    let end = instructions[position].address + UInt64(instructions[position].bytes.count)
    return (targets, start..<end)
  }
}
