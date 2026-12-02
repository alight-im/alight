/// A fixed two-level bit set of interrupt vectors. Finding the lowest set
/// vector reads one summary word and one leaf word, whatever the number of
/// vectors, so delivery cost does not grow with the number of lines.
struct HostedVectorSet {
  static let capacity = 4096
  private var summary: UInt64 = 0
  private var words: [UInt64]
  private(set) var count = 0

  init(vectors: Int) {
    precondition(vectors > 0 && vectors <= Self.capacity)
    words = [UInt64](repeating: 0, count: (vectors + 63) / 64)
  }

  var isEmpty: Bool { count == 0 }

  /// Returns false when the vector was already present.
  @discardableResult
  mutating func insert(_ vector: Int) -> Bool {
    let word = vector >> 6
    let bit = UInt64(1) << UInt64(vector & 63)
    guard words[word] & bit == 0 else { return false }
    words[word] |= bit
    summary |= UInt64(1) << UInt64(word)
    count += 1
    return true
  }

  @discardableResult
  mutating func remove(_ vector: Int) -> Bool {
    let word = vector >> 6
    let bit = UInt64(1) << UInt64(vector & 63)
    guard words[word] & bit != 0 else { return false }
    words[word] &= ~bit
    if words[word] == 0 { summary &= ~(UInt64(1) << UInt64(word)) }
    count -= 1
    return true
  }

  func contains(_ vector: Int) -> Bool {
    words[vector >> 6] & (UInt64(1) << UInt64(vector & 63)) != 0
  }

  /// Removes and returns the lowest vector, the highest delivery priority.
  mutating func popLowest() -> Int? {
    guard summary != 0 else { return nil }
    let word = summary.trailingZeroBitCount
    let vector = word << 6 | words[word].trailingZeroBitCount
    remove(vector)
    return vector
  }
}
