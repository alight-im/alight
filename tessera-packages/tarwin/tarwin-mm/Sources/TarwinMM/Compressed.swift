import KCore

// Raw LZ4 blocks, without an embedded size. The pager supplies private,
// non-overlapping buffers and the authenticated logical size (page + tags).
// Scratch is a per-operation 4096-entry dictionary; no allocation or sleep.
// On failure output is unpublished and must be discarded.
/// Fixed scratch mapping four-byte input prefixes to their most recent input
/// position during one LZ4 compression.
///
/// The codec uses positions plus one so zero can mean "no candidate". A
/// conforming table is exclusively owned by one compression, is cleared at
/// compression entry and performs no allocation or sleeping operation. Values
/// are evidence only: a stale or colliding candidate is checked byte-for-byte
/// before it may become a match.
public protocol MatchTable {
  /// Remove every candidate recorded by a previous compression.
  mutating func clear()
  /// Return the position-plus-one candidate for `bucket`, or zero for none.
  func previous(_ bucket: UInt16) -> UInt16
  /// Record `positionPlusOne` as the most recent candidate for `bucket`.
  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16)
}

/// Reusable per-worker scratch, exclusively held for an entire compression.
public struct PageMatchTable: MatchTable {
  private let entries: RecordTable<UInt16>
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(_ entries: UnsafeMutableBufferPointer<UInt16>) {
    guard entries.count == 4096 else { return nil }
    self.entries = unsafe RecordTable(entries)  // Invariant: the count check above makes the storage exactly the caller-owned 4096-entry table, kept allocated for the structure's life.
  }
  public mutating func clear() { for i in entries.indices { entries[i] = 0 } }
  public func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }
  public mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

/// Result of producing one compressed block.
///
/// `ok == false` means no complete block was produced and `count` is zero;
/// bytes already written to the destination are scratch and have no backing
/// meaning. When `ok` is true, `count` is the exact byte count of the complete
/// block at the beginning of the destination.
public struct BlockSize {
  public internal(set) var ok: Bool
  public internal(set) var count: UInt64
}

func noBlock() -> BlockSize { return BlockSize(ok: false, count: 0) }

func wordAt<S: ByteSource>(_ input: S, p: UInt64) -> UInt64 {
  return UInt64(input.byteAt(p)) | (UInt64(input.byteAt(p + 1)) << 8)
    | (UInt64(input.byteAt(p + 2)) << 16) | (UInt64(input.byteAt(p + 3)) << 24)
}

func emitLength<D: ByteBuffer>(_ output: inout D, cursor: inout UInt64, n: UInt64) {
  var extra = n - 15
  while extra >= 255 {
    output.putByte(cursor, value: 255)
    cursor += 1
    extra -= 255
  }
  output.putByte(cursor, value: UInt8(extra))
  cursor += 1
}

func extBytes(_ n: UInt64) -> UInt64 {
  if n < 15 { return 0 }
  return (n - 15) / 255 + 1
}

func sequence<S: ByteSource, D: ByteBuffer>(
  _ input: S, output: inout D, cursor: inout UInt64, literalAt: UInt64, literals: UInt64,
  distance: UInt64, matched: UInt64
) -> Bool {
  let code = distance == 0 ? UInt64(0) : matched - 4
  var need = 1 + extBytes(literals) + literals
  if distance != 0 { need += 2 + extBytes(code) }
  if need > output.byteCount() - cursor { return false }
  let hi = literals < 15 ? literals : UInt64(15)
  let lo = code < 15 ? code : UInt64(15)
  output.putByte(cursor, value: UInt8(hi * 16 + lo))
  cursor += 1
  if literals >= 15 { emitLength(&output, cursor: &cursor, n: literals) }
  var i: UInt64 = 0
  while i < literals {
    output.putByte(cursor, value: input.byteAt(literalAt + i))
    cursor += 1
    i += 1
  }
  if distance != 0 {
    output.putByte(cursor, value: UInt8(distance & 255))
    output.putByte(cursor + 1, value: UInt8(distance >> 8))
    cursor += 2
    if code >= 15 { emitLength(&output, cursor: &cursor, n: code) }
  }
  return true
}

