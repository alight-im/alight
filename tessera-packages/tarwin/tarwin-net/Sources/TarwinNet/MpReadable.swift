import TarwinNetIPv6
/// Ordered reassembled payload of one multipath session waiting for the
/// endpoint, in byte storage the owner supplies (decision NET-122). The
/// ring is the memory geometry behind the pipe's receive budget: admission
/// never accepts more than the budget, and the budget never exceeds this
/// storage, so an append the ring refuses is an owner-invariant violation,
/// never wire loss. Nothing here allocates; a copy names the same storage
/// with an independent cursor, exactly as copying the array form did not
/// share bytes only because nothing ever copied a live pipe.
public struct MpReadableRing {
  private let bytes: UnsafeMutableRawBufferPointer
  /// Index of the oldest held byte. Meaningless while `length` is zero.
  private var head = 0
  private var length = 0

  /// The most bytes one ring can be formatted over. The pipe's receive
  /// budget is protocol-capped far below this, so the bound only refuses
  /// geometry mistakes.
  public static var byteBound: Int { 1 << 30 }

  /// Format an empty ring over `bytes`. Nil when the memory is empty or
  /// beyond the bound: a zero-capacity ring can hold no payload, so it is
  /// a geometry mistake rather than a degenerate object.
  public init?(_ bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count >= 1, bytes.count <= Self.byteBound else { return nil }
    self.bytes = bytes
  }

  public var capacity: Int { bytes.count }
  public var count: Int { length }
  public var remaining: Int { bytes.count - length }

  /// Append the whole source atomically. False, changing nothing, when the
  /// bytes have no room: admission is the pipe's budget check before the
  /// mapping enters the session plane, so reaching this with insufficient
  /// room means owner memory smaller than the budget it configured.
  public mutating func append(_ source: UnsafeRawBufferPointer) -> Bool {
    guard source.count <= bytes.count - length else { return false }
    guard source.count > 0, let src = source.baseAddress, let dst = bytes.baseAddress
    else { return true }
    let capacity = bytes.count
    // Invariant: length < capacity here because the guard passed and
    // capacity >= 1, so tail is a valid index.
    let tail = (head + length) % capacity
    let first = min(source.count, capacity - tail)
    dst.advanced(by: tail).copyMemory(from: src, byteCount: first)
    if first < source.count {
      dst.copyMemory(from: src.advanced(by: first), byteCount: source.count - first)
    }
    length += source.count
    return true
  }

  /// Copy the oldest bytes without consuming them. Returns the count
  /// written: the smallest of `limit`, the bytes held and the destination.
  public func copyPrefix(upTo limit: Int, into dest: UnsafeMutableRawBufferPointer) -> Int {
    let n = min(min(limit, length), dest.count)
    guard n > 0, let dst = dest.baseAddress, let src = bytes.baseAddress else { return 0 }
    let capacity = bytes.count
    // Invariant: length > 0 makes head a valid index, and n <= length.
    let first = min(n, capacity - head)
    dst.copyMemory(from: src.advanced(by: head), byteCount: first)
    if first < n {
      dst.advanced(by: first).copyMemory(from: src, byteCount: n - first)
    }
    return n
  }

  /// Copy the oldest bytes and consume them. Same count rule as
  /// `copyPrefix`; a short destination consumes only what it took.
  public mutating func readPrefix(upTo limit: Int, into dest: UnsafeMutableRawBufferPointer) -> Int {
    let n = copyPrefix(upTo: limit, into: dest)
    consume(n)
    return n
  }

  /// Drop the oldest `n` bytes, clamped to what the ring holds.
  public mutating func consume(_ n: Int) {
    let dropped = min(n, length)
    guard dropped > 0 else { return }
    length -= dropped
    head = length == 0 ? 0 : (head + dropped) % bytes.count
  }

  /// Drop everything. Fast close and infinite fallback discard reassembly
  /// output this way; the storage is unchanged and immediately reusable.
  public mutating func removeAll() {
    head = 0
    length = 0
  }
}
