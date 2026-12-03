// Fixed-storage building blocks shared by the device tables that must not
// allocate: a hash mixer, an open-addressed index, and a carver that lays
// typed regions out of one caller-supplied block.

@inline(__always)
func mix(_ value: UInt64) -> UInt64 {
  var x = value &+ 0x9e37_79b9_7f4a_7c15
  x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
  x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
  return x ^ (x >> 31)
}

/// Open-addressed index from a 64-bit hash to a nonnegative `Int32`, over
/// storage the registry owns. It holds at most half its slots, so a probe
/// always ends at an empty slot. The caller confirms a candidate against the
/// record it names: a hash is never taken for the key.
struct IndexTable {
  // Invariant: `slots` addresses `mask + 1` initialized Int32 values inside
  // the registry's storage for the registry's whole life; `mask + 1` is a
  // power of two and every access is masked.
  let slots: UnsafeMutablePointer<Int32>
  let mask: Int

  func clear() { slots.update(repeating: -1, count: mask + 1) }

  func find(_ hash: UInt64, _ matches: (Int32) -> Bool) -> Int32? {
    var at = Int(truncatingIfNeeded: hash) & mask
    while true {
      let value = slots[at]
      if value < 0 { return nil }
      if matches(value) { return value }
      at = (at + 1) & mask
    }
  }

  func insert(_ hash: UInt64, _ value: Int32) {
    var at = Int(truncatingIfNeeded: hash) & mask
    while slots[at] >= 0 { at = (at + 1) & mask }
    slots[at] = value
  }

  /// Rename the entry holding `old` under `hash` to `new`.
  func rename(_ hash: UInt64, from old: Int32, to new: Int32) {
    var at = Int(truncatingIfNeeded: hash) & mask
    while slots[at] >= 0 {
      if slots[at] == old {
        slots[at] = new
        return
      }
      at = (at + 1) & mask
    }
  }

  /// Remove the entry holding `value`, closing the probe run behind it so no
  /// later lookup stops early.
  func remove(_ hash: UInt64, _ value: Int32, hashOf: (Int32) -> UInt64) {
    var at = Int(truncatingIfNeeded: hash) & mask
    while slots[at] != value {
      if slots[at] < 0 { return }
      at = (at + 1) & mask
    }
    var hole = at
    var next = (hole + 1) & mask
    while slots[next] >= 0 {
      let home = Int(truncatingIfNeeded: hashOf(slots[next])) & mask
      // The entry may move into the hole only if its home position does not
      // lie cyclically after the hole and up to its current position.
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        slots[hole] = slots[next]
        hole = next
      }
      next = (next + 1) & mask
    }
    slots[hole] = -1
  }
}


/// Lays consecutive typed regions out of one block. `bytes` and `carve`
/// round every region to 16 bytes, so sizing and carving cannot disagree.
struct StorageCarver {
  // Invariant: `base` is 16-byte aligned and addresses at least the sum of
  // `bytes(...)` for every region the owner carves, exclusively the owner's.
  let base: UnsafeMutableRawPointer
  var offset = 0

  static func bytes<T>(_ type: T.Type, _ count: Int) -> Int {
    (MemoryLayout<T>.stride * count + 15) & ~15
  }

  static func tableSlots(_ entries: Int) -> Int {
    var size = 4
    while size < entries * 2 { size <<= 1 }
    return size
  }

  mutating func carve<T>(_ type: T.Type, _ count: Int, _ value: T) -> UnsafeMutablePointer<T> {
    let pointer = (base + offset).bindMemory(to: T.self, capacity: count)
    pointer.initialize(repeating: value, count: count)
    offset += Self.bytes(type, count)
    return pointer
  }

  mutating func table(_ entries: Int) -> IndexTable {
    let slots = Self.tableSlots(entries)
    return IndexTable(slots: carve(Int32.self, slots, -1), mask: slots - 1)
  }
}
