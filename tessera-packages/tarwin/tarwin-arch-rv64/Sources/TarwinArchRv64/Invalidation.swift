import KCore

/// The architected stage-1 invalidation operation used for one command.
/// SINVAL.VMA is the fine-grained leaf operation required with Svinval;
/// SFENCE.VMA remains the correct whole-context operation because SINVAL
/// invalidates leaf translations only.
public enum RvVmaInvalidationOperation: UInt8, Equatable, Sendable {
  case sfenceVma = 1
  case sinvalVma = 2
}

/// Whether `va` is canonical in the selected supervisor translation mode.
/// Sv48 sign-extends bit 47 and Sv57 sign-extends bit 56. This predicate is
/// shared by exact invalidation: a non-canonical operand cannot name a
/// translation Tarwin published and must not silently become a wider or
/// implementation-defined invalidation.
@_semantics("tarwin.context.any")
public func rvCanonicalAddress(_ va: UInt64, sv57: Bool) -> Bool {
  let bits: UInt64 = sv57 ? 56 : 47
  let sign = (va >> bits) & 1
  let upper = va >> (bits + 1)
  let expected: UInt64 = sign == 1 ? (UInt64.max >> (bits + 1)) : 0
  return upper == expected
}

/// SFENCE.VMA/SINVAL.VMA operands: rs1 is the page-aligned canonical virtual
/// address or zero for every address, rs2 the ASID. Zero stands for "every
/// address" only in this pair: the assembly primitive turns it into the
/// instruction form that names register x0, which is what the architecture
/// means by it (a register holding zero is the page at address zero).
/// The fence ordering and cross-hart shootdown coordination are composition
/// work, never implied by constructing operands.
@_semantics("tarwin.context.any")
public func rvSfenceVmaOperands(
  va: UInt64, asid: UInt16, sv57: Bool = false
) -> (rs1: UInt64, rs2: UInt64)? {
  if va == 0 { return (0, UInt64(asid)) }
  guard va & 4095 == 0, rvCanonicalAddress(va, sv57: sv57) else { return nil }
  return (va, UInt64(asid))
}

/// One specific user leaf invalidation. When the mandatory Svinval extension
/// is present this is SINVAL.VMA; without it (a machine Tarwin refuses during
/// feature validation, but a useful serializer boundary for diagnostics) it
/// degrades to the broader SFENCE.VMA form rather than skipping invalidation.
@_semantics("tarwin.context.any")
public func rvLeafVmaInvalidation(
  va: UInt64, asid: UInt16, svinval: Bool = true, sv57: Bool = false
) -> (operation: RvVmaInvalidationOperation, rs1: UInt64, rs2: UInt64)? {
  guard va != 0, let operands = rvSfenceVmaOperands(va: va, asid: asid, sv57: sv57) else { return nil }
  return (svinval ? .sinvalVma : .sfenceVma, operands.rs1, operands.rs2)
}

/// Generation-driven selective invalidation for one published user leaf.
/// nil while the generation is unchanged or the leaf encoding still matches
/// the live policy; otherwise the exact single-page leaf operation.
@_semantics("tarwin.context.any")
public func rvStaleLeafInvalidation(
  leaf: UInt64, va: UInt64, asid: UInt16, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64, svinval: Bool = true, sv57: Bool = false
) -> (operation: RvVmaInvalidationOperation, rs1: UInt64, rs2: UInt64)? {
  guard publishedGeneration != currentGeneration,
    !rvUserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy)
  else { return nil }
  return rvLeafVmaInvalidation(va: va, asid: asid, svinval: svinval, sv57: sv57)
}
