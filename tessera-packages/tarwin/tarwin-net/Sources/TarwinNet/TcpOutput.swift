import TarwinNetIPv6
/// Bytes of a pinned source that a stream sends without holding a copy
/// (Tarwin §21.2). The source is named by the owner's token; the stream
/// keeps only the range, and every transmission and retransmission of it
/// reads the pinned memory again.
public struct TcpReference: Equatable, Sendable {
  public var source: UInt64
  public var offset: Int
  public var count: Int
  public init(source: UInt64, offset: Int, count: Int) {
    self.source = source
    self.offset = offset
    self.count = count
  }
  func prefix(_ bytes: Int) -> TcpReference {
    TcpReference(source: source, offset: offset, count: min(bytes, count))
  }
  func dropFirst(_ bytes: Int) -> TcpReference {
    let n = min(bytes, count)
    return TcpReference(source: source, offset: offset + n, count: count - n)
  }
}

/// Move `length` bytes of the byte ring `bytes`, whose oldest byte is at
/// `head`, from the logical offset `from` to `to`. Both ranges lie inside
/// the ring's length in logical bytes (the caller checked the room). The
/// ranges may overlap; each byte is copied once.
func slideRingBytes(
  _ bytes: UnsafeMutableRawBufferPointer, head: Int, from: Int, to: Int, _ length: Int
) {
  guard length > 0, from != to, let base = bytes.baseAddress else { return }
  let capacity = bytes.count
  var left = length
  // Invariant: both ranges lie inside `capacity` logical bytes, so every
  // chunk below is inside `bytes`, and distinct logical offsets are
  // distinct bytes. Moving up copies the last chunk first and moving down
  // the first, so no byte is overwritten before it is read; a chunk and
  // its target may overlap, which `copyMemory` allows.
  if to > from {
    while left > 0 {
      let s = (head + from + left - 1) % capacity
      let d = (head + to + left - 1) % capacity
      let chunk = min(left, min(s + 1, d + 1))
      base.advanced(by: d + 1 - chunk).copyMemory(
        from: base.advanced(by: s + 1 - chunk), byteCount: chunk)
      left -= chunk
    }
  } else {
    var done = 0
    while left > 0 {
      let s = (head + from + done) % capacity
      let d = (head + to + done) % capacity
      let chunk = min(left, min(capacity - s, capacity - d))
      base.advanced(by: d).copyMemory(from: base.advanced(by: s), byteCount: chunk)
      done += chunk
      left -= chunk
    }
  }
}

/// A stream's payload that has not been transmitted, in order: bytes the
/// kernel owns and ranges of pinned sources (Tarwin §21.2). The owned bytes
/// are one byte ring and the ranges one ring of records, both in storage
/// the owner supplies; nothing here allocates. A write the bytes have no
/// room for, or a range no record is free for, is refused and changes
/// nothing. The run at the head is all owned bytes or one range, so one
/// segment is either. A copy names the same storage.
public struct TcpOutputRing {
  // Words: 0 mark of a formatted ring, 1 range records, 2 oldest record,
  // 3 records held, 4 where the owned bytes start, 5 owned bytes held,
  // 6 length of the bytes, 7 stream bytes ever appended, 8 ever removed.
  // Then four words a record: stream position, source, offset, count.
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  private static let header = 9
  private static let recordWords = 4
  private static let mark: UInt64 = 0x5463_704f_7574_5267

  /// The most range records and owned bytes one ring can be formatted for.
  public static var referenceBound: Int { 1 << 20 }
  public static var byteBound: Int { 1 << 30 }

  /// Words of storage for `references` queued ranges; nil outside
  /// 1...referenceBound.
  public static func storageWords(references: Int) -> Int? {
    guard references >= 1, references <= referenceBound else { return nil }
    return header + references * recordWords
  }

