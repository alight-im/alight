/// Install already-resolved import addresses in record order. This does not
/// load a framework, perform a RIDL link check or authorize an export.
///
/// The caller must validate the entire image, including writable, disjoint
/// destinations, and resolve each record against an authorized image with the
/// required ABI, symbol, kind and type. `section` is the immutable TLD1 used
/// to produce `directory`; `addresses` is a stable, trusted snapshot in that
/// table's order. Both must be disjoint from the exclusive image `memory`.
///
/// Function pointers on AArch64 need process-key signing and are refused by
/// this plain applier. Data imports need no signing. All records and bounds
/// are checked before the first write; false leaves image memory unchanged.
public func applyPlainImportBindings(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, machine: UInt16,
  addresses: UnsafeBufferPointer<UInt64>
) -> Bool {
  guard machine == ElfMachine.x64 || machine == ElfMachine.rv64
    || machine == ElfMachine.aarch64
  else { return false }
  let table = directory[.imports]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    Int(table.count) == addresses.count,
    disjointRelocationInput(section, memory: memory),
    disjointRelocationInput(UnsafeRawBufferPointer(addresses), memory: memory)
  else { return false }
  let reader = ELFReader(bytes: section)
  var validation = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  guard validation.validate(.imports, count: table.count, limit: UInt64(memory.count)) else {
    return false
  }
  func pass(_ write: Bool) -> Bool {
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    for index in 0..<Int(table.count) {
      guard let record = cursor.take(30), cursor.text() != nil, cursor.text() != nil else {
        return false
      }
      if machine == ElfMachine.aarch64 && section[record + 8] == 0 { return false }
      if write {
        let slot = Int(reader.u64(record))
        let value = addresses[index]
        for byte in 0..<8 {
          memory[slot + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
        }
      }
    }
    return cursor.pos == cursor.end
  }
  return pass(false) && pass(true)
}
