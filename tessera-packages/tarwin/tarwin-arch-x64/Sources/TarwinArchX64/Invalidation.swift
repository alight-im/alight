import KCore

/// INVPCID invalidation type. The instruction encodings and serializing
/// ordering belong to the executing assembler; cross-core shootdown
/// coordination is composition work, never implied by selecting a type.
public enum X64InvpcidType: UInt64, Equatable, Sendable {
  /// One page in one PCID context.
  case individualAddress = 0
  /// Everything in one PCID context, globals retained.
  case singleContext = 1
  /// Everything everywhere, including globals.
  case allIncludingGlobal = 2
  /// Everything everywhere except globals.
  case allExceptGlobal = 3
}

/// INVLPG operand: the page-aligned canonical linear address. la57 selects
/// the 57-bit canonical form; anything not sign-extended is not a translation
/// this walker published.
public func x64InvlpgCanonical(_ va: UInt64, la57: Bool) -> UInt64? {
  if va & 4095 != 0 { return nil }
  let bits: UInt64 = la57 ? 56 : 47
  let sign = (va >> bits) & 1
  let upper = va >> (bits + 1)
  let expected: UInt64 = sign == 1 ? (UInt64.max >> (bits + 1)) : 0
  return upper == expected ? va : nil
}

/// INVPCID descriptor pair {PCID qword, address qword}. Type 0 carries a
/// canonical page-aligned address; wider types carry none.
public func x64InvpcidDescriptor(
  _ type: X64InvpcidType, pcid: UInt16, va: UInt64, la57: Bool
) -> (UInt64, UInt64)? {
  guard pcid & 0xf000 == 0 else { return nil }
  switch type {
  case .individualAddress:
    guard let canonical = x64InvlpgCanonical(va, la57: la57) else { return nil }
    return (UInt64(pcid), canonical)
  case .singleContext:
    guard va == 0 else { return nil }
    return (UInt64(pcid), 0)
  case .allIncludingGlobal, .allExceptGlobal:
    guard va == 0 else { return nil }
    return (0, 0)
  }
}

/// Generation-driven selective invalidation for one published user leaf.
/// nil while the generation is unchanged or the leaf encoding still matches
/// the live policy; otherwise the INVLPG operand for exactly the stale page.
public func x64StaleLeafInvalidation(
  leaf: UInt64, va: UInt64, la57: Bool, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64
) -> UInt64? {
  guard publishedGeneration != currentGeneration,
    !x64UserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy)
  else { return nil }
  return x64InvlpgCanonical(va, la57: la57)
}
