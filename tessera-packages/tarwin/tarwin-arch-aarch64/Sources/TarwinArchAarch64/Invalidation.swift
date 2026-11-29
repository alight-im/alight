import KCore

/// TLBI operation selection for stage-1 EL1&0 invalidation at EL2. Leaf-exact
/// forms end in ALLE/VALE; the IS forms are the inner-shareable broadcasts the
/// composition uses when more than one CPU may hold the translation. The
/// instruction encoding and DSB/ISB ordering belong to the executing
/// assembler; cross-core shootdown coordination is composition work, never
/// implied by constructing an operand.
public enum ArmTlbiOp: UInt8, Equatable, Sendable {
  /// One page, all levels: TLB entries caching any level of the walk.
  case vae1is = 1
  /// One page, leaf level only — exact when a single leaf attribute changed.
  case vale1is = 2
  /// Every translation of one ASID.
  case aside1is = 3
  /// Everything: only when no narrower form is exact.
  case vmalle1is = 4
}

/// TLBI register operand: ASID in bits [63:48], VA[55:12] in bits [43:0].
/// TTL stays zero — a level hint is an optimization, never correctness.
/// vmalle1is carries no operand at all.
public func armTlbiOperand(_ op: ArmTlbiOp, va: UInt64, asid: UInt16) -> UInt64? {
  switch op {
  case .vmalle1is:
    return va == 0 && asid == 0 ? 0 : nil
  case .aside1is:
    guard va == 0 else { return nil }
    return UInt64(asid) << 48
  case .vae1is, .vale1is:
    guard va < (UInt64(1) << 56), va & 16383 == 0 else { return nil }
    return (UInt64(asid) << 48) | (va >> 12)
  }
}

/// Generation-driven selective invalidation for one published user leaf.
/// Nothing is invalidated while the object's generation is unchanged — the
/// published attribute is still the live one. Once the generation moves, a
/// leaf whose encoding no longer matches the current policy is stale and the
/// answer is the leaf-exact operand; a leaf that still matches was never
/// published with a wrong attribute and must not be invalidated spuriously.
/// nil means no invalidation is required.
public func armStaleLeafInvalidation(
  leaf: UInt64, va: UInt64, asid: UInt16, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64
) -> (ArmTlbiOp, UInt64)? {
  guard publishedGeneration != currentGeneration,
    !armUserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy),
    let operand = armTlbiOperand(.vale1is, va: va, asid: asid)
  else { return nil }
  return (.vale1is, operand)
}
