/// A runtime entry independently resolved and checked by the caller.
public struct ResolvedRuntimeBinding {
  public let identifier: UInt16
  public let address: UInt64

  public init(identifier: UInt16, address: UInt64) {
    self.identifier = identifier
    self.address = address
  }
}

/// Whether TVISA 26.11.1 assigns a runtime-entry identifier.
///
/// Development identifiers are part of the published range but remain useful
/// only when trusted runtime policy resolves them; this predicate recognizes
/// the identifier space, it does not authorize development hooks in a build.
public func knownRuntimeIdentifier(_ identifier: UInt16) -> Bool {
  if (0x0001...0x0012).contains(identifier) || (0x0020...0x0021).contains(identifier)
    || (0x0030...0x0033).contains(identifier) || (0x0040...0x0041).contains(identifier)
    || (0x0050...0x0053).contains(identifier) || (0x0060...0x0065).contains(identifier)
    || (0x0070...0x0082).contains(identifier) || (0x0170...0x0182).contains(identifier)
    || (0x0088...0x0097).contains(identifier) || identifier == 0x00a0 || identifier == 0x00a8 || identifier == 0x00b0
    || (0xf000...0xffff).contains(identifier)
  {
    return true
  }
  if (0x0800...0x0862).contains(identifier) || (0x0880...0x08e2).contains(identifier) {
    return identifier & 3 != 3
  }
  return false
}

/// Install resolved runtime entries in record order on x64 or RV64.
///
/// The caller must validate the whole image and its writable, disjoint
/// destinations, and must independently recognize each runtime identifier
/// and check its target's ABI and type tag. `bindings` is that stable,
/// trusted resolution snapshot. `section` is the immutable TLD1 used to
/// produce `directory`. Both must be disjoint from the exclusive image
/// `memory`. This function does not resolve or authorize runtime entries.
///
/// Nonempty AArch64 runtime tables are refused: this interface does not
/// provide process-key signing. Every identifier and slot is checked before
/// the first write; false leaves image memory unchanged.
public func applyPlainRuntimeBindings(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, machine: UInt16,
  bindings: UnsafeBufferPointer<ResolvedRuntimeBinding>
) -> Bool {
  guard machine == ElfMachine.x64 || machine == ElfMachine.rv64
    || machine == ElfMachine.aarch64
  else { return false }
  let table = directory[.runtime]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 10, Int(table.count) == bindings.count,
    machine != ElfMachine.aarch64 || table.count == 0,
    disjointRelocationInput(section, memory: memory),
    disjointRelocationInput(UnsafeRawBufferPointer(bindings), memory: memory)
  else { return false }
  let reader = ELFReader(bytes: section)
  func pass(_ write: Bool) -> Bool {
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    for index in 0..<Int(table.count) {
      guard let record = cursor.take(10) else { return false }
      let slot = reader.u64(record)
      guard slot & 7 == 0, imageContains(UInt64(memory.count), slot, 8),
        reader.u16(record + 8) == bindings[index].identifier,
        knownRuntimeIdentifier(bindings[index].identifier)
      else { return false }
      if write {
        let value = bindings[index].address
        for byte in 0..<8 {
          memory[Int(slot) + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
        }
      }
    }
    return cursor.pos == cursor.end
  }
  return pass(false) && pass(true)
}
