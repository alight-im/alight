/// A.5 server-originated watch events (Tarwin section 20.4, decision ST-078).
/// The output share of a `watch` completion holds a sequence of these
/// records, exactly `produced` bytes in all. A server completes an armed
/// `watch` request when at least one event is ready, and the kernel re-arms
/// it; a server that never has outside changes to report answers
/// `unsupported` once and is never asked again. A server that cannot hold
/// every event that happened emits one overflow record: the consumers of the
/// volume's watches rescan rather than reconstruct an ordering.
///
/// One record, all little-endian:
///
/// | Offset | Type | Meaning |
/// |---:|---|---|
/// |0|u16|size: total record bytes, a multiple of 8, at least 24|
/// |2|u16|mask: the change bits, nonzero; zero in the overflow record|
/// |4|u16|name byte count, 0…255|
/// |6|u16|rename pairing cookie: nonzero exactly for `renamed`|
/// |8|u64|node: the subject of the change, nonzero|
/// |16|u64|object: the node the event concerns, nonzero|
/// |24|bytes|name followed by zero padding to `size`|
///
/// The overflow record is size 24 with every other field zero. The mask bits
/// are LibTessera's (section 13.3): created 1<<0, deleted 1<<1, modified
/// 1<<2, renamed 1<<3, attributesChanged 1<<4; every other bit is malformed.
public enum FsWatchEventMask {
  public static let created: UInt16 = 1 << 0
  public static let deleted: UInt16 = 1 << 1
  public static let modified: UInt16 = 1 << 2
  public static let renamed: UInt16 = 1 << 3
  public static let attributesChanged: UInt16 = 1 << 4
  public static let eventBits: UInt16 =
    created | deleted | modified | renamed | attributesChanged
}

public struct FsWatchEvent {
  public let size: Int
  public let mask: UInt16
  public let nameCount: Int
  public let cookie: UInt16
  public let node: UInt64
  public let object: UInt64
  /// The name bytes of this record, borrowed from the share it was decoded
  /// from; empty for the overflow record and for nameless changes.
  public let name: UnsafeBufferPointer<UInt8>
  /// True for the overflow record: events were lost, consumers rescan.
  public let overflow: Bool

  /// One validated event record at the start of `bytes`. Nil when the bytes
  /// do not hold one whole well-formed record. Names of directory events are
  /// single components: nonempty, no NUL or slash, never `.` or `..`.
  public init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count >= 24 else { return nil }
    func u16(_ at: Int) -> UInt16 {
      UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }
    func u64(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<8 { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
      return value
    }
    let size = Int(u16(0))
    let mask = u16(2)
    let nameCount = Int(u16(4))
    let cookie = u16(6)
    let node = u64(8)
    let object = u64(16)
    guard size >= 24, size & 7 == 0, size <= bytes.count, nameCount <= 255,
      size >= 24 + nameCount
    else { return nil }
    self.size = size
    if mask == 0 {
      // The overflow record is exactly size 24 and otherwise all zero.
      guard size == 24, nameCount == 0, cookie == 0, node == 0, object == 0
      else { return nil }
      self.mask = 0
      self.nameCount = 0
      self.cookie = 0
      self.node = 0
      self.object = 0
      self.name = UnsafeBufferPointer(start: nil, count: 0)
      self.overflow = true
      return
    }
    guard mask & ~FsWatchEventMask.eventBits == 0, node != 0, object != 0,
      (mask & FsWatchEventMask.renamed != 0) == (cookie != 0)
    else { return nil }
    if nameCount != 0 {
      guard let base = bytes.baseAddress else { return nil }
      for index in 0..<nameCount {
        let byte = base[24 + index]
        guard byte != 0, byte != UInt8(ascii: "/") else { return nil }
      }
      guard !(nameCount == 1 && bytes[24] == UInt8(ascii: ".")),
        !(nameCount == 2 && bytes[24] == UInt8(ascii: ".") && bytes[25] == UInt8(ascii: "."))
      else { return nil }
      self.name = UnsafeBufferPointer(start: base + 24, count: nameCount)
    } else {
      self.name = UnsafeBufferPointer(start: nil, count: 0)
    }
    // Padding is part of the wire contract: nonzero padding is malformed.
    for index in 24 + nameCount..<size where bytes[index] != 0 { return nil }
    self.mask = mask
    self.nameCount = nameCount
    self.cookie = cookie
    self.node = node
    self.object = object
    self.overflow = false
  }

  /// Encode one event record into `output`; the byte count produced, or nil
  /// when the event or the room is invalid. Every padding byte is written.
  /// `mask` uses the same bits as the kernel masks (they are LibTessera's).
  public static func encode(
    into output: UnsafeMutableBufferPointer<UInt8>, mask: UInt16, node: UInt64, object: UInt64,
    cookie: UInt16, name: UnsafeBufferPointer<UInt8>
  ) -> Int? {
    guard node != 0, object != 0, mask != 0, mask & ~FsWatchEventMask.eventBits == 0,
      name.count <= 255, (mask & FsWatchEventMask.renamed != 0) == (cookie != 0)
    else { return nil }
    if name.count != 0 {
      for byte in name {
        guard byte != 0, byte != UInt8(ascii: "/") else { return nil }
      }
      guard !(name.count == 1 && name[0] == UInt8(ascii: ".")),
        !(name.count == 2 && name[0] == UInt8(ascii: ".") && name[1] == UInt8(ascii: "."))
      else { return nil }
    }
    let size = (24 + name.count + 7) & ~7
    guard output.count >= size else { return nil }
    for index in 0..<size { output[index] = 0 }
    output[0] = UInt8(truncatingIfNeeded: size)
    output[1] = UInt8(truncatingIfNeeded: size >> 8)
    output[2] = UInt8(truncatingIfNeeded: mask)
    output[3] = UInt8(truncatingIfNeeded: mask >> 8)
    output[4] = UInt8(truncatingIfNeeded: name.count)
    output[5] = UInt8(truncatingIfNeeded: name.count >> 8)
    output[6] = UInt8(truncatingIfNeeded: cookie)
    output[7] = UInt8(truncatingIfNeeded: cookie >> 8)
    for index in 0..<8 {
      output[8 + index] = UInt8(truncatingIfNeeded: node >> UInt64(index * 8))
      output[16 + index] = UInt8(truncatingIfNeeded: object >> UInt64(index * 8))
    }
    for index in 0..<name.count { output[24 + index] = name[index] }
    return size
  }

  /// Encode the overflow record.
  public static func encodeOverflow(into output: UnsafeMutableBufferPointer<UInt8>) -> Int? {
    guard output.count >= 24 else { return nil }
    for index in 0..<24 { output[index] = 0 }
    output[0] = 24
    return 24
  }
}

/// Walk the validated event records of one completed watch share: `bytes` is
/// exactly the produced count. Yields each record; false stops the walk.
/// The result is false when `body` stopped it and nil when the stream is
/// malformed — a partial or ill-formed record is damage, never a shorter
/// stream.
public func fsForEachWatchEvent(
  in bytes: UnsafeBufferPointer<UInt8>, body: (borrowing FsWatchEvent) -> Bool
) -> Bool? {
  var at = 0
  while at < bytes.count {
    guard let base = bytes.baseAddress,
      let event = FsWatchEvent(
        bytes: UnsafeBufferPointer(start: base + at, count: bytes.count - at))
    else { return nil }
    if !body(event) { return false }
    at += event.size
  }
  return true
}
