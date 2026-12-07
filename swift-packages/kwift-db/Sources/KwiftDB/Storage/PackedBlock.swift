import Foundation

/// A decoded data block kept as one byte buffer and one offset table, so a
/// cached block is two heap allocations instead of two per entry.
///
/// Each entry is laid out as its key's length (4 bytes, little endian), the
/// whole key, its sequence's decimal digits after their length (4 bytes, as
/// ``DatabaseUInt`` keeps them), its kind (1 put, 2 delete) and, for a
/// put, the value's length (4 bytes) and the value. ``KeptBlocks`` keeps
/// blocks in this form; readers compare keys in place and materialize only
/// the ``Entry`` values they return.
///
/// Until 2026-12-07 a kept block was `[Entry]`: a key array and a value
/// array per entry, and the sequence's digit array. A heap profile of Cairn's server under load found
/// 365,000 such arrays (187 MB) scattered across the heap by the cache's
/// random replacement, and the allocator could not return the pages around
/// them: 857 MB allocated for 339 MB in use.
struct PackedBlock: Sendable {
  let bytes: [UInt8]
  let offsets: [UInt32]
  /// The entries as decoded, for a block that is read once and not kept
  /// (``init(unpacked:)``).
  private let unpacked: [Entry]?

  /// The number of entries.
  var count: Int { unpacked?.count ?? offsets.count }

  /// What the block holds in memory: both buffers and their headers.
  var heldBytes: Int { 64 + bytes.capacity + 4 * offsets.capacity }

  /// Packs `entries`, which must already be in table order.
  init(_ entries: [Entry]) {
    var size = 0
    for entry in entries {
      size += 13 + entry.key.count + entry.sequence.digits.count + entry.version.valueByteCount
    }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(size)
    var offsets: [UInt32] = []
    offsets.reserveCapacity(entries.count)
    for entry in entries {
      offsets.append(UInt32(bytes.count))
      Self.append32(entry.key.count, to: &bytes)
      bytes.append(contentsOf: entry.key)
      Self.append32(entry.sequence.digits.count, to: &bytes)
      bytes.append(contentsOf: entry.sequence.digits)
      switch entry.version {
      case .put(let value):
        bytes.append(1)
        Self.append32(value.count, to: &bytes)
        bytes.append(contentsOf: value)
      case .delete:
        bytes.append(2)
      }
    }
    self.bytes = bytes
    self.offsets = offsets
    unpacked = nil
  }

  /// `entries` as they are, without packing them: for a block of large
  /// values that is not kept, where packing would only copy every value
  /// once more.
  init(unpacked entries: [Entry]) {
    bytes = []
    offsets = []
    unpacked = entries
  }

  /// The entry at `index`, materialized.
  func entry(at index: Int) -> Entry {
    if let unpacked { return unpacked[index] }
    let start = Int(offsets[index])
    let keyCount = read32(start)
    let keyStart = start + 4
    let key = Array(bytes[keyStart..<keyStart + keyCount])
    let (sequence, after) = sequence(from: keyStart + keyCount)
    if bytes[after] == 2 { return Entry(key: key, sequence: sequence, version: .delete) }
    let valueCount = read32(after + 1)
    let valueStart = after + 5
    return Entry(key: key, sequence: sequence, version: .put(Array(bytes[valueStart..<valueStart + valueCount])))
  }

  /// Every entry, materialized, for scans that stream a block at a time.
  func entries() -> [Entry] { unpacked ?? (0..<count).map(entry(at:)) }

  /// The sequence of the entry at `index`.
  func sequence(at index: Int) -> DatabaseUInt {
    if let unpacked { return unpacked[index].sequence }
    let start = Int(offsets[index])
    return sequence(from: start + 4 + read32(start)).0
  }

  /// The sequence stored at `at` and the offset after it.
  private func sequence(from at: Int) -> (DatabaseUInt, Int) {
    let count = read32(at)
    let digits = Array(bytes[at + 4..<at + 4 + count])
    return (DatabaseUInt(keptDigits: digits), at + 4 + count)
  }

  /// The entry at `index`'s key against `key`: negative when it sorts
  /// before, zero when equal, positive after (``KeyOrder/compare(_:_:)``).
  func compareKey(at index: Int, with key: [UInt8]) -> Int {
    if let unpacked { return KeyOrder.compare(unpacked[index].key, key) }
    let start = Int(offsets[index])
    let keyCount = read32(start)
    let shared = min(keyCount, key.count)
    let order = bytes.withUnsafeBufferPointer { stored in
      key.withUnsafeBufferPointer { other in
        shared == 0 ? 0 : Int(memcmp(stored.baseAddress! + start + 4, other.baseAddress!, shared))
      }
    }
    return order != 0 ? order : keyCount - key.count
  }

  /// The index of the first entry whose key is not before `key`.
  func firstIndex(atLeast key: [UInt8]) -> Int {
    var lower = 0
    var upper = count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if compareKey(at: middle, with: key) < 0 { lower = middle + 1 } else { upper = middle }
    }
    return lower
  }

  private func read32(_ at: Int) -> Int {
    Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
  }

  private static func append32(_ value: Int, to bytes: inout [UInt8]) {
    let word = UInt32(value)
    bytes.append(UInt8(truncatingIfNeeded: word))
    bytes.append(UInt8(truncatingIfNeeded: word >> 8))
    bytes.append(UInt8(truncatingIfNeeded: word >> 16))
    bytes.append(UInt8(truncatingIfNeeded: word >> 24))
  }
}
