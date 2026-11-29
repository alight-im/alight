/// Apply validated TLS records using the process layout's signed TP-relative
/// offset for this image's TLS block. Each record's symbol offset is measured
/// from that block's beginning. This does not choose or establish a TLS layout.
///
/// `section` must be the same immutable TLD1 bytes that produced `directory`,
/// disjoint from the exclusive image `memory`. Image validation must already
/// have checked symbol bounds and non-overlapping writable destinations.
/// Arithmetic and destination checks finish before any write; false leaves
/// image memory unchanged.
public func applyTLSOffsets(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, blockOffset: Int64
) -> Bool {
  let table = directory[.tls]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 16,
    disjointRelocationInput(section, memory: memory)
  else { return false }
  let reader = ELFReader(bytes: section)
  let maximumOffset: UInt64
  if blockOffset < 0 {
    let magnitude = 0 &- UInt64(bitPattern: blockOffset)
    maximumOffset = UInt64(Int64.max) + magnitude
  } else {
    maximumOffset = UInt64(Int64.max - blockOffset)
  }
  func pass(_ write: Bool) -> Bool {
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    for _ in 0..<table.count {
      guard let record = cursor.take(16) else { return false }
      let slot = reader.u64(record)
      let symbol = reader.u64(record + 8)
      guard slot & 7 == 0, imageContains(UInt64(memory.count), slot, 8),
        symbol <= maximumOffset
      else { return false }
      if write {
        let value = UInt64(bitPattern: blockOffset) &+ symbol
        for byte in 0..<8 {
          memory[Int(slot) + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
        }
      }
    }
    return cursor.pos == cursor.end
  }
  return pass(false) && pass(true)
}
