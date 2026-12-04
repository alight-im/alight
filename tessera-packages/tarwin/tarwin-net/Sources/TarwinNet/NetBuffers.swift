/// A kernel snapshot of already pinned writable spans, not user descriptors
/// (decision NET-081). The spans are immutable once added: their addresses
/// and lengths are words the owner supplies, and nothing in this file
/// allocates. Consumption is a cursor in the value, so a copy of a
/// `NetScatter` is an independent reader of the same spans — copying one
/// costs the words of the handle, never the spans.
///
/// Word layout: word 0 is the number of spans added, word 1 the total byte
/// capacity, and each span is then two words, its base address and its
/// length in bytes.
public struct NetScatter {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private var index = 0, offset = 0

  /// The words a scatter of exactly `spans` spans needs; nil when `spans`
  /// cannot be stored. A scatter always has at least one span.
  public static func storageWords(spans: Int) -> Int? {
    guard spans > 0, spans <= (Int.max - 2) / 2 else { return nil }
    return 2 + 2 * spans
  }

  /// Format `words` as a scatter with room for exactly `spans` spans, none
  /// yet added.
  public init?(formatting words: UnsafeMutableBufferPointer<UInt64>, spans: Int) {
    guard let needed = NetScatter.storageWords(spans: spans), words.count == needed
    else { return nil }
    for i in words.indices { words[i] = 0 }
    self.words = words
  }

  /// The scatter of storage `formatting` or a copy of one made. nil when
  /// the words are not a formatted scatter. A copy names the same spans.
  public init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= 2, words.count % 2 == 0, words[0] <= UInt64((words.count - 2) / 2)
    else { return nil }
    self.words = words
  }

  private var added: Int {
    get { Int(words[0]) }
    nonmutating set { words[0] = UInt64(newValue) }
  }
  /// Room for spans this storage was formatted with.
  public var spanLimit: Int { (words.count - 2) / 2 }
  /// Spans added so far.
  public var spanCount: Int { added }

  /// Total byte capacity of the spans added.
  public var capacity: Int { Int(words[1]) }

  /// Add one pinned span. False when the scatter is full, the span is
  /// nonempty without memory, or its bytes overflow the total capacity.
  /// An empty span is kept and skipped over when copying, exactly as a
  /// zero-length vector of a submission is.
  @discardableResult
  public func add(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
    guard added < spanLimit, buffer.isEmpty || buffer.baseAddress != nil,
      buffer.count <= Int.max - capacity
    else { return false }
    let at = 2 + 2 * added
    words[at] = UInt64(UInt(bitPattern: buffer.baseAddress))
    words[at + 1] = UInt64(buffer.count)
    words[1] = UInt64(capacity + buffer.count)
    added += 1
    return true
  }

  private func spanLength(_ i: Int) -> Int { Int(words[2 + 2 * i + 1]) }

  private func spanBase(_ i: Int) -> UnsafeMutableRawPointer {
    // Invariant: a span being copied into is nonempty, and `add` admitted it
    // only with memory, which the owner keeps pinned for the scatter's life.
    UnsafeMutableRawPointer(bitPattern: UInt(words[2 + 2 * i]))!
  }

  /// Copy `bytes` to the destinations in order; they have room for it.
  public mutating func copy(_ bytes: PacketBytes) {
    var i = 0
    while i < bytes.count {
      while index < added && offset >= spanLength(index) {
        index += 1
        offset = 0
      }
      precondition(index < added, "scatter copy beyond the spans' capacity")
      let length = spanLength(index)
      let n = min(bytes.count - i, length - offset)
      spanBase(index).advanced(by: offset).copyMemory(
        from: bytes.base.baseAddress!.advanced(by: i), byteCount: n)
      i += n
      offset += n
    }
  }
}

/// LibTessera §15.2: store scalar fields little-endian and address octets in
/// network order. The record is endpoint-surface evidence: 32 bytes, family
/// at 0, port at 4, address octets at 8, and for a link-local IPv6 peer the
/// interface at 24 with the scope marker at 6.
public func storePeer(
  _ address: NetAddress, port: UInt16, interface: UInt32, to b: UnsafeMutableRawBufferPointer
) {
  precondition(b.count == 32, "a peer record is 32 bytes")
  for i in 0..<32 { b[i] = 0 }
  b[0] = address.isV6 ? 1 : 0
  b[4] = UInt8(truncatingIfNeeded: port)
  b[5] = UInt8(port >> 8)
  for i in 0..<address.count { b[8 + i] = address[i] }
  if address.isLinkLocalV6 {
    b[6] = 1
    for i in 0..<4 { b[24 + i] = UInt8(truncatingIfNeeded: interface >> (8 * i)) }
  }
}
