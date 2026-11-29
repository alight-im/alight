/// Byte count needed by `applyPlainDispatchSelections` for each dispatch set.
///
/// The workspace records each set's slot RVA and the one selected candidate.
/// It must be disjoint from the image memory and both immutable inputs.
public func plainDispatchScratchByteCount(_ directory: LoaderDirectory) -> Int {
  Int(directory[.dispatch].count) * 16
}

/// Applies validated dispatch selections on x64 or RV64.
///
/// `trustedFeatures` uses the same wire feature-set encoding as a candidate:
/// a little-endian u16 count followed by sorted text entries. Selection is
/// performed once during a validation pass. Slot and field RVAs, addresses and
/// arithmetic are checked before the first byte of image memory is written.
/// The original slot and field bytes are not inputs, so a false result leaves
/// memory untouched. A nonempty dispatch table is refused on AArch64 because
/// selected code pointers must be signed with process-key information that is
/// not represented by this interface; unknown machines are refused. The table
/// must already have passed the image validator: it guarantees that all output
/// words are complete, file-backed and non-overlapping. `section` must be the
/// same immutable TLD1 bytes that produced `directory`. `trustedFeatures`
/// must also remain immutable. Both are disjoint from `memory` and `scratch`,
/// and `scratch` is disjoint from the exclusive image `memory`.
public func applyPlainDispatchSelections(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64, machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer, scratch: UnsafeMutableRawBufferPointer
) -> Bool {
  guard machine == ElfMachine.x64 || machine == ElfMachine.rv64
    || machine == ElfMachine.aarch64
  else { return false }
  let dispatch = directory[.dispatch]
  let fields = directory[.dispatchFields]
  if machine == ElfMachine.aarch64 {
    guard dispatch.count == 0, fields.count == 0 else { return false }
  }
  guard plainDispatchScratchByteCount(directory) <= scratch.count,
    dispatch.bytes.lowerBound >= 0, dispatch.bytes.upperBound <= section.count,
    fields.bytes.lowerBound >= 0, fields.bytes.upperBound <= section.count,
    fields.bytes.count == Int(fields.count) * 16
  else { return false }
  let trustedReader = ELFReader(bytes: trustedFeatures)
  var trustedCursor = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
  guard trustedCursor.features(), trustedCursor.pos == trustedCursor.end else { return false }
  let reader = ELFReader(bytes: section)

  func loadScratch(_ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 {
      value |= UInt64(scratch[offset + i]) << UInt64(i * 8)
    }
    return value
  }
  func storeScratch(_ value: UInt64, at offset: Int) {
    for i in 0..<8 {
      scratch[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
    }
  }
  func compareText(
    _ left: Range<Int>, _ leftBytes: UnsafeRawBufferPointer,
    _ right: Range<Int>, _ rightBytes: UnsafeRawBufferPointer
  ) -> Int {
    let count = min(left.count, right.count)
    for i in 0..<count {
      let a = leftBytes[left.lowerBound + i]
      let b = rightBytes[right.lowerBound + i]
      if a != b { return a < b ? -1 : 1 }
    }
    if left.count == right.count { return 0 }
    return left.count < right.count ? -1 : 1
  }
  func trustedContains(_ name: Range<Int>) -> Bool {
    var c = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
    guard let countBytes = c.take(2) else { return false }
    for _ in 0..<trustedReader.u16(countBytes) {
      guard let trusted = c.text() else { return false }
      let order = compareText(trusted, trustedFeatures, name, section)
      if order == 0 { return true }
      if order > 0 { return false }
    }
    return false
  }
  func writeWord(_ address: UInt64, value: UInt64, commit: Bool) -> Bool {
    guard address & 7 == 0, imageContains(UInt64(memory.count), address, 8) else { return false }
    if commit {
      let at = Int(address)
      for i in 0..<8 {
        memory[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
      }
    }
    return true
  }
  func selected(for source: UInt64, count: Int) -> UInt64? {
    var low = 0, high = count
    while low < high {
      let mid = low + (high - low) / 2
      let slot = loadScratch(mid * 16)
      if slot == source { return loadScratch(mid * 16 + 8) }
      if slot < source { low = mid + 1 } else { high = mid }
    }
    return nil
  }
  func pass(commit: Bool) -> Bool {
    var cursor = WireCursor(
      reader: reader, pos: dispatch.bytes.lowerBound, end: dispatch.bytes.upperBound)
    var setIndex = 0
    for _ in 0..<dispatch.count {
      guard let header = cursor.take(14) else { return false }
      let slot = reader.u64(header)
      guard WireCursor.functionTag(reader.u32(header + 8)) else { return false }
      let candidates = Int(reader.u16(header + 12))
      guard candidates != 0 else { return false }
      var firstEligible: UInt64?
      for _ in 0..<candidates {
        guard let candidateBytes = cursor.take(8),
          let countBytes = cursor.take(2)
        else { return false }
        let entry = reader.u64(candidateBytes)
        guard entry & 15 == 0, imageContains(UInt64(memory.count), entry, 1)
        else { return false }
        var eligible = true
        for _ in 0..<reader.u16(countBytes) {
          guard let name = cursor.text() else { return false }
          if !commit, eligible, !trustedContains(name) { eligible = false }
        }
        if !commit, eligible, firstEligible == nil { firstEligible = entry }
      }
      let entry: UInt64
      if commit {
        entry = loadScratch(setIndex * 16 + 8)
      } else {
        guard let found = firstEligible else { return false }
        entry = found
        storeScratch(slot, at: setIndex * 16)
        storeScratch(entry, at: setIndex * 16 + 8)
      }
      guard entry <= UInt64.max - imageBase,
        writeWord(slot, value: entry + imageBase, commit: commit)
      else { return false }
      setIndex += 1
    }
    guard cursor.pos == cursor.end else { return false }
    cursor = WireCursor(reader: reader, pos: fields.bytes.lowerBound, end: fields.bytes.upperBound)
    for _ in 0..<fields.count {
      guard let pair = cursor.take(16),
        let entry = selected(for: reader.u64(pair + 8), count: setIndex)
      else { return false }
      guard entry <= UInt64.max - imageBase,
        writeWord(reader.u64(pair), value: entry + imageBase, commit: commit)
      else { return false }
    }
    return cursor.pos == cursor.end
  }
  return pass(commit: false) && pass(commit: true)
}
