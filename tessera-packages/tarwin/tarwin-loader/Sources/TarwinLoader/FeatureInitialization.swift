/// Supplies feature-byte values from trusted CPU state.
///
/// An implementation must recognize the exact feature name and compute its
/// value from authorized CPU observations using the applicable TVISA rules.
/// Return the specified absence value for a known feature the CPU lacks.
/// Return nil for an unknown name, an unavailable encoding or unavailable
/// observations. The name view is valid only during the call. A value
/// supplied by an image is not CPU evidence.
public protocol CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8?
}

/// Number of scratch bytes required by `applyCPUFeatureBytes`.
public func featureByteScratchCount(_ directory: LoaderDirectory) -> Int {
  Int(directory[.features].count)
}

/// Populate validated feature bytes using a trusted CPU provider.
///
/// The caller must validate the complete image, including exact `.tirfeat`
/// coverage and cross-table write exclusion. `section` is the same immutable
/// TLD1 used to produce `directory`, disjoint from the exclusive `memory` and
/// `scratch`. Scratch must also be disjoint from memory. The provider must
/// not modify these buffers and must derive every value from trusted CPU
/// state; this function does not define feature encodings or inspect CPUs.
///
/// Values are computed once into caller scratch. Every record and destination
/// must pass before image memory changes. False leaves memory unchanged, but
/// may modify the scratch and the provider's own state.
public func applyCPUFeatureBytes<P: CPUFeatureByteProvider>(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, scratch: UnsafeMutableRawBufferPointer,
  provider: inout P
) -> Bool {
  let table = directory[.features]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    featureByteScratchCount(directory) <= scratch.count,
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    let scratchRange = relocationExtent(
      UnsafeRawPointer(scratch.baseAddress), featureByteScratchCount(directory)),
    !sectionRange.overlaps(memoryRange), !sectionRange.overlaps(scratchRange),
    !memoryRange.overlaps(scratchRange)
  else { return false }
  let reader = ELFReader(bytes: section)
  var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  for index in 0..<Int(table.count) {
    guard let record = cursor.take(8), let name = cursor.text(),
      imageContains(UInt64(memory.count), reader.u64(record), 1),
      let value = provider.value(forFeature: .init(rebasing: section[name]))
    else { return false }
    scratch[index] = value
  }
  guard cursor.pos == cursor.end else { return false }
  cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
  for index in 0..<Int(table.count) {
    guard let record = cursor.take(8), cursor.text() != nil else { return false }
    memory[Int(reader.u64(record))] = scratch[index]
  }
  return true
}
