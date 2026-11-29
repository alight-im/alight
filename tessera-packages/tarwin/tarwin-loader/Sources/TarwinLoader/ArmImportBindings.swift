/// Install independently resolved AArch64 imports in storage form.
///
/// The caller authenticates and validates the entire image, including
/// destinations and their cross-table disjointness, and resolves each record
/// against an authorized export with the required ABI, symbol, kind and tag.
/// `section` and `addresses` are immutable snapshots in record order.
/// The target process IA key and all buffers remain stable and exclusive.
/// The signer may not mutate them. Scratch is private and discarded on
/// failure; no image bytes change unless every binding succeeds. This does
/// not authorize execution or seal RELRO.
@unsafe public func applyArmImportBindings<S: StoragePointerSigner>(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64,
  addresses: UnsafeBufferPointer<UInt64>, scratch: UnsafeMutableRawBufferPointer,
  signer: inout S
) -> Bool {
  let table = directory[.imports]
  let count = Int(table.count)
  guard imageBase & 7 == 0, table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    addresses.count == count, scratch.count >= count * 8,
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let addressRange = relocationExtent(UnsafeRawPointer(addresses.baseAddress), count * 8),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    let scratchRange = relocationExtent(UnsafeRawPointer(scratch.baseAddress), count * 8),
    !sectionRange.overlaps(memoryRange), !addressRange.overlaps(memoryRange),
    !scratchRange.overlaps(memoryRange), !scratchRange.overlaps(sectionRange),
    !scratchRange.overlaps(addressRange)
  else { return false }
  let reader = ELFReader(bytes: section)
  var checked = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  guard checked.validate(.imports, count: table.count, limit: UInt64(memory.count)) else { return false }
  var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  for _ in 0..<count {
    guard let record = cursor.take(30), cursor.text() != nil, cursor.text() != nil,
      reader.u64(record) <= UInt64.max - imageBase else { return false }
  }
  cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  for i in 0..<count {
    guard let record = cursor.take(30), cursor.text() != nil, cursor.text() != nil else { return false }
    var value = addresses[i]
    if section[record + 8] == 0 {
      let slot = imageBase + reader.u64(record)
      let tag = reader.u32(record + 26)
      let modifier = (slot & 0x0000_ffff_ffff_ffff) | (UInt64(tag & 0xffff) << 48)
      guard let signed = signer.sign(target: value, modifier: modifier) else { return false }
      value = signed
    }
    for byte in 0..<8 { scratch[i * 8 + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }
  cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  for i in 0..<count {
    guard let record = cursor.take(30), cursor.text() != nil, cursor.text() != nil else { return false }
    let slot = Int(reader.u64(record))
    for byte in 0..<8 { memory[slot + byte] = scratch[i * 8 + byte] }
  }
  return true
}
