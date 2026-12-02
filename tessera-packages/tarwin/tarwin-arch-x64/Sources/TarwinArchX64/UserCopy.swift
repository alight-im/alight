/// Bounded user-word copy helpers for the x64 §10.3 syscall boundary.
/// The actual access must be the privileged STAC/CLAC primitive with its
/// exact fault fixup; these helpers own only span validation, iteration and
/// the no-partial-read result contract.

private func x64UserWordSpan(
  _ address: UInt64, _ range: Range<UInt64>, _ count: Int, la57: Bool
) -> Bool {
  let limit = UInt64(1) << (la57 ? 56 : 47)
  return count > 0 && address & 7 == 0 && range.lowerBound >= UInt64(1) << 32
    && range.upperBound <= limit && range.contains(address)
    && UInt64(count) <= (range.upperBound - address) / 8
}

/// Read `words.count` aligned user words inside `range`.  A fault anywhere
/// zeroes the complete destination before reporting failure, so a caller can
/// never publish a partial kernel-object or syscall result as a complete one.
@unsafe public func copyX64UserWords(
  from address: UInt64, range: Range<UInt64>, la57: Bool = false,
  into words: UnsafeMutableBufferPointer<UInt64>,
  load: (UInt64, UnsafeMutablePointer<UInt64>) -> Bool
) -> Bool {
  guard let out = words.baseAddress, x64UserWordSpan(address, range, words.count, la57: la57)
  else { return false }
  for index in words.indices {
    if !load(address + UInt64(index) * 8, out + index) {
      for zero in words.indices { out[zero] = 0 }
      return false
    }
  }
  return true
}

/// Write aligned user words inside `range`.  A completed user store is not
/// rolled back after a later fault; the caller reports failure rather than a
/// complete write, matching the copy-routine contract.
@unsafe public func writeX64UserWords(
  to address: UInt64, range: Range<UInt64>, la57: Bool = false,
  from words: UnsafeBufferPointer<UInt64>,
  store: (UInt64, UInt64) -> Bool
) -> Bool {
  guard words.baseAddress != nil, x64UserWordSpan(address, range, words.count, la57: la57)
  else { return false }
  for index in words.indices {
    guard store(address + UInt64(index) * 8, words[index]) else { return false }
  }
  return true
}
