/// Lowest set bit index, or nil for zero.
public func lowestSetBit(_ value: UInt64) -> Int? {
  value == 0 ? nil : value.trailingZeroBitCount
}

/// Highest set bit index, or nil for zero.
public func highestSetBit(_ value: UInt64) -> Int? {
  value == 0 ? nil : 63 - value.leadingZeroBitCount
}

/// Full-width 64-bit avalanche mix used by fixed kernel hash tables. This is
/// the splitmix64 finalizer: a small documented bit-mixing permutation with
/// no allocation, data-dependent control flow or runtime-library dependency.
/// It is a hash distributor, not a cryptographic MAC; callers seeding it must
/// keep the seed inside the kernel.
public func kernelMix64(_ input: UInt64) -> UInt64 {
  var value = input
  value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
  value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
  return value ^ (value >> 31)
}

/// A fixed bitmap over caller-owned words. The storage must stay pinned and
/// exclusively owned by this value; bits are never allocated implicitly.
public struct FixedBitset: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  public var capacity: Int { words.count * 64 }

  /// Pin `words` for the bitset's lifetime. They are zeroed once here; later
  /// mutation is only through this bitset or another non-overlapping one.
  @unsafe public init(words: UnsafeMutableBufferPointer<UInt64>) {
    self.words = words
    for i in words.indices { words[i] = 0 }
  }

  public func contains(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    return words[bit / 64] & (UInt64(1) << UInt64(bit % 64)) != 0
  }

  public mutating func set(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    words[bit / 64] |= UInt64(1) << UInt64(bit % 64)
    return true
  }

  public mutating func clear(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    words[bit / 64] &= ~(UInt64(1) << UInt64(bit % 64))
    return true
  }

  public func firstSet() -> Int? { firstBit(set: true) }
  public func firstClear() -> Int? { firstBit(set: false) }

  private func firstBit(set wanted: Bool) -> Int? {
    for i in words.indices {
      let word = wanted ? words[i] : ~words[i]
      if word != 0 { return i * 64 + word.trailingZeroBitCount }
    }
    return nil
  }
}
