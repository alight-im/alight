/// Bounded translation-context identity space (aarch64/rv64 ASID, x64 PCID).
/// Caller-owned fixed bitmap storage; allocation is lowest-free-first. Reuse
/// is exact only because freeing a context requires the composition to have
/// invalidated every translation of the retired identity first — that
/// invalidation is composition work, never implied by releasing here.
/// Hardware widths are boot inputs because they are fixed for the machine:
/// aarch64 ASID 8 or 16 bits by TCR.AS, rv64 ASID up to 16 bits, x64 PCID
/// 12 bits.
@safe
public struct ContextIDSpace: ~Copyable {
  private let bits: UnsafeMutableBufferPointer<UInt64>
  public let capacity: Int

  // Invariant: The caller hands over `bits` for the space's lifetime; it is
  // written only over its own `indices`.
  @_semantics("tarwin.context.any")
  public init?(bits: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard capacity != 0, capacity <= 65536,
      bits.count >= (capacity + 63) / 64
    else { return nil }
    for i in bits.indices { unsafe bits[i] = 0 }
    unsafe self.bits = unsafe bits
    self.capacity = capacity
  }

  @_semantics("tarwin.context.any")
  private func mask(_ id: UInt16) -> (word: Int, bit: UInt64) {
    (Int(id) / 64, UInt64(1) << (id % 64))
  }

  // Invariant: Indexes `bits` only with members of `bits.indices`.
  @_semantics("tarwin.context.any")
  public var activeCount: Int {
    var n = 0
    for i in unsafe bits.indices { unsafe n += bits[i].nonzeroBitCount }
    return n
  }

  // Invariant: Indexes `bits` only with members of `bits.indices`.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt16? {
    for word in unsafe bits.indices {
      guard unsafe bits[word] != .max else { continue }
      var bit: UInt64 = 1
      var shift = 0
      while shift < 64 {
        if unsafe bits[word] & bit == 0 {
          let id = word * 64 + shift
          guard id < capacity, id <= Int(UInt16.max) else { return nil }
          unsafe bits[word] |= bit
          return UInt16(id)
        }
        bit <<= 1
        shift += 1
      }
    }
    return nil
  }

  // Invariant: `id` was checked to be below `capacity`, and the initializer
  // checked that `bits` holds at least `(capacity + 63) / 64` words, so the
  // word `id / 64` exists.
  @_semantics("tarwin.context.any")
  public mutating func release(_ id: UInt16) -> Bool {
    guard Int(id) < capacity else { return false }
    let m = mask(id)
    guard unsafe bits[m.word] & m.bit != 0 else { return false }
    unsafe bits[m.word] &= ~m.bit
    return true
  }

  // Invariant: `id` was checked to be below `capacity`, and the initializer
  // checked that `bits` holds at least `(capacity + 63) / 64` words, so the
  // word `id / 64` exists.
  @_semantics("tarwin.context.any")
  public func contains(_ id: UInt16) -> Bool {
    guard Int(id) < capacity else { return false }
    let m = mask(id)
    return unsafe bits[m.word] & m.bit != 0
  }
}