/// Compress one logical compressed-memory unit as a standard LZ4 block.
///
/// The input is the page bytes and, where present, their memory-tag bytes; it
/// must be nonempty and no larger than the compressed pool's 32 KiB logical
/// unit limit. `output` receives a raw block with no embedded input size and
/// `table` is caller-owned scratch exclusively held for this call.
///
/// The produced block observes LZ4's end-of-block restrictions, so reference
/// LZ4 implementations can decode it when supplied the same logical size. A
/// false result means destination capacity was insufficient or the input was
/// outside the supported bounds; in either case the destination is
/// unpublished scratch and must be discarded.
public func compressPage<S: ByteSource, D: ByteBuffer, H: MatchTable>(
  _ input: S, output: inout D, table: inout H
) -> BlockSize {
  let size = input.byteCount()
  if size == 0 || size > 32768 { return noBlock() }
  table.clear()
  var anchor: UInt64 = 0
  var p: UInt64 = 0
  var written: UInt64 = 0
  while size - p >= 12 {
    let word = wordAt(input, p: p)
    let bucket = UInt16(((word * 2_654_435_761) >> 20) & 4095)
    let saved = UInt64(table.previous(bucket))
    table.record(bucket, positionPlusOne: UInt16(p + 1))
    if saved == 0 || saved > p || wordAt(input, p: saved - 1) != word {
      p += 1
    } else {
      let source = saved - 1
      var matched: UInt64 = 4
      while matched < size - p - 5 && input.byteAt(source + matched) == input.byteAt(p + matched) {
        matched += 1
      }
      if !sequence(
        input, output: &output, cursor: &written, literalAt: anchor, literals: p - anchor,
        distance: p - source, matched: matched) {
        return noBlock()
      }
      p += matched
      anchor = p
    }
  }
  if !sequence(
    input, output: &output, cursor: &written, literalAt: anchor, literals: size - anchor,
    distance: 0, matched: 0) {
    return noBlock()
  }
  return BlockSize(ok: true, count: written)
}

func parseLength<S: ByteSource>(_ input: S, end: UInt64, pos: inout UInt64, nibble: UInt64)
  -> BlockSize {
  var n = nibble
  if n == 15 {
    while true {
      if pos == end { return noBlock() }
      let extra = UInt64(input.byteAt(pos))
      pos += 1
      n += extra
      if n > 32768 { return noBlock() }
      if extra != 255 { break }
    }
  }
  return BlockSize(ok: true, count: n)
}

/// Decode one standard LZ4 block into exactly `logical` bytes.
///
/// `stored` is the authenticated compressed byte count supplied with the
/// compressed backing identity; the raw block itself carries no size. The
/// output capacity and logical size therefore both come from memory-owner
/// evidence, not from mutable pool bytes. Decoding bounds every literal and
/// match against both the input and output and enforces LZ4's end-of-block
/// restrictions: the final sequence is literal-only, no match starts less
/// than twelve output bytes before the end and the final five output bytes
/// are literals.
///
/// False means malformed or nonconforming input, capacity failure or output
/// that did not exactly fill the authenticated logical size. The destination
/// is unpublished scratch in that case and must be discarded.
public func decompressPage<S: ByteSource, D: ByteBuffer>(
  _ input: S, stored: UInt64, output: inout D, logical: UInt64
) -> Bool {
  if logical == 0 || logical > 32768 || logical > output.byteCount() || stored == 0
    || stored > input.byteCount() || stored > logical + logical / 255 + 16
  {
    return false
  }
  var pos: UInt64 = 0
  var written: UInt64 = 0
  while pos < stored {
    let token = input.byteAt(pos)
    pos += 1
    let literal = parseLength(input, end: stored, pos: &pos, nibble: UInt64(token >> 4))
    if !literal.ok || literal.count > stored - pos || literal.count > logical - written {
      return false
    }
    var i: UInt64 = 0
    while i < literal.count {
      output.putByte(written, value: input.byteAt(pos))
      pos += 1
      written += 1
      i += 1
    }
    if pos == stored { return written == logical }
    if stored - pos < 2 { return false }
    let distance = UInt64(input.byteAt(pos)) | (UInt64(input.byteAt(pos + 1)) << 8)
    pos += 2
    if distance == 0 || distance > written { return false }
    // LZ4 block end conditions, applied at the block boundary the pager
    // itself authenticates: a match starts at least twelve output bytes
    // before the end and the final five output bytes are literals. Accepting
    // a nonconforming stream here would make the kernel codec a private
    // dialect rather than the LZ4 representation §13.6 names.
    if written + 12 > logical { return false }
    let length = parseLength(input, end: stored, pos: &pos, nibble: UInt64(token & 15))
    if !length.ok || length.count + 4 > logical - written { return false }
    i = 0
    while i < length.count + 4 {
      let byte = output.byteAt(written - distance)
      output.putByte(written, value: byte)
      written += 1
      i += 1
    }
    if written + 5 > logical { return false }
  }
  return false
}
