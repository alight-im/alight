/// First canonical address in the x64 kernel half. In both four- and
/// five-level paging this boundary is also the first address whose top-level
/// index is 256, so upper-half root indices can be shared without touching a
/// user-half index.
@_semantics("tarwin.context.any")
public func x64KernelHalfBase(la57: Bool) -> UInt64 {
  let bits: UInt64 = la57 ? 56 : 47
  return ~((UInt64(1) << bits) - 1)
}

/// Whether `address` is canonical in the x64 kernel half for the selected
/// paging mode. The canonical upper half is contiguous through UInt64.max.
@_semantics("tarwin.context.any")
public func x64CanonicalKernelAddress(_ address: UInt64, la57: Bool) -> Bool {
  address >= x64KernelHalfBase(la57: la57)
}
