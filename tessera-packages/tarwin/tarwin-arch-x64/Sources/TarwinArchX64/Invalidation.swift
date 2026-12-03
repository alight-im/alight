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
@_semantics("tarwin.context.any")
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
@_semantics("tarwin.context.any")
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

/// INVLPGB's architectural page stride selector. `page` advances in 4 KiB
/// steps; `largePage` advances in 2 MiB steps.
public enum X64InvlpgbStride: UInt32, Equatable, Sendable {
  case page = 0
  case largePage = 1
}

/// Serialize one INVLPGB register triple. RAX is a page-aligned linear
/// address plus comparison/include flags, ECX is stride in bit 31 and the
/// architectural extra-page count, and EDX is PCID[11:0] in bits 27:16 with
/// ASID in bits 15:0. Tarwin executes as the host/hypervisor, so the ASID
/// operand must be zero and the ASID-match flag is always set: otherwise the
/// broadcast could invalidate translations belonging to other ASID contexts.
/// Match flags bits 0...2 select VA/PCID/ASID respectively; bit 3 includes
/// globals, bit 4 restricts to final leaves, and bit 5 includes nested
/// translations. Bits 6...11 remain zero because they overlap the page-offset
/// field. TLBSYNC completion and CPU-migration exclusion are composition work.
@_semantics("tarwin.context.any")
public func x64InvlpgbOperands(
  va: UInt64, pcid: UInt16, pageCount: UInt16, stride: X64InvlpgbStride,
  matchVirtualAddress: Bool, matchPCID: Bool, includeGlobal: Bool,
  finalOnly: Bool, includeNested: Bool, la57: Bool
) -> (rax: UInt64, rcx: UInt64, rdx: UInt64)? {
  guard pageCount != 0, pcid & 0xf000 == 0 else { return nil }
  guard matchVirtualAddress || va == 0, matchPCID || pcid == 0 else { return nil }
  var flags: UInt64 = 1 << 2
  var address: UInt64 = 0
  if matchVirtualAddress {
    guard let canonical = x64InvlpgCanonical(va, la57: la57) else { return nil }
    flags |= 1
    address = canonical
  }
  if matchPCID { flags |= 1 << 1 }
  if includeGlobal { flags |= 1 << 3 }
  if finalOnly { flags |= 1 << 4 }
  if includeNested { flags |= 1 << 5 }
  return (
    address | flags,
    UInt64(stride.rawValue) << 31 | UInt64(pageCount - 1),
    UInt64(pcid) << 16
  )
}

/// All non-global host translations. This is the narrow architectural
/// equivalent of INVPCID type 3 when broadcast invalidation is available.
@_semantics("tarwin.context.any")
public func x64InvlpgbAllNonGlobalOperands() -> (rax: UInt64, rcx: UInt64, rdx: UInt64) {
  (1 << 2, 0, 0)
}

/// Every host translation including globals.
@_semantics("tarwin.context.any")
public func x64InvlpgbAllIncludingGlobalOperands() -> (rax: UInt64, rcx: UInt64, rdx: UInt64) {
  ((1 << 2) | (1 << 3), 0, 0)
}

/// Generation-driven selective invalidation for one published user leaf.
/// nil while the generation is unchanged or the leaf encoding still matches
/// the live policy; otherwise the INVLPG operand for exactly the stale page.
@_semantics("tarwin.context.any")
public func x64StaleLeafInvalidation(
  leaf: UInt64, va: UInt64, la57: Bool, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64
) -> UInt64? {
  guard publishedGeneration != currentGeneration,
    !x64UserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy)
  else { return nil }
  return x64InvlpgCanonical(va, la57: la57)
}
