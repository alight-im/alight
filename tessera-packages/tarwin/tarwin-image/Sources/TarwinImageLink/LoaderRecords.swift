/// ELF RELR packing of ascending, 8-aligned, distinct slot RVAs: an even
/// word names one slot, each following odd word is a bitmap of the next 63
/// slots.
func packRelativeSlots(_ slots: [UInt64]) -> [UInt64] {
  var words: [UInt64] = []
  var index = 0
  while index < slots.count {
    words.append(slots[index])
    var base = slots[index] + 8
    index += 1
    while true {
      var bitmap: UInt64 = 0
      while index < slots.count, slots[index] - base < 63 * 8 {
        bitmap |= 1 << ((slots[index] - base) / 8)
        index += 1
      }
      guard bitmap != 0 else { break }
      words.append(bitmap << 1 | 1)
      base += 63 * 8
    }
  }
  return words
}

/// The kernel image's `.tirload` (TLD1 version 1): the relative table and
/// seven empty tables. §7.5 permits a kernel nothing else; the GPU scalar
/// is present and zero.
func kernelLoaderRecords(relativeSlots: [UInt64]) throws(KernelLinkError) -> [UInt8] {
  let words = packRelativeSlots(relativeSlots)
  let tableCount = 8
  let header = 16 + 16 * tableCount
  let relativeBytes = words.count * 8
  let total = header + relativeBytes + 4
  guard total <= Int(UInt32.max) else { throw .relocation("relative table too large") }
  var out: [UInt8] = [0x54, 0x4c, 0x44, 0x31]
  out += le16(1) + le16(UInt16(tableCount)) + le32(UInt32(total)) + le32(0)
  var start = header
  for table in 0..<tableCount {
    let bytes: Int
    let count: Int
    switch table {
    case 0: (bytes, count) = (relativeBytes, words.count)
    case 6: (bytes, count) = (4, 1)
    default: (bytes, count) = (0, 0)
    }
    out += le32(UInt32(start)) + le32(UInt32(bytes)) + le32(UInt32(count)) + le32(0)
    start += bytes
  }
  out.reserveCapacity(total)
  for word in words {
    for byte in 0..<8 { out.append(UInt8(truncatingIfNeeded: word >> (UInt64(byte) * 8))) }
  }
  out += le32(0)
  return out
}
