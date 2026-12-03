/// Proof that a `br` is a compiler jump table whose every target is an
/// instruction of the function it is in, so the jump adds no call edge.
///
/// The compiler's sequence is recognized exactly and nothing is assumed about
/// it: the index bound comes from the compare that guards the sequence, the
/// table is read from the image, where it must lie in memory that is never
/// writable, and each target is computed the way the instructions compute it.
/// Anything else leaves the `br` unproven, and the check then asks for an
/// annotation.
///
///     cmp   xI, #N            ; or cmp wI, #N when wI was just written, or
///                             ; with a uxtw index below
///     b.hi  elsewhere         ; (b.hs: one entry fewer)
///     adr   xT, table         ; or adrp + add
///     adr   xB, base
///     ldrb  wE, [xT, xI]      ; ldrh ... lsl #1, ldrsw ... lsl #2
///     add   xB, xB, xE, lsl #2
///     br    xB
///
/// Between the conditional branch and the `br` only address formation, the
/// table load, the target add, `nop` and constant or register moves may
/// appear, and no branch of the image may land there, since it would arrive
/// with an index nothing compared.

private func signExtend(_ value: UInt64, bits: UInt64) -> Int64 {
  let shift = 64 - bits
  return Int64(bitPattern: value << shift) >> Int64(shift)
}

/// The address a direct branch at `address` goes to: `b`, `bl`, `b.cond`,
/// `cbz`, `cbnz`, `tbz`, `tbnz`. Nil for every other instruction.
public func directBranchTarget(word: UInt32, address: UInt64) -> UInt64? {
  let displacement: Int64
  if word & 0x7c00_0000 == 0x1400_0000 {
    displacement = signExtend(UInt64(word & 0x03ff_ffff), bits: 26)
  } else if word & 0xff00_0010 == 0x5400_0000 || word & 0x7e00_0000 == 0x3400_0000 {
    displacement = signExtend(UInt64(word >> 5 & 0x7_ffff), bits: 19)
  } else if word & 0x7e00_0000 == 0x3600_0000 {
    displacement = signExtend(UInt64(word >> 5 & 0x3fff), bits: 14)
  } else {
    return nil
  }
  return UInt64(bitPattern: Int64(bitPattern: address) &+ displacement * 4)
}

private enum Value: Equatable {
  case unknown
  /// The compared index, known to be at most the bound.
  case index
  case address(UInt64)
  /// A table entry of `size` bytes loaded from `table + index * size`.
  case entry(table: UInt64, size: Int, signed: Bool)
  /// `base + (entry << shift)`.
  case target(base: UInt64, table: UInt64, size: Int, signed: Bool, shift: UInt64)
}