  /// Format `words` and `bytes` as an empty queue. Nil when the words are
  /// too few or the bytes are more than `byteBound`.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    references: Int
  ) {
    guard let needed = Self.storageWords(references: references), words.count >= needed,
      bytes.count <= Self.byteBound
    else { return nil }
    var at = 0
    while at < Self.header {
      words[at] = 0
      at += 1
    }
    words[0] = Self.mark
    words[1] = UInt64(references)
    words[6] = UInt64(bytes.count)
    self.words = words
    self.bytes = bytes
  }

  /// Use storage a queue was formatted in. Nil when the header does not
  /// describe a queue that fits `words` and `bytes`.
  public init?(
    attaching words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard words.count >= Self.header, words[0] == Self.mark,
      words[1] >= 1, words[1] <= UInt64(Self.referenceBound),
      words.count >= Self.header + Int(words[1]) * Self.recordWords,
      words[2] < words[1], words[3] <= words[1],
      words[6] == UInt64(bytes.count), bytes.count <= Self.byteBound,
      words[5] <= words[6], words[4] < max(words[6], 1),
      words[8] <= words[7], words[7] - words[8] >= words[5]
    else { return nil }
    self.words = words
    self.bytes = bytes
  }

  public var referenceCapacity: Int { Int(words[1]) }
  /// Ranges queued.
  public var referenceCount: Int { Int(words[3]) }
  public var byteCapacity: Int { Int(words[6]) }
  /// Owned bytes queued.
  public var ownedBytes: Int { Int(words[5]) }
  private var appended: UInt64 { words[7] }
  private var consumed: UInt64 { words[8] }

  /// Payload bytes queued, owned and referenced.
  public var count: Int { Int(appended - consumed) }
  public var isEmpty: Bool { appended == consumed }

  // Invariant for the record accessors: `index` is below the records
  // held, so the slot is below `referenceCapacity`, and both initializers
  // proved the words hold that many records.
  private func record(_ index: Int) -> Int {
    Self.header + ((Int(words[2]) + index) % referenceCapacity) * Self.recordWords
  }
  private func range(_ r: Int) -> TcpReference {
    TcpReference(source: words[r + 1], offset: Int(words[r + 2]), count: Int(words[r + 3]))
  }

  /// The range at the head, when the head is a range and not owned bytes.
  public var headReference: TcpReference? {
    guard referenceCount > 0 else { return nil }
    let r = record(0)
    return words[r] == consumed ? range(r) : nil
  }

  /// Length of the run at the head: the whole head range, or the owned
  /// bytes before the first range.
  public var headRun: Int {
    guard referenceCount > 0 else { return count }
    let r = record(0)
    return words[r] == consumed ? Int(words[r + 3]) : Int(words[r] - consumed)
  }

  /// Up to two pieces of the bytes: `length` bytes from the logical
  /// offset `from` (zero is the oldest owned byte).
  private func pieces(_ from: Int, _ length: Int) -> (
    first: UnsafeMutableRawBufferPointer, second: UnsafeMutableRawBufferPointer
  ) {
    let empty = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<0])
    guard length > 0 else { return (empty, empty) }
    // Invariant: callers pass a range inside `byteCapacity`, so both
    // pieces lie inside `bytes`.
    let start = (Int(words[4]) + from) % byteCapacity
    let first = min(length, byteCapacity - start)
    return (
      UnsafeMutableRawBufferPointer(rebasing: bytes[start..<start + first]),
      UnsafeMutableRawBufferPointer(rebasing: bytes[0..<length - first])
    )
  }

  /// The first owned byte when the head is owned bytes.
  public var firstByte: UInt8? {
    guard !isEmpty, headReference == nil else { return nil }
    // Invariant: the head is owned bytes, so at least one is held.
    return bytes[Int(words[4])]
  }

  /// The first `n` owned bytes in at most two pieces; nil unless the head
  /// is a run of at least `n` owned bytes.
  public func headBytes(_ n: Int) -> (first: PacketBytes, second: PacketBytes)? {
    guard n >= 0, headReference == nil, n <= headRun else { return nil }
    let held = pieces(0, n)
    return (
      PacketBytes(UnsafeRawBufferPointer(held.first)),
      PacketBytes(UnsafeRawBufferPointer(held.second))
    )
  }

  /// Queue a copy of `more` as the newest bytes. False, changing nothing,
  /// when the bytes have no room for all of it.
  public func append(_ more: PacketBytes) -> Bool {
    guard more.count <= byteCapacity - ownedBytes else { return false }
    let room = pieces(ownedBytes, more.count)
    var first = PacketWriter(room.first)
    var second = PacketWriter(room.second)
    // Both appends fit: the pieces are exactly `more.count` bytes.
    if let a = more.slice(0, room.first.count), let b = more.suffix(from: room.first.count) {
      _ = first.append(a)
      _ = second.append(b)
    }
    words[5] += UInt64(more.count)
    words[7] += UInt64(more.count)
    return true
  }

  /// Queue `range` as the newest payload. An empty range queues nothing.
  /// False, changing nothing, when no record is free.
  public func append(_ range: TcpReference) -> Bool {
    guard range.count > 0 else { return true }
    guard range.offset >= 0, referenceCount < referenceCapacity else { return false }
    words[3] += 1
    let r = record(referenceCount - 1)
    words[r] = appended
    words[r + 1] = range.source
    words[r + 2] = UInt64(range.offset)
    words[r + 3] = UInt64(range.count)
    words[7] += UInt64(range.count)
    return true
  }

  /// Remove the first `n` bytes of the head run. False, changing nothing,
  /// when the run is shorter.
  public func removeFirst(_ n: Int) -> Bool {
    guard n >= 0, n <= headRun else { return false }
    if referenceCount > 0, words[record(0)] == consumed {
      let r = record(0)
      if UInt64(n) == words[r + 3] {
        words[2] = (words[2] + 1) % words[1]
        words[3] -= 1
      } else {
        words[r] += UInt64(n)
        words[r + 2] += UInt64(n)
        words[r + 3] -= UInt64(n)
      }
    } else if n > 0 {
      words[4] = UInt64((Int(words[4]) + n) % byteCapacity)
      words[5] -= UInt64(n)
      if words[5] == 0 { words[4] = 0 }
    }
    words[8] += UInt64(n)
    return true
  }

  /// Move `length` owned bytes from the logical offset `from` to `to`.
  /// The ranges may overlap; each byte is copied once.
  private func slide(from: Int, to: Int, _ length: Int) {
    slideRingBytes(bytes, head: Int(words[4]), from: from, to: to, length)
  }

  /// Open (`open`) or close a gap in the owned bytes at every queued range
  /// of `source`, as long as the range. Each owned byte moves once.
  private func gaps(_ source: UInt64, total: Int, open: Bool) {
    if open {
      // From the newest: a run moves up by the gaps still to open below it.
      var shift = total
      var end = ownedBytes
      var position = appended
      var index = referenceCount
      while index > 0, shift > 0 {
        index -= 1
        let r = record(index)
        let run = Int(position - (words[r] + words[r + 3]))
        slide(from: end - run, to: end - run + shift, run)
        end -= run
        if words[r + 1] == source { shift -= Int(words[r + 3]) }
        position = words[r]
      }
    } else {
      // From the oldest: a run moves down by the gaps closed before it.
      var shift = 0
      var at = 0
      var position = consumed
      var index = 0
      while index < referenceCount {
        let r = record(index)
        let run = Int(words[r] - position)
        slide(from: at + shift, to: at, run)
        at += run
        if words[r + 1] == source { shift += Int(words[r + 3]) }
        position = words[r] + words[r + 3]
        index += 1
      }
      slide(from: at + shift, to: at, Int(appended - position))
    }
  }

  /// Replace every queued range of `source` with owned copies of its
  /// bytes, so the stream stops reading that memory. `read` copies the
  /// source's bytes from an offset into the room it is given and answers
  /// false when it cannot. False, with the queue as it was, when the bytes
  /// have no room for the copies or a read failed.
  public func adopt(
    _ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    var total = 0
    var index = 0
    while index < referenceCount {
      let r = record(index)
      if words[r + 1] == source { total += Int(words[r + 3]) }
      index += 1
    }
    guard total > 0 else { return true }
    guard total <= byteCapacity - ownedBytes else { return false }
    gaps(source, total: total, open: true)
    // Fill the gaps from the oldest.
    var at = 0
    var position = consumed
    var readable = true
    index = 0
    while index < referenceCount, readable {
      let r = record(index)
      at += Int(words[r] - position)
      position = words[r] + words[r + 3]
      if words[r + 1] == source {
        let length = Int(words[r + 3])
        let room = pieces(at, length)
        readable =
          read(Int(words[r + 2]), room.first)
          && (room.second.count == 0
            || read(Int(words[r + 2]) + room.first.count, room.second))
        at += length
      }
      index += 1
    }
    guard readable else {
      gaps(source, total: total, open: false)
      return false
    }
    // Keep the other ranges, in order.
    var kept = 0
    index = 0
    while index < referenceCount {
      let r = record(index)
      if words[r + 1] != source {
        let to = record(kept)
        if to != r {
          words[to] = words[r]
          words[to + 1] = words[r + 1]
          words[to + 2] = words[r + 2]
          words[to + 3] = words[r + 3]
        }
        kept += 1
      }
      index += 1
    }
    words[3] = UInt64(kept)
    words[5] += UInt64(total)
    return true
  }

  /// Forget everything queued.
  public func removeAll() {
    words[2] = 0
    words[3] = 0
    words[4] = 0
    words[5] = 0
    words[8] = words[7]
  }

  /// Move everything queued into `other`, which must be empty and hold
  /// it; this queue is then empty. False, changing nothing, otherwise.
  public func move(into other: TcpOutputRing) -> Bool {
    guard other.isEmpty, other.words.baseAddress != words.baseAddress,
      other.byteCapacity >= ownedBytes, other.referenceCapacity >= referenceCount
    else { return false }
    other.removeAll()
    let held = pieces(0, ownedBytes)
    let room = other.pieces(0, ownedBytes)
    var writer = PacketWriter(room.first)
    _ = writer.append(PacketBytes(UnsafeRawBufferPointer(held.first)))
    _ = writer.append(PacketBytes(UnsafeRawBufferPointer(held.second)))
    var index = 0
    while index < referenceCount {
      let r = record(index)
      let to = Self.header + index * Self.recordWords
      other.words[to] = words[r]
      other.words[to + 1] = words[r + 1]
      other.words[to + 2] = words[r + 2]
      other.words[to + 3] = words[r + 3]
      index += 1
    }
    other.words[3] = words[3]
    other.words[5] = words[5]
    other.words[7] = words[7]
    other.words[8] = words[8]
    removeAll()
    return true
  }
}
