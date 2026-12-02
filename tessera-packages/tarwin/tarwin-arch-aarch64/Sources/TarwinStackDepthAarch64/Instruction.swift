/// What one A64 instruction does to the stack pointer or the call graph.
/// Everything else is `.other`.
public enum StackEffect: Equatable, Sendable {
  /// SP moves by a constant; negative grows the stack.
  case adjust(Int64)
  /// SP is loaded from a register or changed by a register amount.
  case dynamic
  /// Direct call (`bl`) to an absolute address.
  case call(UInt64)
  /// Direct unconditional branch (`b`) to an absolute address.
  case jump(UInt64)
  /// `blr` and its pointer-authenticated forms.
  case indirectCall
  /// `br` and its pointer-authenticated forms.
  case indirectJump
  /// `ret`, `eret` and their pointer-authenticated forms.
  case leave
  case other
}

private func signExtend(_ value: UInt32, bits: UInt32) -> Int64 {
  let shift = 64 - UInt64(bits)
  return Int64(bitPattern: UInt64(value) << shift) >> Int64(shift)
}

/// Decode the stack and control-flow effect of the instruction `word` at
/// `address`. Only encodings that write SP or transfer control are classified;
/// the decoder never guesses, so an SP write it cannot size is `.dynamic`.
public func stackEffect(word: UInt32, address: UInt64) -> StackEffect {
  let rd = word & 31
  let rn = word >> 5 & 31

  // B / BL imm26.
  if word & 0x7c00_0000 == 0x1400_0000 {
    let target = UInt64(bitPattern: Int64(bitPattern: address) &+ signExtend(word & 0x03ff_ffff, bits: 26) * 4)
    return word >> 31 == 1 ? .call(target) : .jump(target)
  }
  // Unconditional branch to register: BR, BLR, RET, ERET, DRPS and the
  // pointer-authenticated forms (bit 24 or bits 11:10 set).
  if word & 0xfe00_0000 == 0xd600_0000 {
    switch word >> 21 & 7 {
    case 0: return .indirectJump
    case 1: return .indirectCall
    default: return .leave
    }
  }
  // ADD/SUB immediate, 64-bit, flags not set: Rd = 31 is SP.
  if word & 0xbf80_0000 == 0x9100_0000, rd == 31 {
    guard rn == 31 else { return .dynamic }
    var amount = Int64(word >> 10 & 0xfff)
    if word >> 22 & 1 == 1 { amount <<= 12 }
    return .adjust(word >> 30 & 1 == 1 ? -amount : amount)
  }
  // ADD/SUB extended register, flags not set: Rd = 31 is SP.
  if word & 0x3fe0_0000 == 0x0b20_0000, rd == 31 { return .dynamic }
  // Load/store pair with writeback on SP (post-index 01, pre-index 11).
  if word & 0x3a00_0000 == 0x2800_0000, word >> 23 & 1 == 1, rn == 31 {
    let vector = word >> 26 & 1 == 1
    let opc = word >> 30
    let scale: Int64 = vector ? 4 << Int64(opc) : (opc == 2 ? 8 : 4)
    return .adjust(signExtend(word >> 15 & 0x7f, bits: 7) * scale)
  }
  // Load/store single register with writeback on SP (imm9, post 01 / pre 11).
  if word & 0x3b20_0400 == 0x3800_0400, rn == 31 {
    return .adjust(signExtend(word >> 12 & 0x1ff, bits: 9))
  }
  return .other
}