/// The targets of the `br` at `words[position]`, when the instructions before
/// it are a guarded jump table. `read` returns bytes of the image at a
/// virtual address when they lie in memory that is mapped and never writable.
/// `landings` are the targets of every direct branch in the image.
public func jumpTableTargets(
  words: [(address: UInt64, word: UInt32)], position: Int,
  landings: Set<UInt64>, read: (UInt64, Int) -> [UInt8]?
) -> [UInt64]? {
  let jump = words[position].word
  guard jump & 0xffff_fc1f == 0xd61f_0000 else { return nil }  // plain `br xN`
  let jumpRegister = Int(jump >> 5 & 31)

  // The nearest compare-and-branch guard above, within a short window.
  var guardPosition: Int?
  var count: UInt64 = 0
  var indexRegister = 0
  var compareIs64 = false
  var scan = position - 1
  while scan >= 1, position - scan <= 16 {
    let branch = words[scan].word
    let compare = words[scan - 1].word
    if branch & 0xff00_0010 == 0x5400_0000, compare & 0x7f80_001f == 0x7100_001f {
      var bound = UInt64(compare >> 10 & 0xfff)
      if compare >> 22 & 1 == 1 { bound <<= 12 }
      switch branch & 15 {
      case 8: count = bound + 1  // b.hi: index <= bound falls through
      case 2: count = bound  // b.hs: index < bound falls through
      default: return nil
      }
      indexRegister = Int(compare >> 5 & 31)
      compareIs64 = compare >> 31 == 1
      // A 32-bit compare bounds the whole register when the instruction just
      // before it wrote the register's low word, which clears the rest:
      // an immediate-class operation (not adr) or a logical or add/sub
      // register operation with a 32-bit destination.
      if !compareIs64, scan >= 2, words[scan - 1].address == words[scan - 2].address + 4,
        !landings.contains(words[scan - 1].address)
      {
        let before = words[scan - 2].word
        let immediateClass = before & 0x1c00_0000 == 0x1000_0000 && before & 0x1f00_0000 != 0x1000_0000
        let registerClass = before & 0x1e00_0000 == 0x0a00_0000
        if immediateClass || registerClass, before >> 31 == 0, Int(before & 31) == indexRegister {
          compareIs64 = true
        }
      }
      guardPosition = scan
      break
    }
    scan -= 1
  }
  guard let guardPosition, count > 0, indexRegister != 31 else { return nil }
  // One straight run of instructions, entered only through the guard.
  for index in guardPosition..<position {
    guard words[index + 1].address == words[index].address + 4,
      !landings.contains(words[index + 1].address)
    else { return nil }
  }
  guard words[guardPosition].address == words[guardPosition - 1].address + 4,
    !landings.contains(words[guardPosition].address)
  else { return nil }

  var registers = [Value](repeating: .unknown, count: 32)
  registers[indexRegister] = .index
  for index in (guardPosition + 1)..<position {
    let word = words[index].word
    let address = words[index].address
    let rd = Int(word & 31)
    let rn = Int(word >> 5 & 31)
    let rm = Int(word >> 16 & 31)
    var written = Value.unknown
    if word == 0xd503_201f {
      continue  // nop
    } else if word & 0x1f00_0000 == 0x1000_0000 {
      // adr / adrp
      let immediate = signExtend(
        UInt64(word >> 5 & 0x7_ffff) << 2 | UInt64(word >> 29 & 3), bits: 21)
      if word >> 31 == 1 {
        written = .address(UInt64(bitPattern: Int64(bitPattern: address & ~0xfff) &+ immediate << 12))
      } else {
        written = .address(UInt64(bitPattern: Int64(bitPattern: address) &+ immediate))
      }
    } else if word & 0xffc0_0000 == 0x9100_0000 {
      // add xd, xn, #imm12
      guard rd != 31 else { return nil }
      if rn != 31, case .address(let base) = registers[rn] {
        written = .address(base &+ UInt64(word >> 10 & 0xfff))
      }
    } else if word & 0x3fe0_0c00 == 0x3860_0800 || word & 0xffe0_0c00 == 0xb8a0_0800 {
      // ldrb / ldrh / ldrsw wt, [xn, xm, extend]
      let signed = word & 0xffe0_0c00 == 0xb8a0_0800
      let size: Int
      switch word >> 30 {
      case 0 where !signed: size = 1
      case 1 where !signed: size = 2
      case 2 where signed: size = 4
      default: return nil
      }
      let option = word >> 13 & 7
      let scaled = word >> 12 & 1 == 1
      // The index is the whole compared register, or its low word when the
      // extension discards the rest.
      guard option == 3 && compareIs64 || option == 2, scaled || size == 1 else { return nil }
      if rn != 31, case .address(let table) = registers[rn], registers[rm] == .index {
        written = .entry(table: table, size: size, signed: signed)
      }
    } else if word & 0xffe0_0000 == 0x8b00_0000 {
      // add xd, xn, xm, lsl #amount
      guard rd != 31 else { return nil }
      let amount = UInt64(word >> 10 & 63)
      if amount <= 4, case .address(let base) = registers[rn],
        case .entry(let table, let size, let signed) = registers[rm]
      {
        written = .target(base: base, table: table, size: size, signed: signed, shift: amount)
      }
    } else if word & 0x1f80_0000 == 0x1280_0000, word >> 29 & 3 != 1 {
      // movn / movz / movk
    } else if word & 0x7f20_ffe0 == 0x2a00_03e0 {
      // mov register (orr with the zero register)
    } else {
      return nil
    }
    if rd != 31 { registers[rd] = written }
  }
  guard jumpRegister != 31,
    case .target(let base, let table, let size, let signed, let shift) = registers[jumpRegister],
    count <= 1 << 16, let bytes = read(table, Int(count) * size), bytes.count == Int(count) * size
  else { return nil }
  var targets: [UInt64] = []
  for entry in 0..<Int(count) {
    var raw: UInt64 = 0
    for byte in 0..<size { raw |= UInt64(bytes[entry * size + byte]) << UInt64(8 * byte) }
    let value = signed ? signExtend(raw, bits: UInt64(size * 8)) : Int64(raw)
    targets.append(UInt64(bitPattern: Int64(bitPattern: base) &+ value << Int64(shift)))
  }
  return targets
}
