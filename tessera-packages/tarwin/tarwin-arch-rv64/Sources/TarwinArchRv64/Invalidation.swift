import KCore

/// SFENCE.VMA operands: rs1 is the page-aligned virtual address or zero for
/// every address, rs2 the ASID or zero for every ASID. The fence ordering and
/// cross-hart shootdown coordination are composition work, never implied by
/// constructing operands.
public func rvSfenceVmaOperands(va: UInt64, asid: UInt16) -> (rs1: UInt64, rs2: UInt64)? {
  if va == 0 && asid == 0 { return (0, 0) }
  guard va != 0, va & 4095 == 0, va < (UInt64(1) << 63) else { return nil }
  return (va, UInt64(asid))
}

/// Generation-driven selective invalidation for one published user leaf.
/// nil while the generation is unchanged or the leaf encoding still matches
/// the live policy; otherwise the exact single-page operands.
public func rvStaleLeafInvalidation(
  leaf: UInt64, va: UInt64, asid: UInt16, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64
) -> (rs1: UInt64, rs2: UInt64)? {
  guard publishedGeneration != currentGeneration,
    !rvUserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy)
  else { return nil }
  return rvSfenceVmaOperands(va: va, asid: asid)
}
