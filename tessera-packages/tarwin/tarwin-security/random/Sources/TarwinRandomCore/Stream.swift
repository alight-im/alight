/// RFC 8439 section 2.3. Little-endian key words, 32-bit counter and 96-bit nonce.
@_semantics("tarwin.context.any")
func chachaBlock(
  _ k: InlineArray<8, UInt32>, _ counter: UInt32, _ n0: UInt32, _ n1: UInt32, _ n2: UInt32
)
  -> InlineArray<16, UInt32>
{
  let start: InlineArray<16, UInt32> = [
    0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574,
    k[0], k[1], k[2], k[3], k[4], k[5], k[6], k[7], counter, n0, n1, n2,
  ]
  var x = start
  @_semantics("tarwin.context.any")
  func rol(_ n: UInt32, _ r: Int) -> UInt32 { n << r | n >> (32 - r) }
  @_semantics("tarwin.context.any")
  func qr(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    x[a] &+= x[b]
    x[d] = rol(x[d] ^ x[a], 16)
    x[c] &+= x[d]
    x[b] = rol(x[b] ^ x[c], 12)
    x[a] &+= x[b]
    x[d] = rol(x[d] ^ x[a], 8)
    x[c] &+= x[d]
    x[b] = rol(x[b] ^ x[c], 7)
  }
  for _ in 0..<10 {
    qr(0, 4, 8, 12)
    qr(1, 5, 9, 13)
    qr(2, 6, 10, 14)
    qr(3, 7, 11, 15)
    qr(0, 5, 10, 15)
    qr(1, 6, 11, 12)
    qr(2, 7, 8, 13)
    qr(3, 4, 9, 14)
  }
  for i in 0..<16 { x[i] &+= start[i] }
  return x
}

/// Secret, exclusively owned state. Each block replaces the key with its
/// first half; only the second half is returned. Output is one continuous
/// sequence of those second halves: a partially consumed block keeps its
/// remaining bytes rather than advancing the key early, so the bytes produced
/// never depend on how a caller splits its fill requests. Never share across
/// threads.
public struct ChaChaStream: ~Copyable {
  private var key: InlineArray<8, UInt32>
  /// The unconsumed tail of the current output block. New tails are packed
  /// from index zero; delivery advances the offset and erases delivered bytes
  /// rather than moving the remainder on every small fill.
  private var pending = InlineArray<32, UInt8>(repeating: 0)
  private var pendingOffset = 0
  private var pendingCount = 0

  public init(keyWords: InlineArray<8, UInt32>) { key = keyWords }

  /// Erase the key and every undelivered output byte while the stream storage
  /// is still exclusively mutable. Owners call this before replacing or
  /// discarding a stream; Swift cannot promise stable mutable storage for an
  /// inline value inside `deinit`.
  public mutating func erase() {
    withUnsafeMutableBytes(of: &key) { volatileZeroBytes($0) }
    withUnsafeMutableBytes(of: &pending) { volatileZeroBytes($0) }
    pendingOffset = 0
    pendingCount = 0
  }

  public init?(seed: UnsafeRawBufferPointer) {
    guard seed.count == 32 else { return nil }
    key = .init(repeating: 0)
    for i in 0..<8 {
      key[i] = UInt32(littleEndian: seed.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))
    }
  }

  /// The number of fresh output blocks filling `byteCount` bytes would need.
  /// Bytes already generated but not yet delivered belong to the current
  /// block and therefore cost nothing. This is the exact budget unit of the
  /// kernel generator: output-length rounding per call would charge again
  /// for a block a sequence of small fills is still consuming.
  public func freshBlockCount(for byteCount: Int) -> Int {
    guard byteCount > pendingCount else { return 0 }
    let beyondPending = byteCount - pendingCount
    return beyondPending / 32 + (beyondPending % 32 == 0 ? 0 : 1)
  }

  /// Fill output and return how many fresh blocks were generated. Output of
  /// length zero generates none and leaves the stream position unchanged.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func fill(_ output: UnsafeMutableRawBufferPointer) -> Int {
    var position = 0
    var generated = 0
    while position < output.count {
      if pendingCount != 0 {
        let count = min(pendingCount, output.count - position)
        for index in 0..<count {
          output[position + index] = pending[pendingOffset + index]
        }
        withUnsafeMutableBytes(of: &pending) { storage in
          volatileZeroBytes(
            UnsafeMutableRawBufferPointer(
              rebasing: storage[pendingOffset..<(pendingOffset + count)]))
        }
        pendingOffset += count
        pendingCount -= count
        if pendingCount == 0 { pendingOffset = 0 }
        position += count
        continue
      }

      let block = chachaBlock(key, 0, 0, 0, 0)
      for index in 0..<8 { key[index] = block[index] }
      generated += 1
      let count = min(32, output.count - position)
      for index in 0..<count {
        output[position + index] = UInt8(
          truncatingIfNeeded: block[8 + index / 4] >> (8 * (index % 4)))
      }
      if count < 32 {
        pendingOffset = 0
        pendingCount = 32 - count
        for index in 0..<pendingCount {
          let blockIndex = count + index
          pending[index] = UInt8(
            truncatingIfNeeded: block[8 + blockIndex / 4] >> (8 * (blockIndex % 4)))
        }
      }
      position += count
    }
    return generated
  }
}
